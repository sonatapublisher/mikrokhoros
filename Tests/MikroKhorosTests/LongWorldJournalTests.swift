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

/// These tests execute real agent turns. They never manufacture a successful
/// history by repeating an envelope or changing its generated identity.
final class LongWorldJournalTests: XCTestCase {
  private func initialized() async throws -> (ProductLayout, String) {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("journal-\(UUID().uuidString)", isDirectory: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    let layout = ProductLayout(canonicalRoot: root)
    let result = await CommandExecutor.executeTranscript(
      arguments: ["init"], layout: layout, maximumOutputBytes: 16_384)
    XCTAssertEqual(result.exitStatus, 0, result.standardError)
    let id = try XCTUnwrap(WorldCatalogStore(url: layout.catalogURL).currentWorld?.id)
    return (layout, id)
  }

  func testLongDocumentFitsBoundedFilesAndReplaysEveryTurn() async throws {
    let (layout, id) = try await initialized()
    let file = try layout.worldURL(for: id)
    let service = PersistentWorldActions(layout: layout, worldID: id)
    let lock = try service.recoveredLock()
    defer { withExtendedLifetime(lock) {} }
    let world = try service.loadRuntime(whileHolding: lock)
    let agent = try world.harness.resolveAgent("agent")
    let before = world.document.operations.count
    let commands = ["move east", "move north", "move west", "move south"]
    for i in 0..<1_153 {
      let turn = try world.run(commands[i % 4], for: agent)
      XCTAssertEqual(turn.status, .success)
    }
    let denied = try world.run("pickup", for: agent)
    XCTAssertEqual(denied.status, .error)
    let multi = try world.run("move north\nholding select 2\nmove west", for: agent)
    XCTAssertEqual(multi.status, .success)
    XCTAssertEqual(world.document.operations.count, before + 1_157)
    let canonical = JSONEncoder()
    canonical.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    canonical.dateEncodingStrategy = .iso8601
    let expected = try canonical.encode(world.document)
    let budget = 512 * 1_024
    XCTAssertGreaterThan(expected.count, 2 * budget)
    try WorldStore.save(world.document, to: file, maximumBytes: budget)
    XCTAssertLessThanOrEqual(try Data(contentsOf: file).count, budget)
    let full = try WorldStore.load(from: file, maximumBytes: budget)
    XCTAssertEqual(try canonical.encode(full), expected)
    let reopened = try service.loadRuntime(whileHolding: lock)
    let recoveredAgent = try XCTUnwrap(reopened.harness.findAgent(agent.hash))
    XCTAssertEqual(recoveredAgent.coordinate, agent.coordinate)
    XCTAssertEqual(recoveredAgent.primaryHoldingNumber, agent.primaryHoldingNumber)
    XCTAssertEqual(reopened.activity.map(\.id), world.activity.map(\.id))
    XCTAssertEqual(reopened.activity.filter { !$0.success }.count, 1)
    XCTAssertEqual(try canonical.encode(reopened.document), expected)
  }

  func testIndexedReplayRejectsDuplicateLateIdentityAndConflictingIndex() async throws {
    let (layout, id) = try await initialized()
    let service = PersistentWorldActions(layout: layout, worldID: id)
    let lock = try service.recoveredLock()
    defer { withExtendedLifetime(lock) {} }
    let runtime = try service.loadRuntime(whileHolding: lock)
    let agent = try runtime.harness.resolveAgent("agent")
    for _ in 0..<48 {
      _ = try runtime.run("holding select 2\nmove north\nholding select 1", for: agent)
    }
    let last = try XCTUnwrap(runtime.document.operations.last)
    var repeated = runtime.document
    repeated.events.append(.operationEnvelope(last))
    repeated.operations.append(last)
    XCTAssertThrowsError(try WorldRuntime(document: repeated, inventory: runtime.inventory))
    var mismatch = runtime.document
    mismatch.operations.swapAt(2, 3)
    XCTAssertThrowsError(try WorldRuntime(document: mismatch, inventory: runtime.inventory))
    let reopened = try WorldRuntime(document: runtime.document, inventory: runtime.inventory)
    XCTAssertEqual(reopened.activity, runtime.activity)
    XCTAssertEqual(reopened.harness.agents.first?.coordinate.y, -48)
  }
}

extension LongWorldJournalTests {
  private func recorded(_ layout: ProductLayout, _ id: String, turns: Int = 640) throws -> URL {
    let service = PersistentWorldActions(layout: layout, worldID: id)
    let lock = try service.recoveredLock()
    defer { withExtendedLifetime(lock) {} }
    let runtime = try service.loadRuntime(whileHolding: lock)
    let agent = try runtime.harness.resolveAgent("agent")
    for i in 0..<turns { _ = try runtime.run(i % 2 == 0 ? "move east" : "move west", for: agent) }
    let file = try layout.worldURL(for: id)
    try WorldStore.save(runtime.document, to: file)
    return file
  }

