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

/// The empty product state used when a product is started for the first time.
///
/// A reset deliberately does not run the default world template.  Callers can
/// use this value to re-create their in-memory stores after a successful reset;
/// the ordinary stores also produce these values when their files are absent.
public struct ProductDataResetEmptyState: Equatable, Sendable {
  public let configuration: RuntimeConfiguration
  public let inventory: InventoryDocument
  public let agents: AgentStoreDocument
  public let worlds: WorldCatalogDocument

  public init(
    configuration: RuntimeConfiguration = .defaults,
    inventory: InventoryDocument = InventoryDocument(),
    agents: AgentStoreDocument = AgentStoreDocument(),
    worlds: WorldCatalogDocument = WorldCatalogDocument()
  ) {
    self.configuration = configuration
    self.inventory = inventory
    self.agents = agents
    self.worlds = worlds
  }

  public static var firstRun: ProductDataResetEmptyState {
    ProductDataResetEmptyState()
  }
}

/// The result returned after the product root has been cleared and recreated.
///
/// ``state`` is a fresh, in-memory first-run state.  It is intentionally
/// returned by value so a long-running CLI or Web host can replace its store
/// instances without terminating the process.
public struct ProductDataResetResult: Equatable, Sendable {
  public let root: URL
  public let state: ProductDataResetEmptyState
  public let removedExistingData: Bool
  public let completedAt: Date

  public init(
    root: URL,
    state: ProductDataResetEmptyState = .firstRun,
    removedExistingData: Bool,
    completedAt: Date
  ) {
    self.root = root
    self.state = state
    self.removedExistingData = removedExistingData
    self.completedAt = completedAt
  }
}

/// A preview that can be shown before the first destructive confirmation.
public struct ProductDataResetPreview: Equatable, Sendable {
  public let root: URL
  public let dataEntryCount: Int

  public init(root: URL, dataEntryCount: Int) {
    self.root = root
    self.dataEntryCount = dataEntryCount
  }

  public var containsData: Bool { dataEntryCount > 0 }
}

/// The short-lived token issued after the first confirmation.
///
/// The second confirmation cannot be accepted until ``unlocksAt``.  Both the
/// token and the timestamps are explicit so a Web client and an interactive
/// CLI can render exactly the same countdown without depending on UI state.
public struct ProductDataResetChallenge: Codable, Equatable, Sendable {
  public let id: String
  public let root: URL
  /// A snapshot of the product root at the first confirmation.
  ///
  /// The challenge is intentionally bound to the root contents.  This keeps
  /// a token retained by a long-lived host from authorizing a later reset
  /// after another host has reset or repopulated the same root.
  public let rootFingerprint: String
  /// A durable generation value changed by each successful reset.
  ///
  /// The fingerprint catches ordinary writes while this generation also
  /// distinguishes two otherwise-identical empty roots after separate reset
  /// operations by different hosts.
  public let rootGeneration: String
  public let token: String
  public let issuedAt: Date
  public let unlocksAt: Date
  public let expiresAt: Date

  public init(
    id: String,
    root: URL,
    token: String,
    issuedAt: Date,
    unlocksAt: Date,
    expiresAt: Date,
    rootFingerprint: String = "",
    rootGeneration: String = ""
  ) {
    self.id = id
    self.root = root
    self.rootFingerprint = rootFingerprint
    self.rootGeneration = rootGeneration
    self.token = token
    self.issuedAt = issuedAt
    self.unlocksAt = unlocksAt
    self.expiresAt = expiresAt
  }

  private enum CodingKeys: String, CodingKey {
    case id
    case root
    case rootFingerprint
    case rootGeneration
    case token
    case issuedAt
    case unlocksAt
    case expiresAt
  }

  /// Keeps challenges encoded by an earlier build readable.  Challenges are
  /// normally host-local, but accepting a missing fingerprint here lets the
  /// second-confirmation path reject such a legacy challenge explicitly as
  /// stale instead of failing JSON decoding in a host adapter.
  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(String.self, forKey: .id)
    root = try container.decode(URL.self, forKey: .root)
    rootFingerprint = try container.decodeIfPresent(String.self, forKey: .rootFingerprint) ?? ""
    rootGeneration = try container.decodeIfPresent(String.self, forKey: .rootGeneration) ?? ""
    token = try container.decode(String.self, forKey: .token)
    issuedAt = try container.decode(Date.self, forKey: .issuedAt)
    unlocksAt = try container.decode(Date.self, forKey: .unlocksAt)
    expiresAt = try container.decode(Date.self, forKey: .expiresAt)
  }

  public func isUnlocked(at date: Date) -> Bool {
    date >= unlocksAt && date <= expiresAt
  }

  public func secondsUntilUnlocked(at date: Date) -> Int {
    guard date < unlocksAt else { return 0 }
    return max(0, Int(ceil(unlocksAt.timeIntervalSince(date))))
  }

  public func secondsUntilExpiry(at date: Date) -> Int {
    guard date < expiresAt else { return 0 }
    return max(0, Int(ceil(expiresAt.timeIntervalSince(date))))
  }
}

/// The reusable confirmation state presented by CLI and Web hosts.
public enum ProductDataResetConfirmationState: Equatable, Sendable {
  case awaitingFirstConfirmation
  case waitingForSecondConfirmation(ProductDataResetChallenge)
  case completed(ProductDataResetResult)
}

