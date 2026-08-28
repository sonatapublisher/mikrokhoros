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
import MikroKhorosApplication
import MikroKhorosArtifacts
import MikroKhorosDomain
import MikroKhorosInventory
import MikroKhorosObjectSDK
import MikroKhorosPersistence
import MikroKhorosWorld
import XCTest

/// Golden-ish characterization for the modular migration boundary.  The
/// fixture is intentionally made through the same typed materializer used by
/// production; migration is then required to preserve the resulting IDs,
/// locations, lineage, and journal evidence byte-for-byte at the value level.
final class ModularSchemaMigrationTests: XCTestCase {
  func testInventoryV4MigratesToV5WithoutChangingSourceIdentityOrInheritance() throws {
    let fixture = try makeFixture()
    let service = try ModularSchemaMigrationService(artifactResolver: fixture.catalog)
    let result = try service.migrateInventory(
      LegacyInventoryMigrationInput(schemaVersion: 4, sources: fixture.inventorySources)
    )

    XCTAssertEqual(result.document.schemaVersion, InventoryDocumentEnvelope.currentSchemaVersion)
    XCTAssertEqual(result.document.sources, fixture.inventorySources)
    XCTAssertEqual(result.report.sourceSchemaVersion, 4)
    XCTAssertEqual(result.report.targetSchemaVersion, 5)
    XCTAssertEqual(
      result.report.preservedSourceIDs,
      fixture.inventorySources.map(\.id).sorted { $0.rawValue < $1.rawValue }
    )
  }

  func testWorldV7MigratesToV9PreservingLocationLineageAndEvidence() throws {
    let fixture = try makeFixture()
    let service = try ModularSchemaMigrationService(artifactResolver: fixture.catalog)
    let evidence = try materializationEvidence(for: fixture.world)
    let input = LegacyWorldMigrationInput(
      schemaVersion: 7,
      world: fixture.world,
      materializationEvidence: evidence
    )

    let result = try service.migrateWorld(input)

    XCTAssertEqual(result.document.schemaVersion, WorldDocumentEnvelope.currentSchemaVersion)
    XCTAssertEqual(result.document.world, fixture.world)
    XCTAssertEqual(result.report.sourceSchemaVersion, 7)
    XCTAssertEqual(result.report.targetSchemaVersion, 9)
    XCTAssertEqual(result.report.preservedObjectIDs, fixture.world.objectIndex.objects.map(\.id))
    XCTAssertEqual(result.report.materializationEvidenceCount, evidence.count)
  }

  func testProductMigrationRequiresInventorySourceAndExactArtifact() throws {
    let fixture = try makeFixture()
    let service = try ModularSchemaMigrationService(artifactResolver: fixture.catalog)
    let evidence = try materializationEvidence(for: fixture.world)
    let worldInput = LegacyWorldMigrationInput(
      schemaVersion: 8,
      world: fixture.world,
      materializationEvidence: evidence
    )

    XCTAssertNoThrow(
      try service.migrate(
        inventory: LegacyInventoryMigrationInput(
          schemaVersion: 4, sources: fixture.inventorySources),
        world: worldInput
      )
    )

    let missingSource = InventorySource(
      id: InventorySourceID("missing-source"),
      definition: fixture.definition.reference
    )
    XCTAssertThrowsError(
      try service.migrate(
        inventory: LegacyInventoryMigrationInput(schemaVersion: 4, sources: [missingSource]),
        world: worldInput
      )
    ) { error in
      XCTAssertEqual(
        error as? PersistenceError,
        .migrationSourceUnavailable(fixture.sourceID)
      )
    }

    let unavailable = try ModularSchemaMigrationService(
      artifactResolver: EmptyArtifactResolver()
    )
    XCTAssertThrowsError(
      try unavailable.migrateInventory(
        LegacyInventoryMigrationInput(schemaVersion: 4, sources: fixture.inventorySources)
      )
    ) { error in
      XCTAssertEqual(
        error as? PersistenceError,
        .migrationArtifactUnavailable(fixture.definition.reference)
      )
    }
  }