  func testTemplatePlanBindsSealedHistoryAndUnsavedTurns() async throws {
    let (layout, id) = try await initialized()
    let service = PersistentWorldActions(layout: layout, worldID: id)
    let lock = try service.recoveredLock()
    defer { withExtendedLifetime(lock) {} }
    let templates = WorldTemplateService()
    let first = try service.loadRuntime(whileHolding: lock)
    let second = try service.loadRuntime(whileHolding: lock)
    let file = try layout.worldURL(for: id)
    func sealed(_ runtime: WorldRuntime, _ commands: [String]) throws -> WorldRuntime {
      let agent = try runtime.harness.resolveAgent("agent")
      for index in 0..<510 {
        _ = try runtime.run(commands[index % 2], for: agent)
      }
      try WorldStore.save(runtime.document, to: file)
      let reopened = try service.loadRuntime(whileHolding: lock)
      let journal = try XCTUnwrap(reopened.document.journal)
      XCTAssertEqual(journal.sealedResidentEventCount, reopened.document.residentEvents.count)
      return reopened
    }
    func plan(_ runtime: WorldRuntime) throws -> WorldTemplatePlan {
      try templates.preflight(
        templateID: "default-khoros", inventory: XCTUnwrap(runtime.inventory), runtime: runtime)
    }
    func requireStale(_ plan: WorldTemplatePlan, _ runtime: WorldRuntime) throws {
      let inventory = try XCTUnwrap(runtime.inventory)
      XCTAssertThrowsError(try templates.apply(plan, inventory: inventory, runtime: runtime)) {
        XCTAssertEqual(($0 as? MikroKhorosError)?.issue.code, "world_template.plan_stale")
      }
    }
    let horizontal = try sealed(first, ["move east", "move west"])
    let original = try plan(horizontal)
    let same = try service.loadRuntime(whileHolding: lock)
    XCTAssertEqual(try plan(same).worldFingerprint, original.worldFingerprint)
    let vertical = try sealed(second, ["move north", "move south"])
    XCTAssertEqual(horizontal.document.operationCount, vertical.document.operationCount)
    XCTAssertEqual(
      horizontal.harness.agents.first?.coordinate, vertical.harness.agents.first?.coordinate)
    try requireStale(original, vertical)
    let fresh = try plan(vertical)
    let agent = try vertical.harness.resolveAgent("agent")
    _ = try vertical.run("move north", for: agent)
    try requireStale(fresh, vertical)
  }

  func testPreparedRecoveryRestoresExactPrefixAndKeepsForeignFiles() async throws {
    let (layout, id) = try await initialized()
    let file = try recorded(layout, id)
    let bytes = try Data(contentsOf: file)
    let directory = try WorldJournalFiles.directory(for: file, create: false)
    let foreign = directory.appendingPathComponent(String(repeating: "a", count: 64) + ".json")
    try Data("unrelated".utf8).write(to: foreign)
    let original = try Set(FileManager.default.contentsOfDirectory(atPath: directory.path))
    let service = PersistentWorldActions(layout: layout, worldID: id)
    let lock = try service.recoveredLock()
    defer { withExtendedLifetime(lock) {} }
    let runtime = try service.loadRuntime(whileHolding: lock)
    let agent = try runtime.harness.resolveAgent("agent")
    for _ in 0..<540 { _ = try runtime.run("move east", for: agent) }
    let transaction = try ProductStateTransaction.begin(
      targets: [file], affectedWorldIDs: [id], root: layout.canonicalRoot)
    try WorldStore.save(runtime.document, to: file)
    XCTAssertNotEqual(try Data(contentsOf: file), bytes)
    XCTAssertGreaterThan(
      try FileManager.default.contentsOfDirectory(atPath: directory.path).count, original.count)
    // Losing the in-process transaction is equivalent to exiting after the
    // new head was written, before a durable commit decision was published.
    try withExtendedLifetime(transaction) {
      try ProductStateTransaction.recoverPending(root: layout.canonicalRoot)
    }
    XCTAssertEqual(try Data(contentsOf: file), bytes)
    XCTAssertEqual(
      try Set(FileManager.default.contentsOfDirectory(atPath: directory.path)), original)
    XCTAssertEqual(try Data(contentsOf: foreign), Data("unrelated".utf8))
    let restored = try service.loadRuntime(whileHolding: lock)
    XCTAssertEqual(try restored.harness.resolveAgent("agent").coordinate.x, 0)
  }

