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

import Crypto
import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

#if os(Windows)
  import WinSDK
#endif

#if os(Linux)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

public struct InstalledObjectPackage: Codable, Equatable, Sendable {
  public let manifest: ObjectPackageManifest
  public let contentHash: String
  public var visible: Bool
  public let installedAt: Date

  public init(
    manifest: ObjectPackageManifest,
    contentHash: String,
    visible: Bool = true,
    installedAt: Date = Date()
  ) {
    self.manifest = manifest
    self.contentHash = contentHash
    self.visible = visible
    self.installedAt = installedAt
  }
}

public enum InventoryFolderIdentity {
  public static let rootID = String(repeating: "0", count: 32)
}

public struct InventoryFolderRecord: Codable, Equatable, Sendable {
  public let id: String
  public var name: String
  public var parentID: String?
  public let createdAt: Date
  public var updatedAt: Date

  public init(
    id: String = InventoryIdentity.make(),
    name: String,
    parentID: String?,
    createdAt: Date = Date(),
    updatedAt: Date = Date()
  ) {
    self.id = id
    self.name = name
    self.parentID = parentID
    self.createdAt = createdAt
    self.updatedAt = updatedAt
  }

  public static func root(createdAt: Date = Date()) -> InventoryFolderRecord {
    InventoryFolderRecord(
      id: InventoryFolderIdentity.rootID,
      name: "Inventory",
      parentID: nil,
      createdAt: createdAt,
      updatedAt: createdAt
    )
  }
}

public struct InventoryForkProvenance: Codable, Equatable, Sendable {
  public let parentInventoryObjectID: String
  public let parentRevision: Int
  public let forkedAt: Date

  public init(parentInventoryObjectID: String, parentRevision: Int, forkedAt: Date = Date()) {
    self.parentInventoryObjectID = parentInventoryObjectID
    self.parentRevision = parentRevision
    self.forkedAt = forkedAt
  }
}

public struct InventoryWorldBinding: Codable, Equatable, Sendable {
  public let worldID: String

  public init(worldID: String) {
    self.worldID = worldID
  }
}

/// An immutable audit of one identity-preserving Inventory scope transition.
///
/// Scope moves coordinate more than one durable document: the Inventory
/// record changes in one file while a world cleanup event is written in
/// another.  Keeping the exact pre-move package/lineage tuple on the source
/// gives replay a cross-file proof that a cleanup event belongs to this
/// source's move, even after a fork's active provenance has been cleared on a
/// move back to General.
public struct InventoryScopeMoveAudit: Codable, Equatable, Sendable {
  public let id: String
  public let from: InventoryObjectScope
  public let to: InventoryObjectScope
  public let sourceRevision: Int
  public let packageID: String
  public let packageVersion: String
  public let packageHash: String
  public let forkParentInventoryObjectID: String?
  public let forkParentRevision: Int?

  public init(
    id: String = InventoryIdentity.make(),
    from: InventoryObjectScope,
    to: InventoryObjectScope,
    sourceRevision: Int,
    packageID: String,
    packageVersion: String,
    packageHash: String,
    forkParentInventoryObjectID: String? = nil,
    forkParentRevision: Int? = nil
  ) {
    self.id = id
    self.from = from
    self.to = to
    self.sourceRevision = sourceRevision
    self.packageID = packageID
    self.packageVersion = packageVersion
    self.packageHash = packageHash
    self.forkParentInventoryObjectID = forkParentInventoryObjectID
    self.forkParentRevision = forkParentRevision
  }
}

/// The human-facing location of an Inventory object.
///
/// A General object is reusable and can be forked into any number of worlds.
/// A world object is visible only in the selected world.  The existing
/// `worldBinding` field remains the persisted source of truth; this value type
/// gives callers a single, explicit vocabulary for querying and moving those
/// objects without making them understand that storage detail.
public enum InventoryObjectScope: Equatable, Sendable {
  case general
  case world(String)

  public var worldID: String? {
    guard case .world(let worldID) = self else { return nil }
    return worldID
  }

  public var isGeneral: Bool {
    if case .general = self { return true }
    return false
  }

  public static func worldID(_ worldID: String) -> Self {
    .world(worldID)
  }
}

extension InventoryObjectScope: Codable {
  private enum CodingKeys: String, CodingKey {
    case kind
    case worldID = "world_id"
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    switch try container.decode(String.self, forKey: .kind) {
    case "general":
      self = .general
    case "world":
      self = .world(try container.decode(String.self, forKey: .worldID))
    default:
      throw DecodingError.dataCorruptedError(
        forKey: .kind,
        in: container,
        debugDescription: "Inventory object scope must be general or world"
      )
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .general:
      try container.encode("general", forKey: .kind)
    case .world(let worldID):
      try container.encode("world", forKey: .kind)
      try container.encode(worldID, forKey: .worldID)
    }
  }
}

/// Describes whether a world object is a direct installation or a fork of a
/// reusable General object.  This is derived from the durable lineage fields
/// on `InventoryObjectRecord`, so old documents automatically acquire the
/// same explicit vocabulary when decoded.
public enum InventoryObjectOrigin: Equatable, Sendable {
  case general
  case worldDirect
  case forkedFromGeneral(parentInventoryObjectID: String)

  /// Compatibility spelling for callers that use “standalone” for a General
  /// source.  It deliberately aliases the canonical `.general` case.
  public static var standalone: Self { .general }

  public var parentInventoryObjectID: String? {
    guard case .forkedFromGeneral(let id) = self else { return nil }
    return id
  }
}

/// How a world fork resolves one declared secret field.  The map is sparse
/// for backwards compatibility: an absent entry on a legacy fork means the
/// old isolated behavior, while new forks explicitly mark every declared
/// secret as inherited.  `cleared` is a durable mask, not the same as an
/// absent credential.
public enum InventorySecretInheritanceMode: String, Codable, Equatable, Sendable {
  case inherited
  case cleared
}

extension InventoryObjectOrigin: Codable {
  private enum CodingKeys: String, CodingKey {
    case kind
    case parentInventoryObjectID = "parent_inventory_object_id"
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    switch try container.decode(String.self, forKey: .kind) {
    case "general":
      self = .general
    case "world_direct":
      self = .worldDirect
    case "forked_from_general":
      self = .forkedFromGeneral(
        parentInventoryObjectID: try container.decode(String.self, forKey: .parentInventoryObjectID)
      )
    default:
      throw DecodingError.dataCorruptedError(
        forKey: .kind,
        in: container,
        debugDescription: "Inventory object origin is invalid"
      )
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .general:
      try container.encode("general", forKey: .kind)
    case .worldDirect:
      try container.encode("world_direct", forKey: .kind)
    case .forkedFromGeneral(let parentInventoryObjectID):
      try container.encode("forked_from_general", forKey: .kind)
      try container.encode(parentInventoryObjectID, forKey: .parentInventoryObjectID)
    }
  }
}

public struct InventoryTemplateSourceProvenance: Codable, Equatable, Sendable {
  public let templateID: String
  public let templateVersion: String
  public let componentKey: String
  public let createdAt: Date

  public init(
    templateID: String,
    templateVersion: String,
    componentKey: String,
    createdAt: Date = Date()
  ) {
    self.templateID = templateID
    self.templateVersion = templateVersion
    self.componentKey = componentKey
    self.createdAt = createdAt
  }
}

public struct InventoryObjectRecord: Codable, Equatable, Sendable {
  public let id: String
  public var name: String
  public let packageID: String
  public let packageVersion: String
  public let packageHash: String
  public var revision: Int
  public var configuration: [String: JSONValue]
  public var credentialHandles: [String: String]
  /// Per-secret inheritance mode for world forks.  General/world-direct
  /// records keep this empty.  A missing key in old persisted records is
  /// intentionally treated as legacy isolated behavior.
  public var credentialInheritance: [String: InventorySecretInheritanceMode]
  public let requestedCapabilities: Set<ObjectCapability>
  public var grantedCapabilities: Set<ObjectCapability>
  public var managementState: [String: JSONValue]
  /// A snapshot of the currently effective non-secret configuration.
  ///
  /// For a fork this is retained for compatibility with older deployment
  /// callers and as a fallback if its General parent is unavailable.  Use
  /// `InventoryStore.effectiveConfiguration(of:)` when reading a fork: that
  /// method overlays `configurationOverrides` on the live General source.
  public var folderID: String
  public var forkProvenance: InventoryForkProvenance?
  public var worldBinding: InventoryWorldBinding?
  /// Values explicitly changed on this fork.  General and world-direct
  /// objects always have an empty map.  Documents written before this field
  /// existed decode a fork's complete configuration as overrides, preserving
  /// the old fork-isolated behavior.
  public var configurationOverrides: [String: JSONValue]
  /// Immutable product-level scope transitions for replay authentication.
  /// The setter is internal so only the trusted Inventory mutation path can
  /// append an audit; human/package callers can inspect it but cannot rewrite
  /// the relation through the public API.
  public internal(set) var scopeMoveHistory: [InventoryScopeMoveAudit]
  public let templateSource: InventoryTemplateSourceProvenance?
  public let createdAt: Date
  public var updatedAt: Date
  public var deleted: Bool

  public init(
    id: String = InventoryIdentity.make(),
    name: String,
    packageID: String,
    packageVersion: String,
    packageHash: String,
    revision: Int = 1,
    configuration: [String: JSONValue] = [:],
    credentialHandles: [String: String] = [:],
    credentialInheritance: [String: InventorySecretInheritanceMode] = [:],
    requestedCapabilities: Set<ObjectCapability> = [],
    grantedCapabilities: Set<ObjectCapability> = [],
    managementState: [String: JSONValue] = [:],
    folderID: String = InventoryFolderIdentity.rootID,
    forkProvenance: InventoryForkProvenance? = nil,
    worldBinding: InventoryWorldBinding? = nil,
    templateSource: InventoryTemplateSourceProvenance? = nil,
    createdAt: Date = Date(),
    updatedAt: Date = Date(),
    deleted: Bool = false,
    configurationOverrides: [String: JSONValue]? = nil
  ) {
    self.id = id
    self.name = name
    self.packageID = packageID
    self.packageVersion = packageVersion
    self.packageHash = packageHash
    self.revision = revision
    self.configuration = configuration
    self.credentialHandles = credentialHandles
    self.credentialInheritance = credentialInheritance
    self.requestedCapabilities = requestedCapabilities
    self.grantedCapabilities = grantedCapabilities
    self.managementState = managementState
    self.folderID = folderID
    self.forkProvenance = forkProvenance
    self.worldBinding = worldBinding
    self.configurationOverrides =
      configurationOverrides ?? (forkProvenance == nil ? [:] : configuration)
    self.scopeMoveHistory = []
    self.templateSource = templateSource
    self.createdAt = createdAt
    self.updatedAt = updatedAt
    self.deleted = deleted
  }

  private enum CodingKeys: String, CodingKey {
    case id, name, packageID, packageVersion, packageHash, revision, configuration
    case credentialHandles, credentialInheritance, requestedCapabilities, grantedCapabilities
    case managementState
    case folderID, forkProvenance, worldBinding, configurationOverrides, scopeMoveHistory
    case templateSource
    case createdAt, updatedAt, deleted
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let configuration = try container.decode([String: JSONValue].self, forKey: .configuration)
    let forkProvenance = try container.decodeIfPresent(
      InventoryForkProvenance.self, forKey: .forkProvenance)
    let configurationOverrides: [String: JSONValue]
    if container.contains(.configurationOverrides) {
      configurationOverrides = try container.decode(
        [String: JSONValue].self, forKey: .configurationOverrides)
    } else {
      // Before field-level inheritance existed, a fork copied its complete
      // configuration and was isolated from its parent.  Treat every copied
      // value as an explicit override during migration.
      configurationOverrides = forkProvenance == nil ? [:] : configuration
    }
    self.init(
      id: try container.decode(String.self, forKey: .id),
      name: try container.decode(String.self, forKey: .name),
      packageID: try container.decode(String.self, forKey: .packageID),
      packageVersion: try container.decode(String.self, forKey: .packageVersion),
      packageHash: try container.decode(String.self, forKey: .packageHash),
      revision: try container.decode(Int.self, forKey: .revision),
      configuration: configuration,
      credentialHandles: try container.decode([String: String].self, forKey: .credentialHandles),
      credentialInheritance: try container.decodeIfPresent(
        [String: InventorySecretInheritanceMode].self,
        forKey: .credentialInheritance
      ) ?? [:],
      requestedCapabilities: try container.decode(
        Set<ObjectCapability>.self, forKey: .requestedCapabilities),
      grantedCapabilities: try container.decode(
        Set<ObjectCapability>.self, forKey: .grantedCapabilities),
      managementState: try container.decode([String: JSONValue].self, forKey: .managementState),
      folderID: try container.decodeIfPresent(String.self, forKey: .folderID)
        ?? InventoryFolderIdentity.rootID,
      forkProvenance: try container.decodeIfPresent(
        InventoryForkProvenance.self, forKey: .forkProvenance),
      worldBinding: try container.decodeIfPresent(
        InventoryWorldBinding.self, forKey: .worldBinding),
      templateSource: try container.decodeIfPresent(
        InventoryTemplateSourceProvenance.self, forKey: .templateSource),
      createdAt: try container.decode(Date.self, forKey: .createdAt),
      updatedAt: try container.decode(Date.self, forKey: .updatedAt),
      deleted: try container.decode(Bool.self, forKey: .deleted),
      configurationOverrides: configurationOverrides
    )
    self.scopeMoveHistory =
      try container.decodeIfPresent(
        [InventoryScopeMoveAudit].self,
        forKey: .scopeMoveHistory
      ) ?? []
  }

  /// The explicit Inventory scope backed by the durable world binding.
  public var scope: InventoryObjectScope {
    get { worldBinding.map { .world($0.worldID) } ?? .general }
    set { worldBinding = newValue.worldID.map(InventoryWorldBinding.init(worldID:)) }
  }

  /// The durable origin of this object in the Inventory hierarchy.
  public var origin: InventoryObjectOrigin {
    if let forkProvenance {
      return .forkedFromGeneral(parentInventoryObjectID: forkProvenance.parentInventoryObjectID)
    }
    return worldBinding == nil ? .general : .worldDirect
  }

  public var isFork: Bool { forkProvenance != nil }

  public var inheritsConfigurationFromGeneral: Bool {
    isFork && configurationOverrides.isEmpty
  }
}

public struct InventoryDocument: Codable, Equatable, Sendable {
  /// Inventory schema version written by the unified source model.
  ///
  /// Version 4 is the last legacy document shape. The migration to version 5
  /// is deliberately lossless: it upgrades the document envelope and does
  /// not invent sources, instances, configuration, credentials, provenance,
  /// bindings, or deletion state.
  public static let currentSchemaVersion = 5
  public static let lastLegacySchemaVersion = 4

  public var schemaVersion: Int
  public var packages: [InstalledObjectPackage]
  public var folders: [InventoryFolderRecord]
  public var objects: [InventoryObjectRecord]
  public var worldReferences: [String: WorldArtifactReferences]

  private enum CodingKeys: String, CodingKey {
    case schemaVersion, packages, folders, objects, worldReferences
  }

  private enum RetiredCodingKeys: String, CodingKey {
    case workspaceReferences
  }

  public init(
    schemaVersion: Int = Self.currentSchemaVersion,
    packages: [InstalledObjectPackage] = [],
    folders: [InventoryFolderRecord] = [.root()],
    objects: [InventoryObjectRecord] = [],
    worldReferences: [String: WorldArtifactReferences] = [:]
  ) {
    self.schemaVersion = schemaVersion
    self.packages = packages
    self.folders = folders
    self.objects = objects
    self.worldReferences = worldReferences
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let storedVersion = try container.decode(Int.self, forKey: .schemaVersion)
    guard (1...Self.currentSchemaVersion).contains(storedVersion) else {
      throw MikroKhorosError.persistence("unsupported Inventory schema version")
    }
    let retiredContainer = try decoder.container(keyedBy: RetiredCodingKeys.self)
    guard !retiredContainer.contains(.workspaceReferences) else {
      throw MikroKhorosError.persistence(
        "Inventory document contains retired workspace references"
      )
    }
    let worldReferences =
      try container.decodeIfPresent(
        [String: WorldArtifactReferences].self,
        forKey: .worldReferences
      ) ?? [:]
    try Self.validateWorldReferenceIdentities(worldReferences)
    self.init(
      schemaVersion: Self.currentSchemaVersion,
      packages: try container.decode([InstalledObjectPackage].self, forKey: .packages),
      folders: try container.decodeIfPresent([InventoryFolderRecord].self, forKey: .folders)
        ?? [.root()],
      objects: try container.decode([InventoryObjectRecord].self, forKey: .objects),
      worldReferences: worldReferences
    )
  }

  fileprivate static func validateWorldReferenceIdentities(
    _ worldReferences: [String: WorldArtifactReferences]
  ) throws {
    guard worldReferences.keys.allSatisfy(InventoryIdentity.isValid) else {
      throw MikroKhorosError.persistence("Inventory contains invalid world references")
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(schemaVersion, forKey: .schemaVersion)
    try container.encode(packages, forKey: .packages)
    try container.encode(folders, forKey: .folders)
    try container.encode(objects, forKey: .objects)
    try container.encode(worldReferences, forKey: .worldReferences)
  }
}

public struct WorldArtifactReferences: Codable, Equatable, Sendable {
  public let credentialHandles: Set<String>
  public let packageHashes: Set<String>

  public init(credentialHandles: Set<String>, packageHashes: Set<String>) {
    self.credentialHandles = credentialHandles
    self.packageHashes = packageHashes
  }

  public static let empty = WorldArtifactReferences(
    credentialHandles: [],
    packageHashes: []
  )

  public func union(_ other: WorldArtifactReferences) -> WorldArtifactReferences {
    WorldArtifactReferences(
      credentialHandles: credentialHandles.union(other.credentialHandles),
      packageHashes: packageHashes.union(other.packageHashes)
    )
  }
}

public struct InventoryReadiness: Equatable, Sendable {
  public let ready: Bool
  public let missingConfiguration: [String]
  public let missingCredentials: [String]
  public let missingCapabilities: [ObjectCapability]

  public init(
    missingConfiguration: [String],
    missingCredentials: [String],
    missingCapabilities: [ObjectCapability]
  ) {
    self.missingConfiguration = missingConfiguration.sorted()
    self.missingCredentials = missingCredentials.sorted()
    self.missingCapabilities = missingCapabilities.sorted { $0.rawValue < $1.rawValue }
    ready =
      self.missingConfiguration.isEmpty && self.missingCredentials.isEmpty
      && self.missingCapabilities.isEmpty
  }
}

public struct PackageInstallationResult: Equatable, Sendable {
  public let package: InstalledObjectPackage
  public let inventoryObject: InventoryObjectRecord?
}

public struct ObjectDeploymentSnapshot: Codable, Equatable, Sendable {
  public let manifest: ObjectPackageManifest
  public let runtimeAdapterID: String
  public let runtimeAdapterVersion: String
  public let objectID: String
  public let name: String
  public let configuration: [String: JSONValue]
  public let credentialHandles: [String: String]
  public let privateState: [String: JSONValue]
  public let currentDurability: Int?
  public let instanceRevision: Int
  public let pickupLock: ObjectLock?
  public let capturedCapabilities: Set<ObjectCapability>
  public let lineage: ObjectLineage
  public let ownedObjects: [OwnedObjectDeploymentSnapshot]