  func testMigrationRejectsMissingOrForgedMaterializationEvidence() throws {
    let fixture = try makeFixture()
    let service = try ModularSchemaMigrationService(artifactResolver: fixture.catalog)
    let evidence = try materializationEvidence(for: fixture.world)
    XCTAssertFalse(evidence.isEmpty)

    XCTAssertThrowsError(
      try service.migrateWorld(
        LegacyWorldMigrationInput(
          schemaVersion: 8,
          world: fixture.world,
          materializationEvidence: []
        )
      )
    ) { error in
      XCTAssertEqual(
        error as? PersistenceError,
        .migrationInvalid("materialization evidence does not cover the legacy event journal")
      )
    }

    var forged = evidence[0]
    forged = LegacyMaterializationEvidence(
      sequence: forged.sequence,
      operationID: forged.operationID,
      objectID: forged.objectID,
      sourceID: forged.sourceID,
      sourceRevision: forged.sourceRevision + 1,
      definition: forged.definition,
      definitionNode: forged.definitionNode
    )
    var forgedEvidence = evidence
    forgedEvidence[0] = forged
    XCTAssertThrowsError(
      try service.migrateWorld(
        LegacyWorldMigrationInput(
          schemaVersion: 8,
          world: fixture.world,
          materializationEvidence: forgedEvidence
        )
      )
    ) { error in
      XCTAssertEqual(error as? PersistenceError, .migrationEvidenceMismatch(fixture.objectID))
    }
  }

  func testCurrentEnvelopeDoesNotTreatLegacySchemaAsOptionalDecode() throws {
    let fixture = try makeFixture()
    let inventoryEnvelope = InventoryDocumentEnvelope(
      schemaVersion: 4,
      sources: fixture.inventorySources
    )
    // The current envelope refuses to encode a legacy schema.  A legacy adapter
    // is the only supported way to cross this boundary.
    XCTAssertThrowsError(
      try JSONDocumentCodec<InventoryDocumentEnvelope>().encoder.encode(inventoryEnvelope)
    ) { error in
      XCTAssertEqual(error as? PersistenceError, .unsupportedSchema(4))
    }
  }

  func testRawMigrationInputIsBoundedBeforeTheLegacyAdapterRuns() throws {
    let service = try ModularSchemaMigrationService(
      artifactResolver: BuiltinObjectCatalog.standard,
      maximumInputBytes: 4
    )
    let adapter = ClosureLegacyInventoryDocumentAdapter { _ in
      XCTFail("an oversized legacy document must not reach the adapter")
      return LegacyInventoryMigrationInput(schemaVersion: 4, sources: [])
    }

    XCTAssertThrowsError(
      try service.migrateInventory(data: Data(repeating: 0, count: 5), using: adapter)
    ) { error in
      XCTAssertEqual(error as? PersistenceError, .documentTooLarge)
    }
  }

  func testCoordinatorPersistsOnlyInsidePreparedTransactionAndSurfacesRecovery() throws {
    let fixture = try makeFixture()
    let migration = try ModularSchemaMigrationService(artifactResolver: fixture.catalog)
    let recording = RecordingTransaction()
    let coordinator = ModularSchemaMigrationCoordinator(
      migration: migration,
      transaction: recording
    )
    let saved = LockedValue<InventoryDocumentEnvelope>()
    let artifactResource = "packages/\(fixture.definition.contentHash.rawValue).json"
    let result = try coordinator.migrateInventory(
      LegacyInventoryMigrationInput(schemaVersion: 4, sources: fixture.inventorySources),
      resources: ["inventory.json", artifactResource]
    ) { document in
      saved.set(document)
    }
    XCTAssertEqual(result.document, saved.value)
    XCTAssertEqual(
      recording.resources,
      ["inventory.json", artifactResource].sorted())
    XCTAssertEqual(recording.transactionState, .committed)

    let failing = RecordingTransaction()
    let failingCoordinator = ModularSchemaMigrationCoordinator(
      migration: migration,
      transaction: failing
    )
    XCTAssertThrowsError(
      try failingCoordinator.migrateInventory(
        LegacyInventoryMigrationInput(schemaVersion: 4, sources: fixture.inventorySources)
      ) { _ in throw PersistenceError.writeFailed }
    ) { error in
      XCTAssertEqual(error as? PersistenceError, .writeFailed)
    }
    XCTAssertEqual(failing.transactionState, .rolledBack)
  }

