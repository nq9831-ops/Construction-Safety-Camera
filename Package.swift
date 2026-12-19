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
        // 管理台的纯逻辑层：备份包 IO、台账查询、验真引擎、周报聚合与 PDF 排版。
        // 与 macOS App target（XcodeGen 里的 MacStation）编译同一批源文件——
        // 这里抽出来是为了让 `swift test` 能直接覆盖这些逻辑，不需要启动 App。
        // 只收不依赖 SwiftUI/AppKit 的文件；界面层（MSToken/视图）不进本 target。
        .target(
            name: "MacStationCore",
            dependencies: ["CSCore"],
            path: "MacStation",
            exclude: [
                "MacStationApp.swift",
                "Design",
                "Support/OpenPanel.swift",
                "Ledger/RootView.swift",
                "Ledger/LedgerPaneView.swift",
                "Ledger/ImportSheetView.swift",
                "Ledger/PhotoPreviewWindow.swift",
                "Verify/VerifyStationView.swift",
                "Report/WeeklyReportView.swift",
            ],
            sources: [
                "Support/DisplaySupport.swift",
                "Core/BackupPackage.swift",
                "Core/PackageIO.swift",
                "Core/PackageLibraryStore.swift",
                "Core/ExtendedSnapshot.swift",
                "Ledger/LedgerQuery.swift",
                "Verify/VerificationEngine.swift",
                "Report/WeeklyReportBuilder.swift",
                "PDF/PDFCanvas.swift",
                "Verify/VerificationReportPDF.swift",
                "Report/WeeklyReportPDF.swift",
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(name: "CSCoreTests", dependencies: ["CSCore"]),
        // 测试向量生成器：产出 docs/vectors/ 的备份格式样本（见 docs/backup-format-spec-v1.md §9）。
        .executableTarget(
            name: "csc-vectors",
            dependencies: ["CSCore"],
            path: "Sources/csc-vectors"
        ),
        .testTarget(
            name: "MacStationCoreTests",
            dependencies: ["MacStationCore", "CSCore"],
            path: "Tests/MacStationCoreTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
