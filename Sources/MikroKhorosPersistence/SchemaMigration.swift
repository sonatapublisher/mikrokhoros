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
import MikroKhorosArtifacts
import MikroKhorosDomain
import MikroKhorosInventory
import MikroKhorosWorld

// MARK: - Explicit legacy-to-modular bridge

/// The modular targets do not decode the legacy MikroKhoros document types.
/// A legacy composition root must first turn its schema-specific document into
/// one of these typed inputs.  This keeps the dependency graph acyclic and,
/// more importantly, prevents a missing legacy field from being silently
/// interpreted as a new default.
public struct LegacyInventoryMigrationInput: Equatable, Sendable {
  public let schemaVersion: Int
  public let sources: [InventorySource]

  public init(schemaVersion: Int, sources: [InventorySource]) {
    self.schemaVersion = schemaVersion
    self.sources = sources
  }
}

/// Evidence for one historical materialization event.  The adapter which
/// understands the legacy event journal must provide this explicitly; the
/// migration service never manufactures an operation ID or an object lineage
/// from an object list alone.
public struct LegacyMaterializationEvidence: Equatable, Sendable {
  public let sequence: UInt64
  public let operationID: OperationID
  public let objectID: ObjectID
  public let sourceID: InventorySourceID
  public let sourceRevision: UInt64
  public let definition: ObjectDefinitionReference
  public let definitionNode: ObjectDefinitionNodeKey

  public init(
    sequence: UInt64,
    operationID: OperationID,
    objectID: ObjectID,
    sourceID: InventorySourceID,
    sourceRevision: UInt64,
    definition: ObjectDefinitionReference,
    definitionNode: ObjectDefinitionNodeKey
  ) {
    self.sequence = sequence
    self.operationID = operationID
    self.objectID = objectID
    self.sourceID = sourceID
    self.sourceRevision = sourceRevision
    self.definition = definition
    self.definitionNode = definitionNode
  }
}

public struct LegacyWorldMigrationInput: Equatable, Sendable {
  public let schemaVersion: Int
  public let world: WorldAggregate
  public let materializationEvidence: [LegacyMaterializationEvidence]

  public init(
    schemaVersion: Int,
    world: WorldAggregate,
    materializationEvidence: [LegacyMaterializationEvidence]
  ) {
    self.schemaVersion = schemaVersion
    self.world = world
    self.materializationEvidence = materializationEvidence
  }
}

/// A legacy decoder belongs to the legacy composition root.  Implementations
/// must decode required fields themselves and return a typed migration input;
/// they must not use decodeIfPresent to turn an absent identity, location, or
/// materialization record into a default.
public protocol LegacyInventoryDocumentAdapter: Sendable {
  func decodeInventory(_ data: Data) throws -> LegacyInventoryMigrationInput
}

public protocol LegacyWorldDocumentAdapter: Sendable {
  func decodeWorld(_ data: Data) throws -> LegacyWorldMigrationInput
}

public struct ClosureLegacyInventoryDocumentAdapter: LegacyInventoryDocumentAdapter {
  private let closure: @Sendable (Data) throws -> LegacyInventoryMigrationInput

  public init(
    _ closure: @escaping @Sendable (Data) throws -> LegacyInventoryMigrationInput
  ) {
    self.closure = closure
  }

  public func decodeInventory(_ data: Data) throws -> LegacyInventoryMigrationInput {
    try closure(data)
  }
}

public struct ClosureLegacyWorldDocumentAdapter: LegacyWorldDocumentAdapter {
  private let closure: @Sendable (Data) throws -> LegacyWorldMigrationInput

  public init(
    _ closure: @escaping @Sendable (Data) throws -> LegacyWorldMigrationInput
  ) {
    self.closure = closure
  }

  public func decodeWorld(_ data: Data) throws -> LegacyWorldMigrationInput {
    try closure(data)
  }
}

public enum ModularMigratedDocumentKind: String, Codable, Sendable {
  case inventory
  case world
}

