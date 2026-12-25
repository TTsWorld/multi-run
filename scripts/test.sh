#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
B="$PWD/.build"
mkdir -p "$B"/{cache,config,security,clang}
export CLANG_MODULE_CACHE_PATH="$B/clang" SWIFTPM_MODULECACHE_OVERRIDE="$B/clang"
swift test --disable-sandbox --cache-path "$B/cache" --config-path "$B/config" --security-path "$B/security" "$@"
