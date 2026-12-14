#!/bin/bash
# 只用 macOS 自带工具，独立打包，不覆盖日常运行的 .app。
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
work=$(mktemp -d "$PWD/build/.dmg.XXXXXXXX")
mounted=0
cleanup() {
    if [[ "$mounted" == 1 ]]; then
        hdiutil detach "$work/volume" || { echo "请手动推出 $work/volume" >&2; return 1; }
    fi
    rm -rf "$work"
}
trap cleanup EXIT
mkdir "$work/source" "$work/volume"
./Scripts/bundle-app.sh --test-dir "$work/source"
app=ChannelMonitor.app
binary=Contents/MacOS/ChannelMonitorApp
version=$(plutil -extract CFBundleShortVersionString raw "$work/source/$app/Contents/Info.plist")
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
# 直接扫描二进制，避免 strings 的输出过滤或管道提前结束造成漏检。
if LC_ALL=C grep -aFq '/Users/' "$work/source/$app/$binary"; then
    echo "拒绝打包：可执行文件包含 /Users/ 路径。" >&2
    exit 1
else
    status=$?
    [[ "$status" == 1 ]] || exit "$status"
fi
arch=$(uname -m)
[[ "$(lipo -archs "$work/source/$app/$binary")" == "$arch" ]]
output="$PWD/build/ChannelMonitor-$version-$arch.dmg"
ln -s /Applications "$work/source/Applications"
hdiutil create -quiet -format UDZO -fs HFS+ -volname "ChannelMonitor $version" \
    -srcfolder "$work/source" "$work/installer.dmg"
hdiutil verify "$work/installer.dmg"
hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$work/volume" "$work/installer.dmg"
mounted=1
test "$(readlink "$work/volume/Applications")" = /Applications
codesign --verify --strict --verbose=2 "$work/volume/$app"
cmp "$work/source/$app/$binary" "$work/volume/$app/$binary"
cmp Assets/ChannelMonitor.icns "$work/volume/$app/Contents/Resources/ChannelMonitor.icns"
hdiutil detach "$work/volume"
mounted=0
mv -f "$work/installer.dmg" "$output"
shasum -a 256 "$output"
