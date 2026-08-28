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

import MikroKhorosArtifacts
import MikroKhorosDomain
import MikroKhorosInventory
import MikroKhorosObjectSDK
import MikroKhorosTemplates
import MikroKhorosWorld

// MARK: - Application transaction boundary

/// The only layer allowed to coordinate Inventory and World mutations.
public protocol ProductTransactionBoundary: Sendable {
  func run<T: Sendable>(_ operation: @Sendable () throws -> T) throws -> T
}

public struct ImmediateProductTransaction: ProductTransactionBoundary {
  public init() {}

  public func run<T: Sendable>(_ operation: @Sendable () throws -> T) throws -> T {
    try operation()
  }
}

/// The durable, file-scoped transaction seam for legacy composition bridges.
///
/// The modular Application layer owns this contract, while the persistence
/// implementation remains injected by the composition root.  A caller must
/// provide the complete set of product files and affected World identities
/// before the operation starts; it cannot add a target after the transaction
/// has begun.  `restoreInMemory` is part of the contract because legacy
/// repositories are reference types whose in-memory graph must agree with the
/// restored files after a failed operation.
public struct ProductTransactionScope: Equatable, Sendable {
  public let rootPath: String
  public let targetPaths: [String]
  public let affectedWorldIDs: Set<String>

  public init(
    rootPath: String,
    targetPaths: [String],
    affectedWorldIDs: Set<String> = []
  ) {
    self.rootPath = rootPath
    var seenPaths: Set<String> = []
    self.targetPaths = targetPaths.compactMap { path in
      seenPaths.insert(path).inserted ? path : nil
    }
    self.affectedWorldIDs = affectedWorldIDs
  }
}

/// Application-owned boundary for a mutation that spans legacy product
/// repositories.  This is intentionally separate from the small
/// `ProductTransactionBoundary` used by pure modular use cases: legacy
/// Inventory/World services need an explicit file scope and an in-memory
/// restore hook, but must not know which persistence transaction implements
/// it.
public protocol ProductMutationTransactionBoundary: Sendable {
  func run<T: Sendable>(
    scope: ProductTransactionScope,
    operation: @escaping @Sendable () throws -> T,
    restoreInMemory: @escaping @Sendable () throws -> Void
  ) throws -> T
}

extension ProductMutationTransactionBoundary {
  public func run<T: Sendable>(
    scope: ProductTransactionScope,
    operation: @escaping @Sendable () throws -> T
  ) throws -> T {
    try run(scope: scope, operation: operation, restoreInMemory: {})
  }
}

// MARK: - Template creation/application seams

/// Supplies the complete, sanitized read model of one selected World to the
/// template creation use case.  The repository owns how a live World is
/// converted into this snapshot; the Application layer never reaches into a
/// legacy persistence/runtime type to discover it.
public protocol WorldTemplateSnapshotRepository: Sendable {
  func snapshot(for worldID: WorldID) throws -> WorldTemplateWorldSnapshot
}

/// The write side of the user-template store.  The protocol intentionally has
/// no `persist` escape hatch: a caller can only publish an immutable template
/// through the repository operation that belongs to the surrounding product
/// transaction.
public protocol UserWorldTemplateRepository: Sendable {
  func create(_ definition: UserWorldTemplateDefinition) throws -> UserWorldTemplateRecord
}

/// The concrete template store already provides the required immutable create
/// operation.  Keeping this conformance here lets Web, CLI, and other hosts
/// inject the same store without making the Application layer depend on a
/// file/layout implementation.
extension UserWorldTemplateStore: UserWorldTemplateRepository {
  public func create(_ definition: UserWorldTemplateDefinition) throws -> UserWorldTemplateRecord {
    try create(definition, persist: true)
  }
}

/// Small closure adapters keep the use cases convenient for a host that has a
/// richer repository type while preserving the typed protocol at the boundary.
public struct ClosureWorldTemplateSnapshotRepository: WorldTemplateSnapshotRepository {
  private let loadSnapshot: @Sendable (WorldID) throws -> WorldTemplateWorldSnapshot

  public init(
    _ loadSnapshot: @escaping @Sendable (WorldID) throws -> WorldTemplateWorldSnapshot
  ) {
    self.loadSnapshot = loadSnapshot
  }

  public func snapshot(for worldID: WorldID) throws -> WorldTemplateWorldSnapshot {
    try loadSnapshot(worldID)
  }
}

public struct ClosureUserWorldTemplateRepository: UserWorldTemplateRepository {
  private let writeTemplate:
    @Sendable (UserWorldTemplateDefinition) throws
      -> UserWorldTemplateRecord

  public init(
    _ writeTemplate:
      @escaping @Sendable (UserWorldTemplateDefinition) throws
      -> UserWorldTemplateRecord
  ) {
    self.writeTemplate = writeTemplate
  }

  public func create(_ definition: UserWorldTemplateDefinition) throws -> UserWorldTemplateRecord {
    try writeTemplate(definition)
  }
}

