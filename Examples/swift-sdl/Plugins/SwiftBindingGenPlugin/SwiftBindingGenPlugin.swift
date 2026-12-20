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
import PackagePlugin
import Foundation

@main
struct SwiftBindingGenPlugin: BuildToolPlugin {
    func createBuildCommands(
        context: PluginContext,
        target: Target,
        pluginSettings: [PluginSetting]
    ) async throws -> [Command] {
        let generator = try context.tool(named: "SwiftBindingGenerator")
        let workDir = context.pluginWorkDirectoryURL

        // TODO conditional headers
        var headerContents: String = ""

        let prologue = pluginSettings.filter({ $0.name == "headerPrologue"}).flatMap(\.value)
        if !prologue.isEmpty {
            headerContents += prologue.joined(separator: "\n") + "\n"
        }

        let includes = pluginSettings.filter({ $0.name == "headerInclude"}).flatMap(\.value)
        if includes.isEmpty {
            Diagnostics.error("Requires at least one included header file, `headerInclude`")
            return []
        }

        headerContents += includes.map({ "#include <\($0)>" }).joined(separator: "\n") + "\n"

        let epilogue = pluginSettings.filter({ $0.name == "headerEpilogue"}).flatMap(\.value)
        if !epilogue.isEmpty {
            headerContents += epilogue.joined(separator: "\n") + "\n"
        }

        try headerContents.write(to: workDir.appending(path: "\(target.name).h"), atomically: true, encoding: .utf8)

        var headerPath: [String] = []
        var includePath: [String] = []
        var imports: [String] = []
        var inputHeaders: [URL] = []
        for dependency in target.dependencies {
            if case let .target(depTarget) = dependency {
                if let sourceTarget = depTarget as? SourceModuleTarget {
                    guard sourceTarget.kind == .generic else {
                        continue
                    }

                    imports.append(sourceTarget.name)
                    for cSetting in depTarget.cSettings {
                        // TODO, should private settings even be here?
                        if cSetting.name == .headerSearchPath, (cSetting.usage == .public || cSetting.usage == .interface) {
                            includePath += cSetting.value.map { depTarget.directoryURL.appending(path: $0).path }
                        }
                    }
                } else if depTarget is CustomTarget {
                    for cSetting in depTarget.cSettings {
                        // TODO, should private settings even be here?
                        if cSetting.name == .headerSearchPath, (cSetting.usage == .public || cSetting.usage == .interface) {
                            headerPath += cSetting.value.map { depTarget.directoryURL.appending(path: $0).path }
                        }
                    }

                    recurseLinkDependencies(target: depTarget) {
                        guard case let .target(linkTarget) = $0 else {
                            return
                        }

                        for cSetting in linkTarget.cSettings {
                            // TODO, should private settings even be here?
                            if cSetting.name == .headerSearchPath, (cSetting.usage == .public || cSetting.usage == .interface) {
                                includePath += cSetting.value.map { linkTarget.directoryURL.appending(path: $0).path }
                            }
                        }
                    }

                    for product in depTarget.buildProducts {
                        for include in includes {
                            if product.url.path.hasSuffix("/\(include)") {
                                var url = URL.buildProductsDir
                                if let subdir = product.subDir {
                                    url.append(path: subdir)
                                }
                                url.append(path: product.url.lastPathComponent)
                                inputHeaders.append(url)
                            }
                        }
                    }
                }
            }
        }

        var environment = ["HOME": ProcessInfo.processInfo.environment["HOME"]!]
        if let developerDir = ProcessInfo.processInfo.environment["DEVELOPER_DIR"] {
            environment["DEVELOPER_DIR"] = developerDir
        }

        var arguments: [String] = [
            "--module-name", target.name,
            "--output-dir", context.pluginWorkDirectoryURL.path,
            "--triple", .triple,
            "--sysroot", URL.sysroot.path,
        ]
        arguments += headerPath.flatMap { ["--header-path", $0] }
        arguments += includePath.flatMap { ["--include-path", $0] }
        arguments += imports.flatMap { ["--import", $0] }

        return [
            .buildCommand(
                displayName: "Swift Binding Generator",
                executable: generator.url,
                arguments: arguments,
                environment: environment,
                inputFiles: [
                    workDir.appending(path: "\(target.name).h"),
                ] + inputHeaders,
                outputFiles: [
                    workDir.appending(path: "module.modulemap"),
                    workDir.appending(path: "\(target.name).apinotes"),
                    workDir.appending(path: "\(target.name).swift"),
                ]
            ),
        ]
    }
}

func recurseLinkDependencies(target: Target, body: (TargetDependency) -> ()) {
    var visited: Set<String> = []

    func visit(_ target: Target) {
        guard !visited.contains(target.name) else {
            return
        }
        visited.insert(target.name)

        for dep in target.dependencies {
            body(dep)

            switch dep {
            case .target(let target):
                if let sourceModule = target as? SourceModuleTarget, sourceModule.kind != .generic {
                    // Only follow regular source modules or non-source modules
                    continue
                }

                visit(target)
            case .product(let product):
                // Only follow library targets
                guard product is LibraryProduct else {
                    continue
                }

                for target in product.targets {
                    visit(target)
                }
            default:
                break
            }
        }
    }

    visit(target)
}