/// Coordinates the guarded, full-product data reset.
///
/// The service owns no product-specific UI.  A host displays ``preview()``,
/// calls ``confirmFirst()`` only after the first confirmation, then displays
/// the returned challenge and calls ``confirmSecond(token:)`` after the
/// countdown.  The same state machine therefore works for the interactive
/// console and the Web Settings page.
public final class ProductDataResetService: @unchecked Sendable {
  public static let defaultSecondConfirmationDelay: TimeInterval = 5
  public static let defaultConfirmationLifetime: TimeInterval = 60

  public let root: URL

  private let now: () -> Date
  private let identityProvider: () -> String
  private let secondConfirmationDelay: TimeInterval
  private let confirmationLifetime: TimeInterval
  /// Serializes the in-memory confirmation state and reset operations.
  ///
  /// ``ProductDataResetService`` is deliberately usable by synchronous CLI
  /// and Web adapters, so a small Foundation lock is preferable to forcing
  /// every host through an actor.  The product-wide file lock still provides
  /// cross-process serialization; this lock makes challenge consumption
  /// single-use inside one service instance as well.
  private let stateLock = NSLock()
  private var pendingChallenge: ProductDataResetChallenge?
  private var lastResult: ProductDataResetResult?

  public init(
    root: URL = MikroKhorosPaths.root,
    now: @escaping () -> Date = Date.init,
    identityProvider: @escaping () -> String = InventoryIdentity.make,
    secondConfirmationDelay: TimeInterval = ProductDataResetService.defaultSecondConfirmationDelay,
    confirmationLifetime: TimeInterval = ProductDataResetService.defaultConfirmationLifetime
  ) throws {
    self.root = try Self.validatedRoot(root)
    self.now = now
    self.identityProvider = identityProvider
    self.secondConfirmationDelay = Self.boundedDuration(secondConfirmationDelay)
    let minimumLifetime = self.secondConfirmationDelay + 1
    self.confirmationLifetime = max(
      minimumLifetime,
      Self.boundedDuration(confirmationLifetime)
    )
  }

  public var confirmationState: ProductDataResetConfirmationState {
    stateLock.lock()
    defer { stateLock.unlock() }
    pruneExpiredChallengeLocked()
    invalidateCompletedStateIfNeededLocked()
    if let pendingChallenge {
      return .waitingForSecondConfirmation(pendingChallenge)
    }
    if let lastResult {
      return .completed(lastResult)
    }
    return .awaitingFirstConfirmation
  }

  /// Returns a human-readable description of the exact product root and the
  /// direct entries that would be removed.
  public func preview() throws -> ProductDataResetPreview {
    stateLock.lock()
    defer { stateLock.unlock() }
    return try withProductRecoveryLock {
      let dataEntryCount = try Self.dataEntryCount(at: root)
      if dataEntryCount > 0 {
        lastResult = nil
      }
      return ProductDataResetPreview(root: root, dataEntryCount: dataEntryCount)
    }
  }

  /// Starts the two-step confirmation after the host has obtained the first
  /// affirmative answer.  The caller must wait for the challenge's unlock
  /// time before submitting its token.
  @discardableResult
  public func confirmFirst() throws -> ProductDataResetChallenge {
    stateLock.lock()
    defer { stateLock.unlock() }
    return try withProductRecoveryLock {
      let issuedAt = now()
      let id = identityProvider()
      let token = identityProvider()
      let rootFingerprint = try Self.rootFingerprint(at: root)
      let rootGeneration = try Self.readRootGeneration(at: root)
      guard InventoryIdentity.isValid(id), InventoryIdentity.isValid(token) else {
        throw Self.resetFailure(
          "product.reset_confirmation_unavailable",
          "could not create a safe reset confirmation token"
        )
      }
      let challenge = ProductDataResetChallenge(
        id: id,
        root: root,
        token: token,
        issuedAt: issuedAt,
        unlocksAt: issuedAt.addingTimeInterval(secondConfirmationDelay),
        expiresAt: issuedAt.addingTimeInterval(confirmationLifetime),
        rootFingerprint: rootFingerprint,
        rootGeneration: rootGeneration
      )
      pendingChallenge = challenge
      lastResult = nil
      return challenge
    }
  }

  /// Cancels an outstanding confirmation without touching product data.
  public func cancelConfirmation() {
    stateLock.lock()
    defer { stateLock.unlock() }
    pendingChallenge = nil
    lastResult = nil
  }

