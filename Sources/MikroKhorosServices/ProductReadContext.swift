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

/// The shared read boundary used by local Web services.
///
/// A context owns the product lock for its entire lifetime, recovers an
/// interrupted product transaction before loading any state, and lazily loads
/// each store at most once. Keeping the lock and the stores together is
/// important: a projection must not read configuration under one lock,
/// release it, and then read the catalog under a different transaction
/// boundary. The context is intentionally synchronous and short lived. Hosts
/// should create one for a read request and release it before starting a
/// mutation or retaining a user-interaction plan.
public final class ProductReadContext {
  /// The bounded deadline for a Web read transaction.
  public static let webReadLockTimeout: TimeInterval = 2

  /// A small retry interval keeps lock acquisition responsive without making
  /// concurrent Web reads spin.
  public static let webReadLockRetryInterval: TimeInterval = 0.05

  public let layout: ProductLayout

  private let lock: ProductStateLock
  private var loadedConfiguration: RuntimeConfiguration?
  private var loadedCatalog: WorldCatalogStore?
  private var loadedAgentStore: AgentStore?
  private var loadedInventory: InventoryStore?
  private var loadedTemplateStore: UserWorldTemplateStore?
  private var loadedWorldDocuments: [String: WorldDocument] = [:]

  /// Opens a read context using the Web two-second deadline by default.
  ///
  /// Non-Web callers that need the historical command deadline may pass an
  /// explicit timeout. The Web services always use
  /// ``webReadLockTimeout`` (or pass their configured test timeout).
  public init(
    layout: ProductLayout,
    acquisitionTimeout: TimeInterval = ProductReadContext.webReadLockTimeout,
    retryInterval: TimeInterval = ProductReadContext.webReadLockRetryInterval
  ) throws {
    self.layout = layout
    do {
      lock = try ProductStateLock(
        root: layout.canonicalRoot,
        acquisitionTimeout: acquisitionTimeout,
        retryInterval: retryInterval
      )
    } catch ProductStateLockError.timedOut {
      throw WebProjectionFailure.productBusy
    } catch {
      throw Self.classify(error, resource: layout.canonicalRoot)
    }

    do {
      try ProductDataResetService.recoverPending(
        root: layout.canonicalRoot,
        whileHolding: lock
      )
      try ProductStateTransaction.recoverPending(root: layout.canonicalRoot)
    } catch {
      // Reset and transaction recovery are part of the read transaction. A
      // failed recovery means the required product state cannot be trusted
      // for this request.
      throw Self.classify(error, resource: layout.canonicalRoot)
    }

    // Decoders may expose a lossless current in-memory projection of an old
    // document, but a read context is not allowed to persist that projection.
    // Require the explicit application migration boundary to have completed
    // before any store is loaded for a read request.
    do {
      loadedConfiguration = try ProductMigrationService(layout: layout).requireCurrentInventory(
        whileHolding: lock)
    } catch {
      throw Self.classify(error, resource: layout.canonicalRoot)
    }
  }

  package func resetGeneration() throws -> String {
    try ProductDataResetService.generation(whileHolding: lock)
  }

  /// Loads the canonical configuration once for this read transaction.
  public func configuration() throws -> RuntimeConfiguration {
    if let loadedConfiguration { return loadedConfiguration }
    do {
      let value = try ConfigurationStore.load(from: layout.configurationURL)
      loadedConfiguration = value
      return value
    } catch {
      throw Self.classify(error, resource: layout.configurationURL)
    }
  }

  /// Loads the world catalog once for this read transaction.
  public func catalog() throws -> WorldCatalogStore {
    if let loadedCatalog { return loadedCatalog }
    let configuration = try configuration()
    do {
      let value = try WorldCatalogStore(
        url: layout.catalogURL,
        maximumBytes: configuration.runtime.maximumWorldBytes
      )
      value.restrictToReadOnlySnapshot()
      loadedCatalog = value
      return value
    } catch {
      throw Self.classify(error, resource: layout.catalogURL)
    }
  }

  /// Loads the user-agent catalog once for this read transaction.
  public func agentStore() throws -> AgentStore {
    if let loadedAgentStore { return loadedAgentStore }
    let configuration = try configuration()
    do {
      let value = try AgentStore(
        url: layout.agentURL,
        maximumBytes: configuration.runtime.maximumAgentStoreBytes
      )
      value.restrictToReadOnlySnapshot()
      loadedAgentStore = value
      return value
    } catch {
      throw Self.classify(error, resource: layout.agentURL)
    }
  }

  /// Loads the Inventory catalog once for this read transaction.
  public func inventoryStore() throws -> InventoryStore {
    if let loadedInventory { return loadedInventory }
    let configuration = try configuration()
    do {
      let value = try InventoryStore(
        url: layout.inventoryURL,
        packageDirectory: layout.packagesDirectoryURL,
        credentialStore: ProjectionCredentialStore(directory: layout.credentialsDirectoryURL),
        limits: configuration.runtime,
        runtimeRegistry: .installedCLI()
      )
      value.restrictToReadOnlySnapshot()
      loadedInventory = value
      return value
    } catch {
      throw Self.classify(error, resource: layout.inventoryURL)
    }
  }

