// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "HeartSpace",
    platforms: [
        .iOS(.v17),
    ],
    products: [
        // xtool bundles this library product into the iOS app.
        .library(name: "HeartSpace", targets: ["HeartSpace"]),
    ],
    dependencies: [
        // Kokoro neural voice on the Neural Engine (Core ML). Voice files download on first use.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.5"),
    ],
    targets: [
        // llama.cpp prebuilt for iOS (release b13041), runs the model on-device with Metal.
        .binaryTarget(name: "llama", path: "Vendor/build-apple/llama.xcframework"),
        .target(name: "HeartSpace", dependencies: ["llama", .product(name: "FluidAudio", package: "FluidAudio")]),
    ],
    swiftLanguageModes: [.v5]
)
