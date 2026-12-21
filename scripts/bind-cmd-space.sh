#!/usr/bin/env bash
set -euo pipefail

DOMAIN="com.apple.symbolichotkeys"
PLIST_PATH="$HOME/Library/Preferences/${DOMAIN}.plist"
ACTIVATE_SETTINGS="/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings"

usage() {
    cat <<'EOF'
Usage: ./scripts/bind-cmd-space.sh <mode>

Manages macOS Spotlight's symbolic hotkey 64 (⌘ + Space).

Modes (exactly one required):
  --status     Read-only: report whether Spotlight owns ⌘ + Space
  --takeover   Disable Spotlight hotkey 64 and reload symbolic hotkeys
  --restore    Re-enable Spotlight hotkey 64 and reload symbolic hotkeys
  -h, --help   Show this help message
EOF
}

if [[ $# -ne 1 ]]; then
    usage >&2
    exit 1
fi

MODE="$1"

case "$MODE" in
    -h|--help)
        usage
        exit 0
        ;;
    --status|--takeover|--restore)
        ;;
    *)
        echo "Error: Unknown option: $MODE" >&2
        usage >&2
        exit 1
        ;;
esac

if [[ "$MODE" == "--status" ]]; then
    python3 - "$DOMAIN" "$PLIST_PATH" <<'PY'
import plistlib
import subprocess
import sys

domain, plist_path = sys.argv[1], sys.argv[2]
HOTKEY_ID = "64"
SPACE_KEY_CODE = 49
CMD_MASK = 1 << 20
RELEVANT_MASK = (1 << 17) | (1 << 18) | (1 << 19) | (1 << 20)  # shift|ctrl|opt|cmd


def load_root():
    try:
        proc = subprocess.run(
            ["defaults", "export", domain, "-"],
            capture_output=True,
            check=True,
        )
        if proc.stdout:
            data = plistlib.loads(proc.stdout)
            if isinstance(data, dict):
                return data
    except Exception:
        pass

    try:
        with open(plist_path, "rb") as f:
            data = plistlib.load(f)
            if isinstance(data, dict):
                return data
    except FileNotFoundError:
        return None
    except Exception as exc:
        print(f"error: unable to parse {plist_path}: {exc}", file=sys.stderr)
        sys.exit(2)

    return None


root = load_root()
hotkeys = root.get("AppleSymbolicHotKeys") if isinstance(root, dict) else None
entry = hotkeys.get(HOTKEY_ID) if isinstance(hotkeys, dict) else None

if not isinstance(entry, dict):
    print("Spotlight owns ⌘ + Space (symbolic hotkey 64 is unset / macOS default).")
    sys.exit(0)

enabled = entry.get("enabled", True)
if not bool(enabled):
    print("Spotlight hotkey 64 is disabled (⌘ + Space is available for Scout).")
    sys.exit(0)

value = entry.get("value")
params = value.get("parameters") if isinstance(value, dict) else None
if isinstance(params, list) and len(params) >= 3:
    key_code, mods = params[1], params[2]
    if isinstance(key_code, int) and isinstance(mods, int):
        if key_code != SPACE_KEY_CODE or (mods & RELEVANT_MASK) != CMD_MASK:
            print(
                f"Spotlight hotkey 64 is rebound (parameters={tuple(params)}); "
                "⌘ + Space is available for Scout."
            )
            sys.exit(0)

print(f"Spotlight owns ⌘ + Space (symbolic hotkey 64 enabled, parameters={tuple(params) if params else 'default'}).")
PY
    exit 0
fi

TMP_PLIST="$(mktemp)"
cleanup() {
    rm -f "$TMP_PLIST"
}
trap cleanup EXIT

TARGET_ENABLED="false"
if [[ "$MODE" == "--restore" ]]; then
    TARGET_ENABLED="true"
fi

python3 - "$DOMAIN" "$PLIST_PATH" "$TMP_PLIST" "$TARGET_ENABLED" <<'PY'
import os
import plistlib
import subprocess
import sys

domain, plist_path, out_path, enabled_str = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
enabled = enabled_str == "true"

DEFAULT_VALUE = {
    "parameters": [32, 49, 1048576],
    "type": "standard",
}

root = None
try:
    proc = subprocess.run(
        ["defaults", "export", domain, "-"],
        capture_output=True,
        check=True,
    )
    if proc.stdout:
        data = plistlib.loads(proc.stdout)
        if not isinstance(data, dict):
            raise SystemExit(f"Invalid root dictionary exported from {domain}")
        root = data
except subprocess.CalledProcessError:
    pass
except plistlib.InvalidFileException as exc:
    raise SystemExit(f"Unable to parse exported plist for {domain}: {exc}")

if root is None:
    if os.path.exists(plist_path):
        with open(plist_path, "rb") as f:
            root = plistlib.load(f)
        if not isinstance(root, dict):
            raise SystemExit(f"Invalid root dictionary in {plist_path}")
    else:
        root = {}

hotkeys = root.get("AppleSymbolicHotKeys")
if hotkeys is None:
    hotkeys = {}
elif not isinstance(hotkeys, dict):
    raise SystemExit("Invalid AppleSymbolicHotKeys dictionary")

if enabled:
    existing = hotkeys.get("64")
    if isinstance(existing, dict):
        existing["enabled"] = True
        existing.setdefault("value", dict(DEFAULT_VALUE))
        hotkeys["64"] = existing
    else:
        hotkeys["64"] = {"enabled": True, "value": dict(DEFAULT_VALUE)}
else:
    hotkeys["64"] = {"enabled": False, "value": dict(DEFAULT_VALUE)}

root["AppleSymbolicHotKeys"] = hotkeys

with open(out_path, "wb") as f:
    plistlib.dump(root, f, fmt=plistlib.FMT_BINARY)
PY

defaults import "$DOMAIN" "$TMP_PLIST"
defaults read "$DOMAIN" >/dev/null || true

if [[ ! -x "$ACTIVATE_SETTINGS" ]]; then
    echo "Error: activateSettings not found at $ACTIVATE_SETTINGS" >&2
    exit 1
fi
"$ACTIVATE_SETTINGS" -u

if [[ "$MODE" == "--takeover" ]]; then
    echo "Disabled Spotlight symbolic hotkey 64. ⌘ + Space is now available for Scout."
else
    echo "Restored Spotlight symbolic hotkey 64 (enabled = true)."
fi
