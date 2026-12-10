# Usage: build.sh <src_dir> <out_dir>. Compiles <src_dir>/*.c (one file, holding the MAIN functions) to VHDL with
# PipelineC (no synthesis tool, so no automatic pipelining: --comb --no_synth), then converts its top (entity
# "top") to Verilog with GHDL's synthesis. PipelineC's own --verilog does this conversion too, but ~30x slower
# (it first compiles every VHDL file, including a ~66k-line generated package, with GHDL's code generator).
# <src_dir>/pipelinec.args, if present, holds extra pipelinec arguments (e.g. "--top jpeg_input", naming the top
# entity, by default "top").
# Several .c files are several modules (e.g. modules with the same port names, which one build can't hold, since
# ports are global names): each is built on its own, as top <file stem>, with its other entities prefixed
# "<file stem>_" (--module_prefix) so that the modules' Verilog can be compiled together.
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
srcs=("$(cd "$1" && pwd)"/*.c)
for src in "${srcs[@]}"; do
  args=($(cat "$1/pipelinec.args" 2>/dev/null || true))
  work="$2/work"
  if ((${#srcs[@]} > 1)); then
    stem=$(basename "$src" .c)
    args+=(--top "$stem" --module_prefix "${stem}_")
    work="$2/work/$stem"
    mkdir -p "$work"
  fi
  top=top
  for ((i = 0; i < ${#args[@]} - 1; i++)); do if [[ ${args[i]} == --top ]]; then top=${args[i+1]}; fi; done
  # Headers in <src_dir> go in the work directory, which is on PipelineC's include path ahead of its library, so
  # they can override library headers, also where generated code includes them (e.g. one_hot.h in derived FSMs).
  cp "$1"/*.h "$work/" 2>/dev/null || true
  # (In the work directory: pycparser writes its parser-table caches, lextab.py and yacctab.py, to the current
  # directory.)
  (cd "$work" && pipelinec "$src" --comb --no_synth --out_dir "$work" "${args[@]}")
  (cd "$work" && ghdl --synth --std=08 -frelaxed --out=verilog $(cat vhdl_files.txt) -e "$top" > "$work/top.v")
  # GHDL names nets of VHDL record fields like \sig[field] (escaped identifiers), which OpenSTA's Verilog reader
  # rejects (it parses [field] as a bit index); rename them \sig.field.
  perl -pe '1 while s/(\\\S*)\[([A-Za-z_]\w*)\]/$1.$2/' "$work/top.v" > "$2/gen/$top.v"
done
echo "PipelineC $(git -C "$A2A_TOOLS/pipelinec" rev-parse --short HEAD)" > "$2/version.txt"