public struct ModularSchemaMigrationReport: Equatable, Codable, Sendable {
  public let kind: ModularMigratedDocumentKind
  public let sourceSchemaVersion: Int
  public let targetSchemaVersion: Int
  public let preservedSourceIDs: [InventorySourceID]
  public let preservedObjectIDs: [ObjectID]
  public let materializationEvidenceCount: Int

  public init(
    kind: ModularMigratedDocumentKind,
    sourceSchemaVersion: Int,
    targetSchemaVersion: Int,
    preservedSourceIDs: [InventorySourceID] = [],
    preservedObjectIDs: [ObjectID] = [],
    materializationEvidenceCount: Int = 0
  ) {
    self.kind = kind
    self.sourceSchemaVersion = sourceSchemaVersion
    self.targetSchemaVersion = targetSchemaVersion
    self.preservedSourceIDs = preservedSourceIDs.sorted { $0.rawValue < $1.rawValue }
    self.preservedObjectIDs = preservedObjectIDs.sorted { $0.rawValue < $1.rawValue }
    self.materializationEvidenceCount = materializationEvidenceCount
  }
}

public struct InventorySchemaMigrationResult: Equatable, Codable, Sendable {
  public let document: InventoryDocumentEnvelope
  public let report: ModularSchemaMigrationReport

  public init(
    document: InventoryDocumentEnvelope,
    report: ModularSchemaMigrationReport
  ) {
    self.document = document
    self.report = report
  }
}

public struct WorldSchemaMigrationResult: Equatable, Codable, Sendable {
  public let document: WorldDocumentEnvelope
  public let report: ModularSchemaMigrationReport

  public init(
    document: WorldDocumentEnvelope,
    report: ModularSchemaMigrationReport
  ) {
    self.document = document
    self.report = report
  }
}

public struct ModularProductMigrationResult: Equatable, Codable, Sendable {
  public let inventory: InventorySchemaMigrationResult
  public let world: WorldSchemaMigrationResult

  public init(
    inventory: InventorySchemaMigrationResult,
    world: WorldSchemaMigrationResult
  ) {
    self.inventory = inventory
    self.world = world
  }
}

/// Converts typed legacy snapshots to current modular envelopes.  The service
/// is intentionally pure: file locks, backup/restore, and writes stay in the
/// product/application host.  ModularSchemaMigrationCoordinator below is the
/// opt-in seam for a host that wants to write inside its transaction.
public struct ModularSchemaMigrationService: Sendable {
  public let artifactResolver: any ObjectDefinitionArtifactResolver
  public let maximumInputBytes: Int

  public init(
    artifactResolver: any ObjectDefinitionArtifactResolver,
    maximumInputBytes: Int = 16 * 1024 * 1024
  ) throws {
    guard maximumInputBytes > 0 else {
      throw PersistenceError.invalidDocumentLimit
    }
    self.artifactResolver = artifactResolver
    self.maximumInputBytes = maximumInputBytes
  }

  public func migrateInventory(
    _ input: LegacyInventoryMigrationInput
  ) throws -> InventorySchemaMigrationResult {
    try validateInventoryInput(input)
    let document = InventoryDocumentEnvelope(
      schemaVersion: InventoryDocumentEnvelope.currentSchemaVersion,
      sources: input.sources.sorted { $0.id.rawValue < $1.id.rawValue }
    )
    try ModularPersistenceValidation.validate(document)
    return InventorySchemaMigrationResult(
      document: document,
      report: ModularSchemaMigrationReport(
        kind: .inventory,
        sourceSchemaVersion: input.schemaVersion,
        targetSchemaVersion: InventoryDocumentEnvelope.currentSchemaVersion,
        preservedSourceIDs: input.sources.map(\.id)
      )
    )
  }

