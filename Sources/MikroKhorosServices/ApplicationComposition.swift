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
import MikroKhorosApplication

/// A typed, transport-neutral request for adding one object source to
/// Inventory.  CLI and Web both eventually submit this same request; neither
/// client is allowed to choose which files are part of the commit.
public struct InventorySourceInstallationRequest: Equatable, Sendable {
  public let source: String
  public let acquisitionPolicy: ObjectPackageAcquisitionPolicy

  public init(
    source: String,
    acquisitionPolicy: ObjectPackageAcquisitionPolicy = .commandLine
  ) {
    self.source = source
    self.acquisitionPolicy = acquisitionPolicy
  }
}

/// The result is deliberately the legacy package result for now.  This keeps
/// the bridge source-compatible with the existing command presentation while
/// putting acquisition, authority, and persistence behind one application
/// service.  A later projection can map this result to the source-only
/// Inventory read model without changing the mutation boundary.
public typealias InventorySourceInstallationResult = PackageInstallationResult

/// Adapts the legacy crash-recoverable product transaction to the new
/// Application transaction protocol.  The target list is fixed before the
/// closure runs, so an operation cannot silently persist Inventory without
/// the exact package artifact it is meant to reference.
public struct LegacyProductTransactionBoundary: ProductTransactionBoundary, Sendable {
  public let root: URL
  public let targets: [URL]
  public let affectedWorldIDs: Set<String>

  public init(
    root: URL,
    targets: [URL],
    affectedWorldIDs: Set<String> = []
  ) {
    self.root = root.standardizedFileURL
    self.targets = targets.map(\.standardizedFileURL)
    self.affectedWorldIDs = affectedWorldIDs
  }

  public func run<T: Sendable>(_ operation: @Sendable () throws -> T) throws -> T {
    try runLegacy(operation)
  }

  /// Runs the same durable transaction for legacy repositories whose
  /// reference types are intentionally confined to the product lock.  The
  /// public Application protocol uses a `@Sendable` closure, but a loaded
  /// `WorldRuntime`/`InventoryStore` pair is a lock-confined object graph and
  /// must not be forced through a detached concurrent closure just to persist
  /// one atomic use case.
  public func runLegacy<T>(_ operation: () throws -> T) throws -> T {
    try validateTargetPaths()
    let transaction = try ProductStateTransaction.begin(
      targets: targets,
      affectedWorldIDs: affectedWorldIDs,
      root: root
    )
    let result: T
    do {
      result = try operation()
    } catch let operationError {
      do {
        try transaction.rollback()
      } catch let rollbackError {
        throw Self.recoveryRequired(
          operation: operationError,
          recovery: rollbackError,
          phase: "operation"
        )
      }
      throw operationError
    }
    do {
      try transaction.commit()
    } catch let commitError {
      // Only failure before the durable commit decision can reach here.
      // Cleanup after a decision is retried by recovery under the next lock.
      do {
        try transaction.rollback()
      } catch let rollbackError {
        throw Self.recoveryRequired(
          operation: commitError,
          recovery: rollbackError,
          phase: "commit"
        )
      }
      throw commitError
    }
    return result
  }

  private func validateTargetPaths() throws {
    let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL.path
    let rootPrefix = resolvedRoot.hasSuffix("/") ? resolvedRoot : resolvedRoot + "/"
    guard
      targets.allSatisfy({ target in
        let resolved = target.resolvingSymlinksInPath().standardizedFileURL.path
        return resolved.hasPrefix(rootPrefix)
      })
    else {
      throw MikroKhorosError.runtime(
        "product.transaction_target_invalid",
        "a product transaction target is outside the selected product root",
        details: ["product_root": resolvedRoot]
      )
    }
  }

  private static func recoveryRequired(
    operation: Error,
    recovery: Error,
    phase: String
  ) -> MikroKhorosError {
    MikroKhorosError.runtime(
      "product.transaction_recovery_required",
      "the product transaction could not restore persistent state",
      details: [
        "phase": phase,
        "operation_error": String(describing: operation),
        "recovery_error": String(describing: recovery),
      ],
      suggestions: [
        "run `khoros doctor` after restoring access to the affected product files"
      ]
    )
  }
}

