// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "SnapLite",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "SnapLite", targets: ["SnapLite"]),
        .executable(name: "SnapLiteFinder", targets: ["SnapLiteFinder"])
    ],
    targets: [
        .target(
            name: "SnapLiteFinderKit",
            path: "Sources/SnapLiteFinderKit"
        ),
        .executableTarget(
            name: "SnapLite",
            dependencies: ["SnapLiteFinderKit"],
            path: "Sources/SnapLite"
        ),
        .executableTarget(
            name: "SnapLiteFinder",
            dependencies: ["SnapLiteFinderKit"],
            path: "Sources/SnapLiteFinder",
            swiftSettings: [.unsafeFlags(["-application-extension"])],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"])]
        )
    ]
)
