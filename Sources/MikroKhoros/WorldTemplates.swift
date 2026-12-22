// Copyright © 2026 mikrokhoros contributors.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//   https://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import Foundation

public enum DefaultKhorosComponent: String, CaseIterable, Codable, Sendable {
  case athena
  case objectiveBoard = "objective-board"
  case library
  case warehouse
  case marketplace
}

public enum DefaultKhorosLayout {
  public static let athena = Coordinate(x: 0, y: -2)
  public static let objectiveBoard = Coordinate(x: 1, y: -2)
  public static let library = Coordinate(x: -2, y: 2)
  public static let warehouse = Coordinate(x: 2, y: 2)
  public static let marketplace = Coordinate(x: 0, y: 2)
  public static let warehouseDirectory = Coordinate(x: 1, y: 0)
}

public struct WorldTemplateComponentDefinition: Codable, Equatable, Sendable {
  public let key: String
  public let packageID: String
  public let packageVersion: String
  public let packageSource: String
  public let inventoryName: String
  public let coordinate: Coordinate
  public let ownedObjectKeys: [String]
  public let pickupLockReason: String?

  public init(
    key: String,
    packageID: String,
    packageVersion: String,
    packageSource: String,
    inventoryName: String,
    coordinate: Coordinate,
    ownedObjectKeys: [String] = [],
    pickupLockReason: String? = "template_anchor"
  ) throws {
    guard Self.validIdentifier(key), Self.validIdentifier(packageID),
      !packageVersion.isEmpty, packageVersion.count <= 64,
      packageSource.hasPrefix("builtin:"), packageSource.count <= 256,
      !inventoryName.isEmpty, inventoryName.count <= 128,
      !inventoryName.contains(where: \.isNewline),
      ownedObjectKeys.allSatisfy(Self.validIdentifier),
      Set(ownedObjectKeys).count == ownedObjectKeys.count,
      pickupLockReason.map({ Self.validIdentifier($0) }) != false
    else {
      throw MikroKhorosError.runtime(
        "world_template.component_invalid",
        "the world-template component definition is invalid",
        details: ["component": key]
      )
    }
    self.key = key
    self.packageID = packageID
    self.packageVersion = packageVersion
    self.packageSource = packageSource
    self.inventoryName = inventoryName
    self.coordinate = coordinate
    self.ownedObjectKeys = ownedObjectKeys
    self.pickupLockReason = pickupLockReason
  }

  private static func validIdentifier(_ value: String) -> Bool {
    !value.isEmpty && value.count <= 128
      && !value.contains(where: { $0.isWhitespace || $0.isNewline })
  }
}

public struct WorldTemplateDefinition: Codable, Equatable, Sendable {
  public static let currentSchemaVersion = 1

  public let schema: Int
  public let id: String
  public let version: String
  public let displayName: String
  public let summary: String
  public let contentHash: String
  public let components: [WorldTemplateComponentDefinition]

  public init(
    schema: Int = Self.currentSchemaVersion,
    id: String,
    version: String,
    displayName: String,
    summary: String,
    components: [WorldTemplateComponentDefinition]
  ) throws {
    guard schema == Self.currentSchemaVersion,
      !id.isEmpty, id.count <= 128,
      !id.contains(where: { $0.isWhitespace || $0.isNewline }),
      !version.isEmpty, version.count <= 64,
      !displayName.isEmpty, displayName.count <= 128,
      !summary.isEmpty, summary.count <= 512,
      !displayName.contains(where: \.isNewline),
      !summary.contains(where: \.isNewline),
      !components.isEmpty,
      Set(components.map(\.key)).count == components.count,
      Set(components.map(\.coordinate)).count == components.count
    else {
      throw MikroKhorosError.runtime(
        "world_template.component_invalid",
        "the world-template definition is invalid",
        details: ["template": id]
      )
    }
    self.schema = schema
    self.id = id
    self.version = version
    self.displayName = displayName
    self.summary = summary
    self.components = components
    let canonical =
      ([id, version, displayName, summary]
      + components.flatMap {
        [
          $0.key, $0.packageID, $0.packageVersion, $0.packageSource,
          $0.inventoryName, $0.coordinate.description,
          $0.ownedObjectKeys.joined(separator: ","), $0.pickupLockReason ?? "",
        ]
      }).joined(separator: "\u{0}")
    contentHash = SHA256Digest.hex(Data(canonical.utf8))
  }

  private enum CodingKeys: String, CodingKey {
    case schema, id, version, displayName, summary, contentHash, components
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let decodedHash = try container.decode(String.self, forKey: .contentHash)
    try self.init(
      schema: container.decode(Int.self, forKey: .schema),
      id: container.decode(String.self, forKey: .id),
      version: container.decode(String.self, forKey: .version),
      displayName: container.decode(String.self, forKey: .displayName),
      summary: container.decode(String.self, forKey: .summary),
      components: container.decode([WorldTemplateComponentDefinition].self, forKey: .components)
    )
    guard decodedHash == contentHash else {
      throw MikroKhorosError.runtime(
        "world_template.component_invalid",
        "the world-template content hash is invalid",
        details: ["template": id]
      )
    }
  }
}

/// A trusted upgrade path between two immutable versions of one world
/// template.  A template application records the exact definition that was
/// applied, so changing the built-in definition must never make an existing
/// world appear to be corrupt or cause a second facility to be deployed.
///
/// The default-khoros Marketplace upgrade uses a canonical management overlay:
/// the existing concrete facility and its object IDs stay in place, while the
/// host exposes the new Marketplace Using surface for the exact legacy package
/// hash.  The old package hash is part of this descriptor so a random package
/// claiming the same version cannot enter the compatibility path.
public enum WorldTemplateMigrationStrategy: String, Codable, Equatable, Sendable {
  case canonicalManagementOverlay = "canonical_management_overlay"
}