  /// Confirms the second step and clears the complete product root.
  @discardableResult
  public func confirmSecond(token: String) throws -> ProductDataResetResult {
    stateLock.lock()
    defer { stateLock.unlock() }
    guard let challenge = pendingChallenge else {
      throw Self.resetFailure(
        "product.reset_confirmation_required",
        "the reset requires a first confirmation before the second confirmation"
      )
    }
    guard token == challenge.token else {
      throw Self.resetFailure(
        "product.reset_confirmation_invalid",
        "the reset confirmation token is invalid"
      )
    }
    let current = now()
    guard current >= challenge.unlocksAt else {
      throw Self.resetFailure(
        "product.reset_confirmation_locked",
        "the second reset confirmation is still locked",
        details: [
          "seconds_remaining": String(challenge.secondsUntilUnlocked(at: current))
        ],
        suggestions: ["wait for the countdown to finish, then confirm again"]
      )
    }
    guard current <= challenge.expiresAt else {
      pendingChallenge = nil
      throw Self.resetFailure(
        "product.reset_confirmation_expired",
        "the reset confirmation expired; start the two-step confirmation again",
        suggestions: ["request a new reset confirmation"]
      )
    }

    guard !challenge.rootFingerprint.isEmpty else {
      pendingChallenge = nil
      throw Self.resetFailure(
        "product.reset_confirmation_stale",
        "the reset confirmation is no longer bound to the current product root",
        suggestions: ["request a new reset confirmation"]
      )
    }
    do {
      guard try Self.rootFingerprint(at: root) == challenge.rootFingerprint,
        try Self.readRootGeneration(at: root) == challenge.rootGeneration
      else {
        pendingChallenge = nil
        throw Self.resetFailure(
          "product.reset_confirmation_stale",
          "the product root changed after the first reset confirmation",
          suggestions: ["preview the current product root and request a new reset confirmation"]
        )
      }
    } catch let error as MikroKhorosError {
      pendingChallenge = nil
      throw error
    } catch {
      pendingChallenge = nil
      throw Self.resetFailure(
        "product.reset_confirmation_stale",
        "could not verify the product root for this reset confirmation",
        suggestions: ["preview the current product root and request a new reset confirmation"]
      )
    }

    // Consume the challenge before touching persistent state.  Keeping this
    // transition under stateLock makes a token single-use even when two
    // callers submit it concurrently.  A failed reset is deliberately not
    // retryable with the same challenge; recovery must complete first.
    pendingChallenge = nil
    do {
      let result = try performReset(
        completedAt: current,
        expectedRootFingerprint: challenge.rootFingerprint,
        expectedRootGeneration: challenge.rootGeneration
      )
      lastResult = result
      return result
    } catch {
      lastResult = nil
      throw error
    }
  }

  /// Performs the noninteractive path.  Both explicit flags are required so
  /// a script cannot accidentally turn a normal command into a destructive
  /// reset merely by omitting an interactive terminal.
  @discardableResult
  public func resetNonInteractive(
    destructive: Bool,
    confirmed: Bool
  ) throws -> ProductDataResetResult {
    stateLock.lock()
    defer { stateLock.unlock() }
    guard destructive, confirmed else {
      throw Self.resetFailure(
        "product.reset_confirmation_required",
        "noninteractive product reset requires both the destructive and confirmation flags",
        suggestions: ["pass the explicit destructive and confirmation flags"]
      )
    }
    pendingChallenge = nil
    do {
      let result = try performReset(completedAt: now())
      lastResult = result
      return result
    } catch {
      lastResult = nil
      throw error
    }
  }

  /// Recovers an interrupted staged reset.  A reset that has not reached its
  /// committed marker is rolled back from the sibling staging directory;
  /// committed data is kept cleared and only its temporary backup is removed.
  public func recoverPending() throws {
    stateLock.lock()
    defer { stateLock.unlock() }
    try Self.validateExistingRootIfPresent(root)
    let lock = try acquireProductLock()
    defer { withExtendedLifetime(lock) {} }
    try Self.validateExistingRootIfPresent(root)
    try Self.recoverProductStateTransactionsLocked(root: root)
    try Self.recoverPendingLocked(root: root)
  }

  /// Recovers an interrupted reset while the caller already holds the
  /// product-wide lock.  This overload is intended for startup paths that
  /// must recover every durable transaction before loading any product
  /// document.  The lock is not acquired or released by this method.
  ///
  /// The caller must keep ``lock`` alive for the complete call and must not
  /// load product stores before this method returns successfully.
  public func recoverPending(whileHolding lock: ProductStateLock) throws {
    _ = lock
    try Self.validateExistingRootIfPresent(root)
    try Self.recoverProductStateTransactionsLocked(root: root)
    try Self.recoverPendingLocked(root: root)
  }

  /// Recovers an interrupted reset before a host creates its other product
  /// stores.  This convenience keeps startup code from having to retain a
  /// reset service solely for recovery.
  public static func recoverPending(root: URL = MikroKhorosPaths.root) throws {
    try ProductDataResetService(root: root).recoverPending()
  }

  /// Recovers an interrupted reset while the caller already holds the
  /// product-wide lock.  See ``recoverPending(whileHolding:)``.
  public static func recoverPending(
    root: URL = MikroKhorosPaths.root,
    whileHolding lock: ProductStateLock
  ) throws {
    try ProductDataResetService(root: root).recoverPending(whileHolding: lock)
  }

  /// Acquires the product lock, recovers any interrupted reset, and only then
  /// invokes ``body``.  Hosts should load their persistent stores inside this
  /// closure so no reader can observe a partially cleared root.
  public static func withRecoveredPendingReset<T>(
    root: URL = MikroKhorosPaths.root,
    _ body: (ProductStateLock) throws -> T
  ) throws -> T {
    let service = try ProductDataResetService(root: root)
    let lock = try service.acquireProductLock()
    defer { withExtendedLifetime(lock) {} }
    try Self.validateExistingRootIfPresent(service.root)
    try Self.recoverProductStateTransactionsLocked(root: service.root)
    try Self.recoverPendingLocked(root: service.root)
    return try body(lock)
  }

