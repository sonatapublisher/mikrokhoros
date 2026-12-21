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
import MikroKhorosObjectSDK
import MikroKhorosTemplates

/// Converts the legacy runtime graph into the host-neutral snapshot consumed
/// by the user-template sanitizer.  The converter is deliberately kept at the
/// compatibility boundary: the new Templates module never reaches into a
/// legacy Harness or InventoryStore, and the old runtime remains the source of
/// truth until the World aggregate migration is complete.
public struct LegacyWorldTemplateSnapshotConverter: Sendable {
  public init() {}

  public func snapshot(
    runtime: WorldRuntime,
    inventory: InventoryStore
  ) throws -> WorldTemplateWorldSnapshot {
    let worldID = WorldID(runtime.document.worldID)
    let objects = try runtime.harness.objects
      .filter { $0 !== runtime.harness.world }
      .sorted { $0.hash < $1.hash }
      .map { object in
        try makeObjectSnapshot(object, runtime: runtime, inventory: inventory, worldID: worldID)
      }

    let agents = runtime.harness.agents.sorted { $0.hash < $1.hash }.map { agent in
      let equipment = [agent.backpack, agent.wallet].map { ObjectID($0.hash) }
      let holdings = HoldingNumber.allCases.compactMap { slot -> ObjectID? in
        agent.holdings[slot].map { ObjectID($0.hash) }
      }
      return WorldTemplateAgentSnapshot(
        id: AgentID(agent.hash),
        equipmentObjectIDs: equipment,
        holdingObjectIDs: holdings
      )
    }
    let using = Set(objects.filter(\.isUsing).map { $0.instance.id })
    return try WorldTemplateWorldSnapshot(
      worldID: worldID,
      worldName: runtime.document.worldName,
      objects: objects,
      agents: agents,
      usingObjectIDs: using
    )
  }

  /// Builds one verified modular definition from an exact retained package.
  /// This is public so the application bridge can use the same definition
  /// resolver for user-template apply preflight and capture; it never reads a
  /// package by display name or by the current visible version.
  public func definition(
    from package: InstalledObjectPackage
  ) throws -> ObjectDefinition {
    let manifest = package.manifest
    let root = ObjectDefinitionNode(
      key: ObjectDefinitionNodeKey("root"),
      objectType: manifest.object.type,
      title: manifest.object.name,
      subtitle: manifest.object.summary,
      ownedChildren: manifest.ownedObjects
        .filter { $0.parent == "root" }
        .map { ObjectDefinitionNodeKey($0.id) }
        .sorted { $0.rawValue < $1.rawValue }
    )
    let owned = manifest.ownedObjects.map { ownedObject in
      ObjectDefinitionNode(
        key: ObjectDefinitionNodeKey(ownedObject.id),
        objectType: ownedObject.object.type,
        title: ownedObject.object.name,
        subtitle: ownedObject.object.summary,
        ownedChildren: manifest.ownedObjects
          .filter { $0.parent == ownedObject.id }
          .map { ObjectDefinitionNodeKey($0.id) }
          .sorted { $0.rawValue < $1.rawValue },
        localOffset: Coordinate(
          x: ownedObject.coordinate.x,
          y: ownedObject.coordinate.y
        )
      )
    }

    let configuration = ConfigurationSchema(
      fields: try manifest.management.fields.map(makeField)
    )
    let usingActions = try manifest.management.actions.map { action in
      ObjectAction(
        id: action.id,
        title: action.id,
        operationID: action.usingOperationID ?? action.id,
        fields: try action.inputFields.map(makeField)
      )
    }
    let usingViews = manifest.management.views.map { view in
      ObjectView(
        id: view.id,
        title: view.id,
        description: view.summary,
        regionRole: nil
      )
    }

    var capabilities: Set<MikroKhorosObjectSDK.ObjectCapability> = []
    if manifest.object.container {
      capabilities.insert(.container)
    }
    if !manifest.management.actions.isEmpty || !manifest.management.views.isEmpty {
      capabilities.insert(.humanUsing)
    }
    if manifest.requestedCapabilities.contains(.broadcast) {
      capabilities.insert(.messaging)
    }
    if manifest.requestedCapabilities.contains(.worldRead)
      || manifest.requestedCapabilities.contains(.worldWrite)
      || manifest.requestedCapabilities.contains(.worldSystem)
    {
      capabilities.insert(.humanUsing)
    }
    if manifest.id == FirstPartyPackageID.marketplace {
      capabilities.insert(.commerce)
      capabilities.insert(.notification)
    }

    let policy: MikroKhorosDomain.ObjectMaterializationPolicy =
      manifest.id == FirstPartyPackageID.backpack
      ? .fixedBackpackAttachment
      : .ordinary
    return ObjectDefinition(
      id: ObjectDefinitionID(manifest.id),
      version: SemanticVersion(manifest.version),
      contentHash: ContentHash(package.contentHash),
      rootNode: root,
      ownedNodes: owned,
      configuration: configuration,
      using: UsingSchema(fields: [], actions: usingActions, views: usingViews),
      presentation: nil,
      capabilities: capabilities,
      exposure: .generalSource,
      materializationPolicy: policy
    )
  }

