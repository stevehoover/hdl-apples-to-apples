# Usage: build.sh <src_dir> <out_dir>. Runs the ROHD generator(s) in the Dart package <src_dir> (pubspec.yaml and
# pubspec.lock pinning rohd; each top-level *.dart has a main taking the output directory), in a copy under
# <out_dir>/work so pub's .dart_tool/ stays out of the source. Each is compiled to a kernel snapshot with the
# AOT-compiled front end, then run: ~4x faster than `dart run x.dart` (see README.md).
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
export PUB_CACHE="$A2A_TOOLS/pub-cache"
cp -r "$1/." "$2/work/"
cd "$2/work"
# Offline when the cache already has the locked versions (the usual case); first use downloads them.
dart pub get --enforce-lockfile --offline > /dev/null 2>&1 || dart pub get --enforce-lockfile
for f in *.dart; do
   dart compile kernel "$f" -o "${f%.dart}.dill"
   dart run "${f%.dart}.dill" "$2/gen"
done
echo "ROHD $(sed -n '/^  rohd:/,/version:/s/^    version: "\(.*\)"/\1/p' pubspec.lock), Dart $(dart --version 2>&1 | sed 's/Dart SDK version: \([^ ]*\).*/\1/')" > "$2/version.txt"
