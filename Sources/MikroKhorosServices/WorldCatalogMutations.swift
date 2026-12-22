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

/// A short-lived production service. Selection and rename need only the
/// catalog and the exact World. Deletion also owns assignments and artifact
/// references. Human selectors and confirmation stay at the command boundary.
package struct WorldCatalogMutations {
  private let coordinator: ProductApplicationTransactionCoordinator
  private let lock: ProductStateLock
  private let limits: RuntimeLimits
  private let worlds: WorldCatalogStore
  private var layout: ProductLayout { coordinator.layout }

  package init(layout: ProductLayout, whileHolding lock: ProductStateLock) throws {
    try lock.validate(protecting: layout.canonicalRoot)
    try ProductDataResetService.recoverPending(root: layout.canonicalRoot, whileHolding: lock)
    try ProductStateTransaction.recoverPending(root: layout.canonicalRoot)
    self.lock = lock
    coordinator = ProductApplicationTransactionCoordinator(layout: layout)
    limits = try ConfigurationStore.load(from: layout.configurationURL).runtime
    worlds = try WorldCatalogStore(url: layout.catalogURL, maximumBytes: limits.maximumWorldBytes)
  }

  package func resolve(_ query: String) throws -> WorldCatalogRecord {
    try worlds.resolve(query)
  }

  private func document(for record: WorldCatalogRecord, deleting: Bool = false) throws
    -> WorldDocument
  {
    guard deleting else {
      return try ProductMigrationService(layout: layout).worldForMutation(
        record, maximumBytes: limits.maximumWorldBytes, whileHolding: lock)
    }
    // Deletion verifies identity without migrating a file it will remove.
    let stored = try WorldStore.loadStored(
      from: layout.worldURL(for: record.id), maximumBytes: limits.maximumWorldBytes)
    guard stored.document.worldID == record.id, stored.document.worldName == record.name else {
      throw MikroKhorosError.persistence("the world does not match the selected catalog entry")
    }
    return stored.document
  }

  package func select(_ record: WorldCatalogRecord) throws {
    _ = try document(for: record)
    try coordinator.runLoaded(.worldSelection, whileHolding: lock, worlds: worlds) {
      try worlds.use(record.id)
      try worlds.save()
    }
  }

  package func rename(_ record: WorldCatalogRecord, to name: String) throws {
    var value = try document(for: record)
    try coordinator.runLoaded(
      .crossStoreWorld(
        worldID: record.id, includesCatalog: true, includesAgents: false, includesInventory: false
      ), whileHolding: lock, worlds: worlds
    ) {
      try worlds.rename(record.id, name: name)
      value.worldName = name
      try WorldStore.save(
        value, to: layout.worldURL(for: record.id), maximumBytes: limits.maximumWorldBytes)
      try worlds.save()
    }
  }

  package func delete(_ record: WorldCatalogRecord) throws -> (cleared: Int, current: String?) {
    let worldURL = try layout.worldURL(for: record.id)
    let exists = FileManager.default.fileExists(atPath: worldURL.path)
    if exists { _ = try document(for: record, deleting: true) }
    let agents = try AgentStore(url: layout.agentURL, maximumBytes: limits.maximumAgentStoreBytes)
    let inventory = try InventoryStore(
      url: layout.inventoryURL, packageDirectory: layout.packagesDirectoryURL,
      limits: limits, runtimeRegistry: .installedCLI())
    let count = try coordinator.runLoaded(
      .crossStoreWorld(
        worldID: record.id, includesCatalog: true, includesAgents: true, includesInventory: true
      ), whileHolding: lock, inventory: inventory, agents: agents, worlds: worlds
    ) {
      let cleared = agents.clearAssignments(toWorld: record.id)
      inventory.removeWorldReferences(for: record.id)
      try worlds.remove(record.id)
      if !cleared.isEmpty { try agents.save() }
      try inventory.save(garbageCollectCredentials: false)
      try worlds.save()
      if exists { try FileManager.default.removeItem(at: worldURL) }
      return cleared.count
    }
    return (count, worlds.document.currentWorldID)
  }
}
