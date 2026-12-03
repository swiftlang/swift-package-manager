//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2025 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

import Foundation
import struct PackageModel.PURL

internal struct SPDXConverter {
    private init() {}

    private static func generateSPDXID(_ id: String) -> String {
        if id.starts(with: "urn:") { return id }
        return "urn:spdx:\(id)"
    }

    private static func convertToPurpose(from category: SBOMComponent.Category) async -> SPDXPackage.Purpose {
        switch category {
        case .application:
            .application
        case .framework:
            .framework
        case .library:
            .library
        case .file:
            .file
        }
    }

    private static func convertToLicenseExpression(from license: SBOMLicense, creationInfoID: String) async -> SPDXLicenseExpression {
        let id = generateSPDXID(license.name)
        return SPDXLicenseExpression(
            id: id,
            type: SPDXType.LicenseExpression,
            expression: license.name,
            creationInfoID: creationInfoID,
        )
    }
    

    internal static func convertToAgent(from metadata: SBOMMetadata?) async -> [any SPDXObject] {
        guard let metadata,
              let creators = metadata.creators,
              !creators.isEmpty
        else {
            return []
        }

        let created = metadata.timestamp ?? Date().ISO8601Format()

        var agents: [any SPDXObject] = []
        for creator in creators {
            let creatorID = self.generateSPDXID(creator.id.value)
            let toolCreationInfoID = "\(creatorID):creationInfo"
            let toolCreationInfo = SPDXCreationInfo(
                id: toolCreationInfoID,
                type: .CreationInfo,
                specVersion: creator.version,
                createdBy: [creatorID],
                created: created
            )
            let tool = SPDXAgent(
                id: creatorID,
                type: .Agent,
                name: creator.name,
                creationInfoID: toolCreationInfoID
            )
            if let licenses = creator.licenses {
                for license in licenses {
                    let spdxLicense = await convertToLicenseExpression(from: license, creationInfoID: toolCreationInfoID)
                    let relationship = SPDXRelationship(
                        id: generateSPDXID("\(creatorID)-hasDeclaredLicense-\(spdxLicense.id)"),
                        type: .Relationship,
                        category: .hasDeclaredLicense,
                        creationInfoID: toolCreationInfoID,
                        parentID: creatorID,
                        childrenID: [spdxLicense.id]
                    )
                    agents.append(relationship)
                    agents.append(spdxLicense)
                }
            }
            
            agents.append(toolCreationInfo)
            agents.append(tool)
        }
        return agents
    }

    internal static func convertToDocument(
        from document: SBOMDocument,
        spec: SBOMSpec
    ) async throws -> [any SPDXObject] {
        guard let timestamp = document.metadata.timestamp,
              let creators = document.metadata.creators,
              !creators.isEmpty
        else {
            throw SBOMConverterError.missingRequiredMetadata(
                message: "timestamp or creators are missing from SBOM document metadata, required for SPDX format"
            )
        }

        var elements: [any SPDXObject] = []

        let creationInfoID = SPDXConstants.spdxRootCreationInfoID

        let creationInfo = SPDXCreationInfo(
            id: creationInfoID,
            type: .CreationInfo,
            specVersion: spec.versionString,
            createdBy: creators.map { self.generateSPDXID($0.id.value) },
            created: timestamp
        )
        elements.append(creationInfo)

        let spdxSBOMID = SBOMIdentifier.generate(from: "\(document.id.value):spdx:sbom").value
        let profileConformance = ["core", "software"]

        let primaryComponentID = self.generateSPDXID(document.primaryComponent.id.value)

        let spdxSBOM = SPDXSBOM(
            id: spdxSBOMID,
            type: .SoftwareSBOM,
            creationInfoID: creationInfoID,
            profileConformance: profileConformance,
            rootElementIDs: [primaryComponentID]
        )
        elements.append(spdxSBOM)

        let describes = SPDXRelationship(
            id: generateSPDXID("\(spdxSBOMID)-describes-\(primaryComponentID)"),
            type: .Relationship,
            category: .describes,
            creationInfoID: creationInfoID,
            parentID: spdxSBOMID,
            childrenID: [primaryComponentID]
        )
        elements.append(describes)

        let spdxDocument = SPDXDocument(
            id: generateSPDXID(document.id.value),
            type: .SpdxDocument,
            creationInfoID: creationInfoID,
            profileConformance: profileConformance,
            rootElementIDs: [spdxSBOMID]
        )
        elements.append(spdxDocument)

        return elements
    }

    internal static func convertToPackage(from component: SBOMComponent) async throws -> SPDXPackage {
        await SPDXPackage(
            id: self.generateSPDXID(component.id.value),
            type: .SoftwarePackage,
            purpose: self.convertToPurpose(from: component.category),
            purl: component.purl.purlString,
            name: component.name,
            version: component.version.revision,
            creationInfoID: SPDXConstants.spdxRootCreationInfoID,
            description: component.description,
            summary: component.entity.rawValue
        )
    }

