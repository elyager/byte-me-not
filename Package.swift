// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ByteMeNot",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "ByteMeNotCore", targets: ["ByteMeNotCore"]),
        .executable(name: "ByteMeNot", targets: ["ByteMeNot"])
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.7.0")
    ],
    targets: [
        .target(
            name: "ByteMeNotCore",
            path: "Sources/ByteMeNotCore"
        ),
        .executableTarget(
            name: "ByteMeNot",
            dependencies: [
                "ByteMeNotCore",
                .product(name: "Sparkle", package: "Sparkle")
            ],
            path: "Sources/HandBitingPrototype"
        ),
        .testTarget(
            name: "ByteMeNotTests",
            dependencies: ["ByteMeNotCore"],
            path: "Tests/ByteMeNotTests"
        )
    ]
)
