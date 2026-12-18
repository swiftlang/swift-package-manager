//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2014-2020 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

import PackageGraph
public import PackageModel

public struct MockTarget {
    public enum `Type` {
        case regular, test, binary, macro, executable, plugin
    }

    public let name: String
    public let dependencies: [TargetDescription.Dependency]
    public let path: String?
    public let url: String?
    public let checksum: String?
    public let packageAccess: Bool
    public let settings: [TargetBuildSettingDescription.Setting]
    public let type: Type
    public let pluginUsages: [TargetDescription.PluginUsage]?
    public let pluginCapability: TargetDescription.PluginCapability?

    public init(
        name: String,
        dependencies: [TargetDescription.Dependency] = [],
        type: Type = .regular,
        pluginCapability: TargetDescription.PluginCapability? = nil,
        path: String? = nil,
        url: String? = nil,
        packageAccess: Bool = true,
        settings: [TargetBuildSettingDescription.Setting] = [],
        checksum: String? = nil,
        pluginUsages: [TargetDescription.PluginUsage]? = nil
    ) throws {
        self.name = name
        self.dependencies = dependencies
        self.type = type
        self.pluginCapability = pluginCapability
        self.path = path
        self.url = url
        self.packageAccess = packageAccess
        self.settings = settings
        self.checksum = checksum
        self.pluginUsages = pluginUsages
    }

    func convert(mirroredPackageNames: [String: String]) throws -> TargetDescription {
        let dependencies = self.dependencies.map { $0.renamingPackage(using: mirroredPackageNames) }
        switch self.type {
        case .regular:
            return try TargetDescription(
                name: self.name,
                dependencies: dependencies,
                path: self.path,
                exclude: [],
                sources: nil,
                publicHeadersPath: nil,
                type: .regular,
                packageAccess: packageAccess,
                settings: self.settings,
                pluginUsages: self.pluginUsages
            )
        case .test:
            return try TargetDescription(
                name: self.name,
                dependencies: dependencies,
                path: self.path,
                exclude: [],
                sources: nil,
                publicHeadersPath: nil,
                type: .test,
                packageAccess: packageAccess,
                settings: self.settings,
                pluginUsages: self.pluginUsages
            )
        case .binary:
            return try TargetDescription(
                name: self.name,
                dependencies: dependencies,
                path: self.path,
                url: self.url,
                exclude: [],
                sources: nil,
                publicHeadersPath: nil,
                type: .binary,
                packageAccess: packageAccess,
                settings: [],
                checksum: self.checksum
            )
        case .macro:
            return try TargetDescription(
                name: self.name,
                dependencies: dependencies,
                path: self.path,
                exclude: [],
                sources: nil,
                publicHeadersPath: nil,
                type: .macro,
                packageAccess: packageAccess,
                settings: self.settings,
                pluginUsages: self.pluginUsages
            )
        case .executable:
            return try TargetDescription(
                name: self.name,
                dependencies: dependencies,
                path: self.path,
                exclude: [],
                sources: nil,
                publicHeadersPath: nil,
                type: .executable,
                packageAccess: packageAccess,
                settings: self.settings,
                pluginUsages: self.pluginUsages
            )
        case .plugin:
            return try TargetDescription(
                name: self.name,
                dependencies: dependencies,
                path: self.path,
                exclude: [],
                sources: nil,
                publicHeadersPath: nil,
                type: .plugin,
                packageAccess: packageAccess,
                pluginCapability: pluginCapability,
                settings: self.settings,
            )
        }
    }
}
