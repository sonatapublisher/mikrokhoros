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
import MikroKhorosApplication
import MikroKhorosDomain
import MikroKhorosTemplates

public struct WorldCreationResult: Codable, Equatable, Sendable {
  public let id: String
  public let name: String
  public let templateID: String?

  public init(id: String, name: String, templateID: String? = nil) {
    self.id = id
    self.name = name
    self.templateID = templateID
  }
}

public enum WorldCreationError: Error, Equatable, Sendable {
  case invalidName
}

/// The typed service mutation used by browser and future presentation hosts.
/// It follows the same lock, recovery, treasury, and product-transaction boundary
/// as `khoros world create` without invoking the CLI or editing persistence files
/// from a presentation adapter.
public final class WorldCreationService: @unchecked Sendable {
  public let layout: ProductLayout

  public init(layout: ProductLayout) {
    self.layout = layout
  }

  public func createBareWorld(name: String) throws -> WorldCreationResult {
    try createWorld(name: name, templateID: nil)
  }

  /// Convenience overload for clients that already use the typed modular
  /// request.  The request's `.empty` value is intentional; a caller must
  /// select `.builtIn(default-khoros)` to obtain the standard facilities.
  public func createWorld(_ request: WorldCreationRequest) throws -> WorldCreationResult {
    try createWorld(name: request.name, selection: request.template)
  }

  /// Creates one World with an explicit template selection. `nil` is the
  /// canonical Empty selection; browser clients send `default-khoros`
  /// explicitly instead of relying on a hidden backend default.
  public func createWorld(name: String, templateID: String?) throws -> WorldCreationResult {
    try createWorld(
      name: name, selection: templateID.map { .builtIn(id: TemplateID($0)) } ?? .empty)
  }

  /// Resolve every selection under the same recovered product lock. Preflight
  /// does not register a World. Materialization, references and registration
  /// share one commit decision for CLI and Web.
  public func createWorld(
    name: String,
    selection: WorldTemplateSelection
  ) throws -> WorldCreationResult {
    do {
      try WorldCatalogRecord.validateName(name)
    } catch {
      throw WorldCreationError.invalidName
    }
    if case .builtIn(let id) = selection {
      _ = try WorldTemplateCatalog.installedCLI().resolve(id.rawValue)
    }

    let lock = try ProductStateLock(root: layout.canonicalRoot)
    defer { withExtendedLifetime(lock) {} }
    try ProductDataResetService.recoverPending(
      root: layout.canonicalRoot,
      whileHolding: lock
    )
    try ProductStateTransaction.recoverPending(root: layout.canonicalRoot)
    try PersistentProductBootstrapService(layout: layout).bootstrap(whileHolding: lock)

    let configuration = try ConfigurationStore.load(from: layout.configurationURL)
    let agents = try AgentStore(
      url: layout.agentURL,
      maximumBytes: configuration.runtime.maximumAgentStoreBytes
    )
    let inventory = try InventoryStore(
      url: layout.inventoryURL,
      packageDirectory: layout.packagesDirectoryURL,
      limits: configuration.runtime,
      runtimeRegistry: .installedCLI()
    )
    let worlds = try WorldCatalogStore(
      url: layout.catalogURL,
      maximumBytes: configuration.runtime.maximumWorldBytes
    )
    let treasuryStore = try TreasuryAuthorityStore(
      url: layout.treasuryURL,
      maximumBytes: configuration.runtime.maximumWorldBytes
    )
    let treasuryAuthority: TreasuryAuthorityState
    do {
      treasuryAuthority = try treasuryStore.load()
    } catch {
      guard (error as? MikroKhorosError)?.issue.code == "treasury.authority_not_found" else {
        throw error
      }
      treasuryAuthority = try treasuryStore.bootstrap(
        confirmNoExistingEconomy: agents.allAgents().isEmpty && worlds.document.worlds.isEmpty
      )
    }

    let document = WorldDocument(worldName: name)
    let worldURL = try layout.worldURL(for: document.worldID)
    let runtime = try WorldRuntime(
      document: document,
      configuration: configuration,
      inventory: inventory,
      treasuryAuthority: treasuryAuthority,
      productRoot: layout.canonicalRoot
    )

    let templateID: String?
    let materialize: () throws -> Void
    switch selection {
    case .empty:
      templateID = nil
      materialize = {}
    case .builtIn(let id):
      templateID = id.rawValue
      let service = WorldTemplateService()
      let plan = try service.preflight(
        templateID: id.rawValue, inventory: inventory, runtime: runtime)
      materialize = { _ = try service.apply(plan, inventory: inventory, runtime: runtime) }
    case .user(let id, _, _):
      templateID = id.rawValue
      let plan = try userTemplatePlan(selection, runtime: runtime, inventory: inventory)
      materialize = { try self.applyUserTemplate(plan, runtime: runtime, inventory: inventory) }
    }

    return try ProductApplicationTransactionCoordinator(layout: layout).runLoaded(
      .crossStoreWorld(
        worldID: document.worldID, includesCatalog: true, includesAgents: false,
        includesInventory: true
      ), whileHolding: lock, inventory: inventory, worlds: worlds
    ) {
      try materialize()
      try ProductWorldWriter.save(runtime, to: worldURL)
      let record = try worlds.register(document: runtime.document, makeCurrent: true)
      try worlds.save()
      return WorldCreationResult(id: record.id, name: record.name, templateID: templateID)
    }
  }