public struct CreateUserWorldTemplateRequest: Codable, Equatable, Sendable {
  public let worldID: WorldID
  public let templateID: TemplateID
  public let version: SemanticVersion
  public let displayName: String
  public let summary: String

  public init(
    worldID: WorldID,
    templateID: TemplateID,
    version: SemanticVersion = SemanticVersion(major: 1, minor: 0, patch: 0),
    displayName: String,
    summary: String = ""
  ) {
    self.worldID = worldID
    self.templateID = templateID
    self.version = version
    self.displayName = displayName
    self.summary = summary
  }
}

public struct UserWorldTemplateCreationPreview: Codable, Equatable, Sendable {
  public let request: CreateUserWorldTemplateRequest
  public let worldFingerprint: String
  public let capture: WorldTemplateCapturePreview

  public init(
    request: CreateUserWorldTemplateRequest,
    worldFingerprint: String,
    capture: WorldTemplateCapturePreview
  ) {
    self.request = request
    self.worldFingerprint = worldFingerprint
    self.capture = capture
  }
}

public struct UserWorldTemplateCreationPlan: Codable, Equatable, Sendable {
  public let request: CreateUserWorldTemplateRequest
  public let capture: WorldTemplateCapturePlan
  public let worldFingerprint: String

  public init(
    request: CreateUserWorldTemplateRequest,
    capture: WorldTemplateCapturePlan,
    worldFingerprint: String
  ) {
    self.request = request
    self.capture = capture
    self.worldFingerprint = worldFingerprint
  }
}

public struct UserWorldTemplateCreationResult: Codable, Equatable, Sendable {
  public let record: UserWorldTemplateRecord
  public let preview: UserWorldTemplateCreationPreview

  public init(
    record: UserWorldTemplateRecord,
    preview: UserWorldTemplateCreationPreview
  ) {
    self.record = record
    self.preview = preview
  }
}

/// Application use case for Templates > Create new template.  It performs the
/// same deterministic sequence for every host: load the selected World,
/// produce the sanitizer preview, refuse unmaterializable graphs, then publish
/// one immutable user-template version inside the injected product transaction.
public struct UserWorldTemplateCreationService: Sendable {
  public let templates: WorldTemplateService
  public let transaction: any ProductTransactionBoundary

  public init(
    templates: WorldTemplateService = WorldTemplateService(),
    transaction: any ProductTransactionBoundary = ImmediateProductTransaction()
  ) {
    self.templates = templates
    self.transaction = transaction
  }

  public func preview(
    _ request: CreateUserWorldTemplateRequest,
    from repository: any WorldTemplateSnapshotRepository
  ) throws -> UserWorldTemplateCreationPreview {
    let world = try repository.snapshot(for: request.worldID)
    let capture = try templates.previewCapture(from: world)
    return UserWorldTemplateCreationPreview(
      request: request,
      worldFingerprint: world.fingerprint,
      capture: capture
    )
  }

  public func plan(
    _ request: CreateUserWorldTemplateRequest,
    from repository: any WorldTemplateSnapshotRepository
  ) throws -> UserWorldTemplateCreationPlan {
    try validateTemplateID(request.templateID)
    let world = try repository.snapshot(for: request.worldID)
    let capture = try templates.planCreate(
      from: world,
      id: request.templateID,
      version: request.version,
      displayName: request.displayName,
      summary: request.summary
    )
    return UserWorldTemplateCreationPlan(
      request: request,
      capture: capture,
      worldFingerprint: world.fingerprint
    )
  }

  @discardableResult
  public func create(
    _ request: CreateUserWorldTemplateRequest,
    from snapshotRepository: any WorldTemplateSnapshotRepository,
    in templateRepository: any UserWorldTemplateRepository
  ) throws -> UserWorldTemplateCreationResult {
    // Capture and publication share one seam.  A durable host can therefore
    // back up the template document before the snapshot is read and restore it
    // if either sanitization or the immutable write fails.
    try transaction.run {
      let plan = try self.plan(request, from: snapshotRepository)
      let record = try templateRepository.create(plan.capture.definition)
      let preview = UserWorldTemplateCreationPreview(
        request: request,
        worldFingerprint: plan.worldFingerprint,
        capture: plan.capture.preview
      )
      return UserWorldTemplateCreationResult(record: record, preview: preview)
    }
  }

  private func validateTemplateID(_ id: TemplateID) throws {
    guard id != TemplateID("empty"),
      !templates.catalog.builtIns.contains(where: { $0.id == id })
    else {
      throw WorldTemplateError.invalid("user template identifier is reserved")
    }
  }
}

public typealias CreateTemplateRequest = CreateUserWorldTemplateRequest
public typealias WorldTemplateCreationRequest = CreateUserWorldTemplateRequest
public typealias WorldTemplateCreationPlan = UserWorldTemplateCreationPlan
public typealias WorldTemplateCreationPreview = UserWorldTemplateCreationPreview
public typealias WorldTemplateCreationResult = UserWorldTemplateCreationResult
public typealias WorldTemplateCreationService = UserWorldTemplateCreationService
public typealias UserTemplateCreationService = UserWorldTemplateCreationService
public typealias WorldTemplateSnapshotProvider = WorldTemplateSnapshotRepository

