#!/usr/bin/env bash
# Pull the latest pult-vis and run it from source (no app download per change).
#   ./dev.sh            pull, then run
#   ./dev.sh --editor   pull, then open the Godot editor (scripts reload while it runs)
# Needs Godot 4.7: `brew install --cask godot` or https://godotengine.org/download
set -euo pipefail
cd "$(dirname "$0")"
git pull --ff-only || echo "dev.sh: git pull failed, running what's here"
godot=$(command -v godot || true)
[[ -z "$godot" && -x /Applications/Godot.app/Contents/MacOS/Godot ]] && godot=/Applications/Godot.app/Contents/MacOS/Godot
[[ -z "$godot" ]] && { echo "dev.sh: Godot 4.7 not found (brew install --cask godot)"; exit 1; }
# Always re-import: registers new scripts/class names and new assets after a pull (fast when nothing changed).
echo "dev.sh: importing..."
"$godot" --headless --path . --import >/dev/null 2>&1 || true
if [[ "${1:-}" == "--editor" ]]; then exec "$godot" --path . -e; else exec "$godot" --path .; fi
