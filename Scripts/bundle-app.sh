#!/bin/bash
set -euo pipefail

# 切到包根（脚本所在目录的上一级），保证任意 cwd 可跑
cd "$(dirname "$0")/.."

# 1. release 构建
# swift build 的附加参数，默认 --disable-sandbox：SwiftPM 的嵌套 manifest 沙盒在部分自动化环境内无法运行，
# 且本包无第三方依赖、去掉沙盒不损失保护。可用环境变量替换；
# 注意 /bin/bash 为 3.2.57，必须用单 dash 的 ${VAR-default}：显式设为空串（CHANNELMON_SWIFT_BUILD_FLAGS=""）才会去掉该参数，
# ${VAR:-default} 遇空串会回落默认值。
SWIFT_BUILD_FLAGS="${CHANNELMON_SWIFT_BUILD_FLAGS---disable-sandbox}"
swift build $SWIFT_BUILD_FLAGS -c release --product ChannelMonitorApp

# 2. 组装 .app
APP="$PWD/build/ChannelMonitor.app"
if [[ "${1:-}" == "--test-dir" ]]; then
  # 只在新目录内组装，不覆盖日常包，也不清空传入的目录。
  [[ $# == 2 && -d "$2" ]] || exit 2
  APP="$2/ChannelMonitor.app"
  mkdir "$APP"
else
  rm -rf "$APP"
fi
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/ChannelMonitorApp "$APP/Contents/MacOS/ChannelMonitorApp"

# 仅移除包内副本的调试符号，避免公开构建机路径。必须先处理再签名。
strip -S "$APP/Contents/MacOS/ChannelMonitorApp"
cp Assets/ChannelMonitor.icns "$APP/Contents/Resources/ChannelMonitor.icns"

# 3. 写 Info.plist
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>ChannelMonitor</string>
    <key>CFBundleIconFile</key>
    <string>ChannelMonitor.icns</string>
    <key>CFBundleIdentifier</key>
    <string>io.github.yhhomee.channelmonitor</string>
    <key>CFBundleExecutable</key>
    <string>ChannelMonitorApp</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

# 4. ad-hoc 签名
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"

# 5. 输出产物路径；可选 --launch
echo "$APP"
if [[ "${1:-}" == "--launch" ]]; then open "$APP"; fi