  private func userTemplatePlan(
    _ selection: WorldTemplateSelection,
    runtime: WorldRuntime,
    inventory: InventoryStore
  ) throws -> WorldTemplateApplyPlan {
    let userStore = try UserWorldTemplateStore(
      url: layout.templateStoreURL,
      maximumBytes: UserWorldTemplateStore.defaultMaximumBytes,
      loadIfPresent: true
    )
    let templateCatalog = try MikroKhorosTemplates.WorldTemplateCatalog(
      builtIns: [.defaultKhoros],
      userStore: userStore
    )
    guard case .user(let template) = try templateCatalog.resolve(selection) else {
      throw WorldTemplateError.invalid("Create World requires a user template selection")
    }

    let operationID = OperationID("world-create-\(runtime.document.worldID)")
    let templateProductService = PersistentWorldTemplateProductService(
      layout: layout,
      acquisitionTimeout: ProductReadContext.webReadLockTimeout,
      retryInterval: ProductReadContext.webReadLockRetryInterval
    )
    let plan = try templateProductService.preflightApply(
      template: template,
      runtime: runtime,
      inventory: inventory,
      operationID: operationID,
      autoAdapt: false
    )
    guard plan.collisions.isEmpty else {
      throw WorldTemplateError.placementConflict
    }
    return plan
  }

