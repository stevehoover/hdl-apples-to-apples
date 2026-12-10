# Usage: build.sh <src_dir> <out_dir>. Runs the DFHDL program named by <src_dir>/*.scala's `//> using mainClass`
# directive (a top design's, or a main that commits several) with scala-cli; DFHDL commits each top's generated files
# to sandbox/<Top>/hdl/ in the working directory. No compile server, so every build compiles the Scala from scratch.
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
src=$(realpath "$1") out=$(realpath "$2")
# --jvm: scala-cli's managed JDK, independent of the caller's JAVA_HOME (which scala-cli otherwise honors).
(cd "$out/work" && scala-cli run --jvm 17 --server=false --workspace . "$src" -- commit)
mkdir -p "$out/gen/include"
mv "$out"/work/sandbox/*/hdl/*.sv "$out/gen/"
for f in "$out"/work/sandbox/*/hdl/*.svh; do  # dfhdl_defs.svh, `include'd by every module (and in each top's folder).
  mv -f "$f" "$out/gen/include/"
done
sed -n 's|^//> using dep io.github.dfianthdl::dfhdl::|DFHDL |p' "$src"/*.scala > "$out/version.txt"
