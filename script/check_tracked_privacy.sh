#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if ! command -v gitleaks >/dev/null 2>&1; then
    echo "[privacy] ERROR: gitleaks is required (brew install gitleaks)." >&2
    exit 1
fi

snapshot="$(mktemp -d "${TMPDIR:-/tmp}/nativeagent-tracked-privacy.XXXXXX")"
cleanup() { rm -rf "$snapshot"; }
trap cleanup EXIT

cd "$ROOT"
git ls-files --cached --others --exclude-standard --deduplicate -z |
  python3 -c '
import os, sys
for path in sys.stdin.buffer.read().split(b"\0"):
    if not path:
        continue
    try:
        os.lstat(path)
    except FileNotFoundError:
        continue
    sys.stdout.buffer.write(path + b"\0")
' | tar -cf - --no-recursion --null -T - | tar -xf - -C "$snapshot"

# Scan from inside the snapshot: gitleaks reports paths relative to the scanned
# directory, and the config's path allowlists are anchored to the repo root.
(cd "$snapshot" && gitleaks dir . --no-banner --redact -c "$ROOT/.gitleaks.toml")
echo "[privacy] tracked working tree is clean"
