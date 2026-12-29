#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

OUT_DIR="$REPO_ROOT/build"
INSTALL_DEST=""
SIGN_IDENTITY="${CODESIGN_IDENTITY:-}"
SIGN_IDENTITY_EXPLICIT=0
if [[ -n "$SIGN_IDENTITY" ]]; then
    SIGN_IDENTITY_EXPLICIT=1
fi
detect_default_version() {
    local latest_tag=""
    if command -v git >/dev/null 2>&1; then
        latest_tag="$(
            git -C "$REPO_ROOT" tag -l 'v[0-9]*.[0-9]*.[0-9]*' --merged HEAD --sort=-v:refname 2>/dev/null \
                | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' \
                | head -n 1 || true
        )"
    fi
    if [[ -n "$latest_tag" ]]; then
        printf '%s' "${latest_tag#v}"
    else
        printf '%s' "0.1.0"
    fi
}

VERSION="$(detect_default_version)"
BUILD_NUMBER="1"
UNIVERSAL=0
MAKE_DMG=0
MAKE_ZIP=0
RELAUNCH=0
INSTALL_STAGE_DIR=""

usage() {
    cat <<'EOF'
Usage: ./scripts/bundle.sh [options]

Builds Scout in release mode, packages Scout.app, signs it, verifies the
signature, and optionally creates distributable DMG/ZIP archives.

Options:
  --out <dir>         Output directory for artifacts (default: <repo>/build)
  --sign <identity>   Code signing identity (overrides CODESIGN_IDENTITY and auto-detection)
  --version <semver>  CFBundleShortVersionString (default: latest git tag or 0.1.0)
  --build <num>       CFBundleVersion (default: 1)
  --universal         Build universal binary (arm64 + x86_64)
  --dmg               Create <out>/Scout-<version>-<arch>.dmg
  --zip               Create <out>/Scout-<version>-<arch>.zip
  --install           Copy Scout.app to /Applications/Scout.app
  --install-user      Copy Scout.app to ~/Applications/Scout.app
  --relaunch          Quit running Scout at install destination and relaunch after install
  -h, --help          Show this help message

Signing auto-detection order (when --sign and CODESIGN_IDENTITY are unset):
  1. First valid "Developer ID Application:" identity in Keychain
  2. "Scout Local Dev" identity in Keychain
  3. Ad-hoc signature (-)
EOF
}

require_value() {
    local flag="$1"
    local value="${2:-}"
    if [[ -z "$value" ]]; then
        echo "Error: $flag requires a non-empty argument." >&2
        usage >&2
        exit 1
    fi
}

xml_escape() {
    local s="$1"
    s="${s//&/&amp;}"
    s="${s//</&lt;}"
    s="${s//>/&gt;}"
    s="${s//\"/&quot;}"
    s="${s//\'/&apos;}"
    printf '%s' "$s"
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --out)
            [[ $# -ge 2 ]] || require_value --out ""
            require_value --out "$2"
            OUT_DIR="$2"
            shift 2
            ;;
        --out=*)
            OUT_DIR="${1#--out=}"
            require_value --out "$OUT_DIR"
            shift
            ;;
        --sign)
            [[ $# -ge 2 ]] || require_value --sign ""
            require_value --sign "$2"
            SIGN_IDENTITY="$2"
            SIGN_IDENTITY_EXPLICIT=1
            shift 2
            ;;
        --sign=*)
            SIGN_IDENTITY="${1#--sign=}"
            require_value --sign "$SIGN_IDENTITY"
            SIGN_IDENTITY_EXPLICIT=1
            shift
            ;;
        --version)
            [[ $# -ge 2 ]] || require_value --version ""
            require_value --version "$2"
            VERSION="$2"
            shift 2
            ;;
        --version=*)
            VERSION="${1#--version=}"
            require_value --version "$VERSION"
            shift
            ;;
        --build)
            [[ $# -ge 2 ]] || require_value --build ""
            require_value --build "$2"
            BUILD_NUMBER="$2"
            shift 2
            ;;
        --build=*)
            BUILD_NUMBER="${1#--build=}"
            require_value --build "$BUILD_NUMBER"
            shift
            ;;
        --universal)
            UNIVERSAL=1
            shift
            ;;
        --dmg)
            MAKE_DMG=1
            shift
            ;;
        --zip)
            MAKE_ZIP=1
            shift
            ;;
        --install)
            INSTALL_DEST="/Applications/Scout.app"
            shift
            ;;
        --install-user)
            INSTALL_DEST="$HOME/Applications/Scout.app"
            shift
            ;;
        --relaunch)
            RELAUNCH=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Error: Unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"

