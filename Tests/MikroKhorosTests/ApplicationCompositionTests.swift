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

final class ApplicationCompositionTests: XCTestCase {
  private struct InjectedFailure: Error {}

  func testInventoryInstallPersistsInventoryAndExactArtifactTogether() async throws {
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
    let packageData = try FirstPartyPackageCatalog.data(named: "paper")
    let lock = try ProductStateLock(root: root)
    let result = try await LegacyInventorySourceInstallationService(layout: layout).install(
      InventorySourceInstallationRequest(source: "builtin:paper"),
      inventory: inventory,
      whileHolding: lock
    )

    let artifact = layout.packagesDirectoryURL
      .appendingPathComponent(result.package.contentHash + ".json", isDirectory: false)
    XCTAssertEqual(try Data(contentsOf: artifact), packageData)
    XCTAssertTrue(FileManager.default.fileExists(atPath: layout.inventoryURL.path))

    let reloaded = try InventoryStore(
      url: layout.inventoryURL,
      packageDirectory: layout.packagesDirectoryURL,
      credentialStore: FileCredentialStore(directory: layout.credentialsDirectoryURL),
      limits: configuration.runtime,
      runtimeRegistry: .installedCLI()
    )
    XCTAssertEqual(reloaded.document.packages.map(\.contentHash), [result.package.contentHash])
    XCTAssertEqual(reloaded.document.objects.count, result.inventoryObject == nil ? 0 : 1)
  }

  func testLegacyTransactionBoundaryRestoresEveryTargetAfterFailure() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let first = root.appendingPathComponent("inventory.json", isDirectory: false)
    let second = root.appendingPathComponent("packages/exact.json", isDirectory: false)
    try FileManager.default.createDirectory(
      at: second.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    let firstBefore = Data("inventory-before".utf8)
    let secondBefore = Data("artifact-before".utf8)
    try firstBefore.write(to: first)
    try secondBefore.write(to: second)

    let boundary = LegacyProductTransactionBoundary(
      root: root,
      targets: [first, second]
    )
    XCTAssertThrowsError(
      try boundary.runLegacy {
        try Data("inventory-after".utf8).write(to: first, options: [.atomic])
        try Data("artifact-after".utf8).write(to: second, options: [.atomic])
        throw InjectedFailure()
      }
    )

    XCTAssertEqual(try Data(contentsOf: first), firstBefore)
    XCTAssertEqual(try Data(contentsOf: second), secondBefore)
    let transactionRoot = root.appendingPathComponent("transactions", isDirectory: true)
    let remaining = try? FileManager.default.contentsOfDirectory(
      at: transactionRoot,
      includingPropertiesForKeys: nil,
      options: []
    )
    XCTAssertTrue(remaining?.isEmpty ?? true)
  }

  private func makeRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "mikrokhoros-application-composition-" + UUID().uuidString,
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    return root
  }
}