  /// Loads the user-authored template catalog from the same canonical product
  /// root as the other read models.  An absent file is a valid empty catalog;
  /// a present but malformed file is surfaced as a degraded/invalid product
  /// state instead of silently falling back to the process home directory.
  public func templateStore() throws -> UserWorldTemplateStore {
    if let loadedTemplateStore { return loadedTemplateStore }
    do {
      let value = try UserWorldTemplateStore(
        url: layout.templateStoreURL,
        maximumBytes: UserWorldTemplateStore.defaultMaximumBytes,
        loadIfPresent: true
      )
      value.restrictToReadOnlySnapshot()
      loadedTemplateStore = value
      return value
    } catch {
      throw Self.classify(error, resource: layout.templateStoreURL)
    }
  }

  /// Loads one exact World document and retains it for subsequent reads in the
  /// same context. The missing-file case is kept distinct from malformed
  /// persisted state so callers can map it to a bounded missing-resource
  /// diagnostic without inspecting an operating-system message.
  public func worldDocument(worldID: String) throws -> WorldDocument {
    guard InventoryIdentity.isValid(worldID) else {
      throw WebProjectionFailure.invalidRequiredState
    }
    if let document = loadedWorldDocuments[worldID] {
      return document
    }
    let configuration = try configuration()
    let worldURL: URL
    do {
      worldURL = try layout.worldURL(for: worldID)
    } catch {
      throw Self.classify(error, resource: layout.worldsDirectoryURL)
    }
    guard FileManager.default.fileExists(atPath: worldURL.path) else {
      throw WebProjectionFailure.missingRequiredResource
    }
    do {
      // This is deliberately the read-only loader. Schema 7/8 migration is
      // owned by ProductMigrationService and must never write as a side
      // effect of opening a projection/read context.
      let stored = try WorldStore.loadStored(
        from: worldURL,
        maximumBytes: configuration.runtime.maximumWorldBytes
      )
      let value = stored.document
      guard value.worldID == worldID else { throw WebProjectionFailure.invalidRequiredState }
      if stored.schemaVersion == 7 || stored.schemaVersion == 8 {
        throw WebProjectionFailure.migrationRequired
      }
      guard stored.schemaVersion == WorldDocument.currentSchemaVersion else {
        throw WebProjectionFailure.invalidRequiredState
      }
      loadedWorldDocuments[worldID] = value
      return value
    } catch {
      throw Self.classify(error, resource: worldURL)
    }
  }

  /// Builds a read-only runtime from the stores already owned by this
  /// context. Runtime construction is intentionally not cached: the runtime
  /// is mutable internally, while its persisted document and backing stores
  /// remain stable for the duration of this read transaction.
  public func worldRuntime(worldID: String) throws -> WorldRuntime {
    let document = try worldDocument(worldID: worldID)
    do {
      return try WorldRuntime(
        document: document,
        configuration: try configuration(),
        inventory: try inventoryStore(),
        treasuryAuthority: nil,
        productRoot: layout.canonicalRoot
      )
    } catch {
      throw Self.classify(error, resource: layout.worldsDirectoryURL)
    }
  }

  /// Executes a closure while the context's product-root override is active.
  /// This lets CLIKit helpers that still resolve a path through
  /// ``MikroKhorosPaths`` participate in the exact same context without
  /// mutating process-global environment state.
  public func withCanonicalRoot<T>(_ body: () throws -> T) rethrows -> T {
    try MikroKhorosPathContext.$canonicalRootOverride.withValue(layout.canonicalRoot) {
      try body()
    }
  }

  private static func classify(_ error: Error, resource: URL) -> WebProjectionFailure {
    if let failure = error as? WebProjectionFailure { return failure }
    if let error = error as? MikroKhorosError {
      if error.issue.code == "product.migration_required" { return .migrationRequired }
      if !FileManager.default.fileExists(atPath: resource.path) {
        return .missingRequiredResource
      }
      return .invalidRequiredState
    }
    return .internalFailure
  }

  deinit {
    // Keep the lock property explicitly referenced so the ownership invariant
    // remains visible when this type evolves.
    withExtendedLifetime(lock) {}
  }
}

/// Projections need to know if a referenced credential exists. They never
/// require plain text, nor authority to issue, delete or collect a version.
private struct ProjectionCredentialStore: CredentialStore {
  let directory: URL

  func contains(handle: String) -> Bool {
    FileCredentialStore(directory: directory).contains(handle: handle)
  }

  private var denied: MikroKhorosError {
    .runtime("product.read_only_snapshot", "a read projection has no credential access")
  }

  func put(_ secret: Data) throws -> String { throw denied }
  func read(handle: String) throws -> Data { throw denied }
  func remove(handle: String) throws { throw denied }
  func garbageCollect(retaining handles: Set<String>) throws { throw denied }
}