/// Resolves a request's explicit template selection.  In particular, `.empty`
/// is a real selection rather than an implicit built-in fallback.  A Web host
/// that wants default-khoros must send `.builtIn(default-khoros)` explicitly;
/// omitted/noninteractive requests remain empty as required by the contract.
public protocol WorldTemplateSelectionResolver: Sendable {
  func resolve(_ selection: WorldTemplateSelection) throws -> WorldTemplateResolvedSelection
}

extension WorldTemplateCatalog: WorldTemplateSelectionResolver {}

public struct WorldCreationExecutionRequest: Equatable, Sendable {
  public let request: WorldCreationRequest
  public let operationID: OperationID
  public let selection: WorldTemplateResolvedSelection

  public init(
    request: WorldCreationRequest,
    operationID: OperationID,
    selection: WorldTemplateResolvedSelection
  ) {
    self.request = request
    self.operationID = operationID
    self.selection = selection
  }
}

public struct WorldCreationExecutionResult: Codable, Equatable, Sendable {
  public let worldID: WorldID
  public let name: String
  public let appliedTemplate: WorldTemplateApplicationResult?

  public init(
    worldID: WorldID,
    name: String,
    appliedTemplate: WorldTemplateApplicationResult? = nil
  ) {
    self.worldID = worldID
    self.name = name
    self.appliedTemplate = appliedTemplate
  }
}

/// The host executor owns actual World/Inventory repositories and invokes the
/// existing `WorldTemplateApplicationBoundary` for a user template.  Keeping
/// this as one operation means an empty world, built-in template, and user
/// template all cross the same transaction boundary.
public protocol WorldCreationExecutor: Sendable {
  func execute(_ request: WorldCreationExecutionRequest) throws -> WorldCreationExecutionResult
}

public struct ClosureWorldCreationExecutor: WorldCreationExecutor {
  private let executeRequest:
    @Sendable (WorldCreationExecutionRequest) throws
      -> WorldCreationExecutionResult

  public init(
    _ executeRequest:
      @escaping @Sendable (WorldCreationExecutionRequest) throws
      -> WorldCreationExecutionResult
  ) {
    self.executeRequest = executeRequest
  }

  public func execute(
    _ request: WorldCreationExecutionRequest
  ) throws -> WorldCreationExecutionResult {
    try executeRequest(request)
  }
}

public struct WorldCreationApplicationResult: Codable, Equatable, Sendable {
  public let worldID: WorldID
  public let name: String
  public let selection: WorldTemplateSelection
  public let appliedTemplate: WorldTemplateApplicationResult?

  public init(
    worldID: WorldID,
    name: String,
    selection: WorldTemplateSelection,
    appliedTemplate: WorldTemplateApplicationResult? = nil
  ) {
    self.worldID = worldID
    self.name = name
    self.selection = selection
    self.appliedTemplate = appliedTemplate
  }
}

/// Application use case for Create World.  The service resolves the explicit
/// selection and invokes one injected executor under one injected transaction;
/// repositories/executors remain host concerns and can be shared by CLI and
/// Web without duplicating world/template semantics.
public struct WorldCreationApplicationService: Sendable {
  public let resolver: any WorldTemplateSelectionResolver
  public let executor: any WorldCreationExecutor
  public let transaction: any ProductTransactionBoundary

  public init(
    resolver: any WorldTemplateSelectionResolver = WorldTemplateCatalog.standard,
    executor: any WorldCreationExecutor,
    transaction: any ProductTransactionBoundary = ImmediateProductTransaction()
  ) {
    self.resolver = resolver
    self.executor = executor
    self.transaction = transaction
  }

  public func prepare(
    _ request: WorldCreationRequest,
    operationID: OperationID = OperationID("world.create")
  ) throws -> WorldCreationExecutionRequest {
    guard Self.validOperationID(operationID) else {
      throw ApplicationError.invalidOperationID
    }
    let selection = try resolver.resolve(request.template)
    return WorldCreationExecutionRequest(
      request: request,
      operationID: operationID,
      selection: selection
    )
  }

  @discardableResult
  public func create(
    _ request: WorldCreationRequest,
    operationID: OperationID = OperationID("world.create")
  ) throws -> WorldCreationApplicationResult {
    let execution = try prepare(request, operationID: operationID)
    let result = try transaction.run {
      try self.executor.execute(execution)
    }
    return WorldCreationApplicationResult(
      worldID: result.worldID,
      name: result.name,
      selection: request.template,
      appliedTemplate: result.appliedTemplate
    )
  }

  private static func validOperationID(_ operationID: OperationID) -> Bool {
    let value = operationID.rawValue
    return !value.isEmpty && value.count <= 128
      && !value.contains(where: { $0 == "\n" || $0 == "\r" })
  }
}

public typealias CreateWorldApplicationService = WorldCreationApplicationService
public typealias CreateWorldResult = WorldCreationApplicationResult

