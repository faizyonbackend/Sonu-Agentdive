// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SonuLlama",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "SonuLlama",
            targets: ["SonuLlama"]
        ),
    ],
    targets: [
        .binaryTarget(
            name: "llama",
            url: "https://github.com/ggml-org/llama.cpp/releases/download/b10068/llama-b10068-xcframework.zip",
            checksum: "5238397dd4ca305c9db537c3ae106948909ba2605e77d2d3463ac2d2ca08cc8a"
        ),
        .target(
            name: "SonuLlama",
            dependencies: ["llama"],
            path: "Sources/SonuLlama",
            linkerSettings: [
                .linkedLibrary("c++")
            ]
        ),
    ]
)