  public init(
    manifest: ObjectPackageManifest,
    runtimeAdapterID: String? = nil,
    runtimeAdapterVersion: String? = nil,
    objectID: String,
    name: String,
    configuration: [String: JSONValue],
    credentialHandles: [String: String],
    privateState: [String: JSONValue],
    currentDurability: Int?,
    instanceRevision: Int = 1,
    pickupLock: ObjectLock? = nil,
    capturedCapabilities: Set<ObjectCapability>,
    lineage: ObjectLineage,
    ownedObjects: [OwnedObjectDeploymentSnapshot] = []
  ) {
    self.manifest = manifest
    self.runtimeAdapterID = runtimeAdapterID ?? ObjectRuntimeRegistry.declarativeAdapterID
    self.runtimeAdapterVersion =
      runtimeAdapterVersion
      ?? ObjectRuntimeRegistry.declarativeAdapterVersion
    self.objectID = objectID
    self.name = name
    self.configuration = configuration
    self.credentialHandles = credentialHandles
    self.privateState = privateState
    self.currentDurability = currentDurability
    self.instanceRevision = instanceRevision
    self.pickupLock = pickupLock
    self.capturedCapabilities = capturedCapabilities
    self.lineage = lineage
    self.ownedObjects = ownedObjects
  }

  private enum CodingKeys: String, CodingKey {
    case manifest, runtimeAdapterID, runtimeAdapterVersion, objectID, name, configuration
    case credentialHandles, privateState, currentDurability, instanceRevision, pickupLock
    case capturedCapabilities, lineage, ownedObjects
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let manifest = try container.decode(ObjectPackageManifest.self, forKey: .manifest)
    self.init(
      manifest: manifest,
      runtimeAdapterID: try container.decodeIfPresent(String.self, forKey: .runtimeAdapterID)
        ?? ObjectRuntimeRegistry.declarativeAdapterID,
      runtimeAdapterVersion: try container.decodeIfPresent(
        String.self, forKey: .runtimeAdapterVersion
      ) ?? ObjectRuntimeRegistry.declarativeAdapterVersion,
      objectID: try container.decode(String.self, forKey: .objectID),
      name: try container.decode(String.self, forKey: .name),
      configuration: try container.decode([String: JSONValue].self, forKey: .configuration),
      credentialHandles: try container.decode([String: String].self, forKey: .credentialHandles),
      privateState: try container.decode([String: JSONValue].self, forKey: .privateState),
      currentDurability: try container.decodeIfPresent(Int.self, forKey: .currentDurability),
      instanceRevision: try container.decodeIfPresent(Int.self, forKey: .instanceRevision) ?? 1,
      pickupLock: try container.decodeIfPresent(ObjectLock.self, forKey: .pickupLock),
      capturedCapabilities: try container.decode(
        Set<ObjectCapability>.self, forKey: .capturedCapabilities),
      lineage: try container.decode(ObjectLineage.self, forKey: .lineage),
      ownedObjects: try container.decodeIfPresent(
        [OwnedObjectDeploymentSnapshot].self, forKey: .ownedObjects) ?? []
    )
  }
}

public struct OwnedObjectDeploymentSnapshot: Codable, Equatable, Sendable {
  public let localID: String
  public let objectID: String
  public let parentObjectID: String
  public let coordinate: Coordinate
  public let definition: DeclarativeObjectDefinition
  public let privateState: [String: JSONValue]
  public let currentDurability: Int?
  public let pickupLock: ObjectLock?

  public init(
    localID: String,
    objectID: String,
    parentObjectID: String,
    coordinate: Coordinate,
    definition: DeclarativeObjectDefinition,
    privateState: [String: JSONValue],
    currentDurability: Int?,
    pickupLock: ObjectLock? = nil
  ) {
    self.localID = localID
    self.objectID = objectID
    self.parentObjectID = parentObjectID
    self.coordinate = coordinate
    self.definition = definition
    self.privateState = privateState
    self.currentDurability = currentDurability
    self.pickupLock = pickupLock
  }
}

public struct ObjectDeploymentRecord: Codable, Equatable, Sendable {
  public let snapshot: ObjectDeploymentSnapshot
  public let destinationObjectID: String
  public let requestedCoordinate: Coordinate
  public let actualCoordinate: Coordinate
  public let adapted: Bool

  public init(
    snapshot: ObjectDeploymentSnapshot,
    destinationObjectID: String,
    requestedCoordinate: Coordinate,
    actualCoordinate: Coordinate,
    adapted: Bool
  ) {
    self.snapshot = snapshot
    self.destinationObjectID = destinationObjectID
    self.requestedCoordinate = requestedCoordinate
    self.actualCoordinate = actualCoordinate
    self.adapted = adapted
  }
}

public struct HumanObjectReportDraft: Equatable, Sendable {
  public let type: String
  public let title: String
  public let body: String
  public let payload: JSONValue

  public init(type: String, title: String, body: String, payload: JSONValue = .null) {
    self.type = type
    self.title = title
    self.body = body
    self.payload = payload
  }
}

public struct ObjectReport: Codable, Equatable, Sendable {
  public let id: String
  public let timestamp: Date
  public let worldID: String
  public let objectID: String
  public let inventoryObjectID: String
  public let inventoryRevision: Int
  public let packageID: String
  public let packageVersion: String
  public let type: String
  public let title: String
  public let body: String
  public let payload: JSONValue

  public init(
    id: String = InventoryIdentity.make(),
    timestamp: Date = Date(),
    worldID: String,
    objectID: String,
    lineage: ObjectLineage,
    type: String,
    title: String,
    body: String,
    payload: JSONValue
  ) {
    self.id = id
    self.timestamp = timestamp
    self.worldID = worldID
    self.objectID = objectID
    inventoryObjectID = lineage.inventoryObjectID
    inventoryRevision = lineage.inventoryRevision
    packageID = lineage.packageID
    packageVersion = lineage.packageVersion
    self.type = type
    self.title = title
    self.body = body
    self.payload = payload
  }
}

public struct RestockRule: Codable, Equatable, Sendable {
  public let id: String
  public let inventoryObjectID: String
  public let merchantID: String
  public var price: Decimal
  public var enabled: Bool
  public let requestedCoordinate: Coordinate
  public let autoAdapt: Bool
  public var createdObjects: [RestockStockRecord]
  /// The number of saleable concrete objects the merchant should maintain.
  /// This is a level, not a one-shot quantity: a sale or claim below this
  /// level causes an immediate refill when the lifetime cap permits it.
  public var targetStock: Int
  /// The lifetime supply ceiling. Every concrete deployment counts against
  /// this value, including the initial fill and objects which were later sold,
  /// picked up, or removed from the world.
  public var totalCap: Int
  /// Prevents a cap-exhaustion notification from being emitted repeatedly
  /// while the same deficit remains unresolved. It is persisted with the
  /// rule so a reload cannot reset the episode.
  public var exhaustionNotified: Bool

  public var createdObjectIDs: [String] { createdObjects.map(\.objectID) }
  public var totalCreated: Int { createdObjects.count }

  public init(
    id: String = InventoryIdentity.make(),
    inventoryObjectID: String,
    merchantID: String,
    price: Decimal,
    enabled: Bool = true,
    requestedCoordinate: Coordinate = .origin,
    autoAdapt: Bool = true,
    createdObjects: [RestockStockRecord] = [],
    targetStock: Int = 1,
    totalCap: Int = Int.max,
    exhaustionNotified: Bool = false
  ) {
    self.id = id
    self.inventoryObjectID = inventoryObjectID
    self.merchantID = merchantID
    self.price = price
    self.enabled = enabled
    self.requestedCoordinate = requestedCoordinate
    self.autoAdapt = autoAdapt
    self.createdObjects = createdObjects
    self.targetStock = targetStock
    self.totalCap = totalCap
    self.exhaustionNotified = exhaustionNotified
  }

  private enum CodingKeys: String, CodingKey {
    case id, inventoryObjectID, merchantID, price, enabled, requestedCoordinate, autoAdapt
    case createdObjects, targetStock, totalCap, exhaustionNotified
  }

  /// Restock rules were persisted before target/cap existed. Missing values
  /// intentionally decode to the old one-item/unbounded behaviour so existing
  /// worlds remain loadable while all newly written rules use the durable
  /// level-and-cap model.
  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      id: try container.decode(String.self, forKey: .id),
      inventoryObjectID: try container.decode(String.self, forKey: .inventoryObjectID),
      merchantID: try container.decode(String.self, forKey: .merchantID),
      price: try container.decode(Decimal.self, forKey: .price),
      enabled: try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true,
      requestedCoordinate: try container.decodeIfPresent(
        Coordinate.self, forKey: .requestedCoordinate
      ) ?? .origin,
      autoAdapt: try container.decodeIfPresent(Bool.self, forKey: .autoAdapt) ?? true,
      createdObjects: try container.decodeIfPresent(
        [RestockStockRecord].self, forKey: .createdObjects
      ) ?? [],
      targetStock: try container.decodeIfPresent(Int.self, forKey: .targetStock) ?? 1,
      totalCap: try container.decodeIfPresent(Int.self, forKey: .totalCap) ?? Int.max,
      exhaustionNotified: try container.decodeIfPresent(
        Bool.self, forKey: .exhaustionNotified
      ) ?? false
    )
  }
}

public struct RestockStockRecord: Codable, Equatable, Sendable {
  public let objectID: String
  public let price: Decimal

  public init(objectID: String, price: Decimal) {
    self.objectID = objectID
    self.price = price
  }
}

/// A durable human-facing notice emitted when a merchant's lifetime supply
/// cap prevents the configured target from being restored.  This is kept
/// separate from object-package notifications: the host owns the stock rule
/// and can therefore emit the notice even when no concrete object is currently
/// listening.  One record is written per exhaustion episode.
public struct RestockNotification: Codable, Equatable, Sendable {
  public let id: String
  public let timestamp: Date
  public let worldID: String
  public let restockRuleID: String
  public let inventoryObjectID: String
  public let merchantID: String
  public let targetStock: Int
  public let totalCap: Int
  public let totalCreated: Int
  public let saleableStock: Int
  public let title: String
  public let body: String
  public let payload: JSONValue

  public init(
    id: String,
    timestamp: Date,
    worldID: String,
    restockRuleID: String,
    inventoryObjectID: String,
    merchantID: String,
    targetStock: Int,
    totalCap: Int,
    totalCreated: Int,
    saleableStock: Int,
    title: String,
    body: String,
    payload: JSONValue = .null
  ) {
    self.id = id
    self.timestamp = timestamp
    self.worldID = worldID
    self.restockRuleID = restockRuleID
    self.inventoryObjectID = inventoryObjectID
    self.merchantID = merchantID
    self.targetStock = targetStock
    self.totalCap = totalCap
    self.totalCreated = totalCreated
    self.saleableStock = saleableStock
    self.title = title
    self.body = body
    self.payload = payload
  }
}

/// A read-only description of an Inventory scope move.  Moving a General
/// source that already has world forks has consequences outside the single
/// Inventory document; callers must inspect this plan and perform their own
/// user-confirmed dependent-fork deletion transaction before retrying.
public struct InventoryObjectMovePlan: Codable, Equatable, Sendable {
  public let objectID: String
  public let from: InventoryObjectScope
  public let to: InventoryObjectScope
  public let dependentForkIDs: [String]

  public var requiresDependentForkCleanup: Bool { !dependentForkIDs.isEmpty }

  public init(
    objectID: String,
    from: InventoryObjectScope,
    to: InventoryObjectScope,
    dependentForkIDs: [String] = []
  ) {
    self.objectID = objectID
    self.from = from
    self.to = to
    self.dependentForkIDs = dependentForkIDs.sorted()
  }
}

public enum WorldCopyDeleteScope: Equatable, Sendable {
  case objects(Set<String>)
  case deployments(Set<String>)
  case all
}

public struct WorldCopyDeletionPreview: Equatable, Sendable {
  public let rootObjectIDs: [String]
  public let affectedObjectIDs: [String]

  public init(rootObjectIDs: [String], affectedObjectIDs: [String]) {
    self.rootObjectIDs = rootObjectIDs.sorted()
    self.affectedObjectIDs = affectedObjectIDs.sorted()
  }
}

public struct InventoryRestockEntry {
  public let object: MikroObject
  public let coordinate: Coordinate
  public let price: Decimal

  public init(object: MikroObject, coordinate: Coordinate, price: Decimal) {
    self.object = object
    self.coordinate = coordinate
    self.price = price
  }
}

/// Prepared material stock which is committed by the world purchase mutation.
/// The entry array is deliberately batch-shaped: an inventory rule may need to
/// refill several missing saleable objects after one purchase.
public struct InventoryRestockPlan {
  public let entries: [InventoryRestockEntry]
  let commit: () -> Void

  public var objects: [MikroObject] { entries.map(\.object) }
  public var coordinates: [Coordinate] { entries.map(\.coordinate) }
  public var prices: [Decimal] { entries.map(\.price) }

  /// Compatibility accessors for callers which only understand the legacy
  /// one-object plan. A valid plan produced by the runtime is never empty.
  public var object: MikroObject? { entries.first?.object }
  public var coordinate: Coordinate? { entries.first?.coordinate }
  public var price: Decimal? { entries.first?.price }

  public init(entries: [InventoryRestockEntry], commit: @escaping () -> Void) {
    self.entries = entries
    self.commit = commit
  }

  public init(
    object: MikroObject,
    coordinate: Coordinate,
    price: Decimal,
    commit: @escaping () -> Void
  ) {
    self.entries = [
      InventoryRestockEntry(object: object, coordinate: coordinate, price: price)
    ]
    self.commit = commit
  }

  public func commitPrepared() { commit() }
}

public protocol CredentialStore: Sendable {
  func put(_ secret: Data) throws -> String
  func read(handle: String) throws -> Data
  func contains(handle: String) -> Bool
  func remove(handle: String) throws
  func garbageCollect(retaining handles: Set<String>) throws
}

public final class FileCredentialStore: CredentialStore, @unchecked Sendable {
  public let directory: URL

  public init(directory: URL = FileCredentialStore.defaultDirectory) {
    self.directory = directory
  }

  public static var defaultDirectory: URL {
    MikroKhorosPaths.root
      .appendingPathComponent("credentials", isDirectory: true)
  }

  public func put(_ secret: Data) throws -> String {
    let handle = InventoryIdentity.make()
    try put(secret, handle: handle)
    return handle
  }

  /// Writes a credential under a caller-selected opaque handle. This is used
  /// when a product transaction must include both the credential file and a
  /// document that refers to it in one recoverable commit.
  func put(_ secret: Data, handle: String) throws {
    guard !secret.isEmpty else {
      throw MikroKhorosError.runtime(
        "inventory.secret_empty",
        "the secret value cannot be empty"
      )
    }
    guard InventoryIdentity.isValid(handle) else {
      throw MikroKhorosError.persistence("credential handle is invalid")
    }
    let url = credentialURL(handle: handle)
    do {
      try AtomicFileStore.write(
        secret,
        to: url,
        lockURL: directory.appendingPathComponent("credential-store.lock", isDirectory: true)
      )
    } catch {
      throw MikroKhorosError.persistence("could not save the credential version")
    }
  }

  func credentialURL(handle: String) -> URL {
    directory.appendingPathComponent(handle, isDirectory: false)
  }

  public func read(handle: String) throws -> Data {
    guard InventoryIdentity.isValid(handle) else {
      throw MikroKhorosError.persistence("credential handle is invalid")
    }
    do {
      return try Data(
        contentsOf: credentialURL(handle: handle),
        options: [.mappedIfSafe]
      )
    } catch {
      throw MikroKhorosError.runtime(
        "inventory.credential_unavailable",
        "a required credential version is unavailable",
        details: ["handle": handle]
      )
    }
  }

  public func contains(handle: String) -> Bool {
    InventoryIdentity.isValid(handle)
      && FileManager.default.fileExists(
        atPath: credentialURL(handle: handle).path
      )
  }

  public func remove(handle: String) throws {
    guard InventoryIdentity.isValid(handle) else { return }
    let url = credentialURL(handle: handle)
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    do { try FileManager.default.removeItem(at: url) } catch {
      throw MikroKhorosError.persistence("could not remove the credential version")
    }
  }

  public func garbageCollect(retaining handles: Set<String>) throws {
    guard FileManager.default.fileExists(atPath: directory.path) else { return }
    for url in try FileManager.default.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: nil,
      options: [.skipsHiddenFiles]
    )
    where InventoryIdentity.isValid(url.lastPathComponent)
      && !handles.contains(url.lastPathComponent)
    {
      try FileManager.default.removeItem(at: url)
    }
  }
}

public final class InventoryStore: @unchecked Sendable {
  public let url: URL
  public let packageDirectory: URL
  public let credentialStore: any CredentialStore
  public let limits: RuntimeLimits
  public let runtimeRegistry: ObjectRuntimeRegistry
  public private(set) var document: InventoryDocument

  /// A read projection can outlive its product lock. Restrict it permanently
  /// before it escapes so a later lock cannot turn stale data into a write.
  package private(set) var isReadOnlySnapshot = false

  package func restrictToReadOnlySnapshot() {
    isReadOnlySnapshot = true
  }

  /// A legacy document was decoded into the current in-memory representation
  /// and still needs an explicit, locked persistence migration. Loading an
  /// Inventory remains read-only; bootstrap or another application use case
  /// decides when this flag may be committed.
  public private(set) var needsPersistenceMigration = false
  private var transientReferences: [String: WorldArtifactReferences] = [:]

  public init(
    url: URL = InventoryStore.defaultURL,
    packageDirectory: URL? = nil,
    credentialStore: (any CredentialStore)? = nil,
    limits: RuntimeLimits = .defaults,
    runtimeRegistry: ObjectRuntimeRegistry = .declarativeOnly()
  ) throws {
    try limits.validate()
    self.url = url
    self.packageDirectory =
      packageDirectory
      ?? url.deletingLastPathComponent().appendingPathComponent("packages", isDirectory: true)
    self.credentialStore =
      credentialStore
      ?? FileCredentialStore(
        directory: url.deletingLastPathComponent()
          .appendingPathComponent("credentials", isDirectory: true)
      )
    self.limits = limits
    self.runtimeRegistry = runtimeRegistry
    let loaded = try Self.loadDocument(from: url, maximumBytes: limits.maximumInventoryBytes)
    self.document = loaded.document
    self.needsPersistenceMigration =
      loaded.sourceSchemaVersion < InventoryDocument.currentSchemaVersion
    try validateDocument()
  }

  public static var defaultURL: URL {
    MikroKhorosPaths.root
      .appendingPathComponent("inventory.json", isDirectory: false)
  }