  func testCommittedRecoveryRequiresReferencedPagesBeforeRetirement() async throws {
    let (layout, id) = try await initialized()
    let file = try recorded(layout, id)
    let service = PersistentWorldActions(layout: layout, worldID: id)
    let lock = try service.recoveredLock()
    defer { withExtendedLifetime(lock) {} }
    let transaction = try ProductStateTransaction.begin(
      targets: [file], affectedWorldIDs: [id], root: layout.canonicalRoot)
    let manager = FileManager.default
    let transactions = layout.canonicalRoot.appendingPathComponent("transactions")
    let directory = try XCTUnwrap(
      manager.contentsOfDirectory(at: transactions, includingPropertiesForKeys: nil).first)
    let marker = directory.appendingPathComponent("manifest.json")
    var manifest = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(contentsOf: marker)) as? [String: Any])
    var entries = try XCTUnwrap(manifest["entries"] as? [[String: Any]])
    entries[0]["stagedHash"] = SHA256Digest.hex(try Data(contentsOf: file))
    manifest["entries"] = entries
    manifest["state"] = "committed"
    try JSONSerialization.data(withJSONObject: manifest).write(to: marker, options: .atomic)
    let pages = try WorldJournalFiles.directory(for: file, create: false)
    let page = try XCTUnwrap(
      manager.contentsOfDirectory(at: pages, includingPropertiesForKeys: nil).first)
    let bytes = try Data(contentsOf: page)
    try manager.removeItem(at: page)
    XCTAssertThrowsError(try ProductStateTransaction.recoverPending(root: layout.canonicalRoot))
    XCTAssertTrue(manager.fileExists(atPath: marker.path))
    try bytes.write(to: page)
    try withExtendedLifetime(transaction) {
      try ProductStateTransaction.recoverPending(root: layout.canonicalRoot)
    }
    XCTAssertFalse(manager.fileExists(atPath: marker.path))
    _ = try service.loadRuntime(whileHolding: lock)
  }

  func testMissingTruncatedReorderedAndSubstitutedPagesFailClosed() async throws {
    let (layout, id) = try await initialized()
    let file = try recorded(layout, id, turns: 1_053)
    let original = try Data(contentsOf: file)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let head = try decoder.decode(WorldJournalFiles.Head.self, from: original)
    let directory = try WorldJournalFiles.directory(for: file, create: false)
    let pages = head.index.pages.map { directory.appendingPathComponent("\($0).json") }
    XCTAssertGreaterThanOrEqual(pages.count, 2)
    let bytes = try Data(contentsOf: pages[0])
    try bytes.dropLast().write(to: pages[0])
    XCTAssertThrowsError(try WorldStore.load(from: file))
    try Data(contentsOf: pages[1]).write(to: pages[0])
    XCTAssertThrowsError(try WorldStore.load(from: file))
    try FileManager.default.removeItem(at: pages[0])
    XCTAssertThrowsError(try WorldStore.load(from: file))
    try bytes.write(to: pages[0])
    let wrong = layout.worldsDirectoryURL.appendingPathComponent("\(InventoryIdentity.make()).json")
    try original.write(to: wrong)
    XCTAssertThrowsError(try WorldStore.load(from: wrong))
    try original.dropLast().write(to: file)
    XCTAssertThrowsError(try WorldStore.load(from: file))
    for references in [
      Array(head.index.pages.reversed()), [head.index.pages[0], head.index.pages[0]],
      [String(repeating: "../", count: 22)], Array(head.index.pages.dropLast()),
    ] {
      let index = WorldJournalFiles.Index(
        worldID: id, pages: references, eventCount: head.index.eventCount,
        operationCount: head.index.operationCount)
      try WorldJournalFiles.head(index: index, tail: head.tail, maximumBytes: 1_048_576)
        .write(to: file)
      XCTAssertThrowsError(try WorldStore.load(from: file))
    }
    try original.write(to: file)
    _ = try WorldStore.load(from: file)
  }

  func testDeleteAfterRenameReclaimsOnlyOwnedSegments() async throws {
    let (layout, id) = try await initialized()
    let file = try recorded(layout, id)
    let manager = FileManager.default
    let directory = try WorldJournalFiles.directory(for: file, create: false)
    let page = try XCTUnwrap(
      manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
    let bytes = try Data(contentsOf: page)
    let other = directory.appendingPathComponent("do-not-remove")
    try Data([1, 2, 3]).write(to: other)
    for command in [
      ["world", "rename", id, "Archive"],
      ["doctor"],
      ["world", "delete", id, "--yes"],
    ] {
      let result = await CommandExecutor.executeTranscript(
        arguments: command, layout: layout, maximumOutputBytes: 65_536)
      XCTAssertEqual(result.exitStatus, 0, result.standardError)
      if command.contains("rename") { XCTAssertEqual(try Data(contentsOf: page), bytes) }
    }
    XCTAssertFalse(manager.fileExists(atPath: file.path))
    XCTAssertFalse(manager.fileExists(atPath: page.path))
    XCTAssertEqual(try Data(contentsOf: other), Data([1, 2, 3]))
  }
}

