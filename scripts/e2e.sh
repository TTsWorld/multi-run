#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
B="$PWD/.build"
mkdir -p "$B"/{cache,config,security,clang}
export CLANG_MODULE_CACHE_PATH="$B/clang" SWIFTPM_MODULECACHE_OVERRIDE="$B/clang"
scripts/build-app.sh
exec python3 Tests/FakeClient/e2e.py
