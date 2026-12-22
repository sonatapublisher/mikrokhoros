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
import MikroKhorosTemplates

/// The result of one product-level schema migration pass.
///
/// The result is a value rather than a mutable store so a caller can safely
/// report what happened after the product lock has been released.  A pass is
/// idempotent: current documents are validated and left byte-for-byte alone.
public struct ProductMigrationResult: Codable, Equatable, Sendable {
  public let inventorySourceSchemaVersion: Int?
  public let migratedWorldIDs: [String]
  public let validatedWorldIDs: [String]

  public init(
    inventorySourceSchemaVersion: Int?,
    migratedWorldIDs: [String],
    validatedWorldIDs: [String]
  ) {
    self.inventorySourceSchemaVersion = inventorySourceSchemaVersion
    self.migratedWorldIDs = migratedWorldIDs.sorted()
    self.validatedWorldIDs = validatedWorldIDs.sorted()
  }

  public var didMigrate: Bool {
    inventorySourceSchemaVersion.map { $0 < InventoryDocument.currentSchemaVersion } == true
      || !migratedWorldIDs.isEmpty
  }
}

/// Owns the only product-level schema migration boundary.
///
/// Inventory and World decoders intentionally produce a current in-memory
/// projection for backwards compatibility.  They do not, by themselves,
/// authorize a write.  This service is the application boundary that is
/// allowed to persist that projection.  It discovers and validates the full
/// product graph first, then writes every affected document under one
/// crash-recoverable ProductStateTransaction.
public final class ProductMigrationService: @unchecked Sendable {
  public let layout: ProductLayout
  private let acquisitionTimeout: TimeInterval
  private let retryInterval: TimeInterval

  public init(
    layout: ProductLayout,
    acquisitionTimeout: TimeInterval = 30,
    retryInterval: TimeInterval = 0.05
  ) {
    self.layout = layout
    self.acquisitionTimeout = Self.boundedTimeout(acquisitionTimeout)
    self.retryInterval = Self.boundedRetry(retryInterval)
  }

  /// Migrates all registered product documents while owning the product lock.
  @discardableResult
  public func migrate() throws -> ProductMigrationResult {
    let lock = try ProductStateLock(
      root: layout.canonicalRoot,
      acquisitionTimeout: acquisitionTimeout,
      retryInterval: retryInterval
    )
    defer { withExtendedLifetime(lock) {} }
    return try migrate(whileHolding: lock)
  }

