# Clash (Haskell): ghcup -> GHC + cabal -> the clash compiler, built in toolchains/clash/project (a cabal project
# that also provides clash-prelude and the type-checker plugins to designs). The first build takes a while.
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
GHCUP_VERSION=0.2.7.0
GHC_VERSION=9.10.3   # In clash-ghc 1.10.4's tested-with.
CABAL_VERSION=3.14.2.0
if [[ ! -x $A2A_TOOLS/.ghcup/bin/ghcup ]]; then
   mkdir -p "$A2A_TOOLS/.ghcup/bin"
   a2a_fetch "https://downloads.haskell.org/~ghcup/$GHCUP_VERSION/x86_64-linux-ghcup-$GHCUP_VERSION" "$A2A_TOOLS/.ghcup/bin/ghcup"
   chmod +x "$A2A_TOOLS/.ghcup/bin/ghcup"
fi
ghcup install ghc "$GHC_VERSION" --set
ghcup install cabal "$CABAL_VERSION" --set
cd "$(dirname "$0")/project"
cabal update
cabal build exe:clash
