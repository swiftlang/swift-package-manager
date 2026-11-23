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
struct CMakeBuilderPlugin: BuildToolPlugin {
    func createBuildCommands(
        context: PluginContext,
        target: Target,
        pluginSettings: [PluginSetting]
    ) async throws -> [Command] {
        let toolchainGen = try context.tool(named: "CMakeToolchainGen")
        let cmake = try findInPath("cmake")

        let buildDir = context.pluginWorkDirectoryURL.appending(path: "build-$(CONFIGURATION)$(PLATFORM)")
        let installDir = context.pluginWorkDirectoryURL.appending(path: "install-$(CONFIGURATION)$(PLATFORM)")
        let productsDir = URL(filePath: "/$(PRODUCTS_DIR)")

        let toolchainFile = buildDir.appending(path: "toolchain.cmake")
        let buildFile = buildDir.appending(path: "build.ninja")

        var environment = ["HOME": ProcessInfo.processInfo.environment["HOME"]!]
        if let developerDir = ProcessInfo.processInfo.environment["DEVELOPER_DIR"] {
            environment["DEVELOPER_DIR"] = developerDir
        }
        // Needed to build for Android
        if let androidHome = ProcessInfo.processInfo.environment["ANDROID_HOME"] {
            environment["ANDROID_HOME"] = androidHome
        }
        if let androidNdkHome = ProcessInfo.processInfo.environment["ANDROID_NDK_HOME"] {
            environment["ANDROID_NDK_HOME"] = androidNdkHome
        }
        environment["JDK_JAVAC_OPTIONS"] = "--release 17"

        let buildOutputs: [Platform?: [URL]] = pluginSettings.filter({ $0.name == "output" }).reduce(into: [:]) {
            let urls = $1.value.map { buildDir.appending(path: $0) }
            if let platforms = $1.condition?.platforms, !platforms.isEmpty {
                for platform in platforms {
                    $0[platform, default: []].append(contentsOf: urls)
                }
            } else {
                $0[nil, default: []].append(contentsOf: urls)
            }
        }

        var cmakeArgs: [Platform?: [String]] = pluginSettings.filter({ $0.name == "cmakeArg" }).reduce(into: [:]) {
            if let platforms = $1.condition?.platforms, !platforms.isEmpty {
                for platform in platforms {
                    $0[platform, default: []].append(contentsOf: $1.value)
                }
            } else {
                $0[nil, default: []].append(contentsOf: $1.value)
            }
        }

        let prefixPaths = target.dependencies.flatMap {
            switch $0 {
                case .target(let target):
                    return target.targetSettings.filter({ $0.name == "cmakePrefixPath" }).flatMap(\.value)
                case .product(let product):
                    return product.targets.flatMap {
                        $0.targetSettings.filter({ $0.name == "cmakePrefixPath" }).flatMap(\.value)
                    }
                default:
                    return []
            }
        }
        if !prefixPaths.isEmpty {
            let paths = prefixPaths.joined(separator: ";")
            cmakeArgs[nil, default: []] += [
                "-DCMAKE_PREFIX_PATH=\(paths)",
                // Needed for Android since it overrides the prefix path
                "-DCMAKE_FIND_ROOT_PATH=\(paths)",
            ]
        }

        let targetArgs: [Platform?: [String]] = pluginSettings.filter({ $0.name == "buildTarget" }).reduce(into: [:]) {
            let args = $1.value.flatMap { ["--target", $0] }
            if let platforms = $1.condition?.platforms, !platforms.isEmpty {
                for platform in platforms {
                    $0[platform, default: []].append(contentsOf: args)
                }
            } else {
                $0[nil, default: []].append(contentsOf: args)
            }
        }

        let products: [BuildProduct] = pluginSettings.filter({ $0.name == "product" }).flatMap { buildProduct in
            buildProduct.value.map {
                .buildProduct(
                    installDir.appending(path: $0),
                    buildProduct.condition
                )
            }
        }

        let installOutputs: [Platform?: [URL]] = products.reduce(into: [:]) {
            if let platforms = $1.condition?.platforms, !platforms.isEmpty {
                for platform in platforms {
                    $0[platform, default: []].append($1.url)
                }
            } else {
                $0[nil, default: []].append($1.url)
            }
        }

        let configureArgs = [
            "-G", "Ninja",
            "-S", target.directoryURL.path,
            "-B", buildDir.path,
            "-Wno-author", // TODO: remember why this is here
        ] + (cmakeArgs[nil] ?? [])

        let buildArgs = [
            "--build", buildDir.path,
        ] + (targetArgs[nil] ?? [])

        return [
            .buildCommand(
                displayName: "CMake Toolchain Generation \(target.name)",
                executable: toolchainGen.url,
                arguments: [
                    "--toolchain-file", toolchainFile.path,
                    "--triple", "$(TRIPLE)",
                ],
                environment: environment,
                outputFiles: [toolchainFile],
                .when(platforms: [.android])
            ),
            .buildCommand(
                displayName: "CMake Configure \(target.name)",
                executable: cmake,
                arguments: configureArgs + (cmakeArgs[.macOS] ?? []),
                environment: environment,
                outputFiles: [buildFile],
                .when(platforms: [.macOS])
            ),
            .buildCommand(
                displayName: "CMake Configure \(target.name)",
                executable: cmake,
                arguments: configureArgs + (cmakeArgs[.windows] ?? []),
                environment: environment,
                outputFiles: [buildFile],
                .when(platforms: [.windows])
            ),
            .buildCommand(
                displayName: "CMake Configure \(target.name)",
                executable: cmake,
                arguments: configureArgs + (cmakeArgs[.android] ?? []) + ["--toolchain", toolchainFile.path],
                environment: environment,
                inputFiles: [toolchainFile],
                outputFiles: [buildFile],
                .when(platforms: [.android])
            ),
            .buildCommand(
                displayName: "CMake Build \(target.name)",
                executable: cmake,
                arguments: buildArgs + (targetArgs[.macOS] ?? []),
                environment: environment,
                inputFiles: [buildFile],
                outputFiles: (buildOutputs[nil] ?? []) + (buildOutputs[.macOS] ?? []),
                alwaysOutOfDate: true,
                .when(platforms: [.macOS])
            ),
            .buildCommand(
                displayName: "CMake Build \(target.name)",
                executable: cmake,
                arguments: buildArgs + (targetArgs[.windows] ?? []),
                environment: environment,
                inputFiles: [buildFile],
                outputFiles: (buildOutputs[nil] ?? []) + (buildOutputs[.windows] ?? []),
                alwaysOutOfDate: true,
                .when(platforms: [.windows])
            ),
            .buildCommand(
                displayName: "CMake Build \(target.name)",
                executable: cmake,
                arguments: buildArgs + (targetArgs[.android] ?? []),
                environment: environment,
                inputFiles: [buildFile],
                outputFiles: (buildOutputs[nil] ?? []) + (buildOutputs[.android] ?? []),
                alwaysOutOfDate: true,
                .when(platforms: [.android])
            ),
            .buildCommand(
                displayName: "CMake Install \(target.name)",
                executable: cmake,
                arguments: [
                    "--install", buildDir.path,
                    "--prefix", installDir.path,
                ],
                environment: environment,
                inputFiles: (buildOutputs[nil] ?? []) + (buildOutputs[.macOS] ?? []),
                outputFiles: (installOutputs[nil] ?? []) + (installOutputs[.macOS] ?? []),
                .when(platforms: [.macOS])
            ),
            .buildCommand(
                displayName: "CMake Install \(target.name)",
                executable: cmake,
                arguments: [
                    "--install", buildDir.path,
                    "--prefix", installDir.path,
                ],
                environment: environment,
                inputFiles: (buildOutputs[nil] ?? []) + (buildOutputs[.windows] ?? []),
                outputFiles: (installOutputs[nil] ?? []) + (installOutputs[.windows] ?? []),
                .when(platforms: [.windows])
            ),
            .buildCommand(
                displayName: "CMake Install \(target.name)",
                executable: cmake,
                arguments: [
                    "--install", buildDir.path,
                    "--prefix", installDir.path,
                ],
                environment: environment,
                inputFiles: (buildOutputs[nil] ?? []) + (buildOutputs[.android] ?? []),
                outputFiles: (installOutputs[nil] ?? []) + (installOutputs[.android] ?? []),
                .when(platforms: [.android])
            ),
            .targetInfo(
                cSettings: [
                    .headerSearchPath(installDir.lastPathComponent + "/include", usage: .public),
                ],
                targetSettings: [
                    .setting(name: "cmakePrefixPath", value: installDir.path)
                ],
                buildProducts: products
            )
        ]
    }
}

func findInPath(_ name: String) throws -> URL {
    #if os(Windows)
    let separator: Character = ";"
    let exeName = name + ".exe"
    #else
    let separator: Character = ":"
    let exeName = name
    #endif

    let env = ProcessInfo.processInfo.environment
    var dirs = (env["PATH"] ?? env["Path"] ?? "")
        .split(separator: separator)
        .map(String.init)

    #if os(macOS)
    // Xcode often launches builds with a minimal PATH, so add common install spots
    dirs += ["/opt/homebrew/bin", "/usr/local/bin"]
    #endif

    for dir in dirs {
        let candidate = URL(fileURLWithPath: dir).appendingPathComponent(exeName)
        if FileManager.default.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
    }
    throw CMakePluginError.toolNotFound(name)
}

enum CMakePluginError: Error, CustomStringConvertible {
    case toolNotFound(String)
    var description: String {
        switch self {
        case .toolNotFound(let name): "Could not find '\(name)' in PATH"
        }
    }
}
