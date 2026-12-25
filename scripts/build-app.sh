#!/bin/zsh
# Adapted from MultiClaude (https://github.com/QuentinCar0n/multiclaude), Copyright 2026 Soma Labs, Apache License 2.0. Modified.
set -euo pipefail
cd "$(dirname "$0")/.."
version=1.0.0
buildNumber=1
universal=0
while (( $# )); do
  case "$1" in
    --version) version="${2:?--version 需要版本号}"; shift 2 ;;
    --build) buildNumber="${2:?--build 需要构建号}"; shift 2 ;;
    --universal) universal=1; shift ;;
    *) print -u2 -- '用法：scripts/build-app.sh [--version 版本] [--build 构建号] [--universal]'; exit 1 ;;
  esac
done
versionPattern='^[0-9]+(\.[0-9]+){0,3}(-[A-Za-z0-9][A-Za-z0-9.-]*)?$'
[[ "$version" =~ $versionPattern && "$buildNumber" == <-> ]] || { print -u2 -- '版本号或构建号无效。'; exit 1; }
app="$PWD/build/MultiRun.app"
rm -rf "$app"
mkdir -p build
staging="$(mktemp -d "$PWD/build/.MultiRun.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
bundle="$staging/MultiRun.app"
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export MACOSX_DEPLOYMENT_TARGET=14.0
B="$PWD/.build"
mkdir -p "$B"/{cache,config,security,clang}
export CLANG_MODULE_CACHE_PATH="$B/clang" SWIFTPM_MODULECACHE_OVERRIDE="$B/clang"
# SwiftPM 会把 LC_BUILD_VERSION 里的 sdk 写成最低系统版本，AppKit 就按旧应用显示旧样式。
sdk="$(xcrun --sdk macosx --show-sdk-version)"
flags=(--disable-sandbox --cache-path "$B/cache" --config-path "$B/config" --security-path "$B/security" -j 3
  -Xlinker -platform_version -Xlinker macos -Xlinker 14.0 -Xlinker "$sdk")
# 显式 triple 让通用构建的两个架构都使用 macOS 14。
if (( universal )); then
  for architecture in arm64 x86_64; do
    triple="$architecture-apple-macosx14.0"
    swift build -c release -debug-info-format none "${flags[@]}" --triple "$triple"
    products="$(swift build -c release -debug-info-format none "${flags[@]}" --triple "$triple" --show-bin-path)"
    for executable in MultiRunApp multirun; do cp "$products/$executable" "$staging/$executable-$architecture"; done
  done
  for executable in MultiRunApp multirun; do
    /usr/bin/lipo -create "$staging/$executable-arm64" "$staging/$executable-x86_64" -output "$staging/$executable"
  done
  products="$staging"
else
  triple="$(/usr/bin/uname -m)-apple-macosx14.0"
  swift build -c release -debug-info-format none "${flags[@]}" --triple "$triple"
  products="$(swift build -c release -debug-info-format none "${flags[@]}" --triple "$triple" --show-bin-path)"
fi
mkdir -p "$bundle/Contents"/{MacOS,Helpers,Resources}
cp "$products/MultiRunApp" "$bundle/Contents/MacOS/MultiRun"
cp "$products/multirun" "$bundle/Contents/Helpers/multirun"
# 工具链变了、链接参数不再生效时要在这里停下。每个架构各有一行 sdk。
expected="$sdk "
(( universal )) && expected+="$sdk "
for binary in "$bundle/Contents/MacOS/MultiRun" "$bundle/Contents/Helpers/multirun"; do
  actual="$(xcrun vtool -show-build "$binary" | /usr/bin/awk '$1 == "sdk" { printf "%s ", $2 }')"
  [[ "$actual" == "$expected" ]] || { print -u2 -- "${binary:t} 记录的 SDK 版本是 ${actual:-空}，应为 $expected"; exit 1; }
done
cp Resources/Info.plist "$bundle/Contents/Info.plist"
/usr/bin/plutil -replace CFBundleShortVersionString -string "$version" "$bundle/Contents/Info.plist"
/usr/bin/plutil -replace CFBundleVersion -string "$buildNumber" "$bundle/Contents/Info.plist"
if [[ -f Resources/update-public-key.txt ]]; then
  publicKey="$(tr -d '\r\n' < Resources/update-public-key.txt)"
  keyPattern='^[A-Za-z0-9+/]{43}=$'
  [[ "$publicKey" =~ $keyPattern ]] || { print -u2 -- '更新公钥格式无效，需要 32 字节的 Base64 Ed25519 公钥。'; exit 1; }
  /usr/bin/plutil -insert MRUpdatePublicKey -string "$publicKey" "$bundle/Contents/Info.plist"
fi
cp -R ThirdPartyNotices "$bundle/Contents/Resources/ThirdPartyNotices"
# 系统自己显示的文字按语言放；缺文件或缺键要在这里停下。
for language in en zh-Hans; do
  mkdir "$bundle/Contents/Resources/$language.lproj"
  cp "Resources/$language.lproj/InfoPlist.strings" "$bundle/Contents/Resources/$language.lproj/"
  /usr/bin/plutil -extract NSAppleEventsUsageDescription raw -o - "$bundle/Contents/Resources/$language.lproj/InfoPlist.strings" >/dev/null
done
icon="$staging/icon"
mkdir "$icon"
xcrun actool Resources/AppIcon.icon --compile "$icon" --app-icon AppIcon --platform macosx \
  --minimum-deployment-target 14.0 --output-partial-info-plist "$icon/Info.plist" \
  --output-format human-readable-text --errors --warnings
# actool 读不到源文件时也返回 0，缺产物或缺图标键要在这里停下。
cp "$icon/Assets.car" "$icon/AppIcon.icns" "$bundle/Contents/Resources/"
for key in CFBundleIconFile CFBundleIconName; do
  value="$(/usr/bin/plutil -extract "$key" raw -o - "$icon/Info.plist")"
  /usr/bin/plutil -replace "$key" -string "$value" "$bundle/Contents/Info.plist"
done
/usr/bin/plutil -lint "$bundle/Contents/Info.plist" Resources/MultiRun.entitlements
/usr/bin/codesign --force --sign - --identifier dev.multirun.cli "$bundle/Contents/Helpers/multirun"
/usr/bin/codesign --force --sign - --entitlements Resources/MultiRun.entitlements "$bundle"
/usr/bin/codesign --verify --deep --strict --verbose=2 "$bundle"
mv "$bundle" "$app"
print -r -- "$app"
