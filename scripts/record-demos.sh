#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OUTPUT_DIR="${1:-$REPO_ROOT/docs}"
KEYFRAME_DIR="${DEMO_KEYFRAME_DIR:-}"

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/scout-record-demos.XXXXXX")"
cleanup() {
    rm -rf "$WORK_DIR"
}
trap cleanup EXIT

# ---------------------------------------------------------------------------
# 1. Build ScoutCore (release) if needed
# ---------------------------------------------------------------------------

MODULE_DIR="$REPO_ROOT/.build/release/Modules"
OBJ_DIR="$REPO_ROOT/.build/release/ScoutCore.build"

if [[ ! -f "$MODULE_DIR/ScoutCore.swiftmodule" || ! -d "$OBJ_DIR" ]]; then
    echo "Building ScoutCore in release mode..." >&2
    (cd "$REPO_ROOT" && swift build -c release --target ScoutCore)
fi

OBJECT_FILES=()
while IFS= read -r obj; do
    OBJECT_FILES+=("$obj")
done < <(find "$OBJ_DIR" -maxdepth 1 -name '*.o' | sort)

if [[ ${#OBJECT_FILES[@]} -eq 0 ]]; then
    echo "Error: No ScoutCore object files found in $OBJ_DIR" >&2
    exit 1
fi

# ---------------------------------------------------------------------------
# 2. Build 100% anonymous disposable filesystem dataset inside $WORK_DIR
# ---------------------------------------------------------------------------

DEMO_HOME="$WORK_DIR/DemoHome"
DEMO_APPS="$DEMO_HOME/Applications"
mkdir -p \
    "$DEMO_APPS" \
    "$DEMO_HOME/Documents/Finance" \
    "$DEMO_HOME/Documents/Taxes" \
    "$DEMO_HOME/Documents/Billing" \
    "$DEMO_HOME/Documents/Travel" \
    "$DEMO_HOME/Documents/Legal" \
    "$DEMO_HOME/Projects/scout" \
    "$DEMO_HOME/Notes" \
    "$DEMO_HOME/Downloads" \
    "$DEMO_HOME/Library/Preferences"

create_minimal_app() {
    local app_name="$1"
    local bundle_id="$2"
    local system_icns="$3"

    local app_dir="$DEMO_APPS/${app_name}.app"
    local contents_dir="$app_dir/Contents"
    local resources_dir="$contents_dir/Resources"
    mkdir -p "$resources_dir"

    local icon_entry=""
    if [[ -n "$system_icns" && -f "$system_icns" ]]; then
        ln -s "$system_icns" "$resources_dir/AppIcon.icns"
        icon_entry=$'\t<key>CFBundleIconFile</key>\n\t<string>AppIcon</string>\n'
    fi

    cat <<EOF > "$contents_dir/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleName</key>
	<string>${app_name}</string>
	<key>CFBundleDisplayName</key>
	<string>${app_name}</string>
	<key>CFBundleIdentifier</key>
	<string>${bundle_id}</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>1.0</string>
	<key>CFBundleVersion</key>
	<string>1</string>
${icon_entry}</dict>
</plist>
EOF
    touch "$app_dir"
}

create_minimal_app "Safari" "com.example.demo.safari" "/Applications/Safari.app/Contents/Resources/AppIcon.icns"
create_minimal_app "Terminal" "com.example.demo.terminal" "/System/Applications/Utilities/Terminal.app/Contents/Resources/Terminal.icns"
create_minimal_app "Firefox" "com.example.demo.firefox" ""
create_minimal_app "Calendar" "com.example.demo.calendar" "/System/Applications/Calendar.app/Contents/Resources/AppIcon.icns"
create_minimal_app "Notes" "com.example.demo.notes" "/System/Applications/Notes.app/Contents/Resources/AppIcon.icns"
create_minimal_app "Calculator" "com.example.demo.calculator" "/System/Applications/Calculator.app/Contents/Resources/AppIcon.icns"
create_minimal_app "Preview" "com.example.demo.preview" "/System/Applications/Preview.app/Contents/Resources/AppIcon.icns"
create_minimal_app "System Settings" "com.example.demo.systemsettings" "/System/Applications/System Settings.app/Contents/Resources/SystemSettings.icns"

# Anonymous disposable files (zero personal data)
printf "Quarterly budget workbook placeholder\n" > "$DEMO_HOME/Documents/Finance/Q4_Budget_2025.xlsx"
printf "category,amount\noffice,1200\nsoftware,450\n" > "$DEMO_HOME/Documents/Finance/Monthly_Expenses_2025.csv"
printf "Annual forecast workbook placeholder\n" > "$DEMO_HOME/Documents/Finance/Annual_Forecast_2026.xlsx"
printf "%%PDF-1.4\n%% Anonymous demo tax return placeholder\n" > "$DEMO_HOME/Documents/Taxes/Tax_Return_2025.pdf"
printf "%%PDF-1.4\n%% Anonymous demo invoice placeholder\n" > "$DEMO_HOME/Documents/Billing/Client_Invoice_Oct.pdf"
printf "%%PDF-1.4\n%% Anonymous demo flight receipt placeholder\n" > "$DEMO_HOME/Documents/Travel/Flight_Receipt_SFO.pdf"
printf "%%PDF-1.4\n%% Anonymous demo lease placeholder\n" > "$DEMO_HOME/Documents/Legal/Office_Lease_Renewal.pdf"
printf "# Architecture Notes\n\nLocal indexing pipeline overview.\n" > "$DEMO_HOME/Projects/scout/Architecture_Notes.md"
printf "// swift-tools-version: 6.0\n" > "$DEMO_HOME/Projects/scout/Package.swift"
printf "# Scout\n\nFast local macOS launcher.\n" > "$DEMO_HOME/Projects/scout/README.md"
printf "# Quarterly Roadmap\n\nUpcoming milestones.\n" > "$DEMO_HOME/Notes/Quarterly_Roadmap.md"
printf "%%PDF-1.4\n%% Anonymous demo design spec placeholder\n" > "$DEMO_HOME/Downloads/Design_Spec_v2.pdf"

# Deterministic timestamps so ordering stays clean and realistic
touch -t 202512201200 "$DEMO_HOME/Documents/Finance" "$DEMO_HOME/Documents/Finance/Q4_Budget_2025.xlsx"
touch -t 202512191100 "$DEMO_HOME/Documents/Finance/Monthly_Expenses_2025.csv"
touch -t 202512181000 "$DEMO_HOME/Documents/Finance/Annual_Forecast_2026.xlsx"
touch -t 202512171000 "$DEMO_HOME/Documents/Taxes/Tax_Return_2025.pdf"
touch -t 202512161000 "$DEMO_HOME/Documents/Billing/Client_Invoice_Oct.pdf"
touch -t 202512151000 "$DEMO_HOME/Documents/Travel/Flight_Receipt_SFO.pdf"
touch -t 202512141000 "$DEMO_HOME/Documents/Legal/Office_Lease_Renewal.pdf"
touch -t 202512131000 "$DEMO_HOME/Projects/scout" "$DEMO_HOME/Projects/scout/Architecture_Notes.md"
touch -t 202512121000 "$DEMO_HOME/Projects/scout/Package.swift"
touch -t 202512111000 "$DEMO_HOME/Projects/scout/README.md"
touch -t 202512101000 "$DEMO_HOME/Notes/Quarterly_Roadmap.md"
touch -t 202512091000 "$DEMO_HOME/Downloads/Design_Spec_v2.pdf"

# ---------------------------------------------------------------------------
# 3. Compile temporary recorder linking real ScoutCore + real ScoutApp HUD
# ---------------------------------------------------------------------------

SWIFT_SRC="$WORK_DIR/record_demos.swift"
BIN_PATH="$WORK_DIR/record_demos"

cat <<'SWIFT_EOF' > "$SWIFT_SRC"
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import ScoutCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Canvas & Timeline Config

private let canvasWidth: CGFloat = 760
private let canvasHeight: CGFloat = 440
private let hudTopMargin: CGFloat = 27
private let hudWidth: CGFloat = SearchHUDLayout.panelWidth
private let hudMaxHeight: CGFloat = canvasHeight - hudTopMargin - 14

private enum DemoAction {
    case query(String)
    case moveSelection(Int)
}

private struct DemoStep {
    let action: DemoAction
    let duration: Double
    let logBeat: Bool
    let keyframeName: String?

    init(_ query: String, duration: Double, logBeat: Bool = false, keyframeName: String? = nil) {
        self.action = .query(query)
        self.duration = duration
        self.logBeat = logBeat
        self.keyframeName = keyframeName
    }

    init(moveSelection delta: Int, duration: Double, logBeat: Bool = false, keyframeName: String? = nil) {
        self.action = .moveSelection(delta)
        self.duration = duration
        self.logBeat = logBeat
        self.keyframeName = keyframeName
    }
}

private struct DemoScenario {
    let filename: String
    let label: String
    let steps: [DemoStep]
}

private let scenarios: [DemoScenario] = [
    DemoScenario(
        filename: "demo-fuzzy.gif",
        label: "fuzzy",
        steps: [
            DemoStep("", duration: 0.45),
            DemoStep("t", duration: 0.11),
            DemoStep("tx", duration: 0.11),
            DemoStep("txr", duration: 0.11),
            DemoStep("txrt", duration: 1.85, logBeat: true, keyframeName: "demo-v2-fuzzy.png"),
            DemoStep("", duration: 0.35),
            DemoStep("f", duration: 0.09),
            DemoStep("fi", duration: 0.09),
            DemoStep("fie", duration: 0.09),
            DemoStep("fier", duration: 0.09),
            DemoStep("fierf", duration: 0.09),
            DemoStep("fierfo", duration: 0.09),
            DemoStep("fierfox", duration: 1.98, logBeat: true),
        ]
    ),
    DemoScenario(
        filename: "demo-semantic.gif",
        label: "semantic",
        steps: [
            DemoStep("", duration: 0.45),
            DemoStep("f", duration: 0.09),
            DemoStep("fi", duration: 0.09),
            DemoStep("fin", duration: 0.11),
            DemoStep("fina", duration: 0.11),
            DemoStep("finan", duration: 0.11),
            DemoStep("financ", duration: 0.11),
            DemoStep("finance", duration: 0.11),
            DemoStep("finances", duration: 1.45, logBeat: true),
            DemoStep(moveSelection: 1, duration: 1.35, logBeat: true, keyframeName: "demo-v2-semantic.png"),
            DemoStep(moveSelection: 1, duration: 1.52, logBeat: true),
        ]
    ),
    DemoScenario(
        filename: "demo-filters.gif",
        label: "filters",
        steps: [
            DemoStep("", duration: 0.35),
            DemoStep("a", duration: 0.06),
            DemoStep("ap", duration: 0.06),
            DemoStep("app", duration: 0.06),
            DemoStep("app:", duration: 0.09),
            DemoStep("app:t", duration: 0.08),
            DemoStep("app:te", duration: 0.08),
            DemoStep("app:ter", duration: 1.15, logBeat: true),
            DemoStep("", duration: 0.22),
            DemoStep("d", duration: 0.06),
            DemoStep("di", duration: 0.06),
            DemoStep("dir", duration: 0.06),
            DemoStep("dir:", duration: 0.09),
            DemoStep("dir:f", duration: 0.08),
            DemoStep("dir:fi", duration: 0.08),
            DemoStep("dir:fin", duration: 1.15, logBeat: true),
            DemoStep("", duration: 0.22),
            DemoStep("f", duration: 0.06),
            DemoStep("fi", duration: 0.06),
            DemoStep("fil", duration: 0.06),
            DemoStep("file", duration: 0.06),
            DemoStep("file:", duration: 0.08),
            DemoStep("file:a", duration: 0.07),
            DemoStep("file:ar", duration: 0.07),
            DemoStep("file:arc", duration: 0.07),
            DemoStep("file:arch", duration: 1.26, logBeat: true, keyframeName: "demo-v2-filters.png"),
        ]
    ),
]

// MARK: - Dark Backdrop & HUD Card Container (matching SearchPanel.swift)

private final class DemoBackdropView: NSView {
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let bounds = self.bounds
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        // Deep midnight slate base gradient
        let baseColors = [
            NSColor(calibratedRed: 0.055, green: 0.072, blue: 0.115, alpha: 1).cgColor,
            NSColor(calibratedRed: 0.075, green: 0.095, blue: 0.155, alpha: 1).cgColor,
            NSColor(calibratedRed: 0.045, green: 0.062, blue: 0.105, alpha: 1).cgColor,
        ] as CFArray
        let baseLocations: [CGFloat] = [0.0, 0.5, 1.0]
        if let grad = CGGradient(colorsSpace: colorSpace, colors: baseColors, locations: baseLocations) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: 0, y: 0),
                end: CGPoint(x: bounds.width, y: bounds.height),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }

        // Top-left indigo radial glow
        let indigoColors = [
            NSColor(calibratedRed: 0.16, green: 0.30, blue: 0.62, alpha: 0.42).cgColor,
            NSColor(calibratedRed: 0.16, green: 0.30, blue: 0.62, alpha: 0.0).cgColor,
        ] as CFArray
        if let grad = CGGradient(colorsSpace: colorSpace, colors: indigoColors, locations: [0, 1]) {
            ctx.drawRadialGradient(
                grad,
                startCenter: CGPoint(x: bounds.width * 0.12, y: bounds.height * 0.12),
                startRadius: 0,
                endCenter: CGPoint(x: bounds.width * 0.12, y: bounds.height * 0.12),
                endRadius: 420,
                options: [.drawsBeforeStartLocation]
            )
        }

        // Bottom-right teal radial glow
        let tealColors = [
            NSColor(calibratedRed: 0.08, green: 0.44, blue: 0.56, alpha: 0.34).cgColor,
            NSColor(calibratedRed: 0.08, green: 0.44, blue: 0.56, alpha: 0.0).cgColor,
        ] as CFArray
        if let grad = CGGradient(colorsSpace: colorSpace, colors: tealColors, locations: [0, 1]) {
            ctx.drawRadialGradient(
                grad,
                startCenter: CGPoint(x: bounds.width * 0.90, y: bounds.height * 0.90),
                startRadius: 0,
                endCenter: CGPoint(x: bounds.width * 0.90, y: bounds.height * 0.90),
                endRadius: 380,
                options: [.drawsBeforeStartLocation]
            )
        }
    }
}