  private func performReset(
    completedAt: Date,
    expectedRootFingerprint: String? = nil,
    expectedRootGeneration: String? = nil
  ) throws -> ProductDataResetResult {
    try Self.validateExistingRootIfPresent(root)
    let rootExisted = FileManager.default.fileExists(atPath: root.path)
    let lock = try acquireProductLock()
    defer { withExtendedLifetime(lock) {} }

    try Self.validateExistingRootIfPresent(root)
    do {
      // Product transactions and reset markers share the same product lock.
      // Recovering transactions first ensures a reset cannot move their
      // pending backup directory into reset staging and silently destroy the
      // only durable copy of a product document.
      try Self.recoverProductStateTransactionsLocked(root: root)
      try Self.recoverPendingLocked(root: root)
    } catch let recoveryError {
      throw Self.recoveryRequired(for: recoveryError)
    }

    if let expectedRootFingerprint, let expectedRootGeneration {
      do {
        guard try Self.rootFingerprint(at: root) == expectedRootFingerprint,
          try Self.readRootGeneration(at: root) == expectedRootGeneration
        else {
          throw Self.resetFailure(
            "product.reset_confirmation_stale",
            "the product root changed before the reset lock was acquired",
            suggestions: [
              "preview the current product root and request a new reset confirmation"
            ]
          )
        }
      } catch let error as MikroKhorosError {
        throw error
      } catch {
        throw Self.resetFailure(
          "product.reset_confirmation_stale",
          "could not verify the product root after acquiring the reset lock",
          suggestions: [
            "preview the current product root and request a new reset confirmation"
          ]
        )
      }
    }
    let manager = FileManager.default
    let entries = try Self.dataEntries(at: root)
    let resetID = identityProvider()
    guard InventoryIdentity.isValid(resetID) else {
      throw Self.resetFailure(
        "product.reset_failed",
        "could not create a safe product reset staging identity"
      )
    }
    let stage = Self.stagingURL(for: root, id: resetID)
    let markerURL = Self.resetMarkerURL(for: root)
    let generationURL = Self.resetGenerationURL(for: root)
    try Self.validateResetSupportPath(markerURL, root: root)
    try Self.validateResetSupportPath(stage, root: root)
    try Self.validateResetSupportPath(generationURL, root: root)
    guard !manager.fileExists(atPath: stage.path),
      !manager.fileExists(atPath: markerURL.path)
    else {
      throw Self.resetFailure(
        "product.reset_recovery_required",
        "an interrupted product reset must be recovered before another reset can begin",
        suggestions: ["run the product reset again after recovery completes"]
      )
    }

    var marker = ResetMarker(
      id: resetID,
      rootPath: root.path,
      stagePath: stage.path,
      state: .prepared,
      createdAt: completedAt
    )
    do {
      try Self.validateExistingRootIfPresent(root)
      try Self.validateResetSupportPath(markerURL, root: root)
      try Self.writeMarker(marker, to: markerURL)
      try Self.validateExistingRootIfPresent(root)
      try Self.validateResetSupportPath(stage, root: root)
      try manager.createDirectory(at: stage, withIntermediateDirectories: false)
      for entry in entries {
        try Self.validateExistingRootIfPresent(root)
        try Self.validateResetSupportPath(stage, root: root)
        guard entry.deletingLastPathComponent().standardizedFileURL.path == root.path else {
          throw Self.resetFailure(
            "product.reset_target_invalid",
            "a product data entry escaped the exact reset root"
          )
        }
        try manager.moveItem(
          at: entry,
          to: stage.appendingPathComponent(entry.lastPathComponent, isDirectory: false)
        )
      }
      marker.state = .staged
      try Self.validateExistingRootIfPresent(root)
      try Self.validateResetSupportPath(markerURL, root: root)
      try Self.writeMarker(marker, to: markerURL)
      try Self.writeRootGeneration(InventoryIdentity.make(), root: root)
      marker.state = .committed
      try Self.validateExistingRootIfPresent(root)
      try Self.validateResetSupportPath(markerURL, root: root)
      try Self.writeMarker(marker, to: markerURL)
      try Self.validateExistingRootIfPresent(root)
      try Self.validateResetSupportPath(stage, root: root)
      try manager.removeItem(at: stage)
      try Self.validateExistingRootIfPresent(root)
      try Self.validateResetSupportPath(markerURL, root: root)
      try Self.removeMarker(at: markerURL, root: root)
    } catch let operationError {
      do {
        try Self.validateExistingRootIfPresent(root)
        try Self.recoverPendingLocked(root: root)
      } catch let recoveryError {
        throw Self.recoveryRequired(for: operationError, recoveryError: recoveryError)
      }
      throw Self.mapResetError(operationError)
    }

    // ProductStateLock creates the root for a first-run product.  The lock is
    // released by the defer before the caller observes the result, leaving a
    // genuinely empty root rather than an initialized default template.
    return ProductDataResetResult(
      root: root,
      state: .firstRun,
      removedExistingData: rootExisted && !entries.isEmpty,
      completedAt: completedAt
    )
  }

  private func acquireProductLock() throws -> ProductStateLock {
    do {
      return try ProductStateLock(
        root: root,
        acquisitionTimeout: 30,
        retryInterval: 0.05
      )
    } catch ProductStateLockError.timedOut {
      throw Self.resetFailure(
        "product.reset_busy",
        "another process is using the product data right now",
        suggestions: ["wait for the other operation to finish, then retry"]
      )
    } catch {
      throw Self.mapResetError(error)
    }
  }

  /// Runs a read/confirmation operation while the same product lock used by
  /// reset and transaction recovery is held.  A caller must not load a store
  /// before entering this boundary: an interrupted transaction may otherwise
  /// be observed in its half-written state while another host is recovering it.
  private func withProductRecoveryLock<T>(_ body: () throws -> T) throws -> T {
    let lock = try acquireProductLock()
    defer { withExtendedLifetime(lock) {} }
    try Self.validateExistingRootIfPresent(root)
    try Self.recoverProductStateTransactionsLocked(root: root)
    try Self.recoverPendingLocked(root: root)
    return try body()
  }
}

