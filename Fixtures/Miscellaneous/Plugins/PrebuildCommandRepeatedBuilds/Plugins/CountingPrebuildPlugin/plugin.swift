import Foundation
import PackagePlugin

#if os(Android)
let touchExecutable = "/system/bin/touch"
let touchArguments: [String] = []
#elseif os(Windows)
let touchExecutable = "C:/Windows/System32/cmd.exe"
let touchArguments = ["/c", "copy", "NUL"]
#else
let touchExecutable = "/usr/bin/touch"
let touchArguments: [String] = []
#endif

/// Appends a line to a log each time SwiftPM asks for target A's build commands, which happens each time it sets up
/// the build, and returns a prebuild command that creates an empty Swift file.
@main
struct CountingPrebuildPlugin: BuildToolPlugin {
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

        let outputDirectory = context.pluginWorkDirectoryURL.appending(path: "Generated")
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let output = outputDirectory.appending(path: "Prebuilt.swift")
        return [
            .prebuildCommand(
                displayName: "Creating \(output.lastPathComponent)",
                executable: URL(fileURLWithPath: touchExecutable),
                arguments: touchArguments + [output.path],
                outputFilesDirectory: outputDirectory
            ),
        ]
    }
}