/// Composition-root bridge for the legacy Inventory repository.
///
/// The legacy repository historically acquired a source and saved its
/// package/document independently.  This service changes only the boundary:
/// source bytes are acquired first, their content hash determines the exact
/// package artifact target, and then Inventory plus that artifact are written
/// inside one ProductStateTransaction while the caller's ProductStateLock is
/// held.  This is the same path for a CLI command and a browser command sent
/// through the shared command executor.
public struct LegacyInventorySourceInstallationService: Sendable {
  public let layout: ProductLayout

  public init(layout: ProductLayout) {
    self.layout = layout
  }

  /// Acquire bytes with no product lock. The initial read supplies a budget
  /// and a reset generation. Authority and limits are rechecked at publication.
  public func install(
    _ request: InventorySourceInstallationRequest
  ) async throws -> InventorySourceInstallationResult {
    try await install(request, validateBeforeCommit: {})
  }

  package func install(
    _ request: InventorySourceInstallationRequest,
    validateBeforeCommit: () throws -> Void
  ) async throws -> InventorySourceInstallationResult {
    let source = try await acquire(request)
    return try publish(source, validateBeforeCommit: validateBeforeCommit)
  }

  /// Only acquisition can construct this value. No store, product lock or
  /// credentials cross the network wait. The caller may cancel at any point
  /// before the transaction begins.
  struct AcquiredSource {
    fileprivate let request: InventorySourceInstallationRequest
    fileprivate let root: URL
    fileprivate let generation: String
    fileprivate let data: Data
  }

  func acquire(_ request: InventorySourceInstallationRequest) async throws -> AcquiredSource {
    let budget = try acquisitionBudget()
    try Task.checkCancellation()
    let data = try await acquireData(
      request.source, policy: request.acquisitionPolicy, maximumBytes: budget.maximumBytes)
    return AcquiredSource(
      request: request, root: layout.canonicalRoot, generation: budget.generation, data: data)
  }

  func publish(
    _ source: AcquiredSource,
    validateBeforeCommit: () throws -> Void
  ) throws -> InventorySourceInstallationResult {
    try Task.checkCancellation()
    let lock = try ProductStateLock(root: layout.canonicalRoot)
    defer { withExtendedLifetime(lock) {} }
    try recoverPending(whileHolding: lock)
    try Task.checkCancellation()
    guard source.root == layout.canonicalRoot,
      try source.generation == ProductDataResetService.generation(whileHolding: lock)
    else {
      throw MikroKhorosError.runtime(
        "inventory.acquisition_expired",
        "the product changed during acquisition",
        suggestions: ["review the selected product and retry the installation"])
    }
    let request = source.request
    try validateBeforeCommit()
    try request.acquisitionPolicy.validate(source: request.source)
    let configuration = try ProductMigrationService(layout: layout).requireCurrentInventory(
      whileHolding: lock)
    let inventory = try InventoryStore(
      url: layout.inventoryURL,
      packageDirectory: layout.packagesDirectoryURL,
      limits: configuration.runtime,
      runtimeRegistry: .installedCLI()
    )
    return try commit(source.data, inventory: inventory, whileHolding: lock)
  }

  private func acquisitionBudget() throws -> (maximumBytes: Int, generation: String) {
    let context = try ProductReadContext(layout: layout, acquisitionTimeout: 30)
    return try (context.configuration().runtime.maximumPackageBytes, context.resetGeneration())
  }

  /// Compatibility for callers that already own a lock and supply local data.
  /// A caller-owned lock cannot be dropped here. A network request must use
  /// the standalone entry point above.
  public func install(
    _ request: InventorySourceInstallationRequest,
    inventory: InventoryStore,
    whileHolding productLock: ProductStateLock
  ) async throws -> InventorySourceInstallationResult {
    try productLock.validate(protecting: layout.canonicalRoot)
    try recoverPending(whileHolding: productLock)
    try request.acquisitionPolicy.validate(source: request.source)
    if let scheme = URL(string: request.source)?.scheme?.lowercased(),
      scheme == "http" || scheme == "https"
    {
      throw MikroKhorosError.runtime(
        "inventory.acquisition_requires_unlocked_host",
        "use install(request) without a product lock to acquire a remote source")
    }
    let data = try localData(request.source, maximumBytes: inventory.limits.maximumPackageBytes)
    return try commit(data, inventory: inventory, whileHolding: productLock)
  }

