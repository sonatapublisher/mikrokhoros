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

import MikroKhorosDomain
import MikroKhorosObjectSDK

// MARK: - World graph

public struct WorldSpace: Equatable, Codable, Sendable {
  public let id: SpaceID
  public let worldID: WorldID

  public init(id: SpaceID, worldID: WorldID) {
    self.id = id
    self.worldID = worldID
  }

  public var owner: SpaceOwner { .world(worldID) }
}

public struct ObjectGraph: Equatable, Codable, Sendable {
  public private(set) var instances: [ObjectID: ObjectInstance]
  public private(set) var spaces: [SpaceID: Space]

  public init(
    instances: [ObjectID: ObjectInstance] = [:],
    spaces: [SpaceID: Space] = [:]
  ) {
    self.instances = instances
    self.spaces = spaces
  }

  public func instance(_ id: ObjectID) -> ObjectInstance? { instances[id] }
  public func space(_ id: SpaceID) -> Space? { spaces[id] }

  public func allInstances() -> [ObjectInstance] {
    instances.values.sorted { $0.id.rawValue < $1.id.rawValue }
  }

  public func containerSpaces(ownedBy objectID: ObjectID) -> [Space] {
    spaces.values
      .filter { $0.owner == .container(objectID) }
      .sorted { $0.id.rawValue < $1.id.rawValue }
  }

  public func instances(in spaceID: SpaceID) -> [ObjectInstance] {
    instances.values
      .filter {
        guard case .space(let candidate, _) = $0.location else { return false }
        return candidate == spaceID
      }
      .sorted { $0.id.rawValue < $1.id.rawValue }
  }

  public mutating func addSpace(_ space: Space) throws {
    guard spaces[space.id] == nil else {
      throw WorldError.duplicateSpace(space.id)
    }
    spaces[space.id] = space
  }

  public mutating func add(_ instance: ObjectInstance) throws {
    guard instances[instance.id] == nil else {
      throw DomainError.duplicateObject(instance.id)
    }
    try validateLocation(instance.location, for: instance.id)
    instances[instance.id] = instance
  }

  public mutating func update(_ instance: ObjectInstance) throws {
    guard instances[instance.id] != nil else {
      throw DomainError.objectNotFound(instance.id)
    }
    try validateLocation(instance.location, for: instance.id)
    instances[instance.id] = instance
  }

  public mutating func remove(_ id: ObjectID) throws {
    guard instances.removeValue(forKey: id) != nil else {
      throw DomainError.objectNotFound(id)
    }
  }

  public mutating func removeSpace(_ id: SpaceID) throws {
    guard spaces[id] != nil else { throw WorldError.spaceNotFound(id) }
    guard instances(in: id).isEmpty else { throw WorldError.spaceNotEmpty(id) }
    spaces.removeValue(forKey: id)
  }

  private func validateLocation(
    _ location: ObjectLocation,
    for objectID: ObjectID
  ) throws {
    switch location {
    case .space(let spaceID, _):
      guard spaces[spaceID] != nil else { throw WorldError.spaceNotFound(spaceID) }
      var cursor = spaceID
      var visited = Set<SpaceID>()
      while let space = spaces[cursor] {
        guard visited.insert(cursor).inserted else { throw WorldError.containerCycle }
        guard case .container(let ownerID) = space.owner else { break }
        guard ownerID != objectID else { throw WorldError.containerCycle }
        guard let owner = instances[ownerID] else {
          throw DomainError.objectNotFound(ownerID)
        }
        guard case .space(let parentSpaceID, _) = owner.location else { break }
        cursor = parentSpaceID
      }
    case .holding(_, let slot):
      guard slot > 0 else { throw WorldError.invalidHoldingSlot }
      guard
        !instances.values.contains(where: {
          $0.id != objectID && $0.location == location
        })
      else { throw WorldError.custodySlotOccupied }
    case .attachment:
      guard
        !instances.values.contains(where: {
          $0.id != objectID && $0.location == location
        })
      else { throw WorldError.custodySlotOccupied }
    }
  }
}

/// A bounded read index over every concrete instance, not just direct world
/// occupants.  Nested, held, attached, and backpack objects remain discoverable
/// by exact object ID.
public struct WorldObjectIndex: Equatable, Sendable {
  public let objects: [ObjectInstance]

  public init(graph: ObjectGraph) {
    objects = graph.allInstances()
  }

  public func object(_ id: ObjectID) -> ObjectInstance? {
    objects.first { $0.id == id }
  }
}

// MARK: - Materialization and events

public struct MaterializationResult: Equatable, Codable, Sendable {
  public let instance: ObjectInstance
  public let operationID: OperationID

  public init(instance: ObjectInstance, operationID: OperationID) {
    self.instance = instance
    self.operationID = operationID
  }
}

/// The sole world-side constructor for ordinary concrete instances.
public struct ObjectMaterializer: Sendable {
  public init() {}