  /// Applies a modular user-template plan to the legacy runtime without
  /// manufacturing a legacy built-in template application.  Each planned
  /// node is still materialized through `WorldRuntime.deployInventoryObject`,
  /// which emits the normal immutable deployment evidence and therefore keeps
  /// reload/replay authoritative.  Definition-owned children are already
  /// created by their root deployment; independent nested sources are placed
  /// into their mapped parent container in topological order.
  private func applyUserTemplate(
    _ plan: WorldTemplateApplyPlan,
    runtime: WorldRuntime,
    inventory: InventoryStore
  ) throws {
    guard plan.worldID.rawValue == runtime.harness.world.hash else {
      throw WorldTemplateError.stalePlan
    }
    guard plan.collisions.isEmpty else {
      throw WorldTemplateError.placementConflict
    }

    let plannedSources = Dictionary(
      uniqueKeysWithValues: plan.sources.map { ($0.source.id.rawValue, $0) }
    )
    let nodes = plan.nodes.map(\.node)
    let nodesByID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
    var concreteByNode: [TemplateNodeID: String] = [:]
    var resolvedSourceByTemplateSource: [InventorySourceID: String] = [:]
    var materializationCountByTemplateSource: [InventorySourceID: Int] = [:]

    func rootID(for node: UserWorldTemplateNode) throws -> TemplateNodeID {
      var current = node
      var visited = Set<TemplateNodeID>()
      while let parentID = current.parentID {
        guard visited.insert(current.id).inserted, let parent = nodesByID[parentID] else {
          throw WorldTemplateError.invalid("template node parent graph is invalid")
        }
        current = parent
      }
      return current.id
    }

    func depth(of node: UserWorldTemplateNode) throws -> Int {
      var current = node
      var depth = 0
      var visited = Set<TemplateNodeID>()
      while let parentID = current.parentID {
        guard visited.insert(current.id).inserted, let parent = nodesByID[parentID] else {
          throw WorldTemplateError.invalid("template node parent graph is invalid")
        }
        current = parent
        depth += 1
      }
      return depth
    }

    let orderedNodes = plan.nodes.sorted {
      let leftDepth = (try? depth(of: $0.node)) ?? Int.max
      let rightDepth = (try? depth(of: $1.node)) ?? Int.max
      if leftDepth != rightDepth { return leftDepth < rightDepth }
      return $0.node.id.rawValue < $1.node.id.rawValue
    }

    for plannedNode in orderedNodes where plannedNode.requiresPlacement {
      let node = plannedNode.node
      let root = try rootID(for: node)
      let parent = node.parentID.flatMap { nodesByID[$0] }
      let isDefinitionOwnedChild =
        node.definitionNode.rawValue != "root"
        && parent?.sourceID == node.sourceID
        && parent?.definition == node.definition

      if isDefinitionOwnedChild {
        // A legacy deployment materializes all declared owned nodes in one
        // atomic snapshot. Resolve this template node to that exact child;
        // independently materializing it would create a duplicate subtree.
        guard let rootObjectID = concreteByNode[root],
          let rootObject = runtime.harness.findObject(rootObjectID),
          let source = resolvedSourceByTemplateSource[node.sourceID],
          let child = findOwnedObject(
            definitionNode: node.definitionNode.rawValue,
            sourceID: source,
            under: rootObject,
            runtime: runtime
          )
        else {
          throw WorldTemplateError.objectUnmaterializable(ObjectID(node.id.rawValue))
        }
        concreteByNode[node.id] = child.hash
        continue
      }

      guard let plannedSource = plannedSources[node.sourceID.rawValue] else {
        throw WorldTemplateError.sourceUnavailable(node.sourceID.rawValue)
      }
      let priorCount = materializationCountByTemplateSource[node.sourceID, default: 0]
      let sourceID: String
      if priorCount == 0 {
        sourceID = try resolveUserTemplateSource(
          plannedSource,
          worldID: plan.worldID.rawValue,
          inventory: inventory
        )
        resolvedSourceByTemplateSource[node.sourceID] = sourceID
      } else {
        sourceID = try duplicateUserTemplateSource(
          plannedSource,
          fallbackSourceID: resolvedSourceByTemplateSource[node.sourceID],
          worldID: plan.worldID.rawValue,
          inventory: inventory
        )
      }
      materializationCountByTemplateSource[node.sourceID] = priorCount + 1

      let destinationQuery: String
      if let parent {
        guard let parentObjectID = concreteByNode[parent.id] else {
          throw WorldTemplateError.objectUnmaterializable(ObjectID(node.id.rawValue))
        }
        destinationQuery = parentObjectID
      } else {
        guard
          plannedNode.actualSpaceID.rawValue == "world-space"
            || plannedNode.actualSpaceID.rawValue == "world"
        else {
          throw WorldTemplateError.objectUnmaterializable(ObjectID(node.id.rawValue))
        }
        destinationQuery = "world"
      }

      let deployment = try runtime.deployInventoryObject(
        sourceID,
        to: destinationQuery,
        at: MikroKhoros.Coordinate(
          x: plannedNode.actualCoordinate.x,
          y: plannedNode.actualCoordinate.y
        ),
        autoAdapt: false,
        persistInventorySource: false
      )
      concreteByNode[node.id] = deployment.snapshot.objectID

      // Make the generated owned graph addressable by template node IDs. The
      // next iteration can therefore place an independent source inside a
      // captured container without confusing source IDs with object IDs.
      let sameRootNodes = nodes.filter {
        guard let candidateRoot = try? rootID(for: $0) else { return false }
        return candidateRoot == root
          && $0.sourceID == node.sourceID
          && $0.definition == node.definition
      }
      for candidate in sameRootNodes where candidate.definitionNode.rawValue != "root" {
        if let owned = deployment.snapshot.ownedObjects.first(where: {
          $0.localID == candidate.definitionNode.rawValue
        }) {
          concreteByNode[candidate.id] = owned.objectID
        }
      }
    }
  }

