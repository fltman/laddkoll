// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Laddkoll",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Laddkoll",
            path: "Sources/Laddkoll",
            linkerSettings: [.linkedFramework("IOKit")]
        )
    ]
)
