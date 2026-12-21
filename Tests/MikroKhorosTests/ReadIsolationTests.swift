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
import MikroKhorosServices
import MikroKhorosTemplates
import XCTest

@testable import MikroKhoros

final class ReadIsolationTests: XCTestCase {
  private func layout() -> ProductLayout {
    ProductLayout(
      canonicalRoot: FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("read-isolation-\(UUID().uuidString)", isDirectory: true))
  }

  func testMissingCorruptLegacyAndMisidentifiedSiblingDoNotHideHealthyWorldOrInventory() throws {
    let layout = layout()
    defer { try? FileManager.default.removeItem(at: layout.canonicalRoot) }
    let creation = WorldCreationService(layout: layout)
    let a = try creation.createBareWorld(name: "Study A")
    let b = try creation.createBareWorld(name: "Study B")
    let url = try layout.worldURL(for: b.id)
    let healthy = try Data(contentsOf: layout.worldURL(for: a.id))
    var legacy = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    legacy["schemaVersion"] = 8
    let legacyBytes = try JSONSerialization.data(withJSONObject: legacy)
    for sample in [nil, Data("{".utf8), legacyBytes, healthy] {
      if let sample {
        try sample.write(to: url, options: .atomic)
      } else {
        try FileManager.default.removeItem(at: url)
      }
      let context = try ProductReadContext(layout: layout, acquisitionTimeout: 0.5)
      XCTAssertFalse(try context.inventoryStore().allInventoryObjects().isEmpty)
      XCTAssertEqual(try context.worldRuntime(worldID: a.id).document.worldName, "Study A")
      XCTAssertThrowsError(try context.worldDocument(worldID: b.id))
      XCTAssertEqual(try? Data(contentsOf: url), sample)
      XCTAssertEqual(try Data(contentsOf: layout.worldURL(for: a.id)), healthy)
    }
  }

  func testCurrentProductCanReopenWithAnUnreadableSiblingButMigrationStillFailsClosed() throws {
    let layout = layout()
    defer { try? FileManager.default.removeItem(at: layout.canonicalRoot) }
    let creation = WorldCreationService(layout: layout)
    let a = try creation.createBareWorld(name: "Healthy")
    let b = try creation.createBareWorld(name: "Unavailable")
    let url = try layout.worldURL(for: b.id)
    let bad = Data("{".utf8)
    try bad.write(to: url, options: .atomic)
    let session = try PersistentProductApplicationSession(layout: layout)
    XCTAssertEqual(try session.worldRuntime(worldID: a.id).document.worldName, "Healthy")
    XCTAssertFalse(try session.inventoryStore().allInventoryObjects().isEmpty)
    XCTAssertThrowsError(try session.worldRuntime(worldID: b.id))
    XCTAssertThrowsError(try ProductMigrationService(layout: layout).migrate())
    XCTAssertEqual(try Data(contentsOf: url), bad)
  }

  func testUnauthorisedSnapshotWritesFailEvenUnderASubsequentValidLock() throws {
    let layout = layout()
    defer { try? FileManager.default.removeItem(at: layout.canonicalRoot) }
    let session = try PersistentProductApplicationSession(layout: layout)
    let stale = try session.agentStore()
    let inventory = try session.inventoryStore()
    let catalog = try session.catalog()
    let templates = try session.withAuthoritativeRead { try $0.templateStore() }
    let before = try Data(contentsOf: layout.inventoryURL)
    try stale.create(name: "Stale", maximumActionsPerResponse: 3)
    let lock = try ProductStateLock(root: layout.canonicalRoot, acquisitionTimeout: 0.5)
    defer { withExtendedLifetime(lock) {} }
    let writer = try AgentStore(url: layout.agentURL)
    try writer.create(name: "Current", maximumActionsPerResponse: 3)
    try writer.save()
    XCTAssertThrowsError(
      try LegacyProductTransactionBoundary(root: layout.canonicalRoot, targets: [layout.agentURL])
        .runLegacy {
          try stale.save()
        })
    XCTAssertEqual(try AgentStore(url: layout.agentURL).allAgents().map(\.name), ["Current"])
    XCTAssertThrowsError(try inventory.save())
    XCTAssertThrowsError(try inventory.credentialStore.put(Data("example".utf8)))
    XCTAssertThrowsError(try inventory.ensureBuiltInSources())
    XCTAssertThrowsError(try catalog.save())
    XCTAssertThrowsError(try templates.save())
    XCTAssertEqual(try Data(contentsOf: layout.inventoryURL), before)
    XCTAssertFalse(FileManager.default.fileExists(atPath: layout.catalogURL.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: layout.templateStoreURL.path))
  }
}
