// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "HandBitingPrototype",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "HandBitingPrototype", targets: ["HandBitingPrototype"])
    ],
    targets: [
        .executableTarget(
            name: "HandBitingPrototype",
            path: "Sources/HandBitingPrototype"
        )
    ]
)