  /// Adds every canonical first-party root source to General exactly once.
  ///
  /// This method intentionally creates one Inventory card per independently
  /// materializable definition.  Package-owned children (for example a
  /// Marketplace `merchant`, Library `catalog`, Warehouse `directory`, or
  /// Objective Board `index`) remain nodes in their package definition and do
  /// not become synthetic General cards.  Agent equipment is represented by
  /// the same source records; the host applies the lifecycle attachment policy
  /// Using policy when an instance is materialized; Backpack is the only
  /// source whose attachment is fixed by the lifecycle.
  ///
  /// The source identity is a deterministic hash of the built-in package ID,
  /// while existing user/source IDs are preserved.  A tombstoned General
  /// source is revived (preserving its ID and saved configuration) so a
  /// successful bootstrap always leaves every public built-in available;
  /// tombstoned World duplicates remain tombstoned and never satisfy this
  /// invariant.  A source already present under a non-deterministic legacy ID
  /// is reused rather than duplicated.  Package bytes are retained and
  /// checked by content hash before the single Inventory save.
  @discardableResult
  public func ensureBuiltInSources(date: Date = Date()) throws -> [InventoryObjectRecord] {
    try requireWritable()
    guard !FirstPartyPackageID.all.isEmpty else { return [] }

    var manifests: [(manifest: ObjectPackageManifest, data: Data, hash: String)] = []
    manifests.reserveCapacity(FirstPartyPackageID.all.count)
    for packageID in FirstPartyPackageID.all {
      let data = try builtInPackageData(named: packageID)
      let manifest = try JSONDecoder().decode(ObjectPackageManifest.self, from: data)
      try runtimeRegistry.validate(manifest)
      manifests.append((manifest, data, SHA256Digest.hex(data)))
    }

    let prior = document
    // A bootstrap is the explicit product-level boundary that may commit a
    // pending legacy schema migration, even when all built-in sources already
    // exist and no source/package rows need changing.
    var changed = needsPersistenceMigration
    var createdPackageURLs: [URL] = []
    do {
      for entry in manifests {
        let package: InstalledObjectPackage
        if let index = document.packages.firstIndex(where: {
          $0.manifest.id == entry.manifest.id
            && $0.manifest.version == entry.manifest.version
        }) {
          guard document.packages[index].contentHash == entry.hash,
            document.packages[index].manifest == entry.manifest
          else {
            throw MikroKhorosError.runtime(
              "object_package.version_collision",
              "a built-in object source version is already retained with different content",
              details: [
                "package": entry.manifest.id,
                "version": entry.manifest.version,
                "expected_hash": entry.hash,
                "stored_hash": document.packages[index].contentHash,
              ],
              suggestions: ["preserve the existing source under its original version"]
            )
          }
          package = document.packages[index]
        } else {
          package = InstalledObjectPackage(
            manifest: entry.manifest,
            contentHash: entry.hash,
            installedAt: date
          )
          document.packages.append(package)
          changed = true
        }

        let packageURL = packageDirectory.appendingPathComponent(
          "\(entry.hash).json", isDirectory: false)
        if FileManager.default.fileExists(atPath: packageURL.path) {
          let retained = try Data(contentsOf: packageURL, options: [.mappedIfSafe])
          guard SHA256Digest.hex(retained) == entry.hash else {
            throw MikroKhorosError.runtime(
              "object_package.content_corrupt",
              "a retained built-in object source has unexpected content",
              details: ["package": entry.manifest.id, "content_hash": entry.hash]
            )
          }
        } else {
          try FileManager.default.createDirectory(
            at: packageDirectory,
            withIntermediateDirectories: true
          )
          try entry.data.write(to: packageURL, options: [.atomic])
          createdPackageURLs.append(packageURL)
          changed = true
        }

        // Bootstrap is responsible for the reusable General catalog, not
        // merely for finding any record with the same artifact.  A World
        // duplicate (or a tombstoned World duplicate retained for lineage
        // cleanup) must never hide the General source.  The General catalog
        // is a required bootstrap invariant, so revive an exact tombstoned
        // General source before creating a new deterministic record.  This
        // preserves its identity and saved configuration while leaving all
        // world-bound projections untouched.
        let isGeneral: (InventoryObjectRecord) -> Bool = { object in
          object.worldBinding == nil
            && object.forkProvenance == nil
            && object.templateSource == nil
        }

        // Messenger 1.1 replaces the first generic Human Using projection
        // with exact Agent/Object contacts and contact-scoped threads. Keep
        // the deterministic General source identity and the user's saved
        // source state by rebinding only the exact trusted 1.0 built-in in
        // place. The retained 1.0 artifact remains available for historical
        // concrete lineage and replay.
        var hasCompatibleLegacyMessengerGeneral = false
        if entry.manifest.id == FirstPartyPackageID.messenger,
          entry.manifest.version == "1.1.0"
        {
          let legacyHash = try FirstPartyPackageCatalog.legacyMessengerV1ContentHash()
          if let legacyGeneralIndex = document.objects.firstIndex(where: { object in
            !object.deleted
              && isGeneral(object)
              && object.packageID == FirstPartyPackageID.messenger
              && object.packageVersion == "1.0.0"
              && object.packageHash == legacyHash
          }) {
            let legacy = document.objects[legacyGeneralIndex]
            // A completed scope move is durable authentication for old World
            // cleanup events. Its package tuple must remain the historical
            // 1.0 tuple, so never rewrite that evidence just to refresh the
            // human management surface. The exact retained 1.0 Messenger is
            // a compatible built-in source and receives the current Contacts
            // interface through the runtime adapter's narrow legacy overlay.
            if !legacy.scopeMoveHistory.isEmpty {
              hasCompatibleLegacyMessengerGeneral = true
            } else {
              guard legacy.revision < Int.max else {
                throw MikroKhorosError.runtime(
                  "inventory.revision_exhausted",
                  "the Messenger source revision cannot be increased further"
                )
              }
              var upgraded = InventoryObjectRecord(
                id: legacy.id,
                name: legacy.name,
                packageID: legacy.packageID,
                packageVersion: entry.manifest.version,
                packageHash: entry.hash,
                revision: legacy.revision + 1,
                configuration: legacy.configuration,
                credentialHandles: legacy.credentialHandles,
                credentialInheritance: legacy.credentialInheritance,
                requestedCapabilities: legacy.requestedCapabilities,
                grantedCapabilities: legacy.grantedCapabilities,
                managementState: legacy.managementState,
                folderID: legacy.folderID,
                forkProvenance: nil,
                worldBinding: nil,
                templateSource: nil,
                createdAt: legacy.createdAt,
                updatedAt: date,
                deleted: false,
                configurationOverrides: [:]
              )
              upgraded.scopeMoveHistory = legacy.scopeMoveHistory
              document.objects[legacyGeneralIndex] = upgraded
              changed = true
            }
          }
        }
        let hasGeneralSource = document.objects.contains { object in
          !object.deleted
            && isGeneral(object)
            && object.packageID == entry.manifest.id
            && object.packageVersion == entry.manifest.version
            && object.packageHash == entry.hash
        }
        if hasGeneralSource || hasCompatibleLegacyMessengerGeneral { continue }

        if let tombstonedGeneralIndex = document.objects.firstIndex(where: { object in
          object.deleted
            && isGeneral(object)
            && object.packageID == entry.manifest.id
            && object.packageVersion == entry.manifest.version
            && object.packageHash == entry.hash
        }) {
          document.objects[tombstonedGeneralIndex].deleted = false
          document.objects[tombstonedGeneralIndex].revision =
            document.objects[tombstonedGeneralIndex].revision < Int.max
            ? document.objects[tombstonedGeneralIndex].revision + 1
            : Int.max
          document.objects[tombstonedGeneralIndex].updatedAt = date
          changed = true
          continue
        }

        // A source can have been moved from General into a World while
        // retaining the deterministic built-in ID.  Do not overwrite that
        // world-bound record just to restore the General catalog.  Derive a
        // stable collision-resistant replacement instead; the normal
        // first-run path still uses the canonical ID above.
        var sourceID = FirstPartyPackageCatalog.builtInSourceID(for: entry.manifest.id)
        var collisionIndex = 0
        while document.objects.contains(where: { $0.id == sourceID }) {
          collisionIndex += 1
          guard collisionIndex <= 1_024 else {
            throw MikroKhorosError.runtime(
              "inventory.builtin_source_collision",
              "the built-in source identity cannot be restored without replacing an existing object",
              details: ["package": entry.manifest.id]
            )
          }
          sourceID = String(
            SHA256Digest.hex(
              Data(
                "org.mikrokhoros.inventory.builtin-source-recovery\u{0}\(entry.manifest.id)\u{0}\(collisionIndex)"
                  .utf8
              )
            ).prefix(32)
          )
        }
        let source = try makeInventoryObject(
          package: package,
          name: entry.manifest.displayName,
          id: sourceID,
          date: date
        )
        document.objects.append(source)
        changed = true
      }

      if changed { try save(garbageCollectCredentials: false) }
    } catch {
      document = prior
      for packageURL in createdPackageURLs { try? FileManager.default.removeItem(at: packageURL) }
      throw error
    }

    return allInventoryObjects().filter { FirstPartyPackageID.all.contains($0.packageID) }
  }

  public var installedPackages: [InstalledObjectPackage] {
    document.packages.filter(\.visible).sorted {
      if $0.manifest.id != $1.manifest.id { return $0.manifest.id < $1.manifest.id }
      return Self.compareVersions($0.manifest.version, $1.manifest.version) == .orderedDescending
    }
  }

  public func allInventoryObjects(includeDeleted: Bool = false) -> [InventoryObjectRecord] {
    document.objects.filter { includeDeleted || !$0.deleted }.sorted { $0.id < $1.id }
  }

  /// Human-managed Inventory sources. Retained template sources remain
  /// available to migration, replay, and repair code through
  /// ``allInventoryObjects(includeDeleted:)`` but do not appear in human
  /// source lists or counts.
  public func humanInventoryObjects(includeDeleted: Bool = false) -> [InventoryObjectRecord] {
    allInventoryObjects(includeDeleted: includeDeleted).filter { $0.templateSource == nil }
  }

  /// Returns objects in the explicit General or world scope.  This is the
  /// canonical query for the Inventory sidebar; `allInventoryObjects()` is
  /// retained for compatibility with diagnostics and storage maintenance.
  public func objects(
    in scope: InventoryObjectScope,
    includeDeleted: Bool = false
  ) throws -> [InventoryObjectRecord] {
    try validate(scope: scope)
    return document.objects.filter { object in
      (includeDeleted || !object.deleted) && object.scope == scope
    }.sorted { $0.id < $1.id }
  }

  public func generalObjects(includeDeleted: Bool = false) -> [InventoryObjectRecord] {
    // Template-owned compatibility sources remain durable lineage and repair
    // inputs, but they are not human Inventory sources.  Fresh/current
    // built-ins have one reusable General source per public definition; an
    // upgraded default-khoros world may additionally retain five historical
    // template sources.  Keeping those records out of this canonical query
    // prevents duplicate cards and selectors without rewriting legacy World
    // lineage or deleting migration evidence.
    ((try? objects(in: .general, includeDeleted: includeDeleted)) ?? []).filter {
      $0.templateSource == nil
    }
  }

  public func worldObjects(
    worldID: String,
    includeDeleted: Bool = false
  ) throws -> [InventoryObjectRecord] {
    try objects(in: .world(worldID), includeDeleted: includeDeleted)
  }

  /// All world-bound forks of a General source, across every world.
  public func dependentForks(
    of generalObjectID: String,
    includeDeleted: Bool = false
  ) throws -> [InventoryObjectRecord] {
    let source = try resolve(generalObjectID, includeDeleted: includeDeleted)
    guard source.origin == .general else {
      throw MikroKhorosError.runtime(
        "inventory.fork_source_not_general",
        "dependent forks can only be queried for a General object"
      )
    }
    return document.objects.filter { object in
      (includeDeleted || !object.deleted)
        && object.forkProvenance?.parentInventoryObjectID == source.id
    }.sorted { $0.id < $1.id }
  }

  public func forks(
    of generalObjectID: String,
    in worldID: String? = nil,
    includeDeleted: Bool = false
  ) throws -> [InventoryObjectRecord] {
    let all = try dependentForks(of: generalObjectID, includeDeleted: includeDeleted)
    guard let worldID else { return all }
    try validate(scope: .world(worldID))
    return all.filter { $0.worldBinding?.worldID == worldID }
  }

  /// Resolves a fork's configuration against the current General source.
  ///
  /// A newly created fork stores a snapshot plus an empty override map.  The
  /// snapshot keeps old deployment/replay callers safe, while this method is
  /// the authoritative read path that makes untouched fields follow later
  /// General edits.  Legacy forks decode with all copied values as overrides,
  /// so their historical isolated behavior is preserved.
  public func effectiveConfiguration(of object: InventoryObjectRecord) -> [String: JSONValue] {
    effectiveConfiguration(of: object, visited: [])
  }

  public func effectiveConfiguration(of id: String, includeDeleted: Bool = false) throws
    -> [String: JSONValue]
  {
    effectiveConfiguration(of: try resolve(id, includeDeleted: includeDeleted))
  }

  /// Resolves the effective credential handle set for a source. New world
  /// forks explicitly inherit declared secrets from General; local values
  /// override an inherited handle and `cleared` masks it. Legacy forks have
  /// an empty mode map and therefore retain their historical isolated
  /// behavior instead of silently gaining access to a parent credential.
  public func effectiveCredentialHandles(
    of object: InventoryObjectRecord
  ) -> [String: String] {
    effectiveCredentialHandles(of: object, visited: [])
  }

  public func effectiveCredentialHandles(
    of id: String,
    includeDeleted: Bool = false
  ) throws -> [String: String] {
    effectiveCredentialHandles(
      of: try resolve(id, includeDeleted: includeDeleted)
    )
  }

  /// The revision that a newly deployed concrete object must capture.
  ///
  /// World forks intentionally keep their own local revision for overrides,
  /// while fields that are still inherited from General follow the parent's
  /// current configuration.  A concrete deployment therefore cannot use the
  /// fork record's local revision alone: after a General edit it would carry
  /// a stale lineage revision even though its effective values are current.
  /// The effective revision is the monotonic maximum of the source record and
  /// every live General ancestor.  Historical concrete objects retain the
  /// value captured at their own deployment boundary; this method is only
  /// used when creating a new object or validating that a captured value is
  /// not from the future.
  public func effectiveRevision(of object: InventoryObjectRecord) -> Int {
    effectiveRevision(of: object, visited: [])
  }

  public func effectiveRevision(of id: String, includeDeleted: Bool = false) throws -> Int {
    effectiveRevision(of: try resolve(id, includeDeleted: includeDeleted))
  }

  public func inheritsFromGeneral(
    _ object: InventoryObjectRecord,
    fieldID: String
  ) -> Bool {
    object.isFork && object.configurationOverrides[fieldID] == nil
  }

  public func templateSource(
    templateID: String,
    templateVersion: String,
    componentKey: String,
    includeDeleted: Bool = false
  ) throws -> InventoryObjectRecord? {
    let matches = document.objects.filter { object in
      (includeDeleted || !object.deleted)
        && object.templateSource?.templateID == templateID
        && object.templateSource?.templateVersion == templateVersion
        && object.templateSource?.componentKey == componentKey
    }
    guard matches.count <= 1 else {
      throw MikroKhorosError.runtime(
        "world_template.application_corrupt",
        "Inventory contains more than one canonical source for a template component",
        details: ["template": templateID, "component": componentKey],
        suggestions: ["run `khoros doctor` and repair the Inventory document"]
      )
    }
    return matches.first
  }

  public func allInventoryFolders() -> [InventoryFolderRecord] {
    document.folders.sorted { folderPath(for: $0.id) < folderPath(for: $1.id) }
  }

  public func resolveFolder(_ query: String) throws -> InventoryFolderRecord {
    let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
    if normalized.isEmpty || normalized == "/" || normalized == "Inventory" {
      return try rootFolder()
    }

    let identityMatches = document.folders.filter {
      $0.id == normalized || (normalized.count >= 4 && $0.id.hasPrefix(normalized))
    }
    if identityMatches.count == 1, let folder = identityMatches.first { return folder }
    if identityMatches.count > 1 {
      throw MikroKhorosError.runtime(
        "inventory.folder_ambiguous",
        "the Inventory folder id prefix is ambiguous",
        suggestions: ["use the complete Inventory folder id"]
      )
    }

    var components = normalized.split(separator: "/").map(String.init)
    if components.first == "Inventory" { components.removeFirst() }
    var current = try rootFolder()
    for component in components {
      let matches = document.folders.filter {
        $0.parentID == current.id && $0.name == component
      }
      guard let next = matches.first else {
        throw MikroKhorosError.runtime(
          "inventory.folder_not_found",
          "the Inventory folder does not exist",
          details: ["folder": normalized]
        )
      }
      current = next
    }
    return current
  }

  public func folderPath(for folderID: String) -> String {
    guard folderID != InventoryFolderIdentity.rootID else { return "/" }
    var names: [String] = []
    var currentID: String? = folderID
    var visited: Set<String> = []
    while let id = currentID, id != InventoryFolderIdentity.rootID,
      let folder = document.folders.first(where: { $0.id == id }), !visited.contains(id)
    {
      visited.insert(id)
      names.append(folder.name)
      currentID = folder.parentID
    }
    return names.reversed().joined(separator: "/")
  }

  public func childFolders(of folderID: String, recursive: Bool = false)
    -> [InventoryFolderRecord]
  {
    if !recursive {
      return document.folders.filter { $0.parentID == folderID }.sorted { $0.name < $1.name }
    }
    let descendants = descendantFolderIDs(of: folderID)
    return document.folders.filter { descendants.contains($0.id) }.sorted {
      folderPath(for: $0.id) < folderPath(for: $1.id)
    }
  }

  public func inventoryObjects(
    inFolder folderID: String,
    recursive: Bool = false,
    includeDeleted: Bool = false
  ) -> [InventoryObjectRecord] {
    var included = Set([folderID])
    if recursive { included.formUnion(descendantFolderIDs(of: folderID)) }
    return document.objects.filter {
      included.contains($0.folderID) && (includeDeleted || !$0.deleted)
    }.sorted { $0.id < $1.id }
  }

  @discardableResult
  public func createFolder(path: String) throws -> InventoryFolderRecord {
    let components = try Self.inventoryPathComponents(path)
    guard let name = components.last else {
      throw MikroKhorosError.runtime(
        "inventory.folder_root_exists",
        "the root Inventory folder already exists"
      )
    }
    guard document.folders.count < limits.maximumInventoryFolders else {
      throw MikroKhorosError.runtime(
        "inventory.folder_limit",
        "the Inventory folder limit has been reached",
        details: ["limit": String(limits.maximumInventoryFolders)]
      )
    }
    let parentPath = components.dropLast().joined(separator: "/")
    let parent = try resolveFolder(parentPath.isEmpty ? "/" : parentPath)
    try Self.validateFolderName(name)
    guard !document.folders.contains(where: { $0.parentID == parent.id && $0.name == name }) else {
      throw MikroKhorosError.runtime(
        "inventory.folder_exists",
        "an Inventory folder with this name already exists under the selected parent"
      )
    }
    let folder = InventoryFolderRecord(name: name, parentID: parent.id)
    document.folders.append(folder)
    do { try save() } catch {
      document.folders.removeAll { $0.id == folder.id }
      throw error
    }
    return folder
  }

