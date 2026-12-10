# Usage: build.sh <src_dir> <out_dir>. Synthesizes <src_dir>/*.vhd (VHDL-2008) to Verilog with GHDL's synthesis.
# The tops are the entities nothing instantiates, named for the modules the testbench (or host) instantiates. GHDL
# synthesizes one top per run (and -e alone finds only a single one), so each is synthesized in turn, the modules
# they share kept once.
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
files=("$1"/*.vhd)
# Entities declared, less those instantiated (entity <lib>.<name>, component <name>), comments stripped.
tops=$(perl -0777 -ne '$s .= lc s/--[^\n]*//gr; END { my %inst = map { $_ => 1 } $s =~ /\b(?:entity\s+\w+\.|component\s+)(\w+)/g;
                      print join " ", grep { !$inst{$_} } $s =~ /^\s*entity\s+(\w+)\s+is\b/mg }' "${files[@]}")
(cd "$2/work" && for top in $tops; do ghdl --synth --std=08 --out=verilog "${files[@]}" -e "$top"; done) |
   perl -0777 -pe 's/^module (\S+).*?^endmodule\n/$seen{$1}++ ? "" : $&/gems' |
   # GHDL names a record port's nets \sig[field], which OpenSTA reads as a bit index: rename to \sig.field.
   perl -pe '1 while s/(\\\S*)\[([A-Za-z_]\w*)\]/$1.$2/' > "$2/gen/$(basename "${files[0]}" .vhd).v"
ghdl --version | head -1 > "$2/version.txt"
