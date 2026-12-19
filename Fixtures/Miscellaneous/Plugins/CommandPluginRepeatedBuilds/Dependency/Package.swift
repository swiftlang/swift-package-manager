// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Dependency",
    products: [
        // No target of the root package uses this, but the root's build plan includes it anyway: a package's
        // direct dependencies contribute all of their products to the package graph.
        .executable(name: "DependencyTool", targets: ["DependencyTool"]),
    ],
    targets: [
        .executableTarget(name: "DependencyTool"),
    ]
)
