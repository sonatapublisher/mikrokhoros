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
import MikroKhorosApplication

/// The exact effect of deleting one world-bound Inventory fork as part of a
/// General-to-world scope move.  The cleanup preview is retained in the
/// product-level preview so the confirmation screen and the commit phase use
/// the same identities.
public struct InventoryScopeMoveWorldImpact: Codable, Equatable, Sendable {
  public let worldID: String
  public let forkID: String
  public let cleanup: WorldInventoryUsingCleanupPreview

  public init(
    worldID: String,
    forkID: String,
    cleanup: WorldInventoryUsingCleanupPreview
  ) {
    self.worldID = worldID
    self.forkID = forkID
    self.cleanup = cleanup
  }

  public var concreteObjectIDs: [String] { cleanup.concreteObjectIDs }
  public var rootObjectIDs: [String] { cleanup.rootObjectIDs }
  public var listenerObjectIDs: [String] { cleanup.listenerObjectIDs }
  public var restockRuleIDs: [String] { cleanup.restockRuleIDs }
  public var restockNotificationIDs: [String] { cleanup.restockNotificationIDs }
  public var reportIDs: [String] { cleanup.reportIDs }
}

/// A side-effect-free product-level Inventory scope move preview.
public struct InventoryScopeMovePreview: Codable, Equatable, Sendable {
  public let plan: InventoryObjectMovePlan
  public let impacts: [InventoryScopeMoveWorldImpact]

  public init(
    plan: InventoryObjectMovePlan,
    impacts: [InventoryScopeMoveWorldImpact] = []
  ) {
    self.plan = plan
    self.impacts = impacts.sorted {
      if $0.worldID != $1.worldID { return $0.worldID < $1.worldID }
      return $0.forkID < $1.forkID
    }
  }

  public var requiresConfirmation: Bool {
    plan.requiresDependentForkCleanup
      || impacts.contains { !$0.cleanup.isEmpty }
  }

  public var affectedWorldIDs: [String] {
    Array(Set(impacts.map(\.worldID))).sorted()
  }

  public var dependentForkIDs: [String] { plan.dependentForkIDs }

  public var concreteObjectIDs: [String] {
    Array(Set(impacts.flatMap(\.concreteObjectIDs))).sorted()
  }
}

/// A short-lived two-step confirmation token for a destructive scope move.
/// The service keeps the delay and expiry in its state so both the interactive
/// CLI and Web layers can render the same countdown without owning security
/// decisions themselves.
public struct InventoryScopeMoveChallenge: Codable, Equatable, Sendable {
  public let id: String
  public let token: String
  public let preview: InventoryScopeMovePreview
  public let issuedAt: Date
  public let unlocksAt: Date
  public let expiresAt: Date

