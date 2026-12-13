#!/usr/bin/env bash

set -euo pipefail

HOST_NAME="com.nativeagent.chrome"
RELAY_PATH="$HOME/Applications/NativeAgent.app/Contents/MacOS/NativeAgentChromeRelay"
UNINSTALL=0
EXTENSION_ID=

while [[ $# -gt 0 ]]; do
  case "$1" in
    --relay)
      [[ $# -ge 2 ]] || { echo "missing value for --relay" >&2; exit 2; }
      RELAY_PATH="$2"
      shift 2
      ;;
    --extension-id)
      [[ $# -ge 2 && -n "$2" ]] || { echo "missing value for --extension-id" >&2; exit 2; }
      [[ -z "$EXTENSION_ID" ]] || { echo "only one --extension-id is supported" >&2; exit 2; }
      EXTENSION_ID="$2"
      shift 2
      ;;
    --uninstall)
      UNINSTALL=1
      shift
      ;;
    --help|-h)
      cat <<'USAGE'
Usage: ./script/install_chrome_native_host.sh [options]

Options:
  --relay ABSOLUTE_PATH       Relay executable inside NativeAgent.app.
  --extension-id ID           Require this exact extension id to match the relay.
  --uninstall                 Remove the registered native-host manifest.

The selected relay supplies the one permitted origin.
USAGE
      exit 0
      ;;
    *)
      echo "unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

MANIFEST_DIR="$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts"
MANIFEST_PATH="$MANIFEST_DIR/$HOST_NAME.json"

if [[ "$UNINSTALL" == "1" ]]; then
  if [[ -e "$MANIFEST_PATH" ]]; then
    rm -f -- "$MANIFEST_PATH"
    echo "Removed $MANIFEST_PATH"
  fi
  exit 0
fi

[[ "$RELAY_PATH" == /* ]] || { echo "relay path must be absolute" >&2; exit 2; }
[[ -f "$RELAY_PATH" && ! -L "$RELAY_PATH" && -x "$RELAY_PATH" ]] \
  || { echo "relay must be an executable regular file: $RELAY_PATH" >&2; exit 2; }
[[ "$RELAY_PATH" == *.app/Contents/MacOS/NativeAgentChromeRelay ]] \
  || { echo "relay must be inside an app's Contents/MacOS directory" >&2; exit 2; }
RELAY_CONTENTS="${RELAY_PATH%/MacOS/NativeAgentChromeRelay}"
OWNER_BUNDLE_ID="$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$RELAY_CONTENTS/Info.plist")"
[[ "$OWNER_BUNDLE_ID" =~ ^[A-Za-z0-9._-]+$ ]] \
  || { echo "relay app has no valid CFBundleIdentifier" >&2; exit 2; }

ALLOWED_ORIGIN="$(NATIVEAGENT_CHROME_SOCKET_PATH=/dev/null/chrome.sock "$RELAY_PATH" --print-allowed-origin)" \
  || { echo "relay could not report its supported extension origin: $RELAY_PATH" >&2; exit 2; }
[[ "$ALLOWED_ORIGIN" =~ ^chrome-extension://([a-p]{32})/$ ]] \
  || { echo "relay returned an invalid Chrome extension origin" >&2; exit 2; }
if [[ -n "$EXTENSION_ID" && "$EXTENSION_ID" != "${BASH_REMATCH[1]}" ]]; then
  echo "extension id does not match the relay's supported origin: $EXTENSION_ID" >&2
  exit 2
fi

mkdir -p "$MANIFEST_DIR"
chmod 0700 "$MANIFEST_DIR"
TEMP_MANIFEST="$(mktemp "$MANIFEST_DIR/.$HOST_NAME.XXXXXX")"
trap 'rm -f -- "$TEMP_MANIFEST"' EXIT

/usr/bin/plutil -create xml1 "$TEMP_MANIFEST"
/usr/bin/plutil -insert name -string "$HOST_NAME" "$TEMP_MANIFEST"
/usr/bin/plutil -insert description -string "NativeAgent Chrome transport relay" "$TEMP_MANIFEST"
/usr/bin/plutil -insert path -string "$RELAY_PATH" "$TEMP_MANIFEST"
/usr/bin/plutil -insert type -string "stdio" "$TEMP_MANIFEST"
/usr/bin/plutil -insert nativeagent_bundle_id -string "$OWNER_BUNDLE_ID" "$TEMP_MANIFEST"
/usr/bin/plutil -insert allowed_origins -json '[]' "$TEMP_MANIFEST"
/usr/bin/plutil -insert allowed_origins.0 -string "$ALLOWED_ORIGIN" "$TEMP_MANIFEST"

/usr/bin/plutil -convert json "$TEMP_MANIFEST"
chmod 0600 "$TEMP_MANIFEST"
mv -f -- "$TEMP_MANIFEST" "$MANIFEST_PATH"
trap - EXIT

echo "Installed $MANIFEST_PATH"
