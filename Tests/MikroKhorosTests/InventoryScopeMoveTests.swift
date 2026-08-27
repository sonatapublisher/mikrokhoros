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
import XCTest

@testable import MikroKhoros

final class InventoryScopeMoveTests: XCTestCase {
  private struct Fixture {
    let root: URL
    let inventory: InventoryStore
  }

  private func fixture() throws -> Fixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "mikrokhoros-inventory-scope-move-tests-\(UUID().uuidString)",
      isDirectory: true
    )
    let inventory = try InventoryStore(
      url: root.appendingPathComponent("inventory.json"),
      packageDirectory: root.appendingPathComponent("packages", isDirectory: true),
      credentialStore: FileCredentialStore(
        directory: root.appendingPathComponent("credentials", isDirectory: true)
      ),
      runtimeRegistry: .installedCLI()
    )
    return Fixture(root: root, inventory: inventory)
  }

  private func manifest() throws -> ObjectPackageManifest {
    try ObjectPackageManifest(
      id: "scope.move.fixture",
      version: "1.0.0",
      displayName: "Scope move fixture",
      installation: PackageInstallationPolicy(
        onInstall: .createInventoryObject,
        additionalInventoryObjects: .allow
      ),
      object: DeclarativeObjectDefinition(
        type: "scope.move.fixture.object",
        name: "scope move fixture",
        state: [:]
      ),
      management: ObjectManagementInterface()
    )
  }

  private func source(in fixture: Fixture) throws -> InventoryObjectRecord {
    try XCTUnwrap(
      fixture.inventory.install(data: JSONEncoder().encode(manifest())).inventoryObject
    )
  }

  private func addWorld(
    _ fixture: Fixture,
    id: String,
    name: String
  ) throws {
    let worldsDirectory = fixture.root.appendingPathComponent("worlds", isDirectory: true)
    try FileManager.default.createDirectory(
      at: worldsDirectory,
      withIntermediateDirectories: true
    )
    let document = WorldDocument(worldID: id, worldName: name)
    let runtime = try testWorldRuntime(document: document, inventory: fixture.inventory)
    let worldURL = worldsDirectory.appendingPathComponent("\(id).json")
    try WorldStore.save(
      runtime.document,
      to: worldURL,
      maximumBytes: RuntimeLimits.defaults.maximumWorldBytes
    )
    let catalog = try WorldCatalogStore(
      url: worldsDirectory.appendingPathComponent("index.json")
    )
    _ = try catalog.register(document: runtime.document)
    try catalog.save()
  }

  private func worldURL(_ fixture: Fixture, id: String) -> URL {
    fixture.root.appendingPathComponent("worlds", isDirectory: true)
      .appendingPathComponent("\(id).json", isDirectory: false)
  }

  private func saveWorld(
    _ runtime: WorldRuntime,
    in fixture: Fixture,
    id: String
  ) throws {
    try WorldStore.save(
      runtime.document,
      to: worldURL(fixture, id: id),
      maximumBytes: RuntimeLimits.defaults.maximumWorldBytes
    )
  }

  private func freshInventory(_ fixture: Fixture) throws -> InventoryStore {
    try InventoryStore(
      url: fixture.inventory.url,
      packageDirectory: fixture.inventory.packageDirectory,
      credentialStore: fixture.inventory.credentialStore,
      runtimeRegistry: .installedCLI()
    )
  }

  private func confirmMove(
    _ service: InventoryScopeMoveService,
    id: String,
    to scope: InventoryObjectScope
  ) throws -> InventoryScopeMoveResult {
    let challenge = try service.beginMove(id: id, to: scope)
    _ = try service.confirmFirst(token: challenge.token)
    return try service.confirmSecond(token: challenge.token)
  }

  func testMoveWithoutDependentsUsesProductTransactionAndPersistsIdentity() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let source = try source(in: fixture)
    let destination = String(repeating: "a", count: 32)
    try addWorld(fixture, id: destination, name: "Destination")
    let service = try InventoryScopeMoveService(
      inventory: fixture.inventory,
      root: fixture.root,
      secondConfirmationDelay: 0
    )

    let preview = try service.preview(id: source.id, to: .world(destination))
    XCTAssertFalse(preview.requiresConfirmation)
    XCTAssertTrue(preview.impacts.isEmpty)
    let result = try service.move(id: source.id, to: .world(destination))

    XCTAssertEqual(result.movedObject.id, source.id)
    XCTAssertEqual(result.movedObject.scope, .world(destination))
    XCTAssertTrue(result.deletedForkIDs.isEmpty)
    XCTAssertEqual(
      try InventoryStore(
        url: fixture.inventory.url,
        packageDirectory: fixture.inventory.packageDirectory,
        credentialStore: fixture.inventory.credentialStore,
        runtimeRegistry: .installedCLI()
      ).resolve(source.id).scope,
      .world(destination)
    )
  }

  func testWorldDirectMoveCleansWorldProjectionBeforeReturningToGeneral() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let source = try source(in: fixture)
    let worldID = String(repeating: "1", count: 32)
    try addWorld(fixture, id: worldID, name: "Direct source world")
    _ = try fixture.inventory.move(id: source.id, to: .world(worldID))

    let runtime = try testWorldRuntime(
      document: try WorldStore.load(
        from: fixture.root.appendingPathComponent("worlds/\(worldID).json")
      ),
      inventory: fixture.inventory
    )
    let deployment = try runtime.deployInventoryObject(source.id, at: Coordinate(x: 3, y: 3))
    XCTAssertEqual(
      runtime.copies(inventoryID: source.id).map(\.hash), [deployment.snapshot.objectID])
    try WorldStore.save(
      runtime.document,
      to: fixture.root.appendingPathComponent("worlds/\(worldID).json"),
      maximumBytes: RuntimeLimits.defaults.maximumWorldBytes
    )

    let service = try InventoryScopeMoveService(
      inventory: fixture.inventory,
      root: fixture.root,
      secondConfirmationDelay: 0
    )
    let preview = try service.preview(id: source.id, to: .general)
    XCTAssertTrue(preview.requiresConfirmation)
    XCTAssertEqual(preview.affectedWorldIDs, [worldID])
    let challenge = try service.beginMove(id: source.id, to: .general)
    _ = try service.confirmFirst(token: challenge.token)
    let result = try service.confirmSecond(token: challenge.token)
    XCTAssertEqual(result.movedObject.scope, .general)
    XCTAssertTrue(result.deletedForkIDs.isEmpty)

    let moved = try fixture.inventory.resolve(source.id)
    XCTAssertEqual(moved.scope, .general)
    let worldDocument = try WorldStore.load(
      from: fixture.root.appendingPathComponent("worlds/\(worldID).json")
    )
    let reloadedInventory = try InventoryStore(
      url: fixture.inventory.url,
      packageDirectory: fixture.inventory.packageDirectory,
      credentialStore: fixture.inventory.credentialStore,
      runtimeRegistry: .installedCLI()
    )
    let replayed = try WorldRuntime(
      document: worldDocument,
      inventory: reloadedInventory,
      productRoot: fixture.root
    )
    XCTAssertTrue(replayed.copies(inventoryID: source.id).isEmpty)
    XCTAssertTrue(
      replayed.document.events.contains { event in
        guard case .inventoryUsingDataRemoved(let record) = event else { return false }
        return record.inventoryObjectID == source.id
          && record.moveContext?.disposition == .moved
          && record.moveContext?.sourceAfterScope == .general
      }
    )
  }

  func testGeneralMoveCleansLegacyDirectProjectionAcrossRegisteredWorlds() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let source = try source(in: fixture)
    let destination = String(repeating: "a", count: 32)
    let legacyWorld = String(repeating: "b", count: 32)
    try addWorld(fixture, id: destination, name: "New source world")
    try addWorld(fixture, id: legacyWorld, name: "Legacy direct projection")

    let legacyRuntime = try testWorldRuntime(
      document: try WorldStore.load(from: worldURL(fixture, id: legacyWorld)),
      inventory: fixture.inventory
    )
    // This intentionally exercises the pre-fork legacy shape.  An ordinary
    // world deployment now auto-forks a General source, so address the world
    // by its human name (rather than the canonical `world`/ID spelling) to
    // retain the direct General lineage that scope move must still discover.
    _ = try legacyRuntime.deployInventoryObject(
      source.id,
      to: legacyRuntime.harness.world.name,
      at: Coordinate(x: 0, y: 0)
    )
    try saveWorld(legacyRuntime, in: fixture, id: legacyWorld)

    let service = try InventoryScopeMoveService(
      inventory: fixture.inventory,
      root: fixture.root,
      secondConfirmationDelay: 0
    )
    let preview = try service.preview(id: source.id, to: .world(destination))
    XCTAssertEqual(preview.impacts.map(\.worldID), [legacyWorld])
    XCTAssertEqual(preview.impacts.first?.cleanup.moveContext?.disposition, .moved)
    XCTAssertEqual(
      preview.impacts.first?.cleanup.moveContext?.sourceBeforeScope,
      .general
    )
    XCTAssertEqual(
      preview.impacts.first?.cleanup.moveContext?.sourceAfterScope,
      .world(destination)
    )

    let result = try confirmMove(service, id: source.id, to: .world(destination))
    XCTAssertEqual(result.movedObject.scope, .world(destination))
    XCTAssertEqual(result.cleanedWorldIDs, [legacyWorld])

    let replayed = try WorldRuntime(
      document: try WorldStore.load(from: worldURL(fixture, id: legacyWorld)),
      inventory: try freshInventory(fixture),
      treasuryAuthority: testTreasuryAuthorityState,
      productRoot: fixture.root
    )
    XCTAssertTrue(replayed.copies(inventoryID: source.id).isEmpty)
    XCTAssertTrue(
      replayed.document.events.contains { event in
        guard case .inventoryUsingDataRemoved(let record) = event else { return false }
        return record.inventoryObjectID == source.id
          && record.moveContext?.disposition == .moved
          && record.moveContext?.sourceBeforeScope == .general
          && record.moveContext?.sourceAfterScope == .world(destination)
      }
    )
  }

  func testForkToGeneralCleanupRejectsForgedFormerParent() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let general = try source(in: fixture)
    let unrelatedGeneral = try fixture.inventory.create(packageID: "scope.move.fixture")
    let worldID = String(repeating: "7", count: 32)
    try addWorld(fixture, id: worldID, name: "Former parent proof")
    let fork = try fixture.inventory.fork(id: general.id, worldID: worldID)

    let worldURL = fixture.root.appendingPathComponent("worlds/\(worldID).json")
    let runtime = try testWorldRuntime(
      document: try WorldStore.load(from: worldURL),
      inventory: fixture.inventory
    )
    _ = try runtime.deployInventoryObject(fork.id, at: Coordinate(x: 2, y: 2))
    try WorldStore.save(
      runtime.document,
      to: worldURL,
      maximumBytes: RuntimeLimits.defaults.maximumWorldBytes
    )

    let service = try InventoryScopeMoveService(
      inventory: fixture.inventory,
      root: fixture.root,
      secondConfirmationDelay: 0
    )
    let challenge = try service.beginMove(id: fork.id, to: .general)
    _ = try service.confirmFirst(token: challenge.token)
    _ = try service.confirmSecond(token: challenge.token)

    let moved = try fixture.inventory.resolve(fork.id)
    XCTAssertEqual(moved.scope, .general)
    XCTAssertNil(moved.forkProvenance)
    XCTAssertTrue(
      moved.scopeMoveHistory.contains {
        $0.from == .world(worldID)
          && $0.to == .general
          && $0.forkParentInventoryObjectID == general.id
      }
    )

    let document = try WorldStore.load(from: worldURL)
    let tamperedEvents = document.events.map { event -> WorldEvent in
      guard case .inventoryUsingDataRemoved(let record) = event,
        let identity = record.sourceIdentity
      else { return event }
      let forgedIdentity = WorldInventoryUsingCleanupSourceIdentity(
        packageID: identity.packageID,
        packageVersion: identity.packageVersion,
        packageHash: identity.packageHash,
        inventoryRevision: identity.inventoryRevision,
        forkParentInventoryObjectID: unrelatedGeneral.id,
        forkParentRevision: unrelatedGeneral.revision,
        worldID: identity.worldID,
        sourceDeleted: identity.sourceDeleted
      )
      let forgedRecord = WorldInventoryUsingCleanupRecord(
        cleanupID: record.cleanupID,
        worldID: record.worldID,
        inventoryObjectID: record.inventoryObjectID,
        sourceIdentity: forgedIdentity,
        moveContext: record.moveContext,
        rootObjectIDs: record.rootObjectIDs,
        concreteObjectIDs: record.concreteObjectIDs,
        listenerObjectIDs: record.listenerObjectIDs,
        restockRuleIDs: record.restockRuleIDs,
        restockNotificationIDs: record.restockNotificationIDs,
        reportIDs: record.reportIDs
      )
      return .inventoryUsingDataRemoved(record: forgedRecord)
    }
    var tamperedDocument = document
    tamperedDocument.events = tamperedEvents
    let reloadedInventory = try InventoryStore(
      url: fixture.inventory.url,
      packageDirectory: fixture.inventory.packageDirectory,
      credentialStore: fixture.inventory.credentialStore,
      runtimeRegistry: .installedCLI()
    )
    XCTAssertThrowsError(
      try WorldRuntime(
        document: tamperedDocument,
        inventory: reloadedInventory,
        treasuryAuthority: testTreasuryAuthorityState,
        productRoot: fixture.root
      )
    ) { error in
      XCTAssertEqual((error as? MikroKhorosError)?.issue.code, "world.persistence_failed")
    }

    guard
      let originalRecord = document.events.compactMap({
        if case .inventoryUsingDataRemoved(let record) = $0 { return record }
        return nil
      }).first,
      let originalIdentity = originalRecord.sourceIdentity
    else {
      return XCTFail("the scope move did not write a source identity")
    }
    let wrongRevisionIdentity = WorldInventoryUsingCleanupSourceIdentity(
      packageID: originalIdentity.packageID,
      packageVersion: originalIdentity.packageVersion,
      packageHash: originalIdentity.packageHash,
      inventoryRevision: originalIdentity.inventoryRevision,
      forkParentInventoryObjectID: general.id,
      forkParentRevision: 0,
      worldID: originalIdentity.worldID,
      sourceDeleted: originalIdentity.sourceDeleted
    )
    let wrongRevisionRecord = WorldInventoryUsingCleanupRecord(
      cleanupID: originalRecord.cleanupID,
      worldID: originalRecord.worldID,
      inventoryObjectID: originalRecord.inventoryObjectID,
      sourceIdentity: wrongRevisionIdentity,
      moveContext: originalRecord.moveContext,
      rootObjectIDs: originalRecord.rootObjectIDs,
      concreteObjectIDs: originalRecord.concreteObjectIDs,
      listenerObjectIDs: originalRecord.listenerObjectIDs,
      restockRuleIDs: originalRecord.restockRuleIDs,
      restockNotificationIDs: originalRecord.restockNotificationIDs,
      reportIDs: originalRecord.reportIDs
    )
    var wrongRevisionDocument = document
    wrongRevisionDocument.events = document.events.map { event in
      guard case .inventoryUsingDataRemoved = event else { return event }
      return .inventoryUsingDataRemoved(record: wrongRevisionRecord)
    }
    XCTAssertThrowsError(
      try WorldRuntime(
        document: wrongRevisionDocument,
        inventory: reloadedInventory,
        treasuryAuthority: testTreasuryAuthorityState,
        productRoot: fixture.root
      )
    ) { error in
      XCTAssertEqual((error as? MikroKhorosError)?.issue.code, "world.persistence_failed")
    }
  }

  func testTombstonedDependentForkWithResidualProjectionIsCleanedBeforeSourceMove() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let source = try source(in: fixture)
    let oldWorld = String(repeating: "c", count: 32)
    let destination = String(repeating: "d", count: 32)
    try addWorld(fixture, id: oldWorld, name: "Residual fork world")
    try addWorld(fixture, id: destination, name: "Residual destination")
    let fork = try fixture.inventory.fork(id: source.id, worldID: oldWorld)

    let runtime = try testWorldRuntime(
      document: try WorldStore.load(from: worldURL(fixture, id: oldWorld)),
      inventory: fixture.inventory
    )
    _ = try runtime.deployInventoryObject(fork.id, at: Coordinate(x: 2, y: 2))
    try saveWorld(runtime, in: fixture, id: oldWorld)
    _ = try fixture.inventory.tombstoneObjects(
      [fork.id],
      persist: true,
      garbageCollectCredentials: false
    )

    let service = try InventoryScopeMoveService(
      inventory: fixture.inventory,
      root: fixture.root,
      secondConfirmationDelay: 0
    )
    let preview = try service.preview(id: source.id, to: .world(destination))
    XCTAssertEqual(preview.plan.dependentForkIDs, [fork.id])
    XCTAssertEqual(preview.impacts.map(\.worldID), [oldWorld])
    XCTAssertEqual(preview.impacts.first?.cleanup.moveContext?.disposition, .removed)
    XCTAssertTrue(try fixture.inventory.resolve(fork.id, includeDeleted: true).deleted)

    let result = try confirmMove(service, id: source.id, to: .world(destination))
    XCTAssertEqual(result.deletedForkIDs, [fork.id])
    XCTAssertEqual(result.movedObject.scope, .world(destination))
    XCTAssertTrue(
      try WorldRuntime(
        document: try WorldStore.load(from: worldURL(fixture, id: oldWorld)),
        inventory: try freshInventory(fixture),
        treasuryAuthority: testTreasuryAuthorityState,
        productRoot: fixture.root
      ).copies(inventoryID: fork.id).isEmpty
    )
    XCTAssertTrue(
      try WorldStore.load(from: worldURL(fixture, id: oldWorld)).events.contains { event in
        guard case .inventoryUsingDataRemoved(let record) = event else { return false }
        return record.inventoryObjectID == fork.id
          && record.moveContext?.disposition == .removed
      }
    )
  }

  func testCleanupPreflightRejectsHeldAndBackpackNestedCopiesWithoutMutation() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let source = try source(in: fixture)
    let worldID = String(repeating: "8", count: 32)
    try addWorld(fixture, id: worldID, name: "Custody world")
    // The test needs two concrete projections in order to exercise both
    // custody paths.  The second projection is an explicit Inventory
    // duplicate; ordinary installation of the same source is intentionally
    // one-shot and must not be used to create a second copy.
    let heldSource = try fixture.inventory.fork(id: source.id, worldID: worldID)
    let nestedSource = try fixture.inventory.fork(id: source.id, worldID: worldID)

    let worldURL = fixture.root.appendingPathComponent("worlds/\(worldID).json")
    let runtime = try testWorldRuntime(
      document: try WorldStore.load(from: worldURL),
      inventory: fixture.inventory
    )
    let heldDeployment = try runtime.deployInventoryObject(
      heldSource.id,
      at: Coordinate(x: 2, y: 2)
    )
    let held = try XCTUnwrap(runtime.harness.findObject(heldDeployment.snapshot.objectID))
    let carrier = try runtime.createAgent(name: "custodian")
    let heldParent = try XCTUnwrap(held.parentSpace)
    let heldCoordinate = try XCTUnwrap(held.coordinate)
    _ = try heldParent.remove(at: heldCoordinate)
    carrier.holdings[.one] = held

    let eventsBeforeHeldPreview = runtime.document.events
    XCTAssertThrowsError(
      try runtime.previewInventoryUsingCleanup(inventoryID: heldSource.id)
    ) { error in
      XCTAssertEqual((error as? MikroKhorosError)?.issue.code, "inventory.copy_in_use")
      XCTAssertEqual(
        (error as? MikroKhorosError)?.issue.details["object"],
        held.hash
      )
    }
    XCTAssertEqual(runtime.document.events, eventsBeforeHeldPreview)
    XCTAssertTrue(carrier.holdings.occupiedRoots.contains { $0 === held })
    XCTAssertTrue(runtime.harness.findObject(held.hash) === held)

    let nestedDeployment = try runtime.deployInventoryObject(
      nestedSource.id,
      at: Coordinate(x: 3, y: 3)
    )
    let nested = try XCTUnwrap(runtime.harness.findObject(nestedDeployment.snapshot.objectID))
    let nestedParent = try XCTUnwrap(nested.parentSpace)
    let nestedCoordinate = try XCTUnwrap(nested.coordinate)
    _ = try nestedParent.remove(at: nestedCoordinate)
    try carrier.backpack.container!.place(nested, at: Coordinate(x: 0, y: 0))

    let eventsBeforeNestedPreview = runtime.document.events
    XCTAssertThrowsError(
      try runtime.previewInventoryUsingCleanup(inventoryID: nestedSource.id)
    ) { error in
      XCTAssertEqual((error as? MikroKhorosError)?.issue.code, "inventory.copy_in_use")
      XCTAssertTrue(
        [held.hash, nested.hash].contains(
          (error as? MikroKhorosError)?.issue.details["object"]
        )
      )
    }
    XCTAssertEqual(runtime.document.events, eventsBeforeNestedPreview)
    XCTAssertTrue(carrier.backpack.walkContents().contains { $0 === nested })
    XCTAssertTrue(runtime.harness.findObject(nested.hash) === nested)
  }

  func testPublicProjectionOnlyCleanupOfActiveForkReplaysWithoutScopeMove() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let source = try source(in: fixture)
    let worldID = String(repeating: "e", count: 32)
    try addWorld(fixture, id: worldID, name: "Projection-only cleanup")
    let fork = try fixture.inventory.fork(id: source.id, worldID: worldID)
    let runtime = try testWorldRuntime(
      document: try WorldStore.load(from: worldURL(fixture, id: worldID)),
      inventory: fixture.inventory
    )
    _ = try runtime.deployInventoryObject(fork.id, at: Coordinate(x: 2, y: 2))
    let preview = try runtime.previewInventoryUsingCleanup(inventoryID: fork.id)
    XCTAssertEqual(preview.moveContext?.disposition, .removed)
    _ = try runtime.removeInventoryUsingData(
      inventoryID: fork.id,
      expected: preview
    )
    try saveWorld(runtime, in: fixture, id: worldID)

    let replayed = try WorldRuntime(
      document: try WorldStore.load(from: worldURL(fixture, id: worldID)),
      inventory: try freshInventory(fixture),
      treasuryAuthority: testTreasuryAuthorityState,
      productRoot: fixture.root
    )
    XCTAssertTrue(replayed.copies(inventoryID: fork.id).isEmpty)
    XCTAssertEqual(try replayed.inventory?.resolve(fork.id).scope, .world(worldID))
  }

  func testDestinationWorldMustExistInCatalogAndOnDisk() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let source = try source(in: fixture)
    let missing = String(repeating: "2", count: 32)
    let service = try InventoryScopeMoveService(
      inventory: fixture.inventory,
      root: fixture.root,
      secondConfirmationDelay: 0
    )

    XCTAssertThrowsError(try service.preview(id: source.id, to: .world(missing))) { error in
      XCTAssertEqual(
        (error as? MikroKhorosError)?.issue.code,
        "inventory.move_destination_missing"
      )
    }
    XCTAssertEqual(try fixture.inventory.resolve(source.id).scope, .general)
  }

  func testBoundSourceWorldMustBeRegisteredBeforeCleanup() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let source = try source(in: fixture)
    let unregisteredWorld = String(repeating: "9", count: 32)
    let worldsDirectory = fixture.root.appendingPathComponent("worlds", isDirectory: true)
    try FileManager.default.createDirectory(at: worldsDirectory, withIntermediateDirectories: true)
    let rogue = try testWorldRuntime(
      document: WorldDocument(worldID: unregisteredWorld, worldName: "Unregistered"),
      inventory: fixture.inventory
    )
    try WorldStore.save(
      rogue.document,
      to: worldURL(fixture, id: unregisteredWorld),
      maximumBytes: RuntimeLimits.defaults.maximumWorldBytes
    )
    _ = try fixture.inventory.move(id: source.id, to: .world(unregisteredWorld))

    let service = try InventoryScopeMoveService(
      inventory: fixture.inventory,
      root: fixture.root
    )
    XCTAssertThrowsError(try service.preview(id: source.id, to: .general)) { error in
      XCTAssertEqual(
        (error as? MikroKhorosError)?.issue.code,
        "inventory.move_source_world_missing"
      )
    }
    XCTAssertEqual(try fixture.inventory.resolve(source.id).scope, .world(unregisteredWorld))
  }

  func testDestinationWorldRejectsUnplannedExistingInstallation() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let source = try source(in: fixture)
    let destination = String(repeating: "3", count: 32)
    try addWorld(fixture, id: destination, name: "Contaminated destination")
    let destinationURL = fixture.root.appendingPathComponent("worlds/\(destination).json")
    let destinationDocument = try WorldStore.load(from: destinationURL)
    let runtime = try testWorldRuntime(document: destinationDocument, inventory: fixture.inventory)
    // Keep this as a direct General projection so it models an installation
    // written by the legacy workflow.  The current ordinary world path would
    // auto-fork and therefore is not destination contamination for `source`.
    // The world name resolves to the root container while bypassing the
    // canonical `world`/ID spelling used by the ordinary-install guard.
    _ = try runtime.deployInventoryObject(
      source.id,
      to: runtime.harness.world.name,
      at: Coordinate(x: 0, y: 0)
    )
    try WorldStore.save(
      runtime.document,
      to: destinationURL,
      maximumBytes: RuntimeLimits.defaults.maximumWorldBytes
    )

    let service = try InventoryScopeMoveService(inventory: fixture.inventory, root: fixture.root)
    XCTAssertThrowsError(try service.preview(id: source.id, to: .world(destination))) { error in
      XCTAssertEqual(
        (error as? MikroKhorosError)?.issue.code,
        "inventory.move_destination_contaminated"
      )
    }
  }

  func testDependentMoveRequiresTwoConfirmationsAndReplaysCleanupEvent() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let source = try source(in: fixture)
    let worldID = String(repeating: "b", count: 32)
    let fork = try fixture.inventory.fork(id: source.id, worldID: worldID)
    try addWorld(fixture, id: worldID, name: "Scope move world")
    let runtime = try testWorldRuntime(
      document: WorldDocument(worldID: worldID, worldName: "Scope move world"),
      inventory: fixture.inventory
    )
    XCTAssertEqual(runtime.harness.world.hash, worldID)
    try WorldStore.save(
      runtime.document,
      to: fixture.root.appendingPathComponent("worlds", isDirectory: true)
        .appendingPathComponent("\(worldID).json"),
      maximumBytes: RuntimeLimits.defaults.maximumWorldBytes
    )

    var clock = Date()
    let service = try InventoryScopeMoveService(
      inventory: fixture.inventory,
      root: fixture.root,
      now: { clock },
      secondConfirmationDelay: 5,
      confirmationLifetime: 30
    )
    let destination = String(repeating: "c", count: 32)
    try addWorld(fixture, id: destination, name: "New destination")
    let challenge = try service.beginMove(id: source.id, to: .world(destination))
    XCTAssertEqual(challenge.preview.dependentForkIDs, [fork.id])
    XCTAssertEqual(challenge.secondsUntilUnlocked(at: clock), 5)
    _ = try service.confirmFirst(token: challenge.token)
    XCTAssertThrowsError(
      try service.confirmSecond(token: challenge.token)
    ) { error in
      XCTAssertEqual(
        (error as? MikroKhorosError)?.issue.code,
        "inventory.move_confirmation_locked"
      )
    }

    clock = clock.addingTimeInterval(5)
    let result = try service.confirmSecond(token: challenge.token)
    XCTAssertEqual(result.movedObject.scope, .world(destination))
    XCTAssertEqual(result.deletedForkIDs, [fork.id])
    XCTAssertEqual(result.cleanedWorldIDs, [worldID])
    XCTAssertTrue(try fixture.inventory.resolve(fork.id, includeDeleted: true).deleted)
    let reloadedInventory = try InventoryStore(
      url: fixture.inventory.url,
      packageDirectory: fixture.inventory.packageDirectory,
      credentialStore: fixture.inventory.credentialStore,
      runtimeRegistry: .installedCLI()
    )
    let document = try WorldStore.load(
      from: fixture.root.appendingPathComponent("worlds", isDirectory: true)
        .appendingPathComponent("\(worldID).json")
    )
    let replayed = try WorldRuntime(
      document: document,
      inventory: reloadedInventory,
      treasuryAuthority: testTreasuryAuthorityState,
      productRoot: fixture.root
    )
    XCTAssertTrue(
      replayed.document.events.contains { event in
        guard case .inventoryUsingDataRemoved(let record) = event else { return false }
        return record.worldID == worldID && record.inventoryObjectID == fork.id
      }
    )
  }

  func testMoveConfirmationExpiresAndCannotBeReused() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let source = try source(in: fixture)
    let destination = String(repeating: "f", count: 32)
    try addWorld(fixture, id: destination, name: "Expiry destination")
    var clock = Date()
    let service = try InventoryScopeMoveService(
      inventory: fixture.inventory,
      root: fixture.root,
      now: { clock },
      secondConfirmationDelay: 0,
      confirmationLifetime: 10
    )
    let challenge = try service.beginMove(
      id: source.id,
      to: .world(destination)
    )
    _ = try service.confirmFirst(token: challenge.token)
    clock = clock.addingTimeInterval(11)
    XCTAssertThrowsError(try service.confirmSecond(token: challenge.token)) { error in
      XCTAssertEqual(
        (error as? MikroKhorosError)?.issue.code,
        "inventory.move_confirmation_expired"
      )
    }
    XCTAssertFalse(service.hasPendingChallenge)
  }

  func testOlderWorldCleanupReplaysAfterSuccessiveMovesAndLaterTombstone() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let source = try source(in: fixture)
    let worldA = String(repeating: "6", count: 32)
    let worldB = String(repeating: "7", count: 32)
    let worldC = String(repeating: "8", count: 32)
    try addWorld(fixture, id: worldA, name: "A")
    try addWorld(fixture, id: worldB, name: "B")
    try addWorld(fixture, id: worldC, name: "C")
    _ = try fixture.inventory.move(id: source.id, to: .world(worldA))

    let runtimeA = try testWorldRuntime(
      document: try WorldStore.load(from: worldURL(fixture, id: worldA)),
      inventory: fixture.inventory
    )
    _ = try runtimeA.deployInventoryObject(source.id, at: Coordinate(x: 2, y: 2))
    try saveWorld(runtimeA, in: fixture, id: worldA)

    let serviceAB = try InventoryScopeMoveService(
      inventory: fixture.inventory,
      root: fixture.root,
      secondConfirmationDelay: 0
    )
    _ = try confirmMove(serviceAB, id: source.id, to: .world(worldB))
    XCTAssertEqual(try fixture.inventory.resolve(source.id).scope, .world(worldB))

    // The second move has no material in B, but still writes an explicit
    // empty cleanup event for the active source.  This exercises replay of
    // both projections after the source has moved a second time.
    let serviceBC = try InventoryScopeMoveService(
      inventory: fixture.inventory,
      root: fixture.root,
      secondConfirmationDelay: 0
    )
    let secondPreview = try serviceBC.preview(id: source.id, to: .world(worldC))
    XCTAssertEqual(secondPreview.affectedWorldIDs, [worldB])
    XCTAssertTrue(secondPreview.impacts.allSatisfy { $0.cleanup.isEmpty })
    _ = try serviceBC.move(id: source.id, to: .world(worldC))
    _ = try fixture.inventory.delete(id: source.id)

    let finalInventory = try freshInventory(fixture)
    let replayedA = try WorldRuntime(
      document: try WorldStore.load(from: worldURL(fixture, id: worldA)),
      inventory: finalInventory,
      treasuryAuthority: testTreasuryAuthorityState,
      productRoot: fixture.root
    )
    XCTAssertTrue(replayedA.copies(inventoryID: source.id).isEmpty)
    XCTAssertTrue(
      replayedA.document.events.contains { event in
        guard case .inventoryUsingDataRemoved(let record) = event else { return false }
        return record.moveContext?.moveFromScope == .world(worldA)
          && record.moveContext?.moveToScope == .world(worldB)
      }
    )
    let replayedB = try WorldRuntime(
      document: try WorldStore.load(from: worldURL(fixture, id: worldB)),
      inventory: finalInventory,
      treasuryAuthority: testTreasuryAuthorityState,
      productRoot: fixture.root
    )
    XCTAssertTrue(
      replayedB.document.events.contains { event in
        guard case .inventoryUsingDataRemoved(let record) = event else { return false }
        return record.moveContext?.moveFromScope == .world(worldB)
          && record.moveContext?.moveToScope == .world(worldC)
      }
    )
  }

  func testCleanupReplayRejectsTamperedIdentitySet() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let worldID = String(repeating: "d", count: 32)
    let invalid = WorldInventoryUsingCleanupRecord(
      worldID: worldID,
      inventoryObjectID: String(repeating: "e", count: 32),
      rootObjectIDs: ["not-an-identity"]
    )
    var document = WorldDocument(worldID: worldID, worldName: "Tampered")
    document.events = [.inventoryUsingDataRemoved(record: invalid)]
    XCTAssertThrowsError(
      try WorldRuntime(
        document: document,
        inventory: fixture.inventory,
        treasuryAuthority: testTreasuryAuthorityState,
        productRoot: fixture.root
      )
    ) { error in
      XCTAssertEqual((error as? MikroKhorosError)?.issue.code, "world.persistence_failed")
    }
  }

  func testCleanupReplayRejectsDuplicateExplicitEmptyEventIdentity() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let source = try source(in: fixture)
    let worldID = String(repeating: "4", count: 32)
    try addWorld(fixture, id: worldID, name: "Duplicate cleanup")
    _ = try fixture.inventory.move(id: source.id, to: .world(worldID))
    let worldURL = fixture.root.appendingPathComponent("worlds/\(worldID).json")
    let base = try WorldStore.load(from: worldURL)
    let runtime = try testWorldRuntime(document: base, inventory: fixture.inventory)
    let record = try runtime.previewInventoryUsingCleanup(inventoryID: source.id).record
    var document = runtime.document
    document.events = [
      .inventoryUsingDataRemoved(record: record),
      .inventoryUsingDataRemoved(record: record),
    ]

    XCTAssertThrowsError(
      try WorldRuntime(
        document: document,
        inventory: fixture.inventory,
        productRoot: fixture.root
      )
    ) { error in
      XCTAssertEqual((error as? MikroKhorosError)?.issue.code, "world.persistence_failed")
    }
  }

  func testCleanupDecoderRejectsReorderedIdentityArrays() throws {
    let worldID = String(repeating: "5", count: 32)
    let objectID = String(repeating: "6", count: 32)
    let payload: [String: Any] = [
      "worldID": worldID,
      "inventoryObjectID": objectID,
      "rootObjectIDs": [String(repeating: "b", count: 32), String(repeating: "a", count: 32)],
      "concreteObjectIDs": [],
      "listenerObjectIDs": [],
      "restockRuleIDs": [],
      "restockNotificationIDs": [],
      "reportIDs": [],
    ]
    let data = try JSONSerialization.data(withJSONObject: payload)
    XCTAssertThrowsError(
      try JSONDecoder().decode(WorldInventoryUsingCleanupRecord.self, from: data)
    )
  }
}