APP_DIR="$OUT_DIR/Scout.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
BUILD_ARCH_ARGS=()
if [[ "$UNIVERSAL" -eq 1 ]]; then
    ARCH_LABEL="universal"
    BUILD_ARCH_ARGS=(--arch arm64 --arch x86_64)
else
    ARCH_LABEL="$(uname -m)"
fi

TMP_DIR="$(mktemp -d)"
cleanup() {
    rm -rf "$TMP_DIR" "${INSTALL_STAGE_DIR:-}"
}
trap cleanup EXIT

echo "Building Scout (release, $ARCH_LABEL)..."
swift build --package-path "$REPO_ROOT" -c release ${BUILD_ARCH_ARGS[@]+"${BUILD_ARCH_ARGS[@]}"} -Xswiftc -warnings-as-errors

BIN_DIR="$(swift build --package-path "$REPO_ROOT" -c release ${BUILD_ARCH_ARGS[@]+"${BUILD_ARCH_ARGS[@]}"} --show-bin-path)"
RELEASE_BIN="$BIN_DIR/Scout"
if [[ ! -x "$RELEASE_BIN" && -x "$REPO_ROOT/.build/release/Scout" ]]; then
    RELEASE_BIN="$REPO_ROOT/.build/release/Scout"
fi

if [[ ! -x "$RELEASE_BIN" ]]; then
    echo "Error: Expected release binary not found at $RELEASE_BIN" >&2
    exit 1
fi

if [[ "$UNIVERSAL" -eq 1 ]]; then
    LIPO_INFO="$(lipo -info "$RELEASE_BIN")"
    echo "Binary architectures: $LIPO_INFO"
    if [[ "$LIPO_INFO" != *"arm64"* || "$LIPO_INFO" != *"x86_64"* ]]; then
        echo "Error: Universal build missing expected arm64/x86_64 slices: $LIPO_INFO" >&2
        exit 1
    fi
fi

echo "Assembling $APP_DIR..."
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$RELEASE_BIN" "$MACOS_DIR/Scout"
chmod 755 "$MACOS_DIR/Scout"
if command -v strip >/dev/null 2>&1; then
    strip -x "$MACOS_DIR/Scout" || true
fi

HAS_ICON=0
if command -v iconutil >/dev/null 2>&1; then
    ICONSET_DIR="$TMP_DIR/AppIcon.iconset"
    mkdir -p "$ICONSET_DIR"

    swift - "$ICONSET_DIR" <<'SWIFT'
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let iconsetPath = CommandLine.arguments[1]
let colorSpace = CGColorSpaceCreateDeviceRGB()

