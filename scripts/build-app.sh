#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."

version=1.0.2
build_number=1
architectures=("$(uname -m)")
while (( $# )); do
    case "$1" in
        --version)
            (( $# >= 2 )) || { print -u2 -- "--version 需要版本号"; exit 1; }
            version=$2; shift 2 ;;
        --build)
            (( $# >= 2 )) || { print -u2 -- "--build 需要构建号"; exit 1; }
            build_number=$2; shift 2 ;;
        --universal) architectures=(arm64 x86_64); shift ;;
        *) print -u2 -- "用法：scripts/build-app.sh [--version 版本] [--build 构建号] [--universal]"; exit 1 ;;
    esac
done
export LC_ALL=C
if ! [[ "$version" =~ '^[0-9]+(\.[0-9]+){0,3}(-[a-zA-Z0-9][a-zA-Z0-9.-]*)?$' && "$build_number" =~ '^[0-9]+$' ]]; then
    print -u2 -- "版本号或构建号无效。"
    exit 1
fi

export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export MACOSX_DEPLOYMENT_TARGET=14.0
cache="$PWD/.build"
mkdir -p "$cache"/{cache,config,security,clang}
export CLANG_MODULE_CACHE_PATH="$cache/clang" SWIFTPM_MODULECACHE_OVERRIDE="$cache/clang"
mkdir -p build
rm -rf build/MultiRun.app
staging=$(mktemp -d "$PWD/build/.app.XXXXXX")
trap 'rm -rf "$staging"' EXIT
sdk=$(xcrun --sdk macosx --show-sdk-version)
[[ -n "$sdk" ]]

app="$staging/MultiRun.app"
contents="$app/Contents"
mkdir -p "$contents"/{MacOS,Helpers,Resources}
# 两种架构可能共用一个产物目录，每编译完一种就先取走。
for arch in "${architectures[@]}"; do
    args=(build -c release -debug-info-format none --disable-sandbox
        --cache-path "$cache/cache" --config-path "$cache/config" --security-path "$cache/security"
        -j 3 -Xlinker -platform_version -Xlinker macos -Xlinker 14.0 -Xlinker "$sdk" --triple "$arch-apple-macosx14.0")
    swift "${args[@]}" >&2
    products=$(swift "${args[@]}" --show-bin-path)
    mkdir "$staging/$arch"
    cp "$products/MultiRunApp" "$products/multirun" "$staging/$arch/"
done
# 写成循环而不是函数：zsh 在函数里因命令失败退出时不执行 EXIT 清理。
for name destination in MultiRunApp "$contents/MacOS/MultiRun" multirun "$contents/Helpers/multirun"; do
    if (( ${#architectures} == 2 )); then
        /usr/bin/lipo -create "$staging/arm64/$name" "$staging/x86_64/$name" -output "$destination"
    else
        cp "$staging/${architectures[1]}/$name" "$destination"
    fi
    chmod +x "$destination"
    recorded=("${(@f)$(xcrun vtool -show-build "$destination" | awk '$1 == "sdk" { print $2 }')}")
    if (( ${#recorded} != ${#architectures} || ${#recorded:#$sdk} )); then
        print -u2 -- "${destination:t} 记录的 SDK 版本是 ${recorded[*]:-空}，应为 $sdk"
        exit 1
    fi
done

plist="$contents/Info.plist"
cp Resources/Info.plist "$plist"
plutil -replace CFBundleShortVersionString -string "$version" "$plist"
plutil -replace CFBundleVersion -string "$build_number" "$plist"
if [[ -e Resources/update-public-key.txt ]]; then
    public_key=$(tr -d '\r\n' < Resources/update-public-key.txt)
    if ! [[ "$public_key" =~ '^[A-Za-z0-9+/]{43}=$' ]]; then
        print -u2 -- "更新公钥格式无效，需要 32 字节的 Base64 Ed25519 公钥。"
        exit 1
    fi
    plutil -insert MRUpdatePublicKey -string "$public_key" "$plist"
fi
cp LICENSE "$contents/Resources/"
for language in en zh-Hans; do
    strings="Resources/$language.lproj/InfoPlist.strings"
    plutil -extract NSAppleEventsUsageDescription raw -o - "$strings" >/dev/null
    cp -R "Resources/$language.lproj" "$contents/Resources/"
done
icons="$staging/icons"
mkdir "$icons"
icon_plist="$staging/icons.plist"
xcrun actool Resources/AppIcon.icon --compile "$icons" --app-icon AppIcon --platform macosx \
    --minimum-deployment-target 14.0 --output-partial-info-plist "$icon_plist" \
    --output-format human-readable-text --errors --warnings >&2
[[ -f "$icons/Assets.car" && -f "$icons/AppIcon.icns" ]]
cp "$icons/Assets.car" "$icons/AppIcon.icns" "$contents/Resources/"
for key in CFBundleIconFile CFBundleIconName; do
    value=$(plutil -extract "$key" raw -o - "$icon_plist")
    [[ -n "$value" ]]
    plutil -insert "$key" -string "$value" "$plist"
done
plutil -lint "$plist" Resources/MultiRun.entitlements >&2
/usr/bin/codesign --force --sign - --identifier dev.multirun.cli "$contents/Helpers/multirun"
/usr/bin/codesign --force --sign - --entitlements Resources/MultiRun.entitlements "$app"
/usr/bin/codesign --verify --deep --strict --verbose=2 "$app"

mv "$app" build/MultiRun.app
print -r -- "$PWD/build/MultiRun.app"
