# Chisel (Scala): scala-cli fetches Scala, Chisel and (via firtool-resolver) the CIRCT firtool binary on first use.
# Requires a JDK (java >= 11) on PATH. Versions are pinned in designs' Chisel sources (//> using directives).
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
bash "$(dirname "$0")/../scala-cli.sh"
