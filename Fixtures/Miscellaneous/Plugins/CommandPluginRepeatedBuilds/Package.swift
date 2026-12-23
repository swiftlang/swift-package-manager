// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CommandPluginRepeatedBuilds",
    dependencies: [
        // Provides an executable product that no target here depends on.
        .package(path: "Dependency"),
    ],
    targets: [
        .executableTarget(name: "A", plugins: ["CountingBuildToolPlugin"]),
        .executableTarget(name: "B"),
        .executableTarget(name: "C"),
        .plugin(name: "CountingBuildToolPlugin", capability: .buildTool()),
        .plugin(
            name: "BuildEachProduct",
            capability: .command(
                intent: .custom(
                    verb: "build-each-product",
                    description: "Builds each product with its own build request"
                )
            )
        ),
    ]
)