public struct WorldTemplateMigration: Equatable, Sendable {
  public let fromDefinition: WorldTemplateDefinition
  public let toDefinition: WorldTemplateDefinition
  public let strategy: WorldTemplateMigrationStrategy
  public let trustedPackageContentHashes: [String: String]

  public init(
    from fromDefinition: WorldTemplateDefinition,
    to toDefinition: WorldTemplateDefinition,
    strategy: WorldTemplateMigrationStrategy = .canonicalManagementOverlay,
    trustedPackageContentHashes: [String: String] = [:]
  ) throws {
    let fromComponents = Dictionary(
      uniqueKeysWithValues: fromDefinition.components.map { ($0.key, $0) }
    )
    let toComponents = Dictionary(
      uniqueKeysWithValues: toDefinition.components.map { ($0.key, $0) }
    )
    guard fromDefinition.id == toDefinition.id,
      fromDefinition.version != toDefinition.version
        || fromDefinition.contentHash != toDefinition.contentHash,
      Set(fromComponents.keys) == Set(toComponents.keys),
      strategy != .canonicalManagementOverlay
        || fromComponents.allSatisfy({ key, from in
          guard let to = toComponents[key] else { return false }
          // A management overlay may change the package version (the
          // Marketplace 1.0 -> 1.1 case), but it must not change the physical
          // facility identity or placement.  This keeps all existing root,
          // child, and world-template lineage IDs authoritative during an
          // upgrade and prevents a migration descriptor from becoming a
          // disguised duplicate deployment.
          return from.packageID == to.packageID
            && from.packageSource == to.packageSource
            && from.inventoryName == to.inventoryName
            && from.coordinate == to.coordinate
            && from.ownedObjectKeys == to.ownedObjectKeys
            && from.pickupLockReason == to.pickupLockReason
        }),
      trustedPackageContentHashes.keys.allSatisfy({ packageID in
        fromDefinition.components.contains(where: { $0.packageID == packageID })
      }),
      trustedPackageContentHashes.values.allSatisfy(Self.validSHA256)
    else {
      throw MikroKhorosError.runtime(
        "world_template.migration_invalid",
        "the world-template migration is not a safe same-template upgrade"
      )
    }
    self.fromDefinition = fromDefinition
    self.toDefinition = toDefinition
    self.strategy = strategy
    self.trustedPackageContentHashes = trustedPackageContentHashes
  }

  public var templateID: String { fromDefinition.id }
  public var fromVersion: String { fromDefinition.version }
  public var fromContentHash: String { fromDefinition.contentHash }
  public var toVersion: String { toDefinition.version }
  public var toContentHash: String { toDefinition.contentHash }

  public func matches(
    templateID: String,
    version: String,
    contentHash: String
  ) -> Bool {
    templateID == fromDefinition.id
      && version == fromDefinition.version
      && contentHash == fromDefinition.contentHash
  }

  private static func validSHA256(_ value: String) -> Bool {
    value.utf8.count == 64
      && value.utf8.allSatisfy {
        ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102)
      }
  }
}

public struct WorldTemplateComponentRecord: Codable, Equatable, Sendable {
  public let componentKey: String
  public let inventoryObjectID: String
  public let inventoryRevision: Int
  public let deploymentID: String
  public let rootObjectID: String
  public let ownedObjectIDs: [String]
  public let requestedCoordinate: Coordinate
  public let actualCoordinate: Coordinate
  public let active: Bool

  public init(
    componentKey: String,
    record: ObjectDeploymentRecord,
    active: Bool = true
  ) {
    self.componentKey = componentKey
    inventoryObjectID = record.snapshot.lineage.inventoryObjectID
    inventoryRevision = record.snapshot.lineage.inventoryRevision
    deploymentID = record.snapshot.lineage.deploymentID
    rootObjectID = record.snapshot.objectID
    ownedObjectIDs = record.snapshot.ownedObjects.map(\.objectID)
    requestedCoordinate = record.requestedCoordinate
    actualCoordinate = record.actualCoordinate
    self.active = active
  }
}

public struct WorldTemplateApplicationRecord: Codable, Equatable, Sendable {
  public let id: String
  public let templateID: String
  public let templateVersion: String
  public let templateContentHash: String
  public let appliedAt: Date
  public let deployments: [ObjectDeploymentRecord]
  public var inactiveRootObjectIDs: Set<String>?

  public init(
    id: String = InventoryIdentity.make(),
    definition: WorldTemplateDefinition,
    deployments: [ObjectDeploymentRecord],
    appliedAt: Date = Date()
  ) {
    self.id = id
    templateID = definition.id
    templateVersion = definition.version
    templateContentHash = definition.contentHash
    self.appliedAt = appliedAt
    self.deployments = deployments
    inactiveRootObjectIDs = nil
  }

  public init(
    id: String,
    templateID: String,
    templateVersion: String,
    templateContentHash: String,
    appliedAt: Date,
    deployments: [ObjectDeploymentRecord],
    inactiveRootObjectIDs: Set<String>? = nil
  ) {
    self.id = id
    self.templateID = templateID
    self.templateVersion = templateVersion
    self.templateContentHash = templateContentHash
    self.appliedAt = appliedAt
    self.deployments = deployments
    self.inactiveRootObjectIDs = inactiveRootObjectIDs
  }

