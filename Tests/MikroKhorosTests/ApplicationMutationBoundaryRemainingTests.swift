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

final class ApplicationMutationBoundaryRemainingTests: XCTestCase {
  private struct InjectedFailure: Error {}

  func testInventoryActionFaultRollsBackInventoryAndRestoresLoadedState() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let layout = ProductLayout(canonicalRoot: root)
    let configuration = try ConfigurationStore.load(from: layout.configurationURL)
    let inventory = try InventoryStore(
      url: layout.inventoryURL,
      packageDirectory: layout.packagesDirectoryURL,
      credentialStore: FileCredentialStore(directory: layout.credentialsDirectoryURL),
      limits: configuration.runtime,
      runtimeRegistry: .installedCLI()
    )
    let installation = try inventory.install(
      data: FirstPartyPackageCatalog.data(named: "user-workspace")
    )
    let general = try XCTUnwrap(installation.inventoryObject)
    let worldSource = try inventory.fork(
      id: general.id,
      worldID: InventoryIdentity.make(),
      name: "Workspace"
    )
    let before = try InventoryStore(
      url: layout.inventoryURL,
      packageDirectory: layout.packagesDirectoryURL,
      credentialStore: FileCredentialStore(directory: layout.credentialsDirectoryURL),
      limits: configuration.runtime,
      runtimeRegistry: .installedCLI()
    ).document
    let lock = try ProductStateLock(root: root)

    XCTAssertThrowsError(
      try ProductApplicationTransactionCoordinator(layout: layout).run(
        .inventoryAction,
        whileHolding: lock,
        operation: {
          _ = try inventory.runAction(
            id: worldSource.id,
            actionID: "mount-add",
            inputs: ["documents", root.path, "0", "0", "read-only", "false"]
          )
          throw InjectedFailure()
        },
        restoreInMemory: { try inventory.restoreDocument(before, persist: false) }
      )
    )

    XCTAssertEqual(inventory.document, before)
    let reloaded = try InventoryStore(
      url: layout.inventoryURL,
      packageDirectory: layout.packagesDirectoryURL,
      credentialStore: FileCredentialStore(directory: layout.credentialsDirectoryURL),
      limits: configuration.runtime,
      runtimeRegistry: .installedCLI()
    )
    XCTAssertEqual(reloaded.document, before)
  }

  func testAsyncWorldRuntimeFaultRollsBackInventoryAndWorldAndRestoresLoadedState() async throws {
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
    let lock = try ProductStateLock(root: root)
    var restoredLoadedState = false

    do {
      let _: Void = try await ProductApplicationTransactionCoordinator(layout: layout).run(
        .worldRuntime(worldID: worldID),
        whileHolding: lock,
        operation: {
          await Task.yield()
          try Data("inventory-after".utf8).write(
            to: layout.inventoryURL,
            options: [.atomic]
          )
          try Data("world-after".utf8).write(to: worldURL, options: [.atomic])
          throw InjectedFailure()
        },
        restoreInMemory: { restoredLoadedState = true }
      )
      XCTFail("the injected fault must escape the application boundary")
    } catch is InjectedFailure {
      // Expected after durable and loaded-state restoration.
    }

    XCTAssertTrue(restoredLoadedState)
    XCTAssertEqual(try Data(contentsOf: layout.inventoryURL), inventoryBefore)
    XCTAssertEqual(try Data(contentsOf: worldURL), worldBefore)
  }

  private func makeRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "mikrokhoros-remaining-application-mutation-" + UUID().uuidString,
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    return root
  }
}