  public func migrateWorld(
    _ input: LegacyWorldMigrationInput
  ) throws -> WorldSchemaMigrationResult {
    try validateWorldInput(input, inventorySources: nil)
    let document = WorldDocumentEnvelope(
      schemaVersion: WorldDocumentEnvelope.currentSchemaVersion,
      world: input.world
    )
    try document.validateReplay()
    return WorldSchemaMigrationResult(
      document: document,
      report: ModularSchemaMigrationReport(
        kind: .world,
        sourceSchemaVersion: input.schemaVersion,
        targetSchemaVersion: WorldDocumentEnvelope.currentSchemaVersion,
        preservedObjectIDs: input.world.objectIndex.objects.map(\.id),
        materializationEvidenceCount: input.materializationEvidence.count
      )
    )
  }

  /// Migrates the two product documents together and verifies every visible
  /// object's source and definition against the migrated Inventory.  A World
  /// migration performed without its Inventory can still validate replay and
  /// event evidence, but cannot prove that a source exists; product migration
  /// is therefore the preferred entry point.
  public func migrate(
    inventory inventoryInput: LegacyInventoryMigrationInput,
    world worldInput: LegacyWorldMigrationInput
  ) throws -> ModularProductMigrationResult {
    let inventory = try migrateInventory(inventoryInput)
    let sourceMap = Dictionary(uniqueKeysWithValues: inventory.document.sources.map { ($0.id, $0) })
    try validateWorldInput(worldInput, inventorySources: sourceMap)
    let world = try migrateWorld(worldInput)
    return ModularProductMigrationResult(inventory: inventory, world: world)
  }

  public func migrateInventory(
    data: Data,
    using adapter: any LegacyInventoryDocumentAdapter
  ) throws -> InventorySchemaMigrationResult {
    try validateInputSize(data)
    return try migrateInventory(adapter.decodeInventory(data))
  }

  public func migrateWorld(
    data: Data,
    using adapter: any LegacyWorldDocumentAdapter
  ) throws -> WorldSchemaMigrationResult {
    try validateInputSize(data)
    return try migrateWorld(adapter.decodeWorld(data))
  }

  public func migrate(
    inventoryData: Data,
    inventoryAdapter: any LegacyInventoryDocumentAdapter,
    worldData: Data,
    worldAdapter: any LegacyWorldDocumentAdapter
  ) throws -> ModularProductMigrationResult {
    try validateInputSize(inventoryData)
    try validateInputSize(worldData)
    return try migrate(
      inventory: inventoryAdapter.decodeInventory(inventoryData),
      world: worldAdapter.decodeWorld(worldData)
    )
  }

  private func validateInputSize(_ data: Data) throws {
    guard data.count <= maximumInputBytes else {
      throw PersistenceError.documentTooLarge
    }
  }

  private func validateInventoryInput(
    _ input: LegacyInventoryMigrationInput
  ) throws {
    guard input.schemaVersion == 4 else {
      throw PersistenceError.migrationSchemaMismatch(
        kind: .inventory,
        version: input.schemaVersion
      )
    }
    try ModularPersistenceValidation.validateSources(input.sources)
    let ids = input.sources.map(\.id)
    guard Set(ids).count == ids.count else {
      throw PersistenceError.migrationInvalid("duplicate inventory source identity")
    }
    let sourceMap = Dictionary(uniqueKeysWithValues: input.sources.map { ($0.id, $0) })
    try ModularPersistenceValidation.validateSourceRelationships(sourceMap)
    for source in input.sources {
      try verifyArtifact(source.definition)
    }
  }