extension LongWorldJournalTests {
  func testPartiallyRejectedResponseDoesNotSplitOneOperationAtAPageEdge() async throws {
    let (layout, id) = try await initialized()
    let service = PersistentWorldActions(layout: layout, worldID: id)
    let lock = try service.recoveredLock()
    defer { withExtendedLifetime(lock) {} }
    let runtime = try service.loadRuntime(whileHolding: lock)
    let agent = try runtime.harness.resolveAgent("agent")
    while runtime.document.eventCount < 1_020 { _ = try runtime.run("move east", for: agent) }
    for _ in 0..<8 {
      let result = try runtime.run("move east\npickup", for: agent)
      XCTAssertEqual(result.results.map(\.status), [.success, .error])
    }
    for _ in 0..<300 { _ = try runtime.run("move north", for: agent) }
    let file = try layout.worldURL(for: id)
    try WorldStore.save(runtime.document, to: file)
    let copy = try service.loadRuntime(whileHolding: lock)
    XCTAssertEqual(copy.document.operationCount, runtime.document.operationCount)
    XCTAssertEqual(copy.activity.map(\.id), runtime.activity.map(\.id))
    XCTAssertEqual(try copy.harness.resolveAgent("agent").coordinate, agent.coordinate)
  }
}

extension LongWorldJournalTests {
  func testARejectedTurnCanDrainAMessageBeforeASealedPage() async throws {
    let (layout, id) = try await initialized()
    let service = PersistentWorldActions(layout: layout, worldID: id)
    let lock = try service.recoveredLock()
    defer { withExtendedLifetime(lock) {} }
    let runtime = try service.loadRuntime(whileHolding: lock)
    let agent = try runtime.harness.resolveAgent("agent")
    _ = try runtime.sendMessage(to: agent, body: "run locally", sender: "human")
    try runtime.attachProfile(
      AIProfile(
        name: "replay", adapterID: "openai", transport: .openAIResponses, model: "offline"),
      to: agent)
    XCTAssertFalse(agent.pendingBroadcasts.isEmpty)
    XCTAssertEqual(try runtime.run("move nowhere", for: agent).status, .error)
    XCTAssertTrue(agent.pendingBroadcasts.isEmpty)
    for _ in 0..<600 { _ = try runtime.run("move north", for: agent) }
    let file = try layout.worldURL(for: id)
    try WorldStore.save(runtime.document, to: file)
    let restored = try WorldRuntime(
      document: WorldStore.load(from: file), inventory: runtime.inventory)
    let copy = try restored.harness.resolveAgent("agent")
    XCTAssertTrue(copy.pendingBroadcasts.isEmpty)
    XCTAssertEqual(copy.coordinate, agent.coordinate)
    XCTAssertEqual(restored.activity.map(\.id), runtime.activity.map(\.id))
  }

