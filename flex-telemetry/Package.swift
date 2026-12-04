// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "FlexTelemetry",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "FlexTelemetry", path: "Sources/FlexTelemetry")
    ]
)
