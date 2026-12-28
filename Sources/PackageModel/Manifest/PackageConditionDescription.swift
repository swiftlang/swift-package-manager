//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2014-2023 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

/// Represents a manifest condition.
public struct PackageConditionDescription: Codable, Hashable, Sendable {
    public let platformNames: [String]
    /// The names of the host platforms. The host is the machine that runs the build.
    public let hostPlatformNames: [String]
    public let config: String?
    public let traits: Set<String>?

    public init(platformNames: [String] = [], hostPlatformNames: [String] = [], config: String? = nil, traits: Set<String>? = nil) {
        assert(!(platformNames.isEmpty && hostPlatformNames.isEmpty && config == nil && traits == nil))
        self.platformNames = platformNames
        self.hostPlatformNames = hostPlatformNames
        self.config = config
        self.traits = traits
    }

    private enum CodingKeys: String, CodingKey {
        case platformNames, hostPlatformNames, config, traits
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.platformNames = try container.decode([String].self, forKey: .platformNames)
        // The key is optional, so that data from before host filters still decodes.
        self.hostPlatformNames = try container.decodeIfPresent([String].self, forKey: .hostPlatformNames) ?? []
        self.config = try container.decodeIfPresent(String.self, forKey: .config)
        self.traits = try container.decodeIfPresent(Set<String>.self, forKey: .traits)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(platformNames, forKey: .platformNames)
        // Encode the host filter only when it is set, so that existing encodings do not change.
        if !hostPlatformNames.isEmpty {
            try container.encode(hostPlatformNames, forKey: .hostPlatformNames)
        }
        try container.encodeIfPresent(config, forKey: .config)
        try container.encodeIfPresent(traits?.sorted(), forKey: .traits)
    }
}

/// One of possible conditions used in package manifests to restrict modules from being built for certain platforms or
/// build configurations.
public enum PackageCondition: Hashable, Sendable {
    case platforms(PlatformsCondition)
    case prebuilts(PrebuiltsCondition)
    case configuration(ConfigurationCondition)
    case traits(TraitCondition)

    public func satisfies(_ environment: BuildEnvironment) -> Bool {
        switch self {
        case .configuration(let configuration):
            return configuration.satisfies(environment)
        case .platforms(let platforms):
            return platforms.satisfies(environment)
        case .prebuilts(let prebuilts):
            return prebuilts.satisfies(environment)
        case .traits(let traits):
            return traits.satisfies(environment)
        }
    }

    public var platformsCondition: PlatformsCondition? {
        guard case let .platforms(platformsCondition) = self else {
            return nil
        }

        return platformsCondition
    }

    public var prebuiltsCondition: PrebuiltsCondition? {
        guard case let .prebuilts(prebuiltsCondition) = self else {
            return nil
        }

        return prebuiltsCondition
    }

    public var configurationCondition: ConfigurationCondition? {
        guard case let .configuration(configurationCondition) = self else {
            return nil
        }

        return configurationCondition
    }

    public var traitCondition: TraitCondition? {
        guard case let .traits(traitCondition) = self else {
            return nil
        }

        return traitCondition
    }

    public init(platforms: [Platform]) {
        self = .platforms(.init(platforms: platforms))
    }

    public init(configuration: BuildConfiguration) {
        self = .configuration(.init(configuration: configuration))
    }
}

/// Platforms condition implies that an assignment is valid on these platforms.
public struct PlatformsCondition: Hashable, Sendable {
    public let platforms: [Platform]

    public init(platforms: [Platform]) {
        assert(!platforms.isEmpty, "List of platforms should not be empty")
        self.platforms = platforms
    }

    public func satisfies(_ environment: BuildEnvironment) -> Bool {
        platforms.contains(environment.platform)
    }
}

public struct PrebuiltsCondition: Hashable, Sendable {
    public let whenHost: Bool

    public init(whenHost: Bool) {
        self.whenHost = whenHost
    }

    public func satisfies(_ environment: BuildEnvironment) -> Bool {
        // only asked from native build where prebuilts are not supported
        return false
    }
}

/// A configuration condition implies that an assignment is valid on
/// a particular build configuration.
public struct ConfigurationCondition: Hashable, Sendable {
    public let configuration: BuildConfiguration

    public init(configuration: BuildConfiguration) {
        self.configuration = configuration
    }

    public func satisfies(_ environment: BuildEnvironment) -> Bool {
        if environment.configuration == nil {
            return true
        } else {
            return configuration == environment.configuration
        }
    }
}


/// A traits condition that is satisfied if any of the traits mentioned are enabled.
public struct TraitCondition: Hashable, Sendable {
    public let traits: Set<String>

    public init(traits: Set<String>) {
        self.traits = traits
    }

    public func satisfies(_ environment: BuildEnvironment) -> Bool {
        // Traits are evaluted before the build environment is determined.
        // If this node is still in the graph, the trait musts be enabled.
        return true
    }
}