  /// Locked entry point for CLI/Web/application startup.  The caller must
  /// keep `lock` alive and must not load any product store before this call.
  /// The method does not acquire another ProductStateLock.
  @discardableResult
  public func migrate(
    whileHolding lock: ProductStateLock
  ) throws -> ProductMigrationResult {
    try lock.validate(protecting: layout.canonicalRoot)
    try recoverPending(whileHolding: lock)

    let configuration = try ConfigurationStore.load(from: layout.configurationURL)
    let inventory = try InventoryStore(
      url: layout.inventoryURL,
      packageDirectory: layout.packagesDirectoryURL,
      limits: configuration.runtime,
      runtimeRegistry: .installedCLI()
    )
    // InventoryStore init validates the document graph, but package bytes and
    // credential/world references are a separate storage boundary. Validate
    // those exact retained artifacts before any transaction is opened so a
    // malformed package cannot be carried into a migrated world snapshot.
    try inventory.validateStorage()
    let catalog = try WorldCatalogStore(
      url: layout.catalogURL,
      maximumBytes: configuration.runtime.maximumWorldBytes
    )
    // Validate the catalog itself before deriving its world URLs.  The
    // `false` flag is deliberate here: the explicit checks below attach each
    // exact registered record to its exact on-disk document.
    try catalog.validateStorage(requireWorldFiles: false)
    let agents = try AgentStore(
      url: layout.agentURL,
      maximumBytes: configuration.runtime.maximumAgentStoreBytes
    )
    try agents.validateStorage()
    let templates = try UserWorldTemplateStore(
      url: layout.templateStoreURL,
      maximumBytes: UserWorldTemplateStore.defaultMaximumBytes,
      loadIfPresent: true
    )
    try templates.document.validate()
    // Existing products may contain a legacy bare World without a persisted
    // credit checkpoint. If the product treasury already exists, use it only
    // as the authoritative runtime's bootstrap authority; never create or
    // rotate treasury material as a read/migration side effect. Worlds that
    // already carry a checkpoint remain verify-only below.
    let existingTreasuryAuthority: TreasuryAuthorityState?
    if FileManager.default.fileExists(atPath: layout.treasuryURL.path) {
      let treasuryStore = try TreasuryAuthorityStore(
        url: layout.treasuryURL,
        maximumBytes: configuration.runtime.maximumWorldBytes
      )
      existingTreasuryAuthority = try treasuryStore.load()
    } else {
      existingTreasuryAuthority = nil
    }

    let inventoryStoredVersion = try Self.storedSchemaVersion(
      from: layout.inventoryURL,
      maximumBytes: configuration.runtime.maximumInventoryBytes
    )
    if let inventoryStoredVersion,
      inventoryStoredVersion > InventoryDocument.currentSchemaVersion
    {
      throw Self.migrationFailure(
        "the Inventory schema is newer than this runtime",
        details: ["schema": String(inventoryStoredVersion)]
      )
    }
    guard
      inventory.needsPersistenceMigration
        == (inventoryStoredVersion.map { $0 < InventoryDocument.currentSchemaVersion } ?? false)
    else {
      throw Self.migrationFailure(
        "the Inventory schema marker is inconsistent with its decoded state")
    }

    var worldDocuments: [(url: URL, document: WorldDocument)] = []
    var validatedWorldIDs: [String] = []
    var migratedWorldIDs: [String] = []
    for record in catalog.allWorlds() {
      let worldURL = try layout.worldURL(for: record.id)
      guard FileManager.default.fileExists(atPath: worldURL.path) else {
        throw Self.migrationFailure(
          "the world catalog references a missing world document",
          details: ["world_id": record.id]
        )
      }
      let stored = try WorldStore.loadStored(
        from: worldURL,
        maximumBytes: configuration.runtime.maximumWorldBytes
      )
      let document = stored.document
      guard document.worldID == record.id else {
        throw Self.migrationFailure(
          "the world document identity does not match its catalog record",
          details: ["catalog_world_id": record.id, "document_world_id": document.worldID]
        )
      }
      guard document.worldName == record.name else {
        throw Self.migrationFailure(
          "the world document name does not match its catalog record",
          details: ["world_id": record.id]
        )
      }

      // Constructing the authoritative runtime is the validation boundary for
      // graph identity, locations, custody, equipment lineage, event replay,
      // object definition artifacts, Using state, and wallet registrations.
      // It is intentionally done before opening the write transaction so a
      // malformed world cannot cause a partial migration.
      let runtime = try WorldRuntime(
        document: document,
        configuration: configuration,
        inventory: inventory,
        treasuryAuthority: document.credit == nil ? existingTreasuryAuthority : nil,
        productRoot: layout.canonicalRoot,
        retainInventoryReferences: false
      )
      try runtime.validateInventoryArtifacts()
      _ = try runtime.validateWorldTemplates(
        catalog: .installedCLI()
      )
      // Retain only the documents the migration will actually replace.
      validatedWorldIDs.append(record.id)
      if stored.schemaVersion < WorldDocument.currentSchemaVersion {
        worldDocuments.append((url: worldURL, document: runtime.document))
        migratedWorldIDs.append(record.id)
      }
    }

    let inventoryNeedsMigration = inventory.needsPersistenceMigration
    let targetURLs =
      (inventoryNeedsMigration ? [layout.inventoryURL] : []) + worldDocuments.map(\.url)
    let affectedWorldIDs = Set(migratedWorldIDs)
    guard inventoryNeedsMigration || !migratedWorldIDs.isEmpty else {
      return ProductMigrationResult(
        inventorySourceSchemaVersion: inventoryStoredVersion,
        migratedWorldIDs: [],
        validatedWorldIDs: validatedWorldIDs
      )
    }

    let transaction = try ProductStateTransaction.begin(
      targets: targetURLs,
      affectedWorldIDs: affectedWorldIDs,
      root: layout.canonicalRoot
    )
    do {
      if inventoryNeedsMigration {
        // Never collect credentials during a schema-only migration.  The
        // migration must preserve all handles, including handles referenced
        // by a world whose runtime was just validated.
        try inventory.save(garbageCollectCredentials: false)
      }
      for world in worldDocuments {
        try WorldStore.save(
          world.document,
          to: world.url,
          maximumBytes: configuration.runtime.maximumWorldBytes
        )
      }
      try transaction.commit()
      return ProductMigrationResult(
        inventorySourceSchemaVersion: inventoryStoredVersion,
        migratedWorldIDs: migratedWorldIDs,
        validatedWorldIDs: validatedWorldIDs
      )
    } catch let operationError {
      var recoveryErrors: [String] = []
      do {
        try transaction.rollback()
      } catch let error {
        recoveryErrors.append("transaction: \(error)")
      }
      do {
        // Reload from the restored bytes rather than restoring only the
        // decoded value. This also restores InventoryStore's legacy-migration
        // marker, which `save` intentionally clears after a successful write.
        try inventory.reloadFromDisk()
      } catch let error {
        recoveryErrors.append("inventory reload: \(error)")
      }
      guard recoveryErrors.isEmpty else {
        throw Self.recoveryRequired(
          operation: operationError,
          recovery: recoveryErrors.joined(separator: "; ")
        )
      }
      throw operationError
    }
  }