  @discardableResult
  public func renameFolder(_ query: String, to name: String) throws -> InventoryFolderRecord {
    let folder = try resolveFolder(query)
    guard folder.id != InventoryFolderIdentity.rootID else {
      throw MikroKhorosError.runtime(
        "inventory.folder_root_immutable",
        "the root Inventory folder cannot be renamed"
      )
    }
    try Self.validateFolderName(name)
    guard
      !document.folders.contains(where: {
        $0.id != folder.id && $0.parentID == folder.parentID && $0.name == name
      })
    else {
      throw MikroKhorosError.runtime(
        "inventory.folder_exists",
        "an Inventory folder with this name already exists under the selected parent"
      )
    }
    return try mutateFolder(folder.id) {
      $0.name = name
      $0.updatedAt = Date()
    }
  }

  @discardableResult
  public func moveFolder(_ query: String, to parentQuery: String) throws
    -> InventoryFolderRecord
  {
    let folder = try resolveFolder(query)
    let parent = try resolveFolder(parentQuery)
    guard folder.id != InventoryFolderIdentity.rootID else {
      throw MikroKhorosError.runtime(
        "inventory.folder_root_immutable",
        "the root Inventory folder cannot be moved"
      )
    }
    guard folder.id != parent.id, !descendantFolderIDs(of: folder.id).contains(parent.id) else {
      throw MikroKhorosError.runtime(
        "inventory.folder_cycle",
        "moving this Inventory folder would create a cycle"
      )
    }
    guard
      !document.folders.contains(where: {
        $0.id != folder.id && $0.parentID == parent.id && $0.name == folder.name
      })
    else {
      throw MikroKhorosError.runtime(
        "inventory.folder_exists",
        "an Inventory folder with this name already exists under the selected parent"
      )
    }
    return try mutateFolder(folder.id) {
      $0.parentID = parent.id
      $0.updatedAt = Date()
    }
  }

  @discardableResult
  public func deleteFolder(_ query: String) throws -> InventoryFolderRecord {
    let folder = try resolveFolder(query)
    guard folder.id != InventoryFolderIdentity.rootID else {
      throw MikroKhorosError.runtime(
        "inventory.folder_root_immutable",
        "the root Inventory folder cannot be deleted"
      )
    }
    guard !document.folders.contains(where: { $0.parentID == folder.id }),
      !document.objects.contains(where: { $0.folderID == folder.id })
    else {
      throw MikroKhorosError.runtime(
        "inventory.folder_not_empty",
        "the Inventory folder must be empty before it can be deleted",
        suggestions: ["move its folders and Inventory objects first"]
      )
    }
    document.folders.removeAll { $0.id == folder.id }
    do { try save() } catch {
      document.folders.append(folder)
      throw error
    }
    return folder
  }

  @discardableResult
  public func moveInventoryObject(_ id: String, toFolder query: String) throws
    -> InventoryObjectRecord
  {
    let folder = try resolveFolder(query)
    let current = try resolve(id)
    guard let index = document.objects.firstIndex(where: { $0.id == current.id }) else {
      throw MikroKhorosError.runtime(
        "inventory.object_not_found", "the Inventory object does not exist")
    }
    guard document.objects[index].folderID != folder.id else { return document.objects[index] }
    let prior = document.objects[index]
    document.objects[index].folderID = folder.id
    document.objects[index].updatedAt = Date()
    do { try save() } catch {
      document.objects[index] = prior
      throw error
    }
    return document.objects[index]
  }

  @discardableResult
  public func fork(
    id: String,
    worldID: String,
    name: String? = nil,
    folder query: String? = nil,
    persist: Bool = true
  ) throws -> InventoryObjectRecord {
    let parent = try resolve(id)
    guard parent.origin == .general else {
      throw MikroKhorosError.runtime(
        "inventory.fork_source_not_general",
        "only objects in General can be forked into a world",
        suggestions: ["select the original General object instead of a world fork"]
      )
    }
    guard !FirstPartyPackageID.isFixedAgentAttachment(parent.packageID) else {
      // Backpack is materialized only by agent provisioning.  It is an
      // ordinary Inventory source for discovery/configuration, but it is not
      // a relocatable World source and must never be forked into a World
      // cell.  Keep this invariant at the low-level fork boundary so callers
      // that bypass the human host cannot create a droppable Backpack.
      throw MikroKhorosError.runtime(
        "object.fixed_agent_attachment",
        "the Backpack source can only be materialized by agent provisioning",
        suggestions: ["add or provision an agent instead of installing Backpack in a World"]
      )
    }
    let package = try package(contentHash: parent.packageHash)
    guard package.manifest.installation.additionalInventoryObjects == .allow else {
      throw MikroKhorosError.runtime(
        "inventory.additional_objects_denied",
        "this package does not permit additional Inventory objects"
      )
    }
    guard InventoryIdentity.isValid(worldID) else {
      throw MikroKhorosError.runtime(
        "world.id_invalid",
        "the selected world identity is invalid"
      )
    }
    let destinationFolder = try query.map(resolveFolder) ?? resolveFolder(parent.folderID)
    let resolvedName = name ?? "\(parent.name) fork"
    try Self.validateInventoryName(resolvedName)
    let inheritedSecrets = Dictionary(
      uniqueKeysWithValues: package.manifest.management.fields
        .filter { $0.kind == .secret }
        .map { ($0.id, InventorySecretInheritanceMode.inherited) }
    )
    let fork = InventoryObjectRecord(
      name: resolvedName,
      packageID: parent.packageID,
      packageVersion: parent.packageVersion,
      packageHash: parent.packageHash,
      configuration: parent.configuration,
      credentialInheritance: inheritedSecrets,
      requestedCapabilities: parent.requestedCapabilities,
      grantedCapabilities: parent.grantedCapabilities,
      managementState: parent.managementState,
      folderID: destinationFolder.id,
      forkProvenance: InventoryForkProvenance(
        parentInventoryObjectID: parent.id,
        parentRevision: parent.revision
      ),
      worldBinding: InventoryWorldBinding(worldID: worldID),
      configurationOverrides: [:]
    )
    document.objects.append(fork)
    do {
      try validateDocument()
      if persist { try save() }
    } catch {
      document.objects.removeAll { $0.id == fork.id }
      throw error
    }
    return fork
  }

  /// Removes a just-created world fork when the surrounding host operation
  /// fails before it can install the fork or persist a Using rule.  Ordinary
  /// user deletion deliberately remains tombstoned through `delete(id:)`; this
  /// narrow rollback hook is only valid for an uncommitted fork in the exact
  /// world supplied by the caller, so a failed composite operation cannot
  /// leave an active orphan source behind.
  @discardableResult
  func discardUncommittedFork(
    id: String,
    worldID: String,
    persist: Bool = true
  ) throws -> InventoryObjectRecord {
    let fork = try resolve(id, includeDeleted: true)
    guard fork.isFork,
      !fork.deleted,
      fork.worldBinding?.worldID == worldID
    else {
      throw MikroKhorosError.persistence(
        "only an active fork bound to the requested world can be rolled back"
      )
    }
    let previousObjects = document.objects
    document.objects.removeAll { $0.id == fork.id }
    do {
      try validateDocument()
      if persist { try save(garbageCollectCredentials: false) }
    } catch {
      document.objects = previousObjects
      throw error
    }
    return fork
  }

  /// Describes the consequences of moving an Inventory object between
  /// General and a world.  The plan is intentionally side-effect free so a
  /// UI or CLI can present the dependent-fork warning before asking for the
  /// required confirmations.
  public func planMove(
    id: String,
    to scope: InventoryObjectScope
  ) throws -> InventoryObjectMovePlan {
    let object = try resolve(id)
    try validate(scope: scope)
    let dependents: [String]
    if object.scope.isGeneral && !scope.isGeneral {
      // A tombstoned fork can still retain its world binding and a durable
      // world projection (for example after an interrupted composite
      // operation).  The product-level move service must see those records so
      // it can clean the projection before changing the General source.  The
      // low-level move remains conservative and rejects the non-empty
      // dependent set until the service has handled it.
      dependents = try dependentForks(of: object.id, includeDeleted: true).map(\.id)
    } else {
      dependents = []
    }
    return InventoryObjectMovePlan(
      objectID: object.id,
      from: object.scope,
      to: scope,
      dependentForkIDs: dependents
    )
  }

  /// Moves an object while preserving its identity and revision.  A General
  /// source with existing forks is rejected until its caller has explicitly
  /// handled those dependents; deleting forks is deliberately outside this
  /// single-document API and belongs to the product transaction layer.
  @discardableResult
  public func move(id: String, to scope: InventoryObjectScope) throws
    -> InventoryObjectRecord
  {
    try move(id: id, to: scope, persist: true)
  }

  /// Moves an object with optional persistence for a product-level
  /// transaction.  The default public `move(id:to:)` remains an immediate
  /// single-document operation; callers coordinating Inventory and one or
  /// more World documents pass `persist: false`, save all documents together,
  /// and let `ProductStateTransaction` commit or restore the files as one
  /// unit.
  @discardableResult
  public func move(
    id: String,
    to scope: InventoryObjectScope,
    persist: Bool
  ) throws -> InventoryObjectRecord {
    try move(
      id: id,
      to: scope,
      persist: persist,
      allowingDeletedDependentIDs: []
    )
  }

  /// Completes the Inventory half of a product scope move after the caller
  /// has prepared and removed every dependent fork projection in the same
  /// product transaction.  The dependent set must be exact and every record
  /// must already be tombstoned; this narrow hook avoids weakening the public
  /// single-document move guard while preserving immutable fork provenance.
  @discardableResult
  func moveAfterDependentCleanup(
    id: String,
    to scope: InventoryObjectScope,
    dependentForkIDs: [String],
    persist: Bool = false
  ) throws -> InventoryObjectRecord {
    let plan = try planMove(id: id, to: scope)
    guard Set(plan.dependentForkIDs) == Set(dependentForkIDs) else {
      throw MikroKhorosError.runtime(
        "inventory.move_dependent_set_changed",
        "the dependent Inventory fork set changed before the source move"
      )
    }
    for dependentID in dependentForkIDs {
      let dependent = try resolve(dependentID, includeDeleted: true)
      guard dependent.deleted,
        dependent.isFork,
        dependent.forkProvenance?.parentInventoryObjectID == id,
        dependent.worldBinding != nil
      else {
        throw MikroKhorosError.runtime(
          "inventory.move_dependent_not_cleaned",
          "a dependent Inventory fork was not tombstoned after its world projection cleanup",
          details: ["fork": dependentID]
        )
      }
    }
    return try move(
      id: id,
      to: scope,
      persist: persist,
      allowingDeletedDependentIDs: Set(dependentForkIDs)
    )
  }

  private func move(
    id: String,
    to scope: InventoryObjectScope,
    persist: Bool,
    allowingDeletedDependentIDs: Set<String>
  ) throws -> InventoryObjectRecord {
    let plan = try planMove(id: id, to: scope)
    let source = try resolve(plan.objectID)
    guard source.templateSource == nil else {
      throw MikroKhorosError.runtime(
        "inventory.move_template_source",
        "a canonical world-template source cannot be moved through ordinary Inventory scope management",
        details: ["object": source.id]
      )
    }
    guard plan.from != plan.to else { return try resolve(id) }
    let unresolvedDependents = plan.dependentForkIDs.filter { dependentID in
      !allowingDeletedDependentIDs.contains(dependentID)
        || (try? resolve(dependentID, includeDeleted: true).deleted) != true
    }
    guard unresolvedDependents.isEmpty else {
      throw MikroKhorosError.runtime(
        "inventory.move_has_dependent_forks",
        "moving this General object would invalidate installed world forks",
        details: [
          "object": plan.objectID,
          "dependent_forks": unresolvedDependents.joined(separator: ","),
        ],
        suggestions: ["confirm dependent-fork deletion before moving this object"]
      )
    }
    let audit = InventoryScopeMoveAudit(
      from: plan.from,
      to: scope,
      sourceRevision: source.revision,
      packageID: source.packageID,
      packageVersion: source.packageVersion,
      packageHash: source.packageHash,
      forkParentInventoryObjectID: source.forkProvenance?.parentInventoryObjectID,
      forkParentRevision: source.forkProvenance?.parentRevision
    )
    // Resolve inheritance before entering `mutateWithoutSaving`.  That
    // method holds an inout access to the Inventory store; calling back into
    // `self` from its closure would create an overlapping access trap when a
    // fork is moved back to General.
    let movedForkConfiguration: [String: JSONValue]? =
      scope.isGeneral && source.isFork
      ? effectiveConfiguration(of: source)
      : nil
    let movedForkCredentials: [String: String]? =
      scope.isGeneral && source.isFork
      ? effectiveCredentialHandles(of: source)
      : nil
    let change: (inout InventoryObjectRecord) throws -> Void = { object in
      if scope.isGeneral && object.isFork {
        // A move is a true relocation, not a new fork.  Once the object is
        // back in General it becomes an independent source carrying the
        // fork's current effective values and no stale world inheritance.
        object.configuration = movedForkConfiguration ?? object.configuration
        object.configurationOverrides = [:]
        object.credentialHandles = movedForkCredentials ?? object.credentialHandles
        object.credentialInheritance = [:]
        object.forkProvenance = nil
      }
      object.scope = scope
      object.scopeMoveHistory.append(audit)
      object.updatedAt = Date()
    }
    return try persist ? mutate(id, change: change) : mutateWithoutSaving(id, change: change)
  }

  /// Compatibility spelling used by command boundaries that model moves as a
  /// file operation.  It has the same identity-preserving semantics as
  /// `move(id:to:)`.
  @discardableResult
  public func moveInventoryObject(_ id: String, to scope: InventoryObjectScope) throws
    -> InventoryObjectRecord
  {
    try move(id: id, to: scope)
  }

  /// Tombstones a batch of Inventory objects without saving between records.
  /// Product-level scope moves use this to remove every dependent world fork
  /// only after their world copies and Using data have been prepared.  The
  /// caller can defer credential garbage collection until its encompassing
  /// product transaction has committed.
  @discardableResult
  public func tombstoneObjects(
    _ ids: [String],
    persist: Bool = true,
    garbageCollectCredentials: Bool = true
  ) throws -> [InventoryObjectRecord] {
    let uniqueIDs = Array(Set(ids)).sorted()
    guard !uniqueIDs.isEmpty else { return [] }
    let previous = document.objects
    do {
      for id in uniqueIDs {
        guard let index = document.objects.firstIndex(where: { $0.id == id }) else {
          throw MikroKhorosError.runtime(
            "inventory.object_not_found",
            "the Inventory object does not exist",
            details: ["object": id]
          )
        }
        // Tombstoning is intentionally idempotent for product transactions:
        // a previously deleted dependent fork may still need its world
        // projection cleaned, but it must not receive another revision bump.
        guard !document.objects[index].deleted else { continue }
        document.objects[index].deleted = true
        document.objects[index].credentialHandles = [:]
        document.objects[index].revision += 1
        document.objects[index].updatedAt = Date()
      }
      try validateDocument()
      if persist { try save(garbageCollectCredentials: garbageCollectCredentials) }
      return uniqueIDs.compactMap { id in document.objects.first(where: { $0.id == id }) }
    } catch {
      document.objects = previous
      throw error
    }
  }

  public func package(
    id: String,
    version: String? = nil,
    includeHidden: Bool = false
  ) throws -> InstalledObjectPackage {
    var matches = document.packages.filter {
      $0.manifest.id == id && (includeHidden || $0.visible)
        && (version == nil || $0.manifest.version == version)
    }
    guard !matches.isEmpty else {
      throw MikroKhorosError.runtime(
        "object_package.not_found",
        "the object package is not installed",
        details: ["package": id]
      )
    }
    matches.sort {
      Self.compareVersions($0.manifest.version, $1.manifest.version) == .orderedDescending
    }
    return matches[0]
  }

  public func package(contentHash: String) throws -> InstalledObjectPackage {
    guard let package = document.packages.first(where: { $0.contentHash == contentHash }) else {
      throw MikroKhorosError.runtime(
        "object_package.content_unavailable",
        "the retained package content is unavailable",
        details: ["content_hash": contentHash]
      )
    }
    return package
  }

  /// Keep a published facility under its original version, including when
  /// reactivating a hidden source. Never synthesize a missing alpha artifact.
  func builtInPackageData(named name: String) throws -> Data {
    let canonical = try FirstPartyPackageCatalog.manifest(named: name)
    guard
      let retained = document.packages.first(where: {
        $0.manifest.id == canonical.id && $0.manifest.version == canonical.version
          && PublishedFacility.matches(
            id: canonical.id, version: canonical.version, hash: $0.contentHash
          )
      })
    else {
      return try FirstPartyPackageCatalog.data(named: name)
    }
    let data = try BoundedPackageFile.read(
      packageDirectory.appendingPathComponent("\(retained.contentHash).json"),
      maximumBytes: limits.maximumPackageBytes
    )
    guard SHA256Digest.hex(data) == retained.contentHash,
      try JSONDecoder().decode(ObjectPackageManifest.self, from: data) == retained.manifest
    else {
      throw MikroKhorosError.runtime(
        "object_package.content_corrupt", "the retained facility artifact does not match Inventory"
      )
    }
    return data
  }

  /// Resolves a retained package by hash and verifies that the bytes retained
  /// on disk still hash to the same immutable package identity.  Hidden
  /// packages are deliberately included: old template lineages may retain an
  /// exact package artifact after it has been hidden from normal installation
  /// lists, and replay must validate those bytes rather than substitute a
  /// newer visible version.
  public func validatedPackage(contentHash: String) throws -> InstalledObjectPackage {
    let package = try package(contentHash: contentHash)
    let packageURL = packageDirectory.appendingPathComponent("\(contentHash).json")
    guard FileManager.default.fileExists(atPath: packageURL.path) else {
      throw MikroKhorosError.runtime(
        "object_package.content_unavailable",
        "the retained object package content is unavailable",
        details: ["content_hash": contentHash]
      )
    }
    let data: Data
    do {
      data = try BoundedPackageFile.read(
        packageURL,
        maximumBytes: limits.maximumPackageBytes
      )
    } catch let error as MikroKhorosError {
      // Preserve the bounded-reader's explicit too-large failure.  Mapping
      // it to “unavailable” would hide a retained-artifact limit violation
      // and make callers unable to distinguish corruption from oversize.
      throw error
    } catch {
      throw MikroKhorosError.runtime(
        "object_package.content_unavailable",
        "the retained object package content could not be read",
        details: ["content_hash": contentHash]
      )
    }
    guard SHA256Digest.hex(data) == contentHash else {
      throw MikroKhorosError.runtime(
        "object_package.content_corrupt",
        "the retained object package content hash does not match its Inventory record",
        details: ["content_hash": contentHash]
      )
    }
    let manifest: ObjectPackageManifest
    do {
      manifest = try JSONDecoder().decode(ObjectPackageManifest.self, from: data)
    } catch {
      throw MikroKhorosError.runtime(
        "object_package.content_corrupt",
        "the retained object package manifest could not be decoded",
        details: ["content_hash": contentHash]
      )
    }
    guard manifest == package.manifest else {
      throw MikroKhorosError.runtime(
        "object_package.content_corrupt",
        "the retained object package manifest does not match its Inventory record",
        details: ["content_hash": contentHash]
      )
    }
    return package
  }

