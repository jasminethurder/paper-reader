// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "PaperReader",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "PaperReader", targets: ["PaperReader"]),
        .executable(name: "prtool", targets: ["prtool"]),
    ],
    targets: [
        // 核心逻辑：arXiv、LaTeX 解析/翻译/编译、Codex 客户端、文献库存储（不依赖 UI）
        .target(name: "PaperCore", path: "Sources/PaperCore"),
        // macOS SwiftUI 应用
        .executableTarget(name: "PaperReader", dependencies: ["PaperCore"], path: "Sources/PaperReader"),
        // 命令行调试工具（用于测试流水线）
        .executableTarget(name: "prtool", dependencies: ["PaperCore"], path: "Sources/prtool"),
        // 单元测试（swift test）
        .testTarget(name: "PaperCoreTests", dependencies: ["PaperCore"], path: "Tests/PaperCoreTests"),
    ]
)
