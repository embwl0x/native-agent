#!/usr/bin/env bash
# Blueprint: | `script/install_app.sh` | Build, verify and install the Mac app and check replacement launch |
# Swift-native NativeAgent.app installer.
#
# NativeAgent.app owns its Swift runtime and uses SMAppService for login startup.
#
# Build, sign and verify the replacement before stopping the running app:
#   1. Build the Swift app bundle (build_and_run.sh --build-only: no kill,
#      no launch).
#   2. Copy the signed dist/NativeAgent.app → temp bundle next to ~/Applications.
#   3. Verify the transferred signature (--deep --strict).
#   4. Ask the running NativeAgent.app to quit and wait until it has settled and
#      gone. It is never killed; the wait names what it still owes. Its window
#      stays up, and runs from the previous bundle until the new one relieves it.
#   5. Atomically swap the temp bundle into ~/Applications/NativeAgent.app.
#      Between the old app being gone and the new one opening there are only
#      the renames, the registering and the opening.
#   6. Launch, read how the old app said it quit, and prove authenticated
#      chat/source readiness; only then, and once no window runs from it, delete
#      the previous bundle. Failed readiness retains the selected app and evidence.
#
# After this, you double-click ~/Applications/NativeAgent.app to start. The
# app stays in the menu bar.

set -euo pipefail
# Report the failing command and line.
trap 'echo "[install_app.sh] FAILED line $LINENO: $BASH_COMMAND" >&2' ERR

launch_receipt=""
for arg in "$@"; do
    case "$arg" in
        --force-checkout-switch)
            FORCE_CHECKOUT_SWITCH=1
            ;;
        --launch-receipt=*)
            launch_receipt="${arg#--launch-receipt=}"
            ;;
        --help|-h)
            cat <<'USAGE'
Usage:
  ./script/install_app.sh [--force-checkout-switch]

NativeAgent app bundles are Swift-native and use CoreML embeddings.

--force-checkout-switch allows reinstalling over an installed app whose
REPO_PATH stamp names a DIFFERENT live checkout (see the guard below).
USAGE
            exit 0
            ;;
        *)
            echo "[install_app.sh] ERROR: unknown argument: $arg" >&2
            exit 2
            ;;
    esac
done

launch_requested=0
finish_install() {
    local status="$1"
    if [[ -n "${TEMP_BUNDLE:-}" ]]; then
        if [[ -d "$APP_OLD" && ! -d "$APP_DEST" ]]; then
            echo "[install_app.sh] installation incomplete; previous artifact retained at $APP_OLD. Fix the selected install forward." >&2
        elif [[ -n "${KEEP_STAGED:-}" ]]; then
            echo "[install_app.sh] verified replacement kept at $TEMP_BUNDLE" >&2
        else
            rm -rf "$TEMP_BUNDLE" || true
        fi
    fi
    if [[ -n "$launch_receipt" && "$status" != 0 ]]; then
        if [[ "$launch_requested" == 0 ]]; then
            exit 78
        fi
        if [[ "$status" == 78 ]]; then
            exit 1
        fi
    fi
}
trap 'finish_install "$?"' EXIT

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/script/lib/development_bundle_validation.sh"
source "$ROOT/script/lib/build_source_inventory.sh"

APP_NAME="NativeAgent"
# The installed app is used for everyday conversations. Keep ordinary installs
# optimized; an explicit debug override remains available for debugger work.
export NATIVEAGENT_BUILD_CONFIG="${NATIVEAGENT_BUILD_CONFIG:-release}"
APP_DEST="$HOME/Applications/$APP_NAME.app"
FORCE_CHECKOUT_SWITCH="${FORCE_CHECKOUT_SWITCH:-0}"

# Installing always checks the live bundle's checkout before building its replacement.
nativeagent_require_installed_checkout "$APP_DEST" "$ROOT" "$FORCE_CHECKOUT_SWITCH" \
  "[install_app.sh]" "Reinstalling would repoint the live app's data root and bounce it."

"$ROOT/script/init_persona.sh"

# 1. Build without stopping or launching the app; keep it running until the replacement is signed and verified.
"$ROOT/script/build_and_run.sh" --build-only

