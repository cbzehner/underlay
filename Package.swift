// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Underlay",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "TelemetryCore", targets: ["TelemetryCore"]),
        .library(name: "UnderlayRuntime", targets: ["UnderlayRuntime"]),
        .executable(name: "underlay-cli", targets: ["UnderlayCLI"]),
        .executable(name: "Underlay", targets: ["UnderlayApp"]),
    ],
    targets: [
        .target(name: "TelemetryCore", linkerSettings: [.linkedFramework("SystemConfiguration"), .linkedFramework("IOKit")]),
        .target(name: "UnderlayRuntime", dependencies: ["TelemetryCore"]),
        .executableTarget(name: "UnderlayCLI", dependencies: ["TelemetryCore", "UnderlayRuntime"]),
        .executableTarget(name: "UnderlayApp", dependencies: ["TelemetryCore", "UnderlayRuntime"], linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("Carbon"), .linkedFramework("CoreGraphics"), .linkedFramework("CoreText"), .linkedFramework("IOSurface"), .linkedFramework("QuartzCore"), .linkedFramework("IOKit")]),
        .testTarget(name: "UnderlayAppTests", dependencies: ["UnderlayApp", "TelemetryCore", "UnderlayRuntime"]),
        .testTarget(name: "TelemetryCoreTests", dependencies: ["TelemetryCore"]),
        .testTarget(name: "UnderlayRuntimeTests", dependencies: ["TelemetryCore", "UnderlayRuntime"]),
    ],
    swiftLanguageModes: [.v5]
)
