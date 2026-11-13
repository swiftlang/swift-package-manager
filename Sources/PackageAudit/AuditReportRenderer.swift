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

import Basics
import Foundation
import PackageModel

import struct TSCUtility.Version

/// The identifier that identifies a finding in the output.
public enum FindingIDScheme: String, CaseIterable, Sendable {
    /// The `id` of the OSV record.
    case osv
    /// A CVE alias of the advisory, or the `id` of the OSV record if it has none.
    case cve
}

extension OSVRecord {
    /// The identifier of this advisory under `scheme`.
    ///
    /// If the advisory has more than one CVE alias, the lowest one is used, so that the result does not depend on
    /// the order of the aliases.
    public func id(_ scheme: FindingIDScheme) -> String {
        switch scheme {
        case .osv:
            return self.id
        case .cve:
            let cves = ([self.id] + (self.aliases ?? [])).compactMap(CVEID.init)
            return cves.min()?.description ?? self.id
        }
    }
}

/// A CVE ID such as `CVE-2026-12345`, ordered by year and then by number.
private struct CVEID: Comparable, CustomStringConvertible {
    let year: Int
    let number: Int
    let description: String

    init?(_ string: String) {
        let parts = string.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "CVE", let year = Int(parts[1]), let number = Int(parts[2]) else {
            return nil
        }
        self.year = year
        self.number = number
        self.description = string
    }

    static func < (lhs: CVEID, rhs: CVEID) -> Bool {
        (lhs.year, lhs.number) < (rhs.year, rhs.number)
    }
}

/// Renders an `AuditReport` as human-readable text or as JSON.
public enum AuditReportRenderer {
    /// Width of the label column in the text output.
    private static let labelWidth = 10

    // MARK: - Text

    /// Ignored findings are listed only when `verbose` is set; they are never counted in the summary.
    public static func text(_ report: AuditReport, verbose: Bool, primaryID: FindingIDScheme = .osv) -> String {
        let findings = report.findings.filter { verbose || !$0.ignored }
        var out = ""

        for finding in findings {
            out += self.block(for: finding, primaryID: primaryID)
            out += "\n"
        }

        let scanned = "\(report.scannedPackages) scanned \(report.scannedPackages == 1 ? "package" : "packages")"
        let counted = report.findings.filter { !$0.ignored }
        if counted.isEmpty {
            out += "No known vulnerabilities found in \(scanned).\n"
        } else {
            var counts: [AdvisorySeverity: Int] = [:]
            for finding in counted {
                counts[finding.severity, default: 0] += 1
            }
            let breakdown = AdvisorySeverity.allCases
                .compactMap { severity in counts[severity].map { "\($0) \(severity.rawValue)" } }
                .joined(separator: ", ")
            let total = Self.count(counted.count, "vulnerability", plural: "vulnerabilities")
            out += "Found \(total) (\(breakdown)) in \(scanned).\n"
        }

        let ignoredCount = report.findings.count - counted.count
        if ignoredCount > 0 {
            out += "\(Self.count(ignoredCount, "ignored advisory", plural: "ignored advisories")) not counted."
            out += verbose ? "\n" : " Run with --verbose to show them.\n"
        }

        if !report.unchecked.isEmpty {
            if verbose {
                out += "\(Self.count(report.unchecked.count, "package")) could not be checked:\n"
                for entry in report.unchecked {
                    out += "  \(Self.location(of: entry.package)): \(entry.reason)\n"
                }
            } else {
                let packages = Self.count(report.unchecked.count, "package")
                out += "\(packages) could not be checked; run with --verbose for details.\n"
            }
        }
        return out
    }

    private static func block(for finding: AuditFinding, primaryID: FindingIDScheme) -> String {
        let advisory = finding.advisory
        var lines: [(String, String)] = []

        let id = advisory.id(primaryID)
        var idLine = id
        // Only CVE and GHSA aliases are shown in text; downstream distribution
        // identifiers can number in the dozens. JSON output keeps every alias.
        let aliases = ([advisory.id] + (advisory.aliases ?? []))
            .filter { $0 != id && ($0.hasPrefix("CVE-") || $0.hasPrefix("GHSA-")) }
        if !aliases.isEmpty {
            idLine += " (\(aliases.joined(separator: ", ")))"
        }
        if finding.ignored {
            idLine += " [ignored]"
        }
        lines.append((finding.severity.rawValue.capitalized, idLine))
        if let summary = advisory.summary, !summary.isEmpty {
            lines.append(("", summary))
        }

        let package = finding.package
        var packageLine = "\(Self.location(of: package))"
        switch package.state {
        case .version(let version): packageLine += " \(version)"
        case .revision(let revision): packageLine += " @ \(revision)"
        case .none: break
        }
        if case .registry = package.kind {
            packageLine += " (registry)"
        }
        lines.append(("Package", packageLine))

        for path in package.paths {
            lines.append(("Path", path.joined(separator: " > ")))
        }
        if !finding.fixedVersions.isEmpty {
            lines.append(("Fixed in", finding.fixedVersions.map(\.description).joined(separator: ", ")))
        }
        if let fix = Self.fixLine(for: finding) {
            lines.append(("Fix", fix))
        }
        lines.append(("More info", Self.moreInfo(for: finding)))

        return lines
            .map { label, value in
                label.padding(toLength: self.labelWidth, withPad: " ", startingAt: 0) + value
            }
            .joined(separator: "\n") + "\n"
    }

