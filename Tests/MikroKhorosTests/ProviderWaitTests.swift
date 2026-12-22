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

final class ProviderWaitTests: XCTestCase {
  private struct Client: AICompleting {
    let receive: @Sendable (AICompletionInvocation) async throws -> AICompletionResult
    func complete(_ invocation: AICompletionInvocation) async throws -> AICompletionResult {
      try await receive(invocation)
    }
  }

  private func product() async throws -> (ProductLayout, String, String) {
    let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("provider-wait-\(UUID().uuidString)", isDirectory: true)
    let root = directory.appendingPathComponent("product", isDirectory: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
    let layout = ProductLayout(canonicalRoot: root)
    let result = await CommandExecutor.executeTranscript(
      arguments: ["init"], layout: layout, maximumOutputBytes: 16_384)
    XCTAssertEqual(result.exitStatus, 0, result.standardError)
    let lock = try ProductStateLock(root: root)
    defer { withExtendedLifetime(lock) {} }
    let world = try XCTUnwrap(WorldCatalogStore(url: layout.catalogURL).currentWorld)
    let actions = PersistentWorldActions(layout: layout, worldID: world.id)
    let runtime = try actions.loadRuntime(whileHolding: lock)
    let agent = try runtime.harness.resolveAgent("agent")
    let profile = try AIProfile(
      name: "Research", adapterID: "codex", transport: .localCLI, model: "default")
    let agents = try AgentStore(url: layout.agentURL)
    try agents.setProfile(profile, for: agent.hash)
    try agents.save()
    try runtime.attachProfile(profile, to: agent)
    _ = try runtime.sendMessage(to: agent, body: "Move once", sender: "human")
    try ProductWorldWriter.save(runtime, to: layout.worldURL(for: world.id))
    return (layout, world.id, agent.hash)
  }

  func testProviderWaitAllowsReadRejectsDuplicateAndCommitsExactlyOneResponse() async throws {
    let (layout, world, agent) = try await product()
    let service = PendingAgentTurns(layout: layout, worldID: world)
    let client = Client { _ in
      let agents = try ProductReadContext(layout: layout, acquisitionTimeout: 0.2).agentStore()
      XCTAssertEqual(agents.allAgents().first?.id, agent)
      do {
        _ = try await service.process(
          agentID: agent,
          using: Client { _ in
            XCTFail("an identical request must not reach a second provider")
            return AICompletionResult(assistantText: "move west")
          })
        XCTFail("expected the pending request to be busy")
      } catch let error as MikroKhorosError {
        XCTAssertEqual(error.issue.code, "agent.request_busy")
      }
      return AICompletionResult(assistantText: "move east")
    }
    let turn = try await service.process(agentID: agent, using: client)
    XCTAssertEqual(turn?.status, .success)
    let second = try await service.process(agentID: agent, using: client)
    XCTAssertNil(second)
    let runtime = try ProductReadContext(layout: layout).worldRuntime(worldID: world)
    XCTAssertEqual(runtime.harness.findAgent(agent)?.coordinate.x, 1)
    XCTAssertTrue(try XCTUnwrap(runtime.harness.findAgent(agent)).pendingBroadcasts.isEmpty)
    XCTAssertFalse(runtime.document.histories[agent, default: []].isEmpty)
  }

  func testProviderReplyAfterInterleavedWorldChangeDoesNotApplyOrAcknowledge() async throws {
    let (layout, world, agent) = try await product()
    let service = PendingAgentTurns(layout: layout, worldID: world)
    let client = Client { _ in
      let lock = try ProductStateLock(root: layout.canonicalRoot, acquisitionTimeout: 0.25)
      defer { withExtendedLifetime(lock) {} }
      let url = try layout.worldURL(for: world)
      var changed = try WorldStore.load(from: url)
      let catalog = try WorldCatalogStore(url: layout.catalogURL)
      _ = try catalog.rename(world, name: "New experiment")
      changed.worldName = "New experiment"
      try WorldStore.save(changed, to: url)
      try catalog.save()
      return AICompletionResult(assistantText: "move east")
    }
    do {
      _ = try await service.process(agentID: agent, using: client)
      XCTFail("a stale answer must not change the world")
    } catch let error as MikroKhorosError {
      XCTAssertEqual(error.issue.code, "agent.request_changed")
    }
    let runtime = try ProductReadContext(layout: layout).worldRuntime(worldID: world)
    XCTAssertEqual(runtime.document.worldName, "New experiment")
    XCTAssertEqual(runtime.harness.findAgent(agent)?.coordinate.x, 0)
    XCTAssertFalse(try XCTUnwrap(runtime.harness.findAgent(agent)).pendingBroadcasts.isEmpty)
  }

  func testPreResetAnswerCannotCommitOrReleaseReplacementLeaseAfterExactRestore() async throws {
    let (layout, world, agent) = try await product()
    let service = PendingAgentTurns(layout: layout, worldID: world)
    let root = layout.canonicalRoot
    let backup = root.deletingLastPathComponent().appendingPathComponent(
      "fixture", isDirectory: true)
    try FileManager.default.copyItem(at: root, to: backup)
    let started = expectation(description: "pre-reset request is waiting")
    let gate = AsyncStream<Void>.makeStream()
    defer { gate.continuation.finish() }
    let original = Task {
      do {
        _ = try await service.process(
          agentID: agent,
          using: Client { _ in
            started.fulfill()
            for await _ in gate.stream {}
            return AICompletionResult(assistantText: "move west")
          })
        XCTFail("the answer belongs to the previous product generation")
      } catch {
        XCTAssertEqual((error as? MikroKhorosError)?.issue.code, "agent.request_changed")
      }
    }
    await fulfillment(of: [started], timeout: 5)
    try ProductDataResetService(root: root).resetNonInteractive(destructive: true, confirmed: true)
    do {
      let lock = try ProductStateLock(root: root, acquisitionTimeout: 0.25)
      defer { withExtendedLifetime(lock) {} }
      for entry in try FileManager.default.contentsOfDirectory(
        at: backup, includingPropertiesForKeys: nil)
      {
        try FileManager.default.copyItem(
          at: entry, to: root.appendingPathComponent(entry.lastPathComponent))
      }
    }
    let current = try await service.process(
      agentID: agent,
      using: Client { _ in
        gate.continuation.finish()
        await original.value
        do {
          _ = try await service.process(
            agentID: agent,
            using: Client { _ in
              XCTFail("a late release removed the replacement lease")
              return AICompletionResult(assistantText: "move north")
            })
          XCTFail("the replacement request must remain busy")
        } catch let error as MikroKhorosError {
          XCTAssertEqual(error.issue.code, "agent.request_busy")
        }
        return AICompletionResult(assistantText: "move east")
      })
    XCTAssertEqual(current?.status, .success)
    let reopened = try ProductReadContext(layout: layout).worldRuntime(worldID: world)
    XCTAssertEqual(reopened.harness.findAgent(agent)?.coordinate.x, 1)
  }

  func testProviderLeaseUsesTheOriginalAgentAndGenerationSpelling() async throws {
    let (layout, world, agent) = try await product()
    let root = layout.canonicalRoot
    let marker = root.deletingLastPathComponent()
      .appendingPathComponent(".\(root.lastPathComponent).reset-generation")
    let generation = String(repeating: "abC901D4", count: 4)
    try Data("\(generation)\n".utf8).write(to: marker)
    let owner = root.appendingPathComponent("provider-requests")
      .appendingPathComponent("\(agent)-\(generation)")
      .appendingPathComponent("command.lock/owner")
    let turn = try await PendingAgentTurns(layout: layout, worldID: world).process(
      agentID: agent,
      using: Client { _ in
        XCTAssertTrue(FileManager.default.fileExists(atPath: owner.path))
        return AICompletionResult(assistantText: "move east")
      })
    XCTAssertEqual(turn?.status, .success)
    XCTAssertFalse(FileManager.default.fileExists(atPath: owner.path))
  }

  func testProviderRejectsNonASCIIGenerationBeforeCreatingAnyLease() async throws {
    let (layout, world, agent) = try await product()
    let root = layout.canonicalRoot
    let marker = root.deletingLastPathComponent()
      .appendingPathComponent(".\(root.lastPathComponent).reset-generation")
    try Data(String(repeating: "Ａ", count: 32).utf8).write(to: marker)
    do {
      _ = try await PendingAgentTurns(layout: layout, worldID: world).process(
        agentID: agent,
        using: Client { _ in
          XCTFail("an invalid generation must never reach a provider")
          return AICompletionResult(assistantText: "move east")
        })
      XCTFail("expected the invalid generation to be rejected")
    } catch let error as MikroKhorosError {
      XCTAssertTrue(
        ["agent.request_changed", "product.reset_recovery_failed"].contains(error.issue.code))
    }
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: root.appendingPathComponent("provider-requests").path))
  }

  #if !os(Windows)
    func testProviderRejectsLinksAtEveryLeaseLevelAndKeepsTheTurnForRetry() async throws {
      let (layout, world, agent) = try await product()
      let root = layout.canonicalRoot
      let manager = FileManager.default
      let service = PendingAgentTurns(layout: layout, worldID: world)
      let outside = root.deletingLastPathComponent().appendingPathComponent("outside")
      try manager.createDirectory(at: outside, withIntermediateDirectories: false)
      let marker = outside.appendingPathComponent("marker")
      let contents = Data("untouched".utf8)
      try contents.write(to: marker)
      let parent = root.appendingPathComponent("provider-requests")
      let directory = parent.appendingPathComponent(agent)
      let lock = directory.appendingPathComponent("command.lock")
      let owner = lock.appendingPathComponent("owner")
      for link in [parent, directory, lock, owner] {
        try manager.createDirectory(
          at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try manager.createSymbolicLink(
          at: link, withDestinationURL: link == owner ? marker : outside)
        do {
          _ = try await service.process(
            agentID: agent,
            using: Client { _ in
              XCTFail("a redirected lease must never reach the provider")
              return AICompletionResult(assistantText: "move east")
            })
          XCTFail("expected the redirected lease to be rejected")
        } catch let error as MikroKhorosError {
          XCTAssertEqual(error.issue.code, "agent.request_changed")
        }
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: outside.path), ["marker"])
        XCTAssertEqual(try Data(contentsOf: marker), contents)
        try manager.removeItem(at: link)
      }
      try manager.removeItem(at: lock)
      let retry = try await service.process(
        agentID: agent,
        using: Client { _ in
          XCTAssertTrue(FileManager.default.fileExists(atPath: owner.path))
          return AICompletionResult(assistantText: "move east")
        })
      XCTAssertEqual(retry?.status, .success)
    }
  #endif

  func testProviderFailurePreservesUnreadMessageForRetry() async throws {
    let (layout, world, agent) = try await product()
    let service = PendingAgentTurns(layout: layout, worldID: world)
    do {
      _ = try await service.process(
        agentID: agent, using: Client { _ in throw URLError(.timedOut) })
      XCTFail("expected a transport error")
    } catch let error as URLError {
      XCTAssertEqual(error.code, .timedOut)
    }
    let turn = try await service.process(
      agentID: agent,
      using: Client { _ in
        AICompletionResult(assistantText: "move east")
      })
    XCTAssertEqual(turn?.status, .success)
  }
}
