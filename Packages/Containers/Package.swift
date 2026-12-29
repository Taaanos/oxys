// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "Containers",
    platforms: [.macOS(.v27)],
    products: [
        .library(name: "Containers", targets: ["Containers"]),
        // Non-shipped oracle wrapper shared by PreviewSpike, ExtractBench, and ContainersTests.
        .library(name: "PreviewOracle", targets: ["PreviewOracle"]),
    ],
    targets: [
        .target(name: "Containers"),
        .target(name: "PreviewOracle"),
        // F-03 spike tool: lists, verifies against a reference extractor, and times embedded previews.
        .executableTarget(name: "PreviewSpike", dependencies: ["Containers", "PreviewOracle"]),
        // F-02 tool: JSON manifest of a corpus folder (camera, format, pixel size, embedded preview sizes).
        .executableTarget(name: "CorpusManifest", dependencies: ["Containers"]),
        .testTarget(name: "ContainersTests", dependencies: ["Containers", "PreviewOracle"]),
    ]
)