  public func materialize(
    request: ObjectMaterializationRequest,
    objectID: ObjectID,
    location: ObjectLocation,
    state: ObjectState = ObjectState(),
    lock: ObjectLock? = nil
  ) throws -> MaterializationResult {
    guard request.sourceRevision > 0 else {
      throw WorldError.invalidSourceRevision
    }
    guard !request.rootNode.rawValue.isEmpty else {
      throw WorldError.invalidDefinitionNode
    }
    try request.materializationPolicy.validate(
      reason: request.reason,
      location: location
    )
    let lineage = ObjectInstanceLineage(
      sourceID: request.sourceID,
      sourceRevision: request.sourceRevision,
      definition: request.definition,
      definitionNode: request.rootNode,
      materializationOperationID: request.operationID,
      reason: request.reason,
      materializationPolicy: request.materializationPolicy
    )
    let instance = ObjectInstance(
      id: objectID,
      lineage: lineage,
      state: state,
      location: location,
      lock: lock
    )
    return MaterializationResult(instance: instance, operationID: request.operationID)
  }
}

public enum WorldEvent: Equatable, Codable, Sendable {
  case spaceAdded(Space)
  case objectMaterialized(ObjectInstance)
  case usingStateSet(objectID: ObjectID, state: UsingState)
  case agentUpserted(AgentRecord)
  /// The pre-authorisation event used by old modular documents.  It remains
  /// decodable for world-to-world relocations, but custody relocations must
  /// use `custodyRelocated`, which carries the actor that was authorised to
  /// move the held/attached instance.
  case objectRelocated(
    objectID: ObjectID,
    from: ObjectLocation,
    to: ObjectLocation,
    resultingRevision: UInt64
  )
  case custodyRelocated(
    objectID: ObjectID,
    from: ObjectLocation,
    to: ObjectLocation,
    resultingRevision: UInt64,
    actingAgentID: AgentID
  )
  case objectDeleted(ObjectID)
}

public struct WorldEventRecord: Equatable, Codable, Sendable {
  public let sequence: UInt64
  public let operationID: OperationID
  public let event: WorldEvent

  public init(sequence: UInt64, operationID: OperationID, event: WorldEvent) {
    self.sequence = sequence
    self.operationID = operationID
    self.event = event
  }
}

public struct UsingState: Equatable, Codable, Sendable {
  public var values: [String: ObjectValue]

  public init(values: [String: ObjectValue] = [:]) {
    self.values = values
  }

  private enum CodingKeys: String, CodingKey { case values }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    values = try container.decode([String: ObjectValue].self, forKey: .values)
    try WorldValueValidation.validate(values: values)
  }

  public func encode(to encoder: Encoder) throws {
    try WorldValueValidation.validate(values: values)
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(values, forKey: .values)
  }
}

public struct AgentRecord: Equatable, Codable, Sendable {
  public let id: AgentID
  public let equipment: [EquipmentRole: ObjectID]

  public init(id: AgentID, equipment: [EquipmentRole: ObjectID] = [:]) {
    self.id = id
    self.equipment = equipment
  }
}

public struct AgentRegistry: Equatable, Codable, Sendable {
  public private(set) var agents: [AgentID: AgentRecord]

  public init(agents: [AgentID: AgentRecord] = [:]) {
    self.agents = agents
  }

  public mutating func upsert(_ agent: AgentRecord) { agents[agent.id] = agent }
  public func agent(_ id: AgentID) -> AgentRecord? { agents[id] }

  public mutating func removeEquipment(objectIDs: Set<ObjectID>) {
    for agent in agents.values {
      let retained = agent.equipment.filter { !objectIDs.contains($0.value) }
      guard retained.count != agent.equipment.count else { continue }
      agents[agent.id] = AgentRecord(id: agent.id, equipment: retained)
    }
  }
}

public struct ObjectDeletionBinding: Equatable, Codable, Sendable {
  public let agentID: AgentID
  public let role: EquipmentRole
  public let objectID: ObjectID

  public init(agentID: AgentID, role: EquipmentRole, objectID: ObjectID) {
    self.agentID = agentID
    self.role = role
    self.objectID = objectID
  }
}

/// Exact, deterministic impact of deleting one concrete object.  Application
/// services use this value for the compact-vs-two-step confirmation decision;
/// World applies only the same projection it previewed, so a changed subtree
/// cannot be deleted through a stale UI confirmation.
public struct ObjectDeletionImpact: Equatable, Codable, Sendable {
  public let rootObjectID: ObjectID
  public let objectIDs: [ObjectID]
  public let usingObjectIDs: [ObjectID]
  public let custodyObjectIDs: [ObjectID]
  public let equipmentBindings: [ObjectDeletionBinding]

  public init(
    rootObjectID: ObjectID,
    objectIDs: [ObjectID],
    usingObjectIDs: [ObjectID],
    custodyObjectIDs: [ObjectID],
    equipmentBindings: [ObjectDeletionBinding]
  ) {
    self.rootObjectID = rootObjectID
    self.objectIDs = objectIDs.sorted { $0.rawValue < $1.rawValue }
    self.usingObjectIDs = usingObjectIDs.sorted { $0.rawValue < $1.rawValue }
    self.custodyObjectIDs = custodyObjectIDs.sorted { $0.rawValue < $1.rawValue }
    self.equipmentBindings = equipmentBindings.sorted {
      if $0.agentID != $1.agentID { return $0.agentID.rawValue < $1.agentID.rawValue }
      if $0.role.slug != $1.role.slug { return $0.role.slug < $1.role.slug }
      return $0.objectID.rawValue < $1.objectID.rawValue
    }
  }