  private func commit(
    _ data: Data,
    inventory: InventoryStore,
    whileHolding lock: ProductStateLock
  ) throws -> InventorySourceInstallationResult {
    try lock.validate(protecting: layout.canonicalRoot)
    try inventory.requireWritable()
    try validateInventoryPaths(inventory)
    guard data.count <= inventory.limits.maximumPackageBytes else {
      throw MikroKhorosError.runtime(
        "object_package.too_large", "the source exceeds the current package byte limit")
    }
    let hash = Self.sha256Hex(data)
    let artifactURL = inventory.packageDirectory
      .appendingPathComponent("\(hash).json", isDirectory: false)
    try validateArtifactTarget(
      artifactURL,
      packageData: data,
      inventory: inventory
    )

    let priorInventory = inventory.document
    let transaction = LegacyProductTransactionBoundary(
      root: layout.canonicalRoot,
      targets: [inventory.url, artifactURL]
    )
    do {
      return try transaction.run {
        try inventory.install(data: data)
      }
    } catch let operationError {
      // `InventoryStore.install(data:)` has its own in-memory rollback, but
      // restore here too because this boundary must remain correct if a
      // future repository implementation mutates before throwing.
      do {
        try inventory.restoreDocument(priorInventory, persist: false)
      } catch let restoreError {
        throw Self.recoveryRequired(
          operation: operationError,
          recovery: restoreError,
          phase: "inventory-memory"
        )
      }
      throw operationError
    }
  }

  private func recoverPending(whileHolding lock: ProductStateLock) throws {
    try lock.validate(protecting: layout.canonicalRoot)
    try ProductDataResetService.recoverPending(
      root: layout.canonicalRoot,
      whileHolding: lock
    )
    try ProductStateTransaction.recoverPending(root: layout.canonicalRoot)
  }

  private func validateInventoryPaths(_ inventory: InventoryStore) throws {
    let expectedInventory = layout.inventoryURL.resolvingSymlinksInPath().standardizedFileURL
    let actualInventory = inventory.url.resolvingSymlinksInPath().standardizedFileURL
    let expectedPackages = layout.packagesDirectoryURL.resolvingSymlinksInPath().standardizedFileURL
    let actualPackages = inventory.packageDirectory.resolvingSymlinksInPath().standardizedFileURL
    guard actualInventory == expectedInventory, actualPackages == expectedPackages else {
      throw MikroKhorosError.runtime(
        "inventory.install_storage_mismatch",
        "the Inventory source installation is not bound to the selected product root",
        details: [
          "product_root": layout.canonicalRoot.path,
          "inventory": actualInventory.path,
          "packages": actualPackages.path,
        ],
        suggestions: ["reload Inventory from the selected product root"]
      )
    }
  }

  private func validateArtifactTarget(
    _ artifactURL: URL,
    packageData: Data,
    inventory: InventoryStore
  ) throws {
    let hash = Self.sha256Hex(packageData)
    if FileManager.default.fileExists(atPath: artifactURL.path) {
      do {
        let existing = try Data(contentsOf: artifactURL, options: [.mappedIfSafe])
        guard Self.sha256Hex(existing) == hash else {
          throw MikroKhorosError.runtime(
            "object_package.content_corrupt",
            "the exact package artifact target already contains different bytes",
            details: ["content_hash": hash, "path": artifactURL.path]
          )
        }
      } catch let error as MikroKhorosError {
        throw error
      } catch {
        throw MikroKhorosError.runtime(
          "object_package.content_corrupt",
          "the exact package artifact target could not be verified",
          details: ["content_hash": hash]
        )
      }
      return
    }

    // A package record without its hash-named artifact is not repairable by
    // `InventoryStore.install(data:)`: hidden packages are made visible early
    // and return before writing bytes. Fail closed rather than publishing a
    // source whose runtime artifact is absent.
    guard let manifest = try? JSONDecoder().decode(ObjectPackageManifest.self, from: packageData)
    else { return }
    if inventory.document.packages.contains(where: {
      $0.manifest.id == manifest.id && $0.manifest.version == manifest.version
    }) {
      throw MikroKhorosError.runtime(
        "object_package.content_unavailable",
        "the retained package record has no exact artifact bytes",
        details: ["content_hash": hash, "path": artifactURL.path],
        suggestions: ["restore the retained package artifact before retrying"]
      )
    }
  }

