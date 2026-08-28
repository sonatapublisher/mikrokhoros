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

/// The exact impact of deleting one concrete object from a World cell.
///
/// A cell contains instances, not Inventory sources.  The source ID is kept
/// here only as provenance needed by the legacy persistence bridge; the
/// object ID remains the authority for the mutation.  The preview is also
/// the value that a Web or CLI confirmation must echo back to the host.  It
/// is deliberately richer than ``WorldCopyDeletionPreview`` so a human can
/// see what else will be detached (Using, listeners, notifications, or
/// agent bindings) before a destructive action is accepted.
public struct WorldCellDeletionPreview: Codable, Equatable, Sendable {
  public let worldID: String
  public let objectID: String
  public let inventoryObjectID: String
  public let rootObjectIDs: [String]
  public let affectedObjectIDs: [String]
  public let usingObjectIDs: [String]
  public let listenerObjectIDs: [String]
  public let restockRuleIDs: [String]
  public let restockNotificationIDs: [String]
  public let reportIDs: [String]
  public let custodyObjectIDs: [String]
  public let equipmentBindingObjectIDs: [String]
  public let agentBindingIDs: [String]

  public init(
    worldID: String,
    objectID: String,
    inventoryObjectID: String,
    rootObjectIDs: [String],
    affectedObjectIDs: [String],
    usingObjectIDs: [String] = [],
    listenerObjectIDs: [String] = [],
    restockRuleIDs: [String] = [],
    restockNotificationIDs: [String] = [],
    reportIDs: [String] = [],
    custodyObjectIDs: [String] = [],
    equipmentBindingObjectIDs: [String] = [],
    agentBindingIDs: [String] = []
  ) {
    self.worldID = worldID
    self.objectID = objectID
    self.inventoryObjectID = inventoryObjectID
    self.rootObjectIDs = Self.canonical(rootObjectIDs)
    self.affectedObjectIDs = Self.canonical(affectedObjectIDs)
    self.usingObjectIDs = Self.canonical(usingObjectIDs)
    self.listenerObjectIDs = Self.canonical(listenerObjectIDs)
    self.restockRuleIDs = Self.canonical(restockRuleIDs)
    self.restockNotificationIDs = Self.canonical(restockNotificationIDs)
    self.reportIDs = Self.canonical(reportIDs)
    self.custodyObjectIDs = Self.canonical(custodyObjectIDs)
    self.equipmentBindingObjectIDs = Self.canonical(equipmentBindingObjectIDs)
    self.agentBindingIDs = Self.canonical(agentBindingIDs)
  }

  /// True for an impact that can affect more than one exact object or a
  /// live agent/world binding.  A single unbound leaf is the only compact
  /// confirmation path.
  public var requiresTwoStepConfirmation: Bool {
    affectedObjectIDs.count > 1
      || !custodyObjectIDs.isEmpty
      || !equipmentBindingObjectIDs.isEmpty
      || !agentBindingIDs.isEmpty
  }

  public var isLeaf: Bool { affectedObjectIDs.count == 1 }

  private static func canonical(_ values: [String]) -> [String] {
    Array(Set(values)).sorted()
  }
}

public enum WorldCellMutationError: Error, Equatable, Sendable {
  case objectNotFound(String)
  case worldRootCannotBeDeleted
  case fixedBackpackAttachment(String)
  case objectLineageMissing(String)
  case objectNotPlacedInWorld(String)
  case deletionPreviewChanged
}

/// A source that can be selected by the World-cell Add menu.  This is a
/// source projection, not a concrete object: selecting a General source may
/// create/reuse one World source, while selecting an existing World source
/// uses that exact source.  Keeping this value separate from
/// ``InventoryObjectRecord`` prevents the Web/CLI surface from accidentally
/// exposing package storage or concrete object counts as Inventory state.
public struct WorldCellSourceOption: Codable, Equatable, Sendable {
  public let id: String
  public let name: String
  public let scope: InventoryObjectScope

  public init(id: String, name: String, scope: InventoryObjectScope) {
    self.id = id
    self.name = name
    self.scope = scope
  }

  public var isGeneral: Bool { scope.isGeneral }
}

/// Read-only Add preview shared by CLI and Web.  ``willCreateWorldSource``
/// is advisory UI data; the commit phase recomputes it under the product lock
/// and never trusts a browser-provided boolean.
public struct WorldCellAddPreview: Codable, Equatable, Sendable {
  public let worldID: String
  public let coordinate: Coordinate
  public let source: WorldCellSourceOption
  public let willCreateWorldSource: Bool

