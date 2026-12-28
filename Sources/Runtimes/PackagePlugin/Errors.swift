//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2021-2022 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

/// Errors thrown while a plugin operates.
public enum PluginContextError: Error {
    /// Could not find a tool with the given name.
    ///
    /// No plugin dependency or host-provided search directory contains an
    /// executable with the given name.
    case toolNotFound(name: String)

    /// A declared binary tool has no variant that supports the platform on which
    /// the plugin runs.
    case toolNotSupportedOnTargetPlatform(name: String)

    /// Could not find a target with the given name.
    case targetNotFound(name: String, package: Package)

    /// Could not find a product with the given name.
    case productNotFound(name: String, package: Package)
}

extension PluginContextError: CustomStringConvertible {
    /// The string representation of the error.
    public var description: String {
        switch self {
        case .toolNotFound(let name):
            return "Plugin does not have access to a tool named ‘\(name)’"
        case .toolNotSupportedOnTargetPlatform(let name):
            return "Tool ‘\(name)’ is not supported on the target platform"
        case .targetNotFound(let name, let package):
            return "Package ‘\(package.displayName)’ has no target named ‘\(name)’"
        case .productNotFound(let name, let package):
            return "Package ‘\(package.displayName)’ has no product named ‘\(name)’"
        }
    }
}

/// An error type that only includes an exit code.
///
/// Throw this error from ``CommandPlugin/performCommand(context:arguments:)`` to specify the exit
/// code of `swift package` without presenting an error to the user. If the exit code represents a
/// failure, use ``Diagnostics`` to describe it before throwing.
///
/// Prefer codes from `2` through `63` for outcomes that a script needs to tell apart. SwiftPM uses `1` and
/// `64` for its own failures, and shells use `126` and above for commands that can't run or that a signal ends.
///
/// Except on Windows, a code outside of the range from `0` through `255` results in exit code `255`.
@available(_PackageDescription, introduced: 6.5)
public struct ExitCode: Error, RawRepresentable, Hashable {
    /// The exit code represented by this instance.
    public var rawValue: Int32

    /// Creates a new `ExitCode` with the given code.
    public init(_ code: Int32) {
        self.rawValue = code
    }

    public init(rawValue: Int32) {
        self.init(rawValue)
    }

    /// An exit code that indicates successful completion of a command.
    public static let success = ExitCode(0)

    /// An exit code that indicates that the command failed.
    public static let failure = ExitCode(1)

    /// A Boolean value indicating whether this exit code represents the
    /// successful completion of a command.
    public var isSuccess: Bool {
        self == Self.success
    }
}

/// Errors thrown while loading a plugin.
public enum PluginDeserializationError: Error {
    /// The input JSON is malformed in some way; the message provides more details.
    case malformedInputJSON(_ message: String)
    /// The plugin doesn't support Xcode
    ///
    /// Typically, it doesn't link against XcodeProjectPlugin.
    case missingXcodeProjectPluginSupport
    /// The plugin doesn't conform to the BuildToolPlugin protocol.
    case missingBuildToolPluginProtocolConformance(protocolName: String)
    /// The plugin doesn't conform to the CommandPlugin protocol.
    case missingCommandPluginProtocolConformance(protocolName: String)
    /// An internal error of some kind; the message provides more details.
    case internalError(_ message: String)
}

extension PluginDeserializationError: CustomStringConvertible {
    /// The string representation of the error.
    public var description: String {
        switch self {
        case .malformedInputJSON(let message):
            return "Malformed input JSON: \(message)"
        case .missingXcodeProjectPluginSupport:
            return "Plugin doesn't support Xcode projects (it doesn't use the XcodeProjectPlugin library)"
        case .missingBuildToolPluginProtocolConformance(let protocolName):
            return "Plugin is declared with the `buildTool` capability, but doesn't conform to the `\(protocolName)` protocol"
        case .missingCommandPluginProtocolConformance(let protocolName):
            return "Plugin is declared with the `command` capability, but doesn't conform to the `\(protocolName)` protocol"
        case .internalError(let message):
            return "Internal error: \(message)"
        }
    }
}
