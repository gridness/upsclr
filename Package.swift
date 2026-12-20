// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Upsclr",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .library(name: "UpsclrCore", targets: ["UpsclrCore"]),
        .executable(name: "upsclr", targets: ["UpsclrCLI"]),
        .executable(name: "UpsclrApp", targets: ["UpsclrApp"]),
        .executable(name: "compile-model", targets: ["CompileModel"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
        .package(url: "https://github.com/sparkle-project/Sparkle.git", from: "2.7.0"),
    ],
    targets: [
        .target(
            name: "UpsclrCore",
            path: "Sources/UpsclrCore"
        ),
        .executableTarget(
            name: "UpsclrCLI",
            dependencies: [
                "UpsclrCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
            path: "Sources/UpsclrCLI"
        ),
        .executableTarget(
            name: "UpsclrApp",
            dependencies: [
                "UpsclrCore",
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            path: "Sources/UpsclrApp"
        ),
        .executableTarget(
            name: "CompileModel",
            path: "Sources/CompileModel"
        ),
        .testTarget(
            name: "UpsclrCoreTests",
            dependencies: ["UpsclrCore"],
            path: "Tests/UpsclrCoreTests"
        ),
    ]
)