  func testMultiAgentCreditAndCustodySurviveSealingAndASecondAppend() async throws {
    let (layout, id) = try await initialized()
    let service = PersistentWorldActions(layout: layout, worldID: id)
    let lock = try service.recoveredLock()
    defer { withExtendedLifetime(lock) {} }
    let runtime = try service.loadRuntime(whileHolding: lock)
    let first = try runtime.harness.resolveAgent("agent")
    let second = try runtime.createAgent(name: "peer")
    _ = try runtime.addAgent(second)
    _ = try runtime.run("move south 20", for: first)
    _ = try runtime.run("move south 20", for: second)
    try runtime.deposit(CreditAmount(minorUnits: 135), to: first.wallet)
    for _ in 0..<160 {
      for agent in [first, second] {
        _ = try runtime.run("move east", for: agent)
        _ = try runtime.run("move west", for: agent)
      }
    }
    let file = try layout.worldURL(for: id)
    try runtime.persistForTransaction(to: file)
    let prior = try XCTUnwrap(runtime.document.journal)
    XCTAssertGreaterThan(prior.packedOperationCount, 500)
    for action in [
      "backpack open", "move east 4", "holding select 2", "pickup", "backpack close", "drop",
    ] {
      XCTAssertEqual(try runtime.run(action, for: first).status, .success, action)
    }
    XCTAssertEqual(try runtime.run("holding select 2\npickup", for: second).status, .success)
    XCTAssertEqual(runtime.creditService.custodyOwner(for: first.wallet.hash), second.hash)
    try runtime.deposit(CreditAmount(minorUnits: 365), to: first.wallet)
    for _ in 0..<540 { _ = try runtime.run("move north", for: second) }
    try runtime.persistForTransaction(to: file)
    let after = try XCTUnwrap(runtime.document.journal)
    XCTAssertGreaterThan(after.pages.count, prior.pages.count)
    XCTAssertTrue(after.pages.starts(with: prior.pages))
    let data = try Data(contentsOf: file)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let head = try decoder.decode(WorldJournalFiles.Head.self, from: data)
    XCTAssertEqual(head.tail.credit?.chain.count, 0)
    let doc = try WorldStore.load(from: file)
    let reopened = try WorldRuntime(document: doc, inventory: runtime.inventory)
    try reopened.creditService.verify()
    XCTAssertEqual(reopened.creditService.custodyOwner(for: first.wallet.hash), second.hash)
    XCTAssertEqual(try reopened.creditService.balance(for: first.wallet.hash).minorUnits, 500)
    XCTAssertEqual(
      reopened.creditService.chain.map(\.recordID), runtime.creditService.chain.map(\.recordID))
    XCTAssertEqual(try reopened.harness.resolveAgent(second.hash).coordinate, second.coordinate)
    XCTAssertEqual(reopened.activity.map(\.id), runtime.activity.map(\.id))
    var invalid = doc
    let valid = try XCTUnwrap(doc.credit)
    invalid.credit = CreditServiceSnapshot(
      worldID: valid.worldID, authority: valid.authority, chain: Array(valid.chain.dropLast()))
    XCTAssertThrowsError(try WorldStore.save(invalid, to: file))
    XCTAssertEqual(try Data(contentsOf: file), data)
    XCTAssertThrowsError(try WorldRuntime(document: invalid, inventory: runtime.inventory))
  }
}

extension LongWorldJournalTests {
  func testIndependentWriterVerifiesSealedPagesAndHeadBeforePublishing() async throws {
    let (layout, id) = try await initialized()
    let file = try recorded(layout, id)
    let old = try WorldStore.load(from: file)
    let root = try WorldJournalFiles.directory(for: file, create: false)
    let name = try XCTUnwrap(old.journal?.pages.first)
    let page = root.appendingPathComponent("\(name).json")
    let bytes = try Data(contentsOf: page)
    let head = try Data(contentsOf: file)
    let manager = FileManager.default
    try manager.removeItem(at: page)
    XCTAssertThrowsError(try WorldStore.save(old, to: file))
    XCTAssertEqual(try Data(contentsOf: file), head)
    try bytes.write(to: page)
    let restored = try WorldStore.load(from: file)
    var renamed = restored
    renamed.worldName = "Second version"
    try WorldStore.save(renamed, to: file)
    let changed = try Data(contentsOf: file)
    XCTAssertNotEqual(changed, head)
    XCTAssertThrowsError(try WorldStore.save(restored, to: file))
    XCTAssertEqual(try Data(contentsOf: file), changed)
    #if !os(Windows)
      let elsewhere = layout.canonicalRoot.appendingPathComponent("not-a-page")
      try manager.moveItem(at: page, to: elsewhere)
      try manager.createSymbolicLink(at: page, withDestinationURL: elsewhere)
      XCTAssertThrowsError(try WorldStore.load(from: file))
      try manager.removeItem(at: page)
      try manager.moveItem(at: elsewhere, to: page)
      try manager.moveItem(at: root, to: elsewhere)
      try manager.createSymbolicLink(at: root, withDestinationURL: elsewhere)
      XCTAssertThrowsError(try WorldStore.load(from: file))
      XCTAssertThrowsError(try WorldStore.save(renamed, to: file))
      XCTAssertEqual(try Data(contentsOf: file), changed)
    #endif
  }

