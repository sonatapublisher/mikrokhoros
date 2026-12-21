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

extension ProductApplicationTransactionCoordinator {
  /// Match every loaded repository to the transaction's product before
  /// capturing the in-memory rollback state. A snapshot from another root
  /// must never be saved under this product's lock.
  package func runLoaded<T>(
    _ mutation: ProductApplicationMutation,
    whileHolding lock: ProductStateLock?,
    inventory: InventoryStore? = nil,
    agents: AgentStore? = nil,
    worlds: WorldCatalogStore? = nil,
    runtime: WorldRuntime? = nil,
    operation: () throws -> T
  ) throws -> T {
    guard let lock else {
      throw MikroKhorosError.runtime(
        "persistence.lock_not_held", "the application mutation requires the product lock")
    }
    guard
      inventory.map({
        $0.url.standardizedFileURL == layout.inventoryURL
          && $0.packageDirectory.standardizedFileURL == layout.packagesDirectoryURL
      }) ?? true,
      agents.map({ $0.url.standardizedFileURL == layout.agentURL }) ?? true,
      worlds.map({ $0.url.standardizedFileURL == layout.catalogURL }) ?? true
    else {
      throw MikroKhorosError.persistence("a repository does not belong to the locked product")
    }
    try inventory?.requireWritable()
    guard agents?.isReadOnlySnapshot != true, worlds?.isReadOnlySnapshot != true else {
      throw MikroKhorosError.runtime(
        "product.read_only_snapshot", "a mutation requires freshly loaded writable repositories")
    }
    if let runtime {
      let scope = try mutation.transactionScope(in: layout)
      guard let inventory, runtime.inventory === inventory,
        scope.affectedWorldIDs == [runtime.document.worldID],
        scope.targets.contains(layout.inventoryURL),
        runtime.document.worldID == runtime.harness.world.hash
      else {
        throw MikroKhorosError.persistence("the runtime is outside its product transaction")
      }
    }
    let priorDocument = runtime?.document
    let priorCredit = runtime?.creditService.snapshot()
    let priorInventory = inventory?.document
    let priorAgents = agents?.document
    let priorWorlds = worlds?.document
    let result = try run(
      mutation, whileHolding: lock, operation: operation,
      restoreInMemory: {
        if let inventory, let priorInventory {
          try inventory.restoreDocument(priorInventory, persist: false)
        }
        if let agents, let priorAgents {
          try agents.restoreDocument(priorAgents, persist: false)
        }
        if let worlds, let priorWorlds {
          try worlds.restoreDocument(priorWorlds, persist: false)
        }
        if let runtime, let priorDocument, let priorCredit {
          try runtime.restoreRuntimeState(from: priorDocument, creditSnapshot: priorCredit)
        }
      }
    )
    // A released credential can be collected only after its last World
    // reference has committed. Recovery may still need the old reference
    // when the operation or the final marker fails.
    if let priorInventory, let inventory,
      inventory.document.worldReferences != priorInventory.worldReferences
    {
      inventory.garbageCollectUnreferencedCredentials()
    }
    return result
  }
}
