// swift-tools-version: 6.0
import PackageDescription

// One target per layer. The arrows only point one way:
//   wingsuit (CLI) -> Mac / Voice / Models -> Core
// Core has no Apple UI frameworks in it, so the loop is testable anywhere.
let package = Package(
    name: "wingsuit",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "wingsuit", targets: ["wingsuit"]),
        .library(name: "WingsuitCore", targets: ["WingsuitCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.12.4")
    ],
    targets: [
        .target(name: "WingsuitCore"),
        .target(name: "WingsuitModels", dependencies: ["WingsuitCore"]),
        .target(name: "WingsuitMac", dependencies: ["WingsuitCore"]),
        .target(
            name: "WingsuitVoice",
            dependencies: ["WingsuitCore", .product(name: "FluidAudio", package: "FluidAudio")]
        ),
        .executableTarget(
            name: "wingsuit",
            dependencies: ["WingsuitCore", "WingsuitModels", "WingsuitMac", "WingsuitVoice"]
        ),
        .executableTarget(name: "hangar", path: "Sources/hangar"),
        .executableTarget(
            name: "WingsuitApp",
            dependencies: ["WingsuitCore", "WingsuitModels", "WingsuitMac", "WingsuitVoice"]
        ),
        .testTarget(name: "WingsuitCoreTests", dependencies: ["WingsuitCore"]),
    ],
    swiftLanguageModes: [.v5]
)