  func testStalePublicHistoryEditsCannotOverwriteANewerHead() async throws {
    for remaining in [639, 0] {
      let (layout, id) = try await initialized()
      let file = try recorded(layout, id)
      var stale = try WorldStore.load(from: file)
      var next = stale
      next.worldName = "Updated elsewhere"
      try WorldStore.save(next, to: file)
      let committed = try Data(contentsOf: file)

      // Mutating the public arrays materializes a complete portable copy.
      // Both the long and short replacement still derive from the old head.
      stale.events.removeLast(2 * (640 - remaining))
      stale.operations.removeLast(640 - remaining)
      XCTAssertThrowsError(try WorldStore.save(stale, to: file))
      let unchanged = try Data(contentsOf: file) == committed
      XCTAssertTrue(unchanged)
      let portable = layout.canonicalRoot.appendingPathComponent("snapshot.json")
      try WorldStore.save(stale, to: portable)
      XCTAssertEqual(try WorldStore.load(from: portable), stale)
    }
  }

  func testExhaustedJournalBudgetLeavesTheLastCommitReadable() async throws {
    let (layout, id) = try await initialized()
    let file = try recorded(layout, id)
    let committed = try Data(contentsOf: file)
    let service = PersistentWorldActions(layout: layout, worldID: id)
    let lock = try service.recoveredLock()
    defer { withExtendedLifetime(lock) {} }
    let runtime = try service.loadRuntime(whileHolding: lock)
    let agent = try runtime.harness.resolveAgent("agent")
    for _ in 0..<192 { _ = try runtime.run("move north", for: agent) }
    // Reach the production guard without allocating a half-gigabyte fixture.
    for limit in ["pageBytes", "events"] {
      var atCapacity = runtime.document
      switch limit {
      case "pageBytes": atCapacity.journal?.pageBytes = WorldJournal.maximumPageBytesTotal
      default: atCapacity.journal?.packedEventCount = WorldJournal.maximumEvents
      }
      XCTAssertThrowsError(try WorldStore.save(atCapacity, to: file)) { error in
        let issue = (error as? MikroKhorosError)?.issue
        XCTAssertEqual(issue?.code, "world.journal_limit")
        XCTAssertEqual(issue?.details["limit"], limit)
      }
      XCTAssertEqual(try Data(contentsOf: file), committed)
      XCTAssertEqual(try WorldStore.load(from: file).operationCount, 641)
    }
    try WorldStore.save(runtime.document, to: file)
    XCTAssertEqual(try WorldStore.load(from: file).operationCount, 833)
  }

