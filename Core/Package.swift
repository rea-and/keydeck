// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "KeydeckCore",
    platforms: [.macOS(.v14)],
    products: [.library(name: "KeydeckCore", targets: ["KeydeckCore"])],
    targets: [
        .target(name: "KeydeckCore"),
        .testTarget(name: "KeydeckCoreTests", dependencies: ["KeydeckCore"]),
    ]
)