# 2. Stage fresh bundle — copy to temp then mv for atomic swap
mkdir -p "$HOME/Applications"
DIST_BUNDLE="$ROOT/dist/$APP_NAME.app"
# The helper and its kit are one release; refuse an incomplete builder result
# before staging or touching the running installation.
if [[ ! -x "$DIST_BUNDLE/Contents/MacOS/NativeAgentSenseHost" \
   || ! -f "$DIST_BUNDLE/Contents/Resources/Senses/sense.js" \
   || ! -f "$DIST_BUNDLE/Contents/Resources/Senses/builtin.json" \
   || ! -f "$DIST_BUNDLE/Contents/Resources/abilities/turn.js" ]]; then
    echo "[install_app.sh] ERROR: built bundle is missing the Senses helper, authoring kit or seed turn part." >&2
    exit 1
fi
TEMP_BUNDLE="$(dirname "$APP_DEST")/.NativeAgent.app.tmp.$$"
APP_OLD="${APP_DEST}.old.$$"
trap 'exit 1' INT TERM HUP
rm -rf "$TEMP_BUNDLE"
cp -cR "$DIST_BUNDLE" "$TEMP_BUNDLE"
xattr -dr com.apple.quarantine "$TEMP_BUNDLE" 2>/dev/null || true

# Preserve the builder's version and provenance, including its internal-build
# suffix. Readiness must compare against those bytes, never a later Git HEAD.
INSTALL_SOURCE_REVISION="$(/usr/libexec/PlistBuddy -c 'Print :NativeAgentSourceRevision' "$TEMP_BUNDLE/Contents/Info.plist")"
INSTALL_SOURCE_CONTENT_ID="$(/usr/libexec/PlistBuddy -c 'Print :NativeAgentSourceContentID' "$TEMP_BUNDLE/Contents/Info.plist")"
if [[ "$INSTALL_SOURCE_CONTENT_ID" != "$(nativeagent_source_content_id "$ROOT")" ]] || \
   [[ "$(cat "$TEMP_BUNDLE/Contents/Resources/VERSION_SHA")" != "$INSTALL_SOURCE_REVISION" ]]; then
    echo "[install_app.sh] ERROR: builder provenance does not match the captured source; refusing installation." >&2
    exit 1
fi

nativeagent_assert_no_python_artifacts "$TEMP_BUNDLE" "[install_app.sh]" present install

# 3. Verify the builder's sealed bundle before atomic swap.
codesign --verify --deep --strict --verbose=2 "$TEMP_BUNDLE"

# A copy an earlier, interrupted install kept is superseded only now. Only this
# installer's own names, ending in its process number, are removed.
for staged in "$(dirname "$APP_DEST")"/.NativeAgent.app.tmp.*; do
    [[ -d "$staged" && "$staged" != "$TEMP_BUNDLE" && "${staged##*.}" =~ ^[0-9]+$ ]] || continue
    kill -0 "${staged##*.}" 2>/dev/null || rm -rf "$staged"
done

# Everything above operates on the temp bundle only; any failure up there
# exits nonzero with the running app untouched. The replacement bundle is now
# built, signed, and codesign-verified.