  private func validateWorldInput(
    _ input: LegacyWorldMigrationInput,
    inventorySources: [InventorySourceID: InventorySource]?
  ) throws {
    guard input.schemaVersion == 7 || input.schemaVersion == 8 else {
      throw PersistenceError.migrationSchemaMismatch(
        kind: .world,
        version: input.schemaVersion
      )
    }
    try validateWorldReplay(input.world)
    try validateMaterializationEvidence(input)

    // A world-only migration still needs an artifact boundary.  Without the
    // Inventory document we cannot prove that a source exists, but we can and
    // must prove that every persisted definition reference resolves to the
    // exact verified artifact before writing schema 9.
    for instance in input.world.objectIndex.objects {
      try verifyArtifact(instance.lineage.definition)
    }
    for record in input.world.events {
      guard case .objectMaterialized(let instance) = record.event else { continue }
      try verifyArtifact(instance.lineage.definition)
    }

    if let inventorySources {
      for instance in input.world.objectIndex.objects {
        try validateSourceReference(
          sourceID: instance.lineage.sourceID,
          definition: instance.lineage.definition,
          worldID: input.world.id,
          inventorySources: inventorySources
        )
      }
      for record in input.world.events {
        guard case .objectMaterialized(let instance) = record.event else { continue }
        try validateSourceReference(
          sourceID: instance.lineage.sourceID,
          definition: instance.lineage.definition,
          worldID: input.world.id,
          inventorySources: inventorySources
        )
      }
    }
  }

  private func validateWorldReplay(_ world: WorldAggregate) throws {
    do {
      try world.validateInvariants()
      let replayed = try WorldReducer().replay(worldID: world.id, events: world.events)
      guard replayed == world else {
        throw PersistenceError.corruptedDocument
      }
    } catch let error as PersistenceError {
      throw error
    } catch {
      throw PersistenceError.migrationInvalid("world replay or invariant validation failed")
    }
  }

  private func validateMaterializationEvidence(
    _ input: LegacyWorldMigrationInput
  ) throws {
    let materializationRecords = input.world.events.compactMap { record -> WorldEventRecord? in
      guard case .objectMaterialized = record.event else { return nil }
      return record
    }
    let evidenceBySequence = Dictionary(
      input.materializationEvidence.map { ($0.sequence, $0) },
      uniquingKeysWith: { first, _ in
        // Duplicate keys are rejected below; this closure keeps the dictionary
        // construction deterministic without silently merging identities.
        first
      }
    )
    guard evidenceBySequence.count == input.materializationEvidence.count else {
      throw PersistenceError.migrationInvalid("duplicate materialization evidence sequence")
    }
    guard materializationRecords.count == input.materializationEvidence.count else {
      throw PersistenceError.migrationInvalid(
        "materialization evidence does not cover the legacy event journal"
      )
    }

    var currentObjectIDs = Set<ObjectID>()
    for instance in input.world.objectIndex.objects {
      guard currentObjectIDs.insert(instance.id).inserted else {
        throw PersistenceError.migrationInvalid("duplicate concrete object identity")
      }
    }

    for record in materializationRecords {
      guard case .objectMaterialized(let materialized) = record.event,
        let evidence = evidenceBySequence[record.sequence]
      else {
        throw PersistenceError.migrationEvidenceMismatch(ObjectID("missing"))
      }
      guard evidence.operationID == record.operationID,
        evidence.objectID == materialized.id,
        evidence.sourceID == materialized.lineage.sourceID,
        evidence.sourceRevision == materialized.lineage.sourceRevision,
        evidence.definition == materialized.lineage.definition,
        evidence.definitionNode == materialized.lineage.definitionNode
      else {
        throw PersistenceError.migrationEvidenceMismatch(materialized.id)
      }
      guard ModularPersistenceValidation.validOperationID(evidence.operationID),
        evidence.sourceRevision > 0,
        ModularPersistenceValidation.validIdentifier(evidence.objectID.rawValue),
        ModularPersistenceValidation.validIdentifier(evidence.sourceID.rawValue),
        ModularPersistenceValidation.validIdentifier(evidence.definitionNode.rawValue)
      else {
        throw PersistenceError.migrationEvidenceMismatch(materialized.id)
      }
    }

    // An object which is visible in the migrated snapshot must be backed by a
    // materialization event.  Deleted historical objects may exist only in
    // the event journal and are intentionally not required in objectIndex.
    let evidencedObjectIDs = Set(input.materializationEvidence.map(\.objectID))
    for instance in input.world.objectIndex.objects {
      guard evidencedObjectIDs.contains(instance.id) else {
        throw PersistenceError.migrationEvidenceMissing(instance.id)
      }
      guard
        input.materializationEvidence.contains(where: {
          $0.objectID == instance.id
            && $0.operationID == instance.lineage.materializationOperationID
            && $0.sourceID == instance.lineage.sourceID
            && $0.sourceRevision == instance.lineage.sourceRevision
            && $0.definition == instance.lineage.definition
            && $0.definitionNode == instance.lineage.definitionNode
        })
      else {
        throw PersistenceError.migrationEvidenceMismatch(instance.id)
      }
    }
  }