  public var components: [WorldTemplateComponentRecord] {
    var latest: [String: WorldTemplateComponentRecord] = [:]
    var order: [String] = []
    for deployment in deployments {
      guard let lineage = deployment.snapshot.lineage.worldTemplate else { continue }
      if latest[lineage.componentKey] == nil { order.append(lineage.componentKey) }
      latest[lineage.componentKey] = WorldTemplateComponentRecord(
        componentKey: lineage.componentKey,
        record: deployment,
        active: !(inactiveRootObjectIDs ?? []).contains(deployment.snapshot.objectID)
      )
    }
    return order.compactMap { latest[$0] }
  }

  public mutating func markInactive(rootObjectIDs: Set<String>) {
    let known = Set(deployments.map(\.snapshot.objectID))
    let matched = rootObjectIDs.intersection(known)
    guard !matched.isEmpty else { return }
    inactiveRootObjectIDs = (inactiveRootObjectIDs ?? []).union(matched)
  }
}

public struct WorldTemplateRepairRecord: Codable, Equatable, Sendable {
  public let applicationID: String
  public let repairedAt: Date
  public let deployments: [ObjectDeploymentRecord]

  public init(
    applicationID: String,
    deployments: [ObjectDeploymentRecord],
    repairedAt: Date = Date()
  ) {
    self.applicationID = applicationID
    self.repairedAt = repairedAt
    self.deployments = deployments
  }
}

public struct WorldTemplatePlannedComponent: Equatable, Sendable {
  public let definition: WorldTemplateComponentDefinition
  public let inventoryObjectID: String?
  public let existingObjectID: String?
  public let actualCoordinate: Coordinate
  public let collisionObjectID: String?

  public var requiresDeployment: Bool { existingObjectID == nil }
}

public struct WorldTemplatePlan: Equatable, Sendable {
  public let definition: WorldTemplateDefinition
  public let worldID: String
  public let applicationID: String
  public let packagesToInstall: [String]
  public let packagesToReactivate: [String]
  public let foldersToCreate: [String]
  public let sourcesToCreate: [String]
  /// General source IDs that must be duplicated into the destination World
  /// before a current template component can be materialized. This is kept
  /// separate from the historical `sourcesToCreate` template-source repair
  /// path, which remains authoritative for exact legacy applications.
  public let worldForksToCreate: [String]
  public let components: [WorldTemplatePlannedComponent]
  public let inventoryFingerprint: String
  public let worldFingerprint: String
  /// Present when the existing application is an explicitly trusted legacy
  /// definition.  The plan still uses the persisted definition for lineage
  /// and repair decisions; the runtime may apply this descriptor atomically
  /// to expose the current management surface without duplicating a facility.
  public let migration: WorldTemplateMigration?

  public init(
    definition: WorldTemplateDefinition,
    worldID: String,
    applicationID: String,
    packagesToInstall: [String],
    packagesToReactivate: [String],
    foldersToCreate: [String],
    sourcesToCreate: [String],
    worldForksToCreate: [String] = [],
    components: [WorldTemplatePlannedComponent],
    inventoryFingerprint: String,
    worldFingerprint: String,
    migration: WorldTemplateMigration? = nil
  ) {
    self.definition = definition
    self.worldID = worldID
    self.applicationID = applicationID
    self.packagesToInstall = packagesToInstall
    self.packagesToReactivate = packagesToReactivate
    self.foldersToCreate = foldersToCreate
    self.sourcesToCreate = sourcesToCreate
    self.worldForksToCreate = worldForksToCreate
    self.components = components
    self.inventoryFingerprint = inventoryFingerprint
    self.worldFingerprint = worldFingerprint
    self.migration = migration
  }

  public var confirmationRequired: Bool {
    (migration?.strategy != .canonicalManagementOverlay)
      || !packagesToInstall.isEmpty || !packagesToReactivate.isEmpty
      || !foldersToCreate.isEmpty || !sourcesToCreate.isEmpty
      || !worldForksToCreate.isEmpty
  }

  public var collisions: [WorldTemplatePlannedComponent] {
    components.filter {
      $0.collisionObjectID != nil
        && $0.actualCoordinate == $0.definition.coordinate
    }
  }
}

public struct WorldTemplateRuntimeApplyResult: Equatable, Sendable {
  public let application: WorldTemplateApplicationRecord
  public let deployedObjectIDs: [String]
  public let repaired: Bool

  public init(
    application: WorldTemplateApplicationRecord,
    deployedObjectIDs: [String],
    repaired: Bool
  ) {
    self.application = application
    self.deployedObjectIDs = deployedObjectIDs
    self.repaired = repaired
  }
}

public final class WorldTemplateCatalog: @unchecked Sendable {
  public let definitions: [WorldTemplateDefinition]
  public let compatibilityDefinitions: [WorldTemplateDefinition]
  public let migrations: [WorldTemplateMigration]

  public init(
    definitions: [WorldTemplateDefinition],
    compatibilityDefinitions: [WorldTemplateDefinition] = [],
    migrations: [WorldTemplateMigration] = []
  ) throws {
    guard Set(definitions.map(\.id)).count == definitions.count else {
      throw MikroKhorosError.runtime(
        "world_template.component_invalid",
        "the world-template catalog contains duplicate identifiers"
      )
    }
    guard
      !compatibilityDefinitions.contains(where: { definition in
        definitions.contains(where: {
          $0.id == definition.id
            && ($0.version == definition.version || $0.contentHash == definition.contentHash)
        })
      }),
      // There can be many historical versions of a template, but never two
      // different definitions claiming the same id/version.  Otherwise an
      // exact hash lookup would make the persisted identity ambiguous.
      Set(compatibilityDefinitions.map { "\($0.id)\u{0}\($0.version)" }).count
        == compatibilityDefinitions.count,
      Set(
        migrations.map {
          "\($0.fromDefinition.id)\u{0}\($0.fromDefinition.version)\u{0}\($0.toDefinition.version)"
        }
      ).count == migrations.count,
      migrations.allSatisfy({ migration in
        definitions.contains(where: { $0 == migration.toDefinition })
          && compatibilityDefinitions.contains(where: { $0 == migration.fromDefinition })
      })
    else {
      throw MikroKhorosError.runtime(
        "world_template.migration_invalid",
        "the world-template catalog contains an untrusted compatibility definition"
      )
    }
    self.definitions = definitions.sorted { $0.id < $1.id }
    self.compatibilityDefinitions = compatibilityDefinitions.sorted {
      if $0.id != $1.id { return $0.id < $1.id }
      return $0.version < $1.version
    }
    self.migrations = migrations
  }

