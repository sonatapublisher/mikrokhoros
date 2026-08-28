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

final class WebExactObjectIndexTests: XCTestCase {
  func testWorldObjectIndexPagesEveryConcreteObjectBeyondWorldSnapshotLimit() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "mikrokhoros-web-object-index-(UUID().uuidString)",
      isDirectory: true
    )
    defer { try? FileManager.default.removeItem(at: root) }

    let layout = ProductLayout(canonicalRoot: root)
    let port = 43_187
    let router = KhorosWebRouter(projection: WorldProjectionService(layout: layout))
    router.setEndpoint(port: port)
    let worldResponse = router.route(
      KhorosWebRequest(
        method: "POST",
        uri: "/api/v1/worlds",
        headers: [
          "host": ["127.0.0.1:\(port)"],
          "origin": ["http://127.0.0.1:\(port)"],
          "content-type": ["application/json"],
        ],
        body: Data(#"{"name":"Index world"}"#.utf8)
      )
    )
    XCTAssertEqual(worldResponse.statusCode, 201)
    let worldPayload = try XCTUnwrap(
      try JSONSerialization.jsonObject(with: worldResponse.body) as? [String: Any]
    )
    let worldID = try XCTUnwrap(worldPayload["id"] as? String)

    let configuration = try ConfigurationStore.load(from: layout.configurationURL)
    let inventory = try InventoryStore(
      url: layout.inventoryURL,
      packageDirectory: layout.packagesDirectoryURL,
      limits: configuration.runtime,
      runtimeRegistry: .installedCLI()
    )
    let source = try XCTUnwrap(
      inventory.allInventoryObjects().first { $0.packageID == FirstPartyPackageID.calculator }
    )
    let treasury = try TreasuryAuthorityStore(
      url: layout.treasuryURL,
      maximumBytes: configuration.runtime.maximumWorldBytes
    ).load()
    let runtime = try WorldRuntime(
      document: WorldStore.load(
        from: layout.worldURL(for: worldID),
        maximumBytes: configuration.runtime.maximumWorldBytes
      ),
      configuration: configuration,
      inventory: inventory,
      treasuryAuthority: treasury,
      productRoot: root
    )

    let expectedCount = 260
    for index in 0..<expectedCount {
      let fork = try inventory.fork(
        id: source.id,
        worldID: worldID,
        name: "Index calculator \(index)",
        persist: false
      )
      _ = try runtime.deployInventoryObject(
        fork.id,
        at: Coordinate(x: index, y: 0)
      )
    }
    try inventory.save()
    try WorldStore.save(
      runtime.document,
      to: layout.worldURL(for: worldID),
      maximumBytes: configuration.runtime.maximumWorldBytes
    )

    func request(_ uri: String) -> KhorosWebResponse {
      router.route(
        KhorosWebRequest(
          method: "GET",
          uri: uri,
          headers: ["host": ["127.0.0.1:\(port)"]]
        )
      )
    }

    let decoder = JSONDecoder()
    var cursor: String?
    var seen: [String] = []
    var pageCount = 0
    repeat {
      let queryCursor = cursor.map { "&cursor=\($0)" } ?? ""
      let response = request(
        "/api/v1/world-objects?world=\(worldID)&limit=128\(queryCursor)"
      )
      XCTAssertEqual(response.statusCode, 200)
      let page = try decoder.decode(WorldObjectIndexPageSnapshot.self, from: response.body)
      XCTAssertEqual(page.state, .available)
      XCTAssertEqual(page.worldID, worldID)
      XCTAssertEqual(page.concreteObjectCount, expectedCount)
      XCTAssertLessThanOrEqual(page.objects.count, 128)
      let ids = page.objects.map(\.id)
      XCTAssertEqual(ids, Array(Set(ids)).sorted())
      XCTAssertTrue(zip(seen, ids).allSatisfy { $0 < $1 })
      seen.append(contentsOf: ids)
      cursor = page.nextCursor
      pageCount += 1
    } while cursor != nil

    XCTAssertEqual(seen.count, expectedCount)
    XCTAssertEqual(Set(seen).count, expectedCount)
    XCTAssertGreaterThan(pageCount, 2)

    XCTAssertEqual(
      request("/api/v1/world-objects?world=\(worldID)&limit=257").statusCode,
      400
    )
    XCTAssertEqual(
      request("/api/v1/world-objects?world=\(worldID)&cursor=not-an-id").statusCode,
      400
    )
    XCTAssertEqual(
      request(
        "/api/v1/world-objects?world=\(String(repeating: "f", count: 32))&limit=128"
      ).statusCode,
      404
    )
  }
}
