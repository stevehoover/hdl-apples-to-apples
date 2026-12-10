# PipelineC (C front end of PypelineC): a pure-Python compiler, run from a source checkout (it has no releases or
# package). Needs python3 and a C preprocessor (cpp); GHDL+Yosys (for --verilog) come from the OSS CAD Suite.
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
COMMIT=3354a757fe8344ba78677f55fbcfa8915b7aa36d  # master, 2026-11-27
bash "$(dirname "$0")/../oss-cad-suite/install.sh"
dir=$A2A_TOOLS/pipelinec
[[ -x $dir/src/pipelinec && $(git -C "$dir" rev-parse HEAD) == "$COMMIT" ]] && exit 0
rm -rf "$dir" && git init -q "$dir"
git -C "$dir" fetch -q --depth 1 https://github.com/JulianKemmerer/PipelineC.git "$COMMIT"
git -C "$dir" checkout -q FETCH_HEAD
ln -sf "$dir/src/pipelinec" "$A2A_TOOLS/bin/pipelinec"
