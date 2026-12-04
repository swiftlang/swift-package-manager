import PackagePlugin

/// Requests one build per product named in the arguments (A, B and C by default), as plugins that build
/// several products one at a time do.
@main
struct BuildEachProduct: CommandPlugin {
    func performCommand(context: PluginContext, arguments: [String]) throws {
        for name in arguments.isEmpty ? ["A", "B", "C"] : arguments {
            let result = try packageManager.build(.product(name), parameters: .init(configuration: .debug))
            guard result.succeeded else {
                print(result.logText)
                throw BuildFailed(product: name)
            }
            for artifact in result.builtArtifacts {
                print("\(name): \(artifact.url.lastPathComponent) (\(artifact.kind))")
            }
        }
    }
}

struct BuildFailed: Error, CustomStringConvertible {
    let product: String
    var description: String { "building \(self.product) failed" }
}