  public var requiresTwoStepConfirmation: Bool {
    objectIDs.count > 1 || !custodyObjectIDs.isEmpty || !equipmentBindings.isEmpty
  }
}

public struct ObjectRelocationCommand: Equatable, Codable, Sendable {
  public let objectID: ObjectID
  public let expectedCurrentLocation: ObjectLocation
  public let destination: ObjectLocation
  public let actingAgentID: AgentID?

  public init(
    objectID: ObjectID,
    expectedCurrentLocation: ObjectLocation,
    destination: ObjectLocation,
    actingAgentID: AgentID? = nil
  ) {
    self.objectID = objectID
    self.expectedCurrentLocation = expectedCurrentLocation
    self.destination = destination
    self.actingAgentID = actingAgentID
  }
}

public struct WorldAggregate: Equatable, Codable, Sendable {
  public let id: WorldID
  public private(set) var graph: ObjectGraph
  public private(set) var using: [ObjectID: UsingState]
  public private(set) var agents: AgentRegistry
  public private(set) var events: [WorldEventRecord]

  public init(
    id: WorldID,
    graph: ObjectGraph = ObjectGraph(),
    using: [ObjectID: UsingState] = [:],
    agents: AgentRegistry = AgentRegistry(),
    events: [WorldEventRecord] = []
  ) {
    self.id = id
    self.graph = graph
    self.using = using
    self.agents = agents
    self.events = events
  }

  public var objectIndex: WorldObjectIndex { WorldObjectIndex(graph: graph) }

  public mutating func addWorldSpace(
    _ space: WorldSpace,
    operationID: OperationID? = nil
  ) throws {
    guard space.worldID == id else { throw WorldError.wrongWorld }
    guard WorldModuleValidation.validIdentifier(space.id.rawValue) else {
      throw WorldError.invalidIdentifier
    }
    let operationID = try Self.requireOperationID(
      operationID ?? defaultOperationID("world-space", space.id.rawValue)
    )
    let value = Space(id: space.id, owner: space.owner)
    try graph.addSpace(value)
    append(
      operationID: operationID,
      event: .spaceAdded(value)
    )
  }

  /// Registers the local space owned by one exact container instance.
  /// Container spaces are graph state, not synthetic objects; the owning
  /// object must already exist so a dangling/cross-object space cannot be
  /// introduced during provisioning or template materialization.
  public mutating func addContainerSpace(
    _ spaceID: SpaceID,
    owner objectID: ObjectID,
    operationID: OperationID? = nil
  ) throws {
    guard WorldModuleValidation.validIdentifier(spaceID.rawValue),
      WorldModuleValidation.validIdentifier(objectID.rawValue)
    else { throw WorldError.invalidIdentifier }
    let operationID = try Self.requireOperationID(
      operationID ?? defaultOperationID("container-space", spaceID.rawValue)
    )
    guard graph.instance(objectID) != nil else {
      throw DomainError.objectNotFound(objectID)
    }
    if let existing = graph.space(spaceID) {
      guard existing.owner == .container(objectID) else {
        throw WorldError.spaceOwnerConflict(spaceID)
      }
      return
    }
    let value = Space(id: spaceID, owner: .container(objectID))
    try graph.addSpace(value)
    append(
      operationID: operationID,
      event: .spaceAdded(value)
    )
  }

  public mutating func materialize(
    request: ObjectMaterializationRequest,
    objectID: ObjectID,
    location: ObjectLocation,
    state: ObjectState = ObjectState(),
    lock: ObjectLock? = nil
  ) throws -> ObjectInstance {
    guard request.worldID == id else { throw WorldError.wrongWorld }
    guard WorldModuleValidation.validIdentifier(objectID.rawValue) else {
      throw WorldError.invalidIdentifier
    }
    try Self.validateMaterializationRequest(request)
    try validateWorldLocation(location)
    if case .attachment(let agentID, _) = location {
      let isInitialBackpackProvisioning: Bool = {
        guard case .agentProvisioning(let provisioningAgentID, let role) = request.reason else {
          return false
        }
        return provisioningAgentID == agentID && role == .backpack
      }()
      guard isInitialBackpackProvisioning || agents.agent(agentID) != nil else {
        throw WorldError.agentNotFound(agentID)
      }
    } else if case .holding(let agentID, _) = location {
      let isInitialProvisioning: Bool = {
        guard case .agentProvisioning(let provisioningAgentID, _) = request.reason else {
          return false
        }
        return provisioningAgentID == agentID
      }()
      guard isInitialProvisioning || agents.agent(agentID) != nil else {
        throw WorldError.agentNotFound(agentID)
      }
    }
    let result = try ObjectMaterializer().materialize(
      request: request,
      objectID: objectID,
      location: location,
      state: state,
      lock: lock
    )
    try graph.add(result.instance)
    append(
      operationID: request.operationID,
      event: .objectMaterialized(result.instance)
    )
    return result.instance
  }

