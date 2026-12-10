# Silice: an HDL with algorithms (compiled to FSMs), always blocks and pipelines, compiling to Verilog. No releases or
# tags: built from source (C++17 + CMake; javac regenerates the ANTLR parser) at a pinned commit, installed into
# tools/silice (the compiler finds its frameworks/ relative to its install prefix).
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
REV=620487d6b83035dd98299734c8c8fccf8f636005   # master, 2026-06-18
PREFIX=$A2A_TOOLS/silice
[[ -x $PREFIX/bin/silice ]] && exit 0
command -v javac > /dev/null || { echo "Silice's build needs javac (a JDK) to run ANTLR" >&2; exit 1; }
src=$A2A_TOOLS/src/silice
if [[ ! -d $src/.git ]]; then
   git init -q "$src"
   git -C "$src" remote add origin https://github.com/sylefeb/Silice.git
fi
git -C "$src" fetch -q --depth 1 origin "$REV"
git -C "$src" checkout -q FETCH_HEAD
git -C "$src" submodule update -q --init --depth 1 src/libs/LibSL-small  # (the other submodules are for projects)
cmake -S "$src" -B "$src/BUILD" -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$PREFIX"
cmake --build "$src/BUILD" -j"$(nproc)"
cmake --install "$src/BUILD"
ln -sf "$PREFIX/bin/silice" "$A2A_TOOLS/bin/silice"
rm -rf "$src"   # ~0.5 GB of sources and build tree; the install is self-contained.