extension ProductDataResetService {
  fileprivate static let maximumMarkerBytes = 1_048_576
  /// Hashing small regular files closes the otherwise possible same-size,
  /// same-metadata write between the two reset confirmations. Large product
  /// files stay bounded and remain protected by their metadata fingerprint.
  fileprivate static let maximumFingerprintContentBytes = 8 * 1_024 * 1_024

  fileprivate enum MarkerState: String, Codable {
    case prepared
    case staged
    case committed
  }

  fileprivate struct ResetMarker: Codable {
    let id: String
    let rootPath: String
    let stagePath: String
    var state: MarkerState
    let createdAt: Date
  }

  fileprivate func pruneExpiredChallengeLocked() {
    guard let challenge = pendingChallenge, now() > challenge.expiresAt else { return }
    pendingChallenge = nil
  }

  fileprivate func invalidateCompletedStateIfNeededLocked() {
    guard lastResult != nil else { return }
    do {
      try Self.validateExistingRootIfPresent(root)
      if try Self.dataEntryCount(at: root) > 0 {
        lastResult = nil
      }
    } catch {
      // A completed in-memory result is not authoritative when the root can
      // no longer be inspected safely.  Hosts can surface the next concrete
      // persistence/target error through preview or a reset operation.
      lastResult = nil
    }
  }

  fileprivate static func boundedDuration(_ value: TimeInterval) -> TimeInterval {
    guard value.isFinite else { return defaultSecondConfirmationDelay }
    return min(max(value, 0), 24 * 60 * 60)
  }

  /// Product transactions are recovered only while the caller owns the
  /// product-wide lock. Keeping this tiny wrapper here makes it difficult for
  /// a future reset/read path to accidentally recover after opening stores.
  fileprivate static func recoverProductStateTransactionsLocked(root: URL) throws {
    try ProductStateTransaction.recoverPending(root: root)
  }

  /// Returns a deterministic, metadata-based snapshot of the product root.
  ///
  /// The snapshot deliberately does not follow symbolic links or read
  /// arbitrary files.  Reset only moves direct children (and later removes
  /// the staging directory), so the root identity, names, file kinds,
  /// metadata, and link targets are sufficient to bind a short-lived
  /// challenge while avoiding a check-then-open race against a file that may
  /// have become a link.
  fileprivate static func rootFingerprint(at root: URL) throws -> String {
    do {
      try validateExistingRootIfPresent(root)
      var components = ["product-reset-root-v1"]
      if FileManager.default.fileExists(atPath: root.path) {
        let rootAttributes = try FileManager.default.attributesOfItem(atPath: root.path)
        let rootFileNumber = String(describing: rootAttributes[.systemFileNumber] ?? "")
        let rootSystemNumber = String(describing: rootAttributes[.systemNumber] ?? "")
        components.append("root-file=\(rootFileNumber)")
        components.append("root-system=\(rootSystemNumber)")
      }
      let entries = try dataEntries(at: root)
      for entry in entries {
        try validateExistingRootIfPresent(root)
        try appendFingerprint(
          for: entry,
          relativePath: entry.lastPathComponent,
          to: &components
        )
      }
      return SHA256Digest.hex(Data(components.joined(separator: "\u{0}").utf8))
    } catch let error as MikroKhorosError {
      throw error
    } catch {
      throw resetFailure(
        "product.reset_failed",
        "could not inspect the product root for reset confirmation"
      )
    }
  }

  /// A delayed operation can outlive a reset, even if a backup later restores
  /// the exact same payloads. Only the recovered, locked host may sample this.
  package static func generation(whileHolding lock: ProductStateLock) throws -> String {
    let root = lock.protectedRoot
    try lock.validate(protecting: root)
    return try readRootGeneration(at: root)
  }

  /// Reads the durable reset generation stored beside the product root.
  /// Missing is the generation used by roots created before generation
  /// binding was introduced.
  fileprivate static func readRootGeneration(at root: URL) throws -> String {
    let url = resetGenerationURL(for: root)
    try validateExistingRootIfPresent(root)
    try validateResetSupportPath(
      url,
      root: root,
      failureCode: "product.reset_recovery_failed"
    )
    let manager = FileManager.default
    guard manager.fileExists(atPath: url.path) else { return "" }
    do {
      let generation =
        try String(
          data: Data(contentsOf: url, options: [.mappedIfSafe]),
          encoding: .utf8
        )?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      guard InventoryIdentity.isValid(generation) else {
        throw resetFailure(
          "product.reset_recovery_failed",
          "the product reset generation is invalid"
        )
      }
      return generation
    } catch let error as MikroKhorosError {
      throw error
    } catch {
      throw resetFailure(
        "product.reset_recovery_failed",
        "could not read the product reset generation"
      )
    }
  }

  fileprivate static func writeRootGeneration(_ generation: String, root: URL) throws {
    guard InventoryIdentity.isValid(generation) else {
      throw resetFailure(
        "product.reset_failed",
        "could not create a safe product reset generation"
      )
    }
    let url = resetGenerationURL(for: root)
    do {
      try validateExistingRootIfPresent(root)
      try validateResetSupportPath(url, root: root)
      try AtomicFileStore.write(
        Data(generation.utf8),
        to: url,
        lockURL: url.appendingPathExtension("lock")
      )
    } catch let error as MikroKhorosError {
      throw error
    } catch {
      throw resetFailure(
        "product.reset_failed",
        "could not persist the product reset generation"
      )
    }
  }