  public mutating func relocate(
    _ command: ObjectRelocationCommand,
    operationID: OperationID
  ) throws {
    let operationID = try Self.requireOperationID(operationID)
    guard WorldModuleValidation.validIdentifier(command.objectID.rawValue) else {
      throw WorldError.invalidIdentifier
    }
    guard var instance = graph.instance(command.objectID) else {
      throw DomainError.objectNotFound(command.objectID)
    }
    guard instance.location == command.expectedCurrentLocation else {
      throw WorldError.locationConflict
    }
    guard instance.location.canRelocate(to: command.destination) else {
      throw DomainError.fixedBackpackAttachment
    }
    try instance.lineage.materializationPolicy.validateRelocation(
      from: instance.location,
      to: command.destination
    )
    if case .attachment(let agentID, _) = command.destination {
      guard agents.agent(agentID) != nil else {
        throw WorldError.agentNotFound(agentID)
      }
    } else if case .holding(let agentID, _) = command.destination {
      guard agents.agent(agentID) != nil else {
        throw WorldError.agentNotFound(agentID)
      }
    }
    try validateWorldLocation(command.destination)
    try Self.validateCustodyAuthority(command)
    let from = instance.location
    instance.location = command.destination
    instance.revision = instance.revision == UInt64.max ? UInt64.max : instance.revision + 1
    try graph.update(instance)
    if Self.isCustodyLocation(from) || Self.isCustodyLocation(instance.location) {
      guard let actingAgentID = command.actingAgentID else {
        throw WorldError.custodyAuthorityRequired
      }
      append(
        operationID: operationID,
        event: .custodyRelocated(
          objectID: instance.id,
          from: from,
          to: instance.location,
          resultingRevision: instance.revision,
          actingAgentID: actingAgentID
        )
      )
    } else {
      append(
        operationID: operationID,
        event: .objectRelocated(
          objectID: instance.id,
          from: from,
          to: instance.location,
          resultingRevision: instance.revision
        )
      )
    }
  }

  public func previewDeletion(of objectID: ObjectID) throws -> ObjectDeletionImpact {
    guard let root = graph.instance(objectID) else {
      throw DomainError.objectNotFound(objectID)
    }
    let objectIDs = deletionSubtree(rootedAt: root.id)
    let objects = objectIDs.compactMap(graph.instance)
    guard !objects.contains(where: { $0.location.isBackpackAttachment }) else {
      throw DomainError.fixedBackpackAttachment
    }
    let objectIDSet = Set(objectIDs)
    let custody = objects.compactMap { instance -> ObjectID? in
      switch instance.location {
      case .holding, .attachment: return instance.id
      case .space: return nil
      }
    }
    let bindings = agents.agents.values.flatMap { agent in
      agent.equipment.compactMap { role, equipmentID in
        objectIDSet.contains(equipmentID)
          ? ObjectDeletionBinding(agentID: agent.id, role: role, objectID: equipmentID)
          : nil
      }
    }
    return ObjectDeletionImpact(
      rootObjectID: root.id,
      objectIDs: objectIDs,
      usingObjectIDs: objectIDs.filter { using[$0] != nil },
      custodyObjectIDs: custody,
      equipmentBindings: bindings
    )
  }

  /// Applies an exact preview.  Confirmation timing and human interaction live
  /// in the Application layer; this reducer boundary only guarantees that the
  /// graph, Using state, equipment references, and events change together.
  public mutating func delete(
    _ impact: ObjectDeletionImpact,
    operationID: OperationID
  ) throws {
    let operationID = try Self.requireOperationID(operationID)
    guard WorldModuleValidation.validIdentifier(impact.rootObjectID.rawValue) else {
      throw WorldError.invalidIdentifier
    }
    guard try previewDeletion(of: impact.rootObjectID) == impact else {
      throw WorldError.deletionPreviewChanged
    }
    let objectIDs = Set(impact.objectIDs)
    let containerSpaceIDs = impact.objectIDs.flatMap { objectID in
      graph.containerSpaces(ownedBy: objectID).map(\.id)
    }
    agents.removeEquipment(objectIDs: objectIDs)
    for objectID in impact.objectIDs {
      using.removeValue(forKey: objectID)
      try graph.remove(objectID)
      append(operationID: operationID, event: .objectDeleted(objectID))
    }
    for spaceID in containerSpaceIDs.sorted(by: { $0.rawValue < $1.rawValue }) {
      try graph.removeSpace(spaceID)
    }
  }

  public mutating func setUsing(
    _ state: UsingState,
    for objectID: ObjectID,
    operationID: OperationID? = nil
  ) throws {
    let operationID = try Self.requireOperationID(
      operationID ?? defaultOperationID("using", objectID.rawValue)
    )
    guard graph.instance(objectID) != nil else { throw DomainError.objectNotFound(objectID) }
    try WorldValueValidation.validate(values: state.values)
    using[objectID] = state
    append(
      operationID: operationID,
      event: .usingStateSet(objectID: objectID, state: state)
    )
  }