  public func resolve(_ query: String, includeDeleted: Bool = false) throws
    -> InventoryObjectRecord
  {
    try HumanSelectorResolver.resolve(
      query,
      among: document.objects.filter { includeDeleted || !$0.deleted },
      id: \.id,
      name: { $0.name },
      kind: "Inventory object",
      listCommand: "khoros inventory list"
    ).value
  }

  @discardableResult
  public func install(data: Data) throws -> PackageInstallationResult {
    try requireWritable()
    guard data.count <= limits.maximumPackageBytes else {
      throw MikroKhorosError.runtime(
        "object_package.too_large",
        "the object package exceeds the configured byte limit",
        details: ["limit": String(limits.maximumPackageBytes)]
      )
    }
    let manifest: ObjectPackageManifest
    do { manifest = try JSONDecoder().decode(ObjectPackageManifest.self, from: data) } catch let
      error as MikroKhorosError
    {
      throw error
    } catch {
      throw MikroKhorosError.objectPackage("object package is not valid manifest JSON")
    }
    try runtimeRegistry.validate(manifest)
    let hash = SHA256Digest.hex(data)
    try PublishedFacility.validateBinding(manifest, hash: hash)
    if let existingIndex = document.packages.firstIndex(where: {
      $0.manifest.id == manifest.id && $0.manifest.version == manifest.version
    }) {
      guard document.packages[existingIndex].contentHash == hash else {
        throw MikroKhorosError.runtime(
          "object_package.version_collision",
          "this package id and version are already retained with different content",
          suggestions: ["publish changed package content under a new semantic version"]
        )
      }
      guard !document.packages[existingIndex].visible else {
        throw MikroKhorosError.runtime(
          "object_package.already_installed",
          "this object package version is already installed"
        )
      }
      document.packages[existingIndex].visible = true
      do { try save() } catch {
        document.packages[existingIndex].visible = false
        throw error
      }
      return PackageInstallationResult(
        package: document.packages[existingIndex],
        inventoryObject: nil
      )
    }

    let prior = document
    let package = InstalledObjectPackage(manifest: manifest, contentHash: hash)
    document.packages.append(package)
    var created: InventoryObjectRecord?
    if manifest.installation.onInstall == .createInventoryObject {
      created = try makeInventoryObject(package: package, name: manifest.displayName)
      document.objects.append(created!)
    }

    let packageURL = packageDirectory.appendingPathComponent("\(hash).json")
    let existed = FileManager.default.fileExists(atPath: packageURL.path)
    do {
      try FileManager.default.createDirectory(
        at: packageDirectory,
        withIntermediateDirectories: true
      )
      if !existed { try data.write(to: packageURL, options: [.atomic]) }
      try save()
    } catch {
      document = prior
      if !existed { try? FileManager.default.removeItem(at: packageURL) }
      throw error
    }
    return PackageInstallationResult(package: package, inventoryObject: created)
  }

  @discardableResult
  public func install(from source: String) async throws -> PackageInstallationResult {
    try await install(
      from: source,
      acquisitionPolicy: ObjectPackageAcquisitionContext.policy
    )
  }

  /// Installs one package under the supplied acquisition policy.
  ///
  /// The command-line default remains intentionally permissive enough for
  /// local development. Browser-originated requests supply the stricter
  /// browser policy through the application command boundary.
  @discardableResult
  public func install(
    from source: String,
    acquisitionPolicy: ObjectPackageAcquisitionPolicy
  ) async throws -> PackageInstallationResult {
    try acquisitionPolicy.validate(source: source)
    if source.hasPrefix("builtin:") {
      return try install(data: FirstPartyPackageCatalog.data(named: String(source.dropFirst(8))))
    }
    if let remote = URL(string: source), let scheme = remote.scheme?.lowercased(),
      scheme == "https" || scheme == "http"
    {
      let data = try await ObjectPackageDownloader.download(
        remote,
        maximumBytes: limits.maximumPackageBytes,
        acquisitionPolicy: acquisitionPolicy
      )
      return try install(data: data)
    }
    let fileURL = URL(fileURLWithPath: source)
    return try install(
      data: BoundedPackageFile.read(fileURL, maximumBytes: limits.maximumPackageBytes)
    )
  }

  public func removePackage(id: String, version: String? = nil) throws {
    let candidates = document.packages.indices.filter {
      document.packages[$0].manifest.id == id && document.packages[$0].visible
        && (version == nil || document.packages[$0].manifest.version == version)
    }
    guard !candidates.isEmpty else {
      throw MikroKhorosError.runtime(
        "object_package.not_found",
        "the object package is not installed"
      )
    }
    guard version != nil || candidates.count == 1 else {
      throw MikroKhorosError.runtime(
        "object_package.version_required",
        "more than one package version is installed",
        suggestions: ["select a package version explicitly"]
      )
    }
    for index in candidates { document.packages[index].visible = false }
    do { try save() } catch {
      for index in candidates { document.packages[index].visible = true }
      throw error
    }
  }

  @discardableResult
  public func create(packageID: String, version: String? = nil, name: String? = nil) throws
    -> InventoryObjectRecord
  {
    guard !FirstPartyPackageID.isFixedAgentAttachment(packageID) else {
      // The built-in Backpack source is seeded into General, but it is not a
      // user-creatable World source.  Keep this restriction at the generic
      // source-creation boundary as well as at fork/deployment boundaries so
      // a low-level caller cannot manufacture a second relocatable Backpack.
      throw MikroKhorosError.runtime(
        "object.fixed_agent_attachment",
        "the Backpack source is provided for agent provisioning and cannot be created manually",
        suggestions: ["use the built-in Backpack source when provisioning an agent"]
      )
    }
    let package = try package(id: packageID, version: version)
    guard package.manifest.installation.additionalInventoryObjects == .allow else {
      throw MikroKhorosError.runtime(
        "inventory.additional_objects_denied",
        "this package does not permit additional Inventory objects"
      )
    }
    let object = try makeInventoryObject(
      package: package,
      name: name ?? package.manifest.displayName
    )
    document.objects.append(object)
    do { try save() } catch {
      document.objects.removeAll { $0.id == object.id }
      throw error
    }
    return object
  }

  @discardableResult
  public func createTemplateSource(
    packageID: String,
    version: String,
    name: String,
    folderID: String,
    provenance: InventoryTemplateSourceProvenance,
    expectedPackageHash: String? = nil,
    includeHiddenPackage: Bool = false
  ) throws -> InventoryObjectRecord {
    guard !FirstPartyPackageID.isFixedAgentAttachment(packageID) else {
      throw MikroKhorosError.runtime(
        "object.fixed_agent_attachment",
        "the Backpack source cannot be captured as a World template source",
        suggestions: ["capture the World composition without agent equipment"]
      )
    }
    if let existing = try templateSource(
      templateID: provenance.templateID,
      templateVersion: provenance.templateVersion,
      componentKey: provenance.componentKey
    ) {
      return existing
    }
    let package: InstalledObjectPackage
    if let expectedPackageHash {
      let retained = try self.package(contentHash: expectedPackageHash)
      guard retained.manifest.id == packageID,
        retained.manifest.version == version,
        includeHiddenPackage || retained.visible
      else {
        throw MikroKhorosError.runtime(
          "world_template.migration_artifact_missing",
          "the exact retained package required by this template source is unavailable",
          details: [
            "package": packageID,
            "version": version,
            "content_hash": expectedPackageHash,
          ]
        )
      }
      package = retained
    } else {
      package = try self.package(
        id: packageID,
        version: version,
        includeHidden: includeHiddenPackage
      )
    }
    guard document.folders.contains(where: { $0.id == folderID }) else {
      throw MikroKhorosError.runtime(
        "inventory.folder_not_found",
        "the canonical template-source folder does not exist"
      )
    }
    var object = try makeInventoryObject(package: package, name: name)
    object.folderID = folderID
    object = InventoryObjectRecord(
      id: object.id,
      name: object.name,
      packageID: object.packageID,
      packageVersion: object.packageVersion,
      packageHash: object.packageHash,
      revision: object.revision,
      configuration: object.configuration,
      credentialHandles: object.credentialHandles,
      credentialInheritance: object.credentialInheritance,
      requestedCapabilities: object.requestedCapabilities,
      grantedCapabilities: object.grantedCapabilities,
      managementState: object.managementState,
      folderID: folderID,
      templateSource: provenance,
      createdAt: object.createdAt,
      updatedAt: object.updatedAt
    )
    document.objects.append(object)
    do { try save() } catch {
      document.objects.removeAll { $0.id == object.id }
      throw error
    }
    return object
  }

  public func restoreDocument(_ value: InventoryDocument, persist: Bool = true) throws {
    let prior = document
    document = value
    do {
      try validateDocument()
      if persist { try save() }
    } catch {
      document = prior
      throw error
    }
  }

  /// Reloads the authoritative Inventory document from disk without
  /// disturbing references held by live WorldRuntime owners.  Product-level
  /// recovery calls this immediately after `ProductStateTransaction` restores
  /// files so an already-open store cannot plan a move from stale memory.
  public func reloadFromDisk() throws {
    let prior = document
    let priorMigration = needsPersistenceMigration
    let loaded = try Self.loadDocument(from: url, maximumBytes: limits.maximumInventoryBytes)
    document = loaded.document
    needsPersistenceMigration =
      loaded.sourceSchemaVersion < InventoryDocument.currentSchemaVersion
    do {
      try validateDocument()
    } catch {
      document = prior
      needsPersistenceMigration = priorMigration
      throw error
    }
  }

  @discardableResult
  public func configure(
    id: String,
    setting values: [String: JSONValue],
    unsetting fields: Set<String> = []
  ) throws -> InventoryObjectRecord {
    let current = try resolve(id)
    let package = try package(contentHash: current.packageHash)
    let isFork = current.isFork
    var next = effectiveConfiguration(of: current)
    var overrides = current.configurationOverrides
    var credentialHandles = current.credentialHandles
    var credentialInheritance = current.credentialInheritance
    for fieldID in values.keys {
      guard let field = package.manifest.management.fields.first(where: { $0.id == fieldID }) else {
        throw MikroKhorosError.runtime(
          "inventory.field_unknown",
          "the configuration field is not declared by this package",
          details: ["field": fieldID]
        )
      }
      guard field.kind != .secret else {
        throw MikroKhorosError.runtime(
          "inventory.secret_requires_secret_command",
          "secret fields must be assigned through the secret command",
          details: ["field": fieldID]
        )
      }
      let value = try validatedInventoryValue(values[fieldID]!, for: field)
      next[fieldID] = value
      if isFork { overrides[fieldID] = value }
    }
    for fieldID in fields {
      guard let field = package.manifest.management.fields.first(where: { $0.id == fieldID }) else {
        throw MikroKhorosError.runtime(
          "inventory.field_unknown",
          "the configuration field is not declared by this package",
          details: ["field": fieldID]
        )
      }
      if field.kind == .secret {
        // The guided console represents “Use from General” as the existing
        // `--unset` field action.  On a fork that action must mean “resume
        // inheritance”, not “delete the secret”; the latter remains the
        // explicit clearSecret API and records a `.cleared` mask.  General
        // objects still require the dedicated secret command.
        guard isFork else {
          throw MikroKhorosError.runtime(
            "inventory.secret_requires_secret_command",
            "secret fields must be cleared through the secret command",
            details: ["field": fieldID]
          )
        }
        credentialHandles.removeValue(forKey: fieldID)
        credentialInheritance[fieldID] = .inherited
        continue
      }
      if isFork {
        overrides.removeValue(forKey: fieldID)
        let parentValue = parentEffectiveValue(for: current, fieldID: fieldID)
        if let parentValue {
          next[fieldID] = parentValue
        } else {
          next.removeValue(forKey: fieldID)
        }
      } else {
        next.removeValue(forKey: fieldID)
      }
    }
    try validateKnownConfiguration(next, manifest: package.manifest)
    try validateKnownConfiguration(overrides, manifest: package.manifest)
    let changedFieldIDs = Set(values.keys).union(fields)
    return try mutate(
      id,
      afterChange: {
        // A General edit is inherited by every active fork that has not
        // overridden the changed field. Persisting a bump on those forks is
        // what makes their deployment revision a real monotonic source
        // version; computing `max(parent, fork)` alone loses an edit whenever
        // local fork configuration has already advanced further.
        if !isFork {
          try self.bumpInheritedForkRevisions(
            from: current.id,
            changedFieldIDs: changedFieldIDs
          )
        }
      },
      change: { object in
        object.configuration = next
        object.configurationOverrides = isFork ? overrides : [:]
        object.credentialHandles = credentialHandles
        object.credentialInheritance = isFork ? credentialInheritance : [:]
        object.revision += 1
        object.updatedAt = Date()
      }
    )
  }

  /// Removes one local fork override and resumes following the current value
  /// from General.  This is intentionally distinct from an empty-string or
  /// blank input: an inherited field can still have a real empty value in the
  /// General object.
  @discardableResult
  public func useFromGeneral(id: String, fieldID: String) throws -> InventoryObjectRecord {
    let current = try resolve(id)
    guard current.isFork, let provenance = current.forkProvenance else {
      throw MikroKhorosError.runtime(
        "inventory.general_value_unavailable",
        "only a world fork can use a value from General"
      )
    }
    let package = try package(contentHash: current.packageHash)
    guard let field = package.manifest.management.fields.first(where: { $0.id == fieldID }) else {
      throw MikroKhorosError.runtime(
        "inventory.field_unknown",
        "the configuration field is not declared by this package",
        details: ["field": fieldID]
      )
    }
    guard
      let parent = document.objects.first(where: {
        $0.id == provenance.parentInventoryObjectID && !$0.deleted
      })
    else {
      throw MikroKhorosError.runtime(
        "inventory.fork_parent_not_found",
        "the General source for this fork no longer exists",
        details: ["parent": provenance.parentInventoryObjectID]
      )
    }
    if field.kind == .secret {
      return try mutate(id) { object in
        object.credentialHandles.removeValue(forKey: fieldID)
        object.credentialInheritance[fieldID] = .inherited
        object.revision += 1
        object.updatedAt = Date()
      }
    }
    let parentValues = effectiveConfiguration(of: parent)
    var next = effectiveConfiguration(of: current)
    var overrides = current.configurationOverrides
    overrides.removeValue(forKey: fieldID)
    if let value = parentValues[fieldID] {
      next[fieldID] = value
    } else {
      next.removeValue(forKey: fieldID)
    }
    try validateKnownConfiguration(next, manifest: package.manifest)
    return try mutate(id) { object in
      object.configuration = next
      object.configurationOverrides = overrides
      object.revision += 1
      object.updatedAt = Date()
    }
  }

  /// Batch form used by a settings screen that lets a user revert several
  /// fields in one save.  It performs one persistence mutation and therefore
  /// cannot leave a partially reverted fork if validation or saving fails.
  @discardableResult
  public func useFromGeneral(id: String, fieldIDs: Set<String>) throws
    -> InventoryObjectRecord
  {
    let current = try resolve(id)
    guard current.isFork, let provenance = current.forkProvenance else {
      throw MikroKhorosError.runtime(
        "inventory.general_value_unavailable",
        "only a world fork can use a value from General"
      )
    }
    let package = try package(contentHash: current.packageHash)
    guard
      let parent = document.objects.first(where: {
        $0.id == provenance.parentInventoryObjectID && !$0.deleted
      })
    else {
      throw MikroKhorosError.runtime(
        "inventory.fork_parent_not_found",
        "the General source for this fork no longer exists",
        details: ["parent": provenance.parentInventoryObjectID]
      )
    }
    let parentValues = effectiveConfiguration(of: parent)
    var next = effectiveConfiguration(of: current)
    var overrides = current.configurationOverrides
    var credentialInheritance = current.credentialInheritance
    var credentialHandles = current.credentialHandles
    for fieldID in fieldIDs.sorted() {
      guard let field = package.manifest.management.fields.first(where: { $0.id == fieldID }) else {
        throw MikroKhorosError.runtime(
          "inventory.field_unknown",
          "the configuration field is not declared by this package",
          details: ["field": fieldID]
        )
      }
      overrides.removeValue(forKey: fieldID)
      if field.kind == .secret {
        credentialHandles.removeValue(forKey: fieldID)
        credentialInheritance[fieldID] = .inherited
        continue
      }
      if let value = parentValues[fieldID] {
        next[fieldID] = value
      } else {
        next.removeValue(forKey: fieldID)
      }
    }
    try validateKnownConfiguration(next, manifest: package.manifest)
    return try mutate(id) { object in
      object.configuration = next
      object.configurationOverrides = overrides
      // Secret fields are resolved through `credentialInheritance` above;
      // the map is copied in one mutation so mixed config + secret changes
      // remain atomic.
      object.credentialHandles = credentialHandles
      object.credentialInheritance = credentialInheritance
      object.revision += 1
      object.updatedAt = Date()
    }
  }

  @discardableResult
  public func setSecret(id: String, fieldID: String, value: Data) throws
    -> InventoryObjectRecord
  {
    try requireWritable()
    let current = try resolve(id)
    let package = try package(contentHash: current.packageHash)
    guard let field = package.manifest.management.fields.first(where: { $0.id == fieldID }),
      field.kind == .secret
    else {
      throw MikroKhorosError.runtime(
        "inventory.secret_field_unknown",
        "the package does not declare this secret field",
        details: ["field": fieldID]
      )
    }
    guard let secretText = String(data: value, encoding: .utf8) else {
      throw MikroKhorosError.runtime(
        "inventory.secret_invalid",
        "secret fields require UTF-8 text"
      )
    }
    _ = try validatedManagementValue(.string(secretText), for: field)
    let handle = try credentialStore.put(value)
    do {
      return try mutate(
        id,
        afterChange: {
          if !current.isFork {
            try self.bumpInheritedForkRevisions(
              from: current.id,
              secretFieldIDs: [fieldID]
            )
          }
        },
        change: { object in
          object.credentialHandles[fieldID] = handle
          if object.isFork {
            // A local secret replaces any inherited value for this field. The
            // absent mode is deliberate: it records the local choice without
            // retaining a redundant inherited marker.
            object.credentialInheritance.removeValue(forKey: fieldID)
          }
          object.revision += 1
          object.updatedAt = Date()
        }
      )
    } catch {
      try? credentialStore.remove(handle: handle)
      throw error
    }
  }

  @discardableResult
  public func clearSecret(id: String, fieldID: String) throws -> InventoryObjectRecord {
    let current = try resolve(id)
    let package = try package(contentHash: current.packageHash)
    guard
      package.manifest.management.fields.contains(where: {
        $0.id == fieldID && $0.kind == .secret
      })
    else {
      throw MikroKhorosError.runtime(
        "inventory.secret_field_unknown",
        "the package does not declare this secret field",
        details: ["field": fieldID]
      )
    }
    return try mutate(
      id,
      afterChange: {
        if !current.isFork {
          try self.bumpInheritedForkRevisions(
            from: current.id,
            secretFieldIDs: [fieldID]
          )
        }
      },
      change: { object in
        object.credentialHandles.removeValue(forKey: fieldID)
        if object.isFork {
          // Keep a durable mask so a later General secret update cannot
          // unexpectedly reappear on this fork.
          object.credentialInheritance[fieldID] = .cleared
        }
        object.revision += 1
        object.updatedAt = Date()
      }
    )
  }