let specs: [(name: String, pixels: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

func renderIcon(size: Int, to url: URL) throws {
    let s = CGFloat(size)
    guard let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        throw NSError(domain: "ScoutIcon", code: 1)
    }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    let inset = s * 0.08
    let tileRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cornerRadius = tileRect.width * 0.225
    let tilePath = CGPath(
        roundedRect: tileRect,
        cornerWidth: cornerRadius,
        cornerHeight: cornerRadius,
        transform: nil
    )

    // Deep slate-to-indigo background gradient
    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()
    let bgColors = [
        CGColor(red: 0.11, green: 0.14, blue: 0.22, alpha: 1.0),
        CGColor(red: 0.20, green: 0.29, blue: 0.48, alpha: 1.0),
    ] as CFArray
    let locations: [CGFloat] = [0.0, 1.0]
    if let gradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: locations) {
        ctx.drawLinearGradient(
            gradient,
            start: CGPoint(x: s * 0.5, y: tileRect.minY),
            end: CGPoint(x: s * 0.5, y: tileRect.maxY),
            options: []
        )
    }
    ctx.restoreGState()

    // Subtle rim highlight
    ctx.addPath(tilePath)
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.18))
    ctx.setLineWidth(max(1.0, s * 0.015))
    ctx.strokePath()

    // Minimalist magnifying glass glyph
    let strokeWidth = max(1.4, s * 0.088)
    let lensCenter = CGPoint(x: s * 0.45, y: s * 0.55)
    let lensRadius = s * 0.18

    ctx.setStrokeColor(CGColor(red: 0.95, green: 0.97, blue: 1.0, alpha: 1.0))
    ctx.setLineWidth(strokeWidth)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    ctx.addArc(
        center: lensCenter,
        radius: lensRadius,
        startAngle: 0,
        endAngle: .pi * 2,
        clockwise: false
    )
    ctx.strokePath()

    let angle = -CGFloat.pi / 4.0
    let handleStart = CGPoint(
        x: lensCenter.x + cos(angle) * (lensRadius + strokeWidth * 0.35),
        y: lensCenter.y + sin(angle) * (lensRadius + strokeWidth * 0.35)
    )
    let handleEnd = CGPoint(
        x: lensCenter.x + cos(angle) * (lensRadius + s * 0.185),
        y: lensCenter.y + sin(angle) * (lensRadius + s * 0.185)
    )
    ctx.move(to: handleStart)
    ctx.addLine(to: handleEnd)
    ctx.strokePath()

    guard let image = ctx.makeImage(),
          let dest = CGImageDestinationCreateWithURL(
              url as CFURL,
              UTType.png.identifier as CFString,
              1,
              nil
          )
    else {
        throw NSError(domain: "ScoutIcon", code: 2)
    }

    CGImageDestinationAddImage(dest, image, nil)
    if !CGImageDestinationFinalize(dest) {
        throw NSError(domain: "ScoutIcon", code: 3)
    }
}

let iconsetURL = URL(fileURLWithPath: iconsetPath, isDirectory: true)
for spec in specs {
    try renderIcon(size: spec.pixels, to: iconsetURL.appendingPathComponent(spec.name))
}
SWIFT

    iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns"
    HAS_ICON=1
else
    echo "Warning: iconutil not found; skipping AppIcon.icns generation." >&2
fi

ICON_ENTRY=""
if [[ "$HAS_ICON" -eq 1 ]]; then
    ICON_ENTRY=$'    <key>CFBundleIconFile</key>\n    <string>AppIcon</string>\n'
fi

PLIST_VERSION="$(xml_escape "$VERSION")"
PLIST_BUILD="$(xml_escape "$BUILD_NUMBER")"

cat >"$CONTENTS_DIR/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>com.praxismechanica.scout</string>
    <key>CFBundleName</key>
    <string>Scout</string>
    <key>CFBundleDisplayName</key>
    <string>Scout</string>
    <key>CFBundleExecutable</key>
    <string>Scout</string>
