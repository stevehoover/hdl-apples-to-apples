# ROHD (Dart): the Dart SDK (prebuilt release) into tools/dart-sdk. The rohd package itself is pinned per design
# (pubspec.yaml/pubspec.lock) and fetched by `dart pub get` into the pub cache (tools/pub-cache) on first build.
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
DART_VERSION=3.14.1
export PUB_CACHE="$A2A_TOOLS/pub-cache"
[[ -x $A2A_TOOLS/dart-sdk/bin/dart ]] && exit 0
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
a2a_fetch "https://storage.googleapis.com/dart-archive/channels/stable/release/$DART_VERSION/sdk/dartsdk-linux-x64-release.zip" "$tmp/dart.zip"
unzip -q -d "$tmp" "$tmp/dart.zip"
mv "$tmp/dart-sdk" "$A2A_TOOLS/dart-sdk"
ln -sf "$A2A_TOOLS/dart-sdk/bin/dart" "$A2A_TOOLS/bin/dart"
# Opt out of Dart's usage analytics (and its first-run notice in build logs).
dart --disable-analytics > /dev/null
