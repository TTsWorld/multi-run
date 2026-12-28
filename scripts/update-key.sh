#!/bin/zsh
set -euo pipefail
(( $# == 1 )) || { print -u2 -- '用法：scripts/update-key.sh <私钥保存路径>（不会覆盖已有私钥）'; exit 1; }
privateKey="${1:A}"
repository="${0:A:h:h}"
[[ "$privateKey" != "$repository" && "$privateKey" != "$repository/"* ]] || { print -u2 -- '私钥必须保存在仓库外，请选择其他路径。'; exit 1; }
cd "$repository"
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/clang Resources
export CLANG_MODULE_CACHE_PATH="$PWD/.build/clang" SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/clang"
swift scripts/update-sign.swift generate "$privateKey" "$PWD/Resources/update-public-key.txt"
print -- '已生成私钥和 Resources/update-public-key.txt。请妥善保存私钥，不要提交到仓库。'
