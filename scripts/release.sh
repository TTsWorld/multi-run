#!/bin/zsh
# Adapted from MultiClaude (https://github.com/QuentinCar0n/multiclaude), Copyright 2026 Soma Labs, Apache License 2.0. Modified.
set -euo pipefail
cd "$(dirname "$0")/.."
version="${1:-}"
localBuild=0
(( $# )) && shift
if [[ "${1:-}" == --local ]]; then localBuild=1; shift; fi
versionPattern='^[0-9]+(\.[0-9]+){0,3}(-[A-Za-z0-9][A-Za-z0-9.-]*)?$'
[[ "$version" =~ $versionPattern && $# == 0 ]] || { print -u2 -- '用法：scripts/release.sh <版本> [--local]'; exit 1; }
missing=()
[[ -n "${UPDATE_PRIVATE_KEY:-}" && -f "${UPDATE_PRIVATE_KEY:-}" ]] || missing+=('UPDATE_PRIVATE_KEY 指向的 Ed25519 私钥')
[[ -f Resources/update-public-key.txt ]] || missing+=('Resources/update-public-key.txt（先运行 update-key.sh）')
if (( !localBuild )); then
  [[ -n "${SIGN_IDENTITY:-}" ]] || missing+=('SIGN_IDENTITY 指定的 Developer ID Application 证书')
  if [[ -z "${NOTARY_PROFILE:-}" && ( -z "${NOTARY_KEY:-}" || -z "${NOTARY_KEY_ID:-}" || -z "${NOTARY_ISSUER:-}" ) ]]; then
    missing+=('NOTARY_PROFILE，或 NOTARY_KEY、NOTARY_KEY_ID、NOTARY_ISSUER 公证凭据')
  fi
fi
if (( ${#missing} )); then print -u2 -- "发布前缺少：${(j:；:)missing}"; exit 1; fi
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/clang
export CLANG_MODULE_CACHE_PATH="$PWD/.build/clang" SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/clang"
if (( !localBuild )); then
  security find-identity -v -p codesigning | /usr/bin/grep -F -- "$SIGN_IDENTITY" >/dev/null || { print -u2 -- '没有找到指定的代码签名证书。'; exit 1; }
  [[ -z "${NOTARY_KEY:-}" || -f "$NOTARY_KEY" ]] || { print -u2 -- 'NOTARY_KEY 指向的公证密钥不存在。'; exit 1; }
fi
swift scripts/update-sign.swift check "$UPDATE_PRIVATE_KEY" Resources/update-public-key.txt
scripts/build-app.sh --version "$version" --universal
app="$PWD/build/MultiRun.app"
staging="$(mktemp -d "$PWD/build/.release.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
notarize() {
  local submission="$1" artifact="$2"
  local result accepted
  result="$(xcrun notarytool submit "$submission" "${auth[@]}" --wait --output-format json)"
  accepted="$(print -r -- "$result" | /usr/bin/plutil -extract status raw -o - -)"
  [[ "$accepted" == Accepted ]] || { print -u2 -- '公证没有通过，请检查公证记录后重试。'; exit 1; }
  xcrun stapler staple "$artifact"
  xcrun stapler validate "$artifact"
}
if (( !localBuild )); then
  opts=(--force --options runtime --timestamp --sign "$SIGN_IDENTITY")
  /usr/bin/codesign "${opts[@]}" --identifier dev.multirun.cli "$app/Contents/Helpers/multirun"
  /usr/bin/codesign "${opts[@]}" --entitlements Resources/MultiRun.entitlements "$app"
  /usr/bin/codesign --verify --deep --strict "$app"
  if [[ -n "${NOTARY_PROFILE:-}" ]]; then auth=(--keychain-profile "$NOTARY_PROFILE")
  else auth=(--key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER"); fi
  /usr/bin/ditto -c -k --norsrc --noextattr --noqtn --keepParent "$app" "$staging/notarize.zip"
  notarize "$staging/notarize.zip" "$app"
fi
archive="$PWD/build/MultiRun-$version.zip"
/usr/bin/ditto -c -k --norsrc --noextattr --noqtn --keepParent "$app" "$archive"
swift scripts/update-sign.swift sign "$UPDATE_PRIVATE_KEY" "$archive" "$archive.sig"
mkdir "$staging/dmg"
/usr/bin/ditto "$app" "$staging/dmg/MultiRun.app"
/bin/ln -s /Applications "$staging/dmg/Applications"
/usr/bin/hdiutil create -quiet -ov -volname "Multi-run $version" -srcfolder "$staging/dmg" -format UDZO "$PWD/build/MultiRun-$version.dmg"
dmg="$PWD/build/MultiRun-$version.dmg"
if (( localBuild )); then /usr/bin/codesign --force --sign - "$dmg"
else /usr/bin/codesign "${opts[@]}" "$dmg"; notarize "$dmg" "$dmg"; fi
/usr/bin/codesign --verify "$dmg"
print -- "已生成 build/MultiRun-$version.zip、.zip.sig 和 .dmg；没有发布 Release。"
