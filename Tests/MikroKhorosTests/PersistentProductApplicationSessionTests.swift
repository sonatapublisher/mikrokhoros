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
@testable import MikroKhorosCLIKit
@testable import MikroKhorosServices

final class PersistentProductApplicationSessionTests: XCTestCase {
  private func temporaryRoot() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(
      "mikrokhoros-application-session-tests-(UUID().uuidString)",
      isDirectory: true
    )
  }

  func testSessionBootstrapsAllPublicGeneralSourcesBeforeAuthoritativeRead() throws {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let layout = ProductLayout(canonicalRoot: root)

    let session = try PersistentProductApplicationSession(layout: layout)
    let sources = try session.withAuthoritativeRead { context in
      try context.inventoryStore().generalObjects()
    }

    XCTAssertEqual(FirstPartyPackageID.all.count, 15)
    XCTAssertEqual(sources.count, 15)
    XCTAssertEqual(Set(sources.map(\.packageID)), Set(FirstPartyPackageID.all))
    XCTAssertTrue(sources.allSatisfy { !$0.deleted && $0.worldBinding == nil })
    XCTAssertFalse(sources.contains { $0.name == "merchant" })

    let before = try Data(contentsOf: layout.inventoryURL, options: [.mappedIfSafe])
    let secondRead = try session.withAuthoritativeRead { context in
      try context.inventoryStore().generalObjects()
    }
    let after = try Data(contentsOf: layout.inventoryURL, options: [.mappedIfSafe])
    XCTAssertEqual(secondRead.map(\.id), sources.map(\.id))
    XCTAssertEqual(before, after, "authoritative reads must not rerun or rewrite bootstrap")
  }

  func testRawProductReadContextDoesNotSeedGeneralSources() throws {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let layout = ProductLayout(canonicalRoot: root)

    let context = try ProductReadContext(
      layout: layout,
      acquisitionTimeout: 1,
      retryInterval: 0.01
    )
    let inventory = try context.inventoryStore()

    XCTAssertTrue(inventory.generalObjects().isEmpty)
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: layout.inventoryURL.path),
      "raw ProductReadContext must not turn a read into first-run bootstrap"
    )
    XCTAssertFalse(FileManager.default.fileExists(atPath: layout.packagesDirectoryURL.path))
  }

  func testSessionBackedCompletionSeesEveryGeneralSource() throws {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let layout = ProductLayout(canonicalRoot: root)
    let session = try PersistentProductApplicationSession(layout: layout)
    let configuration = try session.configuration()

    let values = CompletionResolver.values(
      for: .inventoryID,
      globals: CommandGlobalOptions(),
      configuration: configuration,
      applicationSession: session
    )

    XCTAssertEqual(values.count, 15)
  }
}
