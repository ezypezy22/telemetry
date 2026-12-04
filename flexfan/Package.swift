// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "FlexFan",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "FlexFan", path: "Sources/FlexFan")
    ]
)
