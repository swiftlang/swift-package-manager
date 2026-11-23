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
struct ApkBuilderPlugin: BuildToolPlugin {
    func createBuildCommands(
        context: PluginContext,
        target: Target,
        pluginSettings: [PluginSetting]
    ) async throws -> [Command] {
        let builder = try context.tool(named: "ApkBuilder")
        let buildSubDir = "$(CONFIGURATION)$(PLATFORM)"
        let buildDir = context.pluginWorkDirectoryURL.appending(path: buildSubDir)
        let productsDir = URL(filePath: "/$(PRODUCTS_DIR)")

        let javaFiles: [URL] = (FileManager.default.subpaths(atPath: target.directoryURL.path)?.filter { $0.hasSuffix(".java") } ?? []).map {
            target.directoryURL.appending(path: $0)
        }
        let manifestFile = target.directoryURL.appending(path: "AndroidManifest.xml")

        var libs: [String] = []
        var jars: [String] = []

        recurseLinkDependencies(target: target) { dep in
            switch dep {
            case .product(let product):
                if let library = product as? LibraryProduct, library.kind == .dynamic {
                    libs.append(library.name)
                }
            case .target(let target):
                for buildProduct in target.buildProducts {
                    if let platforms = buildProduct.condition?.platforms, !platforms.contains(.android) {
                        continue
                    }
                }
                for targetSetting in target.targetSettings {
                    if let platforms = targetSetting.condition?.platforms, !platforms.contains(.android) {
                        continue
                    }
                    if targetSetting.name == "jarFile" {
                        jars += targetSetting.value
                    }
                }
            default:
                break
            }
        }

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

        let apk = buildDir.appending(component: target.name + ".apk")

        return [
            .buildCommand(
                displayName: "Building \(target.name).apk",
                executable: builder.url,
                arguments: [
                    "--name", target.name,
                    "--manifest-file", manifestFile.path,
                    "--output-dir", context.pluginWorkDirectoryURL.path,
                    "--swift-resource-dir", "$(SWIFT_RESOURCE_DIR)",
                    "--sysroot", "$(SYSROOT)",
                    "--products-dir", "$(PRODUCTS_DIR)",
                ] + javaFiles.flatMap { ["--java-file", $0.path] } +
                    libs.flatMap { ["--lib", $0] } +
                    jars.flatMap { ["--jar", $0] },
                environment: environment,
                inputFiles: javaFiles + [manifestFile] + [
                ],
                outputFiles: [apk],
                alwaysOutOfDate: false,
                .when(platforms: [.android])
            ),
            .targetInfo(
                buildProducts: [
                    .buildProduct(apk)
                ]
            )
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
}