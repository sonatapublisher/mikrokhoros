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
@testable import MikroKhorosCLIKit
@testable import MikroKhorosWeb

final class ProductDataResetStartupTests: XCTestCase {
  func testProductReadContextRecoversStagedResetBeforeLoadingStores() throws {
    let fixture = try makeInterruptedReset()
    defer { removeFixture(fixture) }

    let context = try ProductReadContext(layout: ProductLayout(canonicalRoot: fixture.root))

    XCTAssertEqual(try context.configuration(), .defaults)
    XCTAssertEqual(
      try Data(contentsOf: fixture.root.appendingPathComponent("recovered.txt")),
      Data("recovered".utf8)
    )
    XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.stage.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.marker.path))
  }

  func testOrdinaryCLIStatusRecoversStagedResetBeforeLoadingProductState() async throws {
    let fixture = try makeInterruptedReset()
    defer { removeFixture(fixture) }

    let transcript = await CommandExecutor.executeTranscript(
      arguments: ["status"],
      layout: ProductLayout(canonicalRoot: fixture.root),
      maximumOutputBytes: 32_768
    )

    XCTAssertEqual(transcript.exitStatus, 0, transcript.standardError)
    XCTAssertTrue(transcript.standardOutput.contains("not_initialized"), transcript.standardOutput)
    XCTAssertEqual(
      try Data(contentsOf: fixture.root.appendingPathComponent("recovered.txt")),
      Data("recovered".utf8)
    )
    XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.stage.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.marker.path))
  }

  func testWebResetStatusRecoversStagedResetBeforeReportingState() throws {
    let fixture = try makeInterruptedReset()
    defer { removeFixture(fixture) }
    let reset = try ProductDataResetService(root: fixture.root)
    let router = KhorosWebRouter(
      projection: WorldProjectionService(
        layout: ProductLayout(canonicalRoot: fixture.root)
      ),
      productDataReset: reset
    )
    router.setEndpoint(port: 43_199)

    let response = router.route(
      KhorosWebRequest(
        method: "GET",
        uri: "/api/v1/settings/data-reset",
        headers: ["host": ["127.0.0.1:43199"]]
      )
    )

    XCTAssertEqual(response.statusCode, 200)
    XCTAssertEqual(
      try Data(contentsOf: fixture.root.appendingPathComponent("recovered.txt")),
      Data("recovered".utf8)
    )
    XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.stage.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.marker.path))
  }

  private struct Fixture {
    let root: URL
    let stage: URL
    let marker: URL
  }

  private func makeInterruptedReset() throws -> Fixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "mikrokhoros-reset-startup-\(UUID().uuidString)",
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    let parent = root.deletingLastPathComponent()
    let id = InventoryIdentity.make()
    let stage = parent.appendingPathComponent(
      ".\(root.lastPathComponent).reset-\(id)",
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
    try Data("recovered".utf8).write(to: stage.appendingPathComponent("recovered.txt"))
    let marker = parent.appendingPathComponent(".\(root.lastPathComponent).reset.json")
    let markerData = try JSONSerialization.data(
      withJSONObject: [
        "id": id,
        "rootPath": root.path,
        "stagePath": stage.path,
        "state": "staged",
        "createdAt": "2026-01-01T00:00:00Z",
      ]
    )
    try markerData.write(to: marker)
    return Fixture(root: root, stage: stage, marker: marker)
  }

  private func removeFixture(_ fixture: Fixture) {
    let manager = FileManager.default
    try? manager.removeItem(at: fixture.root)
    try? manager.removeItem(at: fixture.stage)
    try? manager.removeItem(at: fixture.marker)
    try? manager.removeItem(at: fixture.marker.appendingPathExtension("lock"))
    let generation = fixture.root.deletingLastPathComponent().appendingPathComponent(
      ".\(fixture.root.lastPathComponent).reset-generation"
    )
    try? manager.removeItem(at: generation)
    try? manager.removeItem(at: generation.appendingPathExtension("lock"))
  }
}