  private func resolveUserTemplateSource(
    _ planned: WorldTemplatePlannedSource,
    worldID: String,
    inventory: InventoryStore
  ) throws -> String {
    let source = try inventory.resolve(planned.source.id.rawValue, includeDeleted: true)
    guard !source.deleted else {
      throw WorldTemplateError.sourceUnavailable(source.id)
    }
    switch planned.action {
    case .reuseGeneral:
      guard source.origin == .general, source.worldBinding == nil else {
        throw WorldTemplateError.sourceUnavailable(source.id)
      }
      let forks = try inventory.forks(of: source.id, in: worldID, includeDeleted: true)
      let active = forks.filter { !$0.deleted }
      guard active.count <= 1 else {
        throw WorldTemplateError.sourceUnavailable(
          "source \(source.id) has multiple active World duplicates"
        )
      }
      if let existing = active.first { return existing.id }
      return try inventory.fork(id: source.id, worldID: worldID, persist: false).id
    case .reuseWorld(let selectedWorldID):
      guard selectedWorldID.rawValue == worldID,
        source.worldBinding?.worldID == worldID,
        !source.deleted
      else { throw WorldTemplateError.sourceUnavailable(source.id) }
      return source.id
    case .duplicateIntoWorld(let selectedWorldID):
      guard selectedWorldID.rawValue == worldID,
        let provenance = source.forkProvenance
      else { throw WorldTemplateError.sourceUnavailable(source.id) }
      let parent = try inventory.resolve(
        provenance.parentInventoryObjectID,
        includeDeleted: false
      )
      guard parent.origin == .general, parent.worldBinding == nil else {
        throw WorldTemplateError.sourceUnavailable(source.id)
      }
      let forks = try inventory.forks(of: parent.id, in: worldID, includeDeleted: true)
      let active = forks.filter { !$0.deleted }
      guard active.count <= 1 else {
        throw WorldTemplateError.sourceUnavailable(
          "source \(parent.id) has multiple active World duplicates"
        )
      }
      if let existing = active.first { return existing.id }
      return try inventory.fork(id: parent.id, worldID: worldID, persist: false).id
    case .generalizeWorld, .materializeGeneral:
      throw WorldTemplateError.sourceUnavailable(source.id)
    }
  }

  private func duplicateUserTemplateSource(
    _ planned: WorldTemplatePlannedSource,
    fallbackSourceID: String?,
    worldID: String,
    inventory: InventoryStore
  ) throws -> String {
    let sourceID = fallbackSourceID ?? planned.source.id.rawValue
    let source = try inventory.resolve(sourceID, includeDeleted: false)
    let parentID: String
    if let provenance = source.forkProvenance {
      parentID = provenance.parentInventoryObjectID
    } else {
      guard source.origin == .general, source.worldBinding == nil else {
        throw WorldTemplateError.sourceUnavailable(source.id)
      }
      parentID = source.id
    }
    let parent = try inventory.resolve(parentID, includeDeleted: false)
    guard parent.origin == .general, parent.worldBinding == nil else {
      throw WorldTemplateError.sourceUnavailable(source.id)
    }
    return try inventory.fork(id: parent.id, worldID: worldID, persist: false).id
  }

  private func findOwnedObject(
    definitionNode: String,
    sourceID: String,
    under root: MikroObject,
    runtime: WorldRuntime
  ) -> MikroObject? {
    let candidates = root.walkContents()
    return candidates.first {
      $0.lineage?.inventoryObjectID == sourceID
        && $0.lineage?.definitionNodeKey == definitionNode
        && runtime.harness.findObject($0.hash) === $0
    }
  }
}