private final class HUDCardShadowView: NSView {
    private let cardRadius: CGFloat = 14

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let cardRect = bounds.insetBy(dx: 0, dy: 0)
        let path = NSBezierPath(roundedRect: cardRect, xRadius: cardRadius, yRadius: cardRadius)

        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -12),
            blur: 28,
            color: NSColor.black.withAlphaComponent(0.55).cgColor
        )
        NSColor(calibratedRed: 0.102, green: 0.116, blue: 0.148, alpha: 0.96).setFill()
        path.fill()
        ctx.restoreGState()
    }
}

private final class HUDCardView: NSView {
    override func layout() {
        super.layout()
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.16).cgColor
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let colors = [
            NSColor(calibratedRed: 0.122, green: 0.136, blue: 0.172, alpha: 0.96).cgColor,
            NSColor(calibratedRed: 0.092, green: 0.105, blue: 0.136, alpha: 0.97).cgColor,
        ] as CFArray
        if let grad = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0, 1]) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: 0, y: bounds.height),
                end: CGPoint(x: 0, y: 0),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }
    }
}

// MARK: - MainLoop / Rendering Helpers

@MainActor
private func pumpRunLoop(_ seconds: TimeInterval = 0.025) {
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
}

@MainActor
private func waitForSearchUpdate(
    viewModel: SearchViewModel,
    expectedQuery: String,
    previousElapsed: Double,
    previousCount: Int,
    timeout: TimeInterval = 2.0
) {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        pumpRunLoop(0.01)
        if expectedQuery.isEmpty {
            if !viewModel.matches.isEmpty || Date().addingTimeInterval(timeout - 0.12) < deadline {
                // For empty demo steps, we clear matches explicitly after the query resolves.
                break
            }
        } else if viewModel.elapsedMilliseconds != previousElapsed
            || viewModel.matches.count != previousCount
            || viewModel.query == expectedQuery
        {
            // Give the SwiftUI observation pass and AppKit text field one extra settle cycle.
            if viewModel.elapsedMilliseconds != previousElapsed || viewModel.matches.count != previousCount {
                break
            }
        }
    }
    pumpRunLoop(0.04)
}