  func testFailedHeadPublicationDiscardsNewPagesAndPreservesPriorFiles() async throws {
    let (layout, id) = try await initialized()
    let file = try recorded(layout, id)
    let bytes = try Data(contentsOf: file)
    let service = PersistentWorldActions(layout: layout, worldID: id)
    let lock = try service.recoveredLock()
    defer { withExtendedLifetime(lock) {} }
    let runtime = try service.loadRuntime(whileHolding: lock)
    let agent = try runtime.harness.resolveAgent("agent")
    for _ in 0..<530 { _ = try runtime.run("move north", for: agent) }
    let directory = try WorldJournalFiles.directory(for: file, create: false)
    let foreign = Data(#"{"version":1,"worldID":"\#(id)"}"#.utf8)
    let path = directory.appendingPathComponent("\(SHA256Digest.hex(foreign)).json")
    try foreign.write(to: path)
    let manager = FileManager.default
    let original = try Set(manager.contentsOfDirectory(atPath: directory.path))
    var tooLarge = runtime.document
    tooLarge.worldName = String(repeating: "x", count: 262_144)
    XCTAssertThrowsError(try WorldStore.save(tooLarge, to: file, maximumBytes: 262_144))
    XCTAssertEqual(try Set(manager.contentsOfDirectory(atPath: directory.path)), original)
    XCTAssertEqual(try Data(contentsOf: file), bytes)
    try WorldJournalRecovery.collect(url: file, worldID: id)
    XCTAssertEqual(try Data(contentsOf: path), foreign)
    try runtime.persistForTransaction(to: file)
    let restored = try service.loadRuntime(whileHolding: lock)
    XCTAssertEqual(try restored.harness.resolveAgent("agent").coordinate.y, -530)
  }

  func testPortableSingleFileCopyHonorsTheLimitAndAllLogicalRecords() async throws {
    let (layout, id) = try await initialized()
    let file = try recorded(layout, id)
    let document = try WorldStore.load(from: file)
    let target = layout.canonicalRoot.appendingPathComponent("portable.json")
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    let canonical = try encoder.encode(document)
    XCTAssertThrowsError(
      try WorldStore.save(document, to: target, maximumBytes: canonical.count - 1))
    XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
    try WorldStore.save(document, to: target, maximumBytes: canonical.count)
    XCTAssertEqual(try Data(contentsOf: target), canonical)
    let copy = try WorldStore.load(from: target)
    XCTAssertNil(copy.journal)
    XCTAssertEqual(copy, document)
  }

  func testCorrectlyHashedInvalidColumnsAndDuplicateIdentitiesStillFailReplay() async throws {
    let (layout, id) = try await initialized()
    let file = try recorded(layout, id, turns: 1_090)
    let headBytes = try Data(contentsOf: file)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let head = try decoder.decode(WorldJournalFiles.Head.self, from: headBytes)
    let index = head.index
    let pages = try WorldJournalFiles.directory(for: file, create: false)
    let last = try XCTUnwrap(index.pages.last)
    let valid = try WorldJournalFiles.page(in: pages, digest: last, maximumBytes: 1_048_576)
    let firstID = try XCTUnwrap(WorldStore.load(from: file).journal?.runs.first?.ids.first)
    XCTAssertGreaterThanOrEqual(index.pages.count, 2)
    let service = PersistentWorldActions(layout: layout, worldID: id)
    let lock = try service.recoveredLock()
    defer { withExtendedLifetime(lock) {} }
    func altered(_ change: (inout [String: Any]) throws -> Void) throws {
      var page = try XCTUnwrap(JSONSerialization.jsonObject(with: valid) as? [String: Any])
      var runs = try XCTUnwrap(page["runs"] as? [[String: Any]])
      XCTAssertFalse(runs.isEmpty)
      try change(&runs[0])
      page["runs"] = runs
      let modified = try JSONSerialization.data(withJSONObject: page)
      let digest = SHA256Digest.hex(modified)
      let corrupted = pages.appendingPathComponent("\(digest).json")
      try modified.write(to: corrupted)
      var refs = index.pages
      refs[refs.count - 1] = digest
      let next = WorldJournalFiles.Index(
        worldID: id, pages: refs, eventCount: index.eventCount, operationCount: index.operationCount
      )
      try WorldJournalFiles.head(index: next, tail: head.tail, maximumBytes: 1_048_576).write(
        to: file)
      XCTAssertThrowsError(try service.loadRuntime(whileHolding: lock))
      try headBytes.write(to: file)
      try FileManager.default.removeItem(at: corrupted)
    }
    try altered { $0["seconds"] = [] }
    try altered { $0["before"] = -1 }
    try altered { $0["extra"] = "unrecognized field" }
    try altered { run in
      var choices = try XCTUnwrap(run["choices"] as? [Int])
      choices[0] = Int.max
      run["choices"] = choices
    }
    try altered { run in
      var seconds = try XCTUnwrap(run["seconds"] as? [Int])
      seconds[0] = Int.max
      run["seconds"] = seconds
    }
    for invalid in ["invalid", firstID] {
      try altered { run in
        var ids = try XCTUnwrap(run["ids"] as? [String])
        ids[0] = invalid
        run["ids"] = ids
      }
    }
    for command in ["move sideways", "object (emit)", "move east\nmove west"] {
      try altered { run in
        var patterns = try XCTUnwrap(run["patterns"] as? [[String: Any]])
        patterns[0]["command"] = command
        run["patterns"] = patterns
      }
    }
    let validWorld = try service.loadRuntime(whileHolding: lock)
    XCTAssertEqual(try validWorld.harness.resolveAgent("agent").coordinate.x, 0)
  }

  func testActivityWindowWrapsWithoutLosingHistoricalOperations() async throws {
    let (layout, id) = try await initialized()
    let service = PersistentWorldActions(layout: layout, worldID: id)
    let lock = try service.recoveredLock()
    defer { withExtendedLifetime(lock) {} }
    let runtime = try service.loadRuntime(whileHolding: lock)
    let agent = try runtime.harness.resolveAgent("agent")
    let count = runtime.document.operationCount
    let file = try layout.worldURL(for: id)
    for turn in 0..<10_121 {
      _ = try runtime.runExperimentTurn(turn % 17 == 0 ? "move sideways" : "move east", for: agent)
      if turn % 512 == 511 { try runtime.persistForTransaction(to: file) }
    }
    _ = try runtime.run("move east\nholding select 3\nmove north", for: agent)
    try runtime.persistForTransaction(to: file)
    let copy = try service.loadRuntime(whileHolding: lock)
    XCTAssertEqual(copy.document.operationCount, count + 10_124)
    XCTAssertEqual(copy.activity.count, 10_000)
    XCTAssertEqual(copy.activity.map(\.id), runtime.activity.map(\.id))
    XCTAssertEqual(copy.activity.map(\.code), runtime.activity.map(\.code))
    XCTAssertEqual(try copy.harness.resolveAgent("agent").coordinate, agent.coordinate)
  }
}

extension LongWorldJournalTests {
  func testScratchpadSealsExactUTF8AndEveryInvocationIdentity() async throws {
    let (layout, id) = try await initialized()
    let service = PersistentWorldActions(layout: layout, worldID: id)
    let lock = try service.recoveredLock()
    defer { withExtendedLifetime(lock) {} }
    let runtime = try service.loadRuntime(whileHolding: lock)
    let agent = try runtime.harness.resolveAgent("agent")
    let composed = "th\u{1eed}"
    let decomposed = "thu\u{031b}\u{0309}"
    XCTAssertEqual(composed, decomposed)
    XCTAssertNotEqual(Data(composed.utf8), Data(decomposed.utf8))
    let setup = [
      "backpack open", "drop", "move east", "pickup", "backpack close",
      "object (write (\"\(composed)\"))", "object (write (\"\(decomposed)\"))",
    ]
    let commands = setup + Array(repeating: "object (read)", count: 523)
    for command in commands {
      XCTAssertEqual(try runtime.runExperimentTurn(command, for: agent), .success)
    }
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let expected = try encoder.encode(runtime.document)
    let file = try layout.worldURL(for: id)
    try runtime.persistForTransaction(to: file)
    let current = try service.loadRuntime(whileHolding: lock)
    XCTAssertEqual(try encoder.encode(current.document), expected)
    let restored = try current.harness.resolveAgent(agent.hash)
    let value = try current.harness.invokeHeld(for: restored, function: "read", arguments: [])
    XCTAssertEqual(Data(value.utf8), Data(decomposed.utf8))
    var run = try XCTUnwrap(current.document.journal?.runs.first { !$0.invocations.isEmpty })
    let firstCall = try XCTUnwrap(run.invocations.firstIndex { $0 != nil })
    let valid = run
    run.invocations[firstCall] = nil
    XCTAssertThrowsError(try run.validate())
    run = valid
    run.invocations[firstCall] = run.ids[firstCall]
    XCTAssertThrowsError(try run.validate())
    run = valid
    run.invocations.removeLast()
    XCTAssertThrowsError(try run.validate())

    let runIndex = try XCTUnwrap(current.document.journal?.runs.firstIndex(of: valid))
    let second = try XCTUnwrap(valid.invocations[firstCall + 1])
    let rawOperation = try XCTUnwrap(current.document.residentOperations.first?.operationID)
    _ = try WorldRuntime(document: current.document, inventory: current.inventory)
    for (kind, repeated) in [
      ("invocation", second), ("sealed operation", valid.ids[firstCall + 1]),
      ("resident operation", rawOperation),
    ] {
      var invalid = current.document
      invalid.journal?.runs[runIndex].invocations[firstCall] = repeated
      XCTAssertThrowsError(
        try WorldRuntime(document: invalid, inventory: current.inventory),
        "accepted an invocation that reuses a \(kind) identity")
    }
  }
}
