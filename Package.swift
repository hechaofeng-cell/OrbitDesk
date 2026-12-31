// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OrbitDesk",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "OrbitDeskCore", targets: ["OrbitDeskCore"]),
        .executable(name: "OrbitDeskScheduler", targets: ["OrbitDeskScheduler"]),
        .executable(name: "OrbitDesk", targets: ["OrbitDeskApp"])
    ],
    targets: [
        .target(
            name: "OrbitDeskCore",
            path: "Sources/OrbitDeskCore"
        ),
        .executableTarget(name: "OrbitDeskScheduler", dependencies: ["OrbitDeskCore"]),
        .executableTarget(
            name: "OrbitDeskApp",
            dependencies: ["OrbitDeskCore"],
            path: "Sources/OrbitDeskApp",
            resources: [
                .copy("Resources")
            ]
        ),
        .testTarget(
            name: "OrbitDeskCoreTests",
            dependencies: ["OrbitDeskCore"],
            path: "Tests/OrbitDeskCoreTests"
        )
    ]
)