  private static func appendFingerprint(
    for url: URL,
    relativePath: String,
    to components: inout [String]
  ) throws {
    let manager = FileManager.default
    let attributes = try manager.attributesOfItem(atPath: url.path)
    let type = attributes[.type] as? FileAttributeType
    let typeName = String(describing: type ?? .typeUnknown)
    let size = String(describing: attributes[.size] ?? "")
    let modified =
      (attributes[.modificationDate] as? Date)
      .map { String(format: "%.6f", $0.timeIntervalSince1970) } ?? ""
    let fileNumber = String(describing: attributes[.systemFileNumber] ?? "")
    let systemNumber = String(describing: attributes[.systemNumber] ?? "")
    components.append("path=\(relativePath)")
    components.append("type=\(typeName)")
    components.append("size=\(size)")
    components.append("modified=\(modified)")
    components.append("file=\(fileNumber)")
    components.append("system=\(systemNumber)")

    if type == .typeSymbolicLink {
      components.append(
        "target=\(try manager.destinationOfSymbolicLink(atPath: url.path))"
      )
      return
    }
    if type == .typeRegular,
      let byteCount = attributes[.size] as? NSNumber,
      byteCount.int64Value >= 0,
      byteCount.int64Value <= Int64(maximumFingerprintContentBytes)
    {
      let data = try Data(contentsOf: url, options: [.mappedIfSafe])
      components.append("content=\(SHA256Digest.hex(data))")
    } else if type == .typeRegular {
      components.append("content=omitted")
    }
    guard type == .typeDirectory else { return }
    let children = try manager.contentsOfDirectory(
      at: url,
      includingPropertiesForKeys: nil,
      options: []
    ).sorted { $0.lastPathComponent < $1.lastPathComponent }
    for child in children {
      try appendFingerprint(
        for: child,
        relativePath: relativePath + "/" + child.lastPathComponent,
        to: &components
      )
    }
  }

  /// Validates the sibling marker/staging path immediately before each
  /// operation that can create, inspect, move, or remove it.  URL
  /// canonicalization alone is not enough because an attacker can replace a
  /// path component with a symbolic link after an earlier check.
  fileprivate static func validateResetSupportPath(
    _ path: URL,
    root: URL,
    failureCode: String = "product.reset_target_invalid"
  ) throws {
    let parent = root.deletingLastPathComponent().standardizedFileURL
    guard path.path == path.standardizedFileURL.path,
      path.deletingLastPathComponent().standardizedFileURL.path == parent.path,
      parent.resolvingSymlinksInPath().standardizedFileURL.path == parent.path
    else {
      throw resetFailure(
        failureCode,
        "the reset marker or staging path is outside the exact product parent"
      )
    }
    let manager = FileManager.default
    guard
      !manager.fileExists(atPath: path.path)
        || path.resolvingSymlinksInPath().standardizedFileURL.path == path.path
    else {
      throw resetFailure(
        failureCode,
        "refusing to follow a symbolic link at a reset marker or staging path"
      )
    }
  }

  fileprivate static func recoveryRequired(
    for error: Error,
    recoveryError: Error? = nil
  ) -> MikroKhorosError {
    let operationIssue = mapResetError(error).issue
    let recoveryIssue = mapResetError(recoveryError ?? error).issue
    if operationIssue.code == "product.reset_recovery_required" {
      return mapResetError(error)
    }
    return resetFailure(
      "product.reset_recovery_required",
      "the product reset could not complete and recovery is required before product data is used",
      details: [
        "operation_error": operationIssue.code,
        "operation_message": operationIssue.message,
        "recovery_error": recoveryIssue.code,
        "recovery_message": recoveryIssue.message,
      ],
      suggestions: [
        "do not load or write product data until reset recovery succeeds",
        "retry the startup recovery path before attempting another reset",
      ]
    )
  }

