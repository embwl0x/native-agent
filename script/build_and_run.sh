#!/usr/bin/env bash
# Blueprint: | `script/build_and_run.sh` | Build and sign a development app in dist and optionally launch it |
set -euo pipefail
# Report the failing command and line.
trap 'echo "[build_and_run.sh] FAILED line $LINENO: $BASH_COMMAND" >&2' ERR

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/provisioning_profile_contract.sh
source "$ROOT/script/lib/provisioning_profile_contract.sh"
# shellcheck source=lib/nested_signing.sh
source "$ROOT/script/lib/nested_signing.sh"
# shellcheck source=lib/development_bundle_signing.sh
source "$ROOT/script/lib/development_bundle_signing.sh"
source "$ROOT/script/lib/development_bundle_validation.sh"
source "$ROOT/script/lib/build_source_inventory.sh"
source "$ROOT/script/lib/embedding_model_contract.sh"
source "$ROOT/script/lib/stamp_bundle.sh"
APP_NAME="NativeAgent"
PRODUCT="NativeAgentApp"
FORCE_CHECKOUT_SWITCH=0
MODE=""
for arg in "$@"; do
  case "$arg" in
    --force-checkout-switch)
      FORCE_CHECKOUT_SWITCH=1
      ;;
    --build-only)
      if [[ -n "$MODE" ]]; then
        echo "[build_and_run.sh] ERROR: too many arguments: $*" >&2
        echo "Usage: ./script/build_and_run.sh [--build-only] [--force-checkout-switch]" >&2
        exit 2
      fi
      MODE="$arg"
      ;;
    *)
      echo "[build_and_run.sh] ERROR: unknown argument: $arg" >&2
      echo "Usage: ./script/build_and_run.sh [--build-only] [--force-checkout-switch]" >&2
      exit 2
      ;;
  esac
done

# Build-only never moves the live app, so it is exempt from the shared checkout guard.
INSTALLED_APP_BUNDLE="$HOME/Applications/$APP_NAME.app"
if [[ "$MODE" != "--build-only" ]]; then
  nativeagent_require_installed_checkout "$INSTALLED_APP_BUNDLE" "$ROOT" "$FORCE_CHECKOUT_SWITCH" \
    "[build_and_run.sh]" "Quit+launch from here would bounce the live app and repoint its data root."
fi

# A Codex/agent workspace sandbox cannot register an AppKit process. Launching
# dist/NativeAgent.app there aborts in _RegisterApplication and macOS later
# shows User a misleading "quit unexpectedly" dialog even though the installed
# app never stopped. Codex may build the dist bundle, and install_app.sh uses
# --build-only before launching the installed copy outside this path.
if [[ "${CODEX_SHELL:-0}" == "1" && "$MODE" != "--build-only" ]]; then
  echo "[build_and_run.sh] refusing GUI launch mode '${MODE:-default}' from a Codex shell." >&2
  echo "[build_and_run.sh] Use ./script/install_app.sh, then verify ~/Applications/NativeAgent.app through the authenticated bridge." >&2
  exit 2
fi

LOCAL_ENV="$ROOT/local/nativeagent.local.env"
if [[ -f "$LOCAL_ENV" ]]; then
  # Local Apple/iCloud identifiers are intentionally gitignored.
  # shellcheck source=/dev/null
  source "$LOCAL_ENV"
fi
NATIVEAGENT_MAC_BUNDLE_ID="${NATIVEAGENT_MAC_BUNDLE_ID:-io.github.embwl0x.nativeagent.mac}"
NATIVEAGENT_ICLOUD_CONTAINER_ID="${NATIVEAGENT_ICLOUD_CONTAINER_ID:-iCloud.io.github.embwl0x.nativeagent}"
NATIVEAGENT_MOBILE_SOURCE_KEY="${NATIVEAGENT_MOBILE_SOURCE_KEY:-mobile_app}"
NATIVEAGENT_DEVICE_SYNC="${NATIVEAGENT_DEVICE_SYNC:-cloudkit}"
NATIVEAGENT_RELEASE_PAGE_URL="${NATIVEAGENT_RELEASE_PAGE_URL:-https://github.com/embwl0x/native-agent/releases}"

