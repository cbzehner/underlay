// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Stratum",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "TelemetryCore", targets: ["TelemetryCore"]),
        .executable(name: "stratum-cli", targets: ["StratumCLI"]),
    ],
    targets: [
        .target(name: "TelemetryCore", linkerSettings: [.linkedFramework("SystemConfiguration")]),
        .executableTarget(name: "StratumCLI", dependencies: ["TelemetryCore"]),
        .testTarget(name: "TelemetryCoreTests", dependencies: ["TelemetryCore"]),
    ],
    swiftLanguageModes: [.v5]
)