  public init(
    id: String,
    token: String,
    preview: InventoryScopeMovePreview,
    issuedAt: Date,
    unlocksAt: Date,
    expiresAt: Date
  ) {
    self.id = id
    self.token = token
    self.preview = preview
    self.issuedAt = issuedAt
    self.unlocksAt = unlocksAt
    self.expiresAt = expiresAt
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

public enum InventoryScopeMoveConfirmationStep: String, Codable, Sendable {
  case first
  case second
}

public enum InventoryScopeMoveConfirmationState: Equatable, Sendable {
  case awaitingFirstConfirmation(InventoryScopeMoveChallenge)
  case waitingForSecondConfirmation(InventoryScopeMoveChallenge)
}

public struct InventoryScopeMoveResult: Codable, Equatable, Sendable {
  public let movedObject: InventoryObjectRecord
  public let deletedForkIDs: [String]
  public let cleanedWorldIDs: [String]

  public init(
    movedObject: InventoryObjectRecord,
    deletedForkIDs: [String] = [],
    cleanedWorldIDs: [String] = []
  ) {
    self.movedObject = movedObject
    self.deletedForkIDs = deletedForkIDs.sorted()
    self.cleanedWorldIDs = cleanedWorldIDs.sorted()
  }
}

/// Coordinates an identity-preserving Inventory scope move across the
/// Inventory document and every world document that owns a dependent fork.
///
/// General and world-direct moves are single-document operations.  Moving a
/// General source with active forks is deliberately a product operation: the
/// world projections are prepared and removed first, the forks are then
/// tombstoned in one Inventory batch, and only then is the original source
/// moved.  Every durable write is covered by the product lock and a
/// crash-recoverable ProductStateTransaction.
public final class InventoryScopeMoveService: @unchecked Sendable {
  public typealias WorldLoader = (String) throws -> WorldRuntime

  public static let defaultSecondConfirmationDelay: TimeInterval = 5
  public static let defaultConfirmationLifetime: TimeInterval = 60
  public static let maximumPendingChallenges = 64

  public let inventory: InventoryStore
  public let root: URL
  public let configuration: RuntimeConfiguration
  /// The Application-owned durable boundary used by production composition
  /// roots.  `nil` remains a compatibility path for direct legacy callers;
  /// CLI/Web composition should inject the coordinator explicitly.
  public let transactionBoundary: (any ProductMutationTransactionBoundary)?

  private struct PendingChallenge {
    let challenge: InventoryScopeMoveChallenge
    var firstConfirmed: Bool
  }

  private let now: () -> Date
  private let identityProvider: () -> String
  private let secondConfirmationDelay: TimeInterval
  private let confirmationLifetime: TimeInterval
  private let challengeLock = NSLock()
  private var pendingChallenges: [String: PendingChallenge] = [:]

  public init(
    inventory: InventoryStore,
    root: URL? = nil,
    configuration: RuntimeConfiguration = .defaults,
    now: @escaping () -> Date = Date.init,
    identityProvider: @escaping () -> String = InventoryIdentity.make,
    secondConfirmationDelay: TimeInterval =
      InventoryScopeMoveService.defaultSecondConfirmationDelay,
    confirmationLifetime: TimeInterval =
      InventoryScopeMoveService.defaultConfirmationLifetime,
    transactionBoundary: (any ProductMutationTransactionBoundary)? = nil
  ) throws {
    try configuration.validate()
    let inventoryURL = inventory.url.standardizedFileURL
    let canonicalRoot = inventoryURL.deletingLastPathComponent()
    guard inventoryURL.lastPathComponent == "inventory.json",
      canonicalRoot.appendingPathComponent("inventory.json").path == inventoryURL.path,
      root == nil || root!.standardizedFileURL.path == canonicalRoot.path
    else {
      throw MikroKhorosError.runtime(
        "inventory.move_root_invalid",
        "scope moves must use the product root containing inventory.json",
        details: ["inventory": inventoryURL.path, "root": (root ?? canonicalRoot).path]
      )
    }
    self.inventory = inventory
    self.root = canonicalRoot
    self.configuration = configuration
    self.transactionBoundary = transactionBoundary
    self.now = now
    self.identityProvider = identityProvider
    let delay = Self.boundedDuration(secondConfirmationDelay)
    self.secondConfirmationDelay = delay
    self.confirmationLifetime = max(
      delay + 1,
      Self.boundedDuration(confirmationLifetime)
    )
  }

  public var hasPendingChallenge: Bool {
    withChallengeLock {
      pruneExpiredChallenges(at: now())
      return !pendingChallenges.isEmpty
    }
  }

  public var confirmationState: InventoryScopeMoveConfirmationState? {
    withChallengeLock {
      pruneExpiredChallenges(at: now())
      guard
        let pending = pendingChallenges.values.sorted(by: {
          $0.challenge.issuedAt < $1.challenge.issuedAt
        }).last
      else { return nil }
      return pending.firstConfirmed
        ? .waitingForSecondConfirmation(pending.challenge)
        : .awaitingFirstConfirmation(pending.challenge)
    }
  }

  /// Computes the complete consequence set without mutating Inventory,
  /// world documents, or the persisted event journal.
  public func preview(
    id: String,
    to scope: InventoryObjectScope,
    worldLoader: WorldLoader? = nil
  ) throws -> InventoryScopeMovePreview {
    let plan = try inventory.planMove(id: id, to: scope)
    let source = try inventory.resolve(plan.objectID)
    guard source.templateSource == nil else {
      throw moveFailure(
        "inventory.move_template_source",
        "a canonical world-template source cannot be moved through ordinary Inventory scope management",
        details: ["object": source.id]
      )
    }
    if plan.from == plan.to {
      return InventoryScopeMovePreview(plan: plan)
    }
    if let destinationWorldID = plan.to.worldID {
      try validateDestinationWorld(destinationWorldID)
      // A destination that already contains a direct installation is
      // ambiguous: it may have been created under an older workflow and is
      // not part of this source's bound projection. Keep the operation
      // explicitly fail-closed; legacy direct projections in other
      // registered worlds are still enumerated and cleaned below.
      let destinationRuntime = try loadAuthoritativeWorld(destinationWorldID)
      let destinationArtifacts = destinationRuntime.copies(inventoryID: source.id)
      guard destinationArtifacts.isEmpty else {
        throw moveFailure(
          "inventory.move_destination_contaminated",
          "the destination world already contains installations of this Inventory object",
          details: [
            "world": destinationWorldID,
            "object": source.id,
            "concrete_objects": destinationArtifacts.map(\.hash).sorted().joined(separator: ","),
          ],
          suggestions: [
            "remove the existing installations or choose another destination world"
          ]
        )
      }
    }
    struct CleanupSource {
      let inventoryID: String
      let worldID: String
      let dependentFork: Bool
      let directGeneralSource: Bool
    }
    var cleanupSources: [CleanupSource] = []
    if plan.requiresDependentForkCleanup {
      cleanupSources.append(
        contentsOf: plan.dependentForkIDs.map {
          CleanupSource(
            inventoryID: $0,
            worldID: "",
            dependentFork: true,
            directGeneralSource: false
          )
        })
    }
    if let sourceWorldID = plan.from.worldID,
      plan.to.worldID != sourceWorldID
    {
      cleanupSources.append(
        CleanupSource(
          inventoryID: source.id,
          worldID: sourceWorldID,
          dependentFork: false,
          directGeneralSource: false
        )
      )
    }

    var loadedWorlds: [String: WorldRuntime] = [:]
    var impacts: [InventoryScopeMoveWorldImpact] = []

    // General sources historically could be deployed directly into a world
    // before the fork/Using boundary was enforced.  Those projections are
    // still owned by the source and must be included in the move preview;
    // otherwise moving the source would leave an orphaned concrete object or
    // merchant rule behind.  Inspect every registered world from the
    // authoritative catalog, including the destination, and make the exact
    // source projection part of the same transaction.
    if plan.from.isGeneral {
      for worldID in try registeredWorldIDs() {
        if worldID == plan.to.worldID { continue }
        try validateRegisteredWorld(
          worldID,
          missingCode: "inventory.move_source_world_missing",
          role: "source"
        )
        cleanupSources.append(
          CleanupSource(
            inventoryID: source.id,
            worldID: worldID,
            dependentFork: false,
            directGeneralSource: true
          )
        )
      }
    }

    guard !cleanupSources.isEmpty else {
      return InventoryScopeMovePreview(plan: plan)
    }

    for cleanupSource in cleanupSources {
      let inventoryObject = try inventory.resolve(
        cleanupSource.inventoryID,
        includeDeleted: cleanupSource.dependentFork
      )
      let worldID: String
      if cleanupSource.directGeneralSource {
        guard inventoryObject.id == source.id,
          source.scope.isGeneral,
          !inventoryObject.deleted
        else {
          throw moveFailure(
            "inventory.move_lineage_changed",
            "the General Inventory source changed before its world projection preview",
            details: ["object": source.id],
            suggestions: ["run the Inventory move preview again"]
          )
        }
        worldID = cleanupSource.worldID
      } else if cleanupSource.dependentFork {
        guard inventoryObject.isFork,
          inventoryObject.forkProvenance?.parentInventoryObjectID == source.id,
          let binding = inventoryObject.worldBinding,
          InventoryIdentity.isValid(binding.worldID),
          inventoryObject.deleted || inventoryObject.scope == .world(binding.worldID)
        else {
          throw moveFailure(
            "inventory.move_lineage_changed",
            "a dependent Inventory fork no longer matches the move preview",
            details: ["fork": cleanupSource.inventoryID],
            suggestions: ["run the Inventory move preview again"]
          )
        }
        worldID = binding.worldID
      } else {
        guard inventoryObject.id == source.id,
          inventoryObject.worldBinding?.worldID == cleanupSource.worldID,
          !inventoryObject.deleted
        else {
          throw moveFailure(
            "inventory.move_lineage_changed",
            "the world-bound Inventory source changed before its move preview",
            details: ["object": source.id],
            suggestions: ["run the Inventory move preview again"]
          )
        }
        worldID = cleanupSource.worldID
      }
      guard InventoryIdentity.isValid(worldID) else {
        throw moveFailure(
          "inventory.move_world_invalid",
          "the world bound to an Inventory source is invalid",
          details: ["world": worldID]
        )
      }
      // A bound source is only meaningful when its world is an actual
      // catalog entry backed by the matching document.  Do not let a rogue
      // world JSON (or a stale custom loader) become an implicit cleanup
      // target.
      try validateRegisteredWorld(
        worldID,
        missingCode: "inventory.move_source_world_missing",
        role: "source"
      )
      let runtime: WorldRuntime
      if let existing = loadedWorlds[worldID] {
        runtime = existing
      } else {
        runtime = try loadWorld(worldID, with: worldLoader)
        loadedWorlds[worldID] = runtime
      }
      let moveContext = cleanupContext(
        plan: plan,
        worldID: worldID,
        dependentFork: cleanupSource.dependentFork,
        directGeneralSource: cleanupSource.directGeneralSource,
        sourceDeleted: inventoryObject.deleted,
        moveSourceRevision: source.revision
      )
      let cleanup = try runtime.previewInventoryUsingCleanupForScopeMove(
        inventoryID: cleanupSource.inventoryID,
        moveContext: moveContext
      )
      guard cleanup.worldID == worldID,
        cleanup.inventoryObjectID == cleanupSource.inventoryID
      else {
        throw moveFailure(
          "inventory.move_world_mismatch",
          "a dependent fork's world cleanup projection has the wrong identity",
          details: ["object": cleanupSource.inventoryID, "world": worldID]
        )
      }
      // A tombstoned fork with no remaining world projection needs no empty
      // event.  It is still present in the Inventory move plan and is kept as
      // a historical tombstone, but skipping a no-op impact avoids creating a
      // misleading cleanup marker.  Explicit projection-only cleanup APIs
      // continue to journal empty records when a caller asks for them.
      if !cleanup.isEmpty
        || (!cleanupSource.directGeneralSource && !inventoryObject.deleted)
      {
        impacts.append(
          InventoryScopeMoveWorldImpact(
            worldID: worldID,
            forkID: cleanupSource.inventoryID,
            cleanup: cleanup
          )
        )
      }
    }
    return InventoryScopeMovePreview(plan: plan, impacts: impacts)
  }

  /// Starts a confirmation challenge for a preview.  The challenge is
  /// required only for moves that delete active dependent forks; callers may
  /// still use it for a harmless move when they want one uniform UI flow.
  @discardableResult
  public func beginMove(
    id: String,
    to scope: InventoryObjectScope,
    worldLoader: WorldLoader? = nil
  ) throws -> InventoryScopeMoveChallenge {
    let preview = try preview(id: id, to: scope, worldLoader: worldLoader)
    return try beginMove(preview: preview)
  }

  /// Compatibility spelling for hosts that call this phase “prepare”.
  @discardableResult
  public func prepareMove(
    id: String,
    to scope: InventoryObjectScope,
    worldLoader: WorldLoader? = nil
  ) throws -> InventoryScopeMoveChallenge {
    try beginMove(id: id, to: scope, worldLoader: worldLoader)
  }

  private func beginMove(preview: InventoryScopeMovePreview) throws
    -> InventoryScopeMoveChallenge
  {
    let issuedAt = now()
    let id = identityProvider()
    let token = identityProvider()
    guard InventoryIdentity.isValid(id), InventoryIdentity.isValid(token) else {
      throw moveFailure(
        "inventory.move_confirmation_unavailable",
        "could not create a safe Inventory move confirmation token"
      )
    }
    let challenge = InventoryScopeMoveChallenge(
      id: id,
      token: token,
      preview: preview,
      issuedAt: issuedAt,
      unlocksAt: issuedAt.addingTimeInterval(secondConfirmationDelay),
      expiresAt: issuedAt.addingTimeInterval(confirmationLifetime)
    )
    try withChallengeLock {
      pruneExpiredChallenges(at: issuedAt)
      guard pendingChallenges[token] == nil,
        !pendingChallenges.values.contains(where: { $0.challenge.id == id })
      else {
        throw moveFailure(
          "inventory.move_confirmation_unavailable",
          "could not create a unique Inventory move confirmation token"
        )
      }
      if pendingChallenges.count >= Self.maximumPendingChallenges,
        let oldest = pendingChallenges.min(by: {
          $0.value.challenge.issuedAt < $1.value.challenge.issuedAt
        })
      {
        pendingChallenges.removeValue(forKey: oldest.key)
      }
      pendingChallenges[token] = PendingChallenge(
        challenge: challenge,
        firstConfirmed: false
      )
    }
    return challenge
  }

  /// Records the first explicit confirmation.  The second step remains
  /// locked for the configured delay, even if a caller immediately submits
  /// another request with the same token.
  public func confirmFirst(token: String) throws -> InventoryScopeMoveChallenge {
    try withChallengeLock {
      let current = now()
      if let expired = pendingChallenges[token], current > expired.challenge.expiresAt {
        pendingChallenges.removeValue(forKey: token)
        pruneExpiredChallenges(at: current)
        throw moveFailure(
          "inventory.move_confirmation_expired",
          "the Inventory move confirmation expired; start the two-step confirmation again"
        )
      }
      pruneExpiredChallenges(at: current)
      guard var pending = pendingChallenges[token] else {
        throw moveFailure(
          "inventory.move_confirmation_required",
          "the Inventory move requires a valid first confirmation"
        )
      }
      guard current <= pending.challenge.expiresAt else {
        pendingChallenges.removeValue(forKey: token)
        throw moveFailure(
          "inventory.move_confirmation_expired",
          "the Inventory move confirmation expired; start the two-step confirmation again"
        )
      }
      pending.firstConfirmed = true
      pendingChallenges[token] = pending
      return pending.challenge
    }
  }

  /// Confirms the second step and performs the product transaction.
  @discardableResult
  public func confirmSecond(
    token: String,
    worldLoader: WorldLoader? = nil
  ) throws -> InventoryScopeMoveResult {
    let preview = try withChallengeLock {
      let current = now()
      if let expired = pendingChallenges[token], current > expired.challenge.expiresAt {
        pendingChallenges.removeValue(forKey: token)
        pruneExpiredChallenges(at: current)
        throw moveFailure(
          "inventory.move_confirmation_expired",
          "the Inventory move confirmation expired; start the two-step confirmation again",
          suggestions: ["request a new Inventory move confirmation"]
        )
      }
      pruneExpiredChallenges(at: current)
      guard let pending = pendingChallenges[token] else {
        throw moveFailure(
          "inventory.move_confirmation_required",
          "the Inventory move requires a first confirmation before the second confirmation"
        )
      }
      guard pending.firstConfirmed else {
        throw moveFailure(
          "inventory.move_confirmation_required",
          "the Inventory move requires a first confirmation before the second confirmation"
        )
      }
      guard current >= pending.challenge.unlocksAt else {
        throw moveFailure(
          "inventory.move_confirmation_locked",
          "the second Inventory move confirmation is still locked",
          details: [
            "seconds_remaining": String(
              pending.challenge.secondsUntilUnlocked(at: current)
            )
          ],
          suggestions: ["wait for the countdown to finish, then confirm again"]
        )
      }
      guard current <= pending.challenge.expiresAt else {
        pendingChallenges.removeValue(forKey: token)
        throw moveFailure(
          "inventory.move_confirmation_expired",
          "the Inventory move confirmation expired; start the two-step confirmation again",
          suggestions: ["request a new Inventory move confirmation"]
        )
      }
      pendingChallenges.removeValue(forKey: token)
      return pending.challenge.preview
    }
    return try execute(preview, worldLoader: worldLoader)
  }

  /// Uniform step API for UI hosts that transport the confirmation phase as a
  /// value rather than calling the two named methods.
  @discardableResult
  public func confirm(
    token: String,
    step: InventoryScopeMoveConfirmationStep,
    worldLoader: WorldLoader? = nil
  ) throws -> InventoryScopeMoveResult? {
    switch step {
    case .first:
      _ = try confirmFirst(token: token)
      return nil
    case .second:
      return try confirmSecond(token: token, worldLoader: worldLoader)
    }
  }

  public func cancelConfirmation(token: String? = nil) {
    withChallengeLock {
      pruneExpiredChallenges(at: now())
      if let token {
        pendingChallenges.removeValue(forKey: token)
      } else {
        pendingChallenges.removeAll()
      }
    }
  }

  /// Executes a no-dependent move immediately.  A move that would delete
  /// forks returns a token-bearing error so a caller cannot accidentally skip
  /// the two confirmations by choosing this convenience method.
  @discardableResult
  public func move(
    id: String,
    to scope: InventoryObjectScope,
    worldLoader: WorldLoader? = nil
  ) throws -> InventoryScopeMoveResult {
    let preview = try preview(id: id, to: scope, worldLoader: worldLoader)
    guard !preview.requiresConfirmation else {
      let challenge = try beginMove(preview: preview)
      throw moveFailure(
        "inventory.move_confirmation_required",
        "moving this General object will remove its installed world forks",
        details: ["token": challenge.token, "challenge": challenge.id],
        suggestions: ["confirm the move twice using the returned token"]
      )
    }
    return try execute(preview, worldLoader: worldLoader)
  }

  private func execute(
    _ expectedPreview: InventoryScopeMovePreview,
    worldLoader: WorldLoader?
  ) throws -> InventoryScopeMoveResult {
    _ = worldLoader
    let expectedWorldIDs = expectedPreview.affectedWorldIDs
    let expectedWorldURLs = try expectedWorldIDs.map(worldURL)
    let scope = ProductTransactionScope(
      rootPath: root.path,
      targetPaths: ([inventory.url] + expectedWorldURLs).map(\.path),
      affectedWorldIDs: Set(expectedWorldIDs)
    )
    if let transactionBoundary {
      let result = try transactionBoundary.run(
        scope: scope,
        operation: { [self] in
          try executeWithinBoundary(expectedPreview)
        },
        restoreInMemory: { [self] in
          try inventory.reloadFromDisk()
        }
      )
      inventory.garbageCollectUnreferencedCredentials()
      return result
    }

    let lock = try ProductStateLock(root: root)
    defer { withExtendedLifetime(lock) {} }
    try ProductDataResetService.recoverPending(root: root, whileHolding: lock)
    try ProductStateTransaction.recoverPending(root: root)
    // The caller may have opened Inventory before a previous interrupted
    // transaction was recovered.  Re-read the document while the product
    // lock is held, then build the stale-plan check from that canonical state.
    try inventory.reloadFromDisk()

    // A caller-supplied loader may return a cached live runtime.  It is useful
    // for the read-only preview surface, but it must never become the source
    // of a durable commit: an unrelated event in the authoritative world
    // file would otherwise be silently overwritten.  Recompute and load from
    // disk under the product lock for the commit phase.
    let currentPreview = try preview(
      id: expectedPreview.plan.objectID,
      to: expectedPreview.plan.to,
      worldLoader: nil
    )
    guard currentPreview == expectedPreview else {
      throw moveFailure(
        "inventory.move_plan_stale",
        "Inventory or world state changed after the move confirmation",
        suggestions: ["run the Inventory move preview again"]
      )
    }

    let worldURLs = try currentPreview.affectedWorldIDs.map(worldURL)
    let transaction = try ProductStateTransaction.begin(
      targets: [inventory.url] + worldURLs,
      affectedWorldIDs: Set(currentPreview.affectedWorldIDs),
      root: root
    )
    let priorInventory = inventory.document
    do {
      let result = try executeWithinBoundary(expectedPreview)
      try transaction.commit()
      inventory.garbageCollectUnreferencedCredentials()
      return result
    } catch {
      var recoveryErrors: [Error] = []
      do {
        try transaction.rollback()
      } catch {
        recoveryErrors.append(error)
      }
      do {
        try inventory.restoreDocument(priorInventory, persist: false)
      } catch {
        recoveryErrors.append(error)
      }
      guard recoveryErrors.isEmpty else {
        let reasons = recoveryErrors.map { String(describing: $0) }
          .joined(separator: " | ")
        throw moveFailure(
          "inventory.move_recovery_failed",
          "the Inventory scope move failed and product recovery also failed",
          details: [
            "original_error": String(describing: error),
            "recovery_error": reasons,
          ],
          suggestions: [
            "do not retry until the product transaction state has been repaired"
          ]
        )
      }
      throw error
    }
  }

  /// Performs the scope move after the Application transaction boundary has
  /// acquired the product lock and recovered durable state.  This function
  /// deliberately contains no lock or transaction operations; all file scope
  /// and rollback policy belongs to the injected Application boundary.
  private func executeWithinBoundary(
    _ expectedPreview: InventoryScopeMovePreview
  ) throws -> InventoryScopeMoveResult {
    try inventory.reloadFromDisk()
    let currentPreview = try preview(
      id: expectedPreview.plan.objectID,
      to: expectedPreview.plan.to,
      worldLoader: nil
    )
    guard currentPreview == expectedPreview else {
      throw moveFailure(
        "inventory.move_plan_stale",
        "Inventory or world state changed after the move confirmation",
        suggestions: ["run the Inventory move preview again"]
      )
    }

    var runtimes: [String: WorldRuntime] = [:]
    for worldID in currentPreview.affectedWorldIDs {
      runtimes[worldID] = try loadAuthoritativeWorld(worldID)
    }
    for impact in currentPreview.impacts {
      guard let runtime = runtimes[impact.worldID] else {
        throw moveFailure(
          "inventory.move_world_missing",
          "the dependent world could not be loaded",
          details: ["world": impact.worldID]
        )
      }
      guard let moveContext = impact.cleanup.moveContext else {
        throw moveFailure(
          "inventory.move_cleanup_identity_missing",
          "a scope-move impact is missing its authenticated cleanup context",
          details: ["world": impact.worldID, "object": impact.forkID]
        )
      }
      _ = try runtime.removeInventoryUsingDataForScopeMove(
        inventoryID: impact.forkID,
        expected: impact.cleanup,
        moveContext: moveContext
      )
    }

    try inventory.tombstoneObjects(
      currentPreview.plan.dependentForkIDs,
      persist: false,
      garbageCollectCredentials: false
    )
    let moved = try inventory.moveAfterDependentCleanup(
      id: currentPreview.plan.objectID,
      to: currentPreview.plan.to,
      dependentForkIDs: currentPreview.plan.dependentForkIDs,
      persist: false
    )

    // World references are part of Inventory's durable retention contract.
    // Recompute each affected world from its post-cleanup graph before the
    // one Inventory save, so no per-world save can strand a half-move.
    for worldID in currentPreview.affectedWorldIDs {
      guard let runtime = runtimes[worldID] else { continue }
      let references = runtime.activeInventoryArtifactReferences
      try inventory.synchronizeWorldReferences(
        worldID: worldID,
        credentialHandles: references.credentialHandles,
        packageHashes: references.packageHashes,
        persist: false
      )
    }
    try inventory.save(garbageCollectCredentials: false)
    for worldID in currentPreview.affectedWorldIDs {
      guard let runtime = runtimes[worldID] else { continue }
      try WorldStore.save(
        runtime.document,
        to: try worldURL(worldID),
        maximumBytes: configuration.runtime.maximumWorldBytes
      )
    }
    return InventoryScopeMoveResult(
      movedObject: moved,
      deletedForkIDs: currentPreview.plan.dependentForkIDs,
      cleanedWorldIDs: currentPreview.affectedWorldIDs
    )
  }

  private func loadWorld(_ worldID: String, with loader: WorldLoader?) throws -> WorldRuntime {
    let loaded: WorldRuntime
    if let loader {
      loaded = try loader(worldID)
    } else {
      return try loadAuthoritativeWorld(worldID)
    }
    guard loaded.harness.world.hash == worldID else {
      throw moveFailure(
        "inventory.move_world_mismatch",
        "the world loader returned a different world identity",
        details: ["expected_world": worldID, "actual_world": loaded.harness.world.hash]
      )
    }
    // WorldRuntime is intentionally rebuilt from its durable document.  A
    // caller-supplied runtime may be a live UI/CLI instance; mutating it would
    // make a failed transaction impossible to roll back in memory.  The clone
    // shares the authoritative Inventory store but has an isolated object
    // graph and event projection.
    return try WorldRuntime(
      document: loaded.document,
      configuration: loaded.configuration,
      inventory: inventory,
      productRoot: root,
      retainInventoryReferences: false
    )
  }

  private func loadAuthoritativeWorld(_ worldID: String) throws -> WorldRuntime {
    let document = try WorldStore.load(
      from: try worldURL(worldID),
      maximumBytes: configuration.runtime.maximumWorldBytes
    )
    return try WorldRuntime(
      document: document,
      configuration: configuration,
      inventory: inventory,
      productRoot: root,
      retainInventoryReferences: false
    )
  }

  private func withChallengeLock<T>(_ body: () throws -> T) rethrows -> T {
    challengeLock.lock()
    defer { challengeLock.unlock() }
    return try body()
  }

  private func pruneExpiredChallenges(at date: Date) {
    pendingChallenges = pendingChallenges.filter { _, pending in
      pending.challenge.expiresAt >= date
    }
  }

  private func cleanupContext(
    plan: InventoryObjectMovePlan,
    worldID: String,
    dependentFork: Bool,
    directGeneralSource: Bool,
    sourceDeleted: Bool,
    moveSourceRevision: Int
  ) -> WorldInventoryUsingCleanupContext {
    if directGeneralSource {
      // A legacy direct deployment has no world binding, but it is still a
      // projection of the General source being moved.  Record the enclosing
      // scope transition instead of pretending that the source merely had a
      // local projection removed: after the transaction the source is in the
      // destination world, and replay must authenticate that historical
      // transition through Inventory.scopeMoveHistory.
      return WorldInventoryUsingCleanupContext(
        moveFromScope: plan.from,
        moveToScope: plan.to,
        sourceBeforeScope: .general,
        sourceAfterScope: plan.to,
        sourceAfterDeleted: false,
        disposition: .moved,
        moveSourceRevision: moveSourceRevision
      )
    }
    if dependentFork && sourceDeleted {
      // A fork already tombstoned by an interrupted operation retains its
      // world binding and provenance.  This is projection-only cleanup: it
      // must not manufacture a second scope audit.
      let scope = InventoryObjectScope.world(worldID)
      return WorldInventoryUsingCleanupContext(
        moveFromScope: scope,
        moveToScope: scope,
        sourceBeforeScope: scope,
        sourceAfterScope: scope,
        sourceAfterDeleted: sourceDeleted,
        disposition: .removed,
        moveSourceRevision: nil
      )
    }
    let sourceBefore = InventoryObjectScope.world(worldID)
    if dependentFork {
      // The dependent fork remains world-bound while the Inventory record is
      // tombstoned.  Its cleanup event therefore records the parent source's
      // General -> World move separately from the fork's exact post-state.
      return WorldInventoryUsingCleanupContext(
        moveFromScope: plan.from,
        moveToScope: plan.to,
        sourceBeforeScope: sourceBefore,
        sourceAfterScope: sourceBefore,
        sourceAfterDeleted: true,
        disposition: .deletedFork,
        moveSourceRevision: moveSourceRevision
      )
    }
    return WorldInventoryUsingCleanupContext(
      moveFromScope: plan.from,
      moveToScope: plan.to,
      sourceBeforeScope: sourceBefore,
      sourceAfterScope: plan.to,
      sourceAfterDeleted: false,
      disposition: .moved,
      moveSourceRevision: moveSourceRevision
    )
  }

  private func validateDestinationWorld(_ worldID: String) throws {
    try validateRegisteredWorld(
      worldID,
      missingCode: "inventory.move_destination_missing",
      role: "destination"
    )
  }

  private func registeredWorldIDs() throws -> [String] {
    let worldsDirectory = root.appendingPathComponent("worlds", isDirectory: true)
    let catalogURL = worldsDirectory.appendingPathComponent("index.json", isDirectory: false)
    let catalog = try WorldCatalogStore(
      url: catalogURL,
      maximumBytes: configuration.runtime.maximumWorldBytes
    )
    return catalog.allWorlds().map(\.id)
  }

  private func validateRegisteredWorld(
    _ worldID: String,
    missingCode: String,
    role: String
  ) throws {
    guard InventoryIdentity.isValid(worldID) else {
      throw moveFailure(
        "world.id_invalid",
        "the selected world identity is invalid",
        details: ["world": worldID]
      )
    }
    let worldsDirectory = root.appendingPathComponent("worlds", isDirectory: true)
    let catalogURL = worldsDirectory.appendingPathComponent("index.json", isDirectory: false)
    let catalog = try WorldCatalogStore(
      url: catalogURL,
      maximumBytes: configuration.runtime.maximumWorldBytes
    )
    guard catalog.document.worlds.contains(where: { $0.id == worldID }) else {
      throw moveFailure(
        missingCode,
        "the \(role) world is not registered in the world catalog",
        details: ["world": worldID],
        suggestions: ["select an existing world from the world catalog"]
      )
    }
    let url = worldsDirectory.appendingPathComponent("\(worldID).json", isDirectory: false)
    guard FileManager.default.fileExists(atPath: url.path) else {
      throw moveFailure(
        missingCode,
        "the \(role) world is registered but its world document is missing",
        details: ["world": worldID]
      )
    }
    let document = try WorldStore.load(
      from: url,
      maximumBytes: configuration.runtime.maximumWorldBytes
    )
    guard document.worldID == worldID else {
      throw moveFailure(
        "inventory.move_\(role)_mismatch",
        "the \(role) world document has a different identity",
        details: ["expected_world": worldID, "actual_world": document.worldID]
      )
    }
  }

  private func worldURL(_ worldID: String) throws -> URL {
    guard InventoryIdentity.isValid(worldID) else {
      throw moveFailure(
        "world.id_invalid",
        "the selected world identity is invalid"
      )
    }
    return root.appendingPathComponent("worlds", isDirectory: true)
      .appendingPathComponent("\(worldID).json", isDirectory: false)
  }

  private static func boundedDuration(_ value: TimeInterval) -> TimeInterval {
    guard value.isFinite else { return 60 }
    return min(max(value, 0), 3_600)
  }

  private func moveFailure(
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
