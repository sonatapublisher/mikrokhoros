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
import MikroKhorosDomain
import MikroKhorosTemplates
import XCTest

@testable import MikroKhoros
@testable import MikroKhorosServices

final class UserTemplateProductIntegrationTests: XCTestCase {
  func testCreateAndApplyUserTemplateUsesExactCapturedWorldComposition() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "mikrokhoros-user-template-product-\(UUID().uuidString)",
      isDirectory: true
    )
    defer { try? FileManager.default.removeItem(at: root) }

    let layout = ProductLayout(canonicalRoot: root)
    let worldCreation = WorldCreationService(layout: layout)
    let sourceWorld = try worldCreation.createBareWorld(name: "Template source")
    let configuration = try ConfigurationStore.load(from: layout.configurationURL)
    let inventory = try InventoryStore(
      url: layout.inventoryURL,
      packageDirectory: layout.packagesDirectoryURL,
      limits: configuration.runtime,
      runtimeRegistry: .installedCLI()
    )
    let sourceWorldURL = try layout.worldURL(for: sourceWorld.id)
    let sourceDocument = try WorldStore.load(
      from: sourceWorldURL,
      maximumBytes: configuration.runtime.maximumWorldBytes
    )
    let sourceRuntime = try WorldRuntime(
      document: sourceDocument,
      configuration: configuration,
      inventory: inventory,
      treasuryAuthority: nil,
      productRoot: root
    )
    let pencil = try XCTUnwrap(
      inventory.generalObjects().first { $0.packageID == FirstPartyPackageID.pencil }
    )
    _ = try inventory.grant(
      id: pencil.id,
      capabilities: pencil.requestedCapabilities
    )
    _ = try sourceRuntime.deployInventoryObject(
      pencil.id,
      at: Coordinate(x: 4, y: 4),
      persistInventorySource: true
    )
    try WorldStore.save(
      sourceRuntime.document,
      to: sourceWorldURL,
      maximumBytes: configuration.runtime.maximumWorldBytes
    )

    let productTemplates = PersistentWorldTemplateProductService(layout: layout)
    let request = CreateUserWorldTemplateRequest(
      worldID: WorldID(sourceWorld.id),
      templateID: TemplateID("captured-pencil-world"),
      displayName: "Captured pencil world"
    )
    let created = try productTemplates.create(request)
    XCTAssertEqual(created.record.id, request.templateID)
    XCTAssertTrue(
      try productTemplates.choices().contains { choice in
        choice.id == request.templateID
          && choice.origin == .user
      }
    )

    let selection = WorldTemplateSelection.user(
      id: created.record.id,
      version: created.record.version,
      contentHash: created.record.contentHash
    )
    let copiedWorld = try worldCreation.createWorld(
      name: "Copied template world",
      selection: selection
    )
    let copiedWorldURL = try layout.worldURL(for: copiedWorld.id)
    let copiedDocument = try WorldStore.load(
      from: copiedWorldURL,
      maximumBytes: configuration.runtime.maximumWorldBytes
    )
    XCTAssertTrue(
      copiedDocument.events.contains { event in
        if case .objectDeployed = event { return true }
        return false
      }
    )
    let copiedInventory = try InventoryStore(
      url: layout.inventoryURL,
      packageDirectory: layout.packagesDirectoryURL,
      limits: configuration.runtime,
      runtimeRegistry: .installedCLI()
    )
    let copiedSources = try copiedInventory.worldObjects(worldID: copiedWorld.id)
    XCTAssertEqual(copiedSources.count, 1)
    XCTAssertEqual(copiedSources.first?.forkProvenance?.parentInventoryObjectID, pencil.id)

    let copiedRuntime = try WorldRuntime(
      document: copiedDocument,
      configuration: configuration,
      inventory: copiedInventory,
      treasuryAuthority: nil,
      productRoot: root
    )
    let concretePencils = copiedRuntime.harness.objects.filter {
      $0.lineage?.packageID == FirstPartyPackageID.pencil
    }
    XCTAssertEqual(concretePencils.count, 1)
    XCTAssertEqual(concretePencils.first?.coordinate, Coordinate(x: 4, y: 4))
  }

  func testLegacySnapshotUsesDistinctContainerSpaceIDsForNestedObjects() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "mikrokhoros-user-template-converter-\(UUID().uuidString)",
      isDirectory: true
    )
    defer { try? FileManager.default.removeItem(at: root) }

    let inventory = try InventoryStore(
      url: root.appendingPathComponent("inventory.json"),
      packageDirectory: root.appendingPathComponent("packages", isDirectory: true),
      credentialStore: FileCredentialStore(
        directory: root.appendingPathComponent("credentials", isDirectory: true)
      ),
      runtimeRegistry: .installedCLI()
    )
    let manifest = try ObjectPackageManifest(
      id: "org.example.nested-template",
      version: "1.0.0",
      displayName: "Nested template",
      installation: PackageInstallationPolicy(onInstall: .createInventoryObject),
      object: DeclarativeObjectDefinition(
        type: "cabinet.object",
        name: "cabinet",
        container: true
      ),
      ownedObjects: [
        try DeclarativeOwnedObjectDefinition(
          id: "drawer",
          coordinate: Coordinate(x: 1, y: 0),
          object: DeclarativeObjectDefinition(
            type: "drawer.object",
            name: "drawer",
            container: true
          )
        ),
        try DeclarativeOwnedObjectDefinition(
          id: "note",
          parent: "drawer",
          coordinate: Coordinate(x: 2, y: 0),
          object: DeclarativeObjectDefinition(type: "note.object", name: "note")
        ),
      ]
    )
    let source = try XCTUnwrap(
      inventory.install(data: JSONEncoder().encode(manifest)).inventoryObject
    )
    let runtime = try testWorldRuntime(inventory: inventory)
    let deployment = try runtime.deployInventoryObject(
      source.id,
      at: Coordinate(x: 8, y: 8)
    )
    let rootObject = try XCTUnwrap(runtime.harness.findObject(deployment.snapshot.objectID))
    let drawer = try XCTUnwrap(rootObject.container?.object(at: Coordinate(x: 1, y: 0)))
    let note = try XCTUnwrap(drawer.container?.object(at: Coordinate(x: 2, y: 0)))

    let snapshot = try LegacyWorldTemplateSnapshotConverter().snapshot(
      runtime: runtime,
      inventory: inventory
    )
    let rootSnapshot = try XCTUnwrap(
      snapshot.objects.first { $0.instance.id.rawValue == rootObject.hash }
    )
    let drawerSnapshot = try XCTUnwrap(
      snapshot.objects.first { $0.instance.id.rawValue == drawer.hash }
    )
    let noteSnapshot = try XCTUnwrap(
      snapshot.objects.first { $0.instance.id.rawValue == note.hash }
    )

    XCTAssertEqual(
      rootSnapshot.instance.location,
      .space(
        spaceID: MikroKhorosDomain.SpaceID("world-space"),
        coordinate: MikroKhorosDomain.Coordinate(x: 8, y: 8)
      )
    )
    XCTAssertEqual(
      drawerSnapshot.instance.location,
      .space(
        spaceID: MikroKhorosDomain.SpaceID("container:\(rootObject.hash)"),
        coordinate: MikroKhorosDomain.Coordinate(x: 1, y: 0)
      )
    )
    XCTAssertEqual(
      noteSnapshot.instance.location,
      .space(
        spaceID: MikroKhorosDomain.SpaceID("container:\(drawer.hash)"),
        coordinate: MikroKhorosDomain.Coordinate(x: 2, y: 0)
      )
    )
    XCTAssertNotEqual(
      drawerSnapshot.instance.location,
      noteSnapshot.instance.location
    )
  }
}