  public mutating func register(
    _ agent: AgentRecord,
    operationID: OperationID? = nil
  ) {
    // The compatibility method intentionally cannot throw.  The strict
    // registerValidated API and every persistence/replay boundary reject the
    // same malformed record before it can become durable.
    let operationID = operationID ?? defaultOperationID("agent", agent.id.rawValue)
    agents.upsert(agent)
    append(
      operationID: operationID,
      event: .agentUpserted(agent)
    )
  }

  /// Throwing registration used by new application services.  The original
  /// non-throwing `register` API remains for source compatibility; persisted
  /// documents and replay always run the same complete validation below.
  public mutating func registerValidated(
    _ agent: AgentRecord,
    operationID: OperationID? = nil
  ) throws {
    let operationID = try Self.requireOperationID(
      operationID ?? defaultOperationID("agent", agent.id.rawValue)
    )
    var candidate = agents
    candidate.upsert(agent)
    try validateEquipmentBindings(in: candidate)
    agents = candidate
    append(operationID: operationID, event: .agentUpserted(agent))
  }

  /// Rebuilds the complete deterministic aggregate from its typed journal.
  /// The persisted snapshot may accelerate reads, but replay remains the
  /// authority check: spaces, Using state, and agent equipment must be
  /// reproducible just like concrete object materialization and relocation.
  public static func replay(
    id: WorldID,
    events: [WorldEventRecord]
  ) throws -> WorldAggregate {
    guard WorldModuleValidation.validIdentifier(id.rawValue) else {
      throw WorldError.invalidIdentifier
    }
    var replayed = WorldAggregate(id: id)
    for (offset, record) in events.enumerated() {
      guard record.sequence == UInt64(offset + 1) else {
        throw WorldError.invalidEventSequence
      }
      try replayed.validateEventRecord(record)
      try replayed.applyReplayed(record.event)
      replayed.events.append(record)
    }
    try replayed.validateInvariants()
    return replayed
  }

  public func pinnedReference(for objectID: ObjectID) -> PinnedObjectReference? {
    graph.instance(objectID).map { PinnedObjectReference(worldID: id, objectID: $0.id) }
  }

  private mutating func append(operationID: OperationID, event: WorldEvent) {
    let next = events.last.map { $0.sequence + 1 } ?? 1
    events.append(WorldEventRecord(sequence: next, operationID: operationID, event: event))
  }

  private func defaultOperationID(_ kind: String, _ subject: String) -> OperationID {
    OperationID("\(kind):\(subject):\(events.count + 1)")
  }

  private mutating func applyReplayed(_ event: WorldEvent) throws {
    switch event {
    case .spaceAdded(let space):
      try validateSpace(space)
      if case .container(let ownerID) = space.owner {
        guard graph.instance(ownerID) != nil else {
          throw WorldError.replayStateMismatch
        }
      }
      try graph.addSpace(space)
    case .objectMaterialized(let instance):
      try validateMaterializedInstance(instance, allowPendingProvisioningAgent: true)
      try graph.add(instance)
    case .usingStateSet(let objectID, let state):
      guard graph.instance(objectID) != nil else {
        throw WorldError.replayStateMismatch
      }
      try WorldValueValidation.validate(values: state.values)
      using[objectID] = state
    case .agentUpserted(let agent):
      var candidate = agents
      candidate.upsert(agent)
      try validateEquipmentBindings(in: candidate)
      agents = candidate
    case .objectRelocated(let objectID, let from, let to, let resultingRevision):
      guard Self.isWorldSpaceLocation(from), Self.isWorldSpaceLocation(to) else {
        throw WorldError.replayStateMismatch
      }
      try applyRelocation(
        objectID: objectID,
        from: from,
        to: to,
        resultingRevision: resultingRevision,
        actingAgentID: nil
      )
    case .custodyRelocated(
      let objectID,
      let from,
      let to,
      let resultingRevision,
      let actingAgentID
    ):
      guard Self.isCustodyLocation(from) || Self.isCustodyLocation(to) else {
        throw WorldError.replayStateMismatch
      }
      guard agents.agent(actingAgentID) != nil else {
        throw WorldError.agentNotFound(actingAgentID)
      }
      try Self.validateCustodyAuthority(
        from: from,
        to: to,
        actingAgentID: actingAgentID
      )
      try applyRelocation(
        objectID: objectID,
        from: from,
        to: to,
        resultingRevision: resultingRevision,
        actingAgentID: actingAgentID
      )
    case .objectDeleted(let objectID):
      guard let instance = graph.instance(objectID), !instance.location.isBackpackAttachment else {
        throw WorldError.replayStateMismatch
      }
      using.removeValue(forKey: objectID)
      agents.removeEquipment(objectIDs: [objectID])
      try graph.remove(objectID)
      try removeOrphanedEmptyContainerSpaces()
    }
  }

