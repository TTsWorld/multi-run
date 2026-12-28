// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MultiRun",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "MultiRunCore", targets: ["MultiRunCore"]),
        .executable(name: "MultiRunApp", targets: ["MultiRunApp"]),
        .executable(name: "multirun", targets: ["multirun"])
    ],
    targets: [
        .target(name: "MultiRunCore"),
        .executableTarget(name: "MultiRunApp", dependencies: ["MultiRunCore"]),
        .executableTarget(name: "multirun", dependencies: ["MultiRunCore"]),
        .testTarget(name: "MultiRunCoreTests", dependencies: ["MultiRunCore", "MultiRunApp", "multirun"])
    ],
    swiftLanguageModes: [.v5]
)