  public static func installedCLI() -> WorldTemplateCatalog {
    try! WorldTemplateCatalog(
      definitions: [.defaultKhoros],
      compatibilityDefinitions: [.defaultKhorosV1],
      migrations: [WorldTemplateDefinition.defaultKhorosMigrationV1]
    )
  }

  public func resolve(_ id: String) throws -> WorldTemplateDefinition {
    guard let result = definitions.first(where: { $0.id == id }) else {
      throw MikroKhorosError.runtime(
        "world_template.not_found",
        "the requested world template is not available",
        details: ["template": id],
        suggestions: ["run `khoros world template list`"]
      )
    }
    return result
  }

  /// Resolves only an exact persisted definition.  Version and content hash
  /// are both required; an unknown old version is a corruption/migration
  /// error, not an invitation to reinterpret the world as the current one.
  public func resolvePersisted(
    templateID: String,
    version: String,
    contentHash: String
  ) throws -> WorldTemplateDefinition {
    let candidates = (definitions + compatibilityDefinitions).filter {
      $0.id == templateID && $0.version == version && $0.contentHash == contentHash
    }
    guard candidates.count == 1, let result = candidates.first else {
      throw MikroKhorosError.runtime(
        "world_template.application_corrupt",
        "the persisted world-template definition is not a trusted installed version",
        details: [
          "template": templateID,
          "version": version,
          "content_hash": contentHash,
        ]
      )
    }
    return result
  }

  public func migration(
    from source: WorldTemplateDefinition,
    to target: WorldTemplateDefinition
  ) -> WorldTemplateMigration? {
    migrations.first {
      $0.fromDefinition == source && $0.toDefinition == target
    }
  }
}

public struct WorldTemplateApplyResult: Equatable, Sendable {
  public let plan: WorldTemplatePlan
  public let installedPackages: [String]
  public let reactivatedPackages: [String]
  public let createdFolders: [String]
  public let createdInventoryObjectIDs: [String]
  public let runtime: WorldTemplateRuntimeApplyResult
}

public final class WorldTemplateService: @unchecked Sendable {
  public let catalog: WorldTemplateCatalog

  public init(catalog: WorldTemplateCatalog = .installedCLI()) {
    self.catalog = catalog
  }