  private func acquireData(
    _ source: String,
    policy: ObjectPackageAcquisitionPolicy,
    maximumBytes: Int
  ) async throws -> Data {
    try policy.validate(source: source)
    if let remote = URL(string: source), let scheme = remote.scheme?.lowercased(),
      scheme == "https" || scheme == "http"
    {
      return try await ObjectPackageDownloader.download(
        remote,
        maximumBytes: maximumBytes,
        acquisitionPolicy: policy
      )
    }
    return try localData(source, maximumBytes: maximumBytes)
  }

  private func localData(_ source: String, maximumBytes: Int) throws -> Data {
    if source.hasPrefix("builtin:") {
      return try FirstPartyPackageCatalog.data(named: String(source.dropFirst("builtin:".count)))
    }
    return try readLocal(source, maximumBytes: maximumBytes)
  }

  private func readLocal(_ source: String, maximumBytes: Int) throws -> Data {
    let url = URL(fileURLWithPath: source)
    guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
      let size = values.fileSize
    else {
      throw MikroKhorosError.runtime(
        "object_package.read_failed",
        "the local object source could not be read"
      )
    }
    guard size <= maximumBytes else {
      throw MikroKhorosError.runtime(
        "object_package.too_large",
        "the object package exceeds the configured byte limit",
        details: ["limit": String(maximumBytes)]
      )
    }
    do {
      let data = try Data(contentsOf: url, options: [.mappedIfSafe])
      guard data.count <= maximumBytes else {
        throw MikroKhorosError.runtime(
          "object_package.too_large",
          "the object package exceeds the configured byte limit",
          details: ["limit": String(maximumBytes)]
        )
      }
      return data
    } catch let error as MikroKhorosError {
      throw error
    } catch {
      throw MikroKhorosError.runtime(
        "object_package.read_failed",
        "the local object source could not be read"
      )
    }
  }

  private static func recoveryRequired(
    operation: Error,
    recovery: Error,
    phase: String
  ) -> MikroKhorosError {
    MikroKhorosError.runtime(
      "product.transaction_recovery_required",
      "the product transaction could not restore persistent state",
      details: [
        "phase": phase,
        "operation_error": String(describing: operation),
        "recovery_error": String(describing: recovery),
      ],
      suggestions: [
        "run `khoros doctor` after restoring access to the affected product files"
      ]
    )
  }

  private static func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { byte in
      let value = String(byte, radix: 16)
      return value.count == 1 ? "0\(value)" : value
    }.joined()
  }
}

/// Short alias for hosts that prefer the human-facing Inventory vocabulary.
public typealias InventoryInstallApplicationService =
  LegacyInventorySourceInstallationService

/// The remaining legacy product mutations expressed as application use cases.
///
/// A case describes authority and durable scope; callers do not supply an
/// arbitrary URL list.  This keeps CLI and Web on the same transaction map and
/// makes every World target an exact runtime identity rather than a selector.
public enum ProductApplicationMutation: Equatable, Sendable {
  case configuration
  /// Selecting the current World changes only the durable catalog.  Keeping
  /// this as a distinct typed mutation prevents callers from treating a
  /// catalog selection as an unscoped in-memory preference.
  case worldSelection
  case inventoryAction
  case inventoryConfiguration
  case inventorySecret(existingCredentialHandles: Set<String>)
  case inventoryCapability
  case inventoryDuplicate
  case inventoryDelete(existingCredentialHandles: Set<String>)
  case agentCreation
  case worldListener(worldID: String)
  case worldRestock(worldID: String)
  case agentConfiguration(worldID: String?)
  case agentRemoval(worldID: String)
  case agentProfile(worldID: String?)
  case library(worldID: String)
  case worldRuntime(worldID: String)
  case worldObjectAction(worldID: String)
  case crossStoreWorld(
    worldID: String,
    includesCatalog: Bool,
    includesAgents: Bool,
    includesInventory: Bool
  )