# Select the product and signing contract before the one compile. The ordinary
# local product is the host app; embedding a widget is an explicit selection.
trap '[[ -z "${NATIVEAGENT_SIGNING_WORK:-}" ]] || rm -rf "$NATIVEAGENT_SIGNING_WORK"' EXIT
nativeagent_prepare_development_signing "$ROOT" "$NATIVEAGENT_MAC_BUNDLE_ID" "[sign]"
ruby "$ROOT/script/sync_build_declarations.rb" --generate "$NATIVEAGENT_PRODUCT"

mkdir -p "$ROOT/.runtime" "$ROOT/dist"

# bge-large-en-v1.5 is the one embedding model. It is too big for git,
# so the build copies it from
# extras/embedding/ in the checkout (gitignored; embedding.json + the model +
# vocab it names) into Contents/Resources/embedding/. The runtime re-embeds
# an older vector space through the existing epoch mechanism.
EMBEDDING_MODEL_DIR="${NATIVEAGENT_EMBEDDING_MODEL_DIR:-$ROOT/extras/embedding}"
case "${NATIVEAGENT_EMBEDDING_DISTRIBUTION:-bundled}" in
  separate-download|bundled) ;;
  *) echo '[build_and_run.sh] ERROR: embedding distribution must be separate-download or bundled' >&2; exit 2 ;;
esac
# Bundled builds require their own complete model, independent of a user's
# mutable data root. The assembly owner validates the manifest and resources.
if [[ "${NATIVEAGENT_EMBEDDING_DISTRIBUTION:-bundled}" == bundled && ! -f "$EMBEDDING_MODEL_DIR/embedding.json" ]]; then
  NATIVEAGENT_EMBEDDING_MODEL_DIR="$EMBEDDING_MODEL_DIR" "$ROOT/script/fetch_embedding_model.sh"
fi
if [[ "${NATIVEAGENT_EMBEDDING_DISTRIBUTION:-bundled}" == bundled ]]; then
  nativeagent_require_embedding_model "$EMBEDDING_MODEL_DIR"
else
  [[ -r "${NATIVEAGENT_EMBEDDING_DOWNLOAD_MANIFEST:-}" ]] || {
    echo '[embedding] separate-download requires NATIVEAGENT_EMBEDDING_DOWNLOAD_MANIFEST' >&2; exit 1;
  }
fi

# Swift packages select whole-module builds through -Owholemodule, independently
# of the project's compilation mode. Override both only in this local builder.
case "${NATIVEAGENT_BUILD_CONFIG:-debug}" in
  debug) XCODE_CONFIG=Debug; SWIFT_OPT=-Onone ;;
  release) XCODE_CONFIG=Release; SWIFT_OPT=-O ;;
  *)
    echo "[build_and_run.sh] ERROR: NATIVEAGENT_BUILD_CONFIG must be debug or release" >&2
    exit 2
    ;;
esac

# The bundle is Xcode's (project.yml): Info.plist, resources, the Chrome
# payload, helpers in Contents/MacOS, Sparkle in Contents/Frameworks and the
# generated Metadata.appintents. The local identity overrides reach it as build
# settings (they outrank the xcconfig defaults).
# nativeagent_stamp_bundle below writes VERSION, the source identity, the docs,
# the model and REPO_PATH into the staged copy.
# Xcode does not sign here: nativeagent_sign_development_bundle below is the
# one signing owner, so local/NativeAgent.xcconfig signing settings and
# the selected signing mode cannot disagree with it.
# Development builds consume the reviewed dependency pins; deliberate updates
# belong in an explicit package-update workflow. The running app is not
# touched until the POINT OF NO RETURN below (DOWNTIME GUARD 2026-07-02).
DERIVED_DATA="$ROOT/DerivedData"
BUILD_SOURCE_CONTENT_ID="$(nativeagent_source_content_id "$ROOT")"
# A build that never finished leaves files compiled against older types, and an
# incremental compile does not look at those again. BUILD_BEFORE is the state it
# started from: still there means unfinished, so this build starts from it.
BUILD_BEFORE="$DERIVED_DATA/Build.before"
if [[ -d "$BUILD_BEFORE" ]]; then
  rm -rf "$DERIVED_DATA/Build"
  mv "$BUILD_BEFORE" "$DERIVED_DATA/Build"
