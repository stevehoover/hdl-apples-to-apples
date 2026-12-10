# Spade (Rust-implemented HDL): rustup -> cargo -> swim (Spade's build tool) and the Spade compiler, built from
# source at a pinned tag in tools/spade. (swim would otherwise clone and build the compiler into every project's
# build/ directory; build.sh points swim at this one with --override-compiler.)
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
RUST_VERSION=stable
SWIM_REV=11300ab5    # swim v0.20.0-r337 (main, just after the v0.20.0 release)
SPADE_TAG=v0.20.0    # Matching swim; also pinned in designs' swim.toml.
if [[ ! -x $CARGO_HOME/bin/cargo ]]; then
   curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --no-modify-path --default-toolchain "$RUST_VERSION"
fi
# swim also builds a Surfer (waveform viewer) plugin to WebAssembly on every build, failing (slowly) without this.
rustup target add wasm32-unknown-unknown
[[ -x $CARGO_HOME/bin/swim ]] || cargo install --locked --git https://gitlab.com/spade-lang/swim --rev "$SWIM_REV"
if [[ ! -d $A2A_TOOLS/spade/.git ]]; then
   git clone https://gitlab.com/spade-lang/spade.git "$A2A_TOOLS/spade"
fi
git -C "$A2A_TOOLS/spade" checkout -q "$SPADE_TAG"
# Build what swim builds (so project builds find it up to date): the compiler and the Surfer plugin.
(cd "$A2A_TOOLS/spade" && cargo build --release --package spade-lang &&
 cargo build --release --package spade-surfer-plugin --target wasm32-unknown-unknown)