  public func preflight(
    templateID: String,
    inventory: InventoryStore,
    runtime: WorldRuntime,
    autoAdapt: Bool = false
  ) throws -> WorldTemplatePlan {
    let requestedDefinition = try catalog.resolve(templateID)
    let matchingApplications = runtime.document.templateApplications.filter {
      $0.templateID == requestedDefinition.id
    }
    guard matchingApplications.count <= 1 else {
      throw MikroKhorosError.runtime(
        "world_template.application_corrupt",
        "the world contains more than one application of this template"
      )
    }
    let persistedDefinition: WorldTemplateDefinition?
    if let existing = matchingApplications.first {
      persistedDefinition = try catalog.resolvePersisted(
        templateID: existing.templateID,
        version: existing.templateVersion,
        contentHash: existing.templateContentHash
      )
      guard persistedDefinition?.id == requestedDefinition.id else {
        throw MikroKhorosError.runtime(
          "world_template.application_corrupt",
          "the applied template does not match the requested template"
        )
      }
    } else {
      persistedDefinition = nil
    }
    // A legacy application remains the lineage authority for repair and
    // duplicate detection.  Its trusted migration is carried on the plan so
    // the runtime can expose the current management contract atomically.
    let definition = persistedDefinition ?? requestedDefinition
    let migration = persistedDefinition.flatMap {
      catalog.migration(from: $0, to: requestedDefinition)
    }
    if let persistedDefinition, persistedDefinition != requestedDefinition,
      migration == nil
    {
      throw MikroKhorosError.runtime(
        "world_template.migration_unavailable",
        "the persisted world-template version has no trusted upgrade path",
        details: [
          "template": requestedDefinition.id,
          "from_version": persistedDefinition.version,
          "to_version": requestedDefinition.version,
        ]
      )
    }
    let applicationID = matchingApplications.first?.id ?? InventoryIdentity.make()

    var packagesToInstall: [String] = []
    var packagesToReactivate: [String] = []
    for component in definition.components {
      let retained = inventory.document.packages.first {
        $0.manifest.id == component.packageID
          && $0.manifest.version == component.packageVersion
      }
      if let retained {
        let expected = try FirstPartyPackageCatalog.data(
          named: String(component.packageSource.dropFirst("builtin:".count))
        )
        let isCurrentPackage = retained.contentHash == SHA256Digest.hex(expected)
        let isTrustedMigratedPackage =
          migration?.trustedPackageContentHashes[
            component.packageID
          ] == retained.contentHash
        let isPublishedFacility = PublishedFacility.matches(
          id: component.packageID, version: component.packageVersion, hash: retained.contentHash
        )
        guard isCurrentPackage || isTrustedMigratedPackage || isPublishedFacility else {
          throw MikroKhorosError.runtime(
            "world_template.component_invalid",
            "a retained facility source does not match the trusted built-in object source",
            details: ["object_source": component.inventoryName]
          )
        }
        // A legacy overlay may keep an exact old package hidden.  It remains
        // usable through its retained content hash, and must not be
        // "reactivated" by installing the current bytes under a different
        // version.  Current definitions still use the normal reactivation
        // path.
        if !retained.visible, migration == nil {
          packagesToReactivate.append(component.packageSource)
        }
      } else {
        if let migration,
          migration.trustedPackageContentHashes[component.packageID] != nil
        {
          throw MikroKhorosError.runtime(
            "world_template.migration_artifact_missing",
            "a trusted legacy object source required by this world-template migration is missing",
            details: [
              "object_source": component.inventoryName,
              "version": component.packageVersion,
            ],
            suggestions: [
              "restore the retained legacy object source before applying the template migration"
            ]
          )
        }
        packagesToInstall.append(component.packageSource)
      }
    }

    // Current default-khoros is a composition of the public General sources.
    // A fresh product therefore creates ordinary World-bound duplicates and
    // never manufactures hidden `/Templates` source cards.  The old
    // template-source path below remains available when a legacy fixture or
    // persisted 1.0 application has no corresponding General source.
    let currentDefaultDefinition = WorldTemplateDefinition.defaultKhoros
    let candidateGeneralSources: [String: InventoryObjectRecord] =
      definition == currentDefaultDefinition && migration == nil
      ? Dictionary(
        uniqueKeysWithValues: definition.components.compactMap { component in
          let source = inventory.allInventoryObjects().first {
            !$0.deleted
              && $0.origin == .general
              && $0.packageID == component.packageID
              && $0.packageVersion == component.packageVersion
              && $0.templateSource == nil
          }
          return source.map { (component.key, $0) }
        }
      )
      : [:]
    let usesGeneralSources = candidateGeneralSources.count == definition.components.count

    var foldersToCreate: [String] = []
    if !usesGeneralSources {
      if (try? inventory.resolveFolder("/Templates")) == nil {
        foldersToCreate.append("/Templates")
        foldersToCreate.append("/Templates/default-khoros")
      } else if (try? inventory.resolveFolder("/Templates/default-khoros")) == nil {
        foldersToCreate.append("/Templates/default-khoros")
      }
    }

    var sourcesByComponent: [String: InventoryObjectRecord] = [:]
    var sourcesToCreate: [String] = []
    var worldForksToCreate: [String] = []
    if usesGeneralSources {
      for component in definition.components {
        guard let generalSource = candidateGeneralSources[component.key] else {
          throw MikroKhorosError.runtime(
            "world_template.source_missing",
            "a current template component has no General Inventory source",
            details: ["component": component.key]
          )
        }
        let readiness = try inventory.readiness(of: generalSource)
        guard readiness.ready else {
          throw MikroKhorosError.runtime(
            "world_template.source_unready",
            "a General Inventory source is not ready to deploy",
            details: [
              "component": component.key,
              "inventory_object": generalSource.id,
            ],
            suggestions: ["inspect and complete the General Inventory source"]
          )
        }
        let forks = try inventory.forks(
          of: generalSource.id,
          in: runtime.harness.world.hash,
          includeDeleted: true
        )
        let activeForks = forks.filter { !$0.deleted }
        guard activeForks.count <= 1 else {
          throw MikroKhorosError.runtime(
            "world_template.duplicate_source",
            "the World contains more than one active duplicate of a template source",
            details: ["component": component.key]
          )
        }
        if let activeFork = activeForks.first {
          sourcesByComponent[component.key] = activeFork
        } else {
          // The source ID is used until apply creates the deferred fork; a
          // refreshed preflight immediately replaces it with the fork ID.
          sourcesByComponent[component.key] = generalSource
          worldForksToCreate.append(generalSource.id)
        }
      }
    } else {
      for component in definition.components {
        if let source = try inventory.templateSource(
          templateID: definition.id,
          templateVersion: definition.version,
          componentKey: component.key
        ) {
          guard source.packageID == component.packageID,
            source.packageVersion == component.packageVersion
          else {
            throw MikroKhorosError.runtime(
              "world_template.component_invalid",
              "a canonical template source has the wrong internal source identity",
              details: ["component": component.key]
            )
          }
          let expectedPackageHash: String
          if let trustedLegacyHash = migration?.trustedPackageContentHashes[component.packageID] {
            expectedPackageHash = trustedLegacyHash
          } else {
            let currentBytes = try FirstPartyPackageCatalog.data(
              named: String(component.packageSource.dropFirst("builtin:".count))
            )
            expectedPackageHash = SHA256Digest.hex(currentBytes)
          }
          guard
            source.packageHash == expectedPackageHash
              || PublishedFacility.matches(
                id: component.packageID, version: component.packageVersion, hash: source.packageHash
              )
          else {
            throw MikroKhorosError.runtime(
              "world_template.component_invalid",
              "a canonical template source has package content different from the trusted source",
              details: [
                "component": component.key,
                "expected_hash": expectedPackageHash,
                "actual_hash": source.packageHash,
              ]
            )
          }
          let readiness = try inventory.readiness(of: source)
          guard readiness.ready else {
            throw MikroKhorosError.runtime(
              "world_template.source_unready",
              "a canonical template source is not ready to deploy",
              details: [
                "component": component.key,
                "inventory_object": source.id,
              ],
              suggestions: ["inspect and complete the canonical Inventory source"]
            )
          }
          sourcesByComponent[component.key] = source
        } else {
          sourcesToCreate.append(component.inventoryName)
        }
      }
    }

    let rootItems = runtime.harness.world.container?.items ?? []
    var existingByComponent: [String: MikroObject] = [:]
    let recordedByComponent = Dictionary(
      uniqueKeysWithValues: matchingApplications.first?.components.map {
        ($0.componentKey, $0)
      } ?? []
    )
    for recorded in recordedByComponent.values {
      if let object = runtime.harness.findObject(recorded.rootObjectID),
        object.parentSpace !== runtime.harness.world.container
      {
        throw MikroKhorosError.runtime(
          "world_template.component_invalid",
          "a template facility is outside the root world space",
          details: ["component": recorded.componentKey, "object": object.hash]
        )
      }
    }
    for item in rootItems {
      guard let lineage = item.object.lineage?.worldTemplate,
        lineage.templateID == definition.id,
        lineage.templateVersion == definition.version
      else { continue }
      guard lineage.applicationID == applicationID,
        definition.components.contains(where: { $0.key == lineage.componentKey }),
        existingByComponent[lineage.componentKey] == nil
      else {
        throw MikroKhorosError.runtime(
          "world_template.component_invalid",
          "the world contains invalid or duplicate template components"
        )
      }
      existingByComponent[lineage.componentKey] = item.object
    }
    for (componentKey, object) in existingByComponent {
      guard
        let componentDefinition = definition.components.first(where: {
          $0.key == componentKey
        }), let recorded = recordedByComponent[componentKey]
      else {
        throw MikroKhorosError.runtime(
          "world_template.component_invalid",
          "a deployed template component has no application record",
          details: ["component": componentKey]
        )
      }
      let recordedSource = inventory.allInventoryObjects(includeDeleted: true).first {
        $0.id == recorded.inventoryObjectID
      }
      let hasCanonicalSourceAuthority: Bool
      if let recordedSource, usesGeneralSources,
        let generalSource = candidateGeneralSources[componentKey],
        let provenance = recordedSource.forkProvenance
      {
        // Current default-khoros materializes from the same ordinary World
        // duplicate that the human sees in Inventory.  Authenticate both the
        // destination binding and its exact General parent; do not fall back
        // to package identity alone.
        hasCanonicalSourceAuthority =
          !recordedSource.deleted
          && recordedSource.templateSource == nil
          && recordedSource.worldBinding?.worldID == runtime.harness.world.hash
          && provenance.parentInventoryObjectID == generalSource.id
          && recordedSource.packageID == componentDefinition.packageID
          && recordedSource.packageVersion == componentDefinition.packageVersion
          && recordedSource.packageHash == generalSource.packageHash
      } else if let recordedSource, let source = recordedSource.templateSource {
        // Exact trusted legacy applications retain their canonical hidden
        // template-source lineage and bytes.
        hasCanonicalSourceAuthority =
          !usesGeneralSources
          && source.templateID == definition.id
          && source.templateVersion == definition.version
          && source.componentKey == componentKey
      } else {
        hasCanonicalSourceAuthority = false
      }
      guard let recordedSource, hasCanonicalSourceAuthority,
        recorded.rootObjectID == object.hash,
        object.lineage?.packageID == componentDefinition.packageID,
        object.lineage?.packageVersion == componentDefinition.packageVersion,
        object.lineage?.inventoryObjectID == recordedSource.id,
        object.lockInfo?.reason == componentDefinition.pickupLockReason,
        Set(recorded.ownedObjectIDs).count == recorded.ownedObjectIDs.count,
        Set(
          recorded.ownedObjectIDs.compactMap {
            runtime.harness.findObject($0)?.lineage?.definitionNodeKey
          }
        ) == Set(componentDefinition.ownedObjectKeys),
        recorded.ownedObjectIDs.allSatisfy({ childID in
          guard let child = runtime.harness.findObject(childID),
            let rootLineage = object.lineage,
            let childLineage = child.lineage,
            componentDefinition.ownedObjectKeys.contains(childLineage.definitionNodeKey)
          else { return false }
          return child.parentSpace === object.container
            && child.lineage
              == Self.lineageForDefinitionNode(
                rootLineage,
                nodeKey: childLineage.definitionNodeKey
              )
            && child.lockInfo != nil
        })
      else {
        throw MikroKhorosError.runtime(
          "world_template.component_invalid",
          "a deployed template component does not match its application record",
          details: ["component": componentKey]
        )
      }
    }

    var reserved = Set(rootItems.map(\.coordinate))
    var planned: [WorldTemplatePlannedComponent] = []
    for component in definition.components {
      if let existing = existingByComponent[component.key], let coordinate = existing.coordinate {
        planned.append(
          WorldTemplatePlannedComponent(
            definition: component,
            inventoryObjectID: existing.lineage?.inventoryObjectID,
            existingObjectID: existing.hash,
            actualCoordinate: coordinate,
            collisionObjectID: nil
          )
        )
        continue
      }
      let occupant = rootItems.first(where: { $0.coordinate == component.coordinate })?.object.hash
      let actual: Coordinate
      let collision: String?
      if occupant == nil && !reserved.contains(component.coordinate) {
        actual = component.coordinate
        collision = nil
      } else if autoAdapt {
        actual = nearestFreeCoordinate(around: component.coordinate, reserved: reserved)
        collision = occupant ?? "reserved"
      } else {
        actual = component.coordinate
        collision = occupant ?? "reserved"
      }
      reserved.insert(actual)
      planned.append(
        WorldTemplatePlannedComponent(
          definition: component,
          inventoryObjectID: sourcesByComponent[component.key]?.id,
          existingObjectID: nil,
          actualCoordinate: actual,
          collisionObjectID: collision
        )
      )
    }

    return WorldTemplatePlan(
      definition: definition,
      worldID: runtime.harness.world.hash,
      applicationID: applicationID,
      packagesToInstall: packagesToInstall,
      packagesToReactivate: packagesToReactivate,
      foldersToCreate: foldersToCreate,
      sourcesToCreate: sourcesToCreate,
      worldForksToCreate: Array(Set(worldForksToCreate)).sorted(),
      components: planned,
      inventoryFingerprint: try fingerprint(inventory.document),
      worldFingerprint: try worldFingerprint(runtime.document),
      migration: migration
    )
  }

