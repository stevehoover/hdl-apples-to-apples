# Usage: build.sh <src_dir> <out_dir>. Compiles each <src_dir>/*.tlv that has a module with SandPiper SaaS (needs network
# access). The others are macro libraries, sent along with each (-f) for m4_include_lib(['./<file>.tlv']).
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
mkdir -p "$2/gen/include"
libs=()
for f in "$1"/*.tlv; do grep -qE '^\s*module\b' "$f" || libs+=("$f"); done
(( ${#libs[@]} == 0 )) || libs=(-f "${libs[@]}")
for f in "$1"/*.tlv; do
   grep -qE '^\s*module\b' "$f" || continue
   b=$(basename "$f" .tlv)
   # --iArgs: honor SandPiper options on the file's version line (e.g. --clkGate), as Makerchip does. (sandpiper-saas
   # passes options it doesn't know to SandPiper.)
   # SandPiper's exit status is its worst message's severity: 1 for warnings only (e.g. unused signals), which pass.
   status=0
   sandpiper-saas -i "$f" "${libs[@]}" -o "$b.sv" --outdir "$tmp" --iArgs 2>&1 | tee "$tmp/log" || status=$?
   (( status <= 1 )) || exit "$status"
   mv "$tmp/$b.sv" "$2/gen/"
   mv "$tmp/${b}_gen.sv" "$2/gen/include/"  # `included by $b.sv.
done
echo "sandpiper-saas $(pip show sandpiper-saas 2>/dev/null | sed -n 's/^Version: //p'), \
$(grep -o 'SandPiper(TM) [^ ]*' "$tmp/log" | head -1)" > "$2/version.txt"