    internal static func convertToExternalIdentifiers(from components: [SBOMComponent]?) async -> [any SPDXObject] {
        guard let comps = components, !comps.isEmpty else {
            return []
        }

        var externalIdentifiers: [any SPDXObject] = []

        var commitToComponents: [String: (repository: String, componentIDs: [String])] = [:]
        for component in comps.sorted() {
            let componentID: String = self.generateSPDXID(component.id.value)

            // Handle originator commits
            if let commits = component.originator.commits {
                for commit in commits {
                    if commitToComponents[commit.sha] != nil {
                        commitToComponents[commit.sha]?.componentIDs.append(componentID)
                    } else {
                        commitToComponents[commit.sha] = (repository: commit.repository, componentIDs: [componentID])
                    }
                }
            }
            // Handle originator registry entries
            if let entries = component.originator.entries {
                for entry in entries {
                    guard let entryURL = entry.url else {
                        continue
                    }
                    let externalIdentifier = SPDXExternalIdentifier(
                        identifier: generateSPDXID(entryURL.description),
                        identifierLocator: [entryURL.description],
                        type: .ExternalIdentifier,
                        category: .urlScheme
                    )
                    externalIdentifiers.append(externalIdentifier)
                    let relationship = SPDXRelationship(
                        id: generateSPDXID("\(entry.scope)-\(entry.name)-\(entry.version)-availableFrom-\(componentID)"),
                        type: .Relationship,
                        category: .availableFrom,
                        creationInfoID: SPDXConstants.spdxRootCreationInfoID,
                        parentID: componentID,
                        childrenID: [self.generateSPDXID(entryURL.description)]
                    )
                    externalIdentifiers.append(relationship)
                }
            }
        }

        for (commitSHA, commitInfo) in commitToComponents.sorted(by: { $0.key < $1.key }) {
            let externalIdentifier = SPDXExternalIdentifier(
                identifier: generateSPDXID(commitSHA),
                identifierLocator: [commitInfo.repository],
                type: .ExternalIdentifier,
                category: .gitoid
            )
            externalIdentifiers.append(externalIdentifier)
            let relationship = SPDXRelationship(
                id: generateSPDXID("\(commitSHA)-generates"),
                type: .Relationship,
                category: .generates,
                creationInfoID: SPDXConstants.spdxRootCreationInfoID,
                parentID: self.generateSPDXID(commitSHA),
                childrenID: commitInfo.componentIDs.sorted()
            )
            externalIdentifiers.append(relationship)
        }

        // Note: SPDXObject Comparable is a protocol made up of other concrete types, so use a custom sort
        return externalIdentifiers.sorted { lhs, rhs in
            if let lhsRel = lhs as? SPDXRelationship, let rhsRel = rhs as? SPDXRelationship {
                return lhsRel.id < rhsRel.id
            }
            if let lhsExt = lhs as? SPDXExternalIdentifier, let rhsExt = rhs as? SPDXExternalIdentifier {
                return lhsExt.identifier < rhsExt.identifier
            }
            if lhs is SPDXExternalIdentifier && rhs is SPDXRelationship { return true }
            if lhs is SPDXRelationship && rhs is SPDXExternalIdentifier { return false }
            return false
        }
    }

    internal static func convertToRelationships(from dependencies: SBOMDependencies?) async -> [any SPDXObject] {
        guard let dependencies else {
            return []
        }

        var relationships: [any SPDXObject] = []
        if let sbomRelationships = dependencies.relationships {
            for dependency in sbomRelationships.sorted() {
                let parentID = self.generateSPDXID(dependency.parentID.value)
                let childrenIDs = dependency.childrenID.map { self.generateSPDXID($0.value) }

                let relationship = SPDXRelationship(
                    id: generateSPDXID("\(dependency.parentID.value)-dependsOn"),
                    type: .Relationship,
                    category: .dependsOn,
                    creationInfoID: SPDXConstants.spdxRootCreationInfoID,
                    parentID: parentID,
                    childrenID: childrenIDs
                )
                relationships.append(relationship)

                var optionalDependencies: [String] = []
                var testDependencies: [String] = []
                for childID in dependency.childrenID.sorted(by: { $0.value < $1.value }) {
                    guard let comp = dependencies.components.first(where: { $0.id == childID }) else {
                        continue
                    }
                    let spdxChildID = self.generateSPDXID(childID.value)
                    switch comp.scope {
                    case .optional:
                        optionalDependencies.append(spdxChildID)
                    case .test:
                        testDependencies.append(spdxChildID)
                    default:
                        break
                    }
                }
                if !optionalDependencies.isEmpty {
                    let relationship = SPDXRelationship(
                        id: generateSPDXID("\(dependency.parentID.value)-hasOptionalDependency"),
                        type: .Relationship,
                        category: .hasOptionalDependency,
                        creationInfoID: SPDXConstants.spdxRootCreationInfoID,
                        parentID: parentID,
                        childrenID: optionalDependencies
                    )
                    relationships.append(relationship)
                }
                if !testDependencies.isEmpty {
                    let relationship = SPDXRelationship(
                        id: generateSPDXID("\(dependency.parentID.value)-hasTest"),
                        type: .Relationship,
                        category: .hasTest,
                        creationInfoID: SPDXConstants.spdxRootCreationInfoID,
                        parentID: parentID,
                        childrenID: testDependencies
                    )
                    relationships.append(relationship)
                }
            }
        }

        return relationships
    }

    internal static func convertToGraph(from document: SBOMDocument, spec: SBOMSpec) async throws -> SPDXGraph {
        guard spec.supportsSPDX else {
            throw SBOMGenerationError.unexpectedSpecType(expected: "spdx", actual: spec)
        }

        let agents = await convertToAgent(from: document.metadata)
        let elements = try await convertToDocument(from: document, spec: spec)

        var packages: [any SPDXObject] = []
        for comp in document.dependencies.components.sorted() {
            let p = try await convertToPackage(from: comp)
            packages.append(p)
        }

        let relationships = await convertToRelationships(from: document.dependencies)
        let commits = await convertToExternalIdentifiers(from: document.dependencies.components)

        return SPDXGraph(
            context: SPDXConstants.spdx3Context,
            graph: agents + elements + packages + relationships + commits
        )
    }
}
