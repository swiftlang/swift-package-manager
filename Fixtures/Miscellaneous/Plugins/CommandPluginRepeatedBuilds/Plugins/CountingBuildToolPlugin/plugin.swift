import Foundation
import PackagePlugin

/// Appends a line to `invocations.log` in its work directory each time SwiftPM asks for target A's build
/// commands. SwiftPM does that once per build plan, so the log counts how many times the package was planned.
@main
struct CountingBuildToolPlugin: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
        let log = context.pluginWorkDirectoryURL.appending(path: "invocations.log")
        let line = Data("planned \(target.name)\n".utf8)
        if let handle = try? FileHandle(forWritingTo: log) {
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
        } else {
            try line.write(to: log)
        }
        return []
    }
}