  func transactionScope(in layout: ProductLayout) throws
    -> (targets: [URL], affectedWorldIDs: Set<String>)
  {
    var targets: [URL]
    var worldIDs: Set<String> = []
    switch self {
    case .configuration:
      targets = [layout.configurationURL]
    case .worldSelection:
      targets = [layout.catalogURL]
    case .inventoryAction, .inventoryConfiguration, .inventoryCapability, .inventoryDuplicate:
      targets = [layout.inventoryURL]
    case .inventorySecret(let handles), .inventoryDelete(let handles):
      targets = [layout.inventoryURL]
      targets.append(contentsOf: try credentialURLs(handles, layout: layout))
    case .worldListener(let worldID), .worldRestock(let worldID), .library(let worldID):
      try validateWorldID(worldID)
      targets = [layout.inventoryURL, try layout.worldURL(for: worldID)]
      worldIDs = [worldID]
    case .agentCreation:
      targets = [layout.agentURL]
    case .agentConfiguration(let worldID), .agentProfile(let worldID):
      targets = [layout.agentURL]
      if let worldID {
        try validateWorldID(worldID)
        targets.append(layout.inventoryURL)
        targets.append(try layout.worldURL(for: worldID))
        worldIDs = [worldID]
      }
    case .agentRemoval(let worldID):
      try validateWorldID(worldID)
      targets = [layout.agentURL, layout.inventoryURL, try layout.worldURL(for: worldID)]
      worldIDs = [worldID]
    case .worldRuntime(let worldID), .worldObjectAction(let worldID):
      try validateWorldID(worldID)
      targets = [layout.inventoryURL, try layout.worldURL(for: worldID)]
      worldIDs = [worldID]
    case .crossStoreWorld(
      let worldID,
      let includesCatalog,
      let includesAgents,
      let includesInventory
    ):
      try validateWorldID(worldID)
      targets = [try layout.worldURL(for: worldID)]
      if includesCatalog { targets.append(layout.catalogURL) }
      if includesAgents { targets.append(layout.agentURL) }
      if includesInventory { targets.append(layout.inventoryURL) }
      worldIDs = [worldID]
    }
    return (deduplicated(targets), worldIDs)
  }

  fileprivate var retainedCredentialHandlesBeforeMutation: Set<String>? {
    switch self {
    case .inventorySecret(let handles): handles
    default: nil
    }
  }

  /// Mutating world-management actions already own a specialized transaction
  /// inside `WorldRuntime`. That boundary restores the complete live runtime
  /// aggregate, including credit-service state, which this composition layer
  /// cannot reconstruct. The coordinator still performs product recovery and
  /// loaded-repository restoration, but must not nest another durable
  /// transaction around that runtime-owned commit.
  fileprivate var delegatesDurableTransactionToOperation: Bool {
    if case .worldObjectAction = self { return true }
    return false
  }

  private func validateWorldID(_ worldID: String) throws {
    guard InventoryIdentity.isValid(worldID) else {
      throw MikroKhorosError.runtime(
        "product.transaction_world_invalid",
        "an application mutation requires an exact World identity",
        details: ["world": worldID]
      )
    }
  }

  private func credentialURLs(_ handles: Set<String>, layout: ProductLayout) throws -> [URL] {
    guard handles.allSatisfy(InventoryIdentity.isValid) else {
      throw MikroKhorosError.runtime(
        "product.transaction_credential_invalid",
        "an application mutation contains an invalid credential handle"
      )
    }
    return handles.sorted().map {
      layout.credentialsDirectoryURL.appendingPathComponent($0, isDirectory: false)
    }
  }

  private func deduplicated(_ urls: [URL]) -> [URL] {
    var paths: Set<String> = []
    return urls.compactMap { url in
      let normalized = url.standardizedFileURL
      return paths.insert(normalized.path).inserted ? normalized : nil
    }
  }
}