public struct ProductBootstrapResult: Equatable, Codable, Sendable {
  public let seededSourceIDs: [InventorySourceID]

  public init(seededSourceIDs: [InventorySourceID]) {
    self.seededSourceIDs = seededSourceIDs.sorted { $0.rawValue < $1.rawValue }
  }
}

public struct ProductBootstrapService: Sendable {
  public let catalog: BuiltinObjectCatalog

  public init(catalog: BuiltinObjectCatalog = .standard) {
    self.catalog = catalog
  }

  public func bootstrap(in inventory: inout InventoryStore) -> ProductBootstrapResult {
    let descriptors = catalog.publicSources.map {
      InventorySourceDescriptor(id: $0.sourceID, definition: $0.definition.reference)
    }
    let before = Set(inventory.generalSources(includeDeleted: true).map(\.id))
    inventory.seed(descriptors)
    let seeded = inventory.generalSources().map(\.id).filter { !before.contains($0) }
    return ProductBootstrapResult(seededSourceIDs: seeded)
  }
}

public struct InstallObjectRequest: Equatable, Codable, Sendable {
  public let worldID: WorldID
  public let sourceID: InventorySourceID
  public let operationID: OperationID
  public let objectID: ObjectID
  public let location: ObjectLocation
  public let reason: MaterializationReason

  public init(
    worldID: WorldID,
    sourceID: InventorySourceID,
    operationID: OperationID,
    objectID: ObjectID,
    location: ObjectLocation,
    reason: MaterializationReason = .humanInstall
  ) {
    self.worldID = worldID
    self.sourceID = sourceID
    self.operationID = operationID
    self.objectID = objectID
    self.location = location
    self.reason = reason
  }
}

/// A request to materialize one definition graph.  The root object ID is the
/// stable identity supplied by the application use case; owned-node IDs and
/// local container spaces are derived from it, so retrying the same operation
/// cannot silently create a second graph.
public struct MaterializeObjectGraphRequest: Equatable, Codable, Sendable {
  public let worldID: WorldID
  public let sourceID: InventorySourceID
  public let operationID: OperationID
  public let rootObjectID: ObjectID
  public let rootLocation: ObjectLocation
  public let reason: MaterializationReason

  public init(
    worldID: WorldID,
    sourceID: InventorySourceID,
    operationID: OperationID,
    rootObjectID: ObjectID,
    rootLocation: ObjectLocation,
    reason: MaterializationReason = .humanInstall
  ) {
    self.worldID = worldID
    self.sourceID = sourceID
    self.operationID = operationID
    self.rootObjectID = rootObjectID
    self.rootLocation = rootLocation
    self.reason = reason
  }
}

/// The complete result of one graph materialization.  `instances` is
/// topologically ordered (root first, then owned descendants) and contains
/// every exact concrete object created by the operation.
public struct ObjectGraphMaterializationResult: Equatable, Codable, Sendable {
  public let root: ObjectInstance
  public let instances: [ObjectInstance]
  public let operationID: OperationID

  public init(
    root: ObjectInstance,
    instances: [ObjectInstance],
    operationID: OperationID
  ) {
    self.root = root
    self.instances = instances
    self.operationID = operationID
  }

  public var ownedInstances: [ObjectInstance] {
    instances.filter { $0.id != root.id }
  }
}

public struct ObjectInstallationService: Sendable {
  public let artifactResolver: any ObjectDefinitionArtifactResolver

  public init(
    artifactResolver: any ObjectDefinitionArtifactResolver = BuiltinObjectCatalog.standard
  ) {
    self.artifactResolver = artifactResolver
  }

  public init(catalog: BuiltinObjectCatalog) {
    self.artifactResolver = catalog
  }

  public func install(
    _ request: InstallObjectRequest,
    inventory: InventoryStore,
    world: inout WorldAggregate
  ) throws -> ObjectInstance {
    try materializeGraph(
      MaterializeObjectGraphRequest(
        worldID: request.worldID,
        sourceID: request.sourceID,
        operationID: request.operationID,
        rootObjectID: request.objectID,
        rootLocation: request.location,
        reason: request.reason
      ),
      inventory: inventory,
      world: &world
    ).root
  }

