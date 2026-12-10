# Shared by the Scala-based toolchains (not itself a toolchain): install the scala-cli launcher.
set -euo pipefail
source "$(dirname "$0")/../bin/env"
VERSION=v1.19.0
[[ -x $A2A_TOOLS/bin/scala-cli ]] && exit 0
a2a_fetch "https://github.com/VirtusLab/scala-cli/releases/download/$VERSION/scala-cli-x86_64-pc-linux.gz" "$A2A_TOOLS/scala-cli.gz"
gunzip -c "$A2A_TOOLS/scala-cli.gz" > "$A2A_TOOLS/bin/scala-cli" && rm "$A2A_TOOLS/scala-cli.gz"
chmod +x "$A2A_TOOLS/bin/scala-cli"