  /// Resolve a writable selection against the catalog before upgrading it.
  /// Current documents require no scan of other experiments. A genuine
  /// migration validates the full graph before any upgraded file is written.
  package func worldForMutation(
    _ record: WorldCatalogRecord, maximumBytes: Int, whileHolding lock: ProductStateLock
  ) throws -> WorldDocument {
    try lock.validate(protecting: layout.canonicalRoot)
    let url = try layout.worldURL(for: record.id)
    func checkedWorld() throws -> WorldStore.StoredWorld {
      let value = try WorldStore.loadStored(from: url, maximumBytes: maximumBytes)
      guard value.document.worldID == record.id, value.document.worldName == record.name else {
        throw MikroKhorosError.persistence("the world does not match the selected catalog entry")
      }
      return value
    }
    let selected = try checkedWorld()
    if selected.schemaVersion == WorldDocument.currentSchemaVersion { return selected.document }
    let result = try migrate(whileHolding: lock)
    guard result.migratedWorldIDs.contains(record.id) else {
      throw Self.migrationFailure("the selected world could not be upgraded")
    }
    let updated = try checkedWorld()
    guard updated.schemaVersion == WorldDocument.currentSchemaVersion else {
      throw Self.migrationFailure("the selected world is still on an earlier schema")
    }
    return updated.document
  }

  /// Shared schemas are checked once per read. A world schema is relevant
  /// only when the request actually opens that exact world.
  func requireCurrentInventory(whileHolding lock: ProductStateLock) throws -> RuntimeConfiguration {
    try lock.validate(protecting: layout.canonicalRoot)
    let configuration = try ConfigurationStore.load(from: layout.configurationURL)
    if let version = try Self.storedSchemaVersion(
      from: layout.inventoryURL,
      maximumBytes: configuration.runtime.maximumInventoryBytes
    ), version != InventoryDocument.currentSchemaVersion {
      guard (1..<InventoryDocument.currentSchemaVersion).contains(version) else {
        throw Self.migrationFailure("this version cannot read the Inventory schema")
      }
      throw Self.migrationRequired(
        resource: layout.inventoryURL,
        schema: version,
        expected: InventoryDocument.currentSchemaVersion
      )
    }
    return configuration
  }