  @discardableResult
  public func apply(
    _ plan: WorldTemplatePlan,
    inventory: InventoryStore,
    runtime: WorldRuntime,
    autoAdapt: Bool = false
  ) throws -> WorldTemplateApplyResult {
    guard try fingerprint(inventory.document) == plan.inventoryFingerprint,
      try worldFingerprint(runtime.document) == plan.worldFingerprint
    else {
      throw MikroKhorosError.runtime(
        "world_template.plan_stale",
        "Inventory or world state changed after template preflight",
        suggestions: ["run the command again to compute a current plan"]
      )
    }
    guard plan.collisions.isEmpty else {
      throw MikroKhorosError.runtime(
        "world_template.placement_conflict",
        "one or more template coordinates contain unrelated world content",
        details: [
          "positions": plan.collisions.map { $0.definition.coordinate.description }
            .joined(separator: ",")
        ],
        suggestions: ["move the occupants or apply again with `--auto-adapt`"]
      )
    }

    let priorInventory = inventory.document
    let priorWorld = runtime.document
    let priorCredit = runtime.creditService.snapshot()
    var installed: [String] = []
    var reactivated: [String] = []
    var createdFolders: [String] = []
    var createdSources: [String] = []
    do {
      for source in plan.packagesToInstall {
        _ = try inventory.install(
          data: FirstPartyPackageCatalog.data(
            named: String(source.dropFirst("builtin:".count))
          )
        )
        installed.append(source)
      }
      for source in plan.packagesToReactivate {
        _ = try inventory.install(
          data: inventory.builtInPackageData(
            named: String(source.dropFirst("builtin:".count))
          )
        )
        reactivated.append(source)
      }
      for path in plan.foldersToCreate {
        _ = try inventory.createFolder(path: path)
        createdFolders.append(path)
      }
      if !plan.worldForksToCreate.isEmpty {
        for generalSourceID in plan.worldForksToCreate {
          let fork = try inventory.fork(
            id: generalSourceID,
            worldID: plan.worldID,
            persist: false
          )
          createdSources.append(fork.id)
        }
      } else if !plan.sourcesToCreate.isEmpty {
        let folder = try inventory.resolveFolder("/Templates/default-khoros")
        for component in plan.definition.components {
          guard
            try inventory.templateSource(
              templateID: plan.definition.id,
              templateVersion: plan.definition.version,
              componentKey: component.key
            ) == nil
          else { continue }
          let source = try inventory.createTemplateSource(
            packageID: component.packageID,
            version: component.packageVersion,
            name: component.inventoryName,
            folderID: folder.id,
            provenance: InventoryTemplateSourceProvenance(
              templateID: plan.definition.id,
              templateVersion: plan.definition.version,
              componentKey: component.key
            ),
            expectedPackageHash: plan.migration?.trustedPackageContentHashes[
              component.packageID
            ],
            includeHiddenPackage: plan.migration != nil
          )
          createdSources.append(source.id)
        }
      }
      let refreshed = try preflight(
        templateID: plan.definition.id,
        inventory: inventory,
        runtime: runtime,
        autoAdapt: autoAdapt
      )
      let stablePlan = WorldTemplatePlan(
        definition: refreshed.definition,
        worldID: refreshed.worldID,
        applicationID: plan.applicationID,
        packagesToInstall: [],
        packagesToReactivate: [],
        foldersToCreate: [],
        sourcesToCreate: [],
        worldForksToCreate: [],
        components: refreshed.components,
        inventoryFingerprint: refreshed.inventoryFingerprint,
        worldFingerprint: refreshed.worldFingerprint,
        migration: refreshed.migration
      )
      let runtimeResult = try runtime.applyWorldTemplate(stablePlan)
      return WorldTemplateApplyResult(
        plan: stablePlan,
        installedPackages: installed,
        reactivatedPackages: reactivated,
        createdFolders: createdFolders,
        createdInventoryObjectIDs: createdSources,
        runtime: runtimeResult
      )
    } catch let operationError {
      var recoveryFailures: [String] = []
      do {
        try inventory.restoreDocument(priorInventory)
      } catch {
        recoveryFailures.append("inventory: \(error)")
      }
      do {
        try runtime.restoreRuntimeState(
          from: priorWorld,
          creditSnapshot: priorCredit
        )
      } catch {
        recoveryFailures.append("world_runtime: \(error)")
      }
      guard recoveryFailures.isEmpty else {
        throw MikroKhorosError.runtime(
          "product.transaction_recovery_required",
          "the failed world-template operation could not restore every in-memory product state",
          details: [
            "operation_error": String(describing: operationError),
            "failed_restores": recoveryFailures.joined(separator: ","),
          ],
          suggestions: [
            "stop writing product state and run `khoros doctor` before retrying"
          ]
        )
      }
      throw operationError
    }
  }