  private func validateSourceReference(
    sourceID: InventorySourceID,
    definition: ObjectDefinitionReference,
    worldID: WorldID,
    inventorySources: [InventorySourceID: InventorySource]
  ) throws {
    guard let source = inventorySources[sourceID] else {
      throw PersistenceError.migrationSourceUnavailable(sourceID)
    }
    guard source.definition == definition else {
      throw PersistenceError.migrationLineageMismatch(ObjectID(sourceID.rawValue))
    }
    if case .world(let boundWorld) = source.scope, boundWorld != worldID {
      throw PersistenceError.migrationLineageMismatch(ObjectID(sourceID.rawValue))
    }
    try verifyArtifact(definition)
  }

  private func verifyArtifact(_ reference: ObjectDefinitionReference) throws {
    do {
      let artifact = try artifactResolver.verifiedArtifact(for: reference)
      guard artifact.reference == reference else {
        throw PersistenceError.migrationArtifactUnavailable(reference)
      }
    } catch let error as PersistenceError {
      throw error
    } catch {
      throw PersistenceError.migrationArtifactUnavailable(reference)
    }
  }
}

/// Adapts the pure migration service to a host's recoverable product
/// transaction.  The host's persist closure writes the output documents while
/// the transaction is prepared; the host remains responsible for real
/// backup/restore semantics and for recovering an interrupted transaction.
public struct ModularSchemaMigrationCoordinator: Sendable {
  public let migration: ModularSchemaMigrationService
  public let transaction: any ProductPersistenceTransactionExecutor

  public init(
    migration: ModularSchemaMigrationService,
    transaction: any ProductPersistenceTransactionExecutor = ProductPersistenceCoordinator()
  ) {
    self.migration = migration
    self.transaction = transaction
  }

  @discardableResult
  public func migrateInventory(
    _ input: LegacyInventoryMigrationInput,
    resources: [String] = ["inventory.json"],
    persist: @escaping @Sendable (InventoryDocumentEnvelope) throws -> Void
  ) throws -> InventorySchemaMigrationResult {
    try transaction.transact(resources: resources) { state in
      guard state.state == .prepared else {
        throw PersistenceError.invalidTransactionState
      }
      let result = try migration.migrateInventory(input)
      try persist(result.document)
      return result
    }
  }

  @discardableResult
  public func migrateWorld(
    _ input: LegacyWorldMigrationInput,
    resources: [String] = ["world.json"],
    persist: @escaping @Sendable (WorldDocumentEnvelope) throws -> Void
  ) throws -> WorldSchemaMigrationResult {
    try transaction.transact(resources: resources) { state in
      guard state.state == .prepared else {
        throw PersistenceError.invalidTransactionState
      }
      let result = try migration.migrateWorld(input)
      try persist(result.document)
      return result
    }
  }
}

// MARK: - Structural validation shared by current envelopes and migration

enum ModularPersistenceValidation {
  static func validate(_ document: InventoryDocumentEnvelope) throws {
    guard document.schemaVersion == InventoryDocumentEnvelope.currentSchemaVersion else {
      throw PersistenceError.unsupportedSchema(document.schemaVersion)
    }
    try validateSources(document.sources)
    let map = Dictionary(uniqueKeysWithValues: document.sources.map { ($0.id, $0) })
    try validateSourceRelationships(map)
  }