  fileprivate static func validatedRoot(_ input: URL) throws -> URL {
    guard input.isFileURL else {
      throw resetFailure(
        "product.reset_target_invalid",
        "the product reset target must be a local filesystem directory"
      )
    }
    let root = input.standardizedFileURL
    guard !root.path.isEmpty, root.path == input.path else {
      throw resetFailure(
        "product.reset_target_invalid",
        "the product reset target must be a canonical local path"
      )
    }
    #if os(Windows)
      let portablePath = root.path.replacingOccurrences(of: "\\", with: "/")
      guard portablePath.range(of: #"^/?[A-Za-z]:/"#, options: .regularExpression) != nil else {
        throw resetFailure(
          "product.reset_target_invalid",
          "the product reset target must be an absolute path"
        )
      }
    #else
      guard root.path.hasPrefix("/") else {
        throw resetFailure(
          "product.reset_target_invalid",
          "the product reset target must be an absolute path"
        )
      }
    #endif
    guard root.path != root.deletingLastPathComponent().path,
      root.lastPathComponent != ".",
      root.lastPathComponent != ".."
    else {
      throw resetFailure(
        "product.reset_target_invalid",
        "refusing to reset a filesystem root or an empty product path"
      )
    }

    let manager = FileManager.default
    let resolved = root.resolvingSymlinksInPath().standardizedFileURL
    guard resolved.path == root.path else {
      throw resetFailure(
        "product.reset_target_invalid",
        "refusing to reset a product path that resolves through a symbolic link"
      )
    }
    let home = manager.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
      .standardizedFileURL
    guard root.path != home.path,
      !home.path.hasPrefix(root.path.hasSuffix("/") ? root.path : root.path + "/")
    else {
      throw resetFailure(
        "product.reset_target_invalid",
        "refusing to reset the user home directory or an ancestor of it"
      )
    }

    let broadAncestors = [
      "/",
      "/tmp",
      "/private/tmp",
      "/var",
      "/private/var",
      "/var/folders",
      "/private/var/folders",
      "/Users",
      "/home",
      "/root",
      "/Volumes",
      "/Applications",
      "/Library",
      "/System",
      "/private",
    ]
    let currentDirectory = URL(
      fileURLWithPath: manager.currentDirectoryPath,
      isDirectory: true
    ).standardizedFileURL.path
    guard !broadAncestors.contains(root.path), root.path != currentDirectory else {
      throw resetFailure(
        "product.reset_target_invalid",
        "refusing to reset a broad or ambiguous filesystem directory"
      )
    }
    guard manager.fileExists(atPath: root.deletingLastPathComponent().path) else {
      throw resetFailure(
        "product.reset_target_invalid",
        "the parent directory of the product root does not exist"
      )
    }
    var isDirectory: ObjCBool = false
    guard
      manager.fileExists(
        atPath: root.deletingLastPathComponent().path,
        isDirectory: &isDirectory
      ), isDirectory.boolValue
    else {
      throw resetFailure(
        "product.reset_target_invalid",
        "the parent of the product root is not a directory"
      )
    }
    return root
  }