  /// Materializes the verified definition's root and every owned node as one
  /// atomic value mutation.  A definition node is never constructed as a
  /// source-less object: each instance carries the same source, definition,
  /// operation, and reason while retaining its own stable node key.
  public func materializeGraph(
    _ request: MaterializeObjectGraphRequest,
    inventory: InventoryStore,
    world: inout WorldAggregate
  ) throws -> ObjectGraphMaterializationResult {
    guard request.worldID == world.id else { throw WorldError.wrongWorld }
    let source = try inventory.snapshot(of: request.sourceID)
    let artifact = try artifactResolver.verifiedArtifact(for: source.definition)
    guard artifact.reference == source.definition else {
      throw ApplicationError.definitionArtifactMismatch
    }
    guard artifact.definition.rootNode.key == ObjectDefinitionNodeKey("root") else {
      throw ApplicationError.definitionRootMissing(source.definition)
    }

    let plans = try Self.graphPlans(for: artifact.definition)
    let expected = try Self.placementPlans(
      plans: plans,
      rootObjectID: request.rootObjectID,
      rootLocation: request.rootLocation
    )

    // The operation is idempotent once its complete graph exists.  We check
    // lineage identity rather than current location/state because a later
    // ordinary relocation or Using mutation must not make a safe retry clone
    // the graph.
    let expectedIDs = expected.map(\.objectID)
    let existing = expectedIDs.compactMap { world.graph.instance($0) }
    if !existing.isEmpty {
      guard existing.count == expected.count else {
        throw ApplicationError.materializationConflict(
          "materialization graph is only partially present"
        )
      }
      try Self.validateIdempotentGraph(
        existing: existing,
        expected: expected,
        source: source,
        operationID: request.operationID,
        definition: artifact.definition,
        reason: request.reason
      )
      let ordered = expected.map { placement in
        existing.first { $0.id == placement.objectID }!
      }
      return ObjectGraphMaterializationResult(
        root: ordered[0],
        instances: ordered,
        operationID: request.operationID
      )
    }

    guard
      !world.events.contains(where: { record in
        record.operationID == request.operationID
          && Self.isMaterializationEvent(record.event)
      })
    else {
      throw ApplicationError.materializationConflict(
        "materialization operation was already recorded without its graph"
      )
    }

    try Self.validateFreshPlacement(
      expected: expected,
      world: world,
      definition: artifact.definition,
      reason: request.reason
    )

    // WorldAggregate is a value type.  The staged copy is the transaction:
    // every local space, root, and child is appended to it, and the caller's
    // world is replaced only after the complete graph succeeds.
    var stagedWorld = world
    var materialized: [ObjectInstance] = []
    for placement in expected {
      let materialization = ObjectMaterializationRequest(
        operationID: request.operationID,
        worldID: request.worldID,
        sourceID: source.id,
        sourceRevision: source.revision,
        definition: source.definition,
        reason: request.reason,
        rootNode: placement.node.key,
        materializationPolicy: placement.isRoot
          ? artifact.definition.materializationPolicy
          : .ordinary
      )
      let instance = try stagedWorld.materialize(
        request: materialization,
        objectID: placement.objectID,
        location: placement.location,
        state: ObjectState(values: source.configuration),
        lock: nil
      )
      materialized.append(instance)
      if placement.requiresLocalSpace {
        try stagedWorld.addContainerSpace(
          placement.localSpaceID,
          owner: placement.objectID,
          operationID: request.operationID
        )
      }
    }
    world = stagedWorld
    return ObjectGraphMaterializationResult(
      root: materialized[0],
      instances: materialized,
      operationID: request.operationID
    )
  }

  private struct GraphNodePlan: Sendable {
    let node: ObjectDefinitionNode
    let parentKey: ObjectDefinitionNodeKey?
  }

  private struct PlacementPlan: Sendable {
    let node: ObjectDefinitionNode
    let parentKey: ObjectDefinitionNodeKey?
    let objectID: ObjectID
    let location: ObjectLocation
    let localSpaceID: SpaceID
    let requiresLocalSpace: Bool

    var isRoot: Bool { parentKey == nil }
  }

  private static func graphPlans(
    for definition: ObjectDefinition
  ) throws -> [GraphNodePlan] {
    let root = definition.rootNode
    let owned = definition.ownedNodes
    let nodes = [root] + owned
    let keys = nodes.map(\.key)
    guard keys.allSatisfy({ !$0.rawValue.isEmpty }), Set(keys).count == keys.count else {
      throw ApplicationError.invalidDefinitionGraph("node keys must be unique and non-empty")
    }
    let byKey = Dictionary(uniqueKeysWithValues: nodes.map { ($0.key, $0) })
    var parents: [ObjectDefinitionNodeKey: ObjectDefinitionNodeKey] = [:]

    for parent in nodes {
      let children = parent.ownedChildren.sorted { $0.rawValue < $1.rawValue }
      guard Set(children).count == children.count else {
        throw ApplicationError.invalidDefinitionGraph(
          "node \(parent.key.rawValue) lists a child more than once"
        )
      }
      for childKey in children {
        guard childKey != root.key, byKey[childKey] != nil else {
          throw ApplicationError.invalidDefinitionGraph(
            "node \(parent.key.rawValue) references an unknown or root child"
          )
        }
        guard parents[childKey] == nil else {
          throw ApplicationError.invalidDefinitionGraph(
            "node \(childKey.rawValue) has more than one owner"
          )
        }
        parents[childKey] = parent.key
      }
    }

    guard Set(parents.keys) == Set(owned.map(\.key)) else {
      throw ApplicationError.invalidDefinitionGraph(
        "every owned node must be reachable from the root"
      )
    }

    var marks: [ObjectDefinitionNodeKey: Int] = [:]
    var result: [GraphNodePlan] = []
    func visit(_ key: ObjectDefinitionNodeKey) throws {
      switch marks[key, default: 0] {
      case 1:
        throw ApplicationError.invalidDefinitionGraph("owned-node graph contains a cycle")
      case 2:
        return
      default:
        break
      }
      marks[key] = 1
      guard let node = byKey[key] else {
        throw ApplicationError.invalidDefinitionGraph("owned node is missing")
      }
      result.append(GraphNodePlan(node: node, parentKey: parents[key]))
      for child in node.ownedChildren.sorted(by: { $0.rawValue < $1.rawValue }) {
        try visit(child)
      }
      marks[key] = 2
    }
    try visit(root.key)
    guard result.count == nodes.count else {
      throw ApplicationError.invalidDefinitionGraph(
        "owned-node graph contains an unreachable node"
      )
    }
    return result
  }