  private mutating func removeOrphanedEmptyContainerSpaces() throws {
    let removable = graph.spaces.values.filter { space in
      guard case .container(let ownerID) = space.owner else { return false }
      return graph.instance(ownerID) == nil && graph.instances(in: space.id).isEmpty
    }.map(\.id).sorted { $0.rawValue < $1.rawValue }
    for spaceID in removable { try graph.removeSpace(spaceID) }
  }

  private func validateReplayedState() throws {
    try validateInvariants()
  }

  private static func validateCustodyAuthority(
    _ command: ObjectRelocationCommand
  ) throws {
    try validateCustodyAuthority(
      from: command.expectedCurrentLocation,
      to: command.destination,
      actingAgentID: command.actingAgentID
    )
  }

  private static func validateCustodyAuthority(
    from: ObjectLocation,
    to: ObjectLocation,
    actingAgentID: AgentID?
  ) throws {
    let custodyAgents: [AgentID] = [from, to]
      .compactMap { location in
        switch location {
        case .holding(let agentID, _), .attachment(let agentID, _): return agentID
        case .space: return nil
        }
      }
    guard custodyAgents.allSatisfy({ $0 == actingAgentID }) else {
      throw WorldError.custodyAuthorityRequired
    }
  }

  /// Validates the complete value graph before it is persisted or compared
  /// with a replay.  Initial provisioning is staged in a value copy and can
  /// temporarily contain an unregistered agent; the public invariant is
  /// intentionally strict and is checked after the agent-upsert event.
  public func validateInvariants() throws {
    guard WorldModuleValidation.validIdentifier(id.rawValue) else {
      throw WorldError.invalidIdentifier
    }

    for space in graph.spaces.values {
      try validateSpace(space)
      if case .container(let ownerID) = space.owner {
        guard graph.instance(ownerID) != nil else {
          throw WorldError.replayStateMismatch
        }
      }
    }

    var custodyLocations = Set<String>()
    for instance in graph.instances.values {
      try validateMaterializedInstance(instance, allowPendingProvisioningAgent: false)
      switch instance.location {
      case .space:
        try validateWorldLocation(instance.location)
      case .holding(let agentID, let slot):
        guard agents.agent(agentID) != nil else {
          throw WorldError.agentNotFound(agentID)
        }
        guard custodyLocations.insert("holding\u{0}\(agentID.rawValue)\u{0}\(slot)").inserted else {
          throw WorldError.custodySlotOccupied
        }
      case .attachment(let agentID, let role):
        guard agents.agent(agentID) != nil else {
          throw WorldError.agentNotFound(agentID)
        }
        guard
          custodyLocations.insert("attachment\u{0}\(agentID.rawValue)\u{0}\(role.slug)").inserted
        else {
          throw WorldError.custodySlotOccupied
        }
      }
    }

    guard using.keys.allSatisfy({ graph.instance($0) != nil }) else {
      throw WorldError.replayStateMismatch
    }
    for state in using.values {
      try WorldValueValidation.validate(values: state.values)
    }
    try validateEquipmentBindings(in: agents)
  }

  private func validateSpace(_ space: Space) throws {
    guard WorldModuleValidation.validIdentifier(space.id.rawValue) else {
      throw WorldError.invalidIdentifier
    }
    switch space.owner {
    case .world(let worldID):
      guard worldID == id else { throw WorldError.wrongWorld }
    case .container(let ownerID):
      guard WorldModuleValidation.validIdentifier(ownerID.rawValue) else {
        throw WorldError.invalidIdentifier
      }
    }
  }

  private func validateWorldLocation(_ location: ObjectLocation) throws {
    guard case .space(let initialSpaceID, _) = location else { return }
    guard graph.space(initialSpaceID) != nil else {
      throw WorldError.spaceNotFound(initialSpaceID)
    }
    var cursor = initialSpaceID
    var visited = Set<SpaceID>()
    while let space = graph.space(cursor) {
      guard visited.insert(cursor).inserted else { throw WorldError.containerCycle }
      switch space.owner {
      case .world(let worldID):
        guard worldID == id else { throw WorldError.wrongWorld }
        return
      case .container(let ownerID):
        guard let owner = graph.instance(ownerID) else {
          throw DomainError.objectNotFound(ownerID)
        }
        guard case .space(let parentSpaceID, _) = owner.location else {
          // A container carried by an agent still owns a valid local space;
          // it simply has no world-space ancestor at this moment.
          return
        }
        cursor = parentSpaceID
      }
    }
    throw WorldError.spaceNotFound(cursor)
  }

  private func validateMaterializedInstance(
    _ instance: ObjectInstance,
    allowPendingProvisioningAgent: Bool
  ) throws {
    guard WorldModuleValidation.validIdentifier(instance.id.rawValue),
      instance.revision > 0,
      WorldModuleValidation.validIdentifier(instance.lineage.sourceID.rawValue),
      instance.lineage.sourceRevision > 0,
      WorldModuleValidation.validDefinition(instance.lineage.definition),
      WorldModuleValidation.validIdentifier(instance.lineage.definitionNode.rawValue),
      WorldModuleValidation.validOperationID(instance.lineage.materializationOperationID)
    else {
      throw WorldError.replayStateMismatch
    }
    try WorldValueValidation.validate(values: instance.state.values)
    try WorldValueValidation.validate(values: instance.state.privateValues)
    try instance.lineage.materializationPolicy.validate(
      reason: instance.lineage.reason,
      location: instance.location
    )

    switch instance.location {
    case .space:
      break
    case .holding(let agentID, _), .attachment(let agentID, _):
      let pendingAllowed: Bool = {
        guard allowPendingProvisioningAgent else { return false }
        guard case .agentProvisioning(let provisioningAgentID, _) = instance.lineage.reason else {
          return false
        }
        return provisioningAgentID == agentID
      }()
      guard pendingAllowed || agents.agent(agentID) != nil else {
        throw WorldError.agentNotFound(agentID)
      }
    }
  }