  private struct Fixture {
    let catalog: BuiltinObjectCatalog
    let definition: ObjectDefinition
    let sourceID: InventorySourceID
    let objectID: ObjectID
    let inventorySources: [InventorySource]
    let world: WorldAggregate
  }

  private func makeFixture() throws -> Fixture {
    let catalog = BuiltinObjectCatalog.standard
    let builtin = try XCTUnwrap(catalog.publicSources.first { $0.subtitle == "eye" })
    let sourceID = builtin.sourceID
    let source = InventorySource(
      id: sourceID,
      definition: builtin.definition.reference,
      configuration: ConfigurationState(
        values: ["label": .string("saved")],
        overrides: ["label"]
      ),
      revision: 4
    )
    let objectID = ObjectID("eye-instance")
    let worldID = WorldID("migration-world")
    let spaceID = SpaceID("migration-space")
    var world = WorldAggregate(id: worldID)
    try world.addWorldSpace(WorldSpace(id: spaceID, worldID: worldID))
    _ = try ObjectInstallationService(catalog: catalog).install(
      InstallObjectRequest(
        worldID: worldID,
        sourceID: sourceID,
        operationID: OperationID("materialize-eye"),
        objectID: objectID,
        location: .space(spaceID: spaceID, coordinate: Coordinate(x: 4, y: -2))
      ),
      inventory: InventoryStore(sources: [sourceID: source]),
      world: &world
    )
    return Fixture(
      catalog: catalog,
      definition: builtin.definition,
      sourceID: sourceID,
      objectID: objectID,
      inventorySources: [source],
      world: world
    )
  }

  private func materializationEvidence(
    for world: WorldAggregate
  ) throws -> [LegacyMaterializationEvidence] {
    world.events.compactMap { record in
      guard case .objectMaterialized(let instance) = record.event else { return nil }
      return LegacyMaterializationEvidence(
        sequence: record.sequence,
        operationID: record.operationID,
        objectID: instance.id,
        sourceID: instance.lineage.sourceID,
        sourceRevision: instance.lineage.sourceRevision,
        definition: instance.lineage.definition,
        definitionNode: instance.lineage.definitionNode
      )
    }
  }

  private struct EmptyArtifactResolver: ObjectDefinitionArtifactResolver {
    func verifiedArtifact(
      for reference: ObjectDefinitionReference
    ) throws -> VerifiedObjectDefinitionArtifact {
      throw ArtifactError.notFound(reference)
    }
  }

  private final class LockedValue<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value?

    var value: Value? {
      lock.lock()
      defer { lock.unlock() }
      return storage
    }

    func set(_ value: Value) {
      lock.lock()
      storage = value
      lock.unlock()
    }
  }

  private final class RecordingTransaction: ProductPersistenceTransactionExecutor,
    @unchecked Sendable
  {
    private let lock = NSLock()
    private(set) var resources: [String] = []
    private(set) var transactionState: ProductStateTransaction.State = .prepared

    func transact<T: Sendable>(
      resources: [String],
      _ operation: @Sendable (inout ProductStateTransaction) throws -> T
    ) throws -> T {
      lock.lock()
      self.resources = resources.sorted()
      lock.unlock()
      var state = ProductStateTransaction(resourceKeys: resources)
      do {
        let result = try operation(&state)
        if state.state == .prepared { try state.commit() }
        lock.lock()
        transactionState = state.state
        lock.unlock()
        return result
      } catch {
        if state.state == .prepared { try state.rollback() }
        lock.lock()
        transactionState = state.state
        lock.unlock()
        throw error
      }
    }
  }
}
