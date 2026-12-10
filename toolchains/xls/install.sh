# XLS (Google's DSLX -> IR -> Verilog HLS toolchain): the prebuilt Linux x64 release tarball (nightly-style
# v0.0.0-<n>-g<hash> tags), unpacked into tools/xls. Executables stay there; build.sh calls them by path.
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
XLS_VERSION=v0.0.0-11261-g6081a2aec
dir=$A2A_TOOLS/xls
[[ -x $dir/codegen_main && $(cat "$dir/.version" 2>/dev/null) == "$XLS_VERSION" ]] && exit 0
rm -rf "$dir" && mkdir -p "$dir"
tgz=$A2A_TOOLS/cache/xls-$XLS_VERSION.tar.gz
mkdir -p "$A2A_TOOLS/cache"
[[ -f $tgz ]] || a2a_fetch "https://github.com/google/xls/releases/download/$XLS_VERSION/xls-$XLS_VERSION-linux-x64.tar.gz" "$tgz"
tar -xzf "$tgz" -C "$dir" --strip-components=1
rm "$tgz"
echo "$XLS_VERSION" > "$dir/.version"