    private static func fixLine(for finding: AuditFinding) -> String? {
        guard let classification = finding.fixClassification else { return nil }
        switch classification {
        case .update:
            return "Run `swift package audit fix` (within current requirements)"
        case .manifest:
            var line = "Requires changing the requirement in Package.swift"
            if case .version(let pinned) = finding.package.state,
               let lowest = finding.fixedVersions.min(),
               lowest.major > pinned.major
            {
                line += " (major version)"
            }
            return line
        case .upstream(let blockedBy):
            guard !blockedBy.isEmpty else {
                // No specific dependency was found to exclude the patched versions.
                return "No resolution avoids the vulnerable versions within current requirements; try `swift package update`"
            }
            return "Blocked by \(blockedBy.joined(separator: ", "))"
        case .none:
            return "No patched version is available"
        }
    }

    private static func moreInfo(for finding: AuditFinding) -> String {
        let advisory = finding.advisory
        let osvLink = "https://osv.dev/vulnerability/\(advisory.id)"
        // Advisories published only by a registry may not exist on osv.dev, so
        // link to the registry's own reference; otherwise use the stable OSV page.
        guard Self.isRegistryOnly(finding) else { return osvLink }
        let references = advisory.references ?? []
        if let reference = references.first(where: { $0.type == "ADVISORY" }) ?? references.first {
            return reference.url
        }
        return osvLink
    }

    private static func isRegistryOnly(_ finding: AuditFinding) -> Bool {
        guard case .registry(_, let registryURL) = finding.package.kind else { return false }
        let registryNames = Set(["registry", registryURL?.absoluteString].compactMap { $0 })
        return !finding.sources.isEmpty && finding.sources.allSatisfy { registryNames.contains($0) }
    }

    private static func count(_ n: Int, _ singular: String, plural: String? = nil) -> String {
        "\(n) \(n == 1 ? singular : (plural ?? singular + "s"))"
    }

    private static func location(of package: AuditedPackage) -> String {
        switch package.kind {
        case .sourceControl(let url): url
        case .registry(let identity, _): identity.description
        case .local(let path): path.pathString
        }
    }

    // MARK: - JSON

    public static func json(_ report: AuditReport, primaryID: FindingIDScheme = .osv) throws -> String {
        let payload = JSONReport(
            version: 1,
            scannedPackages: report.scannedPackages,
            findings: report.findings.map { JSONFinding($0, primaryID: primaryID) },
            unchecked: report.unchecked.map {
                JSONUnchecked(package: JSONPackage($0.package), reason: $0.reason)
            }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(payload), as: UTF8.self)
    }

    private struct JSONReport: Encodable {
        let version: Int
        let scannedPackages: Int
        let findings: [JSONFinding]
        let unchecked: [JSONUnchecked]
    }

    private struct JSONUnchecked: Encodable {
        let package: JSONPackage
        let reason: String
    }

    private struct JSONPackage: Encodable {
        let identity: String
        let location: String
        let kind: String
        let version: String?
        let revision: String?

        init(_ package: AuditedPackage) {
            self.identity = package.identity.description
            self.location = AuditReportRenderer.location(of: package)
            switch package.kind {
            case .sourceControl(let url):
                self.kind = url.hasPrefix("file://") ? "localSourceControl" : "remoteSourceControl"
            case .registry:
                self.kind = "registry"
            case .local:
                self.kind = "fileSystem"
            }
            switch package.state {
            case .version(let version):
                self.version = version.description
                self.revision = nil
            case .revision(let revision):
                self.version = nil
                self.revision = revision
            case .none:
                self.version = nil
                self.revision = nil
            }
        }
    }

    private struct JSONFinding: Encodable {
        let id: String
        let package: JSONPackage
        let advisory: OSVRecord
        let severity: String
        let sources: [String]
        let paths: [[String]]
        let fixClassification: String?
        let blockedBy: [String]?
        let fixedVersions: [String]
        let ignored: Bool

        init(_ finding: AuditFinding, primaryID: FindingIDScheme) {
            self.id = finding.advisory.id(primaryID)
            self.package = JSONPackage(finding.package)
            self.advisory = finding.advisory
            self.severity = finding.severity.rawValue
            self.sources = finding.sources
            self.paths = finding.package.paths
            self.fixedVersions = finding.fixedVersions.map(\.description)
            self.ignored = finding.ignored
            switch finding.fixClassification {
            case .update:
                self.fixClassification = "update"
                self.blockedBy = nil
            case .manifest:
                self.fixClassification = "manifest"
                self.blockedBy = nil
            case .upstream(let blockedBy):
                self.fixClassification = "upstream"
                self.blockedBy = blockedBy
            case .none?:
                self.fixClassification = "none"
                self.blockedBy = nil
            case nil:
                self.fixClassification = nil
                self.blockedBy = nil
            }
        }
    }
}
