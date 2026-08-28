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
import XCTest

final class WorldCatalogTransactionTests: XCTestCase {
  private struct InjectedFailure: Error {}

  func testWorldSelectionMutationRollsBackCatalogAndLoadedState() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let layout = ProductLayout(canonicalRoot: root)
    let first = try WorldCreationService(layout: layout).createBareWorld(name: "First")
    let second = try WorldCreationService(layout: layout).createBareWorld(name: "Second")
    let catalog = try WorldCatalogStore(url: layout.catalogURL)
    _ = try catalog.use(first.id)
    try catalog.save()
    let before = catalog.document
    let lock = try ProductStateLock(root: root)

    XCTAssertThrowsError(
      try ProductApplicationTransactionCoordinator(layout: layout).run(
        .worldSelection,
        whileHolding: lock,
        operation: {
          _ = try catalog.use(second.id)
          try catalog.save()
          throw InjectedFailure()
        },
        restoreInMemory: { try catalog.restoreDocument(before, persist: false) }
      )
    ) { error in
      XCTAssertTrue(error is InjectedFailure)
    }

    XCTAssertEqual(catalog.document, before)
    let reloaded = try WorldCatalogStore(url: layout.catalogURL)
    XCTAssertEqual(reloaded.document, before)
  }

  private func makeRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "mikrokhoros-world-catalog-transaction-\(UUID().uuidString)",
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    return root
  }
}
