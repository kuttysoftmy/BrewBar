// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BrewBar",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(
            name: "BrewBarCore",
            targets: ["BrewBarCore"]
        ),
        .executable(
            name: "BrewBar",
            targets: ["BrewBar"]
        )
    ],
    targets: [
        .target(
            name: "BrewBarCore"
        ),
        .executableTarget(
            name: "BrewBar",
            dependencies: ["BrewBarCore"]
        ),
        .testTarget(
            name: "BrewBarCoreTests",
            dependencies: ["BrewBarCore"]
        )
    ]
)