  private func makeObjectSnapshot(
    _ object: MikroObject,
    runtime: WorldRuntime,
    inventory: InventoryStore,
    worldID: WorldID
  ) throws -> WorldTemplateObjectSnapshot {
    guard let oldLineage = object.lineage else {
      throw WorldTemplateError.objectUnmaterializable(ObjectID(object.hash))
    }
    let source = try inventory.resolve(oldLineage.inventoryObjectID, includeDeleted: true)
    guard !source.deleted,
      source.packageID == oldLineage.packageID,
      source.packageVersion == oldLineage.packageVersion,
      source.packageHash == oldLineage.packageHash
    else {
      throw WorldTemplateError.objectUnmaterializable(ObjectID(object.hash))
    }
    let package = try inventory.validatedPackage(contentHash: oldLineage.packageHash)
    guard package.manifest.id == oldLineage.packageID,
      package.manifest.version == oldLineage.packageVersion
    else {
      throw WorldTemplateError.objectUnmaterializable(ObjectID(object.hash))
    }
    let definition = try definition(from: package)
    let nodeKey = ObjectDefinitionNodeKey(oldLineage.definitionNodeKey)
    guard definition.node(for: nodeKey) != nil else {
      throw WorldTemplateError.objectUnmaterializable(ObjectID(object.hash))
    }
    let effectiveRevision = inventory.effectiveRevision(of: source)
    guard effectiveRevision > 0 else {
      throw WorldTemplateError.objectUnmaterializable(ObjectID(object.hash))
    }
    let location = try makeLocation(object, runtime: runtime)
    let parentID: ObjectID?
    if let owner = object.parentSpace?.owner, owner !== runtime.harness.world {
      parentID = ObjectID(owner.hash)
    } else {
      parentID = nil
    }
    let instance = ObjectInstance(
      id: ObjectID(object.hash),
      lineage: ObjectInstanceLineage(
        sourceID: InventorySourceID(source.id),
        sourceRevision: UInt64(effectiveRevision),
        definition: definition.reference,
        definitionNode: nodeKey,
        materializationOperationID: OperationID(
          oldLineage.materializationOperationID
        ),
        reason: makeReason(oldLineage.materializationReason),
        materializationPolicy: definition.materializationPolicy
      ),
      revision: UInt64(max(1, object.instanceRevision)),
      state: ObjectState(
        values: try object.publicData.mapValues(makeValue),
        privateValues: [:]
      ),
      location: location,
      lock: oldLineageLock(object.lockInfo)
    )
    let sourceScope: WorldTemplateSourceScope
    if let binding = source.worldBinding {
      sourceScope = .world(WorldID(binding.worldID))
    } else {
      sourceScope = .general
    }
    let sourceConfiguration = try inventory.effectiveConfiguration(of: source).mapValues(makeValue)
    let isUsing =
      oldLineage.restockRuleID != nil
      || {
        if case .restock = oldLineage.materializationReason { return true }
        return false
      }()
    return WorldTemplateObjectSnapshot(
      instance: instance,
      parentObjectID: parentID,
      definition: definition,
      sourceScope: sourceScope,
      sourceConfiguration: sourceConfiguration,
      sourceDisplayName: source.name,
      isUsing: isUsing
    )
  }

