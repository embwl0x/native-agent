#!/usr/bin/env bash
# check_shape.sh [--staged]: the shape of the Swift you changed. Reads only; never touches the index.
set -uo pipefail
cd "$(git rev-parse --show-toplevel)"
staged="${1:-}"
python3 - "$staged" <<'PY'
import os, re, subprocess, sys
staged = sys.argv[1] == "--staged"
def git(*a): return subprocess.run(["git", *a], capture_output=True, text=True, errors="replace", check=True).stdout
diff = git("diff", *(["--cached"] if staged else ["HEAD"]), "-U0", "--no-color", "--no-ext-diff", "--diff-filter=AMR", "--", "*.swift")
added, path, line = [], None, 0
for s in diff.split("\n"):
    if s.startswith("+++ "): path = s[6:]
    elif s.startswith("@@"): line = int(re.search(r"\+(\d+)", s).group(1))
    elif s.startswith("+") and path: added.append((path, line, s[1:])); line += 1
changed = {p for p, _, _ in added}
if not staged:
    for p in git("ls-files", "-o", "--exclude-standard", "--", "*.swift").split("\n"):
        if p:
            changed.add(p)
            added += [(p, i, s) for i, s in enumerate(open(p, encoding="utf-8").read().split("\n"), 1)]
names = "script/private_names.txt"
who = "|".join(open(names).read().split()) if os.path.isfile(names) else None
bad = []
for p in sorted(changed):
    n = (git("show", f":{p}") if staged else open(p, encoding="utf-8").read()).count("\n")
    if n > 1000: bad.append(f"{p}  {n} lines. Split it at its seam: one facet to Owner+Facet.swift in the same folder, with its own // Blueprint: row.")
for p, i, s in added:
    if who and re.search(rf"\b({who})\b", s): bad.append(f"{p}:{i}  names a person. Code says \"the agent\" and \"the user\": {s.strip()[:160]}")
    if re.match(r"\s*//(?! (Blueprint:|swift-tools-version))", s): bad.append(f"{p}:{i}  a comment. Swift carries only its // Blueprint: row; the reason goes in the commit message: {s.strip()[:160]}")
for b in bad[:60]: print("[shape] " + b, file=sys.stderr)
if len(bad) > 60: print(f"[shape] and {len(bad) - 60} more", file=sys.stderr)
sys.exit(bool(bad))
PY
failed=$?
if [[ -z "$staged" ]]; then
  swift script/generate_architecture_blueprint.swift --check >&2 || failed=1
fi
(( failed )) && exit 1
echo "[shape] ok"
