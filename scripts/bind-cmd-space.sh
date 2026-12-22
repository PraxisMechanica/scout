#!/usr/bin/env bash
set -euo pipefail

DOMAIN="com.apple.symbolichotkeys"
PLIST_PATH="$HOME/Library/Preferences/${DOMAIN}.plist"
ACTIVATE_SETTINGS="/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings"

usage() {
    cat <<'EOF'
Usage: ./scripts/bind-cmd-space.sh <mode>

Manages macOS Spotlight's symbolic hotkey 64 (⌘ + Space ↔ ⌥ + Space).

Modes (exactly one required):
  --status     Read-only: report whether Spotlight owns ⌘ + Space, ⌥ + Space, or is disabled/custom
  --takeover   Swap Spotlight hotkey 64 to ⌥ + Space (keeps Spotlight usable) and reload
  --swap       Alias for --takeover
  --disable    Disable Spotlight hotkey 64 completely and reload
  --restore    Restore Spotlight hotkey 64 to ⌘ + Space and reload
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
    --status|--takeover|--swap|--disable|--restore)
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
OPT_MASK = 1 << 19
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
        masked = mods & RELEVANT_MASK
        if key_code == SPACE_KEY_CODE and masked == OPT_MASK:
            print(
                f"Spotlight is on ⌥ + Space (symbolic hotkey 64 enabled, parameters={tuple(params)}); "
                "⌘ + Space is available for Scout."
            )
            sys.exit(0)
        if key_code != SPACE_KEY_CODE or masked != CMD_MASK:
            print(
                f"Spotlight shortcut disabled / custom (parameters={tuple(params)}); "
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

ACTION="swap"
case "$MODE" in
    --takeover|--swap)
        ACTION="swap"
        ;;
    --disable)
        ACTION="disable"
        ;;
    --restore)
        ACTION="restore"
        ;;
esac

python3 - "$DOMAIN" "$PLIST_PATH" "$TMP_PLIST" "$ACTION" <<'PY'
import os
import plistlib
import subprocess
import sys

domain, plist_path, out_path, action = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]

CMD_SPACE_VALUE = {
    "parameters": [32, 49, 1048576],
    "type": "standard",
}
OPT_SPACE_VALUE = {
    "parameters": [32, 49, 524288],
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

if action == "swap":
    hotkeys["64"] = {"enabled": True, "value": dict(OPT_SPACE_VALUE)}
elif action == "disable":
    hotkeys["64"] = {"enabled": False, "value": dict(CMD_SPACE_VALUE)}
else:
    hotkeys["64"] = {"enabled": True, "value": dict(CMD_SPACE_VALUE)}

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

case "$ACTION" in
    swap)
        echo "Moved Spotlight symbolic hotkey 64 to ⌥ + Space. ⌘ + Space is now available for Scout."
        ;;
    disable)
        echo "Disabled Spotlight symbolic hotkey 64. ⌘ + Space is now available for Scout."
        ;;
    restore)
        echo "Restored Spotlight symbolic hotkey 64 to ⌘ + Space (enabled = true)."
        ;;
esac
