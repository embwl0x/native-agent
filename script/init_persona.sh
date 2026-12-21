#!/usr/bin/env bash
# script/init_persona.sh — first-run folders for a checkout.
#
# Called by install_app.sh. The agent's self is born in its mind at setup
# (memory/memory.sqlite); this script writes no persona document.
#
# Behavior (idempotent — safe to re-run):
#   1. Ensure data/ exists (mkdir -p)
#   2. Ensure workspace/ exists (mkdir -p)

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DATA_DIR="$ROOT/data"
WORKSPACE_DIR="$ROOT/workspace"

_log() { echo "[init_persona] $*"; }

# 1. data/ directory
if [ ! -d "$DATA_DIR" ]; then
    mkdir -p "$DATA_DIR"
    _log "Created data/ directory."
else
    _log "data/ already exists — skipping."
fi

# 2. workspace/ directory
if [ ! -d "$WORKSPACE_DIR" ]; then
    mkdir -p "$WORKSPACE_DIR"
    touch "$WORKSPACE_DIR/.gitkeep"
    _log "Created workspace/ directory."
else
    _log "workspace/ already exists — skipping."
fi

echo
echo "Setup complete."
echo "  The agent's identity is born at setup and lives in its memory; edit it on the Personality page."
echo "  Runtime state will be written to data/ (gitignored)."
echo "  Work product (drafts, exports, scratch) goes in workspace/ (gitignored)."
