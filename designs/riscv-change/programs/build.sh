#!/usr/bin/env bash
# Builds each step's program images (../tb@step<k>/programs/<name>.hex and list.txt; step 5's in ../tb/programs) as
# ../../riscv/programs/build.sh does (whose environment files, bench.c and riscv-tests checkout this reuses), for
# RV32E: step 1, rv32ui and bench; steps 2-5, also rv32uzba and rv32uzbb, with bench compiled for Zba and Zbb (see
# ../SPEC.md "Testbenches and programs"). The images are committed: run this only to change the programs.
#   build.sh                      Build every step's images (keeping list.txt's expected cycle counts).
#   build.sh --cycles STEP LOG    Set step STEP's (1-5) expected cycle counts from a reference simulation's sim.log.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
base=$(cd "$here/../../riscv/programs" && pwd)
root=$(cd "$here/../../.." && pwd)
tbdir() { if [ "$1" = 5 ]; then echo "$here/../tb"; else echo "$here/../tb@step$1"; fi; }

if [ "${1:-}" = --cycles ]; then
  python3 -I - "$3" "$(tbdir "$2")/programs/list.txt" <<'PY'
import re, sys
cycles = dict(re.findall(r"^program (\S+) PASS cycles=(\d+)", open(sys.argv[1]).read(), re.M))
names = [l.split()[0] for l in open(sys.argv[2]) if l.strip()]
open(sys.argv[2], "w").write("".join(f"{n} {cycles[n]}\n" for n in names))
PY
  exit
fi

RVT=$root/tools/src/riscv-tests
[ -d "$RVT" ] || { echo "No $RVT: run ../../riscv/programs/build.sh first (it checks out riscv-tests)." >&2; exit 1; }
# rv32ui as for riscv (except fence_i and ma_data); rv32uzba and rv32uzbb whole.
UI="simple add addi and andi auipc beq bge bgeu blt bltu bne jal jalr lb lbu lh lhu lw ld_st lui or ori sb sh sw st_ld
    sll slli slt slti sltiu sltu sra srai srl srli sub xor xori"
ZB="$(for s in zba zbb; do ls "$RVT/isa/rv32u$s" | sed -n "s|^\(.*\)\.S$|rv32u$s/\1|p"; done)"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
hex() {  # ELF -> one little-endian 32-bit word per line.
  riscv64-unknown-elf-objcopy -O binary "$1" "$work/img.bin"
  python3 -I -c 'import sys; b = open(sys.argv[1], "rb").read(); b += bytes(-len(b) % 4)
print("\n".join("%08x" % int.from_bytes(b[i:i+4], "little") for i in range(0, len(b), 4)))' "$work/img.bin" > "$2"
}
cc -O2 -DHOST "$base/bench.c" -o "$work/bench_host"
expected=$("$work/bench_host")
for step in 1 2 3 4 5; do
  tests="$(printf 'rv32ui/%s\n' $UI)"
  if [ $step = 1 ]; then march=rv32e; else march=rv32e_zba_zbb tests="$tests $ZB"; fi
  out=$(tbdir $step)/programs
  mkdir -p "$out"
  CC="riscv64-unknown-elf-gcc -march=$march -mabi=ilp32e -static -nostdlib -nostartfiles -T $base/link.ld
      -Wl,--no-warn-rwx-segments"
  for t in $tests; do
    $CC -I"$base" -I"$RVT/isa/macros/scalar" "$RVT/isa/$t.S" -o "$work/t.elf"
    hex "$work/t.elf" "$out/${t#*/}.hex"
  done
  $CC -O2 -DEXPECTED="$expected" "$base/crt.S" "$base/bench.c" -lgcc -o "$work/bench.elf"
  hex "$work/bench.elf" "$out/bench.hex"
  # list.txt: the programs in order (bench last: it's the power workload), with expected cycles (0: not yet known).
  declare -A cyc=()
  if [ -f "$out/list.txt" ]; then while read -r n c; do cyc[$n]=$c; done < "$out/list.txt"; fi
  for t in $tests bench; do echo "${t#*/} ${cyc[${t#*/}]:-0}"; done > "$out/list.txt"
  unset cyc
  echo "Step $step: built $(echo $tests | wc -w) tests and bench ($march) in $(cd "$out" && pwd)"
done
