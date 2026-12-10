# TL-Verilog: SandPiper(TM) SaaS Edition, a thin client that compiles TL-Verilog to SystemVerilog in the cloud.
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
a2a_pip "sandpiper-saas==1.1.1"
