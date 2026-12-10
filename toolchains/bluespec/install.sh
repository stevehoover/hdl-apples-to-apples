# Bluespec compiler (bsc), for Bluespec SystemVerilog (BSV) and Bluespec Haskell (BH).
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
VERSION=2026.07.1
DISTRO=ubuntu-24.04  # Other builds: see https://github.com/B-Lang-org/bsc/releases
[[ -x $A2A_TOOLS/bsc/bin/bsc ]] && exit 0
a2a_fetch "https://github.com/B-Lang-org/bsc/releases/download/$VERSION/bsc-$VERSION-$DISTRO.tar.gz" "$A2A_TOOLS/bsc.tgz"
mkdir -p "$A2A_TOOLS/bsc" && tar xzf "$A2A_TOOLS/bsc.tgz" -C "$A2A_TOOLS/bsc" --strip-components=1 && rm "$A2A_TOOLS/bsc.tgz"
# (bin/env puts tools/bsc/bin on PATH: bsc finds its libraries relative to its unresolved path, so a symlink fails.)