  private static func placementPlans(
    plans: [GraphNodePlan],
    rootObjectID: ObjectID,
    rootLocation: ObjectLocation
  ) throws -> [PlacementPlan] {
    guard !rootObjectID.rawValue.isEmpty else {
      throw ApplicationError.materializationConflict("root object ID is empty")
    }
    let nodeByKey = Dictionary(uniqueKeysWithValues: plans.map { ($0.node.key, $0.node) })
    let objectIDByKey = Dictionary(
      uniqueKeysWithValues: plans.map { plan in
        (plan.node.key, Self.objectID(root: rootObjectID, node: plan.node.key))
      })
    var result: [PlacementPlan] = []
    for plan in plans {
      let objectID = objectIDByKey[plan.node.key]!
      let localSpaceID = Self.localSpaceID(root: rootObjectID, node: plan.node.key)
      let location: ObjectLocation
      if let parentKey = plan.parentKey {
        guard let parent = nodeByKey[parentKey],
          objectIDByKey[parentKey] != nil
        else {
          throw ApplicationError.invalidDefinitionGraph("owned node parent is missing")
        }
        let siblings = parent.ownedChildren.sorted { $0.rawValue < $1.rawValue }
        guard let siblingIndex = siblings.firstIndex(of: plan.node.key) else {
          throw ApplicationError.invalidDefinitionGraph("owned node is not linked by its parent")
        }
        let coordinate =
          plan.node.localOffset
          ?? Coordinate(x: siblingIndex, y: 0)
        location = .space(
          spaceID: Self.localSpaceID(root: rootObjectID, node: parentKey),
          coordinate: coordinate
        )
      } else {
        location = rootLocation
      }
      result.append(
        PlacementPlan(
          node: plan.node,
          parentKey: plan.parentKey,
          objectID: objectID,
          location: location,
          localSpaceID: localSpaceID,
          requiresLocalSpace: !plan.node.ownedChildren.isEmpty
        )
      )
    }
    return result
  }

  private static func validateIdempotentGraph(
    existing: [ObjectInstance],
    expected: [PlacementPlan],
    source: InventorySourceSnapshot,
    operationID: OperationID,
    definition: ObjectDefinition,
    reason: MaterializationReason
  ) throws {
    for placement in expected {
      guard let instance = existing.first(where: { $0.id == placement.objectID }),
        instance.lineage.sourceID == source.id,
        instance.lineage.definition == definition.reference,
        instance.lineage.definitionNode == placement.node.key,
        instance.lineage.materializationOperationID == operationID,
        instance.lineage.reason == reason,
        instance.lineage.materializationPolicy
          == (placement.isRoot
            ? definition.materializationPolicy
            : .ordinary)
      else {
        throw ApplicationError.materializationConflict(
          "existing object does not belong to this materialization operation"
        )
      }
      if placement.requiresLocalSpace {
        // The owner check is completed by validateFreshPlacement's shared
        // space helper on a fresh graph; retries only need the exact space to
        // remain present because current location may legitimately move.
      }
    }
  }

  private static func validateFreshPlacement(
    expected: [PlacementPlan],
    world: WorldAggregate,
    definition: ObjectDefinition,
    reason: MaterializationReason
  ) throws {
    try definition.materializationPolicy.validate(reason: reason, location: expected[0].location)
    let plannedLocalSpaces = Set(
      expected.filter(\.requiresLocalSpace).map(\.localSpaceID)
    )
    var occupied: [SpaceID: Set<Coordinate>] = [:]
    for placement in expected {
      guard world.graph.instance(placement.objectID) == nil else {
        throw ApplicationError.materializationConflict("object ID is already in use")
      }
      if placement.requiresLocalSpace,
        let existingSpace = world.graph.space(placement.localSpaceID)
      {
        throw ApplicationError.materializationConflict(
          "deterministic owned space \(existingSpace.id.rawValue) is already in use"
        )
      }
      guard case .space(let spaceID, let coordinate) = placement.location else { continue }
      if placement.parentKey != nil {
        guard plannedLocalSpaces.contains(spaceID) else {
          // Child spaces are created by this batch; their parent must have a
          // planned local space and cannot be an external/dangling space.
          throw ApplicationError.materializationConflict("owned child space is unavailable")
        }
      } else {
        guard world.graph.space(spaceID) != nil else {
          throw ApplicationError.materializationConflict("root space is unavailable")
        }
      }
      let existingCoordinates = Set(
        world.graph.instances(in: spaceID).compactMap { instance -> Coordinate? in
          guard case .space(_, let existingCoordinate) = instance.location else { return nil }
          return existingCoordinate
        }
      )
      var coordinates = occupied[spaceID, default: existingCoordinates]
      guard coordinates.insert(coordinate).inserted else {
        throw ApplicationError.materializationConflict(
          "two materialized objects occupy \(spaceID.rawValue)\(coordinate)"
        )
      }
      occupied[spaceID] = coordinates
    }
  }