  private func validateEquipmentBindings(in registry: AgentRegistry) throws {
    var claimedObjectIDs = Set<ObjectID>()
    for agent in registry.agents.values {
      guard WorldModuleValidation.validIdentifier(agent.id.rawValue) else {
        throw WorldError.invalidIdentifier
      }
      for (role, objectID) in agent.equipment {
        guard WorldModuleValidation.validIdentifier(role.slug),
          WorldModuleValidation.validIdentifier(objectID.rawValue),
          claimedObjectIDs.insert(objectID).inserted,
          let instance = graph.instance(objectID)
        else {
          throw WorldError.replayStateMismatch
        }

        if case .backpack = role {
          guard instance.location == .attachment(agentID: agent.id, role: .backpack),
            instance.lineage.materializationPolicy == .fixedBackpackAttachment
          else { throw DomainError.fixedBackpackAttachment }
        }

        if case .agentProvisioning(
          let provisioningAgentID,
          let provisioningRole
        ) = instance.lineage.reason {
          guard provisioningAgentID == agent.id, provisioningRole == role else {
            throw WorldError.replayStateMismatch
          }
        }

        switch instance.location {
        case .holding(let holdingAgentID, _), .attachment(let holdingAgentID, _):
          guard holdingAgentID == agent.id else { throw WorldError.replayStateMismatch }
        case .space:
          break
        }
      }
    }

    for instance in graph.instances.values {
      switch instance.lineage.materializationPolicy {
      case .ordinary:
        break
      case .fixedAgentAttachment(let role):
        guard role == .backpack,
          case .agentProvisioning(let agentID, let provisioningRole) = instance.lineage.reason,
          provisioningRole == .backpack,
          instance.location == .attachment(agentID: agentID, role: .backpack),
          registry.agent(agentID)?.equipment[.backpack] == instance.id
        else { throw DomainError.fixedBackpackAttachment }
      }

      if case .agentProvisioning(let agentID, let role) = instance.lineage.reason {
        guard registry.agent(agentID)?.equipment[role] == instance.id else {
          throw WorldError.replayStateMismatch
        }
      }
    }
  }

  private func validateEventRecord(_ record: WorldEventRecord) throws {
    guard WorldModuleValidation.validOperationID(record.operationID) else {
      throw WorldError.invalidOperationID
    }
    switch record.event {
    case .spaceAdded(let space):
      try validateSpace(space)
      if case .container(let ownerID) = space.owner {
        guard WorldModuleValidation.validIdentifier(ownerID.rawValue) else {
          throw WorldError.invalidIdentifier
        }
      }
    case .objectMaterialized(let instance):
      guard instance.lineage.materializationOperationID == record.operationID else {
        throw WorldError.operationMismatch
      }
      try validateMaterializedInstance(instance, allowPendingProvisioningAgent: true)
    case .usingStateSet(let objectID, let state):
      guard WorldModuleValidation.validIdentifier(objectID.rawValue) else {
        throw WorldError.invalidIdentifier
      }
      try WorldValueValidation.validate(values: state.values)
    case .agentUpserted(let agent):
      guard WorldModuleValidation.validIdentifier(agent.id.rawValue) else {
        throw WorldError.invalidIdentifier
      }
      for (role, objectID) in agent.equipment {
        guard WorldModuleValidation.validIdentifier(role.slug),
          WorldModuleValidation.validIdentifier(objectID.rawValue)
        else { throw WorldError.invalidIdentifier }
      }
    case .objectRelocated(let objectID, let from, let to, let resultingRevision):
      guard WorldModuleValidation.validIdentifier(objectID.rawValue),
        resultingRevision > 0,
        Self.isWorldSpaceLocation(from),
        Self.isWorldSpaceLocation(to)
      else { throw WorldError.replayStateMismatch }
    case .custodyRelocated(
      let objectID,
      let from,
      let to,
      let resultingRevision,
      let actingAgentID
    ):
      guard WorldModuleValidation.validIdentifier(objectID.rawValue),
        WorldModuleValidation.validIdentifier(actingAgentID.rawValue),
        resultingRevision > 0,
        Self.isCustodyLocation(from) || Self.isCustodyLocation(to)
      else { throw WorldError.replayStateMismatch }
    case .objectDeleted(let objectID):
      guard WorldModuleValidation.validIdentifier(objectID.rawValue) else {
        throw WorldError.invalidIdentifier
      }
    }
  }