  /// A template plan is valid only for the exact world seen at preflight.
  /// The ordered digests bind all immutable records. Include every mutable
  /// field and the pending events, even before they reach disk. A retention
  /// edit to an older page also changes the offsets of later compact runs.
  private func worldFingerprint(_ document: WorldDocument) throws -> String {
    guard let journal = document.journal else { return try fingerprint(document) }
    struct Revision: Encodable {
      let pages: [String]
      let editedOffsets: [Int]?
      let current: WorldDocument
    }
    var current = document
    current.journal = nil
    if !journal.needsReseal {
      current.residentEvents = Array(
        document.residentEvents.dropFirst(journal.sealedResidentEventCount))
      current.residentOperations = Array(
        document.residentOperations.dropFirst(journal.sealedResidentOperationCount))
    }
    return try fingerprint(
      Revision(
        pages: journal.pages,
        editedOffsets: journal.needsReseal ? journal.runs.map(\.before) : nil,
        current: current))
  }

  private func fingerprint<T: Encodable>(_ value: T) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    return SHA256Digest.hex(try encoder.encode(value))
  }

  private static func lineageForDefinitionNode(
    _ root: ObjectLineage,
    nodeKey: String
  ) -> ObjectLineage {
    ObjectLineage(
      packageID: root.packageID,
      packageVersion: root.packageVersion,
      packageHash: root.packageHash,
      inventoryObjectID: root.inventoryObjectID,
      inventoryRevision: root.inventoryRevision,
      deploymentID: root.deploymentID,
      restockRuleID: root.restockRuleID,
      worldTemplate: root.worldTemplate,
      definitionID: root.definitionID,
      definitionNodeKey: nodeKey,
      materializationOperationID: root.materializationOperationID,
      materializationReason: root.materializationReason,
      provisioning: root.provisioning
    )
  }

  private func nearestFreeCoordinate(
    around origin: Coordinate,
    reserved: Set<Coordinate>
  ) -> Coordinate {
    if !reserved.contains(origin) { return origin }
    var distance = 1
    while true {
      for offset in diamondOffsets(distance: distance) {
        let candidate = origin + offset
        if !reserved.contains(candidate) { return candidate }
      }
      distance += 1
    }
  }

  private func diamondOffsets(distance: Int) -> [Coordinate] {
    var result: [Coordinate] = []
    for index in 0..<distance {
      result.append(Coordinate(x: index, y: -distance + index))
    }
    for index in 0..<distance {
      result.append(Coordinate(x: distance - index, y: index))
    }
    for index in 0..<distance {
      result.append(Coordinate(x: -index, y: distance - index))
    }
    for index in 0..<distance {
      result.append(Coordinate(x: -distance + index, y: -index))
    }
    return result
  }
}

