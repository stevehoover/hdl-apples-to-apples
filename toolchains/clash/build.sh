# Usage: build.sh <src_dir> <out_dir>. Compiles <src_dir>/Ring.hs-style modules (each with a Synthesize top) to Verilog
# with the clash compiler built in toolchains/clash/project, whose package environment provides clash-prelude.
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
proj=$(cd "$(dirname "$0")/project" && pwd)
clash=$(cd "$proj" && cabal list-bin -v0 clash)
export GHC_ENVIRONMENT=$(ls "$proj"/.ghc.environment.*)
for f in "$1"/*.hs; do
   "$clash" --verilog -i"$1" -outputdir "$2/work" -fclash-hdldir "$2/work/hdl" "$f"
done
find "$2/work/hdl" -name '*.v' -exec cp {} "$2/gen/" \;
echo "Clash $("$clash" --version | grep -o 'version [0-9.]*' | head -1 | cut -d' ' -f2), $(ghc --numeric-version | sed 's/^/GHC /')" > "$2/version.txt"
