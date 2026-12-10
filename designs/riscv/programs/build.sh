#!/usr/bin/env bash
# Builds the testbench's program images (../tb/programs/<name>.hex and list.txt) from riscv-tests' rv32ui suite
# (with the minimal environment in riscv_test.h) and bench.c. The images are committed: run this only to change the
# programs. Needs riscv64-unknown-elf-gcc (with the rv32i multilib) and a host cc.
#   build.sh                 Build the images (keeping list.txt's expected cycle counts).
#   build.sh --cycles LOG    Set list.txt's expected cycle counts from a reference simulation's sim.log.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
out=$here/../tb/programs
list=$out/list.txt

if [ "${1:-}" = --cycles ]; then
  python3 -I - "$2" "$list" <<'PY'
import re, sys
cycles = dict(re.findall(r"^program (\S+) PASS cycles=(\d+)", open(sys.argv[1]).read(), re.M))
names = [l.split()[0] for l in open(sys.argv[2]) if l.strip()]
open(sys.argv[2], "w").write("".join(f"{n} {cycles[n]}\n" for n in names))
PY
  exit
fi

RVT=$root/tools/src/riscv-tests
RVT_COMMIT=1b3f8bd665d79e5985753a558dae4e3718e2edc8
if [ ! -d "$RVT" ]; then
  git clone -q https://github.com/riscv-software-src/riscv-tests.git "$RVT"
  git -C "$RVT" checkout -q "$RVT_COMMIT"
fi
# rv32ui, except fence_i (self-modifying code; the memories are separate) and ma_data (misaligned accesses).
TESTS="simple add addi and andi auipc beq bge bgeu blt bltu bne jal jalr lb lbu lh lhu lw ld_st lui or ori sb sh sw
       st_ld sll slli slt slti sltiu sltu sra srai srl srli sub xor xori"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
CC="riscv64-unknown-elf-gcc -march=rv32i -mabi=ilp32 -static -nostdlib -nostartfiles -T $here/link.ld -Wl,--no-warn-rwx-segments"
hex() {  # ELF -> one little-endian 32-bit word per line.
  riscv64-unknown-elf-objcopy -O binary "$1" "$work/img.bin"
  python3 -I -c 'import sys; b = open(sys.argv[1], "rb").read(); b += bytes(-len(b) % 4)
print("\n".join("%08x" % int.from_bytes(b[i:i+4], "little") for i in range(0, len(b), 4)))' "$work/img.bin" > "$2"
}
for t in $TESTS; do
  $CC -I"$here" -I"$RVT/isa/macros/scalar" "$RVT/isa/rv32ui/$t.S" -o "$work/$t.elf"
  hex "$work/$t.elf" "$out/$t.hex"
done
cc -O2 -DHOST "$here/bench.c" -o "$work/bench_host"
$CC -O2 -DEXPECTED="$("$work/bench_host")" "$here/crt.S" "$here/bench.c" -lgcc -o "$work/bench.elf"
hex "$work/bench.elf" "$out/bench.hex"
# list.txt: the programs in order (bench last: it's the power workload), with expected cycles (0: not yet known).
declare -A cyc=()
if [ -f "$list" ]; then while read -r n c; do cyc[$n]=$c; done < "$list"; fi
for t in $TESTS bench; do echo "$t ${cyc[$t]:-0}"; done > "$list"
echo "Built $(echo $TESTS | wc -w) tests and bench in $out"
