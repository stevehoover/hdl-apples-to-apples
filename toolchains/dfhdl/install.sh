# DFHDL (Scala 3): scala-cli fetches Scala, DFHDL and its compiler plugin on first use (see chisel/install.sh).
# Versions are pinned in designs' DFHDL sources (//> using directives).
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
bash "$(dirname "$0")/../scala-cli.sh"
