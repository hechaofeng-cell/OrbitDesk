// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DeskSillMac",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "DeskSillCore", targets: ["DeskSillCore"]),
        .executable(name: "DeskSillAgent", targets: ["DeskSillApp"])
    ],
    targets: [
        .target(
            name: "DeskSillCore",
            path: "Sources/DeskSillCore"
        ),
        .executableTarget(
            name: "DeskSillApp",
            dependencies: ["DeskSillCore"],
            path: "Sources/DeskSillApp",
            resources: [
                .copy("Resources")
            ]
        ),
        .testTarget(
            name: "DeskSillCoreTests",
            dependencies: ["DeskSillCore"],
            path: "Tests/DeskSillCoreTests"
        )
    ]
)