  private static func isMaterializationEvent(_ event: WorldEvent) -> Bool {
    if case .objectMaterialized = event { return true }
    return false
  }

  private static func objectID(root: ObjectID, node: ObjectDefinitionNodeKey) -> ObjectID {
    if node == ObjectDefinitionNodeKey("root") { return root }
    return ObjectID("\(root.rawValue):\(node.rawValue)")
  }

  private static func localSpaceID(root: ObjectID, node: ObjectDefinitionNodeKey) -> SpaceID {
    SpaceID("owned-space:\(root.rawValue):\(node.rawValue)")
  }
}

public struct AgentProvisioningRequest: Equatable, Codable, Sendable {
  public let agentID: AgentID
  public let worldID: WorldID
  public let operationID: OperationID
  public let equipmentSourceIDs: [EquipmentRole: InventorySourceID]
  public let equipmentObjectIDs: [EquipmentRole: ObjectID]
  public let backpackSpaceID: SpaceID?

  public init(
    agentID: AgentID,
    worldID: WorldID,
    operationID: OperationID,
    equipmentSourceIDs: [EquipmentRole: InventorySourceID],
    equipmentObjectIDs: [EquipmentRole: ObjectID],
    backpackSpaceID: SpaceID? = nil
  ) {
    self.agentID = agentID
    self.worldID = worldID
    self.operationID = operationID
    self.equipmentSourceIDs = equipmentSourceIDs
    self.equipmentObjectIDs = equipmentObjectIDs
    self.backpackSpaceID = backpackSpaceID
  }
}

public struct AgentProvisioningService: Sendable {
  public static let canonicalEquipmentRoles: Set<EquipmentRole> = [
    .backpack, .wallet, .eye, .scratchpad, .messenger, .calculator,
  ]

  public let catalog: BuiltinObjectCatalog
  public let artifactResolver: any ObjectDefinitionArtifactResolver

  public init(catalog: BuiltinObjectCatalog = .standard) {
    self.catalog = catalog
    self.artifactResolver = catalog
  }

  public init(
    catalog: BuiltinObjectCatalog,
    artifactResolver: any ObjectDefinitionArtifactResolver
  ) {
    self.catalog = catalog
    self.artifactResolver = artifactResolver
  }

  /// Equipment is ordinary object materialization with a lifecycle reason;
  /// Agent remains a host actor and is never inserted as an object instance.
  public func provision(
    _ request: AgentProvisioningRequest,
    inventory: InventoryStore,
    world: inout WorldAggregate
  ) throws -> AgentRecord {
    guard Set(request.equipmentSourceIDs.keys) == Self.canonicalEquipmentRoles,
      Set(request.equipmentObjectIDs.keys) == Self.canonicalEquipmentRoles
    else {
      throw ApplicationError.incompleteEquipment
    }

    // Stage the complete lifecycle graph in a value copy.  A missing source,
    // coordinate/space conflict, or materialization failure must not leave a
    // half-provisioned agent or a subset of its equipment in the World.
    var stagedWorld = world
    guard let backpackID = request.equipmentObjectIDs[.backpack] else {
      throw ApplicationError.incompleteEquipment
    }
    let backpackSpaceID = try Self.resolvedBackpackSpaceID(
      backpackObjectID: backpackID,
      backpackSpaceID: request.backpackSpaceID
    )
    var equipment: [EquipmentRole: ObjectID] = [:]
    let orderedRoles: [EquipmentRole] = [
      .backpack, .eye, .scratchpad, .messenger, .calculator, .wallet,
    ]
    for role in orderedRoles {
      guard let sourceID = request.equipmentSourceIDs[role],
        let objectID = request.equipmentObjectIDs[role]
      else { throw ApplicationError.incompleteEquipment }
      let source = try inventory.snapshot(of: sourceID)
      guard
        let canonicalSource = Self.canonicalSource(
          for: role,
          in: catalog
        ), source.definition == canonicalSource.definition.reference
      else {
        throw ApplicationError.equipmentSourceMismatch(role)
      }
      let artifact = try artifactResolver.verifiedArtifact(for: source.definition)
      guard artifact.reference == canonicalSource.definition.reference,
        artifact.definition.rootNode.key == ObjectDefinitionNodeKey("root"),
        artifact.definition.rootNode.objectType == "\(role.slug).object"
      else {
        throw ApplicationError.equipmentDefinitionMismatch(role)
      }
      let expectedPolicy: ObjectMaterializationPolicy =
        role == .backpack
        ? .fixedBackpackAttachment
        : .ordinary
      guard artifact.definition.materializationPolicy == expectedPolicy else {
        throw ApplicationError.equipmentDefinitionMismatch(role)
      }
      let location = try Self.location(
        for: role,
        agentID: request.agentID,
        backpackObjectID: backpackID,
        backpackSpaceID: backpackSpaceID
      )
      let materialization = ObjectMaterializationRequest(
        operationID: OperationID("\(request.operationID.rawValue):\(role.slug)"),
        worldID: request.worldID,
        sourceID: source.id,
        sourceRevision: source.revision,
        definition: source.definition,
        reason: .agentProvisioning(agentID: request.agentID, role: role),
        rootNode: ObjectDefinitionNodeKey("root"),
        materializationPolicy: artifact.definition.materializationPolicy
      )
      _ = try stagedWorld.materialize(
        request: materialization,
        objectID: objectID,
        location: location,
        state: ObjectState(values: source.configuration)
      )
      if role == .backpack {
        try stagedWorld.addContainerSpace(
          backpackSpaceID,
          owner: objectID,
          operationID: request.operationID
        )
      }
      equipment[role] = objectID
    }
    let agent = AgentRecord(id: request.agentID, equipment: equipment)
    stagedWorld.register(agent, operationID: request.operationID)
    world = stagedWorld
    return agent
  }

