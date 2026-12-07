// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Stratum",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "TelemetryCore", targets: ["TelemetryCore"]),
        .library(name: "StratumRuntime", targets: ["StratumRuntime"]),
        .executable(name: "stratum-cli", targets: ["StratumCLI"]),
        .executable(name: "Stratum", targets: ["StratumApp"]),
    ],
    targets: [
        .target(name: "TelemetryCore", linkerSettings: [.linkedFramework("SystemConfiguration")]),
        .target(name: "StratumRuntime"),
        .executableTarget(name: "StratumCLI", dependencies: ["TelemetryCore"]),
        .executableTarget(name: "StratumApp", dependencies: ["TelemetryCore", "StratumRuntime"], linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("CoreGraphics"), .linkedFramework("CoreText"), .linkedFramework("IOSurface"), .linkedFramework("QuartzCore"), .linkedFramework("IOKit")]),
        .testTarget(name: "TelemetryCoreTests", dependencies: ["TelemetryCore"]),
        .testTarget(name: "StratumRuntimeTests", dependencies: ["StratumRuntime"]),
    ],
    swiftLanguageModes: [.v5]
)