${ICON_ENTRY}    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${PLIST_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${PLIST_BUILD}</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

resolve_signing_identity() {
    local identities dev_id local_dev
    if ! command -v security >/dev/null 2>&1; then
        printf '%s' "-"
        return
    fi

    identities="$(security find-identity -v -p codesigning 2>/dev/null || true)"

    dev_id="$(printf '%s\n' "$identities" | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -n 1 || true)"
    if [[ -n "$dev_id" ]]; then
        printf '%s' "$dev_id"
        return
    fi

    local_dev="$(printf '%s\n' "$identities" | sed -n 's/.*"\(Scout Local Dev\)".*/\1/p' | head -n 1 || true)"
    if [[ -n "$local_dev" ]]; then
        printf '%s' "$local_dev"
        return
    fi

    printf '%s' "-"
}

if [[ "$SIGN_IDENTITY_EXPLICIT" -eq 0 ]]; then
    SIGN_IDENTITY="$(resolve_signing_identity)"
fi

if [[ "$SIGN_IDENTITY" == Developer\ ID\ Application* ]]; then
    echo "Signing $APP_DIR with Developer ID ($SIGN_IDENTITY)..."
    codesign --force --deep --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP_DIR"
elif [[ "$SIGN_IDENTITY" == "-" ]]; then
    echo "Signing $APP_DIR ad-hoc (-)..."
    codesign --force --deep --sign - "$APP_DIR"
    if [[ "$SIGN_IDENTITY_EXPLICIT" -eq 0 ]]; then
        echo "Signed ad-hoc (-); run ./scripts/setup-signing.sh --create for a stable local cert that preserves Full Disk Access across rebuilds."
    fi
else
    echo "Signing $APP_DIR with identity ($SIGN_IDENTITY)..."
    codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_DIR"
fi

codesign --verify --deep --strict "$APP_DIR"

ZIP_PATH=""
if [[ "$MAKE_ZIP" -eq 1 ]]; then
    ZIP_PATH="$OUT_DIR/Scout-${VERSION}-${ARCH_LABEL}.zip"
    rm -f "$ZIP_PATH"
    echo "Creating ZIP archive: $ZIP_PATH..."
    ditto -c -k --keepParent "$APP_DIR" "$ZIP_PATH"
fi

DMG_PATH=""
if [[ "$MAKE_DMG" -eq 1 ]]; then
    DMG_PATH="$OUT_DIR/Scout-${VERSION}-${ARCH_LABEL}.dmg"
    DMG_STAGE="$TMP_DIR/dmg-stage"
    mkdir -p "$DMG_STAGE"
    ditto "$APP_DIR" "$DMG_STAGE/Scout.app"
    ln -s /Applications "$DMG_STAGE/Applications"
    rm -f "$DMG_PATH"
    echo "Creating DMG archive: $DMG_PATH..."
    hdiutil create -volname Scout -srcfolder "$DMG_STAGE" -ov -format UDZO "$DMG_PATH" >/dev/null
fi

FINAL_APP="$APP_DIR"
if [[ -n "$INSTALL_DEST" ]]; then
    INSTALL_PARENT="$(dirname "$INSTALL_DEST")"
    mkdir -p "$INSTALL_PARENT"
    INSTALL_STAGE_DIR="$(mktemp -d "$INSTALL_PARENT/.scout-install.XXXXXX")"
    STAGED_APP="$INSTALL_STAGE_DIR/$(basename "$INSTALL_DEST")"
    ditto "$APP_DIR" "$STAGED_APP"
    codesign --verify --deep --strict "$STAGED_APP"

    if [[ "$RELAUNCH" -eq 1 ]]; then
        if command -v osascript >/dev/null 2>&1; then
            osascript -e 'on run argv' -e 'tell application (item 1 of argv) to quit' -e 'end run' "$INSTALL_DEST" >/dev/null 2>&1 || true
        fi
        for _ in $(seq 1 30); do
            if ! pgrep -f "^${INSTALL_DEST}/Contents/MacOS/Scout" >/dev/null 2>&1; then
                break
            fi
            sleep 0.1
        done
    fi

    if [[ -e "$INSTALL_DEST" ]]; then
        swift - "$INSTALL_DEST" "$STAGED_APP" <<'SWIFT'
import Foundation

let dest = URL(fileURLWithPath: CommandLine.arguments[1])
let staged = URL(fileURLWithPath: CommandLine.arguments[2])
_ = try FileManager.default.replaceItemAt(
    dest,
    withItemAt: staged,
    backupItemName: nil,
    options: [.usingNewMetadataOnly]
)
SWIFT
    else
        mv "$STAGED_APP" "$INSTALL_DEST"
    fi

    rm -rf "$INSTALL_STAGE_DIR"
    INSTALL_STAGE_DIR=""
    codesign --verify --deep --strict "$INSTALL_DEST"
    FINAL_APP="$INSTALL_DEST"

    if [[ "$RELAUNCH" -eq 1 ]]; then
        open -a "$INSTALL_DEST"
    fi
fi

BIN_SIZE="$(du -sh "$FINAL_APP/Contents/MacOS/Scout" | awk '{print $1}')"
BUNDLE_SIZE="$(du -sh "$FINAL_APP" | awk '{print $1}')"

echo "Packaged: $FINAL_APP (v$VERSION, build $BUILD_NUMBER, $ARCH_LABEL)"
echo "Binary size: $BIN_SIZE"
echo "Bundle size: $BUNDLE_SIZE"
if [[ -n "$ZIP_PATH" ]]; then
    echo "ZIP: $ZIP_PATH ($(du -sh "$ZIP_PATH" | awk '{print $1}'))"
fi
if [[ -n "$DMG_PATH" ]]; then
    echo "DMG: $DMG_PATH ($(du -sh "$DMG_PATH" | awk '{print $1}'))"
fi