  public init(
    worldID: String,
    coordinate: Coordinate,
    source: WorldCellSourceOption,
    willCreateWorldSource: Bool
  ) {
    self.worldID = worldID
    self.coordinate = coordinate
    self.source = source
    self.willCreateWorldSource = willCreateWorldSource
  }
}

/// A durable-scope-independent challenge for deleting a subtree or anything
/// with live custody/equipment bindings.  The challenge carries the exact
/// deletion preview so a second confirmation cannot widen the object set.
public struct WorldCellDeletionChallenge: Codable, Equatable, Sendable {
  public let id: String
  public let token: String
  public let preview: WorldCellDeletionPreview
  public let issuedAt: Date
  public let unlocksAt: Date
  public let expiresAt: Date

  public init(
    id: String,
    token: String,
    preview: WorldCellDeletionPreview,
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

public enum WorldCellDeletionConfirmationState: Equatable, Sendable {
  case awaitingFirstConfirmation(WorldCellDeletionChallenge)
  case waitingForSecondConfirmation(WorldCellDeletionChallenge)
}

/// Result returned after the exact World instance has been deleted.  The
/// source is intentionally not part of the mutation result beyond the
/// preview: deleting an instance never deletes or tombstones its Inventory
/// source.
public struct WorldCellDeletionResult: Codable, Equatable, Sendable {
  public let preview: WorldCellDeletionPreview

  public init(preview: WorldCellDeletionPreview) {
    self.preview = preview
  }
}

extension WorldRuntime {
  /// Builds a cell-level deletion preview for one exact concrete instance.
  ///
  /// This method never resolves by object name and never turns an Inventory
  /// source into a deletion scope.  It resolves the concrete registry ID,
  /// then asks the existing world deletion preflight to compute the exact
  /// source-backed subtree.  Fixed Backpack attachments are rejected before
  /// any preview is returned, so neither a browser nor a CLI can manufacture
  /// a drop/delete action for the lifecycle attachment.
  public func previewWorldCellDeletion(
    objectID: String
  ) throws -> WorldCellDeletionPreview {
    guard let object = harness.findObject(objectID) else {
      throw WorldCellMutationError.objectNotFound(objectID)
    }
    guard object !== harness.world else {
      throw WorldCellMutationError.worldRootCannotBeDeleted
    }
    if let agent = harness.agents.first(where: { $0.backpack === object }) {
      throw WorldCellMutationError.fixedBackpackAttachment(agent.hash)
    }
    guard let sourceID = object.lineage?.inventoryObjectID,
      InventoryIdentity.isValid(sourceID)
    else {
      // A visible concrete World object must always have source provenance.
      // Refusing a source-less object here is safer than falling back to a
      // broad type/name deletion path that could remove an unrelated object.
      throw WorldCellMutationError.objectLineageMissing(objectID)
    }
    guard object.parentSpace != nil, object.coordinate != nil else {
      throw WorldCellMutationError.objectNotPlacedInWorld(objectID)
    }

    // A container's subtree is part of the exact cell object.  An empty
    // container naturally produces a one-object impact, while a populated
    // one gets an explicit multi-object impact and therefore two-step UX.
    let deletion = try previewCopyDeletion(
      inventoryID: sourceID,
      scope: .objects([objectID]),
      recursive: true
    )
    let affected = Set(deletion.affectedObjectIDs)

    let usingObjectIDs = worldUsingObjects().filter { affected.contains($0.hash) }.map(\.hash)
    let listenerObjectIDs = listeners.filter { affected.contains($0) }
    let ruleIDs = restockRules.values.filter { rule in
      rule.inventoryObjectID == sourceID
        || rule.createdObjectIDs.contains(where: affected.contains)
    }.map(\.id)
    let ruleIDSet = Set(ruleIDs)
    let notificationIDs = restockNotifications.filter { notification in
      notification.inventoryObjectID == sourceID
        || ruleIDSet.contains(notification.restockRuleID)
    }.map(\.id)
    let reportIDs = reports.filter { report in
      report.inventoryObjectID == sourceID || affected.contains(report.objectID)
    }.map(\.id)

    var custodyObjectIDs: [String] = []
    var equipmentObjectIDs: [String] = []
    var agentIDs: [String] = []
    for agent in harness.agents {
      let roots = agent.holdings.occupiedRoots + [agent.backpack, agent.wallet]
      let matching = roots.flatMap { root in
        [root] + root.walkContents()
      }.filter { affected.contains($0.hash) }
      guard !matching.isEmpty else { continue }
      let unique = Array(Set(matching.map(\.hash))).sorted()
      custodyObjectIDs.append(contentsOf: unique)
      equipmentObjectIDs.append(contentsOf: unique)
      agentIDs.append(agent.hash)
    }

    return WorldCellDeletionPreview(
      worldID: harness.world.hash,
      objectID: objectID,
      inventoryObjectID: sourceID,
      rootObjectIDs: deletion.rootObjectIDs,
      affectedObjectIDs: deletion.affectedObjectIDs,
      usingObjectIDs: usingObjectIDs,
      listenerObjectIDs: Array(listenerObjectIDs),
      restockRuleIDs: ruleIDs,
      restockNotificationIDs: notificationIDs,
      reportIDs: reportIDs,
      custodyObjectIDs: custodyObjectIDs,
      equipmentBindingObjectIDs: equipmentObjectIDs,
      agentBindingIDs: agentIDs
    )
  }

  /// Applies exactly the previously previewed cell deletion.  The old
  /// Inventory-copy API remains the persistence implementation, but this
  /// bridge first verifies the concrete object ID, source, and complete
  /// impact so a stale browser/CLI response cannot broaden the delete scope.
  /// Product-level callers must surround this method with their shared
  /// Inventory + World transaction before saving both documents.
  @discardableResult
  public func deleteWorldCellObject(
    _ preview: WorldCellDeletionPreview
  ) throws -> WorldCellDeletionPreview {
    guard preview.worldID == harness.world.hash,
      let object = harness.findObject(preview.objectID),
      object !== harness.world,
      object.lineage?.inventoryObjectID == preview.inventoryObjectID
    else {
      throw WorldCellMutationError.deletionPreviewChanged
    }
    if let agent = harness.agents.first(where: { $0.backpack === object }) {
      throw WorldCellMutationError.fixedBackpackAttachment(agent.hash)
    }
    let current = try previewWorldCellDeletion(objectID: preview.objectID)
    guard current == preview else {
      throw WorldCellMutationError.deletionPreviewChanged
    }
    _ = try deleteCopies(
      inventoryID: preview.inventoryObjectID,
      scope: .objects([preview.objectID]),
      recursive: preview.affectedObjectIDs.count > 1
    )
    return preview
  }

  /// Installs one exact source at a cell.  General-to-World resolution and
  /// one-install reuse stay in ``deployInventoryObject``; this named bridge
  /// exists so Web, CLI, and future Application callers share the same
  /// cell-level vocabulary without reaching into a constructor.
  @discardableResult
  public func addWorldCellObject(
    sourceID: String,
    at coordinate: Coordinate,
    autoAdapt: Bool = false,
    persistInventorySource: Bool = false
  ) throws -> ObjectDeploymentRecord {
    try deployInventoryObject(
      sourceID,
      to: harness.world.hash,
      at: coordinate,
      autoAdapt: autoAdapt,
      persistInventorySource: persistInventorySource
    )
  }
}

/// Product-level coordinator for the World-cell Add/Delete affordances.
///
/// `WorldRuntime` owns the graph mutation, while this service owns the
/// cross-document boundary and the destructive confirmation state.  This is
/// the bridge used during the legacy-facade migration: both CLI and Web can
/// call these methods instead of constructing objects, resolving names, or
/// saving Inventory and World independently.
public final class WorldCellMutationService: @unchecked Sendable {
  public typealias WorldLoader = (String) throws -> WorldRuntime

  public static let defaultSecondConfirmationDelay: TimeInterval = 5
  public static let defaultConfirmationLifetime: TimeInterval = 60
  public static let maximumPendingChallenges = 64

  public let inventory: InventoryStore
  public let root: URL
  public let configuration: RuntimeConfiguration
  /// The Application-owned durable boundary used by production composition
  /// roots.  `nil` is retained only for legacy direct callers while the
  /// facade migration is in progress; those callers use the compatibility
  /// transaction path below.
  public let transactionBoundary: (any ProductMutationTransactionBoundary)?

  private struct PendingChallenge {
    let challenge: WorldCellDeletionChallenge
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
      WorldCellMutationService.defaultSecondConfirmationDelay,
    confirmationLifetime: TimeInterval =
      WorldCellMutationService.defaultConfirmationLifetime,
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
        "world.cell_root_invalid",
        "World cell mutations must use the product root containing inventory.json",
        details: [
          "inventory": inventoryURL.path,
          "root": (root ?? canonicalRoot).path,
        ]
      )
    }
    self.inventory = inventory
    self.root = canonicalRoot
    self.configuration = configuration
    self.transactionBoundary = transactionBoundary
    self.now = now
    self.identityProvider = identityProvider
    self.secondConfirmationDelay = Self.boundedDuration(secondConfirmationDelay)
    self.confirmationLifetime = max(
      self.secondConfirmationDelay + 1,
      Self.boundedDuration(confirmationLifetime)
    )
  }

