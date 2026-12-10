# Veryl: a modern SystemVerilog-like HDL (Rust-implemented compiler, prebuilt binary).
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
VERSION=v0.22.1
[[ -x $A2A_TOOLS/bin/veryl ]] && exit 0
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
a2a_fetch "https://github.com/veryl-lang/veryl/releases/download/$VERSION/veryl-x86_64-linux.zip" "$tmp/veryl.zip"
unzip -q -d "$tmp" "$tmp/veryl.zip"
install -m 755 "$tmp"/veryl "$A2A_TOOLS/bin/veryl"