  /// Canonical lifecycle locations.  Backpack itself is a fixed attachment;
  /// Eye is the primary holding; the four remaining tools live in the
  /// backpack's local space at the same coordinates used by the legacy
  /// genesis path.
  public static func location(
    for role: EquipmentRole,
    agentID: AgentID,
    backpackObjectID: ObjectID? = nil,
    backpackSpaceID: SpaceID? = nil
  ) throws -> ObjectLocation {
    switch role {
    case .backpack:
      return .attachment(agentID: agentID, role: .backpack)
    case .eye:
      return .holding(agentID: agentID, slot: 1)
    case .scratchpad:
      return .space(
        spaceID: try resolvedBackpackSpaceID(
          backpackObjectID: backpackObjectID,
          backpackSpaceID: backpackSpaceID
        ),
        coordinate: Coordinate(x: 1, y: 0)
      )
    case .messenger:
      return .space(
        spaceID: try resolvedBackpackSpaceID(
          backpackObjectID: backpackObjectID,
          backpackSpaceID: backpackSpaceID
        ),
        coordinate: Coordinate(x: 2, y: 0)
      )
    case .calculator:
      return .space(
        spaceID: try resolvedBackpackSpaceID(
          backpackObjectID: backpackObjectID,
          backpackSpaceID: backpackSpaceID
        ),
        coordinate: Coordinate(x: 3, y: 0)
      )
    case .wallet:
      return .space(
        spaceID: try resolvedBackpackSpaceID(
          backpackObjectID: backpackObjectID,
          backpackSpaceID: backpackSpaceID
        ),
        coordinate: Coordinate(x: 4, y: 0)
      )
    case .custom:
      throw ApplicationError.unsupportedEquipmentRole
    }
  }

  private static func resolvedBackpackSpaceID(
    backpackObjectID: ObjectID?,
    backpackSpaceID: SpaceID?
  ) throws -> SpaceID {
    if let backpackSpaceID { return backpackSpaceID }
    guard let backpackObjectID else { throw ApplicationError.incompleteEquipment }
    return SpaceID("backpack-space:\(backpackObjectID.rawValue)")
  }

  private static func canonicalSource(
    for role: EquipmentRole,
    in catalog: BuiltinObjectCatalog
  ) -> BuiltinObjectSource? {
    catalog.publicSources.first {
      $0.definition.id == ObjectDefinitionID("org.mikrokhoros.\(role.slug)")
        && $0.definition.rootNode.key == ObjectDefinitionNodeKey("root")
        && $0.definition.rootNode.objectType == "\(role.slug).object"
    }
  }
}

public struct MikroKhorosApplication: Sendable {
  public let catalog: BuiltinObjectCatalog
  public let bootstrapService: ProductBootstrapService
  public let installationService: ObjectInstallationService
  public let provisioningService: AgentProvisioningService

  public init(catalog: BuiltinObjectCatalog = .standard) {
    self.catalog = catalog
    bootstrapService = ProductBootstrapService(catalog: catalog)
    installationService = ObjectInstallationService(catalog: catalog)
    provisioningService = AgentProvisioningService(catalog: catalog)
  }

  public func bootstrap(inventory: inout InventoryStore) -> ProductBootstrapResult {
    bootstrapService.bootstrap(in: &inventory)
  }
}

public enum ApplicationError: Error, Equatable, Sendable {
  case incompleteEquipment
  case unsupportedEquipmentRole
  case invalidOperationID
  case definitionArtifactMismatch
  case definitionRootMissing(ObjectDefinitionReference)
  case invalidDefinitionGraph(String)
  case materializationConflict(String)
  case equipmentSourceMismatch(EquipmentRole)
  case equipmentDefinitionMismatch(EquipmentRole)
}
