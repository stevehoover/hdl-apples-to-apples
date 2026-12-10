# Kanagawa (Microsoft's wavefront-threading HLS language): the prebuilt Linux release (compiler, its library of .k
# modules, and the SystemVerilog runtime that generated code instantiates) into tools/kanagawa.
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
VERSION=1.4.0
SHA256=64de5ae3033875f9c7173515323fc3df7f7848c3ce925a04e364e9c16744d630
[[ -x $A2A_TOOLS/kanagawa/bin/kanagawa ]] && exit 0
a2a_fetch "https://github.com/microsoft/kanagawa/releases/download/v$VERSION/kanagawa-$VERSION-linux-x86_64.tar.gz" "$A2A_TOOLS/kanagawa.tgz"
echo "$SHA256  $A2A_TOOLS/kanagawa.tgz" | sha256sum -c --quiet
mkdir -p "$A2A_TOOLS/kanagawa" && tar xzf "$A2A_TOOLS/kanagawa.tgz" -C "$A2A_TOOLS/kanagawa" --strip-components=1
rm "$A2A_TOOLS/kanagawa.tgz" "$A2A_TOOLS/kanagawa/bin/sandcastle"  # (sandcastle: the docs generator, 152 MB.)
# (The binary finds libkanagawa-backend.so via RUNPATH $ORIGIN, which resolves through the symlink.)
mkdir -p "$A2A_TOOLS/bin" && ln -sf "$A2A_TOOLS/kanagawa/bin/kanagawa" "$A2A_TOOLS/bin/kanagawa"
