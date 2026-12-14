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
    ]
)
