# YosysHQ OSS CAD Suite: Yosys, Verilator, Icarus, GHDL (+ Yosys plugin), SBY/EQY, nextpnr, ...
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
VERSION=2026-11-27
[[ -x $A2A_TOOLS/oss-cad-suite/bin/yosys ]] && exit 0
cd "$A2A_TOOLS"
curl -fL --retry 3 -o oss-cad-suite.tgz \
   "https://github.com/YosysHQ/oss-cad-suite-build/releases/download/$VERSION/oss-cad-suite-linux-x64-${VERSION//-/}.tgz"
tar xzf oss-cad-suite.tgz && rm oss-cad-suite.tgz