  @discardableResult
  public func grant(id: String, capabilities: Set<ObjectCapability>) throws
    -> InventoryObjectRecord
  {
    let current = try resolve(id)
    guard capabilities.isSubset(of: current.requestedCapabilities) else {
      let invalid = capabilities.subtracting(current.requestedCapabilities)
        .map(\.rawValue).sorted().joined(separator: ",")
      throw MikroKhorosError.runtime(
        "inventory.capability_not_requested",
        "the package did not request one or more capabilities",
        details: ["capabilities": invalid]
      )
    }
    return try mutate(id) { object in
      object.grantedCapabilities.formUnion(capabilities)
      object.revision += 1
      object.updatedAt = Date()
    }
  }

  @discardableResult
  public func revoke(id: String, capabilities: Set<ObjectCapability>) throws
    -> InventoryObjectRecord
  {
    _ = try resolve(id)
    return try mutate(id) { object in
      object.grantedCapabilities.subtract(capabilities)
      object.revision += 1
      object.updatedAt = Date()
    }
  }

  public func readiness(of record: InventoryObjectRecord) throws -> InventoryReadiness {
    let package = try package(contentHash: record.packageHash)
    let configuration = effectiveConfiguration(of: record)
    let missingConfiguration = package.manifest.management.fields.filter {
      $0.required && $0.kind != .secret && configuration[$0.id] == nil
    }.map(\.id)
    let missingCredentials = package.manifest.management.fields.filter {
      $0.required && $0.kind == .secret
        && (effectiveCredentialHandles(of: record)[$0.id]
          .map(credentialStore.contains(handle:)) != true)
    }.map(\.id)
    let missingCapabilities = record.requestedCapabilities
      .subtracting(record.grantedCapabilities).map { $0 }
    return InventoryReadiness(
      missingConfiguration: missingConfiguration,
      missingCredentials: missingCredentials,
      missingCapabilities: missingCapabilities
    )
  }

  public func requireReady(_ record: InventoryObjectRecord) throws {
    let status = try readiness(of: record)
    guard status.ready else {
      throw MikroKhorosError.runtime(
        "inventory.object_not_ready",
        "the Inventory object is not ready to create a world copy",
        details: [
          "configuration": status.missingConfiguration.joined(separator: ","),
          "credentials": status.missingCredentials.joined(separator: ","),
          "capabilities": status.missingCapabilities.map(\.rawValue).joined(separator: ","),
        ],
        suggestions: ["complete the missing fields, credentials, and capability grants"]
      )
    }
  }

  @discardableResult
  public func runAction(id: String, actionID: String, inputs: [String]) throws
    -> (InventoryObjectRecord, JSONValue)
  {
    let current = try resolve(id)
    let package = try package(contentHash: current.packageHash)
    guard let action = package.manifest.management.actions.first(where: { $0.id == actionID })
    else {
      throw MikroKhorosError.runtime(
        "inventory.action_unknown",
        "the package does not declare this management action",
        details: ["action": actionID]
      )
    }
    guard action.scope.acceptsInventory else {
      throw MikroKhorosError.runtime(
        "inventory.action_scope_denied",
        "this management action is available only on a concrete world object"
      )
    }
    guard inputs.count == action.parameters.count else {
      throw MikroKhorosError.runtime(
        "inventory.action_input_invalid",
        "the management action received the wrong number of inputs"
      )
    }
    for (index, parameter) in action.parameters.enumerated() {
      try Self.validateManagementInput(
        inputs[index],
        type: action.inputTypes[parameter] ?? .text,
        choices: action.inputChoices[parameter] ?? [],
        maximumCharacters: limits.maximumModelFieldCharacters,
        parameter: parameter
      )
    }
    let broker = ObjectCapabilityBroker(granted: current.grantedCapabilities)
    for capability in action.requiredCapabilities { try broker.require(capability) }
    if package.manifest.runtime == .nativeSwift {
      let adapter = try runtimeRegistry.adapter(for: package.manifest)
      guard action.scope.acceptsInventory else {
        throw MikroKhorosError.runtime(
          "inventory.action_scope_denied",
          "this management action is available only on a concrete world object"
        )
      }
      var updatedRecord = current
      updatedRecord.configuration = effectiveConfiguration(of: current)
      let output = try adapter.runInventoryAction(
        action,
        inputs: inputs,
        record: &updatedRecord,
        limits: limits
      )
      try Self.validateStructuredResult(
        output,
        contract: action.result,
        code: "inventory.action_result_invalid"
      )
      guard action.mutating else { return (current, output) }
      let updated = try mutate(id) { object in
        object.managementState = updatedRecord.managementState
        object.revision += 1
        object.updatedAt = Date()
      }
      return (updated, output)
    }
    var nextState = current.managementState
    let output = try Self.applyManagementAction(
      action.action,
      inputs: inputs,
      configuration: effectiveConfiguration(of: current),
      state: &nextState
    )
    try Self.validateStructuredResult(
      output,
      contract: action.result,
      code: "inventory.action_result_invalid"
    )
    guard action.mutating else { return (current, output) }
    let updated = try mutate(id) { object in
      object.managementState = nextState
      object.revision += 1
      object.updatedAt = Date()
    }
    return (updated, output)
  }

  public func renderView(id: String, viewID: String, worldObject: MikroObject? = nil) throws
    -> JSONValue
  {
    let object = try resolve(id)
    let package = try package(contentHash: object.packageHash)
    guard let view = package.manifest.management.views.first(where: { $0.id == viewID }) else {
      throw MikroKhorosError.runtime(
        "inventory.view_unknown",
        "the package does not declare this management view",
        details: ["view": viewID]
      )
    }
    guard view.scope.acceptsInventory else {
      throw MikroKhorosError.runtime(
        "inventory.view_scope_denied",
        "this management view is available only on a concrete world object"
      )
    }
    guard worldObject == nil || view.worldObjectScope else {
      throw MikroKhorosError.runtime(
        "inventory.view_object_scope_denied",
        "this management view does not accept a world-object scope"
      )
    }
    if package.manifest.runtime == .nativeSwift {
      guard worldObject == nil else {
        throw MikroKhorosError.runtime(
          "inventory.view_object_scope_denied",
          "use the concrete world-object view interface for this runtime"
        )
      }
      var resolvedObject = object
      resolvedObject.configuration = effectiveConfiguration(of: object)
      let output = try runtimeRegistry.adapter(for: package.manifest).renderInventoryView(
        view,
        record: resolvedObject,
        limits: limits
      )
      try Self.validateStructuredResult(
        output,
        contract: view.result,
        code: "inventory.view_result_invalid"
      )
      return output
    }
    let output: JSONValue
    switch view.source {
    case "configuration":
      output = .object(redactedConfiguration(of: object, manifest: package.manifest))
    case "state":
      if let declarative = worldObject as? DeclarativeObject {
        guard declarative.lineage?.inventoryObjectID == object.id else {
          throw MikroKhorosError.runtime(
            "inventory.view_object_mismatch",
            "the selected world object does not descend from this Inventory object"
          )
        }
        output = .object(declarative.privateState)
      } else {
        output = .object(object.managementState)
      }
    default:
      let status = try readiness(of: object)
      output = .object([
        "inventory_object_id": .string(object.id),
        "name": .string(object.name),
        "revision": .number(Double(object.revision)),
        "ready": .bool(status.ready),
      ])
    }
    try Self.validateStructuredResult(
      output,
      contract: view.result,
      code: "inventory.view_result_invalid"
    )
    return output
  }

  public func redactedConfiguration(
    of object: InventoryObjectRecord,
    manifest: ObjectPackageManifest? = nil
  ) -> [String: JSONValue] {
    var result = effectiveConfiguration(of: object)
    let fields =
      manifest?.management.fields
      ?? (try? package(contentHash: object.packageHash).manifest.management.fields) ?? []
    let credentials = effectiveCredentialHandles(of: object)
    for field in fields where field.kind == .secret {
      result[field.id] = .object([
        "present": .bool(
          credentials[field.id].map(credentialStore.contains(handle:)) == true)
      ])
    }
    return result
  }

  public func delete(id: String) throws -> InventoryObjectRecord {
    _ = try resolve(id)
    return try mutate(id) { object in
      object.deleted = true
      object.credentialHandles = [:]
      object.credentialInheritance = [:]
      object.revision += 1
      object.updatedAt = Date()
    }
  }

  public func setRuntimeReferences(
    owner: String,
    credentialHandles: Set<String>,
    packageHashes: Set<String>
  ) {
    transientReferences[owner] = WorldArtifactReferences(
      credentialHandles: credentialHandles,
      packageHashes: packageHashes
    )
  }

  /// Releases the transient reference set owned by a WorldRuntime.  These
  /// references are intentionally not part of the persisted Inventory
  /// document; retaining an owner after a short-lived preview would otherwise
  /// keep package content and credential versions alive indefinitely.
  public func removeRuntimeReferences(owner: String) {
    transientReferences.removeValue(forKey: owner)
  }

  public func synchronizeWorldReferences(
    worldID: String,
    credentialHandles: Set<String>,
    packageHashes: Set<String>,
    persist: Bool = true
  ) throws {
    guard InventoryIdentity.isValid(worldID) else {
      throw MikroKhorosError.persistence("Inventory received an invalid world reference")
    }
    let previous = document.worldReferences[worldID]
    document.worldReferences[worldID] = WorldArtifactReferences(
      credentialHandles: credentialHandles,
      packageHashes: packageHashes
    )
    do {
      if persist {
        try save()
      } else {
        try validateDocument()
      }
    } catch {
      document.worldReferences[worldID] = previous
      throw error
    }
  }

  public func worldReferences(for worldID: String) -> WorldArtifactReferences {
    document.worldReferences[worldID] ?? .empty
  }

  public func removeWorldReferences(for worldID: String) {
    document.worldReferences.removeValue(forKey: worldID)
  }

  public func validateStorage() throws {
    try validateDocument()
    for package in document.packages {
      let url = packageDirectory.appendingPathComponent("\(package.contentHash).json")
      guard FileManager.default.fileExists(atPath: url.path) else {
        throw MikroKhorosError.persistence("retained object package content is missing")
      }
      let values = try url.resourceValues(forKeys: [.fileSizeKey])
      guard values.fileSize.map({ $0 <= limits.maximumPackageBytes }) != false else {
        throw MikroKhorosError.persistence("retained object package exceeds the configured limit")
      }
      let data = try Data(contentsOf: url, options: [.mappedIfSafe])
      guard SHA256Digest.hex(data) == package.contentHash,
        try JSONDecoder().decode(ObjectPackageManifest.self, from: data) == package.manifest
      else {
        throw MikroKhorosError.persistence("retained object package content failed validation")
      }
    }
    for object in document.objects {
      for handle in object.credentialHandles.values where !credentialStore.contains(handle: handle)
      {
        throw MikroKhorosError.persistence("Inventory references an unavailable credential version")
      }
    }
    for references in document.worldReferences.values {
      guard references.credentialHandles.allSatisfy(credentialStore.contains(handle:)) else {
        throw MikroKhorosError.persistence(
          "a world references an unavailable credential version"
        )
      }
      guard
        references.packageHashes.allSatisfy({ hash in
          document.packages.contains(where: { $0.contentHash == hash })
        })
      else {
        throw MikroKhorosError.persistence("a world references unavailable package content")
      }
    }
    for references in document.worldReferences.values {
      guard references.credentialHandles.allSatisfy(InventoryIdentity.isValid),
        references.packageHashes.allSatisfy({ hash in
          hash.count == 64 && hash.allSatisfy(\.isHexDigit)
        })
      else {
        throw MikroKhorosError.persistence("Inventory contains invalid world references")
      }
    }
  }

  public func save(garbageCollectCredentials: Bool = true) throws {
    try saveDocument()
    needsPersistenceMigration = false
    guard garbageCollectCredentials else { return }
    garbageCollectUnreferencedCredentials()
  }

  /// Persists a decoded legacy Inventory document as the current schema.
  ///
  /// This method is intentionally explicit rather than being called from
  /// `init` or read projections. The caller must already hold the
  /// `ProductStateLock` for the Inventory's containing product root. A
  /// recoverable one-file transaction protects the write and reloads the
  /// legacy document if the migration fails.
  @discardableResult
  public func persistPendingSchemaMigration(whileHolding lock: ProductStateLock) throws -> Bool {
    guard needsPersistenceMigration else { return false }
    let root = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
    try lock.validate(protecting: root)

    let transaction = try ProductStateTransaction.begin(targets: [url], root: root)
    do {
      try save(garbageCollectCredentials: false)
      try transaction.commit()
      return true
    } catch let operationError {
      do {
        try transaction.rollback()
        try reloadFromDisk()
      } catch {
        throw MikroKhorosError.runtime(
          "inventory.schema_migration_recovery_required",
          "the legacy Inventory schema migration could not restore the original document",
          details: [
            "path": url.path,
            "operation_error": String(describing: operationError),
            "recovery_error": String(describing: error),
          ],
          suggestions: [
            "run `khoros doctor` after restoring access to the product files"
          ]
        )
      }
      throw operationError
    }
  }

  public func garbageCollectUnreferencedCredentials() {
    guard !isReadOnlySnapshot else { return }
    let retainedCredentials = Set(
      document.objects.filter { !$0.deleted }.flatMap {
        $0.credentialHandles.values
      }
    )
    .union(document.worldReferences.values.flatMap(\.credentialHandles))
    .union(transientReferences.values.flatMap(\.credentialHandles))
    try? credentialStore.garbageCollect(retaining: retainedCredentials)
  }

  package func requireWritable() throws {
    guard !isReadOnlySnapshot else {
      throw MikroKhorosError.runtime(
        "product.read_only_snapshot", "a read-only Inventory snapshot cannot be persisted")
    }
  }

  private func saveDocument() throws {
    try requireWritable()
    try validateDocument()
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    let data = try encoder.encode(document)
    guard data.count <= limits.maximumInventoryBytes else {
      throw MikroKhorosError.runtime(
        "inventory.store_too_large",
        "the Inventory document exceeds the configured byte limit",
        details: ["limit": String(limits.maximumInventoryBytes)]
      )
    }
    try AtomicFileStore.write(data, to: url, lockURL: url.appendingPathExtension("lock"))
  }

  private func makeInventoryObject(
    package: InstalledObjectPackage,
    name: String,
    id: String? = nil,
    date: Date = Date()
  ) throws -> InventoryObjectRecord {
    try Self.validateInventoryName(name)
    var defaults: [String: JSONValue] = [:]
    for field in package.manifest.management.fields where field.kind != .secret {
      if let value = field.defaultValue { defaults[field.id] = value }
    }
    let managementState: [String: JSONValue]
    if package.manifest.runtime == .nativeSwift {
      managementState = try runtimeRegistry.adapter(for: package.manifest)
        .makeDefaultManagementState(manifest: package.manifest)
    } else {
      managementState = package.manifest.object.state
    }
    return InventoryObjectRecord(
      id: id ?? InventoryIdentity.make(),
      name: name,
      packageID: package.manifest.id,
      packageVersion: package.manifest.version,
      packageHash: package.contentHash,
      configuration: defaults,
      requestedCapabilities: package.manifest.requestedCapabilities,
      managementState: managementState,
      createdAt: date,
      updatedAt: date
    )
  }

  private func effectiveConfiguration(
    of object: InventoryObjectRecord,
    visited: Set<String>
  ) -> [String: JSONValue] {
    guard object.isFork,
      let provenance = object.forkProvenance,
      object.worldBinding != nil,
      !visited.contains(object.id),
      let parent = document.objects.first(where: {
        $0.id == provenance.parentInventoryObjectID && !$0.deleted
      })
    else {
      return object.configuration
    }

    var result = effectiveConfiguration(of: parent, visited: visited.union([object.id]))
    for (fieldID, value) in object.configurationOverrides {
      result[fieldID] = value
    }
    return result
  }

  private func effectiveCredentialHandles(
    of object: InventoryObjectRecord,
    visited: Set<String>
  ) -> [String: String] {
    guard object.isFork,
      let provenance = object.forkProvenance,
      object.worldBinding != nil,
      !visited.contains(object.id),
      !object.credentialInheritance.isEmpty,
      let parent = document.objects.first(where: {
        $0.id == provenance.parentInventoryObjectID && !$0.deleted
      })
    else {
      return object.credentialHandles
    }

    let parentHandles = effectiveCredentialHandles(
      of: parent,
      visited: visited.union([object.id])
    )
    var result: [String: String] = [:]
    for (fieldID, mode) in object.credentialInheritance {
      switch mode {
      case .inherited:
        if let handle = parentHandles[fieldID] {
          result[fieldID] = handle
        }
      case .cleared:
        result.removeValue(forKey: fieldID)
      }
    }
    // A local value always wins over the inherited parent value. Local
    // handles are copied last so an explicit fork value cannot be hidden by
    // a stale parent or mode entry.
    for (fieldID, handle) in object.credentialHandles {
      result[fieldID] = handle
    }
    return result
  }

  private func effectiveRevision(
    of object: InventoryObjectRecord,
    visited: Set<String>
  ) -> Int {
    guard object.revision > 0 else { return object.revision }
    guard object.isFork,
      let provenance = object.forkProvenance,
      object.worldBinding != nil,
      !visited.contains(object.id),
      let parent = document.objects.first(where: {
        $0.id == provenance.parentInventoryObjectID && !$0.deleted
      })
    else {
      return object.revision
    }
    let parentRevision = effectiveRevision(of: parent, visited: visited.union([object.id]))
    // New forks persist a revision bump whenever an inherited field changes
    // on their General source, so their own revision is the canonical
    // effective version. Keep the parent maximum only as a deterministic
    // compatibility fallback for old documents written before propagation.
    return max(object.revision, parentRevision)
  }

  private func bumpInheritedForkRevisions(
    from parentID: String,
    changedFieldIDs: Set<String>
  ) throws {
    guard !changedFieldIDs.isEmpty else { return }
    for index in document.objects.indices {
      let fork = document.objects[index]
      guard !fork.deleted,
        fork.isFork,
        fork.forkProvenance?.parentInventoryObjectID == parentID,
        changedFieldIDs.contains(where: { fork.configurationOverrides[$0] == nil })
      else { continue }
      guard fork.revision < Int.max else {
        throw MikroKhorosError.runtime(
          "inventory.revision_exhausted",
          "the Inventory source revision cannot be increased further",
          details: ["object": fork.id]
        )
      }
      document.objects[index].revision += 1
      document.objects[index].updatedAt = Date()
    }
  }