fi
mkdir -p "$DERIVED_DATA/Build"
# clonefile copies the whole folder in one step; cp -c takes ten times as long.
ruby -rfiddle -e 'exit Fiddle::Function.new(Fiddle.dlopen(nil)["clonefile"],
  [Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP, Fiddle::TYPE_INT], Fiddle::TYPE_INT).call(*ARGV, 0) == 0' \
  "$DERIVED_DATA/Build" "$BUILD_BEFORE"
compile_start=$SECONDS
xcodebuild -quiet \
  -project "$ROOT/$APP_NAME.xcodeproj" -scheme "$APP_NAME" -configuration "$XCODE_CONFIG" \
  -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$DERIVED_DATA" \
  -onlyUsePackageVersionsFromResolvedFile -skipPackageUpdates -IDEBuildingContinueBuildingAfterErrors=YES \
  ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO \
  SWIFT_COMPILATION_MODE=singlefile SWIFT_OPTIMIZATION_LEVEL="$SWIFT_OPT" \
  SWIFT_ENABLE_INCREMENTAL_COMPILATION=YES SWIFT_ENABLE_BATCH_MODE=YES \
  DEBUG_INFORMATION_FORMAT=dwarf \
  NATIVEAGENT_MAC_BUNDLE_ID="$NATIVEAGENT_MAC_BUNDLE_ID" \
  NATIVEAGENT_MAC_WIDGET_BUNDLE_ID="${NATIVEAGENT_MAC_WIDGET_BUNDLE_ID:-$NATIVEAGENT_MAC_BUNDLE_ID.widget}" \
  NATIVEAGENT_MAC_APP_GROUP_ID="${NATIVEAGENT_MAC_APP_GROUP_ID:-group.$NATIVEAGENT_MAC_BUNDLE_ID}" \
  NATIVEAGENT_ICLOUD_CONTAINER_ID="$NATIVEAGENT_ICLOUD_CONTAINER_ID" \
  NATIVEAGENT_MOBILE_SOURCE_KEY="$NATIVEAGENT_MOBILE_SOURCE_KEY" \
  NATIVEAGENT_DEVICE_SYNC="$NATIVEAGENT_DEVICE_SYNC" \
  NATIVEAGENT_RELEASE_PAGE_URL="$NATIVEAGENT_RELEASE_PAGE_URL" \
  build
rm -rf "$BUILD_BEFORE"
compile_end=$SECONDS
BUILT_APP="$DERIVED_DATA/Build/Products/$XCODE_CONFIG/$NATIVEAGENT_PRODUCT/$APP_NAME.app"
[[ "$(nativeagent_source_content_id "$ROOT")" == "$BUILD_SOURCE_CONTENT_ID" ]] \
  || { echo '[build_and_run.sh] ERROR: source content moved during compilation.' >&2; exit 1; }

# Stage + sign into a TEMP bundle and only swap it into dist/NativeAgent.app
# after the shared signing owner passes deep verification. Every fallible step
# (provisioning checks, codesign, verification) therefore runs while the
# previous dist bundle — and the running app — are still intact; a failure
# anywhere exits nonzero with nothing killed and nothing half-replaced.
BUNDLE_FINAL="$ROOT/dist/$APP_NAME.app"
APP_PROCESS_PATTERN="$(printf '%s' "$BUNDLE_FINAL/Contents/MacOS/$PRODUCT" | sed 's/[][\.^$*+?(){}|]/\\&/g')([[:space:]].*)?"
BUNDLE="$ROOT/dist/.$APP_NAME.app.staging.$$"
rm -rf "$BUNDLE"
# Sweep the staging dir on any exit; cleared after the swap below (once the
# mv lands, $BUNDLE is reassigned to the final path — this trap must be gone
# by then or it would delete the freshly installed bundle).
trap 'rm -rf "$ROOT/dist/.$APP_NAME.app.staging.$$" "$NATIVEAGENT_SIGNING_WORK"' EXIT
ditto "$BUILT_APP" "$BUNDLE"
NATIVEAGENT_STAMP_REPO_PATH=YES \
  nativeagent_stamp_bundle "$BUNDLE" "$ROOT" "$BUILD_SOURCE_CONTENT_ID" "$EMBEDDING_MODEL_DIR"
