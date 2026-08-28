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

final class WorldCellMutationTests: XCTestCase {
  private struct Fixture {
    let root: URL
    let inventory: InventoryStore
    let worldID: String
    let worldURL: URL
  }

  private func makeFixture() throws -> Fixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "mikrokhoros-world-cell-tests-\(UUID().uuidString)",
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
    let worldID = String(repeating: "a", count: 32)
    let worldURL = root.appendingPathComponent("worlds", isDirectory: true)
      .appendingPathComponent("\(worldID).json", isDirectory: false)
    let runtime = try testWorldRuntime(
      document: WorldDocument(worldID: worldID, worldName: "Cell test"),
      inventory: inventory
    )
    try WorldStore.save(
      runtime.document,
      to: worldURL,
      maximumBytes: RuntimeLimits.defaults.maximumWorldBytes
    )
    let catalog = try WorldCatalogStore(
      url: root.appendingPathComponent("worlds/index.json"),
      maximumBytes: RuntimeLimits.defaults.maximumWorldBytes
    )
    _ = try catalog.register(document: runtime.document)
    try catalog.save()
    return Fixture(root: root, inventory: inventory, worldID: worldID, worldURL: worldURL)
  }

  private func installSource(in fixture: Fixture) throws -> InventoryObjectRecord {
    let manifest = try ObjectPackageManifest(
      id: "world.cell.test",
      version: "1.0.0",
      displayName: "Cell object",
      installation: PackageInstallationPolicy(
        onInstall: .createInventoryObject,
        additionalInventoryObjects: .allow
      ),
      object: DeclarativeObjectDefinition(
        type: "world.cell.test.object",
        name: "Cell object",
        state: [:]
      ),
      management: ObjectManagementInterface()
    )
    let result = try fixture.inventory.install(data: JSONEncoder().encode(manifest))
    return try XCTUnwrap(result.inventoryObject)
  }

  func testSourceOptionsPutExistingWorldSourcesBeforeGeneral() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let source = try installSource(in: fixture)
    let fork = try fixture.inventory.fork(
      id: source.id,
      worldID: fixture.worldID,
      persist: true
    )
    let service = try WorldCellMutationService(
      inventory: fixture.inventory,
      root: fixture.root
    )

    let options = try service.sourceOptions(for: fixture.worldID)
    XCTAssertEqual(options.map(\.id), [fork.id, source.id])
    XCTAssertEqual(options.first?.scope, .world(fixture.worldID))
    XCTAssertEqual(options.last?.scope, .general)
  }

  func testCellMutationRejectsAWorldFileMissingFromTheCatalog() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let catalog = try WorldCatalogStore(
      url: fixture.root.appendingPathComponent("worlds/index.json")
    )
    _ = try catalog.remove(fixture.worldID)
    try catalog.save()
    let source = try installSource(in: fixture)
    let service = try WorldCellMutationService(
      inventory: fixture.inventory,
      root: fixture.root
    )

    XCTAssertThrowsError(try service.sourceOptions(for: fixture.worldID)) { error in
      XCTAssertEqual(
        (error as? MikroKhorosError)?.issue.code,
        "world.cell_world_not_registered"
      )
    }
    XCTAssertThrowsError(
      try service.previewAdd(
        sourceID: source.id,
        worldID: fixture.worldID,
        at: Coordinate(x: 1, y: 1)
      )
    ) { error in
      XCTAssertEqual(
        (error as? MikroKhorosError)?.issue.code,
        "world.cell_world_not_registered"
      )
    }
  }

  func testGeneralAddCreatesOneWorldSourceAndPersistsAtomically() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let source = try installSource(in: fixture)
    let service = try WorldCellMutationService(
      inventory: fixture.inventory,
      root: fixture.root
    )

    let preview = try service.previewAdd(
      sourceID: source.id,
      worldID: fixture.worldID,
      at: Coordinate(x: 2, y: 3)
    )
    XCTAssertTrue(preview.willCreateWorldSource)
    let deployment = try service.add(
      sourceID: source.id,
      worldID: fixture.worldID,
      at: Coordinate(x: 2, y: 3)
    )

    let reopenedInventory = try InventoryStore(
      url: fixture.inventory.url,
      packageDirectory: fixture.inventory.packageDirectory,
      credentialStore: fixture.inventory.credentialStore,
      runtimeRegistry: .installedCLI()
    )
    let forks = try reopenedInventory.forks(of: source.id, in: fixture.worldID)
    XCTAssertEqual(forks.count, 1)
    XCTAssertEqual(deployment.snapshot.lineage.inventoryObjectID, forks[0].id)
    let reopenedWorld = try testWorldRuntime(
      document: WorldStore.load(from: fixture.worldURL),
      inventory: reopenedInventory
    )
    XCTAssertNotNil(reopenedWorld.harness.findObject(deployment.snapshot.objectID))
  }

  func testLeafDeleteRemovesExactInstanceButRetainsInventorySource() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let source = try installSource(in: fixture)
    let service = try WorldCellMutationService(
      inventory: fixture.inventory,
      root: fixture.root
    )
    let deployment = try service.add(
      sourceID: source.id,
      worldID: fixture.worldID,
      at: Coordinate(x: 4, y: 5)
    )
    let result = try service.delete(
      worldID: fixture.worldID,
      objectID: deployment.snapshot.objectID
    )

    XCTAssertEqual(result.preview.affectedObjectIDs, [deployment.snapshot.objectID])
    let reopenedWorld = try testWorldRuntime(
      document: WorldStore.load(from: fixture.worldURL),
      inventory: fixture.inventory
    )
    XCTAssertNil(reopenedWorld.harness.findObject(deployment.snapshot.objectID))
    XCTAssertEqual(try fixture.inventory.resolve(source.id).id, source.id)
  }

  func testFixedBackpackCannotProduceCellDeletionPreview() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    _ = try fixture.inventory.ensureBuiltInSources()
    let runtime = try testWorldRuntime(
      document: WorldDocument(worldID: fixture.worldID, worldName: "Cell test"),
      inventory: fixture.inventory
    )
    let agent = try runtime.createAgent(name: "cell-agent")
    _ = try runtime.addAgent(agent)
    let backpackSource = try XCTUnwrap(
      fixture.inventory.generalObjects().first {
        $0.packageID == FirstPartyPackageID.backpack
      }
    )

    let service = try WorldCellMutationService(
      inventory: fixture.inventory,
      root: fixture.root
    )
    XCTAssertThrowsError(
      try runtime.previewWorldCellDeletion(objectID: agent.backpack.hash)
    ) { error in
      XCTAssertEqual(
        error as? WorldCellMutationError,
        .fixedBackpackAttachment(agent.hash)
      )
    }
    XCTAssertFalse(
      try service.sourceOptions(for: fixture.worldID).contains(where: {
        $0.id == backpackSource.id
      }),
      "the fixed Backpack attachment must not appear in the World-cell source selector"
    )

    XCTAssertThrowsError(
      try service.previewAdd(
        sourceID: backpackSource.id,
        worldID: fixture.worldID,
        at: Coordinate(x: 2, y: 2)
      )
    ) { error in
      XCTAssertEqual((error as? MikroKhorosError)?.issue.code, "object.fixed_agent_attachment")
    }
    XCTAssertThrowsError(
      try service.add(
        sourceID: backpackSource.id,
        worldID: fixture.worldID,
        at: Coordinate(x: 2, y: 2)
      )
    ) { error in
      XCTAssertEqual((error as? MikroKhorosError)?.issue.code, "object.fixed_agent_attachment")
    }
  }
}
