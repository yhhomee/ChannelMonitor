// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ChannelMonitor",
    platforms: [
        .macOS(.v14)
    ],
    targets: [
        .target(
            name: "ChannelMonitorCore",
            path: "Sources/ChannelMonitorCore"
        ),
        .executableTarget(
            name: "channelmon",
            dependencies: ["ChannelMonitorCore"],
            path: "Sources/channelmon"
        ),
        // 菜单栏 App（M2-1 骨架）：只依赖 Core；AppKit/SwiftUI 仅在此目标内 import。
        .executableTarget(
            name: "ChannelMonitorApp",
            dependencies: ["ChannelMonitorCore"],
            path: "Sources/ChannelMonitorApp"
        ),
        // 本机无 Xcode（仅 CLT），XCTest/Swift Testing 不可用；
        // 用可执行断言目标替代，接入 Xcode 后迁移回 testTarget。
        .executableTarget(
            name: "channelmon-tests",
            dependencies: ["ChannelMonitorCore"],
            path: "Tests/ChannelMonitorTests"
        ),
    ]
)