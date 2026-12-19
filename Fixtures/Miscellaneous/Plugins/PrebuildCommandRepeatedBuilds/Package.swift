// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PrebuildCommandRepeatedBuilds",
    targets: [
        .executableTarget(name: "A", plugins: ["CountingPrebuildPlugin"]),
        .plugin(name: "CountingPrebuildPlugin", capability: .buildTool()),
    ]
)
