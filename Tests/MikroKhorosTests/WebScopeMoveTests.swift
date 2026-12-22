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
@testable import MikroKhorosServices
@testable import MikroKhorosWeb

final class WebScopeMoveTests: XCTestCase {
  private struct Fixture {
    let root: URL
    let layout: ProductLayout
    let inventory: InventoryStore
    let source: InventoryObjectRecord
    let worldID: String
    let port: Int
    let router: KhorosWebRouter
  }

  func testHarmlessMovePreviewsThenExecutesWithoutConfirmation() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }

    let preview = try route(
      fixture,
      action: "preview",
      objectID: fixture.source.id,
      destination: fixture.worldID
    )
    XCTAssertEqual(preview.statusCode, 200)
    let previewObject = try jsonObject(preview)
    XCTAssertEqual(previewObject["state"] as? String, "preview")
    XCTAssertEqual(previewObject["requires_confirmation"] as? Bool, false)
    XCTAssertEqual(previewObject["dependent_duplicate_count"] as? Int, 0)
    XCTAssertEqual(previewObject["concrete_object_count"] as? Int, 0)

    let completed = try route(
      fixture,
      action: "begin",
      objectID: fixture.source.id,
      destination: fixture.worldID
    )
    XCTAssertEqual(completed.statusCode, 200)
    let completedObject = try jsonObject(completed)
    XCTAssertEqual(completedObject["state"] as? String, "completed")
    XCTAssertEqual(completedObject["to"] as? String, fixture.worldID)
    XCTAssertEqual(completedObject["moved_object_id"] as? String, fixture.source.id)

    let reloadedInventory = try InventoryStore(
      url: fixture.layout.inventoryURL,
      packageDirectory: fixture.layout.packagesDirectoryURL,
      credentialStore: FileCredentialStore(directory: fixture.layout.credentialsDirectoryURL),
      runtimeRegistry: .installedCLI()
    )
    XCTAssertEqual(
      try reloadedInventory.resolve(fixture.source.id).scope,
      .world(fixture.worldID)
    )
  }

  func testDestructiveMoveUsesTwoStepStateAndCancelClearsChallenge() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }

    // A direct world-bound source with one concrete installation is a real
    // destructive move: the world projection must be removed before the
    // source can return to General.
    let fork = try fixture.inventory.fork(
      id: fixture.source.id,
      worldID: fixture.worldID
    )
    let worldURL = try fixture.layout.worldURL(for: fixture.worldID)
    let runtime = try WorldRuntime(
      document: try WorldStore.load(from: worldURL),
      inventory: fixture.inventory,
      treasuryAuthority: testTreasuryAuthorityState,
      productRoot: fixture.root
    )
    _ = try runtime.deployInventoryObject(
      fork.id,
      at: Coordinate(x: 2, y: 2)
    )
    try WorldStore.save(runtime.document, to: worldURL)

    let preview = try route(
      fixture,
      action: "preview",
      objectID: fork.id,
      destination: "general"
    )
    XCTAssertEqual(preview.statusCode, 200)
    let previewObject = try jsonObject(preview)
    XCTAssertEqual(previewObject["state"] as? String, "preview")
    XCTAssertEqual(previewObject["requires_confirmation"] as? Bool, true)
    XCTAssertEqual(previewObject["affected_world_count"] as? Int, 1)
    XCTAssertEqual(previewObject["concrete_object_count"] as? Int, 1)

    let awaiting = try route(
      fixture,
      action: "begin",
      objectID: fork.id,
      destination: "general"
    )
    XCTAssertEqual(awaiting.statusCode, 200)
    let awaitingObject = try jsonObject(awaiting)
    XCTAssertEqual(awaitingObject["state"] as? String, "awaiting_first_confirmation")
    let token = try XCTUnwrap(awaitingObject["token"] as? String)
    XCTAssertGreaterThanOrEqual(awaitingObject["seconds_until_expiry"] as? Int ?? 0, 5)

    let first = try route(fixture, action: "confirm_first", token: token)
    XCTAssertEqual(first.statusCode, 200)
    let firstObject = try jsonObject(first)
    XCTAssertEqual(firstObject["state"] as? String, "waiting_for_second_confirmation")
    XCTAssertEqual(firstObject["token"] as? String, token)
    XCTAssertGreaterThanOrEqual(firstObject["seconds_until_unlock"] as? Int ?? 0, 4)

    let cancelled = try route(fixture, action: "cancel", token: token)
    XCTAssertEqual(cancelled.statusCode, 200)
    XCTAssertEqual(try jsonObject(cancelled)["state"] as? String, "cancelled")

    let lateConfirmation = try route(fixture, action: "confirm_second", token: token)
    XCTAssertEqual(lateConfirmation.statusCode, 409)
    XCTAssertEqual(
      try jsonObject(lateConfirmation)["error"] as? String,
      "inventory.move_confirmation_required"
    )
  }

  func testScopeMoveRejectsWrongOriginAndUnknownBodyKeys() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }

    let wrongOrigin = fixture.router.route(
      request(
        fixture,
        body: try json([
          "action": "preview",
          "object_id": fixture.source.id,
          "to": fixture.worldID,
        ]),
        headers: ["origin": ["http://127.0.0.1:(fixture.port + 1)"]]
      )
    )
    XCTAssertEqual(wrongOrigin.statusCode, 400)

    let unknownKey = fixture.router.route(
      request(
        fixture,
        body: try json([
          "action": "preview",
          "object_id": fixture.source.id,
          "to": fixture.worldID,
          "unexpected": true,
        ])
      )
    )
    XCTAssertEqual(unknownKey.statusCode, 400)
  }

  func testShippedAssetContainsDedicatedScopeMoveSurface() throws {
    let asset = try XCTUnwrap(WebAssetStore().asset(for: "/app.js"))
    let source = try XCTUnwrap(String(data: asset.data, encoding: .utf8))
    XCTAssertTrue(source.contains("/api/v1/inventory/scope-move"))
    XCTAssertTrue(source.contains("\"worldID\", \"worldTemplateID\", \"inventoryScope\""))
    XCTAssertTrue(source.contains("Confirm first"))
    XCTAssertTrue(source.contains("Final confirmation unlocks in"))
    XCTAssertTrue(source.contains("General"))
    XCTAssertTrue(source.contains("Install in World"))
    XCTAssertTrue(source.contains("Install object…"))
    XCTAssertTrue(source.contains("NATIVE_ACTION_CANDIDATES.deploySource"))
    XCTAssertTrue(source.contains("Duplicate remains an explicit operation"))
    XCTAssertTrue(source.contains("credentialSource"))
    XCTAssertTrue(source.contains("Use from General"))
    XCTAssertTrue(source.contains("Cleared here"))
  }

  private func fixture() throws -> Fixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "mikrokhoros-web-scope-move-(UUID().uuidString)",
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
      id: "web.scope.move.fixture",
      version: "1.0.0",
      displayName: "Web scope move fixture",
      installation: PackageInstallationPolicy(
        onInstall: .createInventoryObject,
        additionalInventoryObjects: .allow
      ),
      object: DeclarativeObjectDefinition(
        type: "web.scope.move.fixture.object",
        name: "web scope move fixture",
        state: [:]
      ),
      management: ObjectManagementInterface()
    )
    let source = try XCTUnwrap(
      inventory.install(data: JSONEncoder().encode(manifest)).inventoryObject
    )
    let worldID = String(repeating: "a", count: 32)
    try FileManager.default.createDirectory(
      at: layout.worldsDirectoryURL,
      withIntermediateDirectories: true
    )
    let document = WorldDocument(worldID: worldID, worldName: "Web scope move world")
    let runtime = try WorldRuntime(
      document: document,
      inventory: inventory,
      treasuryAuthority: testTreasuryAuthorityState,
      productRoot: root
    )
    let worldURL = try layout.worldURL(for: worldID)
    try WorldStore.save(runtime.document, to: worldURL)
    let catalog = try WorldCatalogStore(url: layout.catalogURL)
    _ = try catalog.register(document: runtime.document)
    try catalog.save()
    let port = 43_200
    let router = KhorosWebRouter(projection: WorldProjectionService(layout: layout))
    router.setEndpoint(port: port)
    return Fixture(
      root: root,
      layout: layout,
      inventory: inventory,
      source: source,
      worldID: worldID,
      port: port,
      router: router
    )
  }

  private func route(
    _ fixture: Fixture,
    action: String,
    objectID: String? = nil,
    destination: String? = nil,
    token: String? = nil
  ) throws -> KhorosWebResponse {
    var values: [String: Any] = ["action": action]
    if let objectID { values["object_id"] = objectID }
    if let destination { values["to"] = destination }
    if let token { values["token"] = token }
    return fixture.router.route(
      request(fixture, body: try json(values))
    )
  }

  private func request(
    _ fixture: Fixture,
    body: Data,
    headers extraHeaders: [String: [String]] = [:]
  ) -> KhorosWebRequest {
    var headers = [
      "host": ["127.0.0.1:\(fixture.port)"],
      "origin": ["http://127.0.0.1:\(fixture.port)"],
      "content-type": ["application/json"],
    ]
    for (key, values) in extraHeaders { headers[key] = values }
    return KhorosWebRequest(
      method: "POST",
      uri: "/api/v1/inventory/scope-move",
      headers: headers,
      body: body
    )
  }

  private func json(_ values: [String: Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])
  }

  private func jsonObject(_ response: KhorosWebResponse) throws -> [String: Any] {
    try XCTUnwrap(
      JSONSerialization.jsonObject(with: response.body) as? [String: Any]
    )
  }
}
