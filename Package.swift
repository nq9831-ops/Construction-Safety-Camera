// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ConstructionSafetyCamera",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(name: "CSCore", targets: ["CSCore"]),
    ],
    targets: [
        .target(name: "CSCore"),
        .testTarget(name: "CSCoreTests", dependencies: ["CSCore"]),
        // 测试向量生成器：产出 docs/vectors/ 的备份格式样本（见 docs/backup-format-spec-v1.md §9）。
        .executableTarget(
            name: "csc-vectors",
            dependencies: ["CSCore"],
            path: "Sources/csc-vectors"
        ),
    ]
)
