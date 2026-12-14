#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# 将应用模型和 SwiftUI 视图直接链接到测试入口，不在产品程序里增加调试开关。
config=debug
optimization=-Onone
if [[ "${1:-}" == --performance ]]; then
    config=release
    optimization=-O
fi
swift build --disable-sandbox -c "$config" --target ChannelMonitorCore
swiftc "$optimization" -parse-as-library -I .build/"$config"/Modules \
    .build/"$config"/ChannelMonitorCore.build/*.swift.o \
    Sources/ChannelMonitorApp/AppModel.swift Sources/ChannelMonitorApp/MainWindow/*.swift \
    Tests/AppLifecycleTests.swift Tests/WindowReview.swift -o .build/test-app-model
.build/test-app-model "$@"
