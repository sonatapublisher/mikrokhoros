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

final class OwnedChildLineageTests: XCTestCase {
  private struct Fixture {
    let root: URL
    let inventory: InventoryStore
    let runtime: WorldRuntime
  }

  private func fixture() throws -> Fixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "mikrokhoros-owned-child-lineage-\(UUID().uuidString)",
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
    return Fixture(
      root: root,
      inventory: inventory,
      runtime: try testWorldRuntime(inventory: inventory)
    )
  }

  private func applyDefaultKhoros(to fixture: Fixture) throws -> WorldTemplateApplicationRecord {
    let service = WorldTemplateService()
    let plan = try service.preflight(
      templateID: "default-khoros",
      inventory: fixture.inventory,
      runtime: fixture.runtime
    )
    _ = try service.apply(plan, inventory: fixture.inventory, runtime: fixture.runtime)
    return try XCTUnwrap(fixture.runtime.document.templateApplications.first)
  }

  func testBuiltInOwnedChildrenUseStableNodeLineageAndReplayExactly() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let application = try applyDefaultKhoros(to: fixture)
    let expected: [(packageID: String, nodeKey: String, type: String)] = [
      (FirstPartyPackageID.objectiveBoard, "index", "objective-index.object"),
      (FirstPartyPackageID.library, "catalog", "library-catalog.object"),
      (FirstPartyPackageID.warehouse, "directory", "warehouse-directory.object"),
      (FirstPartyPackageID.marketplace, "merchant", "merchant.object"),
    ]

    for entry in expected {
      let deployment = try XCTUnwrap(
        application.deployments.first { $0.snapshot.manifest.id == entry.packageID }
      )
      let root = try XCTUnwrap(fixture.runtime.harness.findObject(deployment.snapshot.objectID))
      let childSnapshot = try XCTUnwrap(
        deployment.snapshot.ownedObjects.first { $0.localID == entry.nodeKey }
      )
      let child = try XCTUnwrap(fixture.runtime.harness.findObject(childSnapshot.objectID))
      let rootLineage = try XCTUnwrap(root.lineage)
      let childLineage = try XCTUnwrap(child.lineage)

      XCTAssertEqual(root.typeName, deployment.snapshot.manifest.object.type)
      XCTAssertEqual(rootLineage.definitionID, entry.packageID)
      XCTAssertEqual(rootLineage.definitionNodeKey, "root")
      XCTAssertEqual(child.typeName, entry.type)
      XCTAssertEqual(childLineage.definitionID, rootLineage.definitionID)
      XCTAssertEqual(childLineage.definitionNodeKey, entry.nodeKey)
      XCTAssertEqual(childLineage.packageID, rootLineage.packageID)
      XCTAssertEqual(childLineage.packageVersion, rootLineage.packageVersion)
      XCTAssertEqual(childLineage.packageHash, rootLineage.packageHash)
      XCTAssertEqual(childLineage.inventoryObjectID, rootLineage.inventoryObjectID)
      XCTAssertEqual(childLineage.inventoryRevision, rootLineage.inventoryRevision)
      XCTAssertEqual(childLineage.deploymentID, rootLineage.deploymentID)
      XCTAssertEqual(
        childLineage.materializationOperationID, rootLineage.materializationOperationID)
      XCTAssertEqual(child.parentSpace?.owner.hash, root.hash)
      XCTAssertEqual(child.coordinate, childSnapshot.coordinate)
    }

    let encoded = try JSONEncoder().encode(fixture.runtime.document)
    let decoded = try JSONDecoder().decode(WorldDocument.self, from: encoded)
    let restored = try testWorldRuntime(document: decoded, inventory: fixture.inventory)
    for deployment in application.deployments {
      let originalRoot = try XCTUnwrap(
        fixture.runtime.harness.findObject(deployment.snapshot.objectID))
      let restoredRoot = try XCTUnwrap(restored.harness.findObject(deployment.snapshot.objectID))
      XCTAssertEqual(restoredRoot.lineage, originalRoot.lineage)
      for childSnapshot in deployment.snapshot.ownedObjects {
        let originalChild = try XCTUnwrap(
          fixture.runtime.harness.findObject(childSnapshot.objectID))
        let restoredChild = try XCTUnwrap(restored.harness.findObject(childSnapshot.objectID))
        XCTAssertEqual(restoredChild.lineage, originalChild.lineage)
        XCTAssertEqual(restoredChild.parentSpace?.owner.hash, restoredRoot.hash)
      }
    }
  }

  func testReplayRejectsForgedOwnedNodeKeyOrParent() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let application = try applyDefaultKhoros(to: fixture)
    let deployment = try XCTUnwrap(
      application.deployments.first { $0.snapshot.manifest.id == FirstPartyPackageID.library }
    )
    let child = try XCTUnwrap(deployment.snapshot.ownedObjects.first)

    let forgedNode = try replacing(
      deployment: deployment,
      child: OwnedObjectDeploymentSnapshot(
        localID: "forged-node",
        objectID: child.objectID,
        parentObjectID: child.parentObjectID,
        coordinate: child.coordinate,
        definition: child.definition,
        privateState: child.privateState,
        currentDurability: child.currentDurability,
        pickupLock: child.pickupLock
      ),
      in: fixture.runtime.document
    )
    XCTAssertThrowsError(try testWorldRuntime(document: forgedNode, inventory: fixture.inventory))

    let forgedParent = try replacing(
      deployment: deployment,
      child: OwnedObjectDeploymentSnapshot(
        localID: child.localID,
        objectID: child.objectID,
        parentObjectID: String(repeating: "a", count: 32),
        coordinate: child.coordinate,
        definition: child.definition,
        privateState: child.privateState,
        currentDurability: child.currentDurability,
        pickupLock: child.pickupLock
      ),
      in: fixture.runtime.document
    )
    XCTAssertThrowsError(try testWorldRuntime(document: forgedParent, inventory: fixture.inventory))
  }

  private func replacing(
    deployment target: ObjectDeploymentRecord,
    child: OwnedObjectDeploymentSnapshot,
    in document: WorldDocument
  ) throws -> WorldDocument {
    var result = document
    var found = false
    for index in result.events.indices {
      guard case .worldTemplateApplied(var record) = result.events[index] else { continue }
      guard
        let deploymentIndex = record.deployments.firstIndex(where: {
          $0.snapshot.lineage.deploymentID == target.snapshot.lineage.deploymentID
        })
      else { continue }
      var snapshotChildren = record.deployments[deploymentIndex].snapshot.ownedObjects
      guard let childIndex = snapshotChildren.firstIndex(where: { $0.objectID == child.objectID })
      else {
        continue
      }
      snapshotChildren[childIndex] = child
      let original = record.deployments[deploymentIndex]
      let snapshot = original.snapshot
      let replacedSnapshot = ObjectDeploymentSnapshot(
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
        lineage: snapshot.lineage,
        ownedObjects: snapshotChildren
      )
      var deployments = record.deployments
      deployments[deploymentIndex] = ObjectDeploymentRecord(
        snapshot: replacedSnapshot,
        destinationObjectID: original.destinationObjectID,
        requestedCoordinate: original.requestedCoordinate,
        actualCoordinate: original.actualCoordinate,
        adapted: original.adapted
      )
      record = WorldTemplateApplicationRecord(
        id: record.id,
        templateID: record.templateID,
        templateVersion: record.templateVersion,
        templateContentHash: record.templateContentHash,
        appliedAt: record.appliedAt,
        deployments: deployments,
        inactiveRootObjectIDs: record.inactiveRootObjectIDs
      )
      result.events[index] = .worldTemplateApplied(record: record)
      found = true
      break
    }
    guard found else {
      throw NSError(domain: "OwnedChildLineageTests", code: 1)
    }
    return result
  }
}
