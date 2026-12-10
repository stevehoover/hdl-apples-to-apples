# Pyrope: LiveHD's `lhd` compiler, built from source with Bazel (no prebuilt binaries or images exist).
# The build compiles LLVM 23 and other dependencies from source: ~40-60 min on 8 cores, ~10 GB of Bazel output
# (deleted after copying out the binary). It needs a C++23 compiler (GCC >= 14 for <print>), so GCC 15 comes from
# conda-forge via a standalone micromamba.
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
LIVEHD_SHA=c28a3f5338141f72f7cc8dac56424f47c8785ae1  # 2026-11-27; LiveHD has no releases, and moves fast.
BAZELISK_VERSION=v1.27.0                             # Bazel itself is pinned by LiveHD's .bazelversion.
MICROMAMBA_VERSION=2.10.0-0
[[ -x $A2A_TOOLS/bin/lhd ]] && exit 0
if [[ ! -x $A2A_TOOLS/bin/micromamba ]]; then
   a2a_fetch "https://github.com/mamba-org/micromamba-releases/releases/download/$MICROMAMBA_VERSION/micromamba-linux-64" \
      "$A2A_TOOLS/bin/micromamba"
   chmod +x "$A2A_TOOLS/bin/micromamba"
fi
ENV=$A2A_TOOLS/pyrope-env
[[ -d $ENV ]] || micromamba create -y -p "$ENV" -c conda-forge "gcc=15" "gxx=15"
if [[ ! -x $A2A_TOOLS/bin/bazelisk ]]; then
   a2a_fetch "https://github.com/bazelbuild/bazelisk/releases/download/$BAZELISK_VERSION/bazelisk-linux-amd64" \
      "$A2A_TOOLS/bin/bazelisk"
   chmod +x "$A2A_TOOLS/bin/bazelisk"
fi
SRC=$A2A_TOOLS/src/livehd
if [[ ! -d $SRC ]]; then
   git clone https://github.com/masc-ucsc/livehd "$SRC"
fi
git -C "$SRC" fetch -q origin "$LIVEHD_SHA" || true
git -C "$SRC" checkout -q "$LIVEHD_SHA"
# Bazel's output must be outside any Git work tree (so not under tools/): cvc5's bundled CryptoMiniSat build looks
# for the nearest enclosing .git, and fails on a repo (like this one, before its first commit) with no HEAD ref.
BAZEL_ROOT=${XDG_CACHE_HOME:-$HOME/.cache}/a2a-livehd-bazel
# (LiveHD's --define livehd_abc=false config, which would skip ABC, fails at this commit: lhd_kernel_synth.cpp
# includes pass/abc/abc_salt.hpp unconditionally.)
(cd "$SRC" && bazelisk --output_user_root="$BAZEL_ROOT" build -c opt \
   --repository_cache="$BAZEL_ROOT/repo-cache/v1" \
   --repo_env=CC="$ENV/bin/x86_64-conda-linux-gnu-gcc" --repo_env=CXX="$ENV/bin/x86_64-conda-linux-gnu-g++" //lhd:lhd)
mkdir -p "$A2A_TOOLS/livehd/bin"
install -m 755 "$SRC/bazel-bin/lhd/lhd" "$A2A_TOOLS/livehd/bin/lhd"
echo "LiveHD ${LIVEHD_SHA:0:9} ($(git -C "$SRC" log -1 --format=%cs))" > "$A2A_TOOLS/livehd/version.txt"
# The binary links GCC 15's libstdc++.
cat > "$A2A_TOOLS/bin/lhd" <<EOS
#!/usr/bin/env bash
export LD_LIBRARY_PATH="$ENV/lib\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}"
exec "$A2A_TOOLS/livehd/bin/lhd" "\$@"
EOS
chmod +x "$A2A_TOOLS/bin/lhd"
# Reclaim the Bazel output (~10 GB); rebuilding means reinstalling (rm tools/bin/lhd).
(cd "$SRC" && bazelisk --output_user_root="$BAZEL_ROOT" clean --expunge) || true
rm -rf "$BAZEL_ROOT"