  private func makeLocation(_ object: MikroObject, runtime: WorldRuntime) throws -> ObjectLocation {
    if let agent = runtime.harness.agents.first(where: { $0.backpack === object }) {
      return .attachment(agentID: AgentID(agent.hash), role: .backpack)
    }
    for agent in runtime.harness.agents {
      for slot in HoldingNumber.allCases where agent.holdings[slot] === object {
        return .holding(agentID: AgentID(agent.hash), slot: slot.rawValue)
      }
    }
    guard let parentSpace = object.parentSpace, let coordinate = object.coordinate else {
      throw WorldTemplateError.objectUnmaterializable(ObjectID(object.hash))
    }
    let spaceID: SpaceID
    if parentSpace.owner === runtime.harness.world {
      spaceID = SpaceID("world-space")
    } else {
      spaceID = SpaceID("container:\(parentSpace.owner.hash)")
    }
    return .space(
      spaceID: spaceID,
      coordinate: Coordinate(x: coordinate.x, y: coordinate.y)
    )
  }

  private func makeField(_ field: MikroKhoros.ManagementField) throws
    -> MikroKhorosObjectSDK.ManagementField
  {
    let secret = field.kind == .secret || field.control == .secret
    let control: MikroKhorosObjectSDK.ManagementFieldControl
    if field.valueShape == .repeated || field.control == .list {
      control = .list
    } else {
      switch field.control {
      case .longText: control = .multiline
      case .integer: control = .integer
      case .decimal: control = .decimal
      case .toggle: control = .toggle
      case .navigation: control = .navigation
      case .objectSelector: control = .objectSelector
      case .shortText, .select, .autocomplete, .secret: control = .singleLine
      case .list: control = .list
      }
    }
    let optionSource: MikroKhorosObjectSDK.ManagementOptionSource?
    switch field.optionSource {
    case .staticChoices where !field.choices.isEmpty:
      optionSource = .staticValues(field.choices.map { .string($0) })
    case .dynamic:
      optionSource = .dynamic(actionID: "management-options.\(field.id)")
    default:
      optionSource = nil
    }
    return MikroKhorosObjectSDK.ManagementField(
      id: field.id,
      label: field.label,
      help: field.summary.isEmpty ? nil : field.summary,
      control: control,
      required: field.required,
      secret: secret,
      defaultValue: try field.defaultValue.map(makeValue),
      optionSource: optionSource
    )
  }

  private func makeReason(_ reason: MikroKhoros.MaterializationReason)
    -> MikroKhorosDomain.MaterializationReason
  {
    switch reason {
    case .deployment: return .humanInstall
    case .humanInstall: return .humanInstall
    case .explicitDuplicate: return .explicitDuplicate
    case .agentProvisioning(let agentID, let role):
      return .agentProvisioning(agentID: AgentID(agentID), role: .custom(role))
    case .template(let templateID, let nodeID):
      return .template(templateID: TemplateID(templateID), nodeID: TemplateNodeID(nodeID))
    case .restock(let ruleID): return .restock(ruleID: RestockRuleID(ruleID))
    case .objectOperation(let parentObjectID, let actionID):
      return .objectOperation(parentObjectID: ObjectID(parentObjectID), actionID: actionID)
    case .legacyMigration: return .legacyMigration
    }
  }

  private func oldLineageLock(_ lock: MikroKhoros.ObjectLock?) -> MikroKhorosDomain.ObjectLock? {
    guard let lock else { return nil }
    let kind: MikroKhorosDomain.ObjectLock.Kind =
      lock.mode == .allowOnly ? .allowOnly : .denyAll
    return MikroKhorosDomain.ObjectLock(
      kind: kind,
      ownerID: lock.owner.isEmpty ? nil : lock.owner,
      allowedAgentIDs: lock.allowedAgentIDs.sorted().map(AgentID.init),
      clearsOnPickup: lock.clearsOnPickup
    )
  }

  private func makeValue(_ value: MikroKhoros.JSONValue) throws -> ObjectValue {
    switch value {
    case .null: return .null
    case .bool(let value): return .boolean(value)
    case .string(let value): return .string(value)
    case .array(let values): return .list(try values.map(makeValue))
    case .object(let values): return .object(try values.mapValues(makeValue))
    case .number(let number):
      guard number.isFinite else { throw WorldTemplateError.invalid("non-finite value") }
      if let integer = Int(exactly: number), Double(integer) == number {
        return .integer(String(integer))
      }
      let decimal = NSDecimalNumber(value: number).stringValue
      return .decimal(Self.canonicalDecimal(decimal))
    }
  }

  private static func canonicalDecimal(_ value: String) -> String {
    guard value.contains("e") || value.contains("E") else {
      if value.contains(".") {
        var result = value
        while result.last == "0" { result.removeLast() }
        if result.last == "." { result.removeLast() }
        return result == "-0" ? "0" : result
      }
      return value == "-0" ? "0" : value
    }
    guard let decimal = Decimal(string: value, locale: Locale(identifier: "en_US_POSIX")) else {
      return value
    }
    return NSDecimalNumber(decimal: decimal).stringValue
  }
}