  private func bumpInheritedForkRevisions(
    from parentID: String,
    secretFieldIDs: Set<String>
  ) throws {
    guard !secretFieldIDs.isEmpty else { return }
    for index in document.objects.indices {
      let fork = document.objects[index]
      guard !fork.deleted,
        fork.isFork,
        fork.forkProvenance?.parentInventoryObjectID == parentID,
        secretFieldIDs.contains(where: {
          fork.credentialInheritance[$0] == .inherited
        })
      else { continue }
      guard fork.revision < Int.max else {
        throw MikroKhorosError.runtime(
          "inventory.revision_exhausted",
          "the Inventory source revision cannot be increased further",
          details: ["object": fork.id]
        )
      }
      document.objects[index].revision += 1
      document.objects[index].updatedAt = Date()
    }
  }

  private func parentEffectiveValue(
    for object: InventoryObjectRecord,
    fieldID: String
  ) -> JSONValue? {
    guard let parentID = object.forkProvenance?.parentInventoryObjectID,
      let parent = document.objects.first(where: { $0.id == parentID && !$0.deleted })
    else { return nil }
    return effectiveConfiguration(of: parent)[fieldID]
  }

  private func validate(scope: InventoryObjectScope) throws {
    if case .world(let worldID) = scope {
      guard InventoryIdentity.isValid(worldID) else {
        throw MikroKhorosError.runtime(
          "world.id_invalid",
          "the selected world identity is invalid"
        )
      }
    }
  }

  private func validateKnownConfiguration(
    _ configuration: [String: JSONValue],
    manifest: ObjectPackageManifest
  ) throws {
    for (key, value) in configuration {
      guard let field = manifest.management.fields.first(where: { $0.id == key }),
        field.kind != .secret
      else {
        throw MikroKhorosError.runtime(
          "inventory.field_unknown",
          "the configuration contains an undeclared field",
          details: ["field": key]
        )
      }
      _ = try validatedInventoryValue(value, for: field)
    }
  }

  private func validatedInventoryValue(_ value: JSONValue, for field: ManagementField) throws
    -> JSONValue
  {
    let validated = try validatedManagementValue(value, for: field)
    switch field.kind {
    case .url:
      guard let raw = validated.stringValue, let url = URL(string: raw),
        let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme)
      else {
        throw MikroKhorosError.runtime(
          "inventory.configuration_invalid",
          "the field requires an HTTP or HTTPS URL",
          details: ["field": field.id]
        )
      }
    case .path:
      guard let raw = validated.stringValue, !raw.isEmpty, !raw.contains("\0") else {
        throw MikroKhorosError.runtime(
          "inventory.configuration_invalid",
          "the field requires a valid filesystem path",
          details: ["field": field.id]
        )
      }
    default: break
    }
    return validated
  }

  private func mutate(
    _ id: String,
    afterChange: (() throws -> Void)? = nil,
    change: (inout InventoryObjectRecord) throws -> Void
  ) throws -> InventoryObjectRecord {
    guard let index = document.objects.firstIndex(where: { $0.id == id && !$0.deleted }) else {
      throw MikroKhorosError.runtime(
        "inventory.object_not_found",
        "the Inventory object does not exist"
      )
    }
    let prior = document
    do {
      try change(&document.objects[index])
      try afterChange?()
      try save()
      return document.objects[index]
    } catch {
      document = prior
      throw error
    }
  }

  private func mutateWithoutSaving(
    _ id: String,
    change: (inout InventoryObjectRecord) throws -> Void
  ) throws -> InventoryObjectRecord {
    guard let index = document.objects.firstIndex(where: { $0.id == id && !$0.deleted }) else {
      throw MikroKhorosError.runtime(
        "inventory.object_not_found",
        "the Inventory object does not exist"
      )
    }
    let prior = document
    do {
      try change(&document.objects[index])
      try validateDocument()
      return document.objects[index]
    } catch {
      document = prior
      throw error
    }
  }

  private func mutateFolder(
    _ id: String,
    change: (inout InventoryFolderRecord) throws -> Void
  ) throws -> InventoryFolderRecord {
    guard let index = document.folders.firstIndex(where: { $0.id == id }) else {
      throw MikroKhorosError.runtime(
        "inventory.folder_not_found",
        "the Inventory folder does not exist"
      )
    }
    let prior = document.folders[index]
    do {
      try change(&document.folders[index])
      try save()
      return document.folders[index]
    } catch {
      document.folders[index] = prior
      throw error
    }
  }

  private func rootFolder() throws -> InventoryFolderRecord {
    guard
      let root = document.folders.first(where: { $0.id == InventoryFolderIdentity.rootID })
    else {
      throw MikroKhorosError.persistence("Inventory root folder is missing")
    }
    return root
  }

  private func descendantFolderIDs(of folderID: String) -> Set<String> {
    var result: Set<String> = []
    var frontier = [folderID]
    while let parentID = frontier.popLast() {
      let children = document.folders.filter { $0.parentID == parentID }.map(\.id)
      for child in children where result.insert(child).inserted { frontier.append(child) }
    }
    return result
  }

  private static func inventoryPathComponents(_ path: String) throws -> [String] {
    let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
    var components = trimmed.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    if components.first == "Inventory" { components.removeFirst() }
    guard !components.isEmpty else { return [] }
    for component in components { try validateFolderName(component) }
    return components
  }

  private static func validateFolderName(_ name: String) throws {
    guard !name.isEmpty, name.count <= 128,
      !name.contains(where: { $0.isNewline || $0 == "/" || $0 == "\\" }),
      name != ".", name != ".."
    else {
      throw MikroKhorosError.runtime(
        "inventory.folder_name_invalid",
        "Inventory folder names must be a single path segment of at most 128 characters"
      )
    }
  }

  private static func validateInventoryName(_ name: String) throws {
    guard !name.isEmpty, name.count <= 128, !name.contains(where: \.isNewline) else {
      throw MikroKhorosError.runtime(
        "inventory.name_invalid",
        "Inventory object names must be a non-empty single line of at most 128 characters"
      )
    }
  }

  private func validateDocument() throws {
    guard document.schemaVersion == InventoryDocument.currentSchemaVersion else {
      throw MikroKhorosError.persistence("unsupported Inventory schema version")
    }
    try InventoryDocument.validateWorldReferenceIdentities(document.worldReferences)
    let packageKeys = document.packages.map { "\($0.manifest.id)@\($0.manifest.version)" }
    guard Set(packageKeys).count == packageKeys.count else {
      throw MikroKhorosError.persistence("Inventory contains duplicate package versions")
    }
    do {
      for package in document.packages {
        try runtimeRegistry.validate(package.manifest)
        try PublishedFacility.validateBinding(package.manifest, hash: package.contentHash)
      }
    } catch {
      throw MikroKhorosError.persistence("Inventory contains a package with no trusted runtime")
    }
    let objectIDs = document.objects.map(\.id)
    guard Set(objectIDs).count == objectIDs.count else {
      throw MikroKhorosError.persistence("Inventory contains duplicate object identities")
    }
    guard document.folders.count <= limits.maximumInventoryFolders else {
      throw MikroKhorosError.persistence("Inventory contains too many folders")
    }
    let folderIDs = document.folders.map(\.id)
    guard Set(folderIDs).count == folderIDs.count,
      let root = document.folders.first(where: { $0.id == InventoryFolderIdentity.rootID }),
      root.parentID == nil,
      document.folders.filter({ $0.parentID == nil }).count == 1
    else {
      throw MikroKhorosError.persistence("Inventory contains an invalid root folder")
    }
    for folder in document.folders where folder.id != InventoryFolderIdentity.rootID {
      guard InventoryIdentity.isValid(folder.id), let parentID = folder.parentID,
        document.folders.contains(where: { $0.id == parentID })
      else {
        throw MikroKhorosError.persistence("Inventory contains invalid folder lineage")
      }
      do { try Self.validateFolderName(folder.name) } catch {
        throw MikroKhorosError.persistence("Inventory contains an invalid folder name")
      }
      var visited = Set([folder.id])
      var ancestorID: String? = parentID
      while let id = ancestorID {
        guard visited.insert(id).inserted,
          let ancestor = document.folders.first(where: { $0.id == id })
        else {
          throw MikroKhorosError.persistence("Inventory contains a folder cycle")
        }
        ancestorID = ancestor.parentID
      }
    }
    let siblingKeys = document.folders.compactMap { folder -> String? in
      guard let parentID = folder.parentID else { return nil }
      return "\(parentID)\u{0}\(folder.name)"
    }
    guard Set(siblingKeys).count == siblingKeys.count else {
      throw MikroKhorosError.persistence("Inventory contains duplicate sibling folder names")
    }
    for object in document.objects {
      guard InventoryIdentity.isValid(object.id), object.revision > 0,
        !object.name.isEmpty, object.name.count <= 128,
        !object.name.contains(where: \.isNewline),
        document.folders.contains(where: { $0.id == object.folderID }),
        let package = document.packages.first(where: { $0.contentHash == object.packageHash }),
        package.manifest.id == object.packageID,
        package.manifest.version == object.packageVersion,
        object.grantedCapabilities.isSubset(of: object.requestedCapabilities),
        object.requestedCapabilities == package.manifest.requestedCapabilities
      else {
        throw MikroKhorosError.persistence("Inventory contains invalid package lineage")
      }
      guard object.scopeMoveHistory.count <= 10_000 else {
        throw MikroKhorosError.persistence("Inventory contains too many scope-move audits")
      }
      var auditIDs = Set<String>()
      var previousAudit: InventoryScopeMoveAudit?
      for audit in object.scopeMoveHistory {
        guard InventoryIdentity.isValid(audit.id),
          auditIDs.insert(audit.id).inserted,
          audit.sourceRevision > 0,
          audit.sourceRevision <= object.revision,
          audit.from != audit.to,
          audit.packageID == object.packageID,
          audit.packageVersion == object.packageVersion,
          audit.packageHash == object.packageHash
        else {
          throw MikroKhorosError.persistence(
            "Inventory contains an invalid scope-move audit"
          )
        }
        try validate(scope: audit.from)
        try validate(scope: audit.to)
        if let previousAudit {
          guard previousAudit.to == audit.from else {
            throw MikroKhorosError.persistence(
              "Inventory scope-move audits are not a continuous lineage"
            )
          }
        }
        if let parentID = audit.forkParentInventoryObjectID {
          guard InventoryIdentity.isValid(parentID),
            let parentRevision = audit.forkParentRevision,
            parentRevision > 0
          else {
            throw MikroKhorosError.persistence(
              "Inventory scope-move audit has invalid fork provenance"
            )
          }
        } else {
          guard audit.forkParentRevision == nil else {
            throw MikroKhorosError.persistence(
              "Inventory scope-move audit has a parent revision without a parent"
            )
          }
        }
        previousAudit = audit
      }
      if let previousAudit {
        guard previousAudit.to == object.scope else {
          throw MikroKhorosError.persistence(
            "Inventory scope-move audit does not end at the object's current scope"
          )
        }
      }
      if let provenance = object.forkProvenance {
        guard InventoryIdentity.isValid(provenance.parentInventoryObjectID),
          provenance.parentRevision > 0,
          object.worldBinding != nil
        else {
          throw MikroKhorosError.persistence("Inventory contains invalid fork provenance")
        }
        if let parent = document.objects.first(where: {
          $0.id == provenance.parentInventoryObjectID
        }) {
          // Deleted forks retain immutable provenance for audit/replay even
          // after their General parent is moved into a world.  Active forks
          // still require a General parent; only the tombstone is allowed to
          // outlive that parent scope.
          guard object.deleted || (parent.forkProvenance == nil && parent.worldBinding == nil)
          else {
            throw MikroKhorosError.persistence(
              "Inventory fork provenance must point to a General object"
            )
          }
        }
      } else {
        guard object.configurationOverrides.isEmpty else {
          throw MikroKhorosError.persistence(
            "Inventory non-fork objects cannot contain configuration overrides"
          )
        }
      }
      if let binding = object.worldBinding {
        guard InventoryIdentity.isValid(binding.worldID) else {
          throw MikroKhorosError.persistence("Inventory contains an invalid world binding")
        }
      }
      if let source = object.templateSource {
        guard !source.templateID.isEmpty, source.templateID.count <= 128,
          !source.templateVersion.isEmpty, source.templateVersion.count <= 64,
          !source.componentKey.isEmpty, source.componentKey.count <= 128,
          !source.templateID.contains(where: { $0.isWhitespace || $0.isNewline }),
          !source.componentKey.contains(where: { $0.isWhitespace || $0.isNewline })
        else {
          throw MikroKhorosError.persistence(
            "Inventory contains invalid template-source provenance"
          )
        }
      }
      try validateKnownConfiguration(object.configuration, manifest: package.manifest)
      try validateKnownConfiguration(object.configurationOverrides, manifest: package.manifest)
      let secretFields = Set(
        package.manifest.management.fields.filter { $0.kind == .secret }.map(\.id))
      guard Set(object.credentialHandles.keys).isSubset(of: secretFields),
        object.isFork || object.credentialInheritance.isEmpty,
        object.credentialInheritance.keys.allSatisfy(secretFields.contains),
        Set(object.credentialHandles.keys).isDisjoint(
          with: Set(object.credentialInheritance.keys)
        ),
        object.credentialHandles.values.allSatisfy(InventoryIdentity.isValid)
      else {
        throw MikroKhorosError.persistence("Inventory contains invalid credential handles")
      }
    }
    let activeTemplateKeys = document.objects.compactMap { object -> String? in
      guard !object.deleted, let source = object.templateSource else { return nil }
      return "\(source.templateID)\u{0}\(source.templateVersion)\u{0}\(source.componentKey)"
    }
    guard Set(activeTemplateKeys).count == activeTemplateKeys.count else {
      throw MikroKhorosError.persistence(
        "Inventory contains duplicate canonical template sources"
      )
    }
  }

  private struct InventorySchemaMarker: Decodable {
    let schemaVersion: Int
  }

  private static func loadDocument(
    from url: URL,
    maximumBytes: Int
  ) throws -> (document: InventoryDocument, sourceSchemaVersion: Int) {
    guard FileManager.default.fileExists(atPath: url.path) else {
      return (InventoryDocument(), InventoryDocument.currentSchemaVersion)
    }
    do {
      let values = try url.resourceValues(forKeys: [.fileSizeKey])
      if let size = values.fileSize, size > maximumBytes {
        throw MikroKhorosError.runtime(
          "inventory.store_too_large",
          "the Inventory document exceeds the configured byte limit",
          details: ["limit": String(maximumBytes)]
        )
      }
      let decoder = JSONDecoder()
      decoder.dateDecodingStrategy = .iso8601
      let data = try Data(contentsOf: url, options: [.mappedIfSafe])
      let marker = try JSONDecoder().decode(InventorySchemaMarker.self, from: data)
      let document = try decoder.decode(
        InventoryDocument.self,
        from: data
      )
      return (document, marker.schemaVersion)
    } catch let error as MikroKhorosError {
      throw error
    } catch {
      throw MikroKhorosError.persistence("could not read the Inventory document")
    }
  }

  private static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
    let left = try! ObjectPackageSemanticVersion(lhs)
    let right = try! ObjectPackageSemanticVersion(rhs)
    if left < right { return .orderedAscending }
    if right < left { return .orderedDescending }
    return .orderedSame
  }

  private static func applyManagementAction(
    _ action: DeclarativeAction,
    inputs: [String],
    configuration: [String: JSONValue],
    state: inout [String: JSONValue]
  ) throws -> JSONValue {
    switch action.kind {
    case .return:
      return action.value ?? .null
    case .get:
      return state[action.key!] ?? configuration[action.key!] ?? .null
    case .set:
      let value = DeclarativeObject.coerce(inputs[action.argument ?? 0])
      state[action.key!] = value
      return value
    case .append:
      var values = state[action.key!]?.arrayValue ?? []
      values.append(DeclarativeObject.coerce(inputs[action.argument ?? 0]))
      state[action.key!] = .array(values)
      return .number(Double(values.count))
    case .increment:
      let current = state[action.key!]?.numberValue ?? 0
      let amount: Double
      if let index = action.argument {
        guard let parsed = Double(inputs[index]), parsed.isFinite else {
          throw MikroKhorosError.runtime(
            "inventory.action_input_invalid",
            "the management action requires a finite number"
          )
        }
        amount = parsed
      } else {
        amount = action.amount ?? 1
      }
      guard (current + amount).isFinite else {
        throw MikroKhorosError.runtime(
          "inventory.action_result_invalid",
          "the management action produced a non-finite number"
        )
      }
      state[action.key!] = .number(current + amount)
      return state[action.key!]!
    case .toggle:
      let value = !(state[action.key!]?.boolValue ?? false)
      state[action.key!] = .bool(value)
      return .bool(value)
    case .notification, .report:
      throw MikroKhorosError.runtime(
        "inventory.action_invalid",
        "Inventory management actions cannot emit world-object notifications"
      )
    }
  }

  private static func validateManagementInput(
    _ raw: String,
    type: ManagementFieldKind,
    choices: [String],
    maximumCharacters: Int,
    parameter: String
  ) throws {
    guard raw.count <= maximumCharacters else {
      throw MikroKhorosError.runtime(
        "inventory.action_input_invalid",
        "the management action input exceeds the configured field limit",
        details: ["input": parameter, "limit": String(maximumCharacters)]
      )
    }
    let valid: Bool
    switch type {
    case .text:
      valid = true
    case .url:
      valid =
        URL(string: raw).flatMap(\.scheme).map {
          ["http", "https"].contains($0.lowercased())
        } == true
    case .path:
      valid = !raw.isEmpty && !raw.contains("\0")
    case .choice:
      valid = choices.contains(raw)
    case .secret:
      valid = false
    case .integer:
      valid = Int(raw) != nil
    case .decimal:
      valid = Double(raw).map(\.isFinite) == true
    case .boolean:
      valid = ["true", "false", "1", "0", "yes", "no"].contains(raw.lowercased())
    }
    guard valid else {
      throw MikroKhorosError.runtime(
        "inventory.action_input_invalid",
        "the management action input does not match its declared type",
        details: ["input": parameter, "type": type.rawValue]
      )
    }
  }

  private static func validateStructuredResult(
    _ output: JSONValue,
    contract: [String: ManagementFieldKind],
    code: String
  ) throws {
    guard !contract.isEmpty else { return }
    guard case .object(let values) = output,
      Set(values.keys) == Set(contract.keys),
      contract.allSatisfy({ key, kind in
        guard let value = values[key] else { return false }
        switch (kind, value) {
        case (.integer, .number(let number)):
          return number.isFinite && number.rounded() == number
        case (.decimal, .number(let number)):
          return number.isFinite
        case (.boolean, .bool):
          return true
        case (.text, .string), (.choice, .string), (.url, .string), (.path, .string):
          return true
        default:
          return false
        }
      })
    else {
      throw MikroKhorosError.runtime(
        code, "the structured result does not match its declared contract")
    }
  }
}