@MainActor
private func captureView(_ view: NSView) -> CGImage? {
    view.layoutSubtreeIfNeeded()
    view.displayIfNeeded()

    let bounds = view.bounds
    guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else {
        return nil
    }
    view.cacheDisplay(in: bounds, to: rep)
    guard let rawImage = rep.cgImage else {
        return nil
    }

    let outWidth = Int(canvasWidth)
    let outHeight = Int(canvasHeight)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: outWidth,
        height: outHeight,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        return nil
    }
    ctx.interpolationQuality = .high
    ctx.draw(rawImage, in: CGRect(x: 0, y: 0, width: outWidth, height: outHeight))
    return ctx.makeImage()
}

private func writePNG(_ image: CGImage, to url: URL) throws {
    guard let dest = CGImageDestinationCreateWithURL(
        url as CFURL,
        UTType.png.identifier as CFString,
        1,
        nil
    ) else {
        throw NSError(domain: "RecordDemos", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to create PNG destination"])
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else {
        throw NSError(domain: "RecordDemos", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to finalize PNG"])
    }
}

private func writeGIF(frames: [(image: CGImage, duration: Double)], to url: URL) throws {
    guard let destination = CGImageDestinationCreateWithURL(
        url as CFURL,
        UTType.gif.identifier as CFString,
        frames.count,
        nil
    ) else {
        throw NSError(domain: "RecordDemos", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to create GIF destination"])
    }

    let gifProperties: [String: Any] = [
        kCGImagePropertyGIFDictionary as String: [
            kCGImagePropertyGIFLoopCount as String: 0,
        ],
    ]
    CGImageDestinationSetProperties(destination, gifProperties as CFDictionary)

    for frame in frames {
        let frameProperties: [String: Any] = [
            kCGImagePropertyGIFDictionary as String: [
                kCGImagePropertyGIFDelayTime as String: frame.duration,
                kCGImagePropertyGIFUnclampedDelayTime as String: frame.duration,
            ],
        ]
        CGImageDestinationAddImage(destination, frame.image, frameProperties as CFDictionary)
    }

    guard CGImageDestinationFinalize(destination) else {
        throw NSError(domain: "RecordDemos", code: 4, userInfo: [NSLocalizedDescriptionKey: "Failed to finalize GIF"])
    }
}

// MARK: - Entry Point

@main
struct DemoRecorder {
    @MainActor
    static func main() throws {
        let args = CommandLine.arguments
        guard args.count >= 5 else {
            fputs("Usage: record_demos <demo-home> <demo-apps> <db-path> <output-dir> [keyframe-dir]\n", stderr)
            exit(1)
        }

        let demoHome = args[1]
        let demoApps = args[2]
        let dbPath = args[3]
        let outputDir = URL(fileURLWithPath: args[4], isDirectory: true)
        let keyframeDir: URL? = (args.count >= 6 && !args[5].isEmpty)
            ? URL(fileURLWithPath: args[5], isDirectory: true)
            : nil

        let fm = FileManager.default
        try fm.createDirectory(at: outputDir, withIntermediateDirectories: true)
        if let keyframeDir {
            try fm.createDirectory(at: keyframeDir, withIntermediateDirectories: true)
        }

        // Boot real AppKit app without Dock icon or stealing focus.
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        // Isolated UserDefaults suite so user defaults are never touched.
        let suiteName = "scout.demo.\(UUID().uuidString)"
        guard let isolatedDefaults = UserDefaults(suiteName: suiteName) else {
            throw NSError(domain: "RecordDemos", code: 5, userInfo: [NSLocalizedDescriptionKey: "Failed to create isolated UserDefaults"])
        }
        defer {
            isolatedDefaults.removePersistentDomain(forName: suiteName)
        }

        // Real SearchEngine crawling the real anonymous disposable filesystem.
        let config = SearchConfig(
            roots: [demoApps, demoHome],
            excludedDirectoryNames: [".Trash"],
            excludedPathPrefixes: ["\(demoHome)/Library"],
            databasePath: dbPath,
            maxDepth: 6,
            maxIndexedItems: 500,
            enableVectorSearch: true
        )

        let crawler = APFSCrawler(config: config)
        let crawlResult = crawler.crawl()
        print("CRAWLED items=\(crawlResult.items.count) elapsed=\(String(format: "%.2f", crawlResult.elapsedMilliseconds))ms")

        let engine = try SearchEngine(config: config)
        try engine.indexItemsImmediately(crawlResult.items, embedSynchronously: true)
        print("INDEXED total=\(engine.trigramIndex.count) vectors=\(engine.vectorIndex.count)")

        // Warm up NLEmbedding and Accelerate paths for steady-state latency numbers.
        for warmQuery in ["txrt", "fierfox", "finances", "app:ter", "dir:fin", "file:arch"] {
            let sem = DispatchSemaphore(value: 0)
            Task.detached {
                _ = await engine.search(warmQuery, limit: 25)
                sem.signal()
            }
            while sem.wait(timeout: .now() + 0.005) == .timedOut {
                pumpRunLoop(0.005)
            }
        }

        let settings = ScoutSettings(userDefaults: isolatedDefaults)
        let iconCache = IconCache()
        let viewModel = SearchViewModel(engine: engine, settings: settings, iconCache: iconCache)
        viewModel.dismissedSpotlightBanner = true
        viewModel.dismissedAccessBanner = true
        viewModel.spotlightState = .availableForScout
        viewModel.totalIndexed = engine.trigramIndex.count
        viewModel.vectorIndexed = engine.vectorIndex.count
        viewModel.indexStatus = .idle(totalItems: engine.trigramIndex.count, vectorItems: engine.vectorIndex.count)

        var registeredSearchField: NSTextField?
        let hudView = SearchHUDView(viewModel: viewModel) { field in
            registeredSearchField = field
        }

        // Build offscreen dark-mode NSWindow hosting the REAL SearchHUDView.
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: canvasWidth, height: canvasHeight),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: .darkAqua)
        window.isOpaque = true
        window.backgroundColor = .black
        window.hasShadow = false
        window.setIsVisible(false)

        let backdrop = DemoBackdropView(frame: NSRect(x: 0, y: 0, width: canvasWidth, height: canvasHeight))
        backdrop.wantsLayer = true
        backdrop.appearance = NSAppearance(named: .darkAqua)
        window.contentView = backdrop

        let cardX = (canvasWidth - hudWidth) / 2
        let initialHeight = max(87, min(viewModel.desiredPanelHeight, hudMaxHeight))
        let shadowView = HUDCardShadowView(frame: NSRect(x: cardX, y: hudTopMargin, width: hudWidth, height: initialHeight))
        shadowView.wantsLayer = false
        backdrop.addSubview(shadowView)

        let cardView = HUDCardView(frame: NSRect(x: cardX, y: hudTopMargin, width: hudWidth, height: initialHeight))
        cardView.wantsLayer = true
        cardView.appearance = NSAppearance(named: .darkAqua)
        backdrop.addSubview(cardView)

        let hostingView = NSHostingView(rootView: hudView)
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        hostingView.sizingOptions = []
        hostingView.appearance = NSAppearance(named: .darkAqua)
        cardView.addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.topAnchor.constraint(equalTo: cardView.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: cardView.bottomAnchor),
            hostingView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: cardView.trailingAnchor),
        ])

        // Initial layout settle so registeredSearchField is wired up.
        backdrop.layoutSubtreeIfNeeded()
        pumpRunLoop(0.05)

        for scenario in scenarios {
            var frames: [(image: CGImage, duration: Double)] = []
            frames.reserveCapacity(scenario.steps.count)

            for step in scenario.steps {
                let prevElapsed = viewModel.elapsedMilliseconds
                let prevCount = viewModel.matches.count

                switch step.action {
                case let .query(q):
                    if q.isEmpty {
                        // Show crisp compact empty HUD between searches (just like initial launch).
                        viewModel.query = ""
                        pumpRunLoop(0.03)
                        // Ensure any in-flight empty-query search finishes before clearing preview list.
                        let sem = DispatchSemaphore(value: 0)
                        Task.detached {
                            try? await Task.sleep(nanoseconds: 25_000_000)
                            sem.signal()
                        }
                        while sem.wait(timeout: .now() + 0.005) == .timedOut {
                            pumpRunLoop(0.005)
                        }
                        viewModel.matches = []
                        viewModel.selectedIndex = 0
                        viewModel.elapsedMilliseconds = 0
                        if let field = registeredSearchField {
                            field.stringValue = ""
                            field.needsDisplay = true
                        }
                    } else {
                        viewModel.query = q
                        waitForSearchUpdate(
                            viewModel: viewModel,
                            expectedQuery: q,
                            previousElapsed: prevElapsed,
                            previousCount: prevCount
                        )
                        // Wait for deterministic engine search result on a detached task (never deadlocks MainActor).
                        final class SearchResultBox: @unchecked Sendable {
                            var response: SearchResponse?
                        }
                        let box = SearchResultBox()
                        let syncSem = DispatchSemaphore(value: 0)
                        Task.detached {
                            box.response = await engine.search(q, limit: 25)
                            syncSem.signal()
                        }
                        while syncSem.wait(timeout: .now() + 0.005) == .timedOut {
                            pumpRunLoop(0.005)
                        }
                        if let resp = box.response {
                            viewModel.matches = resp.matches
                            viewModel.selectedIndex = 0
                            viewModel.elapsedMilliseconds = resp.elapsedMilliseconds
                            viewModel.totalIndexed = resp.totalIndexed
                            viewModel.vectorIndexed = resp.vectorIndexed
                        }
                        if let field = registeredSearchField {
                            field.stringValue = q
                            field.needsDisplay = true
                        }
                    }

                case let .moveSelection(delta):
                    viewModel.moveSelection(delta: delta)
                    if let field = registeredSearchField {
                        field.stringValue = viewModel.query
                        field.needsDisplay = true
                    }
                }

                // Wait for icons/SwiftUI layout & resize HUD card anchored to top edge.
                let desiredHeight = max(87, min(viewModel.desiredPanelHeight, hudMaxHeight))
                let cardFrame = NSRect(x: cardX, y: hudTopMargin, width: hudWidth, height: desiredHeight)
                shadowView.frame = cardFrame
                cardView.frame = cardFrame
                cardView.layout()
                hostingView.needsLayout = true
                backdrop.needsDisplay = true
                pumpRunLoop(0.04)

                guard let cgImage = captureView(backdrop) else {
                    throw NSError(domain: "RecordDemos", code: 6, userInfo: [NSLocalizedDescriptionKey: "Failed to capture frame"])
                }
                frames.append((image: cgImage, duration: step.duration))

                if step.logBeat {
                    print("[\(scenario.label)] query=\"\(viewModel.query)\" sel=\(viewModel.selectedIndex) hits=\(viewModel.matches.count) elapsed=\(String(format: "%.2f", viewModel.elapsedMilliseconds))ms hudH=\(Int(desiredHeight))")
                    for (idx, m) in viewModel.matches.prefix(6).enumerated() {
                        let marker = idx == viewModel.selectedIndex ? ">" : " "
                        let parent = ((m.item.path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
                        print("  \(marker)#\(idx + 1) \(m.item.name) [\(m.matchSource.rawValue)] path=\(parent) score=\(String(format: "%.3f", m.score))")
                    }
                }

                if let keyframeName = step.keyframeName, let keyframeDir {
                    try writePNG(cgImage, to: keyframeDir.appendingPathComponent(keyframeName))
                }
            }

            let gifURL = outputDir.appendingPathComponent(scenario.filename)
            try writeGIF(frames: frames, to: gifURL)
            let totalDuration = frames.reduce(0) { $0 + $1.duration }
            print("WROTE \(gifURL.path) frames=\(frames.count) duration=\(String(format: "%.2f", totalDuration))s size=\(Int(canvasWidth))x\(Int(canvasHeight))")
        }

        viewModel.stop()
        _ = app
    }
}
SWIFT_EOF

echo "Compiling real ScoutApp HUD recorder..." >&2
swiftc \
    -O \
    -swift-version 6 \
    -I "$MODULE_DIR" \
    -Xcc -DACCELERATE_NEW_LAPACK \
    -Xcc -DACCELERATE_LAPACK_ILP64 \
    -framework Accelerate \
    -framework AppKit \
    -framework Combine \
    -framework CoreFoundation \
    -framework CoreGraphics \
    -framework CoreServices \
    -framework ImageIO \
    -framework NaturalLanguage \
    -framework ServiceManagement \
    -framework SwiftUI \
    -framework UniformTypeIdentifiers \
    -lsqlite3 \
    -parse-as-library \
    -o "$BIN_PATH" \
    "$REPO_ROOT/Sources/ScoutApp/IconCache.swift" \
    "$REPO_ROOT/Sources/ScoutApp/ScoutSettings.swift" \
    "$REPO_ROOT/Sources/ScoutApp/SpotlightHotkeyHelper.swift" \
    "$REPO_ROOT/Sources/ScoutApp/SearchViewModel.swift" \
    "$REPO_ROOT/Sources/ScoutApp/SearchHUDView.swift" \
    "$SWIFT_SRC" \
    "${OBJECT_FILES[@]}"

echo "Recording authentic ScoutApp HUD GIFs from disposable anonymous filesystem..." >&2
# Strip leading /private if present so NSHomeDirectory() matches APFSCrawler paths and abbreviatingWithTildeInPath produces ~/...
DEMO_HOME="${DEMO_HOME#/private}"
DEMO_APPS="${DEMO_APPS#/private}"
HOME="$DEMO_HOME" CFFIXED_USER_HOME="$DEMO_HOME" "$BIN_PATH" "$DEMO_HOME" "$DEMO_APPS" "$WORK_DIR/index.sqlite3" "$OUTPUT_DIR" "$KEYFRAME_DIR"
