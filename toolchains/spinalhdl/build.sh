# Usage: build.sh <src_dir> <out_dir>. Runs the SpinalHDL generator (<src_dir>/*.scala, whose Main takes the
# output directory) with scala-cli. No compile server, so every build compiles the Scala from scratch.
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
# --jvm: scala-cli's managed JDK, independent of the caller's JAVA_HOME (which scala-cli otherwise honors).
scala-cli run --jvm 17 --server=false --workspace "$2/work" "$1" -- "$2/gen"
sed -n 's|^//> using dep com.github.spinalhdl::spinalhdl-core:|SpinalHDL |p' "$1"/*.scala > "$2/version.txt"