# 4. Quit any running app
# The app decides when it has settled. This waits for its process to go, however
# long that takes, and names what it still owes. Ctrl-C stops the wait and leaves
# the app and the staged replacement alone.
APP_EXECUTABLE_PATTERN="$(printf '%s' "$APP_DEST/Contents/MacOS/NativeAgentApp" | sed 's/[][\.^$*+?(){}|]/\\&/g')"
APP_PROCESS_PATTERN="$APP_EXECUTABLE_PATTERN([[:space:]].*)?"
APP_HELPER_PATTERN="^[0-9]+[[:space:]]+${APP_EXECUTABLE_PATTERN}[[:space:]]+--nativeagent-(install-helper|relaunch-after-exit)([[:space:]]|$)"
# The same executable also hosts detached helpers. They own installation or
# relaunch across app exit, so every quit/wait/stop selects only app-mode PIDs.
_nativeagent_app_pids() {
  local listed status=0
  listed="$(pgrep -flx "$APP_PROCESS_PATTERN")" || status=$?
  if (( status > 1 )); then
    echo "[install_app.sh] ERROR: the running processes could not be listed (pgrep exit $status)." >&2
    return 2
  fi
  { grep -Ev "$APP_HELPER_PATTERN" <<<"$listed" || true; } | awk 'NF { print $1 }'
}
APP_WINDOW="$APP_DEST/Contents/Helpers/NativeAgentFace.app/Contents/MacOS/NativeAgentFace"
_window_pids() { # the windows this user has open from the installed app
  pgrep -U "$(id -u)" -fx "$(printf '%s' "$APP_WINDOW" | sed 's/[][\.^$*+?(){}|]/\\&/g')([[:space:]].*)?" || [[ $? == 1 ]]
}
_replace_nothing() { # $1 = why
  KEEP_STAGED=1
  echo "[install_app.sh] ERROR: $1 Nothing was replaced; run the installer again." >&2
  exit 1
}
_started() { ps -o lstart= -p "$1" 2>/dev/null || true; } # $1 = pid
# Quit by PID so LaunchServices cannot resolve the request to a different bundle.
_request_quit() { # $1 = pid
  osascript -l JavaScript -e "ObjC.import('AppKit'); const app = \$.NSRunningApplication.runningApplicationWithProcessIdentifier($1); app.isNil() ? 'gone' : String(app.terminate)" || true
}
_quit_lines() { # $1 = pid, $2 = when it was asked
  /usr/bin/log show --start "$2" --style compact \
    --predicate "processIdentifier == $1 AND eventMessage BEGINSWITH \"[quit] \"" 2>/dev/null \
    | sed -n 's/^.*\[quit\] //p' || true
}
_still_owed() { # $1 = pid, $2 = when it was asked
  _quit_lines "$1" "$2" | awk '
    /^waiting on / { held[substr($0, 12)] = 1; next }
    /^drained / { delete held[substr($0, 9)] }
    END { for (name in held) { list = list (list ? ", " : "") name }; print list }'
}
_tell_owed() { # $1 = pid, $2 = when it was asked, $3 = when it started
  local owed
  owed="$(_still_owed "$1" "$2")"
  [[ "$(_started "$1")" == "$3" ]] || return 0
  echo "[install_app.sh] waiting for NativeAgent (pid $1) to settle: ${owed:-it has not said what it is waiting on}. Ctrl-C stops waiting and leaves it alone."
}
_tell_quits() { # reads the unified log, which takes seconds, so only once the new app is open
  local pid asked
  while read -r pid asked; do
    [[ -n "$pid" ]] || continue
    if _quit_lines "$pid" "$asked" </dev/null | grep -q '^resident work retired'; then
      echo "[install_app.sh] The previous NativeAgent (pid $pid) had settled when it quit."
    else
      echo "[install_app.sh] The previous NativeAgent (pid $pid) did not say it had settled. What it left open is read as the new one launches." >&2
    fi
  done <<<"$quits"
}
_leave_app_alone() {
  KEEP_STAGED=1
  echo >&2
  echo "[install_app.sh] stopped waiting. Nothing was replaced. NativeAgent (pid $app_pid) was asked to quit and is still settling; it closes by itself." >&2
  exit 1
}
quits=""
telling=""
app_pids="$(_nativeagent_app_pids)" || _replace_nothing "Whether NativeAgent is running is unknown."
for app_pid in $app_pids; do
  app_started="$(_started "$app_pid")"
  [[ -n "$app_started" ]] || continue
  trap _leave_app_alone INT TERM HUP
  quit_asked="$(date '+%Y-%m-%d %H:%M:%S')"
  taken="$(_request_quit "$app_pid")"
  if [[ "$taken" != true && "$(_started "$app_pid")" == "$app_started" ]]; then
    _replace_nothing "NativeAgent (pid $app_pid) did not take the request to quit (${taken:-no answer})."
  fi
  waited=0
  while [[ "$(_started "$app_pid")" == "$app_started" ]]; do
    sleep 0.2
    waited=$((waited + 1))
    if (( waited % 50 == 0 )) && ! { [[ -n "$telling" ]] && kill -0 "$telling" 2>/dev/null; }; then
      _tell_owed "$app_pid" "$quit_asked" "$app_started" &
      telling=$!
    fi
  done
  quits+="$app_pid $quit_asked"$'\n'
done
trap 'exit 1' INT TERM HUP
app_pids="$(_nativeagent_app_pids)" || _replace_nothing "Whether NativeAgent was opened again is unknown."
[[ -z "$app_pids" ]] || _replace_nothing "NativeAgent was opened again while this waited."
windows=""
window_pids="$(_window_pids)" || _replace_nothing "The windows of the installed app could not be listed."
for window_pid in $window_pids; do
  window_started="$(_started "$window_pid")"
  [[ -n "$window_started" ]] || continue
  windows+="$window_pid $window_started"$'\n'
done