/// One recoverable application transaction boundary shared by CLI and Web.
///
/// The runner already owns the product lock while its repositories are live,
/// so this coordinator deliberately requires that lock instead of acquiring a
/// nested one. Pending reset and product transactions are recovered before the
/// transaction begins. A caller supplies an in-memory restore closure for the
/// repositories it loaded; inability to restore that graph is promoted to the
/// same recovery-required error as a durable rollback failure.
public struct ProductApplicationTransactionCoordinator: Sendable,
  ProductMutationTransactionBoundary
{
  public let layout: ProductLayout

  public init(layout: ProductLayout) {
    self.layout = layout
  }

  /// Runs a legacy cross-store mutation as an Application-owned operation.
  ///
  /// This overload is the dependency-injection seam for services that still
  /// operate on the legacy `InventoryStore` and `WorldRuntime` graph.  It
  /// acquires the product lock only after the caller has produced a bounded
  /// scope, recovers pending state before the operation, and keeps the
  /// transaction target list immutable for the whole operation.
  public func run<T: Sendable>(
    scope: ProductTransactionScope,
    operation: @escaping @Sendable () throws -> T,
    restoreInMemory: @escaping @Sendable () throws -> Void
  ) throws -> T {
    try validate(scope: scope)
    let lock = try ProductStateLock(root: layout.canonicalRoot)
    defer { withExtendedLifetime(lock) {} }
    return try run(
      scope: scope,
      whileHolding: lock,
      operation: operation,
      restoreInMemory: restoreInMemory
    )
  }

  /// Variant for a composition root that already owns the exact product lock.
  /// The lock is validated, never reacquired, so a host can release its
  /// startup/read lock before handing a mutation to a service without
  /// creating a nested-lock deadlock.
  public func run<T: Sendable>(
    scope: ProductTransactionScope,
    whileHolding productLock: ProductStateLock,
    operation: @escaping @Sendable () throws -> T,
    restoreInMemory: @escaping @Sendable () throws -> Void
  ) throws -> T {
    try validate(scope: scope)
    try productLock.validate(protecting: layout.canonicalRoot)
    try recoverPending(whileHolding: productLock)

    let boundary = LegacyProductTransactionBoundary(
      root: layout.canonicalRoot,
      targets: scope.targetPaths.map { URL(fileURLWithPath: $0) },
      affectedWorldIDs: scope.affectedWorldIDs
    )
    do {
      return try boundary.runLegacy {
        try operation()
      }
    } catch let operationError {
      do {
        try restoreInMemory()
      } catch let recoveryError {
        throw Self.recoveryRequired(
          operation: operationError,
          recovery: recoveryError,
          phase: "application-memory"
        )
      }
      throw operationError
    }
  }

  public func run<T>(
    _ mutation: ProductApplicationMutation,
    whileHolding productLock: ProductStateLock,
    operation: () throws -> T,
    restoreInMemory: () throws -> Void = {}
  ) throws -> T {
    try productLock.validate(protecting: layout.canonicalRoot)
    try recoverPending(whileHolding: productLock)
    if mutation.delegatesDurableTransactionToOperation {
      do {
        return try operation()
      } catch let operationError {
        try restoreLoadedState(
          after: operationError,
          mutation: mutation,
          restoreInMemory: restoreInMemory
        )
      }
    }
    let scope = try mutation.transactionScope(in: layout)
    let boundary = LegacyProductTransactionBoundary(
      root: layout.canonicalRoot,
      targets: scope.targets,
      affectedWorldIDs: scope.affectedWorldIDs
    )
    do {
      return try boundary.runLegacy(operation)
    } catch let operationError {
      try restoreLoadedState(
        after: operationError,
        mutation: mutation,
        restoreInMemory: restoreInMemory
      )
    }
  }

  /// Async counterpart for local work such as consuming a captured provider
  /// response. Network and provider acquisition must finish before entering
  /// this lock-confined commit boundary.
  public func run<T>(
    _ mutation: ProductApplicationMutation,
    whileHolding productLock: ProductStateLock,
    operation: () async throws -> T,
    restoreInMemory: () throws -> Void = {}
  ) async throws -> T {
    try productLock.validate(protecting: layout.canonicalRoot)
    try recoverPending(whileHolding: productLock)
    if mutation.delegatesDurableTransactionToOperation {
      do {
        return try await operation()
      } catch let operationError {
        try restoreLoadedState(
          after: operationError,
          mutation: mutation,
          restoreInMemory: restoreInMemory
        )
      }
    }

    let scope = try mutation.transactionScope(in: layout)
    let transaction = try ProductStateTransaction.begin(
      targets: scope.targets,
      affectedWorldIDs: scope.affectedWorldIDs,
      root: layout.canonicalRoot
    )
    let result: T
    do {
      result = try await operation()
    } catch let operationError {
      try rollbackAndRestore(
        transaction,
        after: operationError,
        phase: "operation",
        mutation: mutation,
        restoreInMemory: restoreInMemory
      )
    }
    do {
      try transaction.commit()
    } catch let commitError {
      try rollbackAndRestore(
        transaction,
        after: commitError,
        phase: "commit",
        mutation: mutation,
        restoreInMemory: restoreInMemory
      )
    }
    return result
  }

  private func recoverPending(whileHolding productLock: ProductStateLock) throws {
    try ProductDataResetService.recoverPending(
      root: layout.canonicalRoot,
      whileHolding: productLock
    )
    try ProductStateTransaction.recoverPending(root: layout.canonicalRoot)
  }

  private func rollbackAndRestore(
    _ transaction: ProductStateTransaction,
    after operationError: Error,
    phase: String,
    mutation: ProductApplicationMutation,
    restoreInMemory: () throws -> Void
  ) throws -> Never {
    var rollbackError: Error?
    do {
      try transaction.rollback()
    } catch {
      rollbackError = error
    }
    do {
      try restoreLoadedRepositories(
        mutation: mutation,
        restoreInMemory: restoreInMemory
      )
    } catch let restoreError {
      throw Self.recoveryRequired(
        operation: operationError,
        recovery: restoreError,
        phase: "application-memory"
      )
    }
    if let rollbackError {
      throw Self.recoveryRequired(
        operation: operationError,
        recovery: rollbackError,
        phase: phase
      )
    }
    throw operationError
  }

  private func restoreLoadedState(
    after operationError: Error,
    mutation: ProductApplicationMutation,
    restoreInMemory: () throws -> Void
  ) throws -> Never {
    do {
      try restoreLoadedRepositories(
        mutation: mutation,
        restoreInMemory: restoreInMemory
      )
    } catch let recoveryError {
      throw Self.recoveryRequired(
        operation: operationError,
        recovery: recoveryError,
        phase: "application-memory"
      )
    }
    throw operationError
  }

  private func restoreLoadedRepositories(
    mutation: ProductApplicationMutation,
    restoreInMemory: () throws -> Void
  ) throws {
    if let retained = mutation.retainedCredentialHandlesBeforeMutation {
      try removeNewCredentialVersions(retaining: retained)
    }
    try restoreInMemory()
  }

  private func removeNewCredentialVersions(retaining handles: Set<String>) throws {
    guard FileManager.default.fileExists(atPath: layout.credentialsDirectoryURL.path) else {
      return
    }
    do {
      for url in try FileManager.default.contentsOfDirectory(
        at: layout.credentialsDirectoryURL,
        includingPropertiesForKeys: nil,
        options: [.skipsHiddenFiles]
      )
      where InventoryIdentity.isValid(url.lastPathComponent)
        && !handles.contains(url.lastPathComponent)
      {
        try FileManager.default.removeItem(at: url)
      }
    } catch {
      throw MikroKhorosError.persistence(
        "could not remove an uncommitted credential version"
      )
    }
  }

  private func validate(scope: ProductTransactionScope) throws {
    let expectedRoot = layout.canonicalRoot.resolvingSymlinksInPath().standardizedFileURL
    let requestedRoot = URL(fileURLWithPath: scope.rootPath)
      .resolvingSymlinksInPath().standardizedFileURL
    guard requestedRoot == expectedRoot else {
      throw MikroKhorosError.runtime(
        "product.transaction_scope_mismatch",
        "the application transaction scope belongs to a different product root",
        details: [
          "expected_root": expectedRoot.path,
          "requested_root": requestedRoot.path,
        ],
        suggestions: ["create the mutation boundary from the selected ProductLayout"]
      )
    }
    guard !scope.targetPaths.isEmpty else {
      throw MikroKhorosError.runtime(
        "product.transaction_scope_empty",
        "an application mutation must name at least one durable target"
      )
    }
  }

  private static func recoveryRequired(
    operation: Error,
    recovery: Error,
    phase: String
  ) -> MikroKhorosError {
    MikroKhorosError.runtime(
      "product.transaction_recovery_required",
      "the product transaction could not restore application state",
      details: [
        "phase": phase,
        "operation_error": String(describing: operation),
        "recovery_error": String(describing: recovery),
      ],
      suggestions: [
        "run `khoros doctor` after restoring access to the affected product files"
      ]
    )
  }
}
