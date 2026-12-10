# Usage: build.sh <src_dir> <out_dir>. Compiles <src_dir>'s one .fil file (whose `main` or `#[toplevel]` component
# is the top; it may import others) with the Filament compiler, which type-checks timing with z3 and prints Verilog
# (the design plus every primitive module it links) to stdout.
# With parameter bindings files (<name>.toml, for a parameterized top: `params.<Top> = [...]`), it compiles the
# .fil once per file, each a specialization, into <name>.sv with every module's name prefixed "<name>_" (the top's
# too, e.g. <name>_<Top>), since Filament's module names (the top's, compN, the primitives') would clash.
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
src=("$1"/*.fil)
[[ ${#src[@]} -eq 1 ]] || { echo "Expected one .fil file in $1" >&2; exit 1; }
# --library: where `import "primitives/..."` resolves. --out-dir: for files from external generators (unused here).
out=$2
compile() { filament "${src[0]}" --library "$A2A_TOOLS/filament" --out-dir "$out/work" "$@"; }
bindings=("$1"/*.toml)
if [[ ! -e ${bindings[0]} ]]; then
  compile > "$2/gen/$(basename "${src[0]}" .fil).sv"
else
  for b in "${bindings[@]}"; do
    name=$(basename "$b" .toml)
    compile --bindings "$b" > "$2/work/$name.sv"
    modules=$(sed -n 's/^module \([A-Za-z_][A-Za-z0-9_]*\).*/\1/p' "$2/work/$name.sv" | paste -sd'|')
    perl -pe "s/\\b($modules)\\b/${name}_\$1/g" "$2/work/$name.sv" > "$2/gen/$name.sv"
  done
fi
echo "Filament $(git -C "$A2A_TOOLS/filament" rev-parse --short HEAD) (main), $(z3 --version)" > "$2/version.txt"
