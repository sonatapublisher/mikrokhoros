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

/// The persistent compatibility adapter for the application bootstrap use
/// case. It is intentionally explicit: opening an Inventory store for a read
/// projection must never seed or rewrite product state.
public final class PersistentProductBootstrapService: @unchecked Sendable {
  public let layout: ProductLayout

  public init(layout: ProductLayout) {
    self.layout = layout
  }

  /// Recovers pending work, acquires the product lock, and idempotently seeds
  /// every public first-party source into General.
  @discardableResult
  public func bootstrap() throws -> [InventoryObjectRecord] {
    let lock = try ProductStateLock(root: layout.canonicalRoot)
    defer { withExtendedLifetime(lock) {} }
    return try bootstrap(whileHolding: lock)
  }

  /// Runs bootstrap while the caller already owns the exact product lock.
  /// This overload is used by CLI/Web startup so the host cannot deadlock by
  /// acquiring a second lock around the same product tree.
  @discardableResult
  public func bootstrap(
    whileHolding lock: ProductStateLock,
    inspectingRegisteredSchemas: Bool = true
  ) throws -> [InventoryObjectRecord] {
    try lock.validate(protecting: layout.canonicalRoot)
    try ProductDataResetService.recoverPending(
      root: layout.canonicalRoot,
      whileHolding: lock
    )
    try ProductStateTransaction.recoverPending(root: layout.canonicalRoot)

    let configuration = try ConfigurationStore.load(from: layout.configurationURL)
    let inventory = try InventoryStore(
      url: layout.inventoryURL,
      packageDirectory: layout.packagesDirectoryURL,
      limits: configuration.runtime,
      runtimeRegistry: .installedCLI()
    )

    // A current product needs neither a full replay of every unrelated
    // experiment nor a transaction that rewrites no files. A host opening a
    // session also discovers old world schemas. A one-shot command validates
    // its own exact selected world instead.
    if !inventory.needsPersistenceMigration, try hasCurrentSources(inventory),
      try !inspectingRegisteredSchemas || !containsLegacyWorld(configuration)
    {
      try inventory.validateStorage()
      return inventory.allInventoryObjects().filter {
        FirstPartyPackageID.all.contains($0.packageID)
      }
    }

    // Once a real migration or seed write is required, validate all registered
    // documents before touching any of them. Refresh the in-memory schema flag
    // after the migration's independent transaction.
    let migration = try ProductMigrationService(layout: layout).migrate(whileHolding: lock)
    if migration.didMigrate { try inventory.reloadFromDisk() }

    // Include every possible first-party artifact path in the recoverable
    // transaction. Existing artifacts are backed up; missing artifacts are
    // recorded as absent and removed again by rollback if bootstrap created
    // them before a later failure.
    let artifactURLs = try FirstPartyPackageID.all.map { packageID -> URL in
      return layout.packagesDirectoryURL.appendingPathComponent(
        "\(try FirstPartyPackageCatalog.contentHash(named: packageID)).json",
        isDirectory: false
      )
    }
    let transaction = try ProductStateTransaction.begin(
      targets: [layout.inventoryURL] + artifactURLs,
      root: layout.canonicalRoot
    )
    do {
      let sources = try inventory.ensureBuiltInSources()
      try transaction.commit()
      return sources
    } catch let operationError {
      do {
        try transaction.rollback()
      } catch let rollbackError {
        throw MikroKhorosError.runtime(
          "product.transaction_recovery_required",
          "the failed built-in bootstrap could not restore the complete product state",
          details: [
            "operation_error": String(describing: operationError),
            "recovery_error": String(describing: rollbackError),
          ],
          suggestions: [
            "run `khoros doctor` after restoring access to the affected product files"
          ]
        )
      }
      throw operationError
    }
  }
  private func hasCurrentSources(_ inventory: InventoryStore) throws -> Bool {
    let sources = inventory.generalObjects()
    for id in FirstPartyPackageID.all {
      let hash = try FirstPartyPackageCatalog.contentHash(named: id)
      guard
        sources.contains(where: {
          !$0.deleted && $0.forkProvenance == nil && $0.templateSource == nil
            && $0.packageID == id
            && ($0.packageHash == hash
              || PublishedFacility.matches(
                id: id, version: $0.packageVersion, hash: $0.packageHash
              ))
        })
      else { return false }
    }
    // Preserve the explicit upgrade path for an additional legacy Messenger.
    return !sources.contains {
      $0.packageID == FirstPartyPackageID.messenger && $0.packageVersion == "1.0.0"
        && $0.scopeMoveHistory.isEmpty
    }
  }

  private func containsLegacyWorld(_ configuration: RuntimeConfiguration) throws -> Bool {
    let maximum = configuration.runtime.maximumWorldBytes
    let catalog = try WorldCatalogStore(url: layout.catalogURL, maximumBytes: maximum)
    for record in catalog.allWorlds() {
      let url = try layout.worldURL(for: record.id)
      // Only discover upgrade candidates here. A missing or unreadable
      // sibling will fail its own read and any full migration, while current
      // worlds and Inventory can open without changing the affected file.
      if let version = try? ProductMigrationService.storedSchemaVersion(
        from: url, maximumBytes: maximum),
        version == 7 || version == 8
      {
        return true
      }
    }
    return false
  }

}