/// Persistent adapter for the new host-neutral snapshot protocol.  Reads are
/// authoritative and lock-scoped; it never seeds Inventory or writes a
/// template while producing a preview.
public final class LegacyWorldTemplateSnapshotRepository: WorldTemplateSnapshotRepository,
  @unchecked Sendable
{
  public let layout: ProductLayout
  public let acquisitionTimeout: TimeInterval
  public let retryInterval: TimeInterval

  public init(
    layout: ProductLayout,
    acquisitionTimeout: TimeInterval = ProductReadContext.webReadLockTimeout,
    retryInterval: TimeInterval = ProductReadContext.webReadLockRetryInterval
  ) {
    self.layout = layout
    self.acquisitionTimeout = acquisitionTimeout
    self.retryInterval = retryInterval
  }

  public func snapshot(for worldID: WorldID) throws -> WorldTemplateWorldSnapshot {
    let context = try ProductReadContext(
      layout: layout,
      acquisitionTimeout: acquisitionTimeout,
      retryInterval: retryInterval
    )
    let runtime = try context.worldRuntime(worldID: worldID.rawValue)
    return try LegacyWorldTemplateSnapshotConverter().snapshot(
      runtime: runtime,
      inventory: try context.inventoryStore()
    )
  }
}

/// Product-root bridge for user-authored template capture, catalog reads, and
/// apply preflight.  The actual legacy World mutation is exposed only through
/// `WorldTemplateApplicationBoundary`; callers cannot accidentally publish a
/// partial template/world operation from this adapter.
public final class PersistentWorldTemplateProductService: @unchecked Sendable {
  public let layout: ProductLayout
  public let acquisitionTimeout: TimeInterval
  public let retryInterval: TimeInterval

  public init(
    layout: ProductLayout,
    acquisitionTimeout: TimeInterval = ProductReadContext.webReadLockTimeout,
    retryInterval: TimeInterval = ProductReadContext.webReadLockRetryInterval
  ) {
    self.layout = layout
    self.acquisitionTimeout = acquisitionTimeout
    self.retryInterval = retryInterval
  }

  public func catalog() throws -> MikroKhorosTemplates.WorldTemplateCatalog {
    let context = try ProductReadContext(
      layout: layout,
      acquisitionTimeout: acquisitionTimeout,
      retryInterval: retryInterval
    )
    return try makeCatalog(userStore: context.templateStore())
  }

  public func choices(includeEmpty: Bool = true) throws -> [WorldTemplateChoice] {
    try catalog().choices(includeEmpty: includeEmpty)
  }

  public func resolve(
    _ selection: WorldTemplateSelection
  ) throws -> WorldTemplateResolvedSelection {
    try catalog().resolve(selection)
  }

  public func snapshot(for worldID: WorldID) throws -> WorldTemplateWorldSnapshot {
    try LegacyWorldTemplateSnapshotRepository(
      layout: layout,
      acquisitionTimeout: acquisitionTimeout,
      retryInterval: retryInterval
    ).snapshot(for: worldID)
  }

  public func preview(
    _ request: CreateUserWorldTemplateRequest
  ) throws -> UserWorldTemplateCreationPreview {
    let world = try snapshot(for: request.worldID)
    let service = MikroKhorosTemplates.WorldTemplateService()
    return UserWorldTemplateCreationPreview(
      request: request,
      worldFingerprint: world.fingerprint,
      capture: try service.previewCapture(from: world)
    )
  }

