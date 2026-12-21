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

/// A single piped experiment may reuse its reconstructed graph. It owns no
/// lock while reading stdin or delivering results. A change by another client
/// ends the series instead of silently mixing two sets of conditions.
package final class WorldExperiment {
  package static let maximumBatchSize = 512
  package static let maximumLineBytes = 64 * 1_024
  package static let maximumBatchBytes = 8 * 1_024 * 1_024

  package struct Progress: Encodable, Sendable {
    package let worldID: String
    package let agentID: String
    package let committed: Int
    package let rejected: Int
    package let operations: Int
    package let events: Int
  }

  private let service: PersistentWorldActions
  private let agentID: String
  private let runtime: WorldRuntime
  private var revision: Revision
  private var committed = 0
  private var rejected = 0

  package init(
    service: PersistentWorldActions, runtime: WorldRuntime, agentID: String,
    expectedOperations: Int? = nil, whileHolding lock: ProductStateLock
  ) throws {
    try lock.validate(protecting: service.layout.canonicalRoot)
    guard runtime.document.worldID == service.worldID,
      runtime.inventory?.url.standardizedFileURL == service.layout.inventoryURL,
      runtime.harness.findAgent(agentID)?.isInWorld == true
    else {
      throw MikroKhorosError.runtime("agent.not_in_world", "the experiment needs an active agent")
    }
    if let expectedOperations, expectedOperations != runtime.document.operationCount {
      throw MikroKhorosError.runtime(
        "experiment.cursor_mismatch",
        "expected \(expectedOperations) world operations, found \(runtime.document.operationCount)")
    }
    self.service = service
    self.runtime = runtime
    self.agentID = agentID
    revision = try Revision(service: service, runtime: runtime, lock: lock)
  }

  /// One line is one independent turn. Invalid in-world actions are recorded
  /// as outcomes. Framing errors and infrastructure failures abort the group.
  package func submit(_ lines: [String]) throws -> Progress {
    guard (1...Self.maximumBatchSize).contains(lines.count),
      lines.allSatisfy({
        !$0.isEmpty && $0.utf8.count <= Self.maximumLineBytes && !$0.contains(where: \.isNewline)
      }),
      lines.reduce(0, { $0 + $1.utf8.count }) <= Self.maximumBatchBytes
    else {
      throw MikroKhorosError.command("invalid or oversized experiment input group")
    }
    let lock = try service.recoveredLock()
    defer { withExtendedLifetime(lock) {} }
    try Task.checkCancellation()
    guard try Revision(service: service, runtime: runtime, lock: lock) == revision,
      let agent = runtime.harness.findAgent(agentID), agent.isInWorld
    else {
      throw MikroKhorosError.runtime(
        "experiment.state_changed",
        "product state changed between groups after \(committed) committed input lines")
    }
    try runtime.document.checkJournalFiles()
    if let inventory = runtime.inventory {
      for hash in runtime.activeInventoryArtifactReferences.packageHashes {
        _ = try inventory.validatedPackage(contentHash: hash)
      }
    }
    let (failures, next) = try ProductApplicationTransactionCoordinator(layout: service.layout)
      .runLoaded(
        .worldRuntime(worldID: service.worldID), whileHolding: lock,
        inventory: runtime.inventory, runtime: runtime
      ) {
        let priorInventory = runtime.inventory?.document
        var failures = 0
        for input in lines {
          try Task.checkCancellation()
          if try runtime.runExperimentTurn(input, for: agent) == .error { failures += 1 }
        }
        try runtime.creditService.verify()
        try ProductWorldWriter.save(
          runtime, to: service.layout.worldURL(for: service.worldID),
          inventoryBeforeTurn: priorInventory)
        return (failures, try Revision(service: service, runtime: runtime, lock: lock))
      }
    revision = next
    committed += lines.count
    rejected += failures
    return Progress(
      worldID: service.worldID, agentID: agentID, committed: committed, rejected: rejected,
      operations: runtime.document.operationCount, events: runtime.document.eventCount)
  }

  /// Compare the exact mutable inputs, including the reset generation even
  /// when a backup restored byte-identical files. The credential remains
  /// inside the authority store. Only its availability is observed here.
  private struct Revision: Equatable {
    let generation: String
    let files: [SHA256.Digest]
    let canSign: Bool

    init(service: PersistentWorldActions, runtime: WorldRuntime, lock: ProductStateLock) throws {
      let layout = service.layout
      let limits = runtime.configuration.runtime
      generation = try ProductDataResetService.generation(whileHolding: lock)
      guard try ConfigurationStore.load(from: layout.configurationURL) == runtime.configuration
      else {
        throw MikroKhorosError.runtime(
          "experiment.state_changed", "runtime configuration changed during the experiment")
      }
      let inputs = [
        (try layout.worldURL(for: service.worldID), limits.maximumWorldBytes),
        (layout.catalogURL, limits.maximumWorldBytes),
        (layout.inventoryURL, limits.maximumInventoryBytes),
        (layout.agentURL, limits.maximumAgentStoreBytes),
        (layout.treasuryURL, limits.maximumWorldBytes),
      ]
      files = try inputs.map { url, limit in
        let info = try FileManager.default.attributesOfItem(atPath: url.path)
        guard info[.type] as? FileAttributeType == .typeRegular,
          let size = (info[.size] as? NSNumber)?.intValue, size >= 0, size <= limit
        else {
          throw MikroKhorosError.persistence("an experiment input is unavailable or too large")
        }
        let data = try Data(contentsOf: url)
        guard data.count == size else {
          throw MikroKhorosError.persistence("an experiment input changed while reading")
        }
        return SHA256.hash(data: data)
      }
      let authority = try TreasuryAuthorityStore(
        url: layout.treasuryURL, maximumBytes: limits.maximumWorldBytes
      ).load()
      canSign = authority.signer != nil
    }
  }
}