  fileprivate static func validateExistingRootIfPresent(_ root: URL) throws {
    let standardizedRoot = root.standardizedFileURL
    let parent = standardizedRoot.deletingLastPathComponent()
    guard root.path == standardizedRoot.path,
      parent.resolvingSymlinksInPath().standardizedFileURL.path == parent.path
    else {
      throw resetFailure(
        "product.reset_target_invalid",
        "refusing to use a product root or parent that resolves through a symbolic link"
      )
    }
    var parentIsDirectory: ObjCBool = false
    guard
      FileManager.default.fileExists(
        atPath: parent.path,
        isDirectory: &parentIsDirectory
      ), parentIsDirectory.boolValue
    else {
      throw resetFailure(
        "product.reset_target_invalid",
        "the parent of the product root is not a directory"
      )
    }
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory) else {
      return
    }
    guard isDirectory.boolValue else {
      throw resetFailure(
        "product.reset_target_invalid",
        "the product reset target exists but is not a directory"
      )
    }
    let resolved = root.resolvingSymlinksInPath().standardizedFileURL
    guard resolved.path == root.path else {
      throw resetFailure(
        "product.reset_target_invalid",
        "refusing to reset a symbolic-link product target"
      )
    }
  }

  fileprivate static func dataEntryCount(at root: URL) throws -> Int {
    try dataEntries(at: root).count
  }

  fileprivate static func dataEntries(at root: URL) throws -> [URL] {
    try validateExistingRootIfPresent(root)
    guard FileManager.default.fileExists(atPath: root.path) else { return [] }
    do {
      return try FileManager.default.contentsOfDirectory(
        at: root,
        includingPropertiesForKeys: nil,
        options: []
      )
      .filter { $0.lastPathComponent != "command.lock" }
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
    } catch {
      throw resetFailure(
        "product.reset_failed",
        "could not enumerate the product data root"
      )
    }
  }

  fileprivate static func resetMarkerURL(for root: URL) -> URL {
    root.deletingLastPathComponent()
      .appendingPathComponent(".\(root.lastPathComponent).reset.json", isDirectory: false)
  }

  fileprivate static func resetGenerationURL(for root: URL) -> URL {
    root.deletingLastPathComponent()
      .appendingPathComponent(".\(root.lastPathComponent).reset-generation", isDirectory: false)
  }

  fileprivate static func stagingURL(for root: URL, id: String) -> URL {
    root.deletingLastPathComponent()
      .appendingPathComponent(".\(root.lastPathComponent).reset-\(id)", isDirectory: true)
  }

  fileprivate static func writeMarker(_ marker: ResetMarker, to url: URL) throws {
    do {
      let root = URL(fileURLWithPath: marker.rootPath, isDirectory: true).standardizedFileURL
      try validateExistingRootIfPresent(root)
      try validateResetSupportPath(url, root: root)
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
      encoder.dateEncodingStrategy = .iso8601
      try AtomicFileStore.write(
        try encoder.encode(marker),
        to: url,
        lockURL: url.appendingPathExtension("lock")
      )
    } catch let error as MikroKhorosError {
      throw error
    } catch {
      throw resetFailure("product.reset_failed", "could not persist the reset recovery marker")
    }
  }

  fileprivate static func removeMarker(at url: URL, root: URL) throws {
    let manager = FileManager.default
    do {
      try validateResetSupportPath(
        url,
        root: root,
        failureCode: "product.reset_recovery_failed"
      )
      let lockURL = url.appendingPathExtension("lock")
      let lockIsSafe =
        !manager.fileExists(atPath: lockURL.path)
        || lockURL.resolvingSymlinksInPath().standardizedFileURL.path == lockURL.path
      guard
        lockURL.deletingLastPathComponent().standardizedFileURL.path
          == root.deletingLastPathComponent().standardizedFileURL.path,
        lockIsSafe
      else {
        throw resetFailure(
          "product.reset_recovery_failed",
          "refusing to remove a symbolic link at the reset marker lock"
        )
      }
      if manager.fileExists(atPath: url.path) { try manager.removeItem(at: url) }
      if manager.fileExists(atPath: lockURL.path) { try manager.removeItem(at: lockURL) }
    } catch let error as MikroKhorosError {
      throw error
    } catch {
      throw resetFailure("product.reset_failed", "could not remove the reset recovery marker")
    }
  }

  fileprivate static func recoverPendingLocked(root: URL) throws {
    let markerURL = resetMarkerURL(for: root)
    let manager = FileManager.default
    try validateExistingRootIfPresent(root)
    try validateResetSupportPath(
      markerURL,
      root: root,
      failureCode: "product.reset_recovery_failed"
    )
    guard manager.fileExists(atPath: markerURL.path) else { return }
    let marker: ResetMarker
    do {
      let values = try markerURL.resourceValues(forKeys: [.fileSizeKey])
      guard let fileSize = values.fileSize,
        fileSize > 0,
        fileSize <= maximumMarkerBytes
      else {
        throw resetFailure(
          "product.reset_recovery_failed",
          "the reset recovery marker has an invalid size"
        )
      }
      let decoder = JSONDecoder()
      decoder.dateDecodingStrategy = .iso8601
      marker = try decoder.decode(
        ResetMarker.self,
        from: Data(contentsOf: markerURL, options: [.mappedIfSafe])
      )
    } catch {
      throw resetFailure(
        "product.reset_recovery_failed",
        "the reset recovery marker is invalid; product data was left untouched"
      )
    }
    guard InventoryIdentity.isValid(marker.id),
      URL(fileURLWithPath: marker.rootPath, isDirectory: true).standardizedFileURL.path
        == root.path,
      URL(fileURLWithPath: marker.stagePath, isDirectory: true).standardizedFileURL.path
        == stagingURL(for: root, id: marker.id).path
    else {
      throw resetFailure(
        "product.reset_recovery_failed",
        "the reset recovery marker targets an unexpected path"
      )
    }
    let stage = stagingURL(for: root, id: marker.id)
    try validateResetSupportPath(
      stage,
      root: root,
      failureCode: "product.reset_recovery_failed"
    )
    do {
      switch marker.state {
      case .committed:
        if manager.fileExists(atPath: stage.path) {
          try validateExistingRootIfPresent(root)
          try validateResetSupportPath(
            stage,
            root: root,
            failureCode: "product.reset_recovery_failed"
          )
          var stageIsDirectory: ObjCBool = false
          guard manager.fileExists(atPath: stage.path, isDirectory: &stageIsDirectory),
            stageIsDirectory.boolValue
          else {
            throw resetFailure(
              "product.reset_recovery_failed",
              "the reset staging path is not a directory"
            )
          }
          try manager.removeItem(at: stage)
        }
      case .prepared, .staged:
        guard manager.fileExists(atPath: stage.path) else {
          try removeMarker(at: markerURL, root: root)
          return
        }
        try validateExistingRootIfPresent(root)
        try validateResetSupportPath(
          stage,
          root: root,
          failureCode: "product.reset_recovery_failed"
        )
        var stageIsDirectory: ObjCBool = false
        guard manager.fileExists(atPath: stage.path, isDirectory: &stageIsDirectory),
          stageIsDirectory.boolValue
        else {
          throw resetFailure(
            "product.reset_recovery_failed",
            "the reset staging path is not a directory"
          )
        }
        for entry in try manager.contentsOfDirectory(
          at: stage,
          includingPropertiesForKeys: nil,
          options: []
        ).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
          try validateExistingRootIfPresent(root)
          try validateResetSupportPath(
            stage,
            root: root,
            failureCode: "product.reset_recovery_failed"
          )
          guard entry.deletingLastPathComponent().standardizedFileURL.path == stage.path else {
            throw resetFailure(
              "product.reset_recovery_failed",
              "the reset staging entry escaped the staging directory"
            )
          }
          let destination = root.appendingPathComponent(entry.lastPathComponent, isDirectory: false)
          guard entry.lastPathComponent != "command.lock",
            !manager.fileExists(atPath: destination.path)
          else {
            throw resetFailure(
              "product.reset_recovery_failed",
              "cannot safely restore an interrupted product reset"
            )
          }
          try validateExistingRootIfPresent(root)
          try manager.moveItem(at: entry, to: destination)
        }
        try validateExistingRootIfPresent(root)
        try validateResetSupportPath(
          stage,
          root: root,
          failureCode: "product.reset_recovery_failed"
        )
        try manager.removeItem(at: stage)
      }
      try removeMarker(at: markerURL, root: root)
    } catch let error as MikroKhorosError {
      throw error
    } catch {
      throw resetFailure(
        "product.reset_recovery_failed",
        "could not recover the interrupted product reset"
      )
    }
  }

  fileprivate static func mapResetError(_ error: Error) -> MikroKhorosError {
    if let error = error as? MikroKhorosError { return error }
    if let error = error as? ProductStateLockError, error == .timedOut {
      return resetFailure(
        "product.reset_busy",
        "another process is using the product data right now"
      )
    }
    return resetFailure("product.reset_failed", "could not clear the product data safely")
  }

  fileprivate static func resetFailure(
    _ code: String,
    _ message: String,
    details: [String: String] = [:],
    suggestions: [String] = []
  ) -> MikroKhorosError {
    .runtime(
      code,
      message,
      details: details,
      suggestions: suggestions
    )
  }
}
