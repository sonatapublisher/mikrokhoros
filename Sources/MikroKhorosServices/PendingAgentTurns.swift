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

import Crypto
import Foundation
import MikroKhoros

/// The provider sees a bounded immutable invocation. It never receives a
/// live store. Only a matching, reloaded world can consume the response.
package struct PendingAgentTurns: Sendable {
  private let layout: ProductLayout
  private let worldID: String

  package init(layout: ProductLayout, worldID: String) {
    self.layout = layout
    self.worldID = worldID
  }

  private struct Plan {
    let invocation: AICompletionInvocation
    let configuration: RuntimeConfiguration
    let generation: String
    let revisions: [SHA256.Digest]
  }

  /// The second pass reuses the runtime's full output validation, history,
  /// continuation, acknowledgement, ledger and replay logic. The external
  /// request has already completed and must never be issued a second time.
  private struct CapturedResponse: AICompleting {
    let invocation: AICompletionInvocation
    let result: Result<AICompletionResult, Error>

    func complete(_ current: AICompletionInvocation) async throws -> AICompletionResult {
      guard invocation == current else { throw PendingAgentTurns.changed }
      return try result.get()
    }
  }

  private static var changed: MikroKhorosError {
    .runtime(
      "agent.request_changed",
      "the world or agent changed while a provider was responding",
      suggestions: ["review the current agent and retry the unread notification"])
  }

  private var actions: PersistentWorldActions {
    PersistentWorldActions(layout: layout, worldID: worldID)
  }

  package func process(agentID: String, using client: (any AICompleting)? = nil) async throws
    -> AgentTurn?
  {
    guard InventoryIdentity.isValid(agentID), InventoryIdentity.isValid(worldID) else {
      throw Self.changed
    }
    guard let (plan, lease) = try prepare(agentID: agentID) else { return nil }
    defer { withExtendedLifetime(lease) {} }
    try Task.checkCancellation()
    let provider = client ?? AICompletionClient(limits: plan.configuration.runtime)
    let response: Result<AICompletionResult, Error>
    do {
      response = .success(try await provider.complete(plan.invocation))
    } catch {
      response = .failure(error)
    }
    try Task.checkCancellation()
    return try await consume(agentID: agentID, plan: plan, response: response)
  }

  private func prepare(agentID: String) throws -> (Plan, ProductStateLock)? {
    let lock = try actions.recoveredLock()
    defer { withExtendedLifetime(lock) {} }
    let runtime = try actions.loadRuntime(whileHolding: lock)
    guard let agent = runtime.harness.findAgent(agentID), agent.isInWorld else {
      throw Self.changed
    }
    guard let invocation = try runtime.pendingInvocation(for: agent) else { return nil }
    let generation = try ProductDataResetService.generation(whileHolding: lock)
    let plan = try Plan(
      invocation: invocation, configuration: runtime.configuration,
      generation: generation, revisions: revisions())
    return try (plan, providerLease(agentID: agentID, generation: generation))
  }

  /// Rebuild each component from the on-disk ASCII alphabet. Preserve case
  /// so older clients and restored roots still contend for the same lease.
  private static func leaseComponent(_ value: String) throws -> String {
    let alphabet = "0123456789abcdefABCDEF".utf8
    guard value.utf8.count == 32 else { throw changed }
    let digits = try value.utf8.map { byte in
      guard let digit = alphabet.first(where: { $0 == byte }) else { throw changed }
      return digit
    }
    return String(decoding: digits, as: UTF8.self)
  }

  /// Acquire while the product is locked, then keep only this per-agent
  /// lease during the network wait. Reset can delete the whole directory.
  /// A late release must never unlink a new generation's active lease.
  private func providerLease(agentID: String, generation: String) throws -> ProductStateLock {
    var key = try Self.leaseComponent(agentID)
    if !generation.isEmpty { key += "-" + (try Self.leaseComponent(generation)) }
    let parent = layout.canonicalRoot.resolvingSymlinksInPath()
      .appendingPathComponent("provider-requests", isDirectory: true)
    let directory = parent.appendingPathComponent(key, isDirectory: true)
    let lock = directory.appendingPathComponent("command.lock", isDirectory: true)
    let owner = lock.appendingPathComponent("owner", isDirectory: false)
    let manager = FileManager.default
    for item in [parent, directory, lock, owner] {
      guard (try? manager.destinationOfSymbolicLink(atPath: item.path)) == nil,
        item.resolvingSymlinksInPath().path == item.path
      else { throw Self.changed }
      if manager.fileExists(atPath: item.path) {
        let type = try manager.attributesOfItem(atPath: item.path)[.type] as? FileAttributeType
        guard type == (item == owner ? .typeRegular : .typeDirectory) else { throw Self.changed }
      }
    }
    do {
      return try ProductStateLock(root: directory, acquisitionTimeout: 0)
    } catch ProductStateLockError.timedOut {
      throw MikroKhorosError.runtime(
        "agent.request_busy", "this agent already has a pending provider request")
    }
  }

  /// Called only after the bounded stores have loaded under the product lock.
  private func revisions() throws -> [SHA256.Digest] {
    try [layout.worldURL(for: worldID), layout.inventoryURL, layout.agentURL, layout.treasuryURL]
      .map {
        SHA256.hash(data: try Data(contentsOf: $0, options: [.mappedIfSafe]))
      }
  }

  private func consume(
    agentID: String, plan: Plan, response: Result<AICompletionResult, Error>
  ) async throws -> AgentTurn? {
    let lock = try actions.recoveredLock()
    defer { withExtendedLifetime(lock) {} }
    try Task.checkCancellation()
    guard try plan.generation == ProductDataResetService.generation(whileHolding: lock) else {
      throw Self.changed
    }
    let runtime = try actions.loadRuntime(whileHolding: lock)
    guard plan.configuration == runtime.configuration, try revisions() == plan.revisions,
      let agent = runtime.harness.findAgent(agentID), agent.isInWorld,
      try runtime.pendingInvocation(for: agent) == plan.invocation
    else { throw Self.changed }
    let captured = CapturedResponse(invocation: plan.invocation, result: response)
    let outcome: Result<AgentTurn?, Error> = try await ProductApplicationTransactionCoordinator(
      layout: layout
    ).run(
      .worldRuntime(worldID: worldID), whileHolding: lock
    ) {
      let turn: AgentTurn?
      do {
        turn = try await runtime.handlePendingRequest(for: agent, using: captured)
      } catch {
        // The provider failed. Clear a broken continuation but leave the
        // unread source available. Persistence errors still roll back.
        guard case .failure = response else { throw error }
        try ProductWorldWriter.save(runtime, to: layout.worldURL(for: worldID))
        return .failure(error)
      }
      guard let turn else { throw Self.changed }
      try ProductWorldWriter.save(runtime, to: layout.worldURL(for: worldID))
      return .success(turn)
    }
    return try outcome.get()
  }
}
