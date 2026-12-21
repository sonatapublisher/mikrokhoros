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

final class WorldExperimentTests: XCTestCase {
  private func product() async throws -> PersistentWorldActions {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("experiment-\(UUID().uuidString)", isDirectory: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    let layout = ProductLayout(canonicalRoot: root)
    let result = await CommandExecutor.executeTranscript(
      arguments: ["init"], layout: layout, maximumOutputBytes: 16_384)
    XCTAssertEqual(result.exitStatus, 0, result.standardError)
    let id = try XCTUnwrap(WorldCatalogStore(url: layout.catalogURL).currentWorld?.id)
    return PersistentWorldActions(layout: layout, worldID: id)
  }

  private func start(_ service: PersistentWorldActions, expected: Int? = nil) throws
    -> (WorldExperiment, String)
  {
    let lock = try service.recoveredLock()
    defer { withExtendedLifetime(lock) {} }
    let runtime = try service.loadRuntime(whileHolding: lock)
    let id = try runtime.harness.resolveAgent("agent").hash
    let experiment = try WorldExperiment(
      service: service, runtime: runtime, agentID: id, expectedOperations: expected,
      whileHolding: lock)
    return (experiment, id)
  }

  func testInputFramingPreservesUTF8AcrossChunksAndCommitsTheFinalShortGroup() throws {
    let pipe = try XCTUnwrap(WorldExperimentStream(["batch-size": ["2"]]))
    let input = Data("move east\r\nobject (read (thử))\r\nmove west".utf8)
    for width in [1, 2, 7, 19, 128] {
      var data = input
      var groups: [[String]] = []
      try pipe.consume(
        read: {
          let chunk = data.prefix(width)
          data.removeFirst(chunk.count)
          return chunk
        }, commit: { groups.append($0) })
      XCTAssertEqual(groups, [["move east", "object (read (thử))"], ["move west"]])
    }
    for second in [
      Data([0xFF]), Data("\r\n".utf8), Data("   \n".utf8),
      Data("move south\u{2028}move south".utf8),
      Data(repeating: 0x61, count: WorldExperiment.maximumLineBytes + 1),
    ] {
      var reads = [Data("move east\nmove east\nmove west\n".utf8), second].makeIterator()
      var groups: [[String]] = []
      XCTAssertThrowsError(try pipe.consume(read: { reads.next() }, commit: { groups.append($0) }))
      XCTAssertEqual(groups, [["move east", "move east"]])
    }
  }

  func testCatalogKeepsPipedInputLocalAndMutuallyExclusiveWithAction() async throws {
    let prefix = ["shell", "agent"]
    for suffix in [
      ["--batch-size", "0"], ["--batch-size", "513"], ["--batch-size", "test"],
      ["--batch-size", "1", "--action", "move east"],
      ["--expect-operations", "10"], ["--batch-size", "3", "--expect-operations", "-1"],
    ] {
      XCTAssertThrowsError(try CommandParser.parse(prefix + suffix))
    }
    let args = prefix + ["--batch-size", "512", "--expect-operations", "0"]
    let parsed = try CommandParser.parse(args)
    XCTAssertEqual(parsed.kind, .agentShell)
    XCTAssertTrue(parsed.definition.mayRequestForegroundInput)
    let browser = CLIWebCapabilityRegistry.descriptor(for: parsed.definition)
    XCTAssertEqual(browser.fields.map(\.id), ["agent-id", "action"])
    let service = try await product()
    let file = try service.layout.worldURL(for: service.worldID)
    let before = try Data(contentsOf: file)
    let transcript = await CommandExecutor.executeTranscript(
      arguments: args, layout: service.layout, maximumOutputBytes: 4_096)
    XCTAssertNotEqual(transcript.exitStatus, 0)
    XCTAssertEqual(try Data(contentsOf: file), before)
  }

  func testCommittedCursorReopensAndRejectsInterleavedWrites() async throws {
    let service = try await product()
    let file = try service.layout.worldURL(for: service.worldID)
    let prior = try WorldStore.load(from: file)
    XCTAssertThrowsError(try start(service, expected: prior.operationCount + 1))
    let (experiment, id) = try start(service, expected: prior.operationCount)
    let first = try experiment.submit(Array(repeating: "move south", count: 512))
    let next = try experiment.submit(["move sideways", "holding select 2", "move east"])
    XCTAssertEqual(first.committed, 512)
    XCTAssertEqual(next.committed, 515)
    XCTAssertEqual(next.rejected, 1)
    XCTAssertEqual(next.operations, prior.operationCount + next.committed)
    XCTAssertEqual(next.events, prior.eventCount + 2 * next.committed - next.rejected)
    _ = try service.submit("move north", agentID: id)
    let interleaved = try Data(contentsOf: file)
    XCTAssertThrowsError(try experiment.submit(["move east"])) { error in
      XCTAssertEqual((error as? MikroKhorosError)?.issue.code, "experiment.state_changed")
    }
    XCTAssertEqual(try Data(contentsOf: file), interleaved)
    let (continuation, _) = try start(service, expected: next.operations + 1)
    XCTAssertEqual(try continuation.submit(["move east"]).committed, 1)
    let runtime = try ProductReadContext(layout: service.layout).worldRuntime(
      worldID: service.worldID)
    let agent = try runtime.harness.resolveAgent(id)
    XCTAssertEqual(agent.coordinate.x, 2)
    XCTAssertEqual(agent.coordinate.y, 511)
    XCTAssertEqual(agent.primaryHoldingNumber.rawValue, 2)
  }

  func testFailedFirstSealRestoresInMemoryGraphAndCanRetry() async throws {
    let service = try await product()
    let file = try service.layout.worldURL(for: service.worldID)
    let directory = file.deletingPathExtension().appendingPathExtension("journal")
    let before = try Data(contentsOf: file)
    let (experiment, id) = try start(service)
    try Data("unrelated".utf8).write(to: directory)
    let group = Array(repeating: "move east", count: 512)
    XCTAssertThrowsError(try experiment.submit(group))
    XCTAssertEqual(try Data(contentsOf: file), before)
    XCTAssertEqual(try Data(contentsOf: directory), Data("unrelated".utf8))
    try FileManager.default.removeItem(at: directory)
    XCTAssertEqual(try experiment.submit(group).committed, 512)
    let written = try WorldStore.load(from: file)
    let generated = written.events.compactMap { event -> Bool? in
      guard case .actions(let id, _, _, _, _, let tape, _) = event else { return nil }
      return tape.first == id
    }
    XCTAssertEqual(generated.filter { $0 }.count, 512)
    let reopened = try ProductReadContext(layout: service.layout).worldRuntime(
      worldID: service.worldID)
    XCTAssertEqual(try reopened.harness.resolveAgent(id).coordinate.x, 512)
  }

  func testWarmWriterRejectsAChangedPageAndNeverReplacesTheHead() async throws {
    let service = try await product()
    let file = try service.layout.worldURL(for: service.worldID)
    let (experiment, _) = try start(service)
    _ = try experiment.submit(Array(repeating: "move east", count: 512))
    let directory = file.deletingPathExtension().appendingPathExtension("journal")
    let head = try Data(contentsOf: file)
    let page = try XCTUnwrap(
      FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
    let bytes = try Data(contentsOf: page)
    try bytes.dropLast().write(to: page)
    XCTAssertThrowsError(try experiment.submit(["move west"]))
    XCTAssertEqual(try Data(contentsOf: file), head)
    try bytes.write(to: page)
    _ = try ProductReadContext(layout: service.layout).worldRuntime(worldID: service.worldID)
  }

  func testPortableJSONAndBoundedTranscriptAcrossASealedAndOpenTail() async throws {
    let service = try await product()
    let (experiment, _) = try start(service)
    _ = try experiment.submit(Array(repeating: "move east", count: 512))
    _ = try experiment.submit(["move south", "move sideways", "holding select 3"])
    let file = try service.layout.worldURL(for: service.worldID)
    let prior = try Data(contentsOf: file)
    let document = try WorldStore.load(from: file)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    let expected = try encoder.encode(document)
    let command = ["--output", "json", "world", "export"]
    let complete = await CommandExecutor.executeTranscript(
      arguments: command, layout: service.layout, maximumOutputBytes: expected.count + 1)
    XCTAssertEqual(complete.exitStatus, 0)
    XCTAssertFalse(complete.outputTruncated)
    XCTAssertEqual(Data(complete.standardOutput.utf8), expected + Data([10]))
    let prefix = await CommandExecutor.executeTranscript(
      arguments: command, layout: service.layout, maximumOutputBytes: 40_000)
    XCTAssertTrue(prefix.outputTruncated)
    XCTAssertEqual(Data(prefix.standardOutput.utf8), expected.prefix(40_000))
    XCTAssertEqual(try Data(contentsOf: file), prior)
  }
}
