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

/// The production writer for a runtime inside an existing product transaction.
/// The caller has already enrolled this exact world and Inventory. References
/// and the world roll back together. Credential collection belongs after commit.
package enum ProductWorldWriter {
  package static func save(
    _ runtime: WorldRuntime, to url: URL, inventoryBeforeTurn: InventoryDocument? = nil
  ) throws {
    let id = runtime.harness.world.hash
    guard id == runtime.document.worldID, url.lastPathComponent == "\(id).json" else {
      throw MikroKhorosError.persistence("the world does not match its transaction target")
    }
    if let inventory = runtime.inventory {
      try inventory.requireWritable()
      let references = runtime.activeInventoryArtifactReferences
      try inventory.synchronizeWorldReferences(
        worldID: id,
        credentialHandles: references.credentialHandles,
        packageHashes: references.packageHashes,
        persist: false
      )
      // The turn's snapshot is taken under this lock immediately before
      // runtime.run. Other callers can have staged changes and always save.
      if inventory.document != inventoryBeforeTurn || inventory.needsPersistenceMigration {
        try inventory.save(garbageCollectCredentials: false)
      }
    }
    try runtime.persistForTransaction(to: url)
  }
}

/// An agent shell retains its selection, never a product lock. Each submitted
/// turn rechecks the exact assignment, including after a rename or reset.
package struct PersistentWorldActions {
  package let layout: ProductLayout
  package let worldID: String

  package init(layout: ProductLayout, worldID: String) {
    self.layout = layout
    self.worldID = worldID
  }

  package struct Result {
    package let turn: AgentTurn
    package let agent: Agent
    package let runtime: WorldRuntime
  }

  package func submit(_ input: String, agentID: String) throws -> Result {
    let lock = try recoveredLock()
    defer { withExtendedLifetime(lock) {} }
    let runtime = try loadRuntime(whileHolding: lock)
    guard let agent = runtime.harness.findAgent(agentID), agent.isInWorld else {
      throw MikroKhorosError.runtime(
        "agent.not_in_world", "the selected agent is no longer active in this world")
    }
    return try submit(input, agent: agent, runtime: runtime, whileHolding: lock)
  }

  /// A single --action invocation already holds a recovered startup lock.
  package func submit(
    _ input: String,
    agent: Agent,
    runtime: WorldRuntime,
    whileHolding lock: ProductStateLock
  ) throws -> Result {
    guard runtime.document.worldID == worldID, runtime.harness.findAgent(agent.hash) === agent,
      runtime.inventory?.url.standardizedFileURL == layout.inventoryURL
    else {
      throw MikroKhorosError.persistence("the agent turn does not belong to the selected product")
    }
    return try ProductApplicationTransactionCoordinator(layout: layout).runLoaded(
      .worldRuntime(worldID: worldID), whileHolding: lock, inventory: runtime.inventory,
      runtime: runtime
    ) {
      let priorInventory = runtime.inventory?.document
      let turn = try runtime.run(input, for: agent)
      try ProductWorldWriter.save(
        runtime, to: layout.worldURL(for: worldID), inventoryBeforeTurn: priorInventory)
      return Result(turn: turn, agent: agent, runtime: runtime)
    }
  }

  package func recoveredLock() throws -> ProductStateLock {
    let lock = try ProductStateLock(root: layout.canonicalRoot)
    try ProductDataResetService.recoverPending(root: layout.canonicalRoot, whileHolding: lock)
    try ProductStateTransaction.recoverPending(root: layout.canonicalRoot)
    return lock
  }

  package func loadRuntime(whileHolding lock: ProductStateLock) throws -> WorldRuntime {
    try lock.validate(protecting: layout.canonicalRoot)
    let configuration = try ConfigurationStore.load(from: layout.configurationURL)
    let limits = configuration.runtime
    let catalog = try WorldCatalogStore(
      url: layout.catalogURL, maximumBytes: limits.maximumWorldBytes)
    guard let record = catalog.document.worlds.first(where: { $0.id == worldID }) else {
      throw MikroKhorosError.runtime(
        "world.not_found", "the selected world is no longer registered")
    }
    let stored = try WorldStore.loadStored(
      from: layout.worldURL(for: worldID), maximumBytes: limits.maximumWorldBytes)
    guard stored.schemaVersion == WorldDocument.currentSchemaVersion,
      stored.document.worldID == worldID, stored.document.worldName == record.name
    else {
      throw MikroKhorosError.persistence("the selected world no longer matches its catalog entry")
    }
    let inventory = try InventoryStore(
      url: layout.inventoryURL, packageDirectory: layout.packagesDirectoryURL,
      limits: limits, runtimeRegistry: .installedCLI())
    guard !inventory.needsPersistenceMigration else {
      throw MikroKhorosError.persistence("the Inventory requires migration before the next turn")
    }
    let treasury = try TreasuryAuthorityStore(
      url: layout.treasuryURL, maximumBytes: limits.maximumWorldBytes
    ).load()
    let runtime = try WorldRuntime(
      document: stored.document, configuration: configuration, inventory: inventory,
      treasuryAuthority: treasury, productRoot: layout.canonicalRoot)
    let agents = try AgentStore(url: layout.agentURL, maximumBytes: limits.maximumAgentStoreBytes)
    let records = Dictionary(uniqueKeysWithValues: agents.allAgents().map { ($0.id, $0) })
    for agent in runtime.harness.agents {
      guard let source = records[agent.hash], source.worldAssignment?.worldID == worldID else {
        throw MikroKhorosError.runtime("agent.world_mismatch", "the agent assignment has changed")
      }
      try runtime.synchronizeAgent(source)
    }
    return runtime
  }
}
