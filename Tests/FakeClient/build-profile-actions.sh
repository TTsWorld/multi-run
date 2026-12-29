#!/bin/bash
set -euo pipefail
project="$(cd "$(dirname "$0")/../.." && pwd)"
products="${2:-}"
if [[ -z "$products" ]]; then
  # 两种架构可能共用一个产物目录，留下的不一定是本机架构，所以先按本机架构编译一次。
  args=(build -c release -debug-info-format none --disable-sandbox -j 3 --triple "$(/usr/bin/uname -m)-apple-macosx14.0")
  (cd "$project" && swift "${args[@]}" --product MultiRunCore >&2)
  products="$(cd "$project" && swift "${args[@]}" --show-bin-path)"
fi
objects=()
if [[ -f "$products/MultiRunCore.o" ]]; then
  objects+=("$products/MultiRunCore.o")
else
  for object in "$products/MultiRunCore.build/"*.o; do
    [[ -f "$object" ]] && objects+=("$object")
  done
fi
(( ${#objects[@]} )) || { printf '%s\n' '请先构建 MultiRunCore，再编译测试工具。' >&2; exit 1; }
exec xcrun swiftc -j 3 -parse-as-library -swift-version 5 -O -framework AppKit \
  -target "$(/usr/bin/uname -m)-apple-macosx14.0" -module-cache-path "$project/.build/clang" \
  -I "$products" -I "$products/Modules" \
  "${objects[@]}" "$project/Tests/FakeClient/ProfileActions.swift" -o "$1"
