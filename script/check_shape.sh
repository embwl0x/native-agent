#!/usr/bin/env bash
set -uo pipefail
cd "$(git rev-parse --show-toplevel)"
staged=0; [[ "${1:-}" == "--staged" ]] && staged=1
if (( staged )); then
  changed() { git diff --cached --name-only --diff-filter=AMR -- '*.swift'; }
  body() { git show ":$1"; }
  added() { git diff --cached -U0 --diff-filter=AMR -- '*.swift'; }
else
  git add -N . 2>/dev/null
  changed() { git diff HEAD --name-only --diff-filter=AMR -- '*.swift'; }
  body() { cat "$1"; }
  added() { git diff HEAD -U0 --diff-filter=AMR -- '*.swift'; }
fi
failed=0
while IFS= read -r file; do
  [[ -z "$file" ]] && continue
  lines="$(body "$file" | wc -l | tr -d ' ')"
  if (( lines > 1000 )); then
    echo "[shape] $file is $lines lines. Split it at its seam: move one facet to Owner+Facet.swift in the same folder, with its own // Blueprint: row." >&2
    failed=1
  fi
done < <(changed)
names="$(added | grep -E '^\+[^+]' | grep -nE '\b(User|Agent|Claude|Nova)\b' || true)"
if [[ -n "$names" ]]; then
  echo "[shape] Added Swift lines name a person. Product code says \"the agent\" and \"the user\"; a ruling's date belongs in the commit message:" >&2
  echo "$names" | cut -c1-200 >&2
  failed=1
fi
stray="$(added | grep -E '^\+[[:space:]]*//' | grep -vE '// (Blueprint:|swift-tools-version)' || true)"
if [[ -n "$stray" ]]; then
  echo "[shape] Swift carries no comments but its // Blueprint: row. Say it with a name or a type; the reason goes in the commit message:" >&2
  echo "$stray" | cut -c1-200 | head -40 >&2
  failed=1
fi
if (( ! staged )); then
  swift script/generate_architecture_blueprint.swift --check >&2 || failed=1
fi
(( failed )) && exit 1
echo "[shape] ok"
