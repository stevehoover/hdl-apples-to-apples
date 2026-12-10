# Usage: build.sh <src_dir> <out_dir>. Builds the Veryl project in <src_dir> (Veryl.toml; target directory
# "target") in a copy under <out_dir>/work. Veryl also builds its standard library (cached in tools/cache).
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
export XDG_CACHE_HOME="$A2A_TOOLS/cache"
cp -r "$1/." "$2/work/"
(cd "$2/work" && veryl build)
cp "$2"/work/target/*.sv "$2/gen/"
veryl --version > "$2/version.txt"