  /// Current challenge state for a Web router or interactive console.  It is
  /// derived lazily, so an expired challenge is never presented as an active
  /// second-confirmation button.
  public var confirmationState: WorldCellDeletionConfirmationState? {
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

  public var hasPendingChallenge: Bool {
    withChallengeLock {
      pruneExpiredChallenges(at: now())
      return !pendingChallenges.isEmpty
    }
  }

  /// Returns existing World sources first, then reusable General sources.
  /// The ordering is part of the human contract, not a frontend preference,
  /// so a CLI completion and a Web selector produce the same menu.
  public func sourceOptions(for worldID: String) throws -> [WorldCellSourceOption] {
    _ = try validateRegisteredWorld(worldID)
    // Backpack is an agent-lifecycle attachment, not an ordinary World-cell
    // source.  Keep it out of the selector, but enforce the same invariant in
    // ``previewAdd`` below because a caller can still submit an ID directly.
    let worldSources = try inventory.worldObjects(worldID: worldID).filter {
      !FirstPartyPackageID.isFixedAgentAttachment($0.packageID)
    }
    let generalSources = inventory.generalObjects().filter {
      !FirstPartyPackageID.isFixedAgentAttachment($0.packageID)
    }
    let sources = worldSources + generalSources
    var seen = Set<String>()
    return sources.compactMap { source in
      guard !source.deleted, seen.insert(source.id).inserted else { return nil }
      return WorldCellSourceOption(
        id: source.id,
        name: source.name,
        scope: source.scope
      )
    }
  }

  /// Builds an Add preview against a caller-supplied read runtime.  A
  /// caller-provided loader is useful for a projection, but the commit path
  /// below always reloads the authoritative file under the product lock.
  public func previewAdd(
    sourceID: String,
    worldID: String,
    at coordinate: Coordinate,
    worldLoader: WorldLoader? = nil
  ) throws -> WorldCellAddPreview {
    _ = try validateRegisteredWorld(worldID)
    let source = try inventory.resolve(sourceID)
    guard !source.deleted else {
      throw MikroKhorosError.runtime(
        "world.cell_source_deleted",
        "the selected Inventory source is no longer available",
        details: ["source": source.id]
      )
    }
    guard !FirstPartyPackageID.isFixedAgentAttachment(source.packageID) else {
      throw MikroKhorosError.runtime(
        "object.fixed_agent_attachment",
        "Backpack is a fixed agent attachment and cannot be installed in a World cell",
        details: ["source": source.id],
        suggestions: ["use `backpack open` or `backpack close` to change the active space"]
      )
    }
    guard source.scope.isGeneral || source.worldBinding?.worldID == worldID else {
      throw MikroKhorosError.runtime(
        "world.cell_source_scope_mismatch",
        "the selected World source belongs to a different World",
        details: ["source": source.id, "world": worldID]
      )
    }
    let runtime = try runtime(for: worldID, loader: worldLoader)
    guard runtime.harness.world.hash == worldID else {
      throw MikroKhorosError.runtime(
        "world.cell_world_mismatch",
        "the World loader returned a different World identity",
        details: ["expected_world": worldID, "actual_world": runtime.harness.world.hash]
      )
    }
    let existingForks =
      source.isFork
      ? []
      : try inventory.forks(of: source.id, in: worldID, includeDeleted: true)
    let activeForks = existingForks.filter { !$0.deleted }
    guard activeForks.count <= 1 else {
      throw MikroKhorosError.runtime(
        "object.fork_install_duplicate",
        "more than one active World duplicate exists for this General source",
        details: ["source": source.id, "world": worldID],
        suggestions: ["choose the existing World source or explicitly Duplicate it"]
      )
    }
    let residualDeletedProjection = existingForks.contains { fork in
      fork.deleted && !runtime.copies(inventoryID: fork.id).isEmpty
    }
    guard !residualDeletedProjection else {
      throw MikroKhorosError.runtime(
        "object.fork_install_stale_duplicate",
        "a deleted World duplicate still has concrete objects in this World",
        details: ["source": source.id, "world": worldID],
        suggestions: ["clean the stale World projection before installing this source"]
      )
    }
    return WorldCellAddPreview(
      worldID: worldID,
      coordinate: coordinate,
      source: WorldCellSourceOption(id: source.id, name: source.name, scope: source.scope),
      willCreateWorldSource: source.scope.isGeneral && activeForks.isEmpty
    )
  }

  /// Atomically installs one source at a World coordinate.  General source
  /// selection may create one deferred World duplicate, but Inventory and
  /// World are saved together or neither survives.  Existing World sources
  /// never create a second source implicitly.
  @discardableResult
  public func add(
    sourceID: String,
    worldID: String,
    at coordinate: Coordinate,
    autoAdapt: Bool = false,
    worldLoader: WorldLoader? = nil
  ) throws -> ObjectDeploymentRecord {
    let expected = try previewAdd(
      sourceID: sourceID,
      worldID: worldID,
      at: coordinate,
      worldLoader: worldLoader
    )
    let worldURL = try worldURL(worldID)
    let scope = ProductTransactionScope(
      rootPath: root.path,
      targetPaths: [inventory.url.path, worldURL.path],
      affectedWorldIDs: [worldID]
    )
    if let transactionBoundary {
      let deployment = try transactionBoundary.run(
        scope: scope,
        operation: { [self] in
          try executeAddWithinBoundary(
            expected: expected,
            sourceID: sourceID,
            worldID: worldID,
            coordinate: coordinate,
            autoAdapt: autoAdapt,
            worldURL: worldURL
          )
        },
        restoreInMemory: { [self] in
          try inventory.reloadFromDisk()
        }
      )
      inventory.garbageCollectUnreferencedCredentials()
      return deployment
    }
    return try executeAddWithLegacyTransaction(
      expected: expected,
      sourceID: sourceID,
      worldID: worldID,
      coordinate: coordinate,
      autoAdapt: autoAdapt,
      worldURL: worldURL
    )
  }

  /// Reads an exact cell object preview.  No Inventory source name is used to
  /// resolve the target; the object ID is the only deletion authority.
  public func previewDelete(
    worldID: String,
    objectID: String,
    worldLoader: WorldLoader? = nil
  ) throws -> WorldCellDeletionPreview {
    _ = try validateRegisteredWorld(worldID)
    let runtime = try runtime(for: worldID, loader: worldLoader)
    return try runtime.previewWorldCellDeletion(objectID: objectID)
  }

  /// Leaf deletion is deliberately the compact path.  If the exact preview
  /// contains a subtree, custody, or equipment binding, this method returns a
  /// token-bearing error instead of silently downgrading safety to one click.
  @discardableResult
  public func delete(
    worldID: String,
    objectID: String,
    worldLoader: WorldLoader? = nil
  ) throws -> WorldCellDeletionResult {
    let preview = try previewDelete(worldID: worldID, objectID: objectID, worldLoader: worldLoader)
    guard !preview.requiresTwoStepConfirmation else {
      let challenge = try beginDelete(preview: preview)
      throw cellFailure(
        "world.cell_delete_confirmation_required",
        "deleting this World object affects a subtree or live custody binding",
        details: [
          "token": challenge.token,
          "challenge": challenge.id,
          "affected_objects": String(challenge.preview.affectedObjectIDs.count),
          "seconds_until_second": String(challenge.secondsUntilUnlocked(at: challenge.issuedAt)),
        ],
        suggestions: ["confirm the deletion twice using the returned token"]
      )
    }
    return try executeDelete(preview)
  }

  /// Starts the destructive path for a previously rendered exact preview.
  @discardableResult
  public func beginDelete(
    worldID: String,
    objectID: String,
    worldLoader: WorldLoader? = nil
  ) throws -> WorldCellDeletionChallenge {
    let preview = try previewDelete(worldID: worldID, objectID: objectID, worldLoader: worldLoader)
    guard preview.requiresTwoStepConfirmation else {
      throw cellFailure(
        "world.cell_delete_confirmation_not_required",
        "this leaf object uses the compact deletion confirmation"
      )
    }
    return try beginDelete(preview: preview)
  }

  public func confirmFirst(token: String) throws -> WorldCellDeletionChallenge {
    try withChallengeLock {
      let current = now()
      if let expired = pendingChallenges[token], current > expired.challenge.expiresAt {
        pendingChallenges.removeValue(forKey: token)
        pruneExpiredChallenges(at: current)
        throw cellFailure(
          "world.cell_delete_confirmation_expired",
          "the World object deletion confirmation expired; start again"
        )
      }
      pruneExpiredChallenges(at: current)
      guard var pending = pendingChallenges[token] else {
        throw cellFailure(
          "world.cell_delete_confirmation_required",
          "the World object deletion requires a valid first confirmation"
        )
      }
      pending.firstConfirmed = true
      pendingChallenges[token] = pending
      return pending.challenge
    }
  }

  @discardableResult
  public func confirmSecond(
    token: String,
    worldLoader: WorldLoader? = nil
  ) throws -> WorldCellDeletionResult {
    let preview = try withChallengeLock {
      let current = now()
      if let expired = pendingChallenges[token], current > expired.challenge.expiresAt {
        pendingChallenges.removeValue(forKey: token)
        pruneExpiredChallenges(at: current)
        throw cellFailure(
          "world.cell_delete_confirmation_expired",
          "the World object deletion confirmation expired; start again"
        )
      }
      pruneExpiredChallenges(at: current)
      guard let pending = pendingChallenges[token] else {
        throw cellFailure(
          "world.cell_delete_confirmation_required",
          "the World object deletion requires a valid first confirmation"
        )
      }
      guard pending.firstConfirmed else {
        throw cellFailure(
          "world.cell_delete_confirmation_required",
          "the World object deletion requires a first confirmation"
        )
      }
      guard current >= pending.challenge.unlocksAt else {
        throw cellFailure(
          "world.cell_delete_confirmation_locked",
          "the second World object deletion confirmation is still locked",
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
        throw cellFailure(
          "world.cell_delete_confirmation_expired",
          "the World object deletion confirmation expired; start again"
        )
      }
      pendingChallenges.removeValue(forKey: token)
      return pending.challenge.preview
    }
    // The loader parameter is intentionally accepted for API symmetry, but
    // execution always reloads the authoritative file under the product lock.
    _ = worldLoader
    return try executeDelete(preview)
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

  // MARK: Challenge and transaction internals

  private func beginDelete(preview: WorldCellDeletionPreview) throws
    -> WorldCellDeletionChallenge
  {
    let issuedAt = now()
    let id = identityProvider()
    let token = identityProvider()
    guard InventoryIdentity.isValid(id), InventoryIdentity.isValid(token) else {
      throw cellFailure(
        "world.cell_delete_confirmation_unavailable",
        "could not create a safe World object deletion confirmation"
      )
    }
    let challenge = WorldCellDeletionChallenge(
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
        throw cellFailure(
          "world.cell_delete_confirmation_unavailable",
          "could not create a unique World object deletion confirmation"
        )
      }
      if pendingChallenges.count >= Self.maximumPendingChallenges,
        let oldest = pendingChallenges.min(by: {
          $0.value.challenge.issuedAt < $1.value.challenge.issuedAt
        })
      {
        pendingChallenges.removeValue(forKey: oldest.key)
      }
      pendingChallenges[token] = PendingChallenge(challenge: challenge, firstConfirmed: false)
    }
    return challenge
  }

  private func executeDelete(_ expected: WorldCellDeletionPreview) throws
    -> WorldCellDeletionResult
  {
    let worldURL = try worldURL(expected.worldID)
    let scope = ProductTransactionScope(
      rootPath: root.path,
      targetPaths: [inventory.url.path, worldURL.path],
      affectedWorldIDs: [expected.worldID]
    )
    if let transactionBoundary {
      let result = try transactionBoundary.run(
        scope: scope,
        operation: { [self] in
          try executeDeleteWithinBoundary(expected)
        },
        restoreInMemory: { [self] in
          try inventory.reloadFromDisk()
        }
      )
      inventory.garbageCollectUnreferencedCredentials()
      return result
    }
    return try executeDeleteWithLegacyTransaction(expected, worldURL: worldURL)
  }

  private func executeAddWithinBoundary(
    expected: WorldCellAddPreview,
    sourceID: String,
    worldID: String,
    coordinate: Coordinate,
    autoAdapt: Bool,
    worldURL: URL
  ) throws -> ObjectDeploymentRecord {
    try inventory.reloadFromDisk()
    let current = try previewAdd(
      sourceID: sourceID,
      worldID: worldID,
      at: coordinate,
      worldLoader: nil
    )
    guard current == expected else {
      throw cellFailure(
        "world.cell_add_plan_stale",
        "Inventory or World state changed after the Add preview",
        suggestions: ["open the empty cell again and choose a source"]
      )
    }
    let runtime = try loadAuthoritativeWorld(worldID)
    let deployment = try runtime.addWorldCellObject(
      sourceID: sourceID,
      at: coordinate,
      autoAdapt: autoAdapt,
      persistInventorySource: false
    )
    try synchronizeAndSave(runtime, worldURL: worldURL)
    return deployment
  }

  private func executeAddWithLegacyTransaction(
    expected: WorldCellAddPreview,
    sourceID: String,
    worldID: String,
    coordinate: Coordinate,
    autoAdapt: Bool,
    worldURL: URL
  ) throws -> ObjectDeploymentRecord {
    let lock = try acquireProductLock()
    defer { withExtendedLifetime(lock) {} }
    try recoverProductState(whileHolding: lock)
    try inventory.reloadFromDisk()
    let transaction = try ProductStateTransaction.begin(
      targets: [inventory.url, worldURL],
      affectedWorldIDs: [worldID],
      root: root
    )
    let priorInventory = inventory.document
    do {
      let deployment = try executeAddWithinBoundary(
        expected: expected,
        sourceID: sourceID,
        worldID: worldID,
        coordinate: coordinate,
        autoAdapt: autoAdapt,
        worldURL: worldURL
      )
      try transaction.commit()
      inventory.garbageCollectUnreferencedCredentials()
      return deployment
    } catch {
      try restoreAfterFailure(
        transaction: transaction,
        priorInventory: priorInventory,
        originalError: error,
        operation: "World cell Add"
      )
    }
  }

  private func executeDeleteWithinBoundary(
    _ expected: WorldCellDeletionPreview
  ) throws -> WorldCellDeletionResult {
    try inventory.reloadFromDisk()
    let currentRuntime = try loadAuthoritativeWorld(expected.worldID)
    let current = try currentRuntime.previewWorldCellDeletion(objectID: expected.objectID)
    guard current == expected else {
      throw cellFailure(
        "world.cell_delete_plan_stale",
        "the World object or its deletion impact changed after confirmation",
        suggestions: ["open the exact object again and preview deletion"]
      )
    }
    _ = try currentRuntime.deleteWorldCellObject(current)
    try synchronizeAndSave(
      currentRuntime,
      worldURL: try worldURL(expected.worldID)
    )
    return WorldCellDeletionResult(preview: current)
  }

  private func executeDeleteWithLegacyTransaction(
    _ expected: WorldCellDeletionPreview,
    worldURL: URL
  ) throws -> WorldCellDeletionResult {
    let lock = try acquireProductLock()
    defer { withExtendedLifetime(lock) {} }
    try recoverProductState(whileHolding: lock)
    try inventory.reloadFromDisk()
    let transaction = try ProductStateTransaction.begin(
      targets: [inventory.url, worldURL],
      affectedWorldIDs: [expected.worldID],
      root: root
    )
    let priorInventory = inventory.document
    do {
      let result = try executeDeleteWithinBoundary(expected)
      try transaction.commit()
      inventory.garbageCollectUnreferencedCredentials()
      return result
    } catch {
      try restoreAfterFailure(
        transaction: transaction,
        priorInventory: priorInventory,
        originalError: error,
        operation: "World cell deletion"
      )
    }
  }

  private func runtime(for worldID: String, loader: WorldLoader?) throws -> WorldRuntime {
    if let loader {
      let runtime = try loader(worldID)
      guard runtime.harness.world.hash == worldID else {
        throw cellFailure(
          "world.cell_world_mismatch",
          "the World loader returned a different World identity",
          details: ["expected_world": worldID, "actual_world": runtime.harness.world.hash]
        )
      }
      return runtime
    }
    return try loadAuthoritativeWorld(worldID)
  }

  private func loadAuthoritativeWorld(_ worldID: String) throws -> WorldRuntime {
    let document = try validateRegisteredWorld(worldID)
    return try WorldRuntime(
      document: document,
      configuration: configuration,
      inventory: inventory,
      productRoot: root,
      retainInventoryReferences: false
    )
  }

  private func synchronizeAndSave(_ runtime: WorldRuntime, worldURL: URL) throws {
    try inventory.synchronizeWorldReferences(
      worldID: runtime.harness.world.hash,
      credentialHandles: runtime.activeInventoryArtifactReferences.credentialHandles,
      packageHashes: runtime.activeInventoryArtifactReferences.packageHashes,
      persist: false
    )
    try inventory.save(garbageCollectCredentials: false)
    try WorldStore.save(
      runtime.document,
      to: worldURL,
      maximumBytes: configuration.runtime.maximumWorldBytes
    )
  }

  private func acquireProductLock() throws -> ProductStateLock {
    try ProductStateLock(root: root)
  }

  private func recoverProductState(whileHolding lock: ProductStateLock) throws {
    try ProductDataResetService.recoverPending(root: root, whileHolding: lock)
    try ProductStateTransaction.recoverPending(root: root)
  }

  private func restoreAfterFailure(
    transaction: ProductStateTransaction,
    priorInventory: InventoryDocument,
    originalError: Error,
    operation: String
  ) throws -> Never {
    var recoveryFailures: [String] = []
    do {
      try transaction.rollback()
    } catch {
      recoveryFailures.append("durable_documents: \(error)")
    }
    do {
      try inventory.restoreDocument(priorInventory, persist: false)
    } catch {
      recoveryFailures.append("inventory_memory: \(error)")
    }
    guard recoveryFailures.isEmpty else {
      throw cellFailure(
        "world.cell_recovery_failed",
        "\(operation) failed and product recovery also failed",
        details: [
          "original_error": String(describing: originalError),
          "recovery_error": recoveryFailures.joined(separator: " | "),
        ],
        suggestions: ["repair product recovery before retrying this operation"]
      )
    }
    throw originalError
  }

  private func validateWorldID(_ worldID: String) throws {
    guard InventoryIdentity.isValid(worldID) else {
      throw cellFailure(
        "world.id_invalid",
        "the World identity is invalid"
      )
    }
  }

  /// Resolves a World only through the product catalog and then verifies the
  /// exact document stored at the canonical product path.  A correctly shaped
  /// ID and a stray JSON file are not authority to mutate product state.
  private func validateRegisteredWorld(_ worldID: String) throws -> WorldDocument {
    try validateWorldID(worldID)
    let worldsDirectory = root.appendingPathComponent("worlds", isDirectory: true)
    let catalogURL = worldsDirectory.appendingPathComponent("index.json", isDirectory: false)
    let catalog = try WorldCatalogStore(
      url: catalogURL,
      maximumBytes: configuration.runtime.maximumWorldBytes
    )
    guard catalog.document.worlds.contains(where: { $0.id == worldID }) else {
      throw cellFailure(
        "world.cell_world_not_registered",
        "the selected World is not registered in the World catalog",
        details: ["world": worldID],
        suggestions: ["select an existing World from the World picker"]
      )
    }
    let url = try worldURL(worldID)
    guard FileManager.default.fileExists(atPath: url.path) else {
      throw cellFailure(
        "world.cell_world_missing",
        "the selected World is registered but its document is missing",
        details: ["world": worldID]
      )
    }
    let document = try WorldStore.load(
      from: url,
      maximumBytes: configuration.runtime.maximumWorldBytes
    )
    guard document.worldID == worldID else {
      throw cellFailure(
        "world.cell_world_mismatch",
        "the World document has a different World identity",
        details: ["expected_world": worldID, "actual_world": document.worldID]
      )
    }
    return document
  }

  private func worldURL(_ worldID: String) throws -> URL {
    try validateWorldID(worldID)
    return root.appendingPathComponent("worlds", isDirectory: true)
      .appendingPathComponent("\(worldID).json", isDirectory: false)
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

  private static func boundedDuration(_ value: TimeInterval) -> TimeInterval {
    guard value.isFinite else { return 60 }
    return min(max(value, 0), 3_600)
  }

  private func cellFailure(
    _ code: String,
    _ message: String,
    details: [String: String] = [:],
    suggestions: [String] = []
  ) -> MikroKhorosError {
    .runtime(code, message, details: details, suggestions: suggestions)
  }
}
