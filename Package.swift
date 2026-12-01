// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "CodexReader",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "CodexReader", targets: ["CodexReader"])],
    targets: [
        .executableTarget(name: "CodexReader"),
        .testTarget(name: "CodexReaderTests", dependencies: ["CodexReader"])
    ]
)
