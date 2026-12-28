//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

public import Basics
public import PackageModel

/// A package whose library target `MyLib` uses build tool plugins with and without a condition.
///
/// The plugin sources are on disk, so that the plugins compile and run. The manifest is in memory,
/// so that a test does not depend on the tools version of the installed toolchain.
///
/// The package has these plugins:
/// - `IOSGen` returns a build command. `MyLib` uses it with a `platforms: [.iOS]` condition.
/// - `AllGen` returns a build command. `MyLib` uses it without a condition.
/// - `PrebuildGen` returns a prebuild command. `MyLib` uses it only if the test gives a condition for it.
/// - `Lister` returns a build command whose display name lists the generated sources that it gets
///   from earlier plugins, for example `Lister: AllGen.swift`. `MyLib` uses it last, only if the test asks for it.
public struct ConditionalPluginPackage {
    /// The root directory of the package.
    public let packageDirectory: AbsolutePath

    /// The manifest of the package.
    public let manifest: Manifest

    /// Writes the package sources into `directory`.
    ///
    /// - Parameters:
    ///   - directory: The directory into which to write the package.
    ///   - prebuildPluginCondition: The condition of the usage of `PrebuildGen`,
    ///     or `nil` to not use that plugin.
    ///   - usesListingPlugin: Whether `MyLib` uses `Lister`.
    public init(
        in directory: AbsolutePath,
        prebuildPluginCondition: PackageConditionDescription? = nil,
        usesListingPlugin: Bool = false
    ) throws {
        let packageDirectory = directory.appending(components: "mypkg")
        let libraryDirectory = packageDirectory.appending(components: "Sources", "MyLib")
        try localFileSystem.createDirectory(libraryDirectory, recursive: true)
        try localFileSystem.writeFileContents(libraryDirectory.appending("file.swift"), string: "public struct MyLib {}")

        // Each plugin returns one command that writes a Swift file into the plugin work directory.
        for (plugin, isPrebuild) in [("IOSGen", false), ("AllGen", false), ("PrebuildGen", true)] {
            let command = isPrebuild
                ? """
                    .prebuildCommand(
                        displayName: "\(plugin)",
                        executable: URL(fileURLWithPath: "/usr/bin/touch"),
                        arguments: [output.path],
                        outputFilesDirectory: context.pluginWorkDirectoryURL
                    )
                    """
                : """
                    .buildCommand(
                        displayName: "\(plugin)",
                        executable: URL(fileURLWithPath: "/usr/bin/touch"),
                        arguments: [output.path],
                        outputFiles: [output]
                    )
                    """
            let pluginDirectory = packageDirectory.appending(components: "Plugins", plugin)
            try localFileSystem.createDirectory(pluginDirectory, recursive: true)
            try localFileSystem.writeFileContents(pluginDirectory.appending("plugin.swift"), string: """
                import Foundation
                import PackagePlugin
                @main struct \(plugin): BuildToolPlugin {
                    func createBuildCommands(context: PluginContext, target: Target) async throws -> [Command] {
                        let output = context.pluginWorkDirectoryURL.appendingPathComponent("\(plugin).swift")
                        return [\(command)]
                    }
                }
                """)
        }

        let listerDirectory = packageDirectory.appending(components: "Plugins", "Lister")
        try localFileSystem.createDirectory(listerDirectory, recursive: true)
        try localFileSystem.writeFileContents(listerDirectory.appending("plugin.swift"), string: """
            import Foundation
            import PackagePlugin
            @main struct Lister: BuildToolPlugin {
                func createBuildCommands(context: PluginContext, target: Target) async throws -> [Command] {
                    let sources = (target as? SourceModuleTarget)?.pluginGeneratedSources ?? []
                    let names = sources.map(\\.lastPathComponent).sorted().joined(separator: ", ")
                    let output = context.pluginWorkDirectoryURL.appendingPathComponent("Lister.swift")
                    return [.buildCommand(
                        displayName: "Lister: \\(names)",
                        executable: URL(fileURLWithPath: "/usr/bin/touch"),
                        arguments: [output.path],
                        outputFiles: [output]
                    )]
                }
            }
            """)

        var pluginUsages: [TargetDescription.PluginUsage] = [
            .plugin(name: "IOSGen", package: nil, condition: .init(platformNames: ["ios"])),
            .plugin(name: "AllGen", package: nil),
        ]
        if let prebuildPluginCondition {
            pluginUsages.append(.plugin(name: "PrebuildGen", package: nil, condition: prebuildPluginCondition))
        }
        if usesListingPlugin {
            pluginUsages.append(.plugin(name: "Lister", package: nil))
        }
        self.packageDirectory = packageDirectory
        self.manifest = Manifest.createRootManifest(
            displayName: "mypkg",
            path: packageDirectory,
            toolsVersion: .v6_0,
            targets: [
                try TargetDescription(name: "MyLib", pluginUsages: pluginUsages),
                try TargetDescription(name: "IOSGen", type: .plugin, pluginCapability: .buildTool),
                try TargetDescription(name: "AllGen", type: .plugin, pluginCapability: .buildTool),
                try TargetDescription(name: "PrebuildGen", type: .plugin, pluginCapability: .buildTool),
                try TargetDescription(name: "Lister", type: .plugin, pluginCapability: .buildTool),
            ]
        )
    }
}
