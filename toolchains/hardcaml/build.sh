# Usage: build.sh <src_dir> <out_dir>. Builds the dune project in <src_dir> (an executable "ring" by convention:
# the single executable named in its dune file, which prints Verilog) in <out_dir>/work, and runs it.
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
eval "$(opam env --switch=hardcaml --set-switch)"
cp -r "$1"/. "$2/work/"
exe=$(sed -n 's/^ *(name \([a-z_0-9]*\)).*/\1/p' "$1/dune" | head -1)
(cd "$2/work" && dune build --root . "./$exe.exe" 2>&1)
"$2/work/_build/default/$exe.exe" > "$2/gen/$exe.v"
echo "Hardcaml $(opam show --switch=hardcaml -f version hardcaml) (OCaml $(ocaml -vnum))" > "$2/version.txt"
