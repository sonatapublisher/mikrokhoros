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
import XCTest

@testable import MikroKhorosServices

final class PackageWaitTests: XCTestCase {
  private func layout() throws -> ProductLayout {
    let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("installation-\(UUID().uuidString)", isDirectory: true)
    let root = directory.appendingPathComponent("product", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
    return ProductLayout(canonicalRoot: root)
  }

  func testResetAndForeignRootBothInvalidateUnpublishedSource() async throws {
    let first = try layout()
    let other = try layout()
    let service = InventoryInstallApplicationService(layout: first)
    let acquired = try await service.acquire(.init(source: "builtin:paper"))
    XCTAssertThrowsError(
      try InventoryInstallApplicationService(layout: other).publish(
        acquired, validateBeforeCommit: { XCTFail("wrong root") })
    ) { error in
      XCTAssertEqual((error as? MikroKhorosError)?.issue.code, "inventory.acquisition_expired")
    }
    // Both roots are empty before and after. Comparing their current contents
    // or re-reading only the configuration would miss this reset.
    try ProductDataResetService(root: first.canonicalRoot)
      .resetNonInteractive(destructive: true, confirmed: true)
    XCTAssertThrowsError(
      try service.publish(acquired, validateBeforeCommit: { XCTFail("stale root") })
    ) { error in
      XCTAssertEqual((error as? MikroKhorosError)?.issue.code, "inventory.acquisition_expired")
    }
    for root in [first, other] {
      XCTAssertFalse(FileManager.default.fileExists(atPath: root.inventoryURL.path))
      XCTAssertFalse(FileManager.default.fileExists(atPath: root.packagesDirectoryURL.path))
    }
    _ = try await service.install(.init(source: "builtin:paper"))
    XCTAssertTrue(FileManager.default.fileExists(atPath: first.inventoryURL.path))
  }

  func testPublicationUsesNewLimitAndDoesNotPartiallyPublish() async throws {
    let layout = try layout()
    let service = InventoryInstallApplicationService(layout: layout)
    let acquired = try await service.acquire(.init(source: "builtin:paper"))
    do {
      let lock = try ProductStateLock(root: layout.canonicalRoot, acquisitionTimeout: 0.25)
      defer { withExtendedLifetime(lock) {} }
      let configuration = try ConfigurationStore.load(from: layout.configurationURL)
        .settingRuntimeLimit(.maximumPackageBytes, to: 1)
      try ConfigurationStore.save(configuration, to: layout.configurationURL)
    }
    XCTAssertThrowsError(try service.publish(acquired, validateBeforeCommit: {})) { error in
      XCTAssertEqual((error as? MikroKhorosError)?.issue.code, "object_package.too_large")
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: layout.inventoryURL.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: layout.packagesDirectoryURL.path))
  }

  func testPublicationKeepsAnInterleavedInstallAndHonorsHostRevalidation() async throws {
    struct Rejected: Error {}
    let layout = try layout()
    let service = InventoryInstallApplicationService(layout: layout)
    let paper = try await service.acquire(.init(source: "builtin:paper"))
    let installed = try await service.install(.init(source: "builtin:eye"))
    let afterOtherInstall = try Data(contentsOf: layout.inventoryURL)
    XCTAssertThrowsError(try service.publish(paper, validateBeforeCommit: { throw Rejected() })) {
      error in
      XCTAssertTrue(error is Rejected)
    }
    XCTAssertEqual(try Data(contentsOf: layout.inventoryURL), afterOtherInstall)
    let result = try service.publish(paper, validateBeforeCommit: {})
    let inventory = try ProductReadContext(layout: layout).inventoryStore()
    XCTAssertEqual(
      Set(inventory.document.packages.map(\.contentHash)),
      Set([result.package.contentHash, installed.package.contentHash]))
  }
}
