// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "WeChatMask",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "wxprobe", targets: ["wxprobe"]),
        .executable(name: "WXClean", targets: ["WXClean"]),
    ],
    targets: [
        // 纯逻辑：不依赖 AppKit / ScreenCaptureKit / Vision，可完整单测
        .target(name: "MaskCore", swiftSettings: [.swiftLanguageMode(.v6)]),
        // 系统能力封装：窗口定位、权限、采集、OCR、图像读写
        .target(name: "ProbeKit", dependencies: ["MaskCore"]),
        // 阶段 0 探针命令行
        .executableTarget(name: "wxprobe", dependencies: ["MaskCore", "ProbeKit"]),
        // 菜单栏应用
        .executableTarget(name: "WXClean", dependencies: ["MaskCore", "ProbeKit"]),
        .testTarget(name: "MaskCoreTests", dependencies: ["MaskCore"]),
    ],
    swiftLanguageModes: [.v5]
)