  public func plan(
    _ request: CreateUserWorldTemplateRequest
  ) throws -> UserWorldTemplateCreationPlan {
    let world = try snapshot(for: request.worldID)
    let service = MikroKhorosTemplates.WorldTemplateService()
    let capture = try service.planCreate(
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

  /// Captures and publishes one immutable user template.  The selected World
  /// is read before the template transaction; only the template store is a
  /// mutation target. A source-world fingerprint is returned so a caller can
  /// show exactly what was captured and rerun if the world changed.
  public func create(
    _ request: CreateUserWorldTemplateRequest
  ) throws -> UserWorldTemplateCreationResult {
    let lock = try ProductStateLock(
      root: layout.canonicalRoot,
      acquisitionTimeout: acquisitionTimeout,
      retryInterval: retryInterval
    )
    defer { withExtendedLifetime(lock) {} }
    try ProductDataResetService.recoverPending(root: layout.canonicalRoot, whileHolding: lock)
    try ProductStateTransaction.recoverPending(root: layout.canonicalRoot)

    let configuration = try ConfigurationStore.load(from: layout.configurationURL)
    let worlds = try WorldCatalogStore(
      url: layout.catalogURL, maximumBytes: configuration.runtime.maximumWorldBytes)
    guard let record = worlds.document.worlds.first(where: { $0.id == request.worldID.rawValue })
    else {
      throw MikroKhorosError.runtime(
        "world.not_found", "the template source is no longer registered")
    }
    let worldDocument = try ProductMigrationService(layout: layout).worldForMutation(
      record, maximumBytes: configuration.runtime.maximumWorldBytes, whileHolding: lock)
    let inventory = try InventoryStore(
      url: layout.inventoryURL,
      packageDirectory: layout.packagesDirectoryURL,
      limits: configuration.runtime,
      runtimeRegistry: .installedCLI()
    )
    let runtime = try WorldRuntime(
      document: worldDocument,
      configuration: configuration,
      inventory: inventory,
      treasuryAuthority: nil,
      productRoot: layout.canonicalRoot
    )
    let snapshot = try LegacyWorldTemplateSnapshotConverter().snapshot(
      runtime: runtime,
      inventory: inventory
    )
    let service = MikroKhorosTemplates.WorldTemplateService()
    let capture = try service.planCreate(
      from: snapshot,
      id: request.templateID,
      version: request.version,
      displayName: request.displayName,
      summary: request.summary
    )
    let store = try UserWorldTemplateStore(
      url: layout.templateStoreURL,
      maximumBytes: UserWorldTemplateStore.defaultMaximumBytes,
      loadIfPresent: true
    )
    let prior = store.document
    let transaction = LegacyProductTransactionBoundary(
      root: layout.canonicalRoot,
      targets: [layout.templateStoreURL]
    )
    do {
      let record = try transaction.runLegacy {
        let record = try service.create(capture, in: store, persist: false)
        try store.save()
        return record
      }
      return UserWorldTemplateCreationResult(
        record: record,
        preview: UserWorldTemplateCreationPreview(
          request: request,
          worldFingerprint: snapshot.fingerprint,
          capture: capture.preview
        )
      )
    } catch {
      do {
        try store.restore(prior)
      } catch let restoreError {
        throw recoveryRequired(operation: error, recovery: restoreError)
      }
      throw error
    }
  }

  /// Builds the authoritative user-template application plan for a selected
  /// destination. Built-in and Empty selection remain in the legacy template
  /// bridge; a user selection is handled by the same modular planner and can
  /// then be committed by an injected application/world boundary.
  public func preflightApply(
    _ selection: WorldTemplateSelection,
    to worldID: WorldID,
    operationID: OperationID = OperationID("template.apply"),
    autoAdapt: Bool = false
  ) throws -> WorldTemplateApplyPlan {
    guard case .user = selection else {
      throw WorldTemplateError.invalid(
        "only a user template has a modular application plan"
      )
    }
    let context = try ProductReadContext(
      layout: layout,
      acquisitionTimeout: acquisitionTimeout,
      retryInterval: retryInterval
    )
    let inventory = try context.inventoryStore()
    let runtime = try context.worldRuntime(worldID: worldID.rawValue)
    let catalog = try makeCatalog(userStore: context.templateStore())
    guard case .user(let template) = try catalog.resolve(selection) else {
      throw WorldTemplateError.invalid("the selected template is not a user definition")
    }
    return try preflightApply(
      template: template,
      runtime: runtime,
      inventory: inventory,
      operationID: operationID,
      autoAdapt: autoAdapt
    )
  }

  /// Builds a user-template plan against an already-created, lock-confined
  /// legacy runtime. World creation uses this overload because its new world
  /// is not on disk yet; the existing-world overload above reads the same
  /// state through ProductReadContext. Both paths therefore share identical
  /// source/artifact and placement checks.
  public func preflightApply(
    template: UserWorldTemplateDefinition,
    runtime: WorldRuntime,
    inventory: InventoryStore,
    operationID: OperationID = OperationID("template.apply"),
    autoAdapt: Bool = false
  ) throws -> WorldTemplateApplyPlan {
    let snapshot = try LegacyWorldTemplateSnapshotConverter().snapshot(
      runtime: runtime,
      inventory: inventory
    )
    return try preflightApply(
      template: template,
      snapshot: snapshot,
      runtime: runtime,
      inventory: inventory,
      operationID: operationID,
      autoAdapt: autoAdapt
    )
  }

  private func preflightApply(
    template: UserWorldTemplateDefinition,
    snapshot: WorldTemplateWorldSnapshot,
    runtime: WorldRuntime,
    inventory: InventoryStore,
    operationID: OperationID,
    autoAdapt: Bool
  ) throws -> WorldTemplateApplyPlan {
    let references = Set(template.sources.map(\.id.rawValue))
    let sourceRecords = inventory.allInventoryObjects(includeDeleted: true).filter {
      references.contains($0.id)
    }
    var availabilities: [WorldTemplateSourceAvailability] = []
    var definitions: [ObjectDefinitionReference: ObjectDefinition] = [:]
    let converter = LegacyWorldTemplateSnapshotConverter()
    for source in sourceRecords {
      let package = try inventory.validatedPackage(contentHash: source.packageHash)
      guard package.manifest.id == source.packageID,
        package.manifest.version == source.packageVersion
      else { throw WorldTemplateError.sourceUnavailable(source.id) }
      let definition = try converter.definition(from: package)
      definitions[definition.reference] = definition
      let scope: WorldTemplateSourceScope =
        source.worldBinding.map {
          .world(WorldID($0.worldID))
        } ?? .general
      availabilities.append(
        WorldTemplateSourceAvailability(
          sourceID: InventorySourceID(source.id),
          definition: definition.reference,
          revision: UInt64(max(1, inventory.effectiveRevision(of: source))),
          scope: scope,
          isActive: !source.deleted,
          hasResidualProjection: source.deleted && !runtime.copies(inventoryID: source.id).isEmpty
        )
      )
    }
    let occupied = snapshot.objects.compactMap { object -> WorldTemplateOccupiedLocation? in
      guard case .space(let spaceID, let coordinate) = object.instance.location else {
        return nil
      }
      return WorldTemplateOccupiedLocation(
        spaceID: spaceID,
        coordinate: coordinate,
        objectID: object.instance.id
      )
    }
    let target = try WorldTemplateApplyWorldSnapshot(
      worldID: WorldID(runtime.harness.world.hash),
      worldFingerprint: snapshot.fingerprint,
      occupiedLocations: occupied,
      sources: availabilities
    )
    let resolver = LegacyDefinitionResolver(definitions: definitions)
    return try MikroKhorosTemplates.WorldTemplateService().preflightApply(
      template: template,
      target: target,
      operationID: operationID,
      autoAdapt: autoAdapt,
      definitionResolver: resolver
    )
  }

  public func apply(
    _ plan: WorldTemplateApplyPlan,
    through boundary: any WorldTemplateApplicationBoundary
  ) throws -> WorldTemplateApplicationResult {
    try MikroKhorosTemplates.WorldTemplateService().apply(plan, through: boundary)
  }

  private func makeCatalog(userStore: UserWorldTemplateStore)
    throws -> MikroKhorosTemplates.WorldTemplateCatalog
  {
    try MikroKhorosTemplates.WorldTemplateCatalog(
      builtIns: [.defaultKhoros],
      userStore: userStore
    )
  }

  private static func recoveryRequired(operation: Error, recovery: Error) -> MikroKhorosError {
    MikroKhorosError.runtime(
      "product.transaction_recovery_required",
      "the template operation could not restore the template store",
      details: [
        "operation_error": String(describing: operation),
        "recovery_error": String(describing: recovery),
      ],
      suggestions: ["run `khoros doctor` before trying the operation again"]
    )
  }

  private func recoveryRequired(operation: Error, recovery: Error) -> MikroKhorosError {
    Self.recoveryRequired(operation: operation, recovery: recovery)
  }
}

private struct LegacyDefinitionResolver: WorldTemplateDefinitionResolver {
  let definitions: [ObjectDefinitionReference: ObjectDefinition]

  func resolveDefinition(_ reference: ObjectDefinitionReference) throws -> ObjectDefinition {
    guard let definition = definitions[reference] else {
      throw WorldTemplateError.sourceUnavailable(reference.id.rawValue)
    }
    return definition
  }
}

public typealias UserTemplateProductService = PersistentWorldTemplateProductService
public typealias UserWorldTemplateProductService = PersistentWorldTemplateProductService
