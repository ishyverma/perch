// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Perch",
    platforms: [.macOS(.v14)],
    dependencies: [
        // Pinned to a reviewed commit: upstream asks users to track a branch, which can change under us.
        .package(url: "https://github.com/Jakubantalik/Libraries.dev", revision: "9194b0e215390773abbc753da506b35a081ad501"),
    ],
    targets: [
        .executableTarget(name: "Perch", dependencies: [
            .product(name: "ThinkingOrbsKit", package: "Libraries.dev"),
        ]),
        // Runs on every Claude status line update, so it is plain C: no runtime to load.
        .executableTarget(name: "PerchStatus"),
        .testTarget(name: "PerchTests", dependencies: ["Perch"]),
    ]
)
