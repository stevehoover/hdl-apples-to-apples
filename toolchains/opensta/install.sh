# OpenSTA (Parallax): static timing and power analysis of synthesized netlists.
# Built from source; build dependencies come from conda-forge via a standalone micromamba (no sudo needed).
# (Prebuilt OpenROAD, which includes OpenSTA, is no longer published on GitHub or installable from litex-hub.)
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
MICROMAMBA_VERSION=2.10.0-0
OPENSTA_SHA=28d7a0b5123d59cbff8c1def4e3830c840fe5d50
CUDD_TAG=cudd-3.0.0
[[ -x $A2A_TOOLS/bin/sta ]] && exit 0
if [[ ! -x $A2A_TOOLS/bin/micromamba ]]; then
   a2a_fetch "https://github.com/mamba-org/micromamba-releases/releases/download/$MICROMAMBA_VERSION/micromamba-linux-64" \
      "$A2A_TOOLS/bin/micromamba"
   chmod +x "$A2A_TOOLS/bin/micromamba"
fi
ENV=$A2A_TOOLS/opensta-env
[[ -d $ENV ]] || micromamba create -y -p "$ENV" -c conda-forge cmake make cxx-compiler c-compiler "tk=8.6" swig bison flex \
   eigen zlib autoconf automake libtool
SRC=$A2A_TOOLS/src && mkdir -p "$SRC"
run() { micromamba run -p "$ENV" "$@"; }
# CUDD (BDD library OpenSTA requires).
if [[ ! -f $ENV/lib/libcudd.a ]]; then
   rm -rf "$SRC/cudd" && git clone --depth 1 -b "$CUDD_TAG" https://github.com/ivmai/cudd "$SRC/cudd"
   (cd "$SRC/cudd" && run autoreconf -fi && run ./configure --prefix="$ENV" && run make -j"$(nproc)" && run make install)
fi
rm -rf "$SRC/OpenSTA" && git clone https://github.com/parallaxsw/OpenSTA "$SRC/OpenSTA"
git -C "$SRC/OpenSTA" checkout -q "$OPENSTA_SHA"
run cmake -S "$SRC/OpenSTA" -B "$SRC/OpenSTA/build" -DCMAKE_BUILD_TYPE=Release -DCUDD_DIR="$ENV" \
   -DCMAKE_PREFIX_PATH="$ENV" \
   -DTCL_LIBRARY="$ENV/lib/libtcl8.6.so" -DTCL_HEADER="$ENV/include/tcl.h" -DCMAKE_INSTALL_PREFIX="$A2A_TOOLS/opensta"
run cmake --build "$SRC/OpenSTA/build" -j"$(nproc)"
run cmake --install "$SRC/OpenSTA/build"
# The binary links the env's Tcl/zlib, so run it through the env.
cat > "$A2A_TOOLS/bin/sta" <<EOS
#!/usr/bin/env bash
export LD_LIBRARY_PATH="$ENV/lib\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}"
exec "$A2A_TOOLS/opensta/bin/sta" "\$@"
EOS
chmod +x "$A2A_TOOLS/bin/sta"
# Reclaim ~2 GB of package cache and build tree.
micromamba clean -a -y
rm -rf "$SRC/OpenSTA" "$SRC/cudd"
