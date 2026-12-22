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
import XCTest

@testable import MikroKhoros

final class WorldTemplateTransactionTests: XCTestCase {
  private struct InjectedFailure: Error {}

  func testTemplateApplicationBoundaryRollsBackInventoryAndWorldTogether() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "mikrokhoros-template-transaction-(UUID().uuidString)",
      isDirectory: true
    )
    defer { try? FileManager.default.removeItem(at: root) }

    let layout = ProductLayout(canonicalRoot: root)
    let world = try WorldCreationService(layout: layout).createBareWorld(name: "Template Target")
    let inventory = try InventoryStore(
      url: layout.inventoryURL,
      packageDirectory: layout.packagesDirectoryURL,
      limits: .defaults,
      runtimeRegistry: .installedCLI()
    )
    let worldURL = try layout.worldURL(for: world.id)
    let beforeInventory = inventory.document
    let beforeWorld = try Data(contentsOf: worldURL)
    let lock = try ProductStateLock(root: root)

    XCTAssertThrowsError(
      try ProductApplicationTransactionCoordinator(layout: layout).run(
        .crossStoreWorld(
          worldID: world.id,
          includesCatalog: false,
          includesAgents: false,
          includesInventory: true
        ),
        whileHolding: lock,
        operation: {
          _ = try inventory.createFolder(path: "/template-transaction")
          var document = try WorldStore.load(from: worldURL)
          document.worldName = "partially applied"
          try WorldStore.save(document, to: worldURL)
          throw InjectedFailure()
        },
        restoreInMemory: {
          try inventory.restoreDocument(beforeInventory, persist: false)
        }
      )
    ) { error in
      XCTAssertTrue(error is InjectedFailure)
    }

    XCTAssertEqual(inventory.document, beforeInventory)
    XCTAssertEqual(try Data(contentsOf: worldURL), beforeWorld)
    let reloadedInventory = try InventoryStore(
      url: layout.inventoryURL,
      packageDirectory: layout.packagesDirectoryURL,
      limits: .defaults,
      runtimeRegistry: .installedCLI()
    )
    XCTAssertEqual(reloadedInventory.document, beforeInventory)
    let reloadedWorld = try WorldStore.load(from: worldURL)
    XCTAssertEqual(reloadedWorld.worldName, "Template Target")
  }
}