  static func validateSources(_ sources: [InventorySource]) throws {
    var seen = Set<InventorySourceID>()
    for source in sources {
      guard seen.insert(source.id).inserted,
        validIdentifier(source.id.rawValue),
        validDefinition(source.definition),
        source.revision > 0
      else {
        throw PersistenceError.migrationInvalid("invalid inventory source identity or revision")
      }
      try validateConfiguration(source.configuration)
      try validateCredentials(source.credentials)
      switch source.scope {
      case .general:
        guard source.duplicateProvenance == nil else {
          throw PersistenceError.migrationInvalid(
            "General source cannot retain duplicate provenance")
        }
      case .world(let worldID):
        guard validIdentifier(worldID.rawValue) else {
          throw PersistenceError.migrationInvalid("invalid inventory world binding")
        }
      }
      if let provenance = source.duplicateProvenance {
        guard source.isWorldBound,
          provenance.parentSourceID != source.id,
          validIdentifier(provenance.parentSourceID.rawValue),
          provenance.parentRevision > 0
        else {
          throw PersistenceError.migrationInvalid("invalid duplicate provenance")
        }
      }
    }
  }

  static func validateSourceRelationships(
    _ sources: [InventorySourceID: InventorySource]
  ) throws {
    for source in sources.values {
      guard let provenance = source.duplicateProvenance else { continue }
      guard let parent = sources[provenance.parentSourceID] else {
        throw PersistenceError.migrationSourceUnavailable(provenance.parentSourceID)
      }
      guard parent.isGeneral, provenance.parentRevision > 0 else {
        throw PersistenceError.migrationInvalid("duplicate parent is not a valid General source")
      }
    }
  }

  private static func validateConfiguration(_ configuration: ConfigurationState) throws {
    guard configuration.values.count <= 4_096,
      configuration.overrides.count <= 4_096,
      configuration.values.keys.allSatisfy(validFieldID),
      configuration.overrides.allSatisfy(validFieldID)
    else {
      throw PersistenceError.migrationInvalid("invalid inventory configuration")
    }
    for value in configuration.values.values { try value.validate() }
  }

  private static func validateCredentials(_ credentials: CredentialInheritanceState) throws {
    guard credentials.localHandles.count <= 256,
      credentials.modes.count <= 256,
      credentials.localHandles.keys.allSatisfy(validFieldID),
      credentials.modes.keys.allSatisfy(validFieldID),
      Set(credentials.localHandles.keys).isDisjoint(with: Set(credentials.modes.keys))
    else {
      throw PersistenceError.migrationInvalid("invalid credential inheritance state")
    }
    guard
      credentials.localHandles.values.allSatisfy({
        !$0.isEmpty && $0.count <= 4_096 && !$0.contains(where: { $0.isNewline })
      })
    else {
      throw PersistenceError.migrationInvalid("invalid credential handle")
    }
  }

  private static func validFieldID(_ value: String) -> Bool {
    !value.isEmpty && value.count <= 256
      && !value.contains(where: { $0.isWhitespace || $0.isNewline })
  }

  // Keep persistence validation independent of the World target's internal
  // helper.  The dependency graph intentionally does not make that helper
  // public just for a codec, and duplicating these tiny lexical checks here
  // makes the migration boundary explicit and auditable.
  fileprivate static func validIdentifier(_ value: String) -> Bool {
    !value.isEmpty && value.count <= 512
      && !value.contains(where: { $0.isWhitespace || $0.isNewline })
  }

  fileprivate static func validOperationID(_ operationID: OperationID) -> Bool {
    validIdentifier(operationID.rawValue) && operationID.rawValue.count <= 128
  }

  fileprivate static func validDefinition(_ definition: ObjectDefinitionReference) -> Bool {
    validIdentifier(definition.id.rawValue)
      && validIdentifier(definition.contentHash.rawValue)
      && definition.version.major >= 0
      && definition.version.minor >= 0
      && definition.version.patch >= 0
  }
}
