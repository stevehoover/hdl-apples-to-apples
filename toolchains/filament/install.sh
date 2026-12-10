# Filament (Rust-implemented HDL with timeline types): the compiler, built from source at a pinned commit in
# tools/filament. It links the Calyx compiler as crates (no separate Calyx install) and runs the z3 SMT solver from
# PATH to type-check timing; the OSS CAD Suite (toolchains/oss-cad-suite) provides z3. Needs Rust (see spade).
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
FILAMENT_REV=3c17db5ce85c354dd3da0af57f3adcb59bb295ac  # main, 2026-07-23 (no releases are tagged)
if [[ ! -x $CARGO_HOME/bin/cargo ]]; then
   curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --no-modify-path --default-toolchain stable
fi
[[ -d $A2A_TOOLS/filament/.git ]] || git clone https://github.com/cucapra/filament.git "$A2A_TOOLS/filament"
git -C "$A2A_TOOLS/filament" checkout -q "$FILAMENT_REV"
# (No Cargo.lock in the repo, so dependency versions float within their semver ranges.)
(cd "$A2A_TOOLS/filament" && cargo build --release --bin filament)
ln -sf "$A2A_TOOLS/filament/target/release/filament" "$A2A_TOOLS/bin/filament"
