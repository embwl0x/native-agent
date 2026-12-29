#!/usr/bin/env bash
RELEASE_QUARANTINE_README=".QUARANTINE-DO-NOT-SHIP.txt"
RELEASE_QUARANTINE_MANIFEST_NAME=".QUARANTINE-MANIFEST"

# $1 — quarantine dir, $2 — human reason
release_quarantine_init() {
  local qdir="$1" reason="${2:-a release publish step is pending}"
  mkdir -p "$qdir" || return 1
  : > "$qdir/$RELEASE_QUARANTINE_MANIFEST_NAME" || return 1
  cat > "$qdir/$RELEASE_QUARANTINE_README" <<TXT
DO NOT SHIP ANYTHING IN THIS DIRECTORY.

Reason: $reason

Live verification has not completed. The tag and assets may already be public.
Check the tag, exact asset digests, Latest and the live feed before taking action.
Keep these bytes together. Do not rebuild or upload the feed by hand.
TXT
}

release_quarantine_register() {
  local qdir="$1" base="$2"
  printf '%s\n' "$base" >> "$qdir/$RELEASE_QUARANTINE_MANIFEST_NAME" || return 1
  printf '%s\n' "$qdir/$base"
}

release_quarantine_promote() {
  local qdir="$1" dest="$2" base manifest
  [[ -d "$dest" ]] || { echo "release_quarantine_promote: no destination dir $dest" >&2; return 1; }
  manifest="$qdir/$RELEASE_QUARANTINE_MANIFEST_NAME"
  if [[ ! -s "$manifest" ]]; then
    echo "release_quarantine_promote: nothing was registered for promotion" >&2
    return 1
  fi
  while IFS= read -r base; do
    [[ -n "$base" ]] || continue
    [[ -e "$qdir/$base" ]] || continue
    rm -rf "${dest:?}/$base"
    case "$base" in
      *.app|*.app.zip|*.dmg.zip) mv "$qdir/$base" "$dest/$base" || return 1 ;;
      *) cp -cp "$qdir/$base" "$dest/$base" || return 1 ;;
    esac
  done < "$manifest"
  rm -f "$manifest"
  rm -f "$qdir/$RELEASE_QUARANTINE_README"
  echo "Verified publication bytes retained in $qdir"
}
