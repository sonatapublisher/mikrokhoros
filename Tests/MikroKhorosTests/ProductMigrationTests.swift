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

final class ProductMigrationTests: XCTestCase {
  private func temporaryRoot(_ label: String = "product-migration") -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(
      "mikrokhoros-\(label)-\(UUID().uuidString)",
      isDirectory: true
    )
  }

  private func writeJSON<T: Encodable>(_ value: T, to url: URL) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    let data = try encoder.encode(value)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try data.write(to: url, options: [.atomic])
  }

  private func schemaVersion(at url: URL) throws -> Int {
    let object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
    )
    return try XCTUnwrap(object["schemaVersion"] as? Int)
  }

  private func makeLegacyProduct() throws -> (ProductLayout, String) {
    let root = temporaryRoot()
    let layout = ProductLayout(canonicalRoot: root)
    // A persisted world must carry the signed credit checkpoint expected by
    // the authoritative runtime.  Use the same verify-only-compatible test
    // authority as the rest of the world fixtures rather than constructing a
    // bare document that would be rejected as an unverifiable economy.
    let world = try testWorldRuntime(
      document: WorldDocument(worldName: "legacy world")
    ).document
    let worldURL = try layout.worldURL(for: world.worldID)
    try writeJSON(world, to: worldURL)

    var legacyWorld = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(contentsOf: worldURL)) as? [String: Any]
    )
    legacyWorld["schemaVersion"] = 8
    try JSONSerialization.data(withJSONObject: legacyWorld, options: [.sortedKeys])
      .write(to: worldURL, options: [.atomic])

    let catalog = try WorldCatalogStore(
      url: layout.catalogURL,
      maximumBytes: RuntimeLimits.defaults.maximumWorldBytes
    )
    try catalog.register(document: world, makeCurrent: true)
    try catalog.save()

    // The current decoder keeps the legacy records lossless in memory and
    // marks this file as pending. The migration boundary, not this fixture,
    // is responsible for changing the persisted envelope to schema 5.
    try writeJSON(
      InventoryDocument(schemaVersion: InventoryDocument.lastLegacySchemaVersion),
      to: layout.inventoryURL)
    return (layout, world.worldID)
  }

  func testMigrationAtomicallyUpgradesAllRegisteredLegacyDocuments() throws {
    let (layout, worldID) = try makeLegacyProduct()
    defer { try? FileManager.default.removeItem(at: layout.canonicalRoot) }

    let result = try ProductMigrationService(layout: layout).migrate()

    XCTAssertEqual(result.inventorySourceSchemaVersion, InventoryDocument.lastLegacySchemaVersion)
    XCTAssertEqual(result.migratedWorldIDs, [worldID])
    XCTAssertEqual(result.validatedWorldIDs, [worldID])
    XCTAssertTrue(result.didMigrate)
    XCTAssertEqual(
      try schemaVersion(at: layout.inventoryURL), InventoryDocument.currentSchemaVersion)
    XCTAssertEqual(
      try schemaVersion(at: layout.worldURL(for: worldID)),
      WorldDocument.currentSchemaVersion
    )
    XCTAssertTrue(
      (try? FileManager.default.contentsOfDirectory(
        at: layout.canonicalRoot.appendingPathComponent("transactions", isDirectory: true),
        includingPropertiesForKeys: nil
      ))?.isEmpty != false
    )
  }

  func testSessionRecoversThenMigratesThenBootstrapsBeforeAuthoritativeRead() throws {
    let (layout, worldID) = try makeLegacyProduct()
    defer { try? FileManager.default.removeItem(at: layout.canonicalRoot) }

    // Leave a prepared transaction behind with a current-looking Inventory
    // file. Startup recovery must restore the legacy bytes before migration
    // reads the file; otherwise the migration result would depend on a stale
    // post-crash write.
    let transaction = try ProductStateTransaction.begin(
      targets: [layout.inventoryURL],
      root: layout.canonicalRoot
    )
    try writeJSON(InventoryDocument(), to: layout.inventoryURL)
    withExtendedLifetime(transaction) {}

    let session = try PersistentProductApplicationSession(layout: layout)
    let sources = try session.withAuthoritativeRead { context in
      try context.inventoryStore().generalObjects()
    }

    XCTAssertEqual(sources.count, FirstPartyPackageID.all.count)
    XCTAssertEqual(Set(sources.map(\.packageID)), Set(FirstPartyPackageID.all))
    XCTAssertEqual(
      try schemaVersion(at: layout.inventoryURL), InventoryDocument.currentSchemaVersion)
    XCTAssertEqual(
      try schemaVersion(at: layout.worldURL(for: worldID)),
      WorldDocument.currentSchemaVersion
    )
  }

  func testReadContextRejectsLegacySchemaWithoutWritingIt() throws {
    let (layout, _) = try makeLegacyProduct()
    defer { try? FileManager.default.removeItem(at: layout.canonicalRoot) }
    let before = try Data(contentsOf: layout.inventoryURL, options: [.mappedIfSafe])

    XCTAssertThrowsError(
      try ProductReadContext(
        layout: layout,
        acquisitionTimeout: 1,
        retryInterval: 0.01
      )
    )
    XCTAssertEqual(
      try Data(contentsOf: layout.inventoryURL, options: [.mappedIfSafe]),
      before,
      "a read context must not persist schema migration as a read side effect"
    )
    XCTAssertEqual(
      try schemaVersion(at: layout.inventoryURL), InventoryDocument.lastLegacySchemaVersion)
  }

  func testMigrationDoesNotWriteWhenRegisteredWorldFailsValidation() throws {
    let (layout, _) = try makeLegacyProduct()
    defer { try? FileManager.default.removeItem(at: layout.canonicalRoot) }
    let beforeInventory = try Data(contentsOf: layout.inventoryURL, options: [.mappedIfSafe])

    // Corrupt the legacy world before the transaction is opened. The service
    // must validate all world graphs first, so Inventory remains untouched.
    let worldURL = layout.worldsDirectoryURL
      .appendingPathComponent(
        try XCTUnwrap(
          (try WorldCatalogStore(url: layout.catalogURL)).allWorlds().first?.id
        ),
        isDirectory: false
      )
      .appendingPathExtension("json")
    try Data("{not-json".utf8).write(to: worldURL, options: [.atomic])

    XCTAssertThrowsError(try ProductMigrationService(layout: layout).migrate())
    XCTAssertEqual(
      try Data(contentsOf: layout.inventoryURL, options: [.mappedIfSafe]),
      beforeInventory
    )
    XCTAssertEqual(
      try schemaVersion(at: layout.inventoryURL), InventoryDocument.lastLegacySchemaVersion)
  }
}