# 5. Atomic swap.
if [ -d "$APP_DEST" ]; then
    mv "$APP_DEST" "$APP_OLD"
fi
mv "$TEMP_BUNDLE" "$APP_DEST"
TEMP_BUNDLE=""
# Staging is now installed. Keep the previous artifact for diagnosis until
# the selected app proves its authenticated runtime identity and chat readiness.
trap - ERR INT TERM HUP

# 6. Launch
# Register the bundle and issue one checked LaunchServices request.
# Bundle launches preserve macOS Accessibility/TCC attribution.
# Authenticated bridge readiness must prove chat is ready and the running
# content identity matches the replacement bundle.
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

_wait_for_nativeagent_launch() { # $1 = bounded seconds
  local deadline=$((SECONDS + $1))
  while [[ -z "$(_nativeagent_app_pids)" ]] && (( SECONDS < deadline )); do
    sleep 0.25
  done
  [[ -n "$(_nativeagent_app_pids)" ]]
}

_launch_nativeagent_bundle() {
  local open=(/usr/bin/open)
  # A window that still stands keeps the keys: the new one takes its place where it is.
  if [[ -n "$windows" ]]; then open+=(-g); fi
  "$LSREGISTER" -f "$APP_DEST" || return $?
  if [[ -n "$launch_receipt" ]]; then
    launch_requested=1
    "${open[@]}" "$APP_DEST" --args --nativeagent-launch-receipt "$launch_receipt" || return $?
  else
    "${open[@]}" "$APP_DEST" || return $?
  fi
  _wait_for_nativeagent_launch 30
}

echo
echo "Installed $APP_DEST"
INSTALL_LAUNCH_OK=0
if _launch_nativeagent_bundle; then
  INSTALL_LAUNCH_OK=1
else
  echo "[install_app.sh] LaunchServices could not start the replacement bundle; refusing a direct executable launch because it can lose macOS TCC attribution." >&2
fi
echo "Swift runtime install — verifying authenticated readiness and source identity..."
_verify_ready() {
  [[ "$INSTALL_LAUNCH_OK" == "1" ]] && "$ROOT/script/verify_installed_runtime_ready.sh" \
    "$APP_DEST" "$INSTALL_SOURCE_CONTENT_ID" 45
}
# No further launch or executable-version substitution follows failed readiness.
INSTALL_READY=0
if _verify_ready; then INSTALL_READY=1; fi
_tell_quits
if [[ "$INSTALL_READY" == "1" ]]; then
  APP_PID="$(_nativeagent_app_pids | tail -n 1 || true)"
  echo "OK — NativeAgentApp ready (pid=$APP_PID)."
  # Install receipts are opt-in via NA_INSTALL_RECEIPT and sent only after readiness.
  # Resolve the authenticated bridge address and token from its descriptor.
  if [ -n "${NA_INSTALL_RECEIPT:-}" ] && command -v jq >/dev/null 2>&1 \
      && source "$ROOT/script/lib/nativeagent_bridge.sh" && nativeagent_bridge_resolve; then
    # Send the receipt synchronously before the installer exits.
    curl -sS --max-time 30 -X POST "$BASE_URL/claude/message" \
      -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
      -d "$(jq -n --arg t "[install_app.sh] Install receipt, posted by the install script itself, not by a person: \
build $INSTALL_SOURCE_REVISION is running as pid $APP_PID." --arg s install_app.sh '{text:$t,sender:$s}')" \
      >/dev/null 2>&1 || true
  fi
  while IFS= read -r window; do
    window_pid="${window%% *}"
    window_started="${window#* }"
    [[ -n "$window_pid" && "$(_started "$window_pid")" == "$window_started" ]] || continue
    echo "[install_app.sh] waiting for the previous window (pid $window_pid) to hand over to the new one. Ctrl-C stops waiting and leaves $APP_OLD in place."
    while [[ "$(_started "$window_pid")" == "$window_started" ]]; do sleep 0.2; done
  done <<<"$windows"
  rm -rf "$APP_OLD" 2>/dev/null || true
  exit 0
fi

echo "[install_app.sh] replacement failed authenticated readiness verification." >&2
echo "[install_app.sh] selected app retained at $APP_DEST; launch/readiness evidence is above. Fix this build forward." >&2
[[ ! -d "$APP_OLD" ]] || echo "[install_app.sh] previous artifact retained for diagnosis at $APP_OLD (not launched)." >&2
exit 1