if [[ -d "$BUNDLE/Contents/Resources/embedding" ]]; then
  echo "[embedding] staged $(basename "$EMBEDDING_MODEL_DIR") ($(du -sh "$BUNDLE/Contents/Resources/embedding" | cut -f1))"
fi
xattr -dr com.apple.quarantine "$BUNDLE" 2>/dev/null || true

nativeagent_assert_no_python_artifacts "$BUNDLE" "[swift-native]" staged app

# Sign the finished development bundle before either launch or installation.
nativeagent_sign_development_bundle "$BUNDLE" "$ROOT" "$NATIVEAGENT_MAC_BUNDLE_ID" "[sign]"
rm -rf "$NATIVEAGENT_SIGNING_WORK"

if [[ "$MODE" != "--build-only" ]]; then
  # Match the app's duplicate-instance rule: same bundle ID, current login session.
  staged_bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$BUNDLE/Contents/Info.plist")"
  matching_app_pids="$(/usr/bin/osascript -l JavaScript - "$staged_bundle_id" <<'JAVASCRIPT'
ObjC.import('AppKit');
function run(argv) {
  const apps = $.NSRunningApplication.runningApplicationsWithBundleIdentifier(argv[0]);
  const pids = [];
  for (let i = 0; i < apps.count; i++) {
    const app = apps.objectAtIndex(i);
    if (!app.isTerminated) pids.push(app.processIdentifier);
  }
  return pids.join('\n');
}
JAVASCRIPT
)"
  for app_pid in $matching_app_pids; do
    if ! pgrep -fx "$APP_PROCESS_PATTERN" | grep -qx "$app_pid"; then
      echo "[build_and_run.sh] ERROR: $PRODUCT (pid $app_pid) is running outside $BUNDLE_FINAL." >&2
      echo "[build_and_run.sh] Use ./script/install_app.sh to replace the installed app." >&2
      exit 1
    fi
  done
  for app_pid in $matching_app_pids; do
    /usr/bin/osascript -l JavaScript -e "ObjC.import('AppKit'); \$.NSRunningApplication.runningApplicationWithProcessIdentifier($app_pid).terminate"
  done
  for app_pid in $matching_app_pids; do
    echo "[build_and_run.sh] Waiting for NativeAgentApp (pid $app_pid) to exit; Ctrl-C cancels."
    /usr/bin/caffeinate -w "$app_pid"
  done
fi

# Retain the prior artifact until the selected bundle lands. A failed move
# reports both paths for forward repair; it never restores a prior version.
BUNDLE_OLD="$BUNDLE_FINAL.old.$$"
rm -rf "$BUNDLE_OLD"
trap '
  echo "[build_and_run.sh] incomplete promotion: selected staging bundle at $BUNDLE; previous artifact at $BUNDLE_OLD" >&2
' EXIT
if [[ -d "$BUNDLE_FINAL" ]]; then
  mv "$BUNDLE_FINAL" "$BUNDLE_OLD"
fi
mv "$BUNDLE" "$BUNDLE_FINAL"
trap - EXIT
rm -rf "$BUNDLE_OLD"
BUNDLE="$BUNDLE_FINAL"
echo "[local $XCODE_CONFIG] prepare ${compile_start}s, xcodebuild $((compile_end - compile_start))s, verify and stage $((SECONDS - compile_end))s, total ${SECONDS}s"

case "$MODE" in
  --build-only)
    # install_app.sh path: bundle is built, signed, and codesign-verified;
    # no process was killed and nothing is launched. The installer owns the
    # quit → swap → relaunch sequence after proving its own signed copy.
    echo "Built + signed $BUNDLE (--build-only: no kill, no launch)"
    ;;
  *)
    /usr/bin/open -n "$BUNDLE"
    echo "Launched $BUNDLE"
    ;;
esac