  /// Full product inspection for hosts that explicitly need every schema.
  public func requireCurrent(whileHolding lock: ProductStateLock) throws {
    let configuration = try requireCurrentInventory(whileHolding: lock)
    let catalog = try WorldCatalogStore(
      url: layout.catalogURL,
      maximumBytes: configuration.runtime.maximumWorldBytes
    )
    try catalog.validateStorage(requireWorldFiles: false)
    for record in catalog.allWorlds() {
      let url = try layout.worldURL(for: record.id)
      // Keep a missing World visible as a degraded picker row in read
      // projections.  Requiring the file here would make ProductReadContext
      // fail before WorldProjectionService can report the exact missing
      // resource.  The explicit migration pass above remains fail-closed for
      // writes and repair operations that must load every registered World.
      guard FileManager.default.fileExists(atPath: url.path) else { continue }
      guard
        let version = try Self.storedSchemaVersion(
          from: url,
          maximumBytes: configuration.runtime.maximumWorldBytes
        )
      else {
        throw Self.migrationFailure(
          "the registered world has no schema marker",
          details: ["world_id": record.id]
        )
      }
      guard version == WorldDocument.currentSchemaVersion else {
        throw Self.migrationRequired(
          resource: url,
          schema: version,
          expected: WorldDocument.currentSchemaVersion
        )
      }
    }
  }

  /// Bounded raw schema inspection. The decoder intentionally ignores other
  /// fields so this helper can run before a document-specific migration.
  public static func storedSchemaVersion(from url: URL, maximumBytes: Int) throws -> Int? {
    guard FileManager.default.fileExists(atPath: url.path) else { return nil }
    let data: Data
    do {
      let values = try url.resourceValues(forKeys: [.fileSizeKey])
      guard values.fileSize.map({ $0 <= maximumBytes }) != false else {
        throw Self.migrationFailure("a product document exceeds its configured byte limit")
      }
      data = try Data(contentsOf: url, options: [.mappedIfSafe])
    } catch let error as MikroKhorosError {
      throw error
    } catch {
      throw Self.migrationFailure(
        "a product document schema could not be read",
        details: ["path": url.path]
      )
    }
    struct SchemaEnvelope: Decodable { let schemaVersion: Int }
    do {
      return try JSONDecoder().decode(SchemaEnvelope.self, from: data).schemaVersion
    } catch {
      throw Self.migrationFailure(
        "a product document has no valid schema marker",
        details: ["path": url.path]
      )
    }
  }

  private func recoverPending(whileHolding lock: ProductStateLock) throws {
    try ProductDataResetService.recoverPending(
      root: layout.canonicalRoot,
      whileHolding: lock
    )
    try ProductStateTransaction.recoverPending(root: layout.canonicalRoot)
  }

  private static func boundedTimeout(_ value: TimeInterval) -> TimeInterval {
    value.isFinite ? min(max(value, 0), 30) : 30
  }

  private static func boundedRetry(_ value: TimeInterval) -> TimeInterval {
    value.isFinite ? min(max(value, 0.005), 0.25) : 0.05
  }

  private static func migrationRequired(resource: URL, schema: Int, expected: Int)
    -> MikroKhorosError
  {
    MikroKhorosError.runtime(
      "product.migration_required",
      "persistent product state requires the application migration boundary before it can be read",
      details: [
        "path": resource.path,
        "schema": String(schema),
        "expected_schema": String(expected),
      ],
      suggestions: ["back up the complete product directory, then run `khoros init`"]
    )
  }

  private static func migrationFailure(
    _ message: String,
    details: [String: String] = [:]
  ) -> MikroKhorosError {
    MikroKhorosError.runtime(
      "product.migration_failed",
      message,
      details: details,
      suggestions: ["run `khoros doctor` after restoring access to the product files"]
    )
  }

  private static func recoveryRequired(operation: Error, recovery: String) -> MikroKhorosError {
    MikroKhorosError.runtime(
      "product.transaction_recovery_required",
      "product schema migration failed and persistent state could not be fully restored",
      details: [
        "operation_error": String(describing: operation),
        "recovery_error": recovery,
      ],
      suggestions: ["run `khoros doctor` after restoring access to the affected product files"]
    )
  }
}
