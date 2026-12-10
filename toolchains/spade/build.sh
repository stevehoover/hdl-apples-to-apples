# Usage: build.sh <src_dir> <out_dir>. Builds a swim project (<src_dir>/swim.toml, src/*.spade) with swim, using the
# Spade compiler that install.sh built in tools/spade (instead of a per-project checkout of the swim.toml pin).
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
cp -r "$1/." "$2/work/"  # swim writes build/ (and .surfer/, swim.lock) into the project.
(cd "$2/work" && swim --override-compiler "$A2A_TOOLS/spade" build)
cp "$2/work/build/spade.sv" "$2/gen/"
echo "Spade $(git -C "$A2A_TOOLS/spade" describe --tags), $(swim --version)" > "$2/version.txt"