extension WorldTemplateDefinition {
  public static var defaultKhoros: WorldTemplateDefinition {
    makeDefaultKhoros(
      templateVersion: "1.1.0",
      marketplacePackageVersion: "1.1.0"
    )
  }

  /// The exact definition used before the Marketplace Using surface was
  /// added.  It is retained solely as a trusted persisted-world compatibility
  /// definition; fresh applications always use `defaultKhoros` above.
  public static var defaultKhorosV1: WorldTemplateDefinition {
    makeDefaultKhoros(
      templateVersion: "1.0.0",
      marketplacePackageVersion: "1.0.0"
    )
  }

  public static var defaultKhorosMigrationV1: WorldTemplateMigration {
    try! WorldTemplateMigration(
      from: .defaultKhorosV1,
      to: .defaultKhoros,
      strategy: .canonicalManagementOverlay,
      trustedPackageContentHashes: [
        FirstPartyPackageID.marketplace:
          "7a0109fc0c7a207c113f0edc13693b16fd08f617e55791602c2472d5ef14c8d5"
      ]
    )
  }

  private static func makeDefaultKhoros(
    templateVersion: String,
    marketplacePackageVersion: String
  ) -> WorldTemplateDefinition {
    try! WorldTemplateDefinition(
      id: "default-khoros",
      version: templateVersion,
      displayName: "Default Khoros",
      summary: "The built-in collaborative facilities for a mikrokhoros world.",
      components: [
        try! WorldTemplateComponentDefinition(
          key: DefaultKhorosComponent.athena.rawValue,
          packageID: FirstPartyPackageID.athena,
          packageVersion: "1.0.0",
          packageSource: "builtin:athena",
          inventoryName: "Athena",
          coordinate: DefaultKhorosLayout.athena
        ),
        try! WorldTemplateComponentDefinition(
          key: DefaultKhorosComponent.objectiveBoard.rawValue,
          packageID: FirstPartyPackageID.objectiveBoard,
          packageVersion: "1.0.0",
          packageSource: "builtin:objective-board",
          inventoryName: "Objective Board",
          coordinate: DefaultKhorosLayout.objectiveBoard,
          ownedObjectKeys: ["index"]
        ),
        try! WorldTemplateComponentDefinition(
          key: DefaultKhorosComponent.library.rawValue,
          packageID: FirstPartyPackageID.library,
          packageVersion: "1.0.0",
          packageSource: "builtin:library",
          inventoryName: "Library",
          coordinate: DefaultKhorosLayout.library,
          ownedObjectKeys: ["catalog"]
        ),
        try! WorldTemplateComponentDefinition(
          key: DefaultKhorosComponent.warehouse.rawValue,
          packageID: FirstPartyPackageID.warehouse,
          packageVersion: "1.0.0",
          packageSource: "builtin:warehouse",
          inventoryName: "Warehouse",
          coordinate: DefaultKhorosLayout.warehouse,
          ownedObjectKeys: ["directory"]
        ),
        try! WorldTemplateComponentDefinition(
          key: DefaultKhorosComponent.marketplace.rawValue,
          packageID: FirstPartyPackageID.marketplace,
          packageVersion: marketplacePackageVersion,
          packageSource: "builtin:marketplace",
          inventoryName: "Marketplace",
          coordinate: DefaultKhorosLayout.marketplace,
          ownedObjectKeys: ["merchant"]
        ),
      ]
    )
  }
}
