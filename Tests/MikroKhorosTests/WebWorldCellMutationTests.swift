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
import MikroKhoros
import MikroKhorosServices
import MikroKhorosWeb
import XCTest

final class WebWorldCellMutationTests: XCTestCase {
  private struct Fixture {
    let root: URL
    let layout: ProductLayout
    let router: KhorosWebRouter
    let worldID: String
    let sourceID: String
    let port: Int
  }

  func testSourceOptionsAndAddUseDedicatedWorldCellService() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }

    let options = try route(
      fixture,
      values: [
        "action": "source_options",
        "world_id": fixture.worldID,
      ]
    )
    XCTAssertEqual(options.statusCode, 200)
    let optionsJSON = try jsonObject(options)
    XCTAssertEqual(optionsJSON["state"] as? String, "source_options")
    XCTAssertEqual(optionsJSON["world_id"] as? String, fixture.worldID)
    let sources = try XCTUnwrap(optionsJSON["sources"] as? [[String: Any]])
    XCTAssertTrue(sources.contains { $0["id"] as? String == fixture.sourceID })
    XCTAssertTrue(sources.contains { $0["scope"] as? String == "general" })

    let preview = try route(
      fixture,
      values: [
        "action": "add_preview",
        "source_id": fixture.sourceID,
        "world_id": fixture.worldID,
        "x": 3,
        "y": -2,
      ]
    )
    XCTAssertEqual(preview.statusCode, 200)
    let previewJSON = try jsonObject(preview)
    XCTAssertEqual(previewJSON["state"] as? String, "add_preview")
    XCTAssertEqual(previewJSON["source_id"] as? String, fixture.sourceID)
    XCTAssertEqual(previewJSON["x"] as? Int, 3)
    XCTAssertEqual(previewJSON["y"] as? Int, -2)
    XCTAssertEqual(previewJSON["will_create_world_source"] as? Bool, true)

    let added = try route(
      fixture,
      values: [
        "action": "add",
        "source_id": fixture.sourceID,
        "world_id": fixture.worldID,
        "x": 3,
        "y": -2,
      ]
    )
    XCTAssertEqual(added.statusCode, 201)
    let addedJSON = try jsonObject(added)
    XCTAssertEqual(addedJSON["state"] as? String, "added")
    XCTAssertEqual(addedJSON["world_id"] as? String, fixture.worldID)
    let installedSourceID = try XCTUnwrap(addedJSON["source_id"] as? String)
    XCTAssertTrue(InventoryIdentity.isValid(installedSourceID))
    XCTAssertNotEqual(installedSourceID, fixture.sourceID)
    let inventory = try InventoryStore(
      url: fixture.layout.inventoryURL,
      packageDirectory: fixture.layout.packagesDirectoryURL,
      runtimeRegistry: .installedCLI()
    )
    let installedSource = try inventory.resolve(installedSourceID)
    XCTAssertEqual(installedSource.worldBinding?.worldID, fixture.worldID)
    XCTAssertNotNil(addedJSON["object_id"] as? String)
    XCTAssertEqual(addedJSON["actual_x"] as? Int, 3)
    XCTAssertEqual(addedJSON["actual_y"] as? Int, -2)
  }

  func testLeafDeleteUsesExactObjectAndDoesNotDeleteInventorySource() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }

    let added = try route(
      fixture,
      values: [
        "action": "add",
        "source_id": fixture.sourceID,
        "world_id": fixture.worldID,
        "x": 1,
        "y": 1,
      ]
    )
    let objectID = try XCTUnwrap(try jsonObject(added)["object_id"] as? String)

    let preview = try route(
      fixture,
      values: [
        "action": "delete_preview",
        "object_id": objectID,
        "world_id": fixture.worldID,
      ]
    )
    XCTAssertEqual(preview.statusCode, 200)
    let previewJSON = try jsonObject(preview)
    XCTAssertEqual(previewJSON["state"] as? String, "delete_preview")
    XCTAssertEqual(previewJSON["object_id"] as? String, objectID)
    XCTAssertEqual(previewJSON["requires_two_confirmations"] as? Bool, false)
    XCTAssertEqual(previewJSON["affected_object_count"] as? Int, 1)

    let deleted = try route(
      fixture,
      values: [
        "action": "delete",
        "object_id": objectID,
        "world_id": fixture.worldID,
      ]
    )
    XCTAssertEqual(deleted.statusCode, 200)
    XCTAssertEqual(try jsonObject(deleted)["state"] as? String, "completed")

    let inventory = try InventoryStore(
      url: fixture.layout.inventoryURL,
      packageDirectory: fixture.layout.packagesDirectoryURL,
      runtimeRegistry: .installedCLI()
    )
    XCTAssertFalse(try inventory.resolve(fixture.sourceID).deleted)
    let missing = try route(
      fixture,
      values: [
        "action": "delete_preview",
        "object_id": objectID,
        "world_id": fixture.worldID,
      ]
    )
    XCTAssertEqual(missing.statusCode, 404)
  }

  func testWorldCellEndpointUsesExactLoopbackAndStrictBody() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }

    let wrongOrigin = fixture.router.route(
      KhorosWebRequest(
        method: "POST",
        uri: "/api/v1/world/cell",
        headers: [
          "host": ["127.0.0.1:\(fixture.port)"],
          "origin": ["http://127.0.0.1:\(fixture.port + 1)"],
          "content-type": ["application/json"],
        ],
        body: try json([
          "action": "source_options",
          "world_id": fixture.worldID,
        ])
      )
    )
    XCTAssertEqual(wrongOrigin.statusCode, 400)

    let unknown = try route(
      fixture,
      values: [
        "action": "source_options",
        "world_id": fixture.worldID,
        "unexpected": true,
      ]
    )
    XCTAssertEqual(unknown.statusCode, 400)
    XCTAssertEqual(unknown.body, Data(#"{"error":"request_rejected"}"#.utf8))
  }

  func testBothInventoryAndCellOptionsReachTheLastSourceWithProductionLimits() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let inventory = try InventoryStore(
      url: fixture.layout.inventoryURL, packageDirectory: fixture.layout.packagesDirectoryURL,
      runtimeRegistry: .installedCLI())
    let base = try inventory.resolve(fixture.sourceID)
    var seed = inventory.document
    for index in 1...512 {
      seed.objects.append(
        InventoryObjectRecord(
          name: "Local source \(index)", packageID: base.packageID,
          packageVersion: base.packageVersion, packageHash: base.packageHash))
    }
    try inventory.restoreDocument(seed)
    func options(_ offset: Int) throws -> [String: Any] {
      let response = try route(
        fixture,
        values: [
          "action": "source_options", "world_id": fixture.worldID, "offset": offset,
        ])
      XCTAssertEqual(response.statusCode, 200)
      return try jsonObject(response)
    }
    var observed: [String] = []
    for offset in [0, 256, 512] {
      let result = try options(offset)
      let page = try XCTUnwrap(result["page"] as? [String: Int])
      XCTAssertEqual(page["offset"], offset)
      XCTAssertEqual(page["limit"], 256)
      let sources = try XCTUnwrap(result["sources"] as? [[String: Any]])
      observed += sources.compactMap { $0["id"] as? String }
      if offset == 512 {
        XCTAssertNil(page["nextOffset"])
        XCTAssertEqual(observed.count, page["total"])
      } else {
        XCTAssertEqual(sources.count, 256)
        XCTAssertEqual(page["nextOffset"], offset + 256)
      }
    }
    XCTAssertEqual(observed.count, Set(observed).count)
    XCTAssertTrue(Set(seed.objects.map(\.id)).isSubset(of: Set(observed)))
    let projection = WebProjectionService(layout: fixture.layout)
    let first = try projection.inventory()
    XCTAssertEqual(first.page?.nextOffset, 512)
    let second = try projection.inventory(request: .init(offset: 512))
    let last = try XCTUnwrap(second.sources.last)
    XCTAssertEqual(try projection.inventory(request: .init(focus: last.id)).page?.offset, 512)
    let beyond = try XCTUnwrap(observed.last)
    let add: [String: Any] = [
      "action": "add", "world_id": fixture.worldID, "source_id": beyond, "x": 4, "y": 1,
    ]
    for invalid: Any in [-1, true, "256", 1.25] {
      XCTAssertEqual(
        try route(
          fixture,
          values: [
            "action": "source_options", "world_id": fixture.worldID, "offset": invalid,
          ]
        ).statusCode, 400)
    }
    XCTAssertEqual(
      try route(fixture, values: add.merging(["offset": 512]) { _, new in new }).statusCode, 400)
    let added = try route(fixture, values: add)
    XCTAssertEqual(added.statusCode, 201)
    let forkID = try XCTUnwrap(try jsonObject(added)["source_id"] as? String)
    let reopened = try InventoryStore(
      url: fixture.layout.inventoryURL, packageDirectory: fixture.layout.packagesDirectoryURL,
      runtimeRegistry: .installedCLI())
    let fork = try reopened.resolve(forkID)
    XCTAssertEqual(fork.worldBinding?.worldID, fixture.worldID)
    XCTAssertEqual(fork.forkProvenance?.parentInventoryObjectID, beyond)
  }

  func testBackpackSourceIsHiddenAndDirectAddIsRejected() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }

    // source_options is also the bootstrap boundary for a direct test router,
    // so the complete General catalog is present before we inspect it.
    let options = try route(
      fixture,
      values: [
        "action": "source_options",
        "world_id": fixture.worldID,
      ]
    )
    XCTAssertEqual(options.statusCode, 200)
    let optionsJSON = try jsonObject(options)
    let sources = try XCTUnwrap(optionsJSON["sources"] as? [[String: Any]])
    let backpackID = FirstPartyPackageCatalog.builtInSourceID(
      for: FirstPartyPackageID.backpack
    )
    XCTAssertFalse(sources.contains { $0["id"] as? String == backpackID })

    let backpackAdd = try route(
      fixture,
      values: [
        "action": "add_preview",
        "source_id": backpackID,
        "world_id": fixture.worldID,
        "x": 0,
        "y": 0,
      ]
    )
    XCTAssertEqual(backpackAdd.statusCode, 409)
    XCTAssertEqual(
      try jsonObject(backpackAdd)["error"] as? String,
      "object.fixed_agent_attachment"
    )
  }

  private func fixture() throws -> Fixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "mikrokhoros-web-world-cell-\(UUID().uuidString)",
      isDirectory: true
    )
    let layout = ProductLayout(canonicalRoot: root)
    let inventory = try InventoryStore(
      url: layout.inventoryURL,
      packageDirectory: layout.packagesDirectoryURL,
      credentialStore: FileCredentialStore(directory: layout.credentialsDirectoryURL),
      runtimeRegistry: .installedCLI()
    )
    let manifest = try ObjectPackageManifest(
      id: "web.world.cell.fixture",
      version: "1.0.0",
      displayName: "Web World cell fixture",
      installation: PackageInstallationPolicy(
        onInstall: .createInventoryObject,
        additionalInventoryObjects: .allow
      ),
      object: DeclarativeObjectDefinition(
        type: "web.world.cell.fixture.object",
        name: "web World cell fixture",
        state: [:]
      ),
      management: ObjectManagementInterface()
    )
    let source = try XCTUnwrap(
      inventory.install(data: JSONEncoder().encode(manifest)).inventoryObject
    )
    let worldID = String(repeating: "b", count: 32)
    let document = WorldDocument(worldID: worldID, worldName: "Web World cell")
    let runtime = try WorldRuntime(
      document: document,
      inventory: inventory,
      treasuryAuthority: testTreasuryAuthorityState,
      productRoot: root
    )
    try WorldStore.save(runtime.document, to: try layout.worldURL(for: worldID))
    let catalog = try WorldCatalogStore(url: layout.catalogURL)
    _ = try catalog.register(document: runtime.document)
    try catalog.save()
    let port = 43_260
    let router = KhorosWebRouter(projection: WorldProjectionService(layout: layout))
    router.setEndpoint(port: port)
    return Fixture(
      root: root,
      layout: layout,
      router: router,
      worldID: worldID,
      sourceID: source.id,
      port: port
    )
  }

  private func route(
    _ fixture: Fixture,
    values: [String: Any]
  ) throws -> KhorosWebResponse {
    fixture.router.route(
      KhorosWebRequest(
        method: "POST",
        uri: "/api/v1/world/cell",
        headers: [
          "host": ["127.0.0.1:\(fixture.port)"],
          "origin": ["http://127.0.0.1:\(fixture.port)"],
          "content-type": ["application/json"],
        ],
        body: try json(values)
      )
    )
  }

  private func json(_ values: [String: Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])
  }

  private func jsonObject(_ response: KhorosWebResponse) throws -> [String: Any] {
    try XCTUnwrap(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
  }
}
