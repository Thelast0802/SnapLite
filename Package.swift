// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "SnapLite",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(
            name: "SnapLite",
            targets: ["SnapLite"]
        )
    ],
    targets: [
        .executableTarget(
            name: "SnapLite",
            path: "Sources/SnapLite"
        )
    ]
)
