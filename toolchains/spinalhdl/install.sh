# SpinalHDL (Scala): scala-cli fetches Scala and SpinalHDL on first use (see chisel/install.sh).
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
bash "$(dirname "$0")/../scala-cli.sh"
