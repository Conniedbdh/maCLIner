// swift-tools-version: 6.3
import PackageDescription

let package = Package(
    name: "macCLIner",
    platforms: [
        .macOS("27.0")
    ],
    products: [
        .executable(name: "mcl", targets: ["mcl"]),
        .library(name: "MclCore", targets: ["MclCore"]),
        .library(name: "MclTUI", targets: ["MclTUI"]),
    ],
    targets: [
        .target(
            name: "MclCore",
            path: "Sources/MclCore",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "MclTUI",
            dependencies: ["MclCore"],
            path: "Sources/MclTUI",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .executableTarget(
            name: "mcl",
            dependencies: ["MclCore", "MclTUI"],
            path: "Sources/mcl",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "MclCoreTests",
            dependencies: ["MclCore", "MclTUI"],
            path: "Tests/MclCoreTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
    ]
)