  private mutating func applyRelocation(
    objectID: ObjectID,
    from: ObjectLocation,
    to: ObjectLocation,
    resultingRevision: UInt64,
    actingAgentID: AgentID?
  ) throws {
    guard var instance = graph.instance(objectID), instance.location == from else {
      throw WorldError.replayStateMismatch
    }
    let expectedRevision =
      instance.revision == UInt64.max ? UInt64.max : instance.revision + 1
    guard resultingRevision == expectedRevision else {
      throw WorldError.replayStateMismatch
    }
    try instance.lineage.materializationPolicy.validateRelocation(from: from, to: to)
    try validateWorldLocation(to)
    if case .attachment(let agentID, _) = to {
      guard agents.agent(agentID) != nil else { throw WorldError.agentNotFound(agentID) }
    } else if case .holding(let agentID, _) = to {
      guard agents.agent(agentID) != nil else { throw WorldError.agentNotFound(agentID) }
    }
    if Self.isCustodyLocation(from) || Self.isCustodyLocation(to) {
      try Self.validateCustodyAuthority(from: from, to: to, actingAgentID: actingAgentID)
    }
    instance.location = to
    instance.revision = resultingRevision
    try graph.update(instance)
  }

  private static func isCustodyLocation(_ location: ObjectLocation) -> Bool {
    switch location {
    case .holding, .attachment: return true
    case .space: return false
    }
  }

  private static func isWorldSpaceLocation(_ location: ObjectLocation) -> Bool {
    if case .space = location { return true }
    return false
  }

  private static func validateMaterializationRequest(
    _ request: ObjectMaterializationRequest
  ) throws {
    guard WorldModuleValidation.validOperationID(request.operationID),
      WorldModuleValidation.validIdentifier(request.worldID.rawValue),
      WorldModuleValidation.validIdentifier(request.sourceID.rawValue),
      request.sourceRevision > 0,
      WorldModuleValidation.validDefinition(request.definition),
      WorldModuleValidation.validIdentifier(request.rootNode.rawValue)
    else { throw WorldError.replayStateMismatch }
  }

  private static func requireOperationID(_ operationID: OperationID) throws -> OperationID {
    guard WorldModuleValidation.validOperationID(operationID) else {
      throw WorldError.invalidOperationID
    }
    return operationID
  }

  private func deletionSubtree(rootedAt rootID: ObjectID) -> [ObjectID] {
    var visited = Set<ObjectID>()
    var pending = [rootID]
    while let current = pending.popLast() {
      guard visited.insert(current).inserted else { continue }
      let children = graph.containerSpaces(ownedBy: current).flatMap { space in
        graph.instances(in: space.id).map(\.id)
      }
      pending.append(contentsOf: children)
    }
    return visited.sorted { $0.rawValue < $1.rawValue }
  }
}

public enum WorldError: Error, Equatable, Sendable {
  case wrongWorld
  case invalidIdentifier
  case invalidOperationID
  case operationMismatch
  case invalidSourceRevision
  case invalidDefinitionNode
  case duplicateSpace(SpaceID)
  case spaceNotFound(SpaceID)
  case spaceNotEmpty(SpaceID)
  case spaceOwnerConflict(SpaceID)
  case locationConflict
  case deletionPreviewChanged
  case invalidHoldingSlot
  case custodySlotOccupied
  case custodyAuthorityRequired
  case agentNotFound(AgentID)
  case containerCycle
  case invalidEventSequence
  case invalidObjectValue
  case replayStateMismatch
}

/// Shared validation used by every modular write boundary.  `ObjectValue`
/// itself lives in Domain and remains usable by other domains; World refuses
/// to persist a non-canonical value in Using, object state, or a journal event.
enum WorldValueValidation {
  static func validate(values: [String: ObjectValue]) throws {
    guard values.count <= 4_096,
      values.keys.allSatisfy({ !$0.isEmpty && $0.count <= 256 })
    else { throw WorldError.invalidObjectValue }
    for value in values.values { try value.validate() }
  }
}

enum WorldModuleValidation {
  static func validIdentifier(_ value: String) -> Bool {
    !value.isEmpty && value.count <= 512
      && !value.contains(where: { $0 == "\n" || $0 == "\r" })
  }

  static func validOperationID(_ operationID: OperationID) -> Bool {
    let value = operationID.rawValue
    return validIdentifier(value) && value.count <= 128
      && !value.contains(where: { $0.isWhitespace })
  }

  static func validDefinition(_ definition: ObjectDefinitionReference) -> Bool {
    validIdentifier(definition.id.rawValue)
      && validIdentifier(definition.contentHash.rawValue)
  }
}

/// Stateless reducer facade used by Persistence and characterization tests.
/// Keeping replay in `MikroKhorosWorld` prevents a repository codec from
/// inventing product semantics while still giving hosts a narrow API.
public struct WorldReducer: Sendable {
  public init() {}

  public func replay(
    worldID: WorldID,
    events: [WorldEventRecord]
  ) throws -> WorldAggregate {
    try WorldAggregate.replay(id: worldID, events: events)
  }
}
