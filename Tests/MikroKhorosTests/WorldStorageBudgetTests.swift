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

@testable import MikroKhorosCLIKit

final class WorldStorageBudgetTests: XCTestCase {
  private func initializedProduct() async throws -> ProductLayout {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("storage-budget-\(UUID().uuidString)", isDirectory: true)
    let layout = ProductLayout(canonicalRoot: root)
    try await run(["init"], in: layout)
    return layout
  }

  private func run(_ arguments: [String], in layout: ProductLayout) async throws {
    let result = await CommandExecutor.executeTranscript(
      arguments: arguments, layout: layout, maximumOutputBytes: 65_536)
    XCTAssertEqual(result.exitStatus, 0, result.standardError)
  }

  func testStorageIsCanonicalJSONAcrossChunkBoundariesAndRespectsExactBudget() async throws {
    let layout = try await initializedProduct()
    defer { try? FileManager.default.removeItem(at: layout.canonicalRoot) }
    try await run(["shell", "agent", "--action", "move east"], in: layout)
    let selected = try XCTUnwrap(WorldCatalogStore(url: layout.catalogURL).currentWorld)
    let document = try WorldStore.load(from: layout.worldURL(for: selected.id))
    let operation = try XCTUnwrap(document.operations.last)
    let event = try XCTUnwrap(document.events.last)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    let url = layout.canonicalRoot.appendingPathComponent("serialization-only.json")
    for count in [0, 1, 31, 32, 33, 64, 65, 97] {
      // Duplicated journal entries test serialization only. Replay uses the real product below.
      var sample = document
      sample.worldName = "Việt Nam / \"\\\t\nΩ \(count)"
      sample.operations = Array(repeating: operation, count: count)
      sample.events = Array(repeating: event, count: count)
      let expected = try encoder.encode(sample)
      try WorldStore.save(sample, to: url, maximumBytes: expected.count)
      XCTAssertEqual(try Data(contentsOf: url), expected, "size \(count)")
      var tooLarge = sample
      tooLarge.worldName += "a"
      for limit in [Int.min, 1, 2, 16, expected.count] {
        XCTAssertThrowsError(try WorldStore.save(tooLarge, to: url, maximumBytes: limit))
        XCTAssertEqual(try Data(contentsOf: url), expected, "failed save changed the previous file")
      }
    }
    let reopened = try ProductReadContext(layout: layout).worldRuntime(worldID: selected.id)
    XCTAssertEqual(try reopened.harness.resolveAgent("agent").coordinate.x, 1)
  }

  func testFirstCompactWriteReplaysPrettyPrintedWorldWithoutRewritingUnchangedInventory()
    async throws
  {
    let layout = try await initializedProduct()
    defer { try? FileManager.default.removeItem(at: layout.canonicalRoot) }
    let selected = try XCTUnwrap(WorldCatalogStore(url: layout.catalogURL).currentWorld)
    let url = try layout.worldURL(for: selected.id)
    let before = try WorldStore.load(from: url)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    let legacy = try encoder.encode(before)
    try legacy.write(to: url)
    let inventory = try Data(contentsOf: layout.inventoryURL)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 1_000_000_000)],
      ofItemAtPath: layout.inventoryURL.path)
    let priorDate = try layout.inventoryURL.resourceValues(forKeys: [.contentModificationDateKey])
      .contentModificationDate
    XCTAssertNotNil(priorDate)
    try await run(["shell", "agent", "--action", "move north"], in: layout)
    let after = try WorldStore.load(from: url)
    XCTAssertEqual(after.operations.count, before.operations.count + 1)
    XCTAssertTrue(after.operations.starts(with: before.operations))
    XCTAssertTrue(after.events.starts(with: before.events))
    let currentDate = try layout.inventoryURL.resourceValues(forKeys: [.contentModificationDateKey])
      .contentModificationDate
    XCTAssertEqual(currentDate, priorDate)
    XCTAssertEqual(try Data(contentsOf: layout.inventoryURL), inventory)
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    XCTAssertEqual(try Data(contentsOf: url), try encoder.encode(after))
    try await run(["doctor"], in: layout)
  }
}
