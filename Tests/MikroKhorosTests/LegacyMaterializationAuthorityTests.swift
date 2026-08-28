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

/// Regression coverage for the compatibility facade's materialization boundary.
/// These tests intentionally exercise the public legacy WorldRuntime surface:
/// production code may retain the facade, but a current persisted world may not
/// silently accept an object that has no verified source/definition/event proof.
final class LegacyMaterializationAuthorityTests: XCTestCase {
  private struct Fixture {
    let root: URL
    let inventory: InventoryStore
  }

  private func fixture() throws -> Fixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "mikrokhoros-legacy-authority-\(UUID().uuidString)",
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
    let manifest = try ObjectPackageManifest(
      id: "org.mikrokhoros.legacy-authority-test",
      version: "1.0.0",
      displayName: "Legacy authority test object",
      installation: PackageInstallationPolicy(onInstall: .createInventoryObject),
      object: try DeclarativeObjectDefinition(
        type: "legacy-authority-test.object",
        name: "legacy authority test object",
        state: ["created": .bool(true)]
      )
    )
    let result = try inventory.install(data: JSONEncoder().encode(manifest))
    guard result.inventoryObject != nil else {
      throw MikroKhorosError.persistence("the test package did not create an Inventory source")
    }
    return Fixture(root: root, inventory: inventory)
  }

  private func deployedPencil(
    in fixture: Fixture,
    at coordinate: Coordinate = Coordinate(x: 4, y: 4)
  ) throws -> (WorldRuntime, ObjectDeploymentRecord) {
    let runtime = try testWorldRuntime(inventory: fixture.inventory)
    let source = try XCTUnwrap(
      fixture.inventory.allInventoryObjects().first(where: {
        $0.packageID == "org.mikrokhoros.legacy-authority-test"
      })
    )
    let deployment = try runtime.deployInventoryObject(source.id, at: coordinate)
    return (runtime, deployment)
  }

  func testOrdinaryInstallAndExplicitDuplicateKeepMaterializationReason() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }

    let (runtime, ordinary) = try deployedPencil(in: fixture)
    XCTAssertEqual(ordinary.snapshot.lineage.materializationReason, .humanInstall)

    let sourceID = try XCTUnwrap(
      fixture.inventory.allInventoryObjects().first(where: {
        $0.packageID == "org.mikrokhoros.legacy-authority-test" && $0.forkProvenance == nil
      })?.id
    )
    let duplicateSource = try fixture.inventory.fork(
      id: sourceID,
      worldID: runtime.harness.world.hash,
      name: "Duplicate pencil"
    )
    XCTAssertNotEqual(sourceID, duplicateSource.id)
    let duplicate = try runtime.deployInventoryObject(
      duplicateSource.id,
      at: Coordinate(x: 5, y: 4)
    )
    XCTAssertEqual(duplicate.snapshot.lineage.materializationReason, .explicitDuplicate)
    XCTAssertNotEqual(
      ordinary.snapshot.lineage.materializationOperationID,
      duplicate.snapshot.lineage.materializationOperationID
    )
    try runtime.validateInventoryArtifacts()
  }

  func testBootstrapSeedsGeneralWhenOnlyWorldProjectionExists() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }

    _ = try fixture.inventory.ensureBuiltInSources()
    let builtIn = try XCTUnwrap(
      fixture.inventory.document.objects.first(where: {
        $0.packageID == FirstPartyPackageID.eye && $0.worldBinding == nil
      })
    )
    var worldProjection = builtIn
    worldProjection.worldBinding = InventoryWorldBinding(
      worldID: String(repeating: "a", count: 32)
    )
    worldProjection.deleted = true

    var document = fixture.inventory.document
    document.objects.removeAll { $0.id == builtIn.id }
    document.objects.append(worldProjection)
    try fixture.inventory.restoreDocument(document, persist: false)

    let sources = try fixture.inventory.ensureBuiltInSources()
    XCTAssertEqual(
      sources.filter {
        $0.packageID == FirstPartyPackageID.eye
          && $0.worldBinding == nil
          && !$0.deleted
      }.count,
      1,
      "a world-bound/tombstoned projection must not hide its General source"
    )
    XCTAssertEqual(
      sources.filter { $0.packageID == FirstPartyPackageID.eye }.count,
      1,
      "the deleted world projection is not part of the live source projection"
    )
    XCTAssertTrue(
      fixture.inventory.document.objects.contains(where: {
        $0.id == worldProjection.id
          && $0.worldBinding?.worldID == worldProjection.worldBinding?.worldID
          && $0.deleted
      })
    )
  }

  func testBootstrapRevivesTombstonedGeneralEvenWhenWorldDuplicateRemains() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }

    _ = try fixture.inventory.ensureBuiltInSources()
    let general = try XCTUnwrap(
      fixture.inventory.generalObjects().first {
        $0.packageID == FirstPartyPackageID.eye
      }
    )
    let worldID = String(repeating: "d", count: 32)
    let worldDuplicate = try fixture.inventory.fork(
      id: general.id,
      worldID: worldID,
      persist: true
    )
    let tombstonedGeneral = try fixture.inventory.delete(id: general.id)
    XCTAssertTrue(tombstonedGeneral.deleted)
    XCTAssertTrue(worldDuplicate.worldBinding?.worldID == worldID)

    let bootstrapped = try fixture.inventory.ensureBuiltInSources()
    let activeGeneral = try XCTUnwrap(
      bootstrapped.first {
        $0.id == general.id
          && $0.packageID == FirstPartyPackageID.eye
          && $0.worldBinding == nil
          && $0.forkProvenance == nil
          && !$0.deleted
      }
    )
    XCTAssertGreaterThan(activeGeneral.revision, general.revision)
    XCTAssertTrue(
      fixture.inventory.document.objects.contains {
        $0.id == worldDuplicate.id
          && $0.worldBinding?.worldID == worldID
          && $0.deleted == false
      }
    )
    XCTAssertEqual(
      fixture.inventory.generalObjects().filter { $0.packageID == FirstPartyPackageID.eye }.count,
      1,
      "a world duplicate must not become the General source"
    )
    let afterRevival = fixture.inventory.document
    let secondBootstrap = try fixture.inventory.ensureBuiltInSources()
    XCTAssertEqual(
      secondBootstrap.first(where: { $0.id == general.id })?.revision, activeGeneral.revision)
    XCTAssertEqual(
      fixture.inventory.document,
      afterRevival,
      "reviving a required General source must remain idempotent"
    )
  }

  func testBackpackCannotBeCreatedForkedOrDeployedAsWorldObject() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }

    _ = try fixture.inventory.ensureBuiltInSources()
    let backpack = try XCTUnwrap(
      fixture.inventory.generalObjects().first {
        $0.packageID == FirstPartyPackageID.backpack
      }
    )
    let worldID = String(repeating: "b", count: 32)
    XCTAssertThrowsError(
      try fixture.inventory.create(
        packageID: backpack.packageID,
        version: backpack.packageVersion
      )
    ) { error in
      XCTAssertEqual((error as? MikroKhorosError)?.issue.code, "object.fixed_agent_attachment")
    }
    XCTAssertThrowsError(
      try fixture.inventory.fork(id: backpack.id, worldID: worldID)
    ) { error in
      XCTAssertEqual((error as? MikroKhorosError)?.issue.code, "object.fixed_agent_attachment")
    }
    XCTAssertThrowsError(
      try fixture.inventory.createTemplateSource(
        packageID: backpack.packageID,
        version: backpack.packageVersion,
        name: "Backpack template source",
        folderID: InventoryFolderIdentity.rootID,
        provenance: InventoryTemplateSourceProvenance(
          templateID: "legacy-authority-template",
          templateVersion: "1.0.0",
          componentKey: "backpack"
        )
      )
    ) { error in
      XCTAssertEqual((error as? MikroKhorosError)?.issue.code, "object.fixed_agent_attachment")
    }

    let runtime = try testWorldRuntime(
      document: WorldDocument(worldID: worldID, worldName: "Backpack guard"),
      inventory: fixture.inventory
    )
    XCTAssertThrowsError(
      try runtime.deployInventoryObject(backpack.id)
    ) { error in
      XCTAssertEqual((error as? MikroKhorosError)?.issue.code, "object.fixed_agent_attachment")
    }
  }

  func testCurrentSchemaRejectsDeploymentWithMissingMaterializationEvidence() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let (runtime, _) = try deployedPencil(in: fixture)

    let encoded = try JSONSerialization.jsonObject(
      with: JSONEncoder().encode(runtime.document)
    )
    let withoutEvidence = removeMaterializationReason(from: encoded)
    let data = try JSONSerialization.data(withJSONObject: withoutEvidence, options: [.sortedKeys])
    XCTAssertThrowsError(try JSONDecoder().decode(WorldDocument.self, from: data)) { error in
      XCTAssertEqual((error as? MikroKhorosError)?.issue.code, "world.persistence_failed")
    }
  }

  func testSchemaEightDeploymentReceivesDeterministicLegacyMigrationEvidence() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let (runtime, deployment) = try deployedPencil(in: fixture)

    let encodedDocument = try JSONSerialization.jsonObject(
      with: JSONEncoder().encode(runtime.document)
    )
    var encoded = try XCTUnwrap(
      removeMaterializationReason(from: encodedDocument) as? [String: Any]
    )
    encoded["schemaVersion"] = WorldDocument.currentSchemaVersion - 1
    let legacyData = try JSONSerialization.data(withJSONObject: encoded, options: [.sortedKeys])
    let migrated = try JSONDecoder().decode(WorldDocument.self, from: legacyData)
    XCTAssertEqual(migrated.schemaVersion, WorldDocument.currentSchemaVersion)
    let migratedDeployment = try XCTUnwrap(
      migrated.events.compactMap { event -> ObjectDeploymentRecord? in
        guard case .objectDeployed(let record) = event,
          record.snapshot.objectID == deployment.snapshot.objectID
        else { return nil }
        return record
      }.first
    )
    XCTAssertEqual(
      migratedDeployment.snapshot.lineage.materializationReason,
      .legacyMigration
    )
    XCTAssertEqual(migratedDeployment.snapshot.objectID, deployment.snapshot.objectID)
    XCTAssertEqual(
      migratedDeployment.snapshot.lineage.materializationOperationID,
      deployment.snapshot.lineage.materializationOperationID
    )
    let restored = try testWorldRuntime(document: migrated, inventory: fixture.inventory)
    XCTAssertNotNil(restored.harness.findObject(deployment.snapshot.objectID))
  }

  func testCurrentRuntimeRejectsVisibleSourceLessObject() throws {
    let runtime = try testWorldRuntime()
    let rogue = try MikroObject(
      typeName: "rogue.object",
      name: "rogue",
      summary: "A fixture with no source or materialization evidence"
    )
    XCTAssertNoThrow(try runtime.validateInventoryArtifacts())
    XCTAssertThrowsError(
      try runtime.harness.place(rogue, at: Coordinate(x: 4, y: 4))
    ) { error in
      XCTAssertEqual((error as? MikroKhorosError)?.issue.code, "world.persistence_failed")
    }
  }

  func testGeneratedChildrenCarryDistinctNodeAndOperationEvidenceAcrossReplay() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }

    let templateService = WorldTemplateService()
    let runtime = try testWorldRuntime(inventory: fixture.inventory)
    let templatePlan = try templateService.preflight(
      templateID: "default-khoros",
      inventory: fixture.inventory,
      runtime: runtime
    )
    _ = try templateService.apply(templatePlan, inventory: fixture.inventory, runtime: runtime)

    let objective = try runtime.postObjective(
      title: "Lineage check",
      body: "Generated children must remain ordinary materialized objects."
    )
    let document = try runtime.addLibraryDocument(
      title: "Lineage source",
      sourceURL: "https://example.com/source",
      content: "Generated object lineage."
    )

    let generated: [(MikroObject, String, String)] = [
      (objective, "generated.objective", "post"),
      (document, "generated.document", "add-document"),
    ]
    for (object, nodeKey, actionID) in generated {
      let childLineage = try XCTUnwrap(object.lineage)
      let parent = try XCTUnwrap(object.parentSpace?.owner)
      let parentLineage = try XCTUnwrap(parent.lineage)
      XCTAssertEqual(childLineage.definitionNodeKey, nodeKey)
      XCTAssertNotEqual(childLineage.deploymentID, parentLineage.deploymentID)
      XCTAssertNotEqual(
        childLineage.materializationOperationID,
        parentLineage.materializationOperationID
      )
      guard case .objectOperation(let parentID, let operation) = childLineage.materializationReason
      else {
        return XCTFail("generated \(nodeKey) did not retain an object-operation reason")
      }
      XCTAssertEqual(parentID, parent.hash)
      XCTAssertEqual(operation, actionID)
    }

    let restored = try testWorldRuntime(document: runtime.document, inventory: fixture.inventory)
    for (object, nodeKey, _) in generated {
      let restoredObject = try XCTUnwrap(restored.harness.findObject(object.hash))
      XCTAssertEqual(restoredObject.lineage, object.lineage)
      XCTAssertEqual(restoredObject.lineage?.definitionNodeKey, nodeKey)
    }
  }

  func testTamperedDeploymentLineageIsRejectedOnReload() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let (runtime, deployment) = try deployedPencil(in: fixture)
    let lineage = deployment.snapshot.lineage
    let forgedLineage = ObjectLineage(
      packageID: lineage.packageID,
      packageVersion: lineage.packageVersion,
      packageHash: String(repeating: "0", count: 64),
      inventoryObjectID: lineage.inventoryObjectID,
      inventoryRevision: lineage.inventoryRevision,
      deploymentID: lineage.deploymentID,
      restockRuleID: lineage.restockRuleID,
      worldTemplate: lineage.worldTemplate,
      definitionID: lineage.definitionID,
      definitionNodeKey: lineage.definitionNodeKey,
      materializationOperationID: lineage.materializationOperationID,
      materializationReason: lineage.materializationReason,
      provisioning: lineage.provisioning
    )
    let snapshot = deployment.snapshot
    let forgedSnapshot = ObjectDeploymentSnapshot(
      manifest: snapshot.manifest,
      runtimeAdapterID: snapshot.runtimeAdapterID,
      runtimeAdapterVersion: snapshot.runtimeAdapterVersion,
      objectID: snapshot.objectID,
      name: snapshot.name,
      configuration: snapshot.configuration,
      credentialHandles: snapshot.credentialHandles,
      privateState: snapshot.privateState,
      currentDurability: snapshot.currentDurability,
      instanceRevision: snapshot.instanceRevision,
      pickupLock: snapshot.pickupLock,
      capturedCapabilities: snapshot.capturedCapabilities,
      lineage: forgedLineage,
      ownedObjects: snapshot.ownedObjects
    )
    let forgedRecord = ObjectDeploymentRecord(
      snapshot: forgedSnapshot,
      destinationObjectID: deployment.destinationObjectID,
      requestedCoordinate: deployment.requestedCoordinate,
      actualCoordinate: deployment.actualCoordinate,
      adapted: deployment.adapted
    )
    var forgedDocument = runtime.document
    forgedDocument.events = forgedDocument.events.map { event in
      guard case .objectDeployed(let record) = event,
        record.snapshot.objectID == deployment.snapshot.objectID
      else { return event }
      return .objectDeployed(record: forgedRecord)
    }
    XCTAssertThrowsError(
      try testWorldRuntime(document: forgedDocument, inventory: fixture.inventory)
    ) { error in
      XCTAssertEqual((error as? MikroKhorosError)?.issue.code, "world.persistence_failed")
    }
  }

  private func removeMaterializationReason(from value: Any) -> Any {
    if var dictionary = value as? [String: Any] {
      if var lineage = dictionary["lineage"] as? [String: Any] {
        lineage.removeValue(forKey: "materializationReason")
        dictionary["lineage"] = lineage
      }
      for key in dictionary.keys {
        guard let child = dictionary[key] else { continue }
        dictionary[key] = removeMaterializationReason(from: child)
      }
      return dictionary
    }
    if let array = value as? [Any] {
      return array.map(removeMaterializationReason(from:))
    }
    return value
  }
}
