#!/usr/bin/env bash

# nativeagent_sign_nested BUNDLE IDENTITY TIMESTAMP_ARG: everything inside but a
# widget, whose entitlements each caller makes. The host is signed after this.
nativeagent_sign_nested() {
  local contents="$1/Contents" root part
  local -a sign=(codesign --force --sign "$2" --options runtime "$3")
  root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)" || return 1
  for part in Helpers/NativeAgentFace.app/Contents/Frameworks/Sparkle.framework Helpers/NativeAgentFace.app \
    MacOS/nativeagent-link MacOS/NativeAgentChromeRelay MacOS/NativeAgentSenseHost Frameworks/Sparkle.framework; do
    [[ -e "$contents/$part" ]] || { echo "[sign] ERROR: the bundle has no $part" >&2; return 1; }
    case "$part" in
      *.framework) "${sign[@]}" --deep "$contents/$part" ;;
      *.app) "${sign[@]}" "$contents/$part" ;;
      */NativeAgentSenseHost) "${sign[@]}" --identifier "${part##*/}" \
        --entitlements "$root/Config/NativeAgentSenseHost.entitlements" "$contents/$part" ;;
      *) "${sign[@]}" --identifier "${part##*/}" "$contents/$part" ;;
    esac || return 1
  done
}
