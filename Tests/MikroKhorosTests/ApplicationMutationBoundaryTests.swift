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

final class ApplicationMutationBoundaryTests: XCTestCase {
  private struct InjectedOperationFailure: Error {}
  private struct InjectedMemoryRestoreFailure: Error {}

  func testCoordinatorRollsBackExactFilesAndInvokesMemoryRestore() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let layout = ProductLayout(canonicalRoot: root)
    let worldID = InventoryIdentity.make()
    let worldURL = try layout.worldURL(for: worldID)
    try FileManager.default.createDirectory(
      at: worldURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    let inventoryBefore = Data("inventory-before".utf8)
    let worldBefore = Data("world-before".utf8)
    try inventoryBefore.write(to: layout.inventoryURL)
    try worldBefore.write(to: worldURL)
    var restoredMemory = false
    let lock = try ProductStateLock(root: root)

    XCTAssertThrowsError(
      try ProductApplicationTransactionCoordinator(layout: layout).run(
        .library(worldID: worldID),
        whileHolding: lock,
        operation: {
          try Data("inventory-after".utf8).write(to: layout.inventoryURL, options: [.atomic])
          try Data("world-after".utf8).write(to: worldURL, options: [.atomic])
          throw InjectedOperationFailure()
        },
        restoreInMemory: { restoredMemory = true }
      )
    )

    XCTAssertTrue(restoredMemory)
    XCTAssertEqual(try Data(contentsOf: layout.inventoryURL), inventoryBefore)
    XCTAssertEqual(try Data(contentsOf: worldURL), worldBefore)
  }

  func testCoordinatorSurfacesRecoveryRequiredWhenMemoryRestoreFails() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let layout = ProductLayout(canonicalRoot: root)
    try Data("inventory-before".utf8).write(to: layout.inventoryURL)
    let lock = try ProductStateLock(root: root)

    XCTAssertThrowsError(
      try ProductApplicationTransactionCoordinator(layout: layout).run(
        .inventoryConfiguration,
        whileHolding: lock,
        operation: {
          try Data("inventory-after".utf8).write(to: layout.inventoryURL, options: [.atomic])
          throw InjectedOperationFailure()
        },
        restoreInMemory: { throw InjectedMemoryRestoreFailure() }
      )
    ) { error in
      XCTAssertEqual(
        (error as? MikroKhorosError)?.issue.code,
        "product.transaction_recovery_required"
      )
      XCTAssertEqual(
        (error as? MikroKhorosError)?.issue.details["phase"],
        "application-memory"
      )
    }
    XCTAssertEqual(try Data(contentsOf: layout.inventoryURL), Data("inventory-before".utf8))
  }

  func testSecretRollbackRemovesNewOpaqueCredentialVersion() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let layout = ProductLayout(canonicalRoot: root)
    try Data("inventory-before".utf8).write(to: layout.inventoryURL)
    try FileManager.default.createDirectory(
      at: layout.credentialsDirectoryURL,
      withIntermediateDirectories: true
    )
    let newHandle = InventoryIdentity.make()
    let newCredentialURL = layout.credentialsDirectoryURL.appendingPathComponent(newHandle)
    let lock = try ProductStateLock(root: root)

    XCTAssertThrowsError(
      try ProductApplicationTransactionCoordinator(layout: layout).run(
        .inventorySecret(existingCredentialHandles: []),
        whileHolding: lock,
        operation: {
          try Data("secret".utf8).write(to: newCredentialURL)
          try Data("inventory-after".utf8).write(to: layout.inventoryURL, options: [.atomic])
          throw InjectedOperationFailure()
        }
      )
    )

    XCTAssertFalse(FileManager.default.fileExists(atPath: newCredentialURL.path))
    XCTAssertEqual(try Data(contentsOf: layout.inventoryURL), Data("inventory-before".utf8))
  }

  private func makeRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "mikrokhoros-application-mutation-" + UUID().uuidString,
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    return root
  }
}