enum BoundedPackageFile {
  static func read(_ url: URL, maximumBytes: Int) throws -> Data {
    guard maximumBytes > 0 else {
      throw MikroKhorosError.configuration("maximum-object-source-bytes must be positive")
    }
    let handle: FileHandle
    do {
      handle = try FileHandle(forReadingFrom: url)
    } catch {
      throw MikroKhorosError.runtime(
        "object_package.read_failed",
        "the local object source could not be opened"
      )
    }
    defer { try? handle.close() }
    var data = Data()
    data.reserveCapacity(min(maximumBytes, 64 * 1_024))
    do {
      while true {
        let remaining = maximumBytes - data.count
        let requestCount =
          remaining == Int.max ? 64 * 1_024 : min(64 * 1_024, remaining + 1)
        guard let chunk = try handle.read(upToCount: requestCount), !chunk.isEmpty else {
          return data
        }
        guard chunk.count <= remaining else {
          throw MikroKhorosError.runtime(
            "object_package.too_large",
            "the object package exceeds the configured byte limit",
            details: ["limit": String(maximumBytes)]
          )
        }
        data.append(chunk)
      }
    } catch let error as MikroKhorosError {
      throw error
    } catch {
      throw MikroKhorosError.runtime(
        "object_package.read_failed",
        "the local object package could not be read"
      )
    }
  }
}

/// Origin-specific constraints for acquiring an object package.
///
/// Browser requests stay inside the mikrokhoros Web boundary: a built-in
/// catalog name is resolved locally, while each remote request in the redirect
/// chain must remain an HTTPS URL with a host and no embedded credentials.
/// Command-line requests preserve the documented loopback HTTP development
/// exception.
public enum ObjectPackageAcquisitionPolicy: Equatable, Sendable {
  case commandLine
  case browser

  /// Validates the source form before Inventory can interpret it as a local
  /// file path, built-in catalog name, or remote URL.
  public func validate(source: String) throws {
    guard self == .browser else { return }
    if source.hasPrefix("builtin:") {
      let catalogName = String(source.dropFirst("builtin:".count))
      guard !catalogName.isEmpty,
        (try? FirstPartyPackageCatalog.manifest(named: catalogName)) != nil
      else { throw rejectedSourceError }
      return
    }
    guard let url = URL(string: source) else { throw rejectedSourceError }
    try validate(url)
  }

  func validate(_ url: URL) throws {
    switch self {
    case .browser:
      guard
        url.scheme?.lowercased() == "https",
        url.host?.isEmpty == false,
        url.user == nil,
        url.password == nil
      else { throw rejectedURL }
    case .commandLine:
      let scheme = url.scheme?.lowercased()
      if scheme == "https" { return }
      if scheme == "http", let host = url.host?.lowercased(),
        host == "localhost" || host == "127.0.0.1" || host == "::1"
      {
        return
      }
      throw MikroKhorosError.runtime(
        "object_package.url_rejected",
        "remote packages require HTTPS; plaintext HTTP is limited to loopback development",
        suggestions: ["use an HTTPS URL or a loopback development server"]
      )
    }
  }

  private var rejectedSourceError: MikroKhorosError {
    MikroKhorosError.runtime(
      "object_package.url_rejected",
      "browser package installation requires an available built-in package or an HTTPS URL",
      suggestions: ["use builtin:paper or an HTTPS URL without embedded credentials"]
    )
  }

  private var rejectedURL: MikroKhorosError {
    MikroKhorosError.runtime(
      "object_package.url_rejected",
      "browser package downloads require HTTPS URLs with a host and no embedded credentials",
      suggestions: ["use an HTTPS URL without a username or password"]
    )
  }
}

/// Typed acquisition context propagated by the browser command gateway.
/// Inventory defaults to command-line behavior outside that gateway.
public enum ObjectPackageAcquisitionContext {
  @TaskLocal public static var policy: ObjectPackageAcquisitionPolicy = .commandLine
}

public enum ObjectPackageDownloader {
  public static func download(
    _ url: URL,
    maximumBytes: Int,
    acquisitionPolicy: ObjectPackageAcquisitionPolicy = .commandLine
  ) async throws -> Data {
    let configuration = URLSessionConfiguration.ephemeral
    return try await download(
      url,
      maximumBytes: maximumBytes,
      acquisitionPolicy: acquisitionPolicy,
      sessionConfiguration: configuration
    )
  }

  static func download(
    _ url: URL,
    maximumBytes: Int,
    acquisitionPolicy: ObjectPackageAcquisitionPolicy,
    sessionConfiguration: URLSessionConfiguration
  ) async throws -> Data {
    guard maximumBytes > 0 else {
      throw MikroKhorosError.configuration("maximum-object-source-bytes must be positive")
    }
    try acquisitionPolicy.validate(url)
    return try await BoundedPackageDownload(
      url: url,
      maximumBytes: maximumBytes,
      acquisitionPolicy: acquisitionPolicy,
      sessionConfiguration: sessionConfiguration
    ).start()
  }
}

private final class BoundedPackageDownload: NSObject, URLSessionDataDelegate,
  URLSessionTaskDelegate, @unchecked Sendable
{
  private let url: URL
  private let maximumBytes: Int
  private let acquisitionPolicy: ObjectPackageAcquisitionPolicy
  private let sessionConfiguration: URLSessionConfiguration
  private let lock = NSLock()
  private var data = Data()
  private var continuation: CheckedContinuation<Data, Error>?
  private var session: URLSession?

  init(
    url: URL,
    maximumBytes: Int,
    acquisitionPolicy: ObjectPackageAcquisitionPolicy,
    sessionConfiguration: URLSessionConfiguration
  ) {
    self.url = url
    self.maximumBytes = maximumBytes
    self.acquisitionPolicy = acquisitionPolicy
    self.sessionConfiguration = sessionConfiguration
  }

  func start() async throws -> Data {
    try await withCheckedThrowingContinuation { continuation in
      lock.lock()
      self.continuation = continuation
      lock.unlock()
      let configuration = sessionConfiguration
      configuration.timeoutIntervalForRequest = 60
      configuration.timeoutIntervalForResource = 60
      let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
      self.session = session
      session.dataTask(with: url).resume()
    }
  }

  func urlSession(
    _ session: URLSession,
    dataTask: URLSessionDataTask,
    didReceive response: URLResponse,
    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
  ) {
    guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode)
    else {
      completionHandler(.cancel)
      finish(
        throwing: MikroKhorosError.runtime(
          "object_package.download_failed",
          "the package server returned an unsuccessful response"
        )
      )
      return
    }
    guard
      response.expectedContentLength < 0
        || response.expectedContentLength <= Int64(maximumBytes)
    else {
      completionHandler(.cancel)
      finish(throwing: tooLargeError)
      return
    }
    completionHandler(.allow)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
    lock.lock()
    let exceeds = data.count > maximumBytes - chunk.count
    if !exceeds { data.append(chunk) }
    lock.unlock()
    if exceeds {
      dataTask.cancel()
      finish(throwing: tooLargeError)
    }
  }

  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    do {
      guard let redirected = request.url else {
        throw MikroKhorosError.runtime(
          "object_package.url_rejected",
          "the package redirect has no valid destination"
        )
      }
      try acquisitionPolicy.validate(redirected)
      completionHandler(request)
    } catch {
      completionHandler(nil)
      finish(throwing: error)
    }
  }

  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    didCompleteWithError error: Error?
  ) {
    if let error {
      finish(throwing: error)
    } else {
      lock.lock()
      let result = data
      lock.unlock()
      finish(returning: result)
    }
  }

  private var tooLargeError: MikroKhorosError {
    MikroKhorosError.runtime(
      "object_package.too_large",
      "the object package exceeds the configured byte limit",
      details: ["limit": String(maximumBytes)]
    )
  }

  private func finish(returning data: Data) {
    lock.lock()
    let continuation = self.continuation
    self.continuation = nil
    let session = self.session
    self.session = nil
    lock.unlock()
    session?.finishTasksAndInvalidate()
    continuation?.resume(returning: data)
  }

  private func finish(throwing error: Error) {
    lock.lock()
    let continuation = self.continuation
    self.continuation = nil
    let session = self.session
    self.session = nil
    lock.unlock()
    session?.invalidateAndCancel()
    continuation?.resume(throwing: error)
  }
}

public enum InventoryIdentity {
  public static func make() -> String {
    UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
  }

  public static func isValid(_ value: String) -> Bool {
    value.count == 32 && value.allSatisfy { $0.isHexDigit }
  }
}

/// A bounded failure to acquire the product-wide persistence lock.
///
/// Most human commands continue to surface the historical persistence error.
/// Latency-sensitive callers, such as the local Web projections, can use the
/// deadline-aware initializer and distinguish a busy product from corrupt
/// persistent state without inspecting error text.
public enum ProductStateLockError: Error, Equatable, Sendable {
  /// Another live process retained the lock through the requested deadline.
  case timedOut
}

public final class ProductStateLock {
  private static let legacyLockStaleAge: TimeInterval = 300
  private let url: URL
  private var acquired = false

  /// The canonical product root protected by this lock.  Exposing the root
  /// lets a composite mutation prove that the lock and its transaction cover
  /// the same product tree instead of accepting an arbitrary lock object.
  public var protectedRoot: URL {
    url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
  }

  /// Whether this lock instance still owns its lock directory.  A lock is
  /// intentionally a class so callers can pass the same ownership proof
  /// through a synchronous mutation without manufacturing a second lock.
  public var isHeld: Bool { acquired }

  /// Validates that this acquired lock protects exactly `root`.
  ///
  /// Composite Inventory + World mutations use this as their capability
  /// boundary.  Comparing canonical paths prevents a caller from holding a
  /// lock for one product tree while saving documents in another tree.
  public func validate(protecting root: URL) throws {
    let expected = root.resolvingSymlinksInPath().standardizedFileURL
    guard acquired else {
      throw MikroKhorosError.runtime(
        "persistence.lock_not_held",
        "the product lock is no longer held for this mutation",
        suggestions: ["acquire ProductStateLock for the exact product root"]
      )
    }
    guard protectedRoot == expected else {
      throw MikroKhorosError.runtime(
        "persistence.lock_scope_mismatch",
        "the product lock protects a different product root",
        details: [
          "lock_root": protectedRoot.path,
          "requested_root": expected.path,
        ],
        suggestions: ["hold the lock created for the runtime's product root"]
      )
    }
  }

  public convenience init(root: URL = MikroKhorosPaths.root) throws {
    do {
      try self.init(root: root, acquisitionTimeout: 30, retryInterval: 0.05)
    } catch ProductStateLockError.timedOut {
      throw MikroKhorosError.persistence(
        "another khoros process is still using persistent product state"
      )
    }
  }

  /// Acquires the product lock within a caller-selected monotonic deadline.
  ///
  /// This initializer never waits longer than 30 seconds and rejects invalid
  /// timing values by clamping them to conservative bounds. It throws
  /// ``ProductStateLockError/timedOut`` when another live process retains the
  /// lock for the full deadline.
  public init(
    root: URL,
    acquisitionTimeout: TimeInterval,
    retryInterval: TimeInterval = 0.05
  ) throws {
    url = root.appendingPathComponent("command.lock", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

    let boundedTimeout =
      acquisitionTimeout.isFinite
      ? min(max(acquisitionTimeout, 0), 30)
      : 30
    let boundedRetry =
      retryInterval.isFinite
      ? min(max(retryInterval, 0.005), 0.25)
      : 0.05
    let deadline = ProcessInfo.processInfo.systemUptime + boundedTimeout

    while true {
      do {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        try Data(String(ProcessInfo.processInfo.processIdentifier).utf8).write(
          to: url.appendingPathComponent("owner", isDirectory: false),
          options: [.atomic]
        )
        acquired = true
        return
      } catch {
        if Self.removeAbandonedLock(at: url) { continue }
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard remaining > 0 else { throw ProductStateLockError.timedOut }
        Thread.sleep(forTimeInterval: min(boundedRetry, remaining))
      }
    }
  }

  deinit {
    if acquired { try? FileManager.default.removeItem(at: url) }
  }

  private static func removeAbandonedLock(at url: URL) -> Bool {
    let ownerURL = url.appendingPathComponent("owner", isDirectory: false)
    guard let data = try? Data(contentsOf: ownerURL),
      let text = String(data: data, encoding: .utf8),
      let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)),
      pid > 0,
      !processIsRunning(pid)
    else {
      // A process can crash between mkdir and writing its owner marker.  Such
      // an empty lock has no safe PID to inspect, so only an old empty
      // directory is eligible for removal; a fresh directory remains a live
      // lock.
      let manager = FileManager.default
      guard !manager.fileExists(atPath: ownerURL.path),
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
        let modified = values.contentModificationDate,
        Date().timeIntervalSince(modified) >= legacyLockStaleAge,
        let children = try? manager.contentsOfDirectory(
          at: url,
          includingPropertiesForKeys: nil,
          options: [.skipsHiddenFiles]
        ),
        children.isEmpty
      else { return false }
      do {
        try manager.removeItem(at: url)
        return true
      } catch {
        return false
      }
    }
    do {
      try FileManager.default.removeItem(at: url)
      return true
    } catch {
      return false
    }
  }

  private static func processIsRunning(_ pid: Int32) -> Bool {
    #if os(Windows)
      let process = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, DWORD(pid))
      guard let process else { return false }
      defer { CloseHandle(process) }
      var code: DWORD = 0
      return GetExitCodeProcess(process, &code) && code == STILL_ACTIVE
    #else
      if kill(pid, 0) == 0 { return true }
      return errno == EPERM
    #endif
  }
}

public enum AtomicFileStore {
  /// A sidecar lock created by an interrupted write may outlive its writer.
  /// New locks carry an owner PID, while the age fallback only handles an
  /// empty legacy sidecar after a deliberately conservative interval.
  private static let legacyLockStaleAge: TimeInterval = 300

  public static func write(_ data: Data, to url: URL, lockURL: URL) throws {
    try withWriter(to: url, lockURL: lockURL) { publish in try publish(data) }
  }

  /// Keep validation, staging and publication under the same per-file lock.
  /// A journal writer can also discard its own unpublished pages before the
  /// next writer obtains this lock. Product callers still hold the outer lock.
  static func withWriter<T>(
    to url: URL, lockURL: URL, _ body: (_ publish: (Data) throws -> Void) throws -> T
  ) throws -> T {
    let manager = FileManager.default
    let directory = url.deletingLastPathComponent()
    do {
      try manager.createDirectory(at: directory, withIntermediateDirectories: true)
      return try withLock(lockURL) {
        try body { data in
          // A page already has a 64-character name. Appending it to a
          // staging name can exceed Windows path or POSIX component limits.
          let temporary = directory.appendingPathComponent(
            ".\(InventoryIdentity.make()).tmp",
            isDirectory: false
          )
          try data.write(to: temporary, options: .withoutOverwriting)
          defer { try? manager.removeItem(at: temporary) }
          let handle = try FileHandle(forWritingTo: temporary)
          try handle.synchronize()
          try handle.close()
          #if !os(Windows)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
          #endif
          if manager.fileExists(atPath: url.path) {
            #if os(Windows)
              try replaceWindowsFile(temporary, at: url)
            #elseif os(Linux)
              try replaceLinuxFile(temporary, at: url)
            #else
              _ = try manager.replaceItemAt(url, withItemAt: temporary)
            #endif
          } else {
            try manager.moveItem(at: temporary, to: url)
          }
        }
      }
    } catch let error as MikroKhorosError {
      throw error
    } catch {
      throw MikroKhorosError.persistence("could not atomically write persistent state")
    }
  }

  #if os(Windows)
    private static func replaceWindowsFile(_ source: URL, at destination: URL) throws {
      let didReplace = source.path.withCString(encodedAs: UTF16.self) { sourcePath in
        destination.path.withCString(encodedAs: UTF16.self) { destinationPath in
          MoveFileExW(
            sourcePath,
            destinationPath,
            DWORD(MOVEFILE_REPLACE_EXISTING) | DWORD(MOVEFILE_WRITE_THROUGH)
          )
        }
      }
      guard didReplace else {
        throw MikroKhorosError.persistence("could not atomically write persistent state")
      }
    }
  #endif

  #if os(Linux)
    private static func replaceLinuxFile(_ source: URL, at destination: URL) throws {
      let didReplace = source.path.withCString { sourcePath in
        destination.path.withCString { destinationPath in
          rename(sourcePath, destinationPath) == 0
        }
      }
      guard didReplace else {
        throw MikroKhorosError.persistence("could not atomically write persistent state")
      }
    }
  #endif

  private static func withLock<T>(_ url: URL, body: () throws -> T) throws -> T {
    let manager = FileManager.default
    var acquired = false
    for _ in 0..<100 {
      do {
        try manager.createDirectory(at: url, withIntermediateDirectories: false)
      } catch {
        if Self.removeAbandonedLock(at: url) { continue }
        Thread.sleep(forTimeInterval: 0.05)
        continue
      }
      do {
        let ownerURL = url.appendingPathComponent("owner", isDirectory: false)
        let owner = Data(String(ProcessInfo.processInfo.processIdentifier).utf8)
        #if os(Windows)
          // The lock directory name also contains the page digest. Stage
          // beside it so Foundation never needs a long temp path inside it.
          let marker = url.deletingLastPathComponent().appendingPathComponent(
            ".\(InventoryIdentity.make()).pid", isDirectory: false
          )
          try owner.write(to: marker, options: .withoutOverwriting)
          defer { try? manager.removeItem(at: marker) }
          try manager.moveItem(at: marker, to: ownerURL)
        #else
          try owner.write(to: ownerURL, options: .atomic)
        #endif
        acquired = true
        break
      } catch {
        try? manager.removeItem(at: url)
        throw MikroKhorosError.persistence("could not publish the persistent state lock owner")
      }
    }
    guard acquired else {
      throw MikroKhorosError.persistence("persistent state is busy in another process")
    }
    defer { try? manager.removeItem(at: url) }
    return try body()
  }

  private static func removeAbandonedLock(at url: URL) -> Bool {
    let manager = FileManager.default
    let ownerURL = url.appendingPathComponent("owner", isDirectory: false)
    if let data = try? Data(contentsOf: ownerURL),
      let text = String(data: data, encoding: .utf8),
      let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)),
      pid > 0,
      !processIsRunning(pid)
    {
      do {
        try manager.removeItem(at: url)
        return true
      } catch {
        return false
      }
    }

    // Sidecars created by versions before the owner marker was introduced
    // cannot be attributed to a process.  Never remove a populated or fresh
    // directory: only an empty, old directory is eligible for cleanup.
    guard !manager.fileExists(atPath: ownerURL.path),
      let values = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
      let modified = values.contentModificationDate,
      Date().timeIntervalSince(modified) >= legacyLockStaleAge,
      let children = try? manager.contentsOfDirectory(
        at: url,
        includingPropertiesForKeys: nil,
        options: [.skipsHiddenFiles]
      ),
      children.isEmpty
    else { return false }
    do {
      try manager.removeItem(at: url)
      return true
    } catch {
      return false
    }
  }

  private static func processIsRunning(_ pid: Int32) -> Bool {
    #if os(Windows)
      let process = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, DWORD(pid))
      guard let process else { return false }
      defer { CloseHandle(process) }
      var code: DWORD = 0
      return GetExitCodeProcess(process, &code) && code == STILL_ACTIVE
    #else
      if kill(pid, 0) == 0 { return true }
      return errno == EPERM
    #endif
  }
}

enum SHA256Digest {
  static func hex(_ data: Data) -> String {
    SHA256.hash(data: data).hexString
  }
}
