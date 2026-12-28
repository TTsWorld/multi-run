#!/bin/zsh
set -euo pipefail
usage() {
    print -u2 -- "用法：scripts/release.sh <版本> [--local [--no-update-key]]"
    exit 1
}
(( $# >= 1 && $# <= 3 )) || usage
version=$1; shift
local_release=0
with_key=1
if (( $# )); then
    [[ "$1" == --local ]] || usage
    local_release=1; shift
fi
if (( $# )); then
    [[ "$1" == --no-update-key ]] || usage
    with_key=0; shift
fi
export LC_ALL=C
[[ "$version" =~ '^[0-9]+(\.[0-9]+){0,3}(-[a-zA-Z0-9][a-zA-Z0-9.-]*)?$' ]] || usage

private_key=${UPDATE_PRIVATE_KEY:-}
notary_key=${NOTARY_KEY:-}
[[ -z "$private_key" ]] || private_key=${private_key:A}
[[ -z "$notary_key" ]] || notary_key=${notary_key:A}
cd "${0:A:h}/.."
public_key=Resources/update-public-key.txt
missing=()
if (( with_key )); then
    [[ -n "$private_key" && -f "$private_key" ]] || missing+=("UPDATE_PRIVATE_KEY 指向的 Ed25519 私钥")
    [[ -f "$public_key" ]] || missing+=("Resources/update-public-key.txt（先运行 update-key.sh）")
elif [[ -e "$public_key" || -L "$public_key" ]]; then
    print -u2 -- "用了 --no-update-key，但 Resources/update-public-key.txt 存在，公钥会编进应用。请先移开它。"
    exit 1
fi
if (( ! local_release )); then
    [[ -n "${SIGN_IDENTITY:-}" ]] || missing+=("SIGN_IDENTITY 指定的 Developer ID Application 证书")
    if [[ -z "${NOTARY_PROFILE:-}" && ( -z "$notary_key" || -z "${NOTARY_KEY_ID:-}" || -z "${NOTARY_ISSUER:-}" ) ]]; then
        missing+=("NOTARY_PROFILE，或 NOTARY_KEY、NOTARY_KEY_ID、NOTARY_ISSUER 公证凭据")
    fi
fi
if (( ${#missing} )); then
    print -u2 -- "发布前缺少：${(j:；:)missing}"
    exit 1
fi
credentials=()
if (( ! local_release )); then
    if ! identities=$(security find-identity -v -p codesigning) || [[ "$identities" != *"$SIGN_IDENTITY"* ]]; then
        print -u2 -- "没有找到指定的代码签名证书。"
        exit 1
    fi
    if [[ -n "$notary_key" && ! -f "$notary_key" ]]; then
        print -u2 -- "NOTARY_KEY 指向的公证密钥不存在。"
        exit 1
    fi
    if [[ -n "${NOTARY_PROFILE:-}" ]]; then
        credentials=(--keychain-profile "$NOTARY_PROFILE")
    else
        credentials=(--key "$notary_key" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER")
    fi
fi

export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/clang
export CLANG_MODULE_CACHE_PATH="$PWD/.build/clang" SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/clang"
if (( with_key )); then
    swift scripts/update-sign.swift check "$private_key" "$public_key"
fi
scripts/build-app.sh --version "$version" --universal
staging=$(mktemp -d "$PWD/build/.release.XXXXXX")
app="$PWD/build/MultiRun.app"
archive="$PWD/build/MultiRun-$version.zip"
signature="$archive.sig"
dmg="$PWD/build/MultiRun-$version.dmg"
finished=0
trap 'rm -rf "$staging"; if (( ! finished )); then rm -f "$archive" "$signature" "$dmg"; fi' EXIT
rm -f "$archive" "$signature" "$dmg"

# zsh 在函数里因命令失败退出时不执行 EXIT 清理，函数里要写明 exit。
zip_app() {
    /usr/bin/ditto -c -k --norsrc --noextattr --noqtn --keepParent "$app" "$1" || exit 1
}
notarize() {
    local response
    if ! response=$(xcrun notarytool submit "$1" "${credentials[@]}" --wait --output-format json) ||
        [[ "$(print -r -- "$response" | plutil -extract status raw -o - -)" != Accepted ]]; then
        print -u2 -- "公证没有通过，请检查公证记录后重试。"
        exit 1
    fi
    xcrun stapler staple "$2" && xcrun stapler validate "$2" || exit 1
}
if (( ! local_release )); then
    /usr/bin/codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" --identifier dev.multirun.cli "$app/Contents/Helpers/multirun"
    /usr/bin/codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" --entitlements Resources/MultiRun.entitlements "$app"
    /usr/bin/codesign --verify --deep --strict "$app"
    zip_app "$staging/notary.zip"
    notarize "$staging/notary.zip" "$app"
fi
zip_app "$archive"
if (( with_key )); then
    swift scripts/update-sign.swift sign "$private_key" "$archive" "$signature"
fi
mkdir "$staging/dmg"
/usr/bin/ditto "$app" "$staging/dmg/MultiRun.app"
ln -s /Applications "$staging/dmg/Applications"
/usr/bin/hdiutil create -quiet -ov -volname "Multi-run $version" -srcfolder "$staging/dmg" -format UDZO "$dmg"
if (( local_release )); then
    /usr/bin/codesign --force --sign - "$dmg"
else
    /usr/bin/codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$dmg"
    notarize "$dmg" "$dmg"
fi
/usr/bin/codesign --verify "$dmg"
finished=1
if (( with_key )); then
    print -- "已生成 build/MultiRun-$version.zip、.zip.sig 和 .dmg；没有发布 Release。"
else
    print -- "已生成 build/MultiRun-$version.zip 和 .dmg（没有更新公钥和 .sig）；没有发布 Release。"
fi
