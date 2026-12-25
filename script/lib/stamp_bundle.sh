#!/usr/bin/env bash
# Writes version, source identity, bundled docs and the embedding model into a
# staged app, before signing. The compile holds none of it, so an unchanged tree
# has nothing to rebuild.
#
#   NATIVEAGENT_STAMP_REPO_PATH=YES   development: name the checkout that owns data/
#   NATIVEAGENT_RELEASE_BUILD=YES     release: write the updater claims
#   NATIVEAGENT_BUILD_SHORT_VERSION   the short version when it is not VERSION-dev.sha
nativeagent_stamp_bundle() (
  set -euo pipefail
  local bundle="$1" root="$2" content_id="$3" model="${4:-}"
  local plist="$bundle/Contents/Info.plist" res="$bundle/Contents/Resources"
  local face="$bundle/Contents/Helpers/NativeAgentFace.app/Contents/Info.plist"
  local plugins="$bundle/Contents/PlugIns" extension group info
  local widget="$plugins/NativeAgentWidget.appex"
  local -a plists=("$plist" "$face")
  shopt -s nullglob dotglob nocaseglob
  for extension in "$plugins"/*.appex; do
    [[ "$NATIVEAGENT_PRODUCT" == host-with-widget && "$extension" == "$widget" && ! -L "$extension" ]] || {
      echo "[stamp] Unexpected extension for $NATIVEAGENT_PRODUCT: $extension" >&2; exit 1;
    }
  done
  if [[ "$NATIVEAGENT_PRODUCT" == host-with-widget ]]; then
    [[ -d "$widget" && -f "$widget/Contents/Info.plist" && -x "$widget/Contents/MacOS/NativeAgentWidget" ]] || {
      echo '[stamp] Missing or incomplete embedded NativeAgentWidget.appex' >&2; exit 1;
    }
    group="${NATIVEAGENT_MAC_APP_GROUP_ID:-group.$NATIVEAGENT_MAC_BUNDLE_ID}"
    for info in "$plist" "$widget/Contents/Info.plist"; do
      [[ "$(plutil -extract NativeAgentMacAppGroupID raw -expect string -o - "$info")" == "$group" ]] || {
        echo "[stamp] Wrong or missing App Group in $info" >&2; exit 1;
      }
    done
    plists+=("$widget/Contents/Info.plist")
  elif /usr/libexec/PlistBuddy -c 'Print :NativeAgentMacAppGroupID' "$plist" >/dev/null 2>&1; then
    echo '[stamp] Unexpected widget App Group in host' >&2; exit 1
  fi
  local version revision sha dirty=false suffix="" short_version version_plist key
  version="$(tr -d '[:space:]' < "$root/VERSION")"
  revision="$(git -C "$root" rev-parse HEAD 2>/dev/null || echo unknown)"
  sha="${revision:0:8}"
  [[ "$sha" =~ ^[0-9a-f]{8}$ ]] || sha="nogit"
  if [[ -n "$(git -C "$root" status --porcelain --untracked-files=normal 2>/dev/null || true)" ]]; then
    dirty=true; suffix=".dirty"
  fi
  short_version="${NATIVEAGENT_BUILD_SHORT_VERSION:-$version-dev.$sha$suffix}"
  for version_plist in "${plists[@]}"; do
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $version" \
      -c "Set :CFBundleShortVersionString $short_version" "$version_plist"
  done
  # The generated plist names the window's app after its product; the menu bar reads this name.
  /usr/libexec/PlistBuddy -c "Set :CFBundleName NativeAgent" "$face"
  /usr/libexec/PlistBuddy -c "Set :NativeAgentSourceRevision $revision" \
    -c "Set :NativeAgentSourceContentID $content_id" \
    -c "Set :NativeAgentSourceDirty $dirty" "$plist"
  cp "$root/VERSION" "$res/VERSION"
  printf '%s\n' "$revision" > "$res/VERSION_SHA"

  for key in SUPublicEDKey SUFeedURL NativeAgentUpdateFeedPublished SUEnableAutomaticChecks; do
    /usr/libexec/PlistBuddy -c "Delete :$key" "$plist" >/dev/null 2>&1 || true
  done
  if [[ "${NATIVEAGENT_RELEASE_BUILD:-NO}" == YES ]]; then
    /usr/libexec/PlistBuddy \
      -c "Add :SUPublicEDKey string ${NATIVEAGENT_SPARKLE_PUBLIC_KEY:-}" \
      -c "Add :NativeAgentUpdateFeedPublished bool $NATIVEAGENT_UPDATE_FEED_PUBLISHED" \
      -c "Add :SUEnableAutomaticChecks bool $NATIVEAGENT_UPDATE_FEED_PUBLISHED" "$plist"
    if [[ -n "${NATIVEAGENT_SPARKLE_FEED_URL:-}" ]]; then
      /usr/libexec/PlistBuddy -c "Add :SUFeedURL string $NATIVEAGENT_SPARKLE_FEED_URL" "$plist"
    fi
  fi

  rm -rf "$res/docs"
  mkdir -p "$res/docs/release-notes"
  cp "$root/docs/data-bounds.md" "$root/docs/IMAGE_GENERATION.md" "$res/docs/"
  find "$root/docs/release-notes" -maxdepth 1 -type f -name '*.md' -exec cp {} "$res/docs/release-notes/" \;

  rm -rf "$res/embedding"
  rm -f "$res/embedding-download.json" "$res/REPO_PATH"
  if [[ "${NATIVEAGENT_STAMP_REPO_PATH:-NO}" == YES ]]; then
    printf '%s\n' "$root" > "$res/REPO_PATH"
    if [[ "${NATIVEAGENT_EMBEDDING_DISTRIBUTION:-bundled}" == separate-download ]]; then
      jq -e '.schema_version == 1 and (.sha256 | test("^[0-9a-f]{64}$"))
        and (.byte_length | type == "number" and . > 0)
        and (.url | startswith("https://")) and .archive_root == "embedding"' \
        "$NATIVEAGENT_EMBEDDING_DOWNLOAD_MANIFEST" >/dev/null
      cp "$NATIVEAGENT_EMBEDDING_DOWNLOAD_MANIFEST" "$res/embedding-download.json"
    else
      nativeagent_pack_embedding_model "$model" "$res/embedding"
    fi
  fi
)
