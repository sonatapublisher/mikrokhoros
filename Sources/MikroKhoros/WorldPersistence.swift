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

/// ObjectLocationIndex walks a graph depth derived from the runtime action
/// depth.  Keep the multiplication checked: persisted configuration is
/// untrusted input and `Int.max * 64` must fail closed instead of trapping
/// before the world can report a persistence error.
private func worldLocationIndexDepth(_ maximumObjectInvocationDepth: Int) throws -> Int {
  let (depth, overflow) = maximumObjectInvocationDepth.multipliedReportingOverflow(by: 64)
  guard !overflow, depth > 0 else {
    throw MikroKhorosError.persistence(
      "maximum object invocation depth cannot produce a valid location-index depth"
    )
  }
  return depth
}

private struct WorldPersistenceCodingKey: CodingKey {
  let stringValue: String
  let intValue: Int? = nil

  init?(stringValue: String) { self.stringValue = stringValue }
  init?(intValue: Int) { return nil }
}

func rejectUnknownWorldFields(
  _ decoder: Decoder,
  allowed: Set<String>,
  context: String
) throws {
  let container = try decoder.container(keyedBy: WorldPersistenceCodingKey.self)
  guard container.allKeys.first(where: { !allowed.contains($0.stringValue) }) == nil else {
    throw MikroKhorosError.persistence("\(context) contains an unknown field")
  }
}

private func validateWorldEnvelopeText(
  _ value: String,
  label: String,
  maximumCharacters: Int = 256,
  allowEmpty: Bool = false
) throws {
  guard allowEmpty || !value.isEmpty, value.count <= maximumCharacters,
    !value.contains(where: { $0.isNewline })
  else {
    throw MikroKhorosError.persistence("operation envelope \(label) is invalid")
  }
}

/// Schema 9 made materialization evidence mandatory for every persisted
/// concrete object.  `ObjectLineage` keeps a compatibility decoder for
/// schema 7/8, where these keys did not exist, so the WorldDocument decoder
/// performs this small raw-shape check before decoding current documents.
/// This prevents a schema-9 event with a silently omitted reason/operation
/// from being upgraded by the compatibility defaults and then accepted as a
/// newly-authorized deployment.
func validateCurrentMaterializationEvidence(
  _ value: JSONValue,
  context: String
) throws {
  func validateLineageShape(_ value: JSONValue, context: String) throws {
    guard case .object(let lineage) = value else {
      throw MikroKhorosError.persistence(
        "\(context) contains a malformed materialization lineage"
      )
    }
    let required = [
      "definitionID", "definitionNodeKey", "materializationOperationID",
      "materializationReason",
    ]
    guard
      required.allSatisfy({ key in
        guard let field = lineage[key] else { return false }
        if case .null = field { return false }
        return true
      })
    else {
      throw MikroKhorosError.persistence(
        "\(context) omits required schema-9 materialization evidence"
      )
    }
  }

  switch value {
  case .array(let values):
    for (index, value) in values.enumerated() {
      try validateCurrentMaterializationEvidence(
        value,
        context: "\(context)[\(index)]"
      )
    }
  case .object(let fields):
    if let lineageValue = fields["lineage"] {
      try validateLineageShape(lineageValue, context: "\(context).lineage")
    }
    if let equipmentValue = fields["equipmentLineage"] {
      guard case .object(let equipment) = equipmentValue else {
        throw MikroKhorosError.persistence(
          "\(context).equipmentLineage is malformed"
        )
      }
      for role in ["backpack", "wallet", "eye", "scratchpad", "messenger", "calculator"] {
        guard let lineageValue = equipment[role] else {
          throw MikroKhorosError.persistence(
            "\(context).equipmentLineage omits the \(role) materialization"
          )
        }
        try validateLineageShape(
          lineageValue,
          context: "\(context).equipmentLineage.\(role)"
        )
      }
    }
    for (key, value) in fields {
      try validateCurrentMaterializationEvidence(value, context: "\(context).\(key)")
    }
  case .string, .number, .bool, .null:
    break
  }
}

/// Owned children are nodes in the same immutable definition/materialization
/// graph as their root.  They share the source, artifact, revision,
/// deployment, and operation identities; only the stable definition node key
/// differs.  Keeping this derivation here makes replay independent of the
/// mutable Inventory record while still allowing a child to be addressed as a
/// concrete object in the world index.
private func lineageForDefinitionNode(_ root: ObjectLineage, nodeKey: String) -> ObjectLineage {
  ObjectLineage(
    packageID: root.packageID,
    packageVersion: root.packageVersion,
    packageHash: root.packageHash,
    inventoryObjectID: root.inventoryObjectID,
    inventoryRevision: root.inventoryRevision,
    deploymentID: root.deploymentID,
    restockRuleID: root.restockRuleID,
    worldTemplate: root.worldTemplate,
    definitionID: root.definitionID,
    definitionNodeKey: nodeKey,
    materializationOperationID: root.materializationOperationID,
    materializationReason: root.materializationReason,
    provisioning: root.provisioning
  )
}

/// Generated children (for example an Objective Board entry or a Library
/// document) are materialized by a typed world operation rather than by a
/// package deployment.  They still carry the exact source/definition tuple of
/// their owning object, but receive their own node and operation identities so
/// a source-less constructor cannot become a persisted object by accident.
private func lineageForGeneratedChild(
  parent: MikroObject,
  objectID: String,
  nodeKey: String,
  actionID: String
) throws -> ObjectLineage {
  guard let parentLineage = parent.lineage,
    InventoryIdentity.isValid(objectID),
    !nodeKey.isEmpty,
    !actionID.isEmpty
  else {
    throw MikroKhorosError.persistence(
      "a generated object requires a verified materialization parent"
    )
  }
  return ObjectLineage(
    packageID: parentLineage.packageID,
    packageVersion: parentLineage.packageVersion,
    packageHash: parentLineage.packageHash,
    inventoryObjectID: parentLineage.inventoryObjectID,
    inventoryRevision: parentLineage.inventoryRevision,
    // Generated children are not deployment roots.  Their object identity is
    // nevertheless a stable materialization identity for legacy snapshot
    // compatibility and remains unique per generated object.
    deploymentID: objectID,
    definitionID: parentLineage.definitionID,
    definitionNodeKey: nodeKey,
    materializationOperationID: objectID,
    materializationReason: .objectOperation(
      parentObjectID: parent.hash,
      actionID: actionID
    ),
    provisioning: ObjectProvisioningMetadata(
      scope: .worldDirect,
      sourceObjectID: parentLineage.inventoryObjectID,
      sourceWorldID: parent.parentSpace?.owner.hash,
      operationID: objectID
    )
  )
}

/// Validate the durable portion of an owned-node deployment before an adapter
/// is allowed to materialize it.  `localID` is the legacy snapshot spelling
/// for the immutable definition node key; keeping the check here means old
/// snapshots remain codec-compatible while new replay still rejects a forged
/// node/definition/parent combination.
private func validateOwnedDeploymentSnapshot(_ snapshot: ObjectDeploymentSnapshot) throws {
  guard InventoryIdentity.isValid(snapshot.objectID),
    snapshot.lineage.definitionID == snapshot.manifest.id,
    snapshot.lineage.definitionNodeKey == "root"
  else {
    throw MikroKhorosError.persistence(
      "deployment snapshot root has an invalid definition node identity"
    )
  }

  let declarations = Dictionary(grouping: snapshot.manifest.ownedObjects, by: \.id)
  let stored = Dictionary(grouping: snapshot.ownedObjects, by: \.localID)
  guard declarations.values.allSatisfy({ $0.count == 1 }),
    stored.values.allSatisfy({ $0.count == 1 }),
    Set(declarations.keys) == Set(stored.keys)
  else {
    throw MikroKhorosError.persistence(
      "deployment snapshot owned-object definitions are not a unique exact graph"
    )
  }

  for entry in snapshot.ownedObjects {
    guard let declaration = declarations[entry.localID]?.first,
      InventoryIdentity.isValid(entry.objectID),
      entry.objectID != snapshot.objectID,
      entry.definition == declaration.object,
      entry.parentObjectID
        == (declaration.parent == "root"
          ? snapshot.objectID
          : stored[declaration.parent]?.first?.objectID)
    else {
      throw MikroKhorosError.persistence(
        "deployment snapshot owned object has an invalid node, definition, or parent"
      )
    }
  }
}

/// User Workspace is the one first-party definition whose runtime materializes
/// a live, host-backed projection below the root.  Those entries are not
/// declared `ownedObjects` in the package manifest: they are the deterministic
/// topology captured in the root's private state.  Keep that distinction
/// explicit so the exact owned-node validator does not mistake a valid file or
/// folder projection for an undeclared package child.
private func userWorkspaceProjectionRecords(
  _ topology: JSONValue?
) throws -> [ProjectedEntryRecord] {
  guard let values = topology?.arrayValue else { return [] }
  let records = try values.map(ProjectedEntryRecord.init(json:))
  guard Set(records.map(\.id)).count == records.count else {
    throw MikroKhorosError.persistence(
      "user-workspace deployment topology contains duplicate object identities"
    )
  }
  return records
}

private func userWorkspaceProjectionType(
  _ kind: ProjectedEntryRecord.Kind
) -> String {
  switch kind {
  case .folder: return "user-folder.object"
  case .file: return "user-file.object"
  case .link: return "filesystem-link.object"
  }
}

/// Schema 7/8 lineages predate the explicit materialization-reason field.  A
/// decoded lineage used to fall back to `.deployment`, which made a migrated
/// object indistinguishable from a newly-created object and allowed a legacy
/// record to be mistaken for current authority.  Migration is deterministic:
/// preserve every identity and snapshot field, and only replace that missing
/// reason with the explicit compatibility evidence.
private func legacyMigrationLineage(_ lineage: ObjectLineage) -> ObjectLineage {
  guard lineage.materializationReason == .deployment else { return lineage }
  return ObjectLineage(
    packageID: lineage.packageID,
    packageVersion: lineage.packageVersion,
    packageHash: lineage.packageHash,
    inventoryObjectID: lineage.inventoryObjectID,
    inventoryRevision: lineage.inventoryRevision,
    deploymentID: lineage.deploymentID,
    restockRuleID: lineage.restockRuleID,
    worldTemplate: lineage.worldTemplate,
    definitionID: lineage.definitionID,
    definitionNodeKey: lineage.definitionNodeKey,
    materializationOperationID: lineage.materializationOperationID,
    materializationReason: .legacyMigration,
    provisioning: lineage.provisioning
  )
}

private func legacyMigrationDeployment(
  _ deployment: ObjectDeploymentRecord
) -> ObjectDeploymentRecord {
  let snapshot = deployment.snapshot
  let migratedLineage = legacyMigrationLineage(snapshot.lineage)
  guard migratedLineage != snapshot.lineage else { return deployment }
  return ObjectDeploymentRecord(
    snapshot: ObjectDeploymentSnapshot(
      manifest: snapshot.manifest,
      runtimeAdapterID: snapshot.runtimeAdapterID,
      runtimeAdapterVersion: snapshot.runtimeAdapterVersion,
      objectID: snapshot.objectID,
      name: snapshot.name,
      configuration: snapshot.configuration,
      credentialHandles: snapshot.credentialHandles,
      privateState: snapshot.privateState,
      currentDurability: snapshot.currentDurability,
      instanceRevision: snapshot.instanceRevision,
      pickupLock: snapshot.pickupLock,
      capturedCapabilities: snapshot.capturedCapabilities,
      lineage: migratedLineage,
      ownedObjects: snapshot.ownedObjects
    ),
    destinationObjectID: deployment.destinationObjectID,
    requestedCoordinate: deployment.requestedCoordinate,
    actualCoordinate: deployment.actualCoordinate,
    adapted: deployment.adapted
  )
}

private func legacyMigrationApplication(
  _ application: WorldTemplateApplicationRecord
) -> WorldTemplateApplicationRecord {
  WorldTemplateApplicationRecord(
    id: application.id,
    templateID: application.templateID,
    templateVersion: application.templateVersion,
    templateContentHash: application.templateContentHash,
    appliedAt: application.appliedAt,
    deployments: application.deployments.map(legacyMigrationDeployment),
    inactiveRootObjectIDs: application.inactiveRootObjectIDs
  )
}

private func legacyMigrationRepair(
  _ repair: WorldTemplateRepairRecord
) -> WorldTemplateRepairRecord {
  WorldTemplateRepairRecord(
    applicationID: repair.applicationID,
    deployments: repair.deployments.map(legacyMigrationDeployment),
    repairedAt: repair.repairedAt
  )
}

private func legacyMigrationEvent(_ event: WorldEvent) -> WorldEvent {
  switch event {
  case .objectDeployed(let deployment):
    return .objectDeployed(record: legacyMigrationDeployment(deployment))
  case .worldTemplateApplied(let application):
    return .worldTemplateApplied(record: legacyMigrationApplication(application))
  case .worldTemplateComponentsRepaired(let repair):
    return .worldTemplateComponentsRepaired(record: legacyMigrationRepair(repair))
  default:
    return event
  }
}

/// Durable materialization lineage for the six objects created by an agent's
/// lifecycle.  These are ordinary object instances with a lifecycle reason;
/// they are not a second kind of world object.  Keeping the six roles typed
/// prevents a persisted record from silently dropping (or inventing) one of
/// the fixed equipment identities.
public struct AgentEquipmentLineage: Codable, Equatable, Sendable {
  public let backpack: ObjectLineage
  public let wallet: ObjectLineage
  public let eye: ObjectLineage
  public let scratchpad: ObjectLineage
  public let messenger: ObjectLineage
  public let calculator: ObjectLineage

  public init(
    backpack: ObjectLineage,
    wallet: ObjectLineage,
    eye: ObjectLineage,
    scratchpad: ObjectLineage,
    messenger: ObjectLineage,
    calculator: ObjectLineage
  ) {
    self.backpack = backpack
    self.wallet = wallet
    self.eye = eye
    self.scratchpad = scratchpad
    self.messenger = messenger
    self.calculator = calculator
  }

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case backpack, wallet, eye, scratchpad, messenger, calculator
  }

  public init(from decoder: Decoder) throws {
    try rejectUnknownWorldFields(
      decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue)),
      context: "agent equipment lineage"
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      backpack: try container.decode(ObjectLineage.self, forKey: .backpack),
      wallet: try container.decode(ObjectLineage.self, forKey: .wallet),
      eye: try container.decode(ObjectLineage.self, forKey: .eye),
      scratchpad: try container.decode(ObjectLineage.self, forKey: .scratchpad),
      messenger: try container.decode(ObjectLineage.self, forKey: .messenger),
      calculator: try container.decode(ObjectLineage.self, forKey: .calculator)
    )
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(backpack, forKey: .backpack)
    try container.encode(wallet, forKey: .wallet)
    try container.encode(eye, forKey: .eye)
    try container.encode(scratchpad, forKey: .scratchpad)
    try container.encode(messenger, forKey: .messenger)
    try container.encode(calculator, forKey: .calculator)
  }

  fileprivate func lineage(for role: String) -> ObjectLineage? {
    switch role {
    case "backpack": return backpack
    case "wallet": return wallet
    case "eye": return eye
    case "scratchpad": return scratchpad
    case "messenger": return messenger
    case "calculator": return calculator
    default: return nil
    }
  }
}

private let agentEquipmentPackageIDs: [(role: String, packageID: String)] = [
  ("backpack", FirstPartyPackageID.backpack),
  ("wallet", FirstPartyPackageID.wallet),
  ("eye", FirstPartyPackageID.eye),
  ("scratchpad", FirstPartyPackageID.scratchpad),
  ("messenger", FirstPartyPackageID.messenger),
  ("calculator", FirstPartyPackageID.calculator),
]

private func stableAgentEquipmentIdentity(
  agentID: String,
  worldID: String,
  role: String,
  kind: String,
  objectID: String? = nil
) -> String {
  let suffix = objectID.map { "\u{0}\($0)" } ?? ""
  return String(
    SHA256Digest.hex(
      Data(
        "org.mikrokhoros.agent-equipment\u{0}\(kind)\u{0}\(worldID)\u{0}\(agentID)\u{0}\(role)\(suffix)"
          .utf8
      )
    ).prefix(32)
  )
}

private func makeAgentEquipmentLineage(
  agentID: String,
  genesis: AgentGenesisIDs,
  worldID: String,
  inventory: InventoryStore?,
  legacyMigration: Bool
) throws -> AgentEquipmentLineage {
  let objectIDs: [String: String] = [
    "backpack": genesis.backpack,
    "wallet": genesis.wallet,
    "eye": genesis.eye,
    "scratchpad": genesis.scratchpad,
    "messenger": genesis.messenger,
    "calculator": genesis.calculator,
  ]

  func make(role: String, packageID: String) throws -> ObjectLineage {
    let manifest = try FirstPartyPackageCatalog.manifest(named: packageID)
    let sourceID = FirstPartyPackageCatalog.builtInSourceID(for: packageID)
    let sourceRevision =
      inventory?.allInventoryObjects(includeDeleted: true).first(where: {
        !$0.deleted && $0.id == sourceID
          && $0.packageID == packageID
          && $0.packageVersion == manifest.version
      })?.revision ?? 1
    let operationID = stableAgentEquipmentIdentity(
      agentID: agentID,
      worldID: worldID,
      role: role,
      kind: "materialization"
    )
    let objectID = objectIDs[role]!
    return ObjectLineage(
      packageID: packageID,
      packageVersion: manifest.version,
      packageHash: try FirstPartyPackageCatalog.contentHash(named: packageID),
      inventoryObjectID: sourceID,
      inventoryRevision: max(1, sourceRevision),
      deploymentID: stableAgentEquipmentIdentity(
        agentID: agentID,
        worldID: worldID,
        role: role,
        kind: "deployment",
        objectID: objectID
      ),
      definitionID: packageID,
      definitionNodeKey: "root",
      materializationOperationID: operationID,
      materializationReason: legacyMigration
        ? .legacyMigration
        : .agentProvisioning(agentID: agentID, role: role),
      provisioning: ObjectProvisioningMetadata(
        scope: .agentGenesis,
        sourceObjectID: sourceID,
        sourceWorldID: worldID,
        operationID: operationID
      )
    )
  }

  return AgentEquipmentLineage(
    backpack: try make(role: "backpack", packageID: FirstPartyPackageID.backpack),
    wallet: try make(role: "wallet", packageID: FirstPartyPackageID.wallet),
    eye: try make(role: "eye", packageID: FirstPartyPackageID.eye),
    scratchpad: try make(role: "scratchpad", packageID: FirstPartyPackageID.scratchpad),
    messenger: try make(role: "messenger", packageID: FirstPartyPackageID.messenger),
    calculator: try make(role: "calculator", packageID: FirstPartyPackageID.calculator)
  )
}

private func validateAgentEquipmentLineage(
  _ equipment: AgentEquipmentLineage,
  agentID: String,
  genesis: AgentGenesisIDs,
  worldID: String
) throws {
  let objectIDs: [String: String] = [
    "backpack": genesis.backpack,
    "wallet": genesis.wallet,
    "eye": genesis.eye,
    "scratchpad": genesis.scratchpad,
    "messenger": genesis.messenger,
    "calculator": genesis.calculator,
  ]
  guard Set(objectIDs.values).count == agentEquipmentPackageIDs.count,
    objectIDs.values.allSatisfy(InventoryIdentity.isValid)
  else {
    throw MikroKhorosError.persistence("agent genesis equipment identities are invalid")
  }
  let values: [(role: String, packageID: String, lineage: ObjectLineage)] = [
    ("backpack", FirstPartyPackageID.backpack, equipment.backpack),
    ("wallet", FirstPartyPackageID.wallet, equipment.wallet),
    ("eye", FirstPartyPackageID.eye, equipment.eye),
    ("scratchpad", FirstPartyPackageID.scratchpad, equipment.scratchpad),
    ("messenger", FirstPartyPackageID.messenger, equipment.messenger),
    ("calculator", FirstPartyPackageID.calculator, equipment.calculator),
  ]
  var deploymentIDs = Set<String>()
  var operationIDs = Set<String>()
  for value in values {
    let manifest = try FirstPartyPackageCatalog.manifest(named: value.packageID)
    let sourceID = FirstPartyPackageCatalog.builtInSourceID(for: value.packageID)
    let canonicalHash = try FirstPartyPackageCatalog.contentHash(named: value.packageID)
    let lineage = value.lineage
    let exactPackageIdentity: (version: String, hash: String)
    if value.packageID == FirstPartyPackageID.messenger,
      lineage.packageVersion == "1.0.0",
      lineage.packageHash == (try FirstPartyPackageCatalog.legacyMessengerV1ContentHash())
    {
      // Existing schema-9 worlds can already contain exact Messenger 1.0
      // equipment lineage. The Human Using 1.1 contract is a trusted runtime
      // overlay; it must not rewrite the immutable retained artifact or make
      // an otherwise valid agent unloadable.
      exactPackageIdentity = (
        version: "1.0.0",
        hash: try FirstPartyPackageCatalog.legacyMessengerV1ContentHash()
      )
    } else {
      exactPackageIdentity = (version: manifest.version, hash: canonicalHash)
    }
    guard
      lineage.packageID == value.packageID,
      lineage.packageVersion == exactPackageIdentity.version,
      lineage.packageHash == exactPackageIdentity.hash,
      lineage.inventoryObjectID == sourceID,
      lineage.inventoryRevision > 0,
      InventoryIdentity.isValid(lineage.deploymentID),
      lineage.deploymentID
        == stableAgentEquipmentIdentity(
          agentID: agentID,
          worldID: worldID,
          role: value.role,
          kind: "deployment",
          objectID: objectIDs[value.role]!
        ),
      deploymentIDs.insert(lineage.deploymentID).inserted,
      InventoryIdentity.isValid(lineage.materializationOperationID),
      lineage.materializationOperationID
        == stableAgentEquipmentIdentity(
          agentID: agentID,
          worldID: worldID,
          role: value.role,
          kind: "materialization"
        ),
      operationIDs.insert(lineage.materializationOperationID).inserted,
      lineage.restockRuleID == nil,
      lineage.worldTemplate == nil,
      lineage.definitionID == value.packageID,
      lineage.definitionNodeKey == "root",
      let provisioning = lineage.provisioning,
      provisioning.scope == .agentGenesis,
      provisioning.sourceObjectID == sourceID,
      provisioning.sourceWorldID == worldID,
      provisioning.operationID == lineage.materializationOperationID
    else {
      throw MikroKhorosError.persistence(
        "agent equipment lineage is not an exact trusted source projection "
          + "(agent \(agentID), role \(value.role))"
      )
    }
    switch lineage.materializationReason {
    case .agentProvisioning(let materializedAgentID, let materializedRole):
      guard materializedAgentID == agentID, materializedRole == value.role else {
        throw MikroKhorosError.persistence(
          "agent equipment materialization reason does not match its agent "
            + "(agent \(agentID), role \(value.role))"
        )
      }
    case .legacyMigration:
      break
    default:
      throw MikroKhorosError.persistence(
        "agent equipment lineage has an invalid materialization reason "
          + "(agent \(agentID), role \(value.role))"
      )
    }
  }
}

public struct WorldAgentRecord: Codable, Equatable, Sendable {
  public let id: String
  public let name: String
  public let maximumActionsPerResponse: Int
  public let genesis: AgentGenesisIDs
  public let initialProfile: AIProfile?
  /// Required in schema 9.  It remains optional at this leaf so the parent
  /// WorldDocument decoder can distinguish and migrate schema 7/8 records.
  public let equipmentLineage: AgentEquipmentLineage?

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case id, name, maximumActionsPerResponse, genesis, initialProfile, equipmentLineage
  }

  public init(
    id: String,
    name: String,
    maximumActionsPerResponse: Int,
    genesis: AgentGenesisIDs,
    initialProfile: AIProfile? = nil,
    equipmentLineage: AgentEquipmentLineage? = nil
  ) {
    self.id = id
    self.name = name
    self.maximumActionsPerResponse = maximumActionsPerResponse
    self.genesis = genesis
    self.initialProfile = initialProfile
    self.equipmentLineage = equipmentLineage
  }

  public init(from decoder: Decoder) throws {
    try rejectUnknownWorldFields(
      decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue)),
      context: "world agent record"
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.id = try container.decode(String.self, forKey: .id)
    self.name = try container.decode(String.self, forKey: .name)
    self.maximumActionsPerResponse = try container.decode(
      Int.self,
      forKey: .maximumActionsPerResponse
    )
    let genesisDecoder = try container.superDecoder(forKey: .genesis)
    try rejectUnknownWorldFields(
      genesisDecoder,
      allowed: ["backpack", "wallet", "eye", "scratchpad", "messenger", "calculator"],
      context: "agent genesis record"
    )
    self.genesis = try AgentGenesisIDs(from: genesisDecoder)
    self.initialProfile = try container.decodeIfPresent(AIProfile.self, forKey: .initialProfile)
    self.equipmentLineage = try container.decodeIfPresent(
      AgentEquipmentLineage.self,
      forKey: .equipmentLineage
    )
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(id, forKey: .id)
    try container.encode(name, forKey: .name)
    try container.encode(maximumActionsPerResponse, forKey: .maximumActionsPerResponse)
    try container.encode(genesis, forKey: .genesis)
    try container.encodeIfPresent(initialProfile, forKey: .initialProfile)
    try container.encodeIfPresent(equipmentLineage, forKey: .equipmentLineage)
  }

  fileprivate func withEquipmentLineage(_ lineage: AgentEquipmentLineage) -> Self {
    Self(
      id: id,
      name: name,
      maximumActionsPerResponse: maximumActionsPerResponse,
      genesis: genesis,
      initialProfile: initialProfile,
      equipmentLineage: lineage
    )
  }
}

public struct AthenaNoticeDelivery: Codable, Equatable, Sendable {
  public let messengerID: String
  public let messageID: String
  public let body: String
  public let timestamp: Date

  public init(
    messengerID: String,
    messageID: String,
    body: String,
    timestamp: Date
  ) {
    self.messengerID = messengerID
    self.messageID = messageID
    self.body = body
    self.timestamp = timestamp
  }
}

public struct WorldObjectMutation: Codable, Equatable, Sendable {
  public let objectID: String
  public let operation: String
  public let priorRevision: Int?
  public let nextRevision: Int?

  public init(
    objectID: String,
    operation: String,
    priorRevision: Int? = nil,
    nextRevision: Int? = nil
  ) {
    self.objectID = objectID
    self.operation = operation
    self.priorRevision = priorRevision
    self.nextRevision = nextRevision
  }

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case objectID, operation, priorRevision, nextRevision
  }

  public init(from decoder: Decoder) throws {
    try rejectUnknownWorldFields(
      decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue)),
      context: "world object mutation"
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.objectID = try container.decode(String.self, forKey: .objectID)
    self.operation = try container.decode(String.self, forKey: .operation)
    self.priorRevision = try container.decodeIfPresent(Int.self, forKey: .priorRevision)
    self.nextRevision = try container.decodeIfPresent(Int.self, forKey: .nextRevision)
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(objectID, forKey: .objectID)
    try container.encode(operation, forKey: .operation)
    try container.encodeIfPresent(priorRevision, forKey: .priorRevision)
    try container.encodeIfPresent(nextRevision, forKey: .nextRevision)
  }
}

public struct WorldOperationReceipt: Codable, Equatable, Sendable {
  public let id: String
  public let kind: String
  public let value: String

  public init(id: String, kind: String, value: String = "") {
    self.id = id
    self.kind = kind
    self.value = value
  }

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case id, kind, value
  }

  public init(from decoder: Decoder) throws {
    try rejectUnknownWorldFields(
      decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue)),
      context: "world operation receipt"
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.id = try container.decode(String.self, forKey: .id)
    self.kind = try container.decode(String.self, forKey: .kind)
    self.value = try container.decode(String.self, forKey: .value)
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(id, forKey: .id)
    try container.encode(kind, forKey: .kind)
    try container.encode(value, forKey: .value)
  }
}

public struct WorldUnreadRecord: Codable, Equatable, Sendable {
  public let eventID: String
  /// Informational bearer at the time the event was signed. The Wallet is the
  /// durable source queue; this value is never used as its authority and is
  /// nil for an ownerless wallet.
  public let agentID: String?
  public let sourceID: String
  public let sourceType: String
  public let timestamp: Date
  public let priority: String?
  public let title: String
  public let body: String

  public init(
    eventID: String,
    agentID: String? = nil,
    sourceID: String,
    sourceType: String = "wallet.object",
    timestamp: Date = Date(timeIntervalSince1970: 0),
    priority: String? = nil,
    title: String = "Wallet update",
    body: String = ""
  ) {
    self.eventID = eventID
    self.agentID = agentID
    self.sourceID = sourceID
    self.sourceType = sourceType
    self.timestamp = timestamp
    self.priority = priority
    self.title = title
    self.body = body
  }

  public init(agentID: String? = nil, event: AgentBroadcastEvent) {
    self.init(
      eventID: event.id,
      agentID: agentID,
      sourceID: event.sourceID,
      sourceType: event.sourceType,
      timestamp: event.timestamp,
      priority: event.priority,
      title: event.title,
      body: event.body
    )
  }

  public var event: AgentBroadcastEvent {
    AgentBroadcastEvent(
      id: eventID,
      timestamp: timestamp,
      sourceID: sourceID,
      sourceType: sourceType,
      priority: priority,
      title: title,
      body: body
    )
  }

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case eventID, agentID, sourceID, sourceType, timestamp, priority, title, body
  }

  public init(from decoder: Decoder) throws {
    try rejectUnknownWorldFields(
      decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue)),
      context: "world unread record"
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.eventID = try container.decode(String.self, forKey: .eventID)
    self.agentID = try container.decodeIfPresent(String.self, forKey: .agentID)
    self.sourceID = try container.decode(String.self, forKey: .sourceID)
    self.sourceType = try container.decode(String.self, forKey: .sourceType)
    self.timestamp = try container.decode(Date.self, forKey: .timestamp)
    self.priority = try container.decodeIfPresent(String.self, forKey: .priority)
    self.title = try container.decode(String.self, forKey: .title)
    self.body = try container.decode(String.self, forKey: .body)
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(eventID, forKey: .eventID)
    try container.encodeIfPresent(agentID, forKey: .agentID)
    try container.encode(sourceID, forKey: .sourceID)
    try container.encode(sourceType, forKey: .sourceType)
    try container.encode(timestamp, forKey: .timestamp)
    try container.encodeIfPresent(priority, forKey: .priority)
    try container.encode(title, forKey: .title)
    try container.encode(body, forKey: .body)
  }
}

public struct WorldUnreadAcknowledgement: Codable, Equatable, Sendable {
  public let agentID: String
  public let sourceID: String
  public let eventID: String

  public init(agentID: String, eventID: String, sourceID: String) {
    self.agentID = agentID
    self.sourceID = sourceID
    self.eventID = eventID
  }

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case agentID, sourceID, eventID
  }

  public init(from decoder: Decoder) throws {
    try rejectUnknownWorldFields(
      decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue)),
      context: "world unread acknowledgement"
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.agentID = try container.decode(String.self, forKey: .agentID)
    self.sourceID = try container.decode(String.self, forKey: .sourceID)
    self.eventID = try container.decode(String.self, forKey: .eventID)
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(agentID, forKey: .agentID)
    try container.encode(sourceID, forKey: .sourceID)
    try container.encode(eventID, forKey: .eventID)
  }
}

/// Sanitized activity is an administrative audit signal, not a model transcript.
/// It intentionally has no arguments, raw output, prompt, or reasoning fields.
public struct ActivityRecord: Codable, Equatable, Sendable {
  public let id: String
  public let timestamp: Date
  public let agentID: String?
  public let operation: String
  public let success: Bool
  public let code: String?

  public init(
    id: String,
    timestamp: Date,
    agentID: String? = nil,
    operation: String,
    success: Bool,
    code: String? = nil
  ) {
    self.id = id
    self.timestamp = timestamp
    self.agentID = agentID
    self.operation = operation
    self.success = success
    self.code = code
  }

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case id, timestamp, agentID, operation, success, code
  }

  public init(from decoder: Decoder) throws {
    try rejectUnknownWorldFields(
      decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue)),
      context: "world activity"
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.id = try container.decode(String.self, forKey: .id)
    self.timestamp = try container.decode(Date.self, forKey: .timestamp)
    self.agentID = try container.decodeIfPresent(String.self, forKey: .agentID)
    self.operation = try container.decode(String.self, forKey: .operation)
    self.success = try container.decode(Bool.self, forKey: .success)
    self.code = try container.decodeIfPresent(String.self, forKey: .code)
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(id, forKey: .id)
    try container.encode(timestamp, forKey: .timestamp)
    try container.encodeIfPresent(agentID, forKey: .agentID)
    try container.encode(operation, forKey: .operation)
    try container.encode(success, forKey: .success)
    try container.encodeIfPresent(code, forKey: .code)
  }
}

public struct WorldPurchaseRestockMutation: Codable, Equatable, Sendable {
  public let objectID: String
  public let restockRuleID: String
  public let inventoryObjectID: String
  public let inventoryRevision: Int
  public let deploymentID: String
  public let coordinate: Coordinate
  public let price: CreditBalance

  public init(
    objectID: String,
    restockRuleID: String,
    inventoryObjectID: String,
    inventoryRevision: Int,
    deploymentID: String,
    coordinate: Coordinate,
    price: CreditBalance
  ) {
    self.objectID = objectID
    self.restockRuleID = restockRuleID
    self.inventoryObjectID = inventoryObjectID
    self.inventoryRevision = inventoryRevision
    self.deploymentID = deploymentID
    self.coordinate = coordinate
    self.price = price
  }

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case objectID, restockRuleID, inventoryObjectID, inventoryRevision, deploymentID
    case coordinate, price
  }

  public init(from decoder: Decoder) throws {
    try rejectUnknownWorldFields(
      decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue)),
      context: "world purchase restock mutation"
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    objectID = try container.decode(String.self, forKey: .objectID)
    restockRuleID = try container.decode(String.self, forKey: .restockRuleID)
    inventoryObjectID = try container.decode(String.self, forKey: .inventoryObjectID)
    inventoryRevision = try container.decode(Int.self, forKey: .inventoryRevision)
    deploymentID = try container.decode(String.self, forKey: .deploymentID)
    coordinate = try container.decode(Coordinate.self, forKey: .coordinate)
    price = try container.decode(CreditBalance.self, forKey: .price)
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(objectID, forKey: .objectID)
    try container.encode(restockRuleID, forKey: .restockRuleID)
    try container.encode(inventoryObjectID, forKey: .inventoryObjectID)
    try container.encode(inventoryRevision, forKey: .inventoryRevision)
    try container.encode(deploymentID, forKey: .deploymentID)
    try container.encode(coordinate, forKey: .coordinate)
    try container.encode(price, forKey: .price)
  }

  var signedCausalFunctionID: String {
    let components = [
      objectID,
      restockRuleID,
      inventoryObjectID,
      String(inventoryRevision),
      deploymentID,
      String(coordinate.x),
      String(coordinate.y),
      price.decimalText,
    ]
    let digest = SHA256Digest.hex(Data(components.joined(separator: "\u{0}").utf8))
    return "merchant.buy.restock.\(String(digest.prefix(48)))"
  }
}

public struct WorldPurchaseMutation: Codable, Equatable, Sendable {
  public let recordID: String
  public let payerWalletID: String
  public let buyerAgentID: String
  public let merchantID: String
  public let itemID: String
  public let nominalAmount: CreditBalance
  public let appliedAmount: CreditBalance
  /// All concrete objects created by the immediate refill for this purchase.
  /// Older journals carried one `replacement` value; decoding still accepts
  /// that shape and normalizes it into this array.
  public let replacements: [WorldPurchaseRestockMutation]
  public let receiptID: String
  public let unreadEventID: String

  /// Compatibility view for clients which only display the first replacement.
  /// New code must use `replacements` because one purchase can refill a batch.
  public var replacement: WorldPurchaseRestockMutation? { replacements.first }

  public init(
    recordID: String,
    payerWalletID: String,
    buyerAgentID: String,
    merchantID: String,
    itemID: String,
    nominalAmount: CreditBalance,
    appliedAmount: CreditBalance,
    replacement: WorldPurchaseRestockMutation? = nil,
    replacements: [WorldPurchaseRestockMutation]? = nil,
    receiptID: String,
    unreadEventID: String
  ) {
    self.recordID = recordID
    self.payerWalletID = payerWalletID
    self.buyerAgentID = buyerAgentID
    self.merchantID = merchantID
    self.itemID = itemID
    self.nominalAmount = nominalAmount
    self.appliedAmount = appliedAmount
    self.replacements = replacements ?? replacement.map { [$0] } ?? []
    self.receiptID = receiptID
    self.unreadEventID = unreadEventID
  }

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case recordID, payerWalletID, buyerAgentID, merchantID, itemID
    case nominalAmount, appliedAmount, replacement, replacements, receiptID, unreadEventID
  }

  public init(from decoder: Decoder) throws {
    try rejectUnknownWorldFields(
      decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue)),
      context: "world purchase mutation"
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    recordID = try container.decode(String.self, forKey: .recordID)
    payerWalletID = try container.decode(String.self, forKey: .payerWalletID)
    buyerAgentID = try container.decode(String.self, forKey: .buyerAgentID)
    merchantID = try container.decode(String.self, forKey: .merchantID)
    itemID = try container.decode(String.self, forKey: .itemID)
    nominalAmount = try container.decode(CreditBalance.self, forKey: .nominalAmount)
    appliedAmount = try container.decode(CreditBalance.self, forKey: .appliedAmount)
    let decodedReplacements = try container.decodeIfPresent(
      [WorldPurchaseRestockMutation].self,
      forKey: .replacements
    )
    let decodedLegacyReplacement = try container.decodeIfPresent(
      WorldPurchaseRestockMutation.self,
      forKey: .replacement
    )
    guard decodedReplacements == nil || decodedLegacyReplacement == nil else {
      throw MikroKhorosError.persistence(
        "world purchase mutation contains both batch and legacy replacement fields"
      )
    }
    replacements = decodedReplacements ?? decodedLegacyReplacement.map { [$0] } ?? []
    receiptID = try container.decode(String.self, forKey: .receiptID)
    unreadEventID = try container.decode(String.self, forKey: .unreadEventID)
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(recordID, forKey: .recordID)
    try container.encode(payerWalletID, forKey: .payerWalletID)
    try container.encode(buyerAgentID, forKey: .buyerAgentID)
    try container.encode(merchantID, forKey: .merchantID)
    try container.encode(itemID, forKey: .itemID)
    try container.encode(nominalAmount, forKey: .nominalAmount)
    try container.encode(appliedAmount, forKey: .appliedAmount)
    if !replacements.isEmpty {
      try container.encode(replacements, forKey: .replacements)
    }
    try container.encode(receiptID, forKey: .receiptID)
    try container.encode(unreadEventID, forKey: .unreadEventID)
  }
}

public struct WorldOperationEnvelope: Codable, Equatable, Sendable {
  public static let currentSchemaVersion = 1

  public let schemaVersion: Int
  public let operationID: String
  public let worldID: String
  public let actor: String
  public let timestamp: Date
  public let actionIndex: UInt64
  public let signedCreditRecords: [SignedCreditRecord]
  public let purchases: [WorldPurchaseMutation]
  public let objectMutations: [WorldObjectMutation]
  public let receipts: [WorldOperationReceipt]
  public let unread: [WorldUnreadRecord]
  public let acknowledgements: [WorldUnreadAcknowledgement]
  public let activity: [ActivityRecord]
  public let idempotencyKey: String?

  public init(
    schemaVersion: Int = Self.currentSchemaVersion,
    operationID: String,
    worldID: String,
    actor: String,
    timestamp: Date,
    actionIndex: UInt64 = 0,
    signedCreditRecords: [SignedCreditRecord] = [],
    purchases: [WorldPurchaseMutation] = [],
    objectMutations: [WorldObjectMutation] = [],
    receipts: [WorldOperationReceipt] = [],
    unread: [WorldUnreadRecord] = [],
    acknowledgements: [WorldUnreadAcknowledgement] = [],
    activity: [ActivityRecord] = [],
    idempotencyKey: String? = nil
  ) {
    self.schemaVersion = schemaVersion
    self.operationID = operationID
    self.worldID = worldID
    self.actor = actor
    self.timestamp = timestamp
    self.actionIndex = actionIndex
    self.signedCreditRecords = signedCreditRecords
    self.purchases = purchases
    self.objectMutations = objectMutations
    self.receipts = receipts
    self.unread = unread
    self.acknowledgements = acknowledgements
    self.activity = activity
    self.idempotencyKey = idempotencyKey
  }

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case schemaVersion
    case operationID
    case worldID
    case actor
    case timestamp
    case actionIndex
    case signedCreditRecords
    case purchases
    case objectMutations
    case receipts
    case unread
    case acknowledgements
    case activity
    case idempotencyKey
  }

  public init(from decoder: Decoder) throws {
    try rejectUnknownWorldFields(
      decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue)),
      context: "world operation envelope"
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
    guard schemaVersion == Self.currentSchemaVersion else {
      throw MikroKhorosError.persistence(
        "unsupported world operation envelope schema version found \(schemaVersion); required \(Self.currentSchemaVersion)"
      )
    }
    let operationID = try container.decode(String.self, forKey: .operationID)
    let worldID = try container.decode(String.self, forKey: .worldID)
    let actor = try container.decode(String.self, forKey: .actor)
    let timestamp = try container.decode(Date.self, forKey: .timestamp)
    let actionIndex = try container.decode(UInt64.self, forKey: .actionIndex)
    let signedCreditRecords = try container.decode(
      [SignedCreditRecord].self,
      forKey: .signedCreditRecords
    )
    let purchases = try container.decode([WorldPurchaseMutation].self, forKey: .purchases)
    let objectMutations = try container.decode(
      [WorldObjectMutation].self,
      forKey: .objectMutations
    )
    let receipts = try container.decode([WorldOperationReceipt].self, forKey: .receipts)
    let unread = try container.decode([WorldUnreadRecord].self, forKey: .unread)
    let acknowledgements = try container.decode(
      [WorldUnreadAcknowledgement].self,
      forKey: .acknowledgements
    )
    let activity = try container.decode([ActivityRecord].self, forKey: .activity)
    let idempotencyKey = try container.decodeIfPresent(String.self, forKey: .idempotencyKey)

    try Self.validate(
      operationID: operationID,
      worldID: worldID,
      actor: actor,
      timestamp: timestamp,
      actionIndex: actionIndex,
      signedCreditRecords: signedCreditRecords,
      purchases: purchases,
      objectMutations: objectMutations,
      receipts: receipts,
      unread: unread,
      acknowledgements: acknowledgements,
      activity: activity,
      idempotencyKey: idempotencyKey
    )

    self.schemaVersion = schemaVersion
    self.operationID = operationID
    self.worldID = worldID
    self.actor = actor
    self.timestamp = timestamp
    self.actionIndex = actionIndex
    self.signedCreditRecords = signedCreditRecords
    self.purchases = purchases
    self.objectMutations = objectMutations
    self.receipts = receipts
    self.unread = unread
    self.acknowledgements = acknowledgements
    self.activity = activity
    self.idempotencyKey = idempotencyKey
  }

  public func encode(to encoder: Encoder) throws {
    guard schemaVersion == Self.currentSchemaVersion else {
      throw MikroKhorosError.persistence(
        "unsupported world operation envelope schema version found \(schemaVersion); required \(Self.currentSchemaVersion)"
      )
    }
    try Self.validate(
      operationID: operationID,
      worldID: worldID,
      actor: actor,
      timestamp: timestamp,
      actionIndex: actionIndex,
      signedCreditRecords: signedCreditRecords,
      purchases: purchases,
      objectMutations: objectMutations,
      receipts: receipts,
      unread: unread,
      acknowledgements: acknowledgements,
      activity: activity,
      idempotencyKey: idempotencyKey
    )
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(schemaVersion, forKey: .schemaVersion)
    try container.encode(operationID, forKey: .operationID)
    try container.encode(worldID, forKey: .worldID)
    try container.encode(actor, forKey: .actor)
    try container.encode(timestamp, forKey: .timestamp)
    try container.encode(actionIndex, forKey: .actionIndex)
    try container.encode(signedCreditRecords, forKey: .signedCreditRecords)
    try container.encode(purchases, forKey: .purchases)
    try container.encode(objectMutations, forKey: .objectMutations)
    try container.encode(receipts, forKey: .receipts)
    try container.encode(unread, forKey: .unread)
    try container.encode(acknowledgements, forKey: .acknowledgements)
    try container.encode(activity, forKey: .activity)
    try container.encodeIfPresent(idempotencyKey, forKey: .idempotencyKey)
  }

  fileprivate func validateForPersistence() throws {
    guard schemaVersion == Self.currentSchemaVersion else {
      throw MikroKhorosError.persistence(
        "unsupported world operation envelope schema version found \(schemaVersion); required \(Self.currentSchemaVersion)"
      )
    }
    try Self.validate(
      operationID: operationID,
      worldID: worldID,
      actor: actor,
      timestamp: timestamp,
      actionIndex: actionIndex,
      signedCreditRecords: signedCreditRecords,
      purchases: purchases,
      objectMutations: objectMutations,
      receipts: receipts,
      unread: unread,
      acknowledgements: acknowledgements,
      activity: activity,
      idempotencyKey: idempotencyKey
    )
  }

  fileprivate static func validate(
    operationID: String,
    worldID: String,
    actor: String,
    timestamp: Date,
    actionIndex: UInt64,
    signedCreditRecords: [SignedCreditRecord],
    purchases: [WorldPurchaseMutation],
    objectMutations: [WorldObjectMutation],
    receipts: [WorldOperationReceipt],
    unread: [WorldUnreadRecord],
    acknowledgements: [WorldUnreadAcknowledgement],
    activity: [ActivityRecord],
    idempotencyKey: String?
  ) throws {
    try validateWorldEnvelopeText(operationID, label: "operation identity")
    try validateWorldEnvelopeText(worldID, label: "world identity")
    try validateWorldEnvelopeText(actor, label: "actor", maximumCharacters: 128)
    guard CreditActor(rawValue: actor) != nil else {
      throw MikroKhorosError.persistence("operation envelope actor is invalid")
    }
    guard timestamp.timeIntervalSince1970.isFinite else {
      throw MikroKhorosError.persistence("operation envelope timestamp is invalid")
    }
    if let idempotencyKey {
      try validateWorldEnvelopeText(idempotencyKey, label: "idempotency key")
    }
    guard signedCreditRecords.count <= 10_000,
      purchases.count <= 10_000,
      objectMutations.count <= 10_000,
      receipts.count <= 10_000,
      unread.count <= 10_000,
      acknowledgements.count <= 10_000,
      activity.count <= 10_000
    else {
      throw MikroKhorosError.persistence("operation envelope exceeds its record limit")
    }
    let recordIDs = signedCreditRecords.map(\.recordID)
    guard Set(recordIDs).count == recordIDs.count else {
      throw MikroKhorosError.persistence("operation envelope contains duplicate credit records")
    }
    var previousRecordHash: String?
    for record in signedCreditRecords {
      guard record.unsigned.worldID == worldID,
        record.unsigned.operationID == operationID,
        record.unsigned.actionIndex == actionIndex,
        record.unsigned.actor == actor,
        record.unsigned.time == timestamp
      else {
        throw MikroKhorosError.persistence(
          "operation envelope credit record identity does not match its envelope"
        )
      }
      if let previousRecordHash {
        guard record.unsigned.priorRecordHash == previousRecordHash else {
          throw MikroKhorosError.persistence(
            "operation envelope credit records are not in canonical chain order"
          )
        }
      }
      previousRecordHash = try record.recordHash()
    }
    let purchaseRecordIDs =
      signedCreditRecords
      .filter { $0.unsigned.kind == .purchase }
      .map(\.recordID)
    let purchaseMutationRecordIDs = purchases.map(\.recordID)
    guard Set(purchaseMutationRecordIDs).count == purchaseMutationRecordIDs.count,
      Set(purchaseMutationRecordIDs) == Set(purchaseRecordIDs)
    else {
      throw MikroKhorosError.persistence(
        "operation envelope purchase records and mutations do not match"
      )
    }
    for purchase in purchases {
      try validateWorldEnvelopeText(purchase.recordID, label: "purchase record identity")
      try validateWorldEnvelopeText(purchase.payerWalletID, label: "purchase payer wallet")
      try validateWorldEnvelopeText(purchase.buyerAgentID, label: "purchase buyer")
      try validateWorldEnvelopeText(purchase.merchantID, label: "purchase merchant")
      try validateWorldEnvelopeText(purchase.itemID, label: "purchase item")
      try validateWorldEnvelopeText(purchase.receiptID, label: "purchase receipt")
      try validateWorldEnvelopeText(purchase.unreadEventID, label: "purchase unread event")
      guard purchase.nominalAmount.minorUnits > 0,
        purchase.appliedAmount.minorUnits >= 0,
        purchase.replacements.count <= 10_000,
        let record = signedCreditRecords.first(where: { $0.recordID == purchase.recordID }),
        record.unsigned.sourceWalletID == purchase.payerWalletID,
        record.unsigned.sourceWalletOwner == purchase.buyerAgentID,
        record.unsigned.causalFunctionIDs
          == (["merchant.buy"]
          + purchase.replacements.map(\.signedCausalFunctionID)).sorted(),
        record.unsigned.causalMerchantIDs == [purchase.merchantID],
        record.unsigned.causalItemIDs == [purchase.itemID],
        record.unsigned.nominalPurchaseAmount == purchase.nominalAmount,
        record.unsigned.appliedPurchaseAmount == purchase.appliedAmount,
        purchase.appliedAmount.minorUnits
          == (record.unsigned.mode == .unlimited ? 0 : purchase.nominalAmount.minorUnits),
        record.unsigned.accounts == [purchase.payerWalletID],
        record.unsigned.amounts
          == [try CreditBalance(minorUnits: -purchase.appliedAmount.minorUnits)]
      else {
        throw MikroKhorosError.persistence(
          "operation envelope purchase mutation conflicts with its signed record"
        )
      }
      let expectedCausalObjects =
        [purchase.payerWalletID, purchase.itemID]
        + purchase.replacements.map(\.objectID)
      guard record.unsigned.causalObjectIDs == expectedCausalObjects.sorted() else {
        throw MikroKhorosError.persistence(
          "operation envelope purchase replacement is not signed by its credit record"
        )
      }
      guard Set(purchase.replacements.map(\.objectID)).count == purchase.replacements.count else {
        throw MikroKhorosError.persistence(
          "operation envelope purchase replacements contain duplicate identities"
        )
      }
      for replacement in purchase.replacements {
        try validateWorldEnvelopeText(
          replacement.objectID,
          label: "purchase replacement object"
        )
        try validateWorldEnvelopeText(
          replacement.restockRuleID,
          label: "purchase restock rule"
        )
        try validateWorldEnvelopeText(
          replacement.inventoryObjectID,
          label: "purchase Inventory object"
        )
        try validateWorldEnvelopeText(
          replacement.deploymentID,
          label: "purchase deployment"
        )
        guard replacement.inventoryRevision > 0, replacement.price.minorUnits > 0 else {
          throw MikroKhorosError.persistence(
            "operation envelope purchase replacement is invalid"
          )
        }
      }
      guard purchase.receiptID == purchaseReceiptID(for: purchase.recordID),
        receipts.contains(where: {
          $0.id == purchase.receiptID
            && $0.kind == "merchant_purchase"
            && $0.value == purchase.recordID
        }),
        unread.contains(where: {
          $0.eventID == purchase.unreadEventID
            && $0.sourceID == purchase.payerWalletID
            && $0.timestamp == record.unsigned.time
        })
      else {
        throw MikroKhorosError.persistence(
          "operation envelope purchase receipt or unread record is missing"
        )
      }
    }
    guard receipts.filter({ $0.kind == "merchant_purchase" }).count == purchases.count else {
      throw MikroKhorosError.persistence(
        "operation envelope contains an unbound purchase receipt"
      )
    }
    for mutation in objectMutations {
      try validateWorldEnvelopeText(mutation.objectID, label: "object identity")
      try validateWorldEnvelopeText(
        mutation.operation,
        label: "object mutation",
        maximumCharacters: 128
      )
      if let priorRevision = mutation.priorRevision {
        guard priorRevision >= 0 else {
          throw MikroKhorosError.persistence("operation envelope object revision is invalid")
        }
      }
      if let nextRevision = mutation.nextRevision {
        guard nextRevision >= 0 else {
          throw MikroKhorosError.persistence("operation envelope object revision is invalid")
        }
      }
    }
    for receipt in receipts {
      try validateWorldEnvelopeText(receipt.id, label: "receipt identity")
      try validateWorldEnvelopeText(receipt.kind, label: "receipt kind", maximumCharacters: 128)
      try validateWorldEnvelopeText(
        receipt.value,
        label: "receipt value",
        maximumCharacters: 512,
        allowEmpty: true
      )
    }
    for unread in unread {
      try validateWorldEnvelopeText(unread.eventID, label: "unread event identity")
      if let agentID = unread.agentID {
        try validateWorldEnvelopeText(agentID, label: "unread agent identity")
      }
      try validateWorldEnvelopeText(unread.sourceID, label: "unread source identity")
      try validateWorldEnvelopeText(unread.sourceType, label: "unread source type")
      guard unread.sourceType == "wallet.object" else {
        throw MikroKhorosError.persistence(
          "operation envelope unread records may target only native wallets"
        )
      }
      guard unread.timestamp.timeIntervalSince1970.isFinite else {
        throw MikroKhorosError.persistence("operation envelope unread timestamp is invalid")
      }
      try validateWorldEnvelopeText(
        unread.title,
        label: "unread title",
        maximumCharacters: 255,
        allowEmpty: true
      )
      try validateWorldEnvelopeText(
        unread.body,
        label: "unread body",
        maximumCharacters: AgentBroadcastEvent.maximumBodyCharacters,
        allowEmpty: true
      )
      guard [nil, "!", "!!", "!!!"].contains(unread.priority) else {
        throw MikroKhorosError.persistence("operation envelope unread priority is invalid")
      }
      do {
        try PromptSafety.validateBroadcastEvent(unread.event)
      } catch {
        throw MikroKhorosError.persistence("operation envelope unread event is invalid")
      }
    }
    for acknowledgement in acknowledgements {
      try validateWorldEnvelopeText(
        acknowledgement.agentID,
        label: "acknowledgement agent identity"
      )
      try validateWorldEnvelopeText(
        acknowledgement.sourceID,
        label: "acknowledgement source identity"
      )
      try validateWorldEnvelopeText(
        acknowledgement.eventID,
        label: "acknowledgement event identity"
      )
    }
    let unreadIDs = unread.map { "\($0.sourceID)#\($0.eventID)" }
    guard Set(unreadIDs).count == unreadIDs.count else {
      throw MikroKhorosError.persistence("operation envelope contains duplicate unread events")
    }
    let acknowledgementIDs = acknowledgements.map { "\($0.sourceID)#\($0.eventID)#\($0.agentID)" }
    guard Set(acknowledgementIDs).count == acknowledgementIDs.count else {
      throw MikroKhorosError.persistence(
        "operation envelope contains duplicate unread acknowledgements"
      )
    }
    for record in activity {
      try validateWorldEnvelopeText(record.id, label: "activity identity")
      try validateWorldEnvelopeText(
        record.operation,
        label: "activity operation",
        maximumCharacters: 128
      )
      if let agentID = record.agentID {
        try validateWorldEnvelopeText(agentID, label: "activity agent identity")
      }
      if let code = record.code {
        try validateWorldEnvelopeText(code, label: "activity code", maximumCharacters: 128)
      }
      guard record.timestamp.timeIntervalSince1970.isFinite else {
        throw MikroKhorosError.persistence("operation envelope activity timestamp is invalid")
      }
    }
  }

  fileprivate static func purchaseReceiptID(for recordID: String) -> String {
    let digest = SHA256Digest.hex(Data(recordID.utf8))
    return "purchase-\(String(digest.prefix(48)))"
  }
}

/// Trusted host-facing management contract for exact native runtime objects.
/// Implementations must select by concrete instance conformance, never by a
/// package id or mutable type-name string supplied by an object package.
public protocol NativeObjectManagementProvider: AnyObject {
  func managementInterface(for object: MikroObject) throws -> ObjectManagementInterface
  func runManagementAction(
    _ actionID: String,
    inputs: [String],
    on object: MikroObject
  ) throws -> JSONValue
  func renderManagementView(_ viewID: String, on object: MikroObject) throws -> JSONValue
}

public typealias TrustedNativeObjectManagementProvider = NativeObjectManagementProvider

/// The exact world-local material and Human Using state removed when a
/// world-bound Inventory fork is deleted as part of an Inventory scope move.
///
/// This record is intentionally a complete identity set rather than a broad
/// "delete everything matching this source" instruction.  Replay compares the
/// persisted set with the graph that exists at that point in the event
/// journal, so a tampered event cannot silently delete a newly introduced
/// object, listener, rule, notification, or report.
public struct WorldInventoryUsingCleanupSourceIdentity: Codable, Equatable, Sendable {
  public let packageID: String
  public let packageVersion: String
  public let packageHash: String
  public let inventoryRevision: Int
  public let forkParentInventoryObjectID: String?
  /// The exact parent revision observed at the cleanup boundary.  The parent
  /// ID alone is not sufficient proof: a forged event could name an unrelated
  /// fork parent and still pass the post-move binding checks.
  public let forkParentRevision: Int?
  /// The source's binding and deletion state at the cleanup boundary.  The
  /// current Inventory record may legitimately have a different binding after
  /// the enclosing scope move, so replay compares this historical value with
  /// the explicit move context rather than treating nil as a wildcard.
  public let worldID: String?
  public let sourceDeleted: Bool

  public init(
    packageID: String,
    packageVersion: String,
    packageHash: String,
    inventoryRevision: Int,
    forkParentInventoryObjectID: String? = nil,
    forkParentRevision: Int? = nil,
    worldID: String? = nil,
    sourceDeleted: Bool = false
  ) {
    self.packageID = packageID
    self.packageVersion = packageVersion
    self.packageHash = packageHash
    self.inventoryRevision = inventoryRevision
    self.forkParentInventoryObjectID = forkParentInventoryObjectID
    self.forkParentRevision = forkParentRevision
    self.worldID = worldID
    self.sourceDeleted = sourceDeleted
  }

  private enum CodingKeys: String, CodingKey {
    case packageID
    case packageVersion
    case packageHash
    case inventoryRevision
    case forkParentInventoryObjectID
    case forkParentRevision
    case worldID
    case sourceDeleted
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      packageID: try container.decode(String.self, forKey: .packageID),
      packageVersion: try container.decode(String.self, forKey: .packageVersion),
      packageHash: try container.decode(String.self, forKey: .packageHash),
      inventoryRevision: try container.decode(Int.self, forKey: .inventoryRevision),
      forkParentInventoryObjectID: try container.decodeIfPresent(
        String.self,
        forKey: .forkParentInventoryObjectID
      ),
      forkParentRevision: try container.decodeIfPresent(
        Int.self,
        forKey: .forkParentRevision
      ),
      worldID: try container.decodeIfPresent(String.self, forKey: .worldID),
      sourceDeleted: try container.decodeIfPresent(Bool.self, forKey: .sourceDeleted) ?? false
    )
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(packageID, forKey: .packageID)
    try container.encode(packageVersion, forKey: .packageVersion)
    try container.encode(packageHash, forKey: .packageHash)
    try container.encode(inventoryRevision, forKey: .inventoryRevision)
    try container.encodeIfPresent(forkParentInventoryObjectID, forKey: .forkParentInventoryObjectID)
    try container.encodeIfPresent(forkParentRevision, forKey: .forkParentRevision)
    try container.encodeIfPresent(worldID, forKey: .worldID)
    try container.encode(sourceDeleted, forKey: .sourceDeleted)
  }
}

/// Describes why a world-local Using projection is being removed and the
/// exact Inventory state that must exist after the encompassing operation.
///
/// A cleanup event is replayed after the Inventory document has already been
/// moved or a dependent fork has been tombstoned.  The event therefore cannot
/// infer its authority from a missing parent or a nil world binding.  It
/// carries both sides of the move and the source's post-operation disposition
/// so replay can authenticate the historical cleanup against the current
/// Inventory record without accepting an arbitrary source with the same
/// package hash.
public enum WorldInventoryUsingCleanupDisposition: String, Codable, Equatable, Sendable {
  case moved
  case deletedFork
  case removed
}

public struct WorldInventoryUsingCleanupContext: Codable, Equatable, Sendable {
  public let moveFromScope: InventoryObjectScope
  public let moveToScope: InventoryObjectScope
  public let sourceBeforeScope: InventoryObjectScope
  public let sourceAfterScope: InventoryObjectScope
  public let sourceAfterDeleted: Bool
  public let disposition: WorldInventoryUsingCleanupDisposition
  /// Revision of the source whose scope transition caused this cleanup. For
  /// a dependent-fork cleanup this is the moved General source's revision;
  /// for the source's own cleanup it is that source's pre-move revision.
  /// It binds the world event to one exact Inventory scope audit.
  public let moveSourceRevision: Int?

  public init(
    moveFromScope: InventoryObjectScope,
    moveToScope: InventoryObjectScope,
    sourceBeforeScope: InventoryObjectScope,
    sourceAfterScope: InventoryObjectScope,
    sourceAfterDeleted: Bool,
    disposition: WorldInventoryUsingCleanupDisposition,
    moveSourceRevision: Int? = nil
  ) {
    self.moveFromScope = moveFromScope
    self.moveToScope = moveToScope
    self.sourceBeforeScope = sourceBeforeScope
    self.sourceAfterScope = sourceAfterScope
    self.sourceAfterDeleted = sourceAfterDeleted
    self.disposition = disposition
    self.moveSourceRevision = moveSourceRevision
  }
}

public struct WorldInventoryUsingCleanupRecord: Codable, Equatable, Sendable {
  public let cleanupID: String
  public let worldID: String
  public let inventoryObjectID: String
  /// Captures the source before a world-bound move clears its binding or
  /// fork provenance.  Replay uses this exact package/revision/lineage tuple
  /// instead of trusting the source's post-move scope.
  public let sourceIdentity: WorldInventoryUsingCleanupSourceIdentity?
  /// Exact move identity and post-operation source disposition.  This is
  /// optional only for legacy pre-scope-move journal entries; every new
  /// cleanup emitted by WorldRuntime includes it.
  public let moveContext: WorldInventoryUsingCleanupContext?
  public let rootObjectIDs: [String]
  public let concreteObjectIDs: [String]
  public let listenerObjectIDs: [String]
  public let restockRuleIDs: [String]
  public let restockNotificationIDs: [String]
  public let reportIDs: [String]

  public init(
    cleanupID: String = InventoryIdentity.make(),
    worldID: String,
    inventoryObjectID: String,
    sourceIdentity: WorldInventoryUsingCleanupSourceIdentity? = nil,
    moveContext: WorldInventoryUsingCleanupContext? = nil,
    rootObjectIDs: [String] = [],
    concreteObjectIDs: [String] = [],
    listenerObjectIDs: [String] = [],
    restockRuleIDs: [String] = [],
    restockNotificationIDs: [String] = [],
    reportIDs: [String] = []
  ) {
    self.cleanupID = cleanupID
    self.worldID = worldID
    self.inventoryObjectID = inventoryObjectID
    self.sourceIdentity = sourceIdentity
    self.moveContext = moveContext
    self.rootObjectIDs = rootObjectIDs.sorted()
    self.concreteObjectIDs = concreteObjectIDs.sorted()
    self.listenerObjectIDs = listenerObjectIDs.sorted()
    self.restockRuleIDs = restockRuleIDs.sorted()
    self.restockNotificationIDs = restockNotificationIDs.sorted()
    self.reportIDs = reportIDs.sorted()
    self.legacyEncoding = false
  }

  private enum CodingKeys: String, CodingKey {
    case cleanupID
    case worldID
    case inventoryObjectID
    case sourceIdentity
    case moveContext
    case rootObjectIDs
    case concreteObjectIDs
    case listenerObjectIDs
    case restockRuleIDs
    case restockNotificationIDs
    case reportIDs
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let worldID = try container.decode(String.self, forKey: .worldID)
    let inventoryObjectID = try container.decode(String.self, forKey: .inventoryObjectID)
    let sourceIdentity = try container.decodeIfPresent(
      WorldInventoryUsingCleanupSourceIdentity.self,
      forKey: .sourceIdentity
    )
    let moveContext = try container.decodeIfPresent(
      WorldInventoryUsingCleanupContext.self,
      forKey: .moveContext
    )
    let rootObjectIDs = try container.decodeIfPresent([String].self, forKey: .rootObjectIDs) ?? []
    let concreteObjectIDs =
      try container.decodeIfPresent(
        [String].self,
        forKey: .concreteObjectIDs
      ) ?? []
    let listenerObjectIDs =
      try container.decodeIfPresent(
        [String].self,
        forKey: .listenerObjectIDs
      ) ?? []
    let restockRuleIDs =
      try container.decodeIfPresent(
        [String].self,
        forKey: .restockRuleIDs
      ) ?? []
    let restockNotificationIDs =
      try container.decodeIfPresent(
        [String].self,
        forKey: .restockNotificationIDs
      ) ?? []
    let reportIDs = try container.decodeIfPresent([String].self, forKey: .reportIDs) ?? []
    guard Self.isCanonicalCleanupIDsForDecode(rootObjectIDs),
      Self.isCanonicalCleanupIDsForDecode(concreteObjectIDs),
      Self.isCanonicalCleanupIDsForDecode(listenerObjectIDs),
      Self.isCanonicalCleanupIDsForDecode(restockRuleIDs),
      Self.isCanonicalCleanupIDsForDecode(restockNotificationIDs),
      Self.isCanonicalCleanupIDsForDecode(reportIDs)
    else {
      throw DecodingError.dataCorruptedError(
        forKey: .rootObjectIDs,
        in: container,
        debugDescription: "Inventory Using cleanup identities must be sorted and unique"
      )
    }
    let encodedCleanupID = try container.decodeIfPresent(String.self, forKey: .cleanupID)
    let cleanupID =
      encodedCleanupID
      ?? Self.legacyCleanupID(
        worldID: worldID,
        inventoryObjectID: inventoryObjectID,
        rootObjectIDs: rootObjectIDs,
        concreteObjectIDs: concreteObjectIDs,
        listenerObjectIDs: listenerObjectIDs,
        restockRuleIDs: restockRuleIDs,
        restockNotificationIDs: restockNotificationIDs,
        reportIDs: reportIDs
      )
    self.cleanupID = cleanupID
    self.worldID = worldID
    self.inventoryObjectID = inventoryObjectID
    self.sourceIdentity = sourceIdentity
    self.moveContext = moveContext
    self.rootObjectIDs = rootObjectIDs
    self.concreteObjectIDs = concreteObjectIDs
    self.listenerObjectIDs = listenerObjectIDs
    self.restockRuleIDs = restockRuleIDs
    self.restockNotificationIDs = restockNotificationIDs
    self.reportIDs = reportIDs
    self.legacyEncoding = encodedCleanupID == nil && sourceIdentity == nil && moveContext == nil
  }

  /// True only when the decoder saw the pre-scope-move event shape.  It is
  /// deliberately not encoded: once a new event has an explicit identity it
  /// must never be downgraded into the legacy wildcard path.
  private let legacyEncoding: Bool

  public var isLegacyEncoding: Bool { legacyEncoding }

  /// Stable operation identity for hosts that call cleanup events
  /// "operations".  It aliases the persisted event identity so callers do
  /// not need a second, unsynchronised identifier.
  public var operationID: String { cleanupID }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.cleanupID == rhs.cleanupID
      && lhs.worldID == rhs.worldID
      && lhs.inventoryObjectID == rhs.inventoryObjectID
      && lhs.sourceIdentity == rhs.sourceIdentity
      && lhs.moveContext == rhs.moveContext
      && lhs.rootObjectIDs == rhs.rootObjectIDs
      && lhs.concreteObjectIDs == rhs.concreteObjectIDs
      && lhs.listenerObjectIDs == rhs.listenerObjectIDs
      && lhs.restockRuleIDs == rhs.restockRuleIDs
      && lhs.restockNotificationIDs == rhs.restockNotificationIDs
      && lhs.reportIDs == rhs.reportIDs
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(worldID, forKey: .worldID)
    try container.encode(inventoryObjectID, forKey: .inventoryObjectID)
    if !legacyEncoding {
      try container.encode(cleanupID, forKey: .cleanupID)
      try container.encodeIfPresent(sourceIdentity, forKey: .sourceIdentity)
      try container.encodeIfPresent(moveContext, forKey: .moveContext)
    }
    try container.encode(rootObjectIDs, forKey: .rootObjectIDs)
    try container.encode(concreteObjectIDs, forKey: .concreteObjectIDs)
    try container.encode(listenerObjectIDs, forKey: .listenerObjectIDs)
    try container.encode(restockRuleIDs, forKey: .restockRuleIDs)
    try container.encode(restockNotificationIDs, forKey: .restockNotificationIDs)
    try container.encode(reportIDs, forKey: .reportIDs)
  }

  /// Compares the durable graph projection while deliberately ignoring the
  /// event identity.  A new cleanup cycle for the same source may have a new
  /// ID, while replay of one event must still match exactly the state it was
  /// recorded against.
  public func hasSameProjection(as other: Self) -> Bool {
    worldID == other.worldID
      && inventoryObjectID == other.inventoryObjectID
      && sourceIdentityProjectionMatches(other)
      && (other.legacyEncoding || moveContext == other.moveContext)
      && rootObjectIDs == other.rootObjectIDs
      && concreteObjectIDs == other.concreteObjectIDs
      && listenerObjectIDs == other.listenerObjectIDs
      && restockRuleIDs == other.restockRuleIDs
      && restockNotificationIDs == other.restockNotificationIDs
      && reportIDs == other.reportIDs
  }

  private func sourceIdentityProjectionMatches(_ other: Self) -> Bool {
    if other.legacyEncoding {
      // Old events had no historical source identity or move context.  They
      // remain decodable only through the strict legacy path in
      // validateInventoryUsingCleanupRecord, which requires the source to be
      // currently bound to this world and still active.
      return true
    }
    guard let otherIdentity = other.sourceIdentity else { return false }
    guard let identity = sourceIdentity else { return false }
    guard identity.packageID == otherIdentity.packageID,
      identity.packageVersion == otherIdentity.packageVersion,
      identity.packageHash == otherIdentity.packageHash,
      identity.inventoryRevision >= otherIdentity.inventoryRevision
    else { return false }
    if identity.forkParentInventoryObjectID == otherIdentity.forkParentInventoryObjectID {
      return identity.forkParentRevision == otherIdentity.forkParentRevision
    }
    // Moving a fork back to General deliberately clears its parent
    // provenance.  This transition is accepted only when the event carries
    // an explicit move context; the historical validator then authenticates
    // the exact transition through Inventory.scopeMoveHistory.  Do not tie
    // this projection comparison to the event's *final* scope: the source
    // may have moved again (or been tombstoned) before an older world is
    // reloaded.  A nil parent by itself is never evidence of a historical
    // move. Deleted dependent forks keep their immutable parent provenance,
    // so no deleted-fork exception is necessary here.
    return other.moveContext?.disposition == .moved
      && identity.forkParentInventoryObjectID == nil
      && otherIdentity.forkParentInventoryObjectID != nil
      && otherIdentity.forkParentRevision != nil
  }

  private static func legacyCleanupID(
    worldID: String,
    inventoryObjectID: String,
    rootObjectIDs: [String],
    concreteObjectIDs: [String],
    listenerObjectIDs: [String],
    restockRuleIDs: [String],
    restockNotificationIDs: [String],
    reportIDs: [String]
  ) -> String {
    let seed = [
      worldID,
      inventoryObjectID,
      rootObjectIDs.joined(separator: ","),
      concreteObjectIDs.joined(separator: ","),
      listenerObjectIDs.joined(separator: ","),
      restockRuleIDs.joined(separator: ","),
      restockNotificationIDs.joined(separator: ","),
      reportIDs.joined(separator: ","),
    ].joined(separator: "\u{1}")
    return String(SHA256Digest.hex(Data(seed.utf8)).prefix(32))
  }

  private static func isCanonicalCleanupIDsForDecode(_ ids: [String]) -> Bool {
    Set(ids).count == ids.count
      && ids == ids.sorted()
      && ids.allSatisfy(InventoryIdentity.isValid)
  }

  public var isEmpty: Bool {
    rootObjectIDs.isEmpty
      && concreteObjectIDs.isEmpty
      && listenerObjectIDs.isEmpty
      && restockRuleIDs.isEmpty
      && restockNotificationIDs.isEmpty
      && reportIDs.isEmpty
  }
}

/// Side-effect-free information used by the product scope-move confirmation
/// surface.  The concrete IDs and every world-local Using ID are included so
/// the human can see the precise consequences before confirming.
public struct WorldInventoryUsingCleanupPreview: Codable, Equatable, Sendable {
  public let worldID: String
  public let inventoryObjectID: String
  public let sourceIdentity: WorldInventoryUsingCleanupSourceIdentity?
  public let moveContext: WorldInventoryUsingCleanupContext?
  public let rootObjectIDs: [String]
  public let concreteObjectIDs: [String]
  public let listenerObjectIDs: [String]
  public let restockRuleIDs: [String]
  public let restockNotificationIDs: [String]
  public let reportIDs: [String]

  public init(
    worldID: String,
    inventoryObjectID: String,
    sourceIdentity: WorldInventoryUsingCleanupSourceIdentity? = nil,
    moveContext: WorldInventoryUsingCleanupContext? = nil,
    rootObjectIDs: [String] = [],
    concreteObjectIDs: [String] = [],
    listenerObjectIDs: [String] = [],
    restockRuleIDs: [String] = [],
    restockNotificationIDs: [String] = [],
    reportIDs: [String] = []
  ) {
    self.worldID = worldID
    self.inventoryObjectID = inventoryObjectID
    self.sourceIdentity = sourceIdentity
    self.moveContext = moveContext
    self.rootObjectIDs = rootObjectIDs.sorted()
    self.concreteObjectIDs = concreteObjectIDs.sorted()
    self.listenerObjectIDs = listenerObjectIDs.sorted()
    self.restockRuleIDs = restockRuleIDs.sorted()
    self.restockNotificationIDs = restockNotificationIDs.sorted()
    self.reportIDs = reportIDs.sorted()
  }

  public var record: WorldInventoryUsingCleanupRecord {
    WorldInventoryUsingCleanupRecord(
      worldID: worldID,
      inventoryObjectID: inventoryObjectID,
      sourceIdentity: sourceIdentity,
      moveContext: moveContext,
      rootObjectIDs: rootObjectIDs,
      concreteObjectIDs: concreteObjectIDs,
      listenerObjectIDs: listenerObjectIDs,
      restockRuleIDs: restockRuleIDs,
      restockNotificationIDs: restockNotificationIDs,
      reportIDs: reportIDs
    )
  }

  /// True when a source has no concrete world projection or world-local
  /// Using records.  Empty cleanup records are still journaled when a source
  /// is explicitly removed, but the runtime uses a per-source marker to
  /// reject replaying the same empty event twice.
  public var isEmpty: Bool {
    rootObjectIDs.isEmpty
      && concreteObjectIDs.isEmpty
      && listenerObjectIDs.isEmpty
      && restockRuleIDs.isEmpty
      && restockNotificationIDs.isEmpty
      && reportIDs.isEmpty
  }
}

public enum WorldEvent: Codable, Equatable, Sendable {
  case addAgent(agentID: String, coordinate: Coordinate, autoAdapt: Bool)
  case removeAgent(agentID: String)
  case configureAgent(agentID: String, maximumActionsPerResponse: Int)
  case attachProfile(agentID: String, profile: AIProfile)
  case detachProfile(agentID: String)
  case actions(
    operationID: String,
    agentID: String,
    commands: [String],
    actionIndexes: [UInt64],
    drainedBroadcasts: Bool,
    generatedIDs: [String],
    generatedDates: [Date]
  )
  case message(
    messengerID: String,
    id: String,
    body: String,
    sender: String,
    senderAgentID: String?,
    threadID: String,
    priority: BroadcastPriority?,
    timestamp: Date
  )
  case messengerThreadCreated(
    messengerID: String,
    threadID: String,
    title: String,
    contact: MessengerContact
  )
  case messengerMessageRecorded(messengerID: String, message: MessengerMessage)
  case messengerAcknowledged(messengerID: String, messageID: String)
  case humanInboxAcknowledged(agentID: String, messageID: String)
  case humanMessage(
    agentID: String,
    id: String,
    body: String,
    sender: String,
    senderAgentID: String?,
    threadID: String,
    priority: BroadcastPriority?,
    timestamp: Date
  )
  case objectivePostedAt(
    boardID: String,
    id: String,
    title: String,
    body: String,
    createdAt: Date,
    coordinate: Coordinate
  )
  case objectiveAcknowledged(boardID: String, objectiveID: String, eventID: String)
  case libraryDocumentAddedTo(
    libraryID: String,
    id: String,
    title: String,
    sourceURL: String,
    content: String,
    fetchedAt: Date,
    coordinate: Coordinate
  )
  case athenaNoticeFrom(athenaID: String, deliveries: [AthenaNoticeDelivery])
  case worldTemplateApplied(record: WorldTemplateApplicationRecord)
  case worldTemplateComponentsRepaired(record: WorldTemplateRepairRecord)
  case objectDeployed(record: ObjectDeploymentRecord)
  case objectStateChanged(
    objectID: String,
    adapterID: String,
    adapterVersion: String,
    state: [String: JSONValue],
    instanceRevision: Int,
    durability: Int?
  )
  case objectMoved(
    objectID: String,
    destinationObjectID: String,
    coordinate: Coordinate,
    instanceRevision: Int
  )
  case externalEffectReceipt(
    id: String,
    objectID: String,
    operation: String,
    result: String,
    timestamp: Date
  )
  case nestedInvocationReceipt(
    rootInvocationID: String,
    currentInvocationID: String,
    callingObjectID: String,
    targetObjectID: String,
    originalAgentID: String,
    function: String,
    result: String,
    depth: Int
  )
  case objectsDeleted(objectIDs: [String])
  case listenerChanged(objectID: String, enabled: Bool)
  case objectReportDelivered(report: ObjectReport)
  /// Host-owned notification for a merchant supply exhaustion episode.  It is
  /// intentionally distinct from package object reports/notifications: the
  /// stock rule itself is the authoritative source and remains available to
  /// the human even when no concrete object is listening.
  case restockNotificationDelivered(notification: RestockNotification)
  case restockRuleCreated(rule: RestockRule)
  case restockRuleUpdated(rule: RestockRule)
  case restockRuleDeleted(ruleID: String)
  case inventoryUsingDataRemoved(record: WorldInventoryUsingCleanupRecord)
  case operationEnvelope(WorldOperationEnvelope)
}

private final class WorldEntropy {
  private enum Mode {
    case idle
    case recording(ids: [String], dates: [Date])
    case replaying(ids: [String], dates: [Date], idIndex: Int, dateIndex: Int, mismatch: Bool)
  }

  private var mode: Mode = .idle

  func beginRecording() { mode = .recording(ids: [], dates: []) }

  func finishRecording() -> (ids: [String], dates: [Date]) {
    guard case .recording(let ids, let dates) = mode else { return ([], []) }
    mode = .idle
    return (ids, dates)
  }

  func beginReplay(ids: [String], dates: [Date]) {
    mode = .replaying(
      ids: ids, dates: dates, idIndex: 0, dateIndex: 0, mismatch: false
    )
  }

  func finishReplay() throws {
    guard case .replaying(_, _, _, _, let mismatch) = mode else { return }
    mode = .idle
    if mismatch {
      throw MikroKhorosError.persistence("action entropy tape is incomplete")
    }
  }

  func nextID() -> String {
    switch mode {
    case .idle:
      return Self.makeID()
    case .recording(var ids, let dates):
      let value = Self.makeID()
      ids.append(value)
      mode = .recording(ids: ids, dates: dates)
      return value
    case .replaying(let ids, let dates, let index, let dateIndex, let mismatch):
      guard index < ids.count else {
        mode = .replaying(
          ids: ids, dates: dates, idIndex: index, dateIndex: dateIndex, mismatch: true
        )
        return Self.makeID()
      }
      mode = .replaying(
        ids: ids,
        dates: dates,
        idIndex: index + 1,
        dateIndex: dateIndex,
        mismatch: mismatch
      )
      return ids[index]
    }
  }

  func nextDate() -> Date {
    switch mode {
    case .idle:
      return Date()
    case .recording(let ids, var dates):
      let value = Date()
      dates.append(value)
      mode = .recording(ids: ids, dates: dates)
      return value
    case .replaying(let ids, let dates, let idIndex, let index, let mismatch):
      guard index < dates.count else {
        mode = .replaying(
          ids: ids, dates: dates, idIndex: idIndex, dateIndex: index, mismatch: true
        )
        return Date()
      }
      mode = .replaying(
        ids: ids,
        dates: dates,
        idIndex: idIndex,
        dateIndex: index + 1,
        mismatch: mismatch
      )
      return dates[index]
    }
  }

  private static func makeID() -> String {
    UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
  }
}

public struct WorldDocument: Codable, Equatable, Sendable {
  public static let currentSchemaVersion = 9

  public var schemaVersion: Int
  public var worldID: String {
    willSet { if newValue != worldID { detachJournal() } }
  }
  public var worldName: String
  public var templateApplications: [WorldTemplateApplicationRecord]
  public var agents: [WorldAgentRecord]
  public var histories: [String: [AIConversationMessage]]
  public var providerContinuations: [String: AIProviderContinuation]
  public var credit: CreditServiceSnapshot?

  // The resident arrays contain structural events and the unsealed tail.
  // Ordinary Swift callers still see the complete schema-9 arrays. Editing
  // those arrays explicitly detaches the immutable storage representation.
  var residentEvents: [WorldEvent]
  var residentOperations: [WorldOperationEnvelope]
  var journal: WorldJournal?
  // Public edits can materialize a new history. Keep its base revision
  // separate from the layout so even a replacement that fits in a plain
  // document must compare the original head before overwriting its source.
  var detachedHead: (url: URL, digest: String)?

  public var events: [WorldEvent] {
    get { expandedEvents() }
    _modify {
      detachJournal()
      yield &residentEvents
    }
  }

  public var operations: [WorldOperationEnvelope] {
    get { expandedOperations() }
    _modify {
      detachJournal()
      yield &residentOperations
    }
  }

  public var eventCount: Int { residentEvents.count + (journal?.packedEventCount ?? 0) }
  public var operationCount: Int {
    residentOperations.count + (journal?.packedOperationCount ?? 0)
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.schemaVersion == rhs.schemaVersion && lhs.worldID == rhs.worldID
      && lhs.worldName == rhs.worldName && lhs.templateApplications == rhs.templateApplications
      && lhs.agents == rhs.agents && lhs.histories == rhs.histories
      && lhs.providerContinuations == rhs.providerContinuations && lhs.credit == rhs.credit
      && lhs.eventCount == rhs.eventCount && lhs.operationCount == rhs.operationCount
      && lhs.hasSameHistory(as: rhs)
  }

  enum CodingKeys: String, CodingKey, CaseIterable {
    case schemaVersion, worldID, worldName, templateApplications
    case agents, events, histories, providerContinuations, credit, operations
  }

  public init(
    schemaVersion: Int = WorldDocument.currentSchemaVersion,
    worldID: String = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
    worldName: String = "world",
    templateApplications: [WorldTemplateApplicationRecord] = [],
    agents: [WorldAgentRecord] = [],
    events: [WorldEvent] = [],
    histories: [String: [AIConversationMessage]] = [:],
    providerContinuations: [String: AIProviderContinuation] = [:],
    credit: CreditServiceSnapshot? = nil,
    operations: [WorldOperationEnvelope] = []
  ) {
    self.schemaVersion = schemaVersion
    self.worldID = worldID
    self.worldName = worldName
    self.templateApplications = templateApplications
    self.agents = agents.map { record in
      guard record.equipmentLineage == nil else { return record }
      // Programmatically-created documents are current documents even when a
      // caller supplied a legacy-shaped WorldAgentRecord.  Materialize the
      // same canonical lineage that the decoder would persist instead of
      // allowing a schema-9 document to contain visible equipment without a
      // source/definition/reason.
      let lineage = try! makeAgentEquipmentLineage(
        agentID: record.id,
        genesis: record.genesis,
        worldID: worldID,
        inventory: nil,
        legacyMigration: schemaVersion < WorldDocument.currentSchemaVersion
      )
      return record.withEquipmentLineage(lineage)
    }
    self.residentEvents = events
    self.histories = histories
    self.providerContinuations = providerContinuations
    self.credit = credit
    self.residentOperations = operations
  }

  public init(from decoder: Decoder) throws {
    try rejectUnknownWorldFields(
      decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue)),
      context: "world document"
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let storedVersion = try container.decode(Int.self, forKey: .schemaVersion)
    guard storedVersion == 7 || storedVersion == 8 || storedVersion == Self.currentSchemaVersion
    else {
      throw MikroKhorosError.persistence(
        "unsupported world schema version found \(storedVersion); required \(Self.currentSchemaVersion)"
      )
    }
    let requiredKeys: [CodingKeys] = [
      .worldID, .worldName, .templateApplications, .agents, .events, .histories, .operations,
    ]
    guard requiredKeys.allSatisfy(container.contains) else {
      throw MikroKhorosError.persistence(
        "world document is missing a required schema-\(storedVersion) field"
      )
    }
    if storedVersion == Self.currentSchemaVersion, !container.contains(.providerContinuations) {
      throw MikroKhorosError.persistence(
        "world document is missing a required schema-9 field"
      )
    }
    if storedVersion == Self.currentSchemaVersion {
      // Validate the raw shape before ObjectLineage's legacy-compatible
      // decoder can supply defaults for omitted schema-9 keys.  The three
      // document collections are the only persisted locations that carry
      // concrete materialization lineages.
      try validateCurrentMaterializationEvidence(
        container.decode(JSONValue.self, forKey: .templateApplications),
        context: "world.templateApplications"
      )
      try validateCurrentMaterializationEvidence(
        container.decode(JSONValue.self, forKey: .agents),
        context: "world.agents"
      )
      try validateCurrentMaterializationEvidence(
        container.decode(JSONValue.self, forKey: .events),
        context: "world.events"
      )
    }
    let worldID = try container.decode(String.self, forKey: .worldID)
    schemaVersion = Self.currentSchemaVersion
    self.worldID = worldID
    worldName = try container.decode(String.self, forKey: .worldName)
    let decodedTemplateApplications = try container.decode(
      [WorldTemplateApplicationRecord].self,
      forKey: .templateApplications
    )
    templateApplications =
      storedVersion < Self.currentSchemaVersion
      ? decodedTemplateApplications.map(legacyMigrationApplication)
      : decodedTemplateApplications
    let decodedAgents = try container.decode([WorldAgentRecord].self, forKey: .agents)
    if storedVersion == Self.currentSchemaVersion {
      guard decodedAgents.allSatisfy({ $0.equipmentLineage != nil }) else {
        throw MikroKhorosError.persistence(
          "schema-9 world document is missing visible agent equipment lineage"
        )
      }
      agents = decodedAgents
    } else {
      // Schema 7/8 never persisted equipment lineage.  Migrate the six
      // lifecycle instances by their existing genesis IDs; this preserves
      // object identity and lets replay rebuild private state from the old
      // event journal.  The resulting in-memory document is schema 9 and is
      // durably written by WorldStore.loadMigratingIfNeeded.
      agents = try decodedAgents.map { record in
        guard record.equipmentLineage == nil else { return record }
        let lineage = try makeAgentEquipmentLineage(
          agentID: record.id,
          genesis: record.genesis,
          worldID: worldID,
          inventory: nil,
          legacyMigration: true
        )
        return record.withEquipmentLineage(lineage)
      }
    }
    for record in agents {
      guard let equipment = record.equipmentLineage else {
        throw MikroKhorosError.persistence(
          "schema-9 world document is missing visible agent equipment lineage"
        )
      }
      try validateAgentEquipmentLineage(
        equipment,
        agentID: record.id,
        genesis: record.genesis,
        worldID: worldID
      )
    }
    let decodedEvents = try container.decode([WorldEvent].self, forKey: .events)
    // ObjectDeploymentSnapshot gained explicit materialization evidence in
    // schema 9.  The old decoder necessarily supplies the compatibility
    // default `.deployment`; turn only those legacy records into the
    // deterministic `.legacyMigration` reason before the document becomes a
    // current schema-9 value.  This keeps old concrete IDs/state intact while
    // making the migration visible to replay and future validation.
    residentEvents =
      storedVersion < Self.currentSchemaVersion
      ? decodedEvents.map(legacyMigrationEvent)
      : decodedEvents
    histories = try container.decode(
      [String: [AIConversationMessage]].self,
      forKey: .histories
    )
    providerContinuations =
      storedVersion == 7
      ? [:]
      : try container.decode(
        [String: AIProviderContinuation].self,
        forKey: .providerContinuations
      )
    credit = try container.decodeIfPresent(CreditServiceSnapshot.self, forKey: .credit)
    residentOperations = try container.decode([WorldOperationEnvelope].self, forKey: .operations)
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try encodeFields { key, value in
      try container.encode(value, forKey: key)
    }
  }

  /// Storage and ordinary Codable share the exact same fields and validation.
  /// Only the storage path slices the journal before allocating the next part.
  func encodedForStorage(maximumBytes: Int) throws -> Data {
    var json = try BoundedWorldJSON(maximumBytes: maximumBytes)
    if journal != nil {
      try forEachExportChunk { try json.chunk($0) }
      return try json.finish()
    }
    try encodeFields { key, value in
      try json.key(key.rawValue)
      switch key {
      case .events: try json.array(events)
      case .operations: try json.array(operations)
      case .agents: try json.array(agents)
      case .templateApplications: try json.array(templateApplications)
      default: try json.value(value)
      }
    }
    return try json.finish()
  }

  func encodeFields(
    expandJournal: Bool = true, _ field: (CodingKeys, any Encodable) throws -> Void
  ) throws {
    guard schemaVersion == Self.currentSchemaVersion else {
      throw MikroKhorosError.persistence(
        "unsupported world schema version found \(schemaVersion); required \(Self.currentSchemaVersion)"
      )
    }
    guard agents.allSatisfy({ $0.equipmentLineage != nil }) else {
      throw MikroKhorosError.persistence(
        "schema-9 world document cannot omit visible agent equipment lineage"
      )
    }
    // Stable lexical order, also used by the compact on-disk writer.
    try field(.agents, agents)
    if let credit { try field(.credit, credit) }
    try field(.events, expandJournal ? events : [])
    try field(.histories, histories)
    try field(.operations, expandJournal ? operations : [])
    try field(.providerContinuations, providerContinuations)
    try field(.schemaVersion, schemaVersion)
    try field(.templateApplications, templateApplications)
    try field(.worldID, worldID)
    try field(.worldName, worldName)
  }
}

/// A persistent, event-sourced world. Custom hosts may use the lower-level
/// library directly and provide their own object snapshot storage.
private struct WorldOperationIdentity: Hashable {
  let operationID: String
  let actionIndex: UInt64
}

/// Returns the two exact arguments of the persisted buy action. Agent action
/// syntax deliberately keeps the merchant as the invocation target rather
/// than serializing it in the command, so the signed purchase record remains
/// the authority for that target.
private func persistedPurchaseActionArguments(
  _ command: String
) -> (itemSelector: String, walletID: String)? {
  let parts = command.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
  guard parts.count == 2, (try? AgentActionCatalog.kind(for: String(parts[0]))) == .object,
    let invocation = try? ObjectInvocation.parse(String(parts[1])),
    invocation.function.lowercased() == "buy", invocation.arguments.count == 2,
    !invocation.arguments[0].isEmpty, !invocation.arguments[1].isEmpty
  else { return nil }
  return (invocation.arguments[0], invocation.arguments[1])
}

private struct ReplayWalletLocation: Equatable {
  let ownerID: String?
  let locationCommitment: String
}

private struct ReplayCustodyTransition: Equatable {
  let walletID: String
  let oldOwner: String?
  let newOwner: String?
  let oldLocationCommitment: String
  let newLocationCommitment: String
  /// Model actions carry an explicit composite operation identity. Non-action
  /// graph events leave this nil and are matched against the next system
  /// custody envelope in journal order.
  let operation: WorldOperationIdentity?
}

private struct ObjectiveAcknowledgementKey: Hashable {
  let boardID: String
  let objectiveID: String
  let eventID: String

  var receiptValue: String { "\(boardID)#\(objectiveID)#\(eventID)" }
}

public final class WorldRuntime {
  private static let maximumRestockBatchCount = 10_000
  public private(set) var document: WorldDocument
  public let configuration: RuntimeConfiguration
  public private(set) var harness: Harness
  public private(set) var creditService: CreditService
  public let inventory: InventoryStore?
  public private(set) var listeners: Set<String> = []
  public private(set) var reports: [ObjectReport] = []
  /// Host-owned human notices emitted by world-local merchant Using rules.
  /// Object-package notifications remain exposed through `reports` until the
  /// compatibility projection is renamed by the SDK host.
  public private(set) var restockNotifications: [RestockNotification] = []
  /// Holds a notice produced inside an agent action until the action's own
  /// journal event is written.  Purchase claims happen before the restock
  /// callback, while the action event is the replay boundary; ordering the
  /// notice after it lets replay validate the post-purchase stock exactly.
  private var pendingRestockNotifications: [RestockNotification] = []
  // Automatic stock updates precede the action batch in the journal. An
  // exhaustion flag on a still-full shelf needs a matching signed sale in
  // that batch, followed immediately by its exact notification.
  private var pendingExhaustionSales: [String: RestockRule] = [:]
  private var expectedExhaustionNotices: [RestockNotification] = []
  public private(set) var restockRules: [String: RestockRule] = [:]
  private var activityWindow = WorldActivityWindow()
  public var activity: [ActivityRecord] { activityWindow.ordered }
  private var operationIndex = WorldOperationIndex()
  // Includes invocation identities consumed by the sealed operations.
  private var archivedOperations = Set<String>()
  private var sessions: [String: AgentSession] = [:]
  private let productRoot: URL
  private var entropy: WorldEntropy
  private let inventoryReferenceOwner: String
  /// Operation envelopes are persisted in both the ordered event journal and
  /// the compact operation index. This set is replay-local state; it is never
  /// serialized and therefore cannot become a second source of truth.
  private var replayedOperationEnvelopes: [WorldOperationIdentity: WorldOperationEnvelope] = [:]
  /// During action replay, a financial record must be applied before its
  /// command (so the command observes the same idempotent ledger result),
  /// while a custody record must be applied after the command (so its signed
  /// old/new location boundary is measured against the command's graph
  /// transition).  The envelope event itself still performs the durable
  /// unread/activity/object side effects in journal order.
  private var preappliedReplayOperationEnvelopes: Set<WorldOperationIdentity> = []
  private var pendingReplayCustodyTransitions: [ReplayCustodyTransition] = []
  private var replayedObjectiveAcknowledgements: Set<String> = []
  private var replayedMessengerAcknowledgements: Set<String> = []
  /// Notification identities are retained for the whole replay, not only in
  /// the bounded human-facing projection. Otherwise an old event could be
  /// duplicated after the visible notification list evicts it.
  private var replayedRestockNotificationIDs: Set<String> = []
  /// Restock events may precede the source-cleanup event that explains a
  /// later world-binding change.  These IDs are deferred only while replay is
  /// active; the matching cleanup event must consume them before the journal
  /// can be accepted.
  private var deferredRestockRuleBindingChecks: Set<String> = []
  /// Cleanup events carry an identity independent of their source.  This
  /// allows a source to leave and later re-enter the same world while making
  /// an exact duplicate (including an all-empty event) impossible to replay.
  private var appliedInventoryUsingCleanupIDs: Set<String> = []
  /// During journal replay, historical restock-rule events must be checked
  /// against the event prefix that existed at that point.  Looking at the
  /// final journal would make an earlier `restockRuleCreated` event appear to
  /// contain future purchase/restock deployments and would reject a valid
  /// world as soon as the rule was used more than once.
  private var replayEventIndex: Int?
  private let retainInventoryReferencesEnabled: Bool
  private var inventoryReferencesReleased = false

  public init(
    document: WorldDocument = WorldDocument(),
    configuration: RuntimeConfiguration = .defaults,
    inventory: InventoryStore? = nil,
    treasuryAuthority: TreasuryAuthorityState? = nil,
    productRoot: URL = MikroKhorosPaths.root,
    retainInventoryReferences: Bool = true
  ) throws {
    try configuration.validate()
    guard document.schemaVersion == WorldDocument.currentSchemaVersion else {
      throw MikroKhorosError.persistence(
        "unsupported world schema version found \(document.schemaVersion); required \(WorldDocument.currentSchemaVersion)"
      )
    }
    guard !document.worldName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      document.worldName.count <= 128,
      !document.worldName.contains(where: \.isNewline)
    else {
      throw MikroKhorosError.runtime(
        "world.name_invalid",
        "world names must be a non-empty single line of at most 128 characters"
      )
    }
    guard document.agents.count <= 10_000,
      document.residentEvents.count <= WorldJournal.maximumResidentEvents,
      document.eventCount <= WorldJournal.maximumEvents
    else {
      throw MikroKhorosError.persistence("world exceeds the supported record limits")
    }
    let agentIDs = document.agents.map(\.id)
    guard Set(agentIDs).count == agentIDs.count else {
      throw MikroKhorosError.persistence("world contains duplicate agent identities")
    }
    guard document.histories.count <= document.agents.count,
      document.histories.keys.allSatisfy({ agentIDs.contains($0) })
    else {
      throw MikroKhorosError.persistence("world contains history for an unknown agent")
    }
    guard document.providerContinuations.count <= document.agents.count,
      document.providerContinuations.keys.allSatisfy({ agentIDs.contains($0) })
    else {
      throw MikroKhorosError.persistence(
        "world contains a provider continuation for an unknown agent"
      )
    }
    do {
      let persistenceLimits = RuntimeLimits.persistenceValidation(
        maximumCharacters: configuration.runtime.maximumWorldBytes
      )
      for history in document.histories.values {
        try PromptSafety.validateModelHistory(history, limits: persistenceLimits)
      }
    } catch {
      throw MikroKhorosError.persistence("world contains invalid model history")
    }
    for record in document.agents {
      guard let equipment = record.equipmentLineage else {
        throw MikroKhorosError.persistence(
          "schema-9 world document is missing visible agent equipment lineage"
        )
      }
      try validateAgentEquipmentLineage(
        equipment,
        agentID: record.id,
        genesis: record.genesis,
        worldID: document.worldID
      )
    }

    let persistedCredit = document.credit
    let entropy = WorldEntropy()
    self.entropy = entropy
    self.productRoot = productRoot.resolvingSymlinksInPath().standardizedFileURL
    self.inventoryReferenceOwner = InventoryIdentity.make()
    self.document = document
    self.configuration = configuration
    self.operationIndex = try WorldOperationIndex(document.residentOperations)
    self.inventory = inventory
    self.retainInventoryReferencesEnabled = retainInventoryReferences
    let world = try createWorld(name: document.worldName, hash: document.worldID)
    self.harness = try Harness(
      world: world,
      limits: configuration.runtime,
      runtimeIdentityProvider: { entropy.nextID() },
      runtimeDateProvider: { entropy.nextDate() },
      requiresMaterializationEvidence: true
    )
    let creditSnapshotForRuntime: CreditServiceSnapshot?
    if let persistedCredit {
      // The compact snapshot is the final signed chain, not a registration
      // cache. Start replay from an empty derived service and apply that chain
      // as one verified checkpoint below; registration records may be
      // interleaved with later financial operations.
      creditSnapshotForRuntime = CreditServiceSnapshot(
        schemaVersion: persistedCredit.schemaVersion,
        worldID: persistedCredit.worldID,
        authority: persistedCredit.authority,
        chain: []
      )
    } else {
      creditSnapshotForRuntime = nil
    }
    if let treasuryAuthority {
      let authorityState: TreasuryAuthorityState
      if let persistedCredit {
        // JSON date encoding may normalize sub-second creation precision. The
        // cryptographic pin is the authority identity; use the persisted
        // document for verification while retaining the explicitly supplied
        // signer for live mutations.
        let pin = TreasuryAuthorityPin(
          keyID: persistedCredit.authority.keyID,
          publicKey: persistedCredit.authority.publicKey
        )
        guard pin.matches(treasuryAuthority.authority), treasuryAuthority.pinMatches else {
          throw MikroKhorosError.persistence(
            "treasury authority pin does not match the world snapshot")
        }
        authorityState = TreasuryAuthorityState(
          authority: persistedCredit.authority,
          signer: treasuryAuthority.signer,
          pinMatches: true
        )
      } else {
        authorityState = treasuryAuthority
      }
      self.creditService = try CreditService(
        worldID: world.hash,
        snapshot: creditSnapshotForRuntime,
        authority: authorityState.authority,
        authorityState: authorityState
      )
    } else if let snapshot = document.credit {
      // A persisted authority pin is sufficient for deterministic verification;
      // without its matching credential this runtime is deliberately read-only.
      self.creditService = try CreditService(
        worldID: world.hash,
        snapshot: creditSnapshotForRuntime ?? snapshot,
        authority: snapshot.authority
      )
    } else {
      throw MikroKhorosError.runtime(
        "wallet.authority_unavailable",
        "the world has no pinned treasury authority; load or bootstrap one before creating agents"
      )
    }
    // Build the concrete graph before attaching credit. Harness registration
    // uses a canonical location commitment supplied below; attaching the
    // service first would sign registrations with an unverified placeholder
    // and make the persisted graph and ledger disagree.
    try harness.setCreditService(nil)
    for record in document.agents {
      let equipment = try validatedEquipmentLineage(for: record)
      let backpack = try createBackpack(
        hash: record.genesis.backpack,
        scratchpadHash: record.genesis.scratchpad,
        messengerHash: record.genesis.messenger,
        calculatorHash: record.genesis.calculator,
        walletHash: record.genesis.wallet,
        backpackLineage: equipment.backpack,
        scratchpadLineage: equipment.scratchpad,
        messengerLineage: equipment.messenger,
        calculatorLineage: equipment.calculator,
        walletLineage: equipment.wallet
      )
      let agent = try harness.createAgent(
        name: record.name,
        maximumActionsPerResponse: record.maximumActionsPerResponse,
        hash: record.id,
        backpack: backpack
      )
      if let profile = record.initialProfile {
        try harness.attachProfile(profile, to: agent)
      }
      sessions[agent.hash] = AgentSession(
        harness: harness,
        agent: agent,
        history: document.histories[agent.hash] ?? [],
        providerContinuation: document.providerContinuations[agent.hash],
        workingDirectory: Self.providerWorkingDirectory(
          profile: record.initialProfile,
          productRoot: self.productRoot,
          worldID: document.worldID,
          agentID: agent.hash
        )
      )
    }
    let locationIndex = try ObjectLocationIndex(
      world: harness.world,
      registeredObjects: harness.objects,
      agents: harness.agents,
      maxDepth: try worldLocationIndexDepth(
        configuration.runtime.maximumObjectInvocationDepth
      )
    )
    var bootstrapCreditRecords: [SignedCreditRecord] = []
    if persistedCredit == nil {
      for agent in harness.agents {
        let before = creditService.chain
        _ = try creditService.register(
          walletID: agent.wallet.hash,
          agentID: agent.hash,
          backpackID: agent.backpack.hash,
          locationCommitment: try locationIndex.locationCommitment(for: agent.wallet.hash),
          actor: .system
        )
        bootstrapCreditRecords.append(
          contentsOf: try creditRecords(after: creditService.chain, comparedTo: before)
        )
      }
    }
    try harness.setCreditService(creditService, registerMissingWallets: false)
    if persistedCredit == nil {
      self.document.credit = creditService.snapshot()
    }
    if persistedCredit == nil {
      for record in bootstrapCreditRecords {
        try appendCreditOperation(
          records: [record],
          actor: CreditActor.system.rawValue
        )
      }
    }
    harness.setWorldReplayMode(true)
    try validatePersistedAgentActionBindings()
    try replayJournal()
    replayEventIndex = nil
    harness.setWorldReplayMode(false)
    try validatePersistedOperationJournal(expectedCredit: persistedCredit)
    replayedOperationEnvelopes.removeAll()
    // Restock events are replayed before a later source-cleanup event in the
    // journal.  Validate the complete source binding after the journal has
    // finished instead of allowing a future cleanup record to act as a
    // wildcard for an earlier malformed rule.
    guard deferredRestockRuleBindingChecks.isEmpty else {
      throw MikroKhorosError.persistence(
        "the world journal leaves restock source bindings unresolved"
      )
    }
    try validateInventoryArtifacts()
    try validateLoadedWorldState()
    harness.setHumanReportHandler { [weak self] object, draft in
      try self?.deliverReport(from: object, draft: draft)
    }
    harness.setObjectStateChangeHandler { [weak self] object in
      guard let self, let stateful = object as? RuntimeAdapterObject else { return }
      self.document.residentEvents.append(
        .objectStateChanged(
          objectID: object.hash,
          adapterID: stateful.runtimeAdapterID,
          adapterVersion: stateful.runtimeAdapterVersion,
          state: stateful.runtimeAdapterState,
          instanceRevision: object.instanceRevision,
          durability: object.durability
        )
      )
    }
    harness.setExternalEffectHandler { [weak self] id, object, operation, result, timestamp in
      self?.document.residentEvents.append(
        .externalEffectReceipt(
          id: id,
          objectID: object.hash,
          operation: operation,
          result: result,
          timestamp: timestamp
        )
      )
    }
    harness.setHumanMessageHandler { [weak self] agent, message in
      guard let self else { return }
      // Harness creates the source transcript before invoking this callback.
      // Bind that live thread to the exact Agent contact at the persistence
      // boundary, matching the legacy replay path below. Without this, an
      // Agent -> human message is invisible to a live Contacts -> Threads
      // projection until the world is reloaded.
      try self.bindHumanMessageThread(agent, message: message)
      guard !self.harness.isAgentActionOperationActive else { return }
      self.document.residentEvents.append(
        .humanMessage(
          agentID: agent.hash,
          id: message.id,
          body: message.body,
          sender: message.sender,
          senderAgentID: message.senderAgentID,
          threadID: message.threadID,
          priority: message.priority,
          timestamp: message.timestamp
        )
      )
    }
    harness.setNestedInvocationHandler {
      [weak self] identity, source, target, function, result in
      self?.document.residentEvents.append(
        .nestedInvocationReceipt(
          rootInvocationID: identity.rootInvocationID,
          currentInvocationID: identity.currentInvocationID,
          callingObjectID: source.hash,
          targetObjectID: target.hash,
          originalAgentID: identity.originalAgentID,
          function: function,
          result: result,
          depth: identity.callDepth
        )
      )
    }
    harness.setInventoryRestockHandler { [weak self] item, merchant in
      try self?.prepareAutomaticRestock(for: item, merchant: merchant)
    }
    if retainInventoryReferencesEnabled {
      retainActiveInventoryReferences()
    }
  }

  deinit {
    releaseInventoryReferences()
  }

  /// A long-lived writer adopts the new page list before returning to its
  /// transaction. runLoaded restores both indexes from the prior document
  /// if the final product commit fails.
  package func persistForTransaction(to url: URL) throws {
    let mounted = try WorldStore.persist(
      document, to: url, maximumBytes: configuration.runtime.maximumWorldBytes)
    guard let next = mounted.journal else { return }
    let prior = document.journal
    let extended =
      prior.map {
        !$0.needsReseal && $0.url == next.url && !$0.pages.isEmpty
          && next.pages.starts(with: $0.pages)
      } ?? false
    if !extended { archivedOperations.removeAll(keepingCapacity: true) }
    let first = extended ? (prior?.runs.count ?? 0) : 0
    for run in next.runs.dropFirst(first) {
      try run.reserveIdentities(in: &archivedOperations)
    }
    if !extended || next.packedOperationCount != prior?.packedOperationCount {
      operationIndex = try WorldOperationIndex(mounted.residentOperations)
    }
    document = mounted
  }

  /// Rebuilds the in-memory aggregate from the last committed document after
  /// a failed cross-file management transaction.  Restoring only the JSON
  /// files (or only Inventory) leaves the live Harness graph ahead of disk;
  /// the next save can then resurrect a deleted object or Using record.  The
  /// rebuilt runtime replays the exact prior journal, while the existing
  /// CreditService is restored in place so its signing capability is not
  /// downgraded to verify-only mode.
  package func restoreRuntimeState(
    from priorDocument: WorldDocument,
    creditSnapshot: CreditServiceSnapshot
  ) throws {
    var document = priorDocument
    document.credit = creditSnapshot
    let rebuilt = try WorldRuntime(
      document: document,
      configuration: configuration,
      inventory: inventory,
      treasuryAuthority: nil,
      productRoot: productRoot,
      retainInventoryReferences: false
    )

    let existingCreditService = creditService
    try existingCreditService.restore(creditSnapshot)

    self.document = document
    self.harness = rebuilt.harness
    // The replacement harness captures this exact tape in its identity
    // and date providers. A retry must record from the same instance.
    self.entropy = rebuilt.entropy
    self.creditService = existingCreditService
    try self.harness.setCreditService(existingCreditService, registerMissingWallets: false)
    self.listeners = rebuilt.listeners
    self.reports = rebuilt.reports
    self.restockNotifications = rebuilt.restockNotifications
    self.pendingRestockNotifications = rebuilt.pendingRestockNotifications
    self.restockRules = rebuilt.restockRules
    self.activityWindow = rebuilt.activityWindow
    self.operationIndex = rebuilt.operationIndex
    self.archivedOperations = rebuilt.archivedOperations
    self.sessions = rebuilt.sessions
    self.replayedOperationEnvelopes = rebuilt.replayedOperationEnvelopes
    self.preappliedReplayOperationEnvelopes = rebuilt.preappliedReplayOperationEnvelopes
    self.pendingReplayCustodyTransitions = rebuilt.pendingReplayCustodyTransitions
    self.replayedObjectiveAcknowledgements = rebuilt.replayedObjectiveAcknowledgements
    self.replayedMessengerAcknowledgements = rebuilt.replayedMessengerAcknowledgements
    self.replayedRestockNotificationIDs = rebuilt.replayedRestockNotificationIDs
    self.deferredRestockRuleBindingChecks = rebuilt.deferredRestockRuleBindingChecks
    self.appliedInventoryUsingCleanupIDs = rebuilt.appliedInventoryUsingCleanupIDs
    self.replayEventIndex = rebuilt.replayEventIndex
    installRuntimeHandlers()
    if retainInventoryReferencesEnabled, !inventoryReferencesReleased {
      retainActiveInventoryReferences()
    }
  }

  /// Rebinds callbacks after replacing the Harness during in-memory recovery.
  /// The initializers of a temporary rebuilt runtime install callbacks that
  /// capture that temporary instance; retaining those closures would silently
  /// drop future events once the temporary object is released.
  private func installRuntimeHandlers() {
    harness.setHumanReportHandler { [weak self] object, draft in
      try self?.deliverReport(from: object, draft: draft)
    }
    harness.setObjectStateChangeHandler { [weak self] object in
      guard let self, let stateful = object as? RuntimeAdapterObject else { return }
      self.document.residentEvents.append(
        .objectStateChanged(
          objectID: object.hash,
          adapterID: stateful.runtimeAdapterID,
          adapterVersion: stateful.runtimeAdapterVersion,
          state: stateful.runtimeAdapterState,
          instanceRevision: object.instanceRevision,
          durability: object.durability
        )
      )
    }
    harness.setExternalEffectHandler { [weak self] id, object, operation, result, timestamp in
      self?.document.residentEvents.append(
        .externalEffectReceipt(
          id: id,
          objectID: object.hash,
          operation: operation,
          result: result,
          timestamp: timestamp
        )
      )
    }
    harness.setHumanMessageHandler { [weak self] agent, message in
      guard let self else { return }
      // Keep the replacement Harness used by transaction rollback subject to
      // the same exact-contact invariant as the initial runtime.
      try self.bindHumanMessageThread(agent, message: message)
      guard !self.harness.isAgentActionOperationActive else { return }
      self.document.residentEvents.append(
        .humanMessage(
          agentID: agent.hash,
          id: message.id,
          body: message.body,
          sender: message.sender,
          senderAgentID: message.senderAgentID,
          threadID: message.threadID,
          priority: message.priority,
          timestamp: message.timestamp
        )
      )
    }
    harness.setNestedInvocationHandler {
      [weak self] identity, source, target, function, result in
      self?.document.residentEvents.append(
        .nestedInvocationReceipt(
          rootInvocationID: identity.rootInvocationID,
          currentInvocationID: identity.currentInvocationID,
          callingObjectID: source.hash,
          targetObjectID: target.hash,
          originalAgentID: identity.originalAgentID,
          function: function,
          result: result,
          depth: identity.callDepth
        )
      )
    }
    harness.setInventoryRestockHandler { [weak self] item, merchant in
      try self?.prepareAutomaticRestock(for: item, merchant: merchant)
    }
  }

  /// Makes a live Agent -> human source transcript address the exact Agent
  /// contact. The low-level Harness remains usable without a WorldRuntime,
  /// so this invariant belongs here, alongside the durable `.humanMessage`
  /// event that replay uses to reconstruct the contact.
  private func bindHumanMessageThread(
    _ agent: Agent,
    message: MessengerMessage
  ) throws {
    let messenger = try harness.messenger(for: agent)
    let title =
      messenger.threads.first(where: { $0.id == message.threadID })?.title
      ?? (message.threadID == "#1" ? "Messages" : "Human funding requests")
    _ = try messenger.ensureThread(
      id: message.threadID,
      title: title,
      contact: .agent(agent.hash)
    )
  }

  @discardableResult
  public func createAgent(
    name: String,
    maximumActionsPerResponse: Int? = nil
  ) throws -> Agent {
    let resolvedMaximum =
      maximumActionsPerResponse ?? configuration.agents.maximumActionsPerResponse
    let genesis = AgentGenesisIDs()
    let agentID = InventoryIdentity.make()
    let equipment = try makeAgentEquipmentLineage(
      agentID: agentID,
      genesis: genesis,
      worldID: document.worldID,
      inventory: inventory,
      legacyMigration: false
    )
    let backpack = try createBackpack(
      hash: genesis.backpack,
      scratchpadHash: genesis.scratchpad,
      messengerHash: genesis.messenger,
      calculatorHash: genesis.calculator,
      walletHash: genesis.wallet,
      backpackLineage: equipment.backpack,
      scratchpadLineage: equipment.scratchpad,
      messengerLineage: equipment.messenger,
      calculatorLineage: equipment.calculator,
      walletLineage: equipment.wallet
    )
    let previousChain = creditService.chain
    try harness.setCreditService(nil)
    let agent: Agent
    do {
      agent = try harness.createAgent(
        name: name,
        maximumActionsPerResponse: resolvedMaximum,
        hash: agentID,
        backpack: backpack
      )
      try registerNewAgentWallet(agent)
      try harness.setCreditService(creditService)
    } catch {
      try? harness.setCreditService(creditService)
      throw error
    }
    document.agents.append(
      WorldAgentRecord(
        id: agentID,
        name: name,
        maximumActionsPerResponse: resolvedMaximum,
        genesis: genesis,
        equipmentLineage: equipment
      )
    )
    sessions[agent.hash] = AgentSession(
      harness: harness,
      agent: agent,
      workingDirectory: Self.providerWorkingDirectory(
        profile: nil,
        productRoot: productRoot,
        worldID: document.worldID,
        agentID: agent.hash
      )
    )
    document.credit = creditService.snapshot()
    try appendCreditOperation(
      records: creditRecords(after: creditService.chain, comparedTo: previousChain),
      actor: "system"
    )
    return agent
  }

  /// Registers a user-owned agent identity with this world before placement.
  public func registerAgent(_ source: UserAgentRecord) throws -> Agent {
    if let existing = harness.findAgent(source.id) {
      guard let snapshot = document.agents.first(where: { $0.id == source.id }),
        snapshot.name == source.name, snapshot.genesis == source.genesis
      else {
        throw MikroKhorosError.persistence(
          "the world agent snapshot conflicts with the user agent catalog"
        )
      }
      return existing
    }
    let equipment = try makeAgentEquipmentLineage(
      agentID: source.id,
      genesis: source.genesis,
      worldID: document.worldID,
      inventory: inventory,
      legacyMigration: false
    )
    let backpack = try createBackpack(
      hash: source.genesis.backpack,
      scratchpadHash: source.genesis.scratchpad,
      messengerHash: source.genesis.messenger,
      calculatorHash: source.genesis.calculator,
      walletHash: source.genesis.wallet,
      backpackLineage: equipment.backpack,
      scratchpadLineage: equipment.scratchpad,
      messengerLineage: equipment.messenger,
      calculatorLineage: equipment.calculator,
      walletLineage: equipment.wallet
    )
    let previousChain = creditService.chain
    try harness.setCreditService(nil)
    let agent: Agent
    do {
      agent = try harness.createAgent(
        name: source.name,
        maximumActionsPerResponse: source.maximumActionsPerResponse,
        hash: source.id,
        backpack: backpack
      )
      try registerNewAgentWallet(agent)
      try harness.setCreditService(creditService)
    } catch {
      try? harness.setCreditService(creditService)
      throw error
    }
    if let profile = source.profile {
      try harness.attachProfile(profile, to: agent)
    }
    document.agents.append(
      WorldAgentRecord(
        id: source.id,
        name: source.name,
        maximumActionsPerResponse: source.maximumActionsPerResponse,
        genesis: source.genesis,
        initialProfile: source.profile,
        equipmentLineage: equipment
      )
    )
    sessions[agent.hash] = AgentSession(
      harness: harness,
      agent: agent,
      workingDirectory: Self.providerWorkingDirectory(
        profile: source.profile,
        productRoot: productRoot,
        worldID: document.worldID,
        agentID: agent.hash
      )
    )
    document.credit = creditService.snapshot()
    try appendCreditOperation(
      records: creditRecords(after: creditService.chain, comparedTo: previousChain),
      actor: "system"
    )
    return agent
  }

  /// Applies current user-level settings after the world journal has replayed.
  public func synchronizeAgent(_ source: UserAgentRecord) throws {
    guard let agent = harness.findAgent(source.id),
      let snapshot = document.agents.first(where: { $0.id == source.id }),
      snapshot.name == source.name, snapshot.genesis == source.genesis
    else {
      throw MikroKhorosError.persistence(
        "the world agent snapshot conflicts with the user agent catalog"
      )
    }
    try harness.setMaximumActionsPerResponse(source.maximumActionsPerResponse, for: agent)
    let priorProfile = agent.aiProfile
    if let profile = source.profile {
      try harness.attachProfile(profile, to: agent)
    } else {
      harness.detachProfile(from: agent)
    }
    if let session = sessions[agent.hash] {
      session.configureProvider(
        profile: source.profile,
        workingDirectory: Self.providerWorkingDirectory(
          profile: source.profile,
          productRoot: productRoot,
          worldID: document.worldID,
          agentID: agent.hash
        )
      )
      if priorProfile != source.profile {
        document.providerContinuations.removeValue(forKey: agent.hash)
      }
    }
  }

  public func setMaximumActionsPerResponse(_ value: Int, for agent: Agent) throws {
    _ = try record(for: agent)
    try harness.setMaximumActionsPerResponse(value, for: agent)
    document.residentEvents.append(
      .configureAgent(
        agentID: agent.hash,
        maximumActionsPerResponse: value
      )
    )
  }

  @discardableResult
  public func addAgent(
    _ agent: Agent,
    at coordinate: Coordinate = .origin,
    autoAdapt: Bool = false
  ) throws -> AgentPlacement {
    let record = try record(for: agent)
    let eye =
      agent.hasEnteredWorld
      ? nil
      : try EyeObject(
        lineage: try validatedEquipmentLineage(for: record).eye,
        hash: record.genesis.eye
      )
    let placement = try harness.addAgent(agent, at: coordinate, autoAdapt: autoAdapt, eye: eye)
    document.residentEvents.append(
      .addAgent(agentID: agent.hash, coordinate: coordinate, autoAdapt: autoAdapt)
    )
    try announceThroughAthena(
      "\(agent.name) entered the world at \(harness.agentPath(agent))."
    )
    return placement
  }

  public func removeAgent(_ agent: Agent) throws {
    let name = agent.name
    try harness.removeAgentFromWorld(agent)
    sessions[agent.hash]?.invalidateProviderContinuation()
    document.providerContinuations.removeValue(forKey: agent.hash)
    document.residentEvents.append(.removeAgent(agentID: agent.hash))
    try announceThroughAthena("\(name) left the world.")
  }

  public func attachProfile(_ profile: AIProfile, to agent: Agent) throws {
    try harness.attachProfile(profile, to: agent)
    sessions[agent.hash]?.configureProvider(
      profile: profile,
      workingDirectory: Self.providerWorkingDirectory(
        profile: profile,
        productRoot: productRoot,
        worldID: document.worldID,
        agentID: agent.hash
      )
    )
    document.providerContinuations.removeValue(forKey: agent.hash)
    document.residentEvents.append(.attachProfile(agentID: agent.hash, profile: profile))
  }

  public func detachProfile(from agent: Agent) throws {
    _ = try record(for: agent)
    harness.detachProfile(from: agent)
    sessions[agent.hash]?.configureProvider(
      profile: nil,
      workingDirectory: Self.providerWorkingDirectory(
        profile: nil,
        productRoot: productRoot,
        worldID: document.worldID,
        agentID: agent.hash
      )
    )
    document.providerContinuations.removeValue(forKey: agent.hash)
    document.residentEvents.append(.detachProfile(agentID: agent.hash))
  }

  @discardableResult
  public func run(_ response: String, for agent: Agent) throws -> AgentTurn {
    try runTurn(response, for: agent, observe: true)
  }

  package func runExperimentTurn(_ response: String, for agent: Agent) throws -> AgentTurnStatus {
    try runTurn(response, for: agent, observe: false).status
  }

  private func runTurn(_ response: String, for agent: Agent, observe: Bool) throws -> AgentTurn {
    let session = try session(for: agent)
    let previousChain = creditService.chain
    entropy.beginRecording()
    let operationID = harness.nextRuntimeIdentity()
    let purchases = capturePurchases(in: session, operationID: operationID)
    defer { session.recordPurchase = nil }
    let turn = session.runTurn(response, operationID: operationID, observe: observe)
    let generated = entropy.finishRecording()
    let activities = actionActivity(
      operationID: operationID,
      agentID: agent.hash,
      turn: turn
    )
    let actionPairs = turn.results.compactMap { result -> (index: UInt64, command: String)? in
      guard let command = result.command, result.index > 0 else { return nil }
      return (index: UInt64(result.index - 1), command: command)
    }
    let commands = actionPairs.map(\.command)
    let actionIndexes = actionPairs.map(\.index)
    let drained = turn.events.contains { if case .broadcast = $0 { true } else { false } }
    if !commands.isEmpty || drained {
      document.residentEvents.append(
        .actions(
          operationID: operationID,
          agentID: agent.hash,
          commands: commands,
          actionIndexes: actionIndexes,
          drainedBroadcasts: drained,
          generatedIDs: generated.ids,
          generatedDates: generated.dates
        )
      )
    }
    flushPendingRestockNotifications()
    document.credit = creditService.snapshot()
    try appendCreditOperation(
      records: creditRecords(after: creditService.chain, comparedTo: previousChain),
      actor: CreditActor.agent.rawValue,
      operationID: operationID,
      purchases: purchases,
      activity: activities
    )
    appendActivity(activities)
    return turn
  }

  @discardableResult
  public func sendMessage(
    to agent: Agent,
    body: String,
    sender: String = "user",
    senderAgentID: String? = nil,
    threadID: String = "#1",
    priority: BroadcastPriority? = nil,
    timestamp: Date = Date()
  ) throws -> MessengerMessage {
    let messenger = try harness.messenger(for: agent)
    let contact = MessengerContact.agent(agent.hash)
    if !messenger.threads.contains(where: { $0.id == threadID }) {
      _ = try messenger.ensureThread(
        id: threadID,
        title: threadID == "#1" ? "Messages" : threadID,
        contact: contact
      )
      document.residentEvents.append(
        .messengerThreadCreated(
          messengerID: messenger.hash,
          threadID: threadID,
          title: threadID == "#1" ? "Messages" : threadID,
          contact: contact
        )
      )
    } else {
      _ = try messenger.ensureThread(
        id: threadID,
        title: threadID,
        contact: contact
      )
    }
    let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    let message = try harness.deliverMessage(
      to: messenger,
      body: body,
      id: id,
      sender: sender,
      senderAgentID: senderAgentID,
      threadID: threadID,
      priority: priority,
      timestamp: timestamp
    )
    document.residentEvents.append(
      .message(
        messengerID: messenger.hash,
        id: id,
        body: body,
        sender: sender,
        senderAgentID: senderAgentID,
        threadID: threadID,
        priority: priority,
        timestamp: timestamp
      )
    )
    return message
  }

  func messengerConversationStore(
    using openedMessenger: MessengerObject,
    contact: MessengerContact
  ) throws -> MessengerObject {
    guard harness.findObject(openedMessenger.hash) === openedMessenger,
      openedMessenger.lineage?.packageID == FirstPartyPackageID.messenger
    else {
      throw MikroKhorosError.runtime(
        "object.human_using_object_mismatch",
        "the opened Messenger is not the exact registered world object"
      )
    }
    switch contact.kind {
    case .agent:
      return try harness.messenger(for: harness.resolveAgent(contact.id))
    case .object:
      let target = try exactPinnableWorldUsingObject(contact.id)
      guard target !== harness.world else {
        throw MikroKhorosError.runtime(
          "object.human_using_contact_invalid",
          "WorldSpace is not a Messenger contact"
        )
      }
      return openedMessenger
    }
  }

  @discardableResult
  func createMessengerThread(
    using openedMessenger: MessengerObject,
    contact: MessengerContact,
    title: String
  ) throws -> MessengerThread {
    let store = try messengerConversationStore(using: openedMessenger, contact: contact)
    let thread = try store.createThread(title: title, contact: contact)
    document.residentEvents.append(
      .messengerThreadCreated(
        messengerID: store.hash,
        threadID: thread.id,
        title: thread.title,
        contact: contact
      )
    )
    return thread
  }

  @discardableResult
  func sendHumanMessengerMessage(
    using openedMessenger: MessengerObject,
    contact: MessengerContact,
    threadID: String,
    body: String,
    priority: BroadcastPriority?
  ) throws -> MessengerMessage {
    let store = try messengerConversationStore(using: openedMessenger, contact: contact)
    guard
      store.threads.contains(where: {
        $0.id == threadID && $0.contact == contact && $0.id != "#athena"
      })
    else {
      throw MikroKhorosError.runtime(
        "object.human_using_thread_not_found",
        "the selected conversation does not belong to this contact"
      )
    }
    switch contact.kind {
    case .agent:
      return try sendMessage(
        to: harness.resolveAgent(contact.id),
        body: body,
        sender: "human",
        threadID: threadID,
        priority: priority
      )
    case .object:
      let message = MessengerMessage(
        threadID: threadID,
        sender: "human",
        body: body,
        priority: priority,
        isRead: true
      )
      _ = try store.recordPersisted(message)
      document.residentEvents.append(
        .messengerMessageRecorded(messengerID: store.hash, message: message)
      )
      return message
    }
  }

  func acknowledgeMessengerMessage(
    _ messenger: MessengerObject,
    messageID: String,
    contact: MessengerContact
  ) throws -> Bool {
    guard harness.findObject(messenger.hash) === messenger else {
      throw MikroKhorosError.runtime(
        "object.unavailable",
        "the selected Messenger is unavailable"
      )
    }
    guard let message = messenger.messages.first(where: { $0.id == messageID }),
      let thread = messenger.threads.first(where: { $0.id == message.threadID }),
      thread.id != "#athena",
      thread.contact == contact
    else {
      throw MikroKhorosError.runtime(
        "object.human_using_message_not_found",
        "the selected message does not belong to this contact"
      )
    }
    if contact.kind == .object {
      guard message.isRead else {
        throw MikroKhorosError.persistence(
          "an object-addressed human transcript cannot become an unread broadcast"
        )
      }
      return false
    }
    let owner = try nativeMessengerAgent(messenger)
    guard contact == .agent(owner.hash) else {
      throw MikroKhorosError.runtime(
        "object.human_using_message_not_found",
        "the selected message is not stored by the exact Agent Messenger"
      )
    }
    let changed = messenger.acknowledge(eventID: messageID)
    if changed {
      document.residentEvents.append(
        .messengerAcknowledged(messengerID: messenger.hash, messageID: messageID)
      )
    }
    return changed
  }

  public func deposit(_ amount: CreditAmount, to wallet: WalletObject) throws {
    // Human administration addresses the exact registered Wallet instance,
    // not its original bearer.  Issuance provenance remains part of the
    // native-identity check, while current custody may be another agent or
    // ownerless after a bearer handoff.
    guard case .wallet = nativeManagedObject(for: wallet) else {
      throw MikroKhorosError.runtime(
        "wallet.management_identity_invalid",
        "the selected wallet is not the exact registered world wallet"
      )
    }
    let previousChain = creditService.chain
    let operationID = CreditService.makeID()
    _ = try creditService.deposit(
      walletID: wallet.hash,
      amount: amount,
      actor: .human,
      operationID: operationID
    )
    document.credit = creditService.snapshot()
    try appendCreditOperation(
      records: creditRecords(after: creditService.chain, comparedTo: previousChain),
      actor: CreditActor.human.rawValue
    )
  }

  public func defaultKhorosFacility(
    _ component: DefaultKhorosComponent
  ) throws -> MikroObject {
    if let facility = optionalDefaultKhorosFacility(component) { return facility }
    throw MikroKhorosError.runtime(
      "world.facility_unavailable",
      "the selected world does not contain the required Default Khoros facility",
      details: ["component": component.rawValue, "world": harness.world.hash],
      suggestions: [
        "run `khoros --world \(harness.world.hash) world template apply default-khoros`"
      ]
    )
  }

  public func optionalDefaultKhorosFacility(
    _ component: DefaultKhorosComponent
  ) -> MikroObject? {
    let applications = document.templateApplications.filter {
      $0.templateID == "default-khoros"
    }
    if applications.count == 1, let application = applications.first {
      let matches =
        harness.world.container?.items.compactMap { item -> MikroObject? in
          guard let template = item.object.lineage?.worldTemplate,
            template.templateID == application.templateID,
            template.templateVersion == application.templateVersion,
            template.applicationID == application.id,
            template.componentKey == component.rawValue
          else { return nil }
          return item.object
        } ?? []
      if matches.count == 1 { return matches[0] }
      return nil
    }
    return nil
  }

  public var objectives: [ObjectiveObject] {
    guard let board = optionalDefaultKhorosFacility(.objectiveBoard) else { return [] }
    return board.container?.items.compactMap { $0.object as? ObjectiveObject } ?? []
  }

  public var libraryDocuments: [LibraryDocumentObject] {
    guard let library = optionalDefaultKhorosFacility(.library) else { return [] }
    return library.container?.items.compactMap { $0.object as? LibraryDocumentObject } ?? []
  }

  public func administrativeWorldSnapshot() -> JSONValue {
    var value = harness.administrativeWorldSnapshot().objectValue ?? [:]
    value["world_name"] = .string(document.worldName)
    value["templates"] = .array(
      document.templateApplications.map { application in
        let active = application.components.filter {
          harness.findObject($0.rootObjectID) != nil
        }.count
        return .object([
          "id": .string(application.templateID),
          "version": .string(application.templateVersion),
          "application_id": .string(application.id),
          "active_components": .number(Double(active)),
          "expected_components": .number(Double(application.components.count)),
          "status": .string(
            active == application.components.count ? "healthy" : "degraded"
          ),
        ])
      }
    )
    return .object(value)
  }

  @discardableResult
  public func postObjective(
    title: String,
    body: String,
    createdAt: Date = Date()
  ) throws -> ObjectiveObject {
    try validateWorldText(title, label: "objective title", allowNewlines: false, name: true)
    try validateWorldText(body, label: "objective body", allowNewlines: true)
    let board = try defaultKhorosFacility(.objectiveBoard)
    guard let space = board.container else {
      throw MikroKhorosError.persistence("the Objective Board has no container capability")
    }
    let objectiveID = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    let objectiveLineage = try lineageForGeneratedChild(
      parent: board,
      objectID: objectiveID,
      nodeKey: "generated.objective",
      actionID: "post"
    )
    let objective = try ObjectiveObject(
      title: title,
      body: body,
      createdAt: createdAt,
      origin: board.origin == .package ? .package : .native,
      lineage: objectiveLineage,
      hash: objectiveID
    )
    try objective.lock(
      authority: .system,
      owner: board.hash,
      reason: "objective_board_entry"
    )
    let coordinate = harness.nearestAvailableCoordinate(in: space, around: .origin)
    try harness.place(objective, at: coordinate, in: space)
    document.residentEvents.append(
      .objectivePostedAt(
        boardID: board.hash,
        id: objective.hash,
        title: title,
        body: body,
        createdAt: createdAt,
        coordinate: coordinate
      )
    )
    try announceThroughAthena("A new objective was posted: \(title).")
    return objective
  }

  private func appendReceiptOperation(
    operationID: String,
    kind: String,
    value: String
  ) throws {
    let envelope = WorldOperationEnvelope(
      operationID: operationID,
      worldID: harness.world.hash,
      actor: CreditActor.human.rawValue,
      timestamp: harness.runtimeDate(),
      receipts: [
        WorldOperationReceipt(
          id: "\(operationID)-receipt",
          kind: kind,
          value: value
        )
      ]
    )
    try envelope.validateForPersistence()
    guard !archivedOperations.contains(envelope.operationID),
      operationIndex.insert(envelope, at: document.residentOperations.count)
    else {
      throw MikroKhorosError.persistence("receipt operation identity is already persisted")
    }
    document.residentOperations.append(envelope)
    document.residentEvents.append(.operationEnvelope(envelope))
  }

  /// Persist a human acknowledgement of one exact Objective Board event.
  /// This is a receipt only: it never changes objective participation,
  /// scoring, approval, payment, or submission state.
  private func acknowledgeObjectiveEvent(
    board: ObjectiveBoardObject,
    eventID: String
  ) throws -> Bool {
    guard
      let objective = board.container?.items.compactMap({ $0.object as? ObjectiveObject })
        .first(where: { objective in
          objective.hash == eventID
            || objective.objectiveRecords.contains(where: { $0.id == eventID })
        })
    else {
      throw nativeManagementInputError("ack requires an exact objective or submission event id")
    }
    let key = ObjectiveAcknowledgementKey(
      boardID: board.hash,
      objectiveID: objective.hash,
      eventID: eventID
    )
    guard
      !document.residentEvents.contains(where: { event in
        if case .objectiveAcknowledged(let boardID, let objectiveID, let acknowledgedID) = event {
          return ObjectiveAcknowledgementKey(
            boardID: boardID,
            objectiveID: objectiveID,
            eventID: acknowledgedID
          ) == key
        }
        return false
      })
    else {
      return false
    }
    document.residentEvents.append(
      .objectiveAcknowledged(
        boardID: board.hash,
        objectiveID: objective.hash,
        eventID: eventID
      )
    )
    try appendReceiptOperation(
      operationID: CreditService.makeID(),
      kind: "objective_acknowledgement",
      value: key.receiptValue
    )
    return true
  }

  @discardableResult
  public func addLibraryDocument(
    title: String,
    sourceURL: String,
    content: String,
    fetchedAt: Date = Date()
  ) throws -> LibraryDocumentObject {
    try validateWorldText(title, label: "document title", allowNewlines: false, name: true)
    try validateWorldText(sourceURL, label: "document source", allowNewlines: false)
    guard content.utf8.count <= configuration.runtime.maximumProviderResponseBytes else {
      throw MikroKhorosError.runtime(
        "library.document_too_large",
        "the document exceeds the configured external response byte limit",
        details: ["limit": String(configuration.runtime.maximumProviderResponseBytes)],
        suggestions: ["raise the configured byte limit or use a smaller source"]
      )
    }
    guard !content.isEmpty else {
      throw MikroKhorosError.function("document content cannot be empty")
    }
    let library = try defaultKhorosFacility(.library)
    guard let space = library.container else {
      throw MikroKhorosError.persistence("the Library has no container capability")
    }
    let documentID = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    let documentLineage = try lineageForGeneratedChild(
      parent: library,
      objectID: documentID,
      nodeKey: "generated.document",
      actionID: "add-document"
    )
    let documentObject = try LibraryDocumentObject(
      title: title,
      sourceURL: sourceURL,
      content: content,
      fetchedAt: fetchedAt,
      origin: library.origin == .package ? .package : .native,
      lineage: documentLineage,
      hash: documentID
    )
    try documentObject.lock(
      authority: .system,
      owner: library.hash,
      reason: "library_document"
    )
    let coordinate = harness.nearestAvailableCoordinate(in: space, around: .origin)
    try harness.place(documentObject, at: coordinate, in: space)
    document.residentEvents.append(
      .libraryDocumentAddedTo(
        libraryID: library.hash,
        id: documentObject.hash,
        title: title,
        sourceURL: sourceURL,
        content: content,
        fetchedAt: fetchedAt,
        coordinate: coordinate
      )
    )
    try announceThroughAthena("A document was added to the Library: \(title).")
    return documentObject
  }

  @discardableResult
  public func deployInventoryObject(
    _ inventoryID: String,
    to destinationQuery: String = "world",
    at requestedCoordinate: Coordinate = .origin,
    autoAdapt: Bool = false,
    restockRuleID: String? = nil,
    pickupLock: ObjectLock? = nil,
    persistInventorySource: Bool = false
  ) throws -> ObjectDeploymentRecord {
    // A General source can be installed into the selected world in one
    // ordinary operation. Resolve it to the one exact world-bound fork
    // before taking the deployment snapshot; callers that intentionally want
    // a variant must select a separately duplicated Inventory identity.
    let sourceResolution: (id: String, createdForkID: String?)
    if restockRuleID == nil,
      destinationQuery == "world" || destinationQuery == harness.world.hash
    {
      sourceResolution = try resolveOrdinaryWorldSourceID(
        inventoryID,
        persistFork: persistInventorySource
      )
    } else {
      sourceResolution = (inventoryID, nil)
    }
    // Keep the reason on the durable lineage instead of asking replay or a
    // presentation client to infer it from the source name.  A source fork
    // is the explicit human Duplicate path; an unbound General source (or a
    // newly-created world fork) is the ordinary human installation path.
    let materializationReason: MaterializationReason?
    if restockRuleID != nil {
      materializationReason = nil
    } else if sourceResolution.createdForkID != nil {
      materializationReason = .humanInstall
    } else if let inventory {
      let resolved = try inventory.resolve(sourceResolution.id)
      materializationReason =
        resolved.forkProvenance == nil
        ? .humanInstall
        : .explicitDuplicate
    } else {
      materializationReason = .humanInstall
    }
    do {
      let prepared = try prepareDeployment(
        sourceResolution.id,
        destinationQuery: destinationQuery,
        requestedCoordinate: requestedCoordinate,
        autoAdapt: autoAdapt,
        restockRuleID: restockRuleID,
        pickupLock: pickupLock,
        materializationReason: materializationReason
      )
      try harness.place(
        prepared.object,
        at: prepared.record.actualCoordinate,
        in: prepared.space
      )
      let record = prepared.record
      document.residentEvents.append(.objectDeployed(record: record))
      retainActiveInventoryReferences()
      return record
    } catch {
      if let createdForkID = sourceResolution.createdForkID, let inventory {
        do {
          _ = try inventory.discardUncommittedFork(
            id: createdForkID,
            worldID: harness.world.hash,
            persist: persistInventorySource
          )
        } catch {
          throw MikroKhorosError.persistence(
            "the failed Inventory installation could not roll back its world fork"
          )
        }
      }
      throw error
    }
  }

  @discardableResult
  public func applyWorldTemplate(
    _ plan: WorldTemplatePlan
  ) throws -> WorldTemplateRuntimeApplyResult {
    guard plan.worldID == harness.world.hash else {
      throw MikroKhorosError.runtime(
        "world_template.plan_stale",
        "the world-template plan targets a different world"
      )
    }
    guard plan.collisions.isEmpty else {
      throw MikroKhorosError.runtime(
        "world_template.placement_conflict",
        "one or more template coordinates contain unrelated world content",
        details: [
          "positions": plan.collisions.map { $0.definition.coordinate.description }
            .joined(separator: ",")
        ],
        suggestions: ["move the occupants or apply again with `--auto-adapt`"]
      )
    }
    let existingApplication = document.templateApplications.first {
      $0.id == plan.applicationID
    }
    if let existingApplication {
      guard existingApplication.templateID == plan.definition.id,
        existingApplication.templateVersion == plan.definition.version,
        existingApplication.templateContentHash == plan.definition.contentHash
      else {
        throw MikroKhorosError.runtime(
          "world_template.application_corrupt",
          "the stored template application does not match the registered template"
        )
      }
    }
    if let migration = plan.migration {
      try validateWorldTemplateManagementOverlay(
        migration,
        plan: plan,
        existingApplication: existingApplication
      )
    }

    var prepared: [(record: ObjectDeploymentRecord, object: MikroObject, space: Space)] = []
    var reserved = Set<Coordinate>()
    for component in plan.components where component.requiresDeployment {
      guard let inventoryObjectID = component.inventoryObjectID else {
        throw MikroKhorosError.runtime(
          "world_template.source_missing",
          "a template component has no canonical Inventory source",
          details: ["component": component.definition.key]
        )
      }
      let lineage = WorldTemplateComponentLineage(
        templateID: plan.definition.id,
        templateVersion: plan.definition.version,
        applicationID: plan.applicationID,
        componentKey: component.definition.key
      )
      let deployment = try prepareDeployment(
        inventoryObjectID,
        destinationQuery: "world",
        requestedCoordinate: component.definition.coordinate,
        autoAdapt: component.actualCoordinate != component.definition.coordinate,
        restockRuleID: nil,
        pickupLock: nil,
        worldTemplate: lineage,
        templatePickupLockReason: component.definition.pickupLockReason,
        reservedCoordinates: reserved
      )
      guard deployment.record.actualCoordinate == component.actualCoordinate else {
        throw MikroKhorosError.runtime(
          "world_template.plan_stale",
          "world occupancy changed after the template plan was prepared",
          suggestions: ["run the command again to compute a current plan"]
        )
      }
      prepared.append(deployment)
      reserved.insert(deployment.record.actualCoordinate)
    }

    if prepared.isEmpty, let existingApplication {
      return WorldTemplateRuntimeApplyResult(
        application: existingApplication,
        deployedObjectIDs: [],
        repaired: false
      )
    }

    var placed: [MikroObject] = []
    do {
      for deployment in prepared {
        try harness.place(
          deployment.object,
          at: deployment.record.actualCoordinate,
          in: deployment.space
        )
        placed.append(deployment.object)
      }
    } catch {
      let operationError = error
      var rollbackFailures: [String] = []
      for object in placed.reversed() {
        do {
          try harness.removeObject(object)
        } catch {
          rollbackFailures.append("\(object.hash): \(error)")
        }
      }
      guard rollbackFailures.isEmpty else {
        throw MikroKhorosError.runtime(
          "world_template.rollback_failed",
          "the template operation failed and its rollback is incomplete",
          details: ["failures": rollbackFailures.joined(separator: "; ")],
          suggestions: [
            "stop using the affected world until its persisted transaction is recovered"
          ]
        )
      }
      throw operationError
    }

    let newDeployments = prepared.map(\.record)
    let application: WorldTemplateApplicationRecord
    let repaired = existingApplication != nil
    if let existingApplication {
      let repair = WorldTemplateRepairRecord(
        applicationID: existingApplication.id,
        deployments: newDeployments,
        repairedAt: harness.runtimeDate()
      )
      document.residentEvents.append(.worldTemplateComponentsRepaired(record: repair))
      application = WorldTemplateApplicationRecord(
        id: existingApplication.id,
        templateID: existingApplication.templateID,
        templateVersion: existingApplication.templateVersion,
        templateContentHash: existingApplication.templateContentHash,
        appliedAt: existingApplication.appliedAt,
        deployments: existingApplication.deployments + newDeployments,
        inactiveRootObjectIDs: existingApplication.inactiveRootObjectIDs
      )
      if let index = document.templateApplications.firstIndex(where: {
        $0.id == existingApplication.id
      }) {
        document.templateApplications[index] = application
      }
    } else {
      application = WorldTemplateApplicationRecord(
        id: plan.applicationID,
        definition: plan.definition,
        deployments: newDeployments,
        appliedAt: harness.runtimeDate()
      )
      document.templateApplications.append(application)
      document.residentEvents.append(.worldTemplateApplied(record: application))
    }
    retainActiveInventoryReferences()
    if !newDeployments.isEmpty, !harness.activeAgents.isEmpty {
      try announceThroughAthena(
        repaired
          ? "The default-khoros facilities were repaired."
          : "The default-khoros facilities are now available."
      )
    }
    return WorldTemplateRuntimeApplyResult(
      application: application,
      deployedObjectIDs: newDeployments.map(\.snapshot.objectID),
      repaired: repaired
    )
  }

  /// Validates the only currently supported template migration. The overlay
  /// is intentionally derived rather than persisted: the legacy application,
  /// deployment snapshots, concrete IDs, and package hash remain canonical,
  /// while `effectiveWorldManagementInterface` exposes the trusted current
  /// Human contract on every load and replay.
  private func validateWorldTemplateManagementOverlay(
    _ migration: WorldTemplateMigration,
    plan: WorldTemplatePlan,
    existingApplication: WorldTemplateApplicationRecord?
  ) throws {
    guard migration.strategy == .canonicalManagementOverlay,
      plan.definition == migration.fromDefinition,
      let existingApplication,
      existingApplication.templateID == migration.fromDefinition.id,
      existingApplication.templateVersion == migration.fromDefinition.version,
      existingApplication.templateContentHash == migration.fromDefinition.contentHash,
      let trustedMarketplaceHash = migration.trustedPackageContentHashes[
        FirstPartyPackageID.marketplace
      ],
      let inventory,
      let retained = inventory.document.packages.first(where: {
        $0.contentHash == trustedMarketplaceHash
          && $0.manifest.id == FirstPartyPackageID.marketplace
          && $0.manifest.version == "1.0.0"
      })
    else {
      throw MikroKhorosError.runtime(
        "world_template.migration_artifact_missing",
        "the exact trusted Marketplace artifact required by this migration is unavailable"
      )
    }
    try inventory.runtimeRegistry.adapter(for: retained.manifest).validate(
      manifest: retained.manifest
    )
  }

  public var activeInventoryArtifactReferences: WorldArtifactReferences {
    let objects = harness.objects.filter { $0.lineage != nil }
    return WorldArtifactReferences(
      credentialHandles: Set(objects.flatMap { $0.deploymentCredentialHandles.values }),
      packageHashes: Set(objects.compactMap { $0.lineage?.packageHash })
    )
  }

  /// Verifies the lifecycle-created equipment graph against the durable agent
  /// record.  Equipment is rebuilt from its exact genesis IDs, so replay must
  /// never create a second object or silently substitute an unlineaged one.
  /// Eye is absent until first world entry.  The lifecycle starts with Eye in
  /// holding slot one and the other tools in the Backpack space, but those
  /// ordinary object instances may subsequently be held, dropped, or stowed
  /// by the agent.  Only the Backpack attachment is structurally fixed; a
  /// persisted user action must not be rejected merely because a tool is no
  /// longer at its genesis coordinate.
  private func validateAgentEquipmentObjects() throws -> Set<String> {
    var equipmentIDs = Set<String>()
    for record in document.agents {
      guard let agent = harness.findAgent(record.id),
        let equipment = record.equipmentLineage
      else {
        throw MikroKhorosError.persistence(
          "the world agent record has no materialized equipment lineage"
        )
      }
      let entries: [(role: String, id: String, lineage: ObjectLineage)] = [
        ("backpack", record.genesis.backpack, equipment.backpack),
        ("wallet", record.genesis.wallet, equipment.wallet),
        ("eye", record.genesis.eye, equipment.eye),
        ("scratchpad", record.genesis.scratchpad, equipment.scratchpad),
        ("messenger", record.genesis.messenger, equipment.messenger),
        ("calculator", record.genesis.calculator, equipment.calculator),
      ]
      for entry in entries {
        guard equipmentIDs.insert(entry.id).inserted else {
          throw MikroKhorosError.persistence(
            "agent equipment identities are shared by more than one role"
          )
        }
        guard let object = harness.findObject(entry.id) else {
          guard entry.role == "eye", !agent.hasEnteredWorld else {
            throw MikroKhorosError.persistence(
              "a visible agent equipment object is missing from the world graph"
            )
          }
          continue
        }
        guard object.lineage == entry.lineage else {
          throw MikroKhorosError.persistence(
            "a visible agent equipment object has inconsistent materialization lineage"
          )
        }
        switch entry.role {
        case "backpack":
          guard object === agent.backpack else {
            throw MikroKhorosError.persistence(
              "the agent Backpack identity does not match its genesis record"
            )
          }
        case "eye":
          break
        default:
          // The remaining equipment is nested at genesis, but it is a normal
          // object surface thereafter.  Replay may legitimately find it in a
          // holding slot, on the current world surface, or stowed at another
          // Backpack coordinate after a recorded drop/pickup action.
          break
        }
      }
    }
    return equipmentIDs
  }

  public func validateInventoryArtifacts() throws {
    let equipmentIDs = try validateAgentEquipmentObjects()

    // Build the immutable materialization index from the journal before
    // looking at the live graph.  A concrete object can later move, be held,
    // or be nested, but its source/deployment evidence never changes.  This
    // also gives replay a single place to reject an object that was inserted
    // directly into a World without a materialization event.
    var expectedLineages: [String: ObjectLineage] = [:]
    var generatedParentIDs: [String: String] = [:]
    var generatedLineages: [String: ObjectLineage] = [:]
    var workspaceProjectionTypes: [String: String] = [:]
    var workspaceProjectionParents: [String: String] = [:]

    func registerWorkspaceProjection(
      _ records: [ProjectedEntryRecord],
      rootObjectID: String,
      lineage: ObjectLineage
    ) throws {
      for record in records {
        let parentID: String
        if let parentPath = record.parentRelativePath {
          guard
            let parent = records.first(where: {
              $0.bindingID == record.bindingID && $0.relativePath == parentPath
            })
          else {
            throw MikroKhorosError.persistence(
              "the world journal gives a user-workspace projection an unknown parent"
            )
          }
          parentID = parent.id
        } else {
          parentID = rootObjectID
        }
        if let existing = expectedLineages[record.id], existing != lineage {
          throw MikroKhorosError.persistence(
            "the world journal gives a projected object conflicting materialization lineage"
          )
        }
        expectedLineages[record.id] = lineage
        let type = userWorkspaceProjectionType(record.kind)
        if let existing = workspaceProjectionTypes[record.id], existing != type {
          throw MikroKhorosError.persistence(
            "the world journal gives a projected object conflicting type identity"
          )
        }
        workspaceProjectionTypes[record.id] = type
        if let existing = workspaceProjectionParents[record.id], existing != parentID {
          throw MikroKhorosError.persistence(
            "the world journal gives a projected object conflicting parent identity"
          )
        }
        workspaceProjectionParents[record.id] = parentID
      }
    }

    func registerDeployment(_ deployment: ObjectDeploymentRecord) throws {
      let snapshot = deployment.snapshot
      let entries =
        [(snapshot.objectID, snapshot.lineage)]
        + snapshot.ownedObjects.map {
          ($0.objectID, lineageForDefinitionNode(snapshot.lineage, nodeKey: $0.localID))
        }
      for (objectID, lineage) in entries {
        if let existing = expectedLineages[objectID], existing != lineage {
          throw MikroKhorosError.persistence(
            "the world journal gives a concrete object conflicting materialization lineage"
          )
        }
        expectedLineages[objectID] = lineage
      }
      guard snapshot.manifest.id == FirstPartyPackageID.userWorkspace else { return }
      let records = try userWorkspaceProjectionRecords(snapshot.privateState["topology"])
      try registerWorkspaceProjection(
        records,
        rootObjectID: snapshot.objectID,
        lineage: snapshot.lineage
      )
    }

    for event in document.residentEvents {
      switch event {
      case .objectDeployed(let deployment):
        try registerDeployment(deployment)
      case .worldTemplateApplied(let application):
        for deployment in application.deployments { try registerDeployment(deployment) }
      case .worldTemplateComponentsRepaired(let repair):
        for deployment in repair.deployments { try registerDeployment(deployment) }
      case .objectivePostedAt(let boardID, let id, _, _, _, _):
        if let existing = generatedParentIDs[id], existing != boardID {
          throw MikroKhorosError.persistence(
            "the world journal gives a generated object conflicting parent identity"
          )
        }
        generatedParentIDs[id] = boardID
        guard let board = harness.findObject(boardID) else {
          throw MikroKhorosError.persistence(
            "the world journal gives a generated objective an unknown parent"
          )
        }
        let lineage = try lineageForGeneratedChild(
          parent: board,
          objectID: id,
          nodeKey: "generated.objective",
          actionID: "post"
        )
        if let existing = generatedLineages[id], existing != lineage {
          throw MikroKhorosError.persistence(
            "the world journal gives a generated objective conflicting materialization evidence"
          )
        }
        generatedLineages[id] = lineage
      case .libraryDocumentAddedTo(let sourceID, let id, _, _, _, _, _):
        let boardID = sourceID
        if let existing = generatedParentIDs[id], existing != boardID {
          throw MikroKhorosError.persistence(
            "the world journal gives a generated object conflicting parent identity"
          )
        }
        generatedParentIDs[id] = boardID
        guard let library = harness.findObject(boardID) else {
          throw MikroKhorosError.persistence(
            "the world journal gives a generated document an unknown parent"
          )
        }
        let lineage = try lineageForGeneratedChild(
          parent: library,
          objectID: id,
          nodeKey: "generated.document",
          actionID: "add-document"
        )
        if let existing = generatedLineages[id], existing != lineage {
          throw MikroKhorosError.persistence(
            "the world journal gives a generated document conflicting materialization evidence"
          )
        }
        generatedLineages[id] = lineage
      case .objectStateChanged(let objectID, _, _, let state, _, _):
        guard let lineage = expectedLineages[objectID],
          lineage.packageID == FirstPartyPackageID.userWorkspace
        else { break }
        let records = try userWorkspaceProjectionRecords(state["topology"])
        try registerWorkspaceProjection(
          records,
          rootObjectID: objectID,
          lineage: lineage
        )
      default:
        break
      }
    }
    // Template applications are also persisted as a compact snapshot.  It is
    // possible for a host to retain the application while pruning its event
    // journal, so retain both forms as materialization evidence.
    for application in document.templateApplications {
      for deployment in application.deployments { try registerDeployment(deployment) }
    }

    func validContentHash(_ value: String) -> Bool {
      value.utf8.count == 64
        && value.utf8.allSatisfy {
          ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102)
        }
    }

    // A source can be deleted or have its General parent deleted after a
    // concrete deployment.  The deployment snapshot is still the immutable
    // source of truth for that already-materialized object; requiring the
    // current (post-deletion) effective revision here would make a valid
    // historical world impossible to reload.  Keep the exception narrow: it
    // is granted only when the exact object/lineage was recorded by a durable
    // deployment/template event, and only while the source lineage has an
    // explicit deleted ancestor.
    let inventoryRecordsByID: [String: InventoryObjectRecord] =
      inventory.map {
        Dictionary(
          uniqueKeysWithValues: $0.allInventoryObjects(includeDeleted: true).map {
            ($0.id, $0)
          }
        )
      } ?? [:]

    func hasDeletedSourceAncestor(_ source: InventoryObjectRecord) -> Bool {
      if source.deleted { return true }
      var current = source
      var visited: Set<String> = []
      while let parentID = current.forkProvenance?.parentInventoryObjectID {
        guard visited.insert(parentID).inserted,
          let parent = inventoryRecordsByID[parentID]
        else { return false }
        if parent.deleted { return true }
        current = parent
      }
      return false
    }

    for object in harness.objects where object !== harness.world {
      guard let lineage = object.lineage else {
        throw MikroKhorosError.persistence(
          "a visible World object has no verified source/materialization lineage (\(object.hash))"
        )
      }
      guard InventoryIdentity.isValid(object.hash),
        InventoryIdentity.isValid(lineage.inventoryObjectID),
        InventoryIdentity.isValid(lineage.deploymentID),
        InventoryIdentity.isValid(lineage.materializationOperationID),
        lineage.inventoryRevision > 0,
        validContentHash(lineage.packageHash),
        !lineage.packageID.isEmpty,
        !lineage.packageVersion.isEmpty,
        !lineage.definitionID.isEmpty,
        !lineage.definitionNodeKey.isEmpty
      else {
        throw MikroKhorosError.persistence(
          "a visible World object has malformed materialization lineage (\(object.hash))"
        )
      }

      // Agent lifecycle equipment is verified against its exact deterministic
      // identities above.  Its built-in source may be unavailable while a
      // legacy world is being opened, so it is the only non-root exception to
      // the Inventory artifact lookup.
      let isEquipment = equipmentIDs.contains(object.hash)
      guard !FirstPartyPackageID.isFixedAgentAttachment(lineage.packageID) || isEquipment else {
        // A Backpack lineage in a normal deployment is never a valid World
        // instance.  The only authorized materialization is the exact
        // deterministic agent attachment checked above; fail closed during
        // replay as well as at the ordinary install/fork boundary.
        throw MikroKhorosError.persistence(
          "the Backpack can only be materialized as an agent attachment (\(object.hash))"
        )
      }
      let package: InstalledObjectPackage?
      let source: InventoryObjectRecord?
      if let inventory, !isEquipment {
        let resolvedSource = try inventory.resolve(lineage.inventoryObjectID, includeDeleted: true)
        let hasAuthoritativeMaterialization = expectedLineages[object.hash] == lineage
        let revisionMatchesCurrentSource =
          lineage.inventoryRevision <= inventory.effectiveRevision(of: resolvedSource)
        let revisionMatchesHistoricalSnapshot =
          hasAuthoritativeMaterialization && hasDeletedSourceAncestor(resolvedSource)
        guard resolvedSource.packageID == lineage.packageID,
          resolvedSource.packageVersion == lineage.packageVersion,
          resolvedSource.packageHash == lineage.packageHash,
          revisionMatchesCurrentSource || revisionMatchesHistoricalSnapshot
        else {
          throw MikroKhorosError.persistence(
            "a visible World object does not match its Inventory source (\(object.hash))"
          )
        }
        source = resolvedSource
        package = try inventory.validatedPackage(contentHash: lineage.packageHash)
        guard package!.manifest.id == lineage.packageID,
          package!.manifest.version == lineage.packageVersion,
          object.deploymentCredentialHandles.values.allSatisfy(
            inventory.credentialStore.contains(handle:)
          )
        else {
          throw MikroKhorosError.persistence(
            "a deployed object has unavailable source or credential artifacts (\(object.hash))"
          )
        }
      } else if !isEquipment {
        // A migrated built-in may be validated without an Inventory store,
        // but only against the exact canonical artifact.  Custom packages
        // cannot be trusted without their retained source record.
        guard lineage.materializationReason == .legacyMigration,
          let manifest = try? FirstPartyPackageCatalog.manifest(named: lineage.packageID),
          manifest.version == lineage.packageVersion,
          (try? FirstPartyPackageCatalog.contentHash(named: lineage.packageID))
            == lineage.packageHash
        else {
          throw MikroKhorosError.persistence(
            "a visible World object-source artifact requires its retained Inventory store (\(object.hash))"
          )
        }
        source = nil
        package = nil
      } else {
        source = nil
        package = nil
      }

      switch lineage.materializationReason {
      case .restock(let ruleID):
        guard lineage.restockRuleID == ruleID else {
          throw MikroKhorosError.persistence(
            "a restocked object has a conflicting materialization reason (\(object.hash))"
          )
        }
      case .template(let templateID, let nodeID):
        guard let template = lineage.worldTemplate,
          template.templateID == templateID,
          template.componentKey == nodeID
        else {
          throw MikroKhorosError.persistence(
            "a template object has a conflicting materialization reason (\(object.hash))"
          )
        }
      case .objectOperation(let parentObjectID, let actionID):
        guard InventoryIdentity.isValid(parentObjectID), !actionID.isEmpty else {
          throw MikroKhorosError.persistence(
            "an object-operation materialization reason is invalid (\(object.hash))"
          )
        }
      case .agentProvisioning:
        guard isEquipment else {
          throw MikroKhorosError.persistence(
            "only agent equipment may use the agent-provisioning reason (\(object.hash))"
          )
        }
      case .humanInstall, .explicitDuplicate, .deployment:
        guard lineage.restockRuleID == nil, lineage.worldTemplate == nil else {
          throw MikroKhorosError.persistence(
            "a direct materialization reason conflicts with a specialized source (\(object.hash))"
          )
        }
      case .legacyMigration:
        break
      }

      if let expected = expectedLineages[object.hash] {
        guard expected == lineage else {
          throw MikroKhorosError.persistence(
            "a concrete object lineage does not match its materialization record (\(object.hash))"
          )
        }
        // A root/owned node event is the authoritative definition graph.  Do
        // the cheap type check here as well as in instantiate so a mutated
        // in-memory object cannot be saved without its original node.
        if let package {
          if let projectionType = workspaceProjectionTypes[object.hash] {
            guard object.typeName == projectionType else {
              throw MikroKhorosError.persistence(
                "a materialized user-workspace projection has a type different from its topology (\(object.hash))"
              )
            }
            guard object.parentSpace?.owner.hash == workspaceProjectionParents[object.hash] else {
              throw MikroKhorosError.persistence(
                "a materialized user-workspace projection has an invalid parent (\(object.hash))"
              )
            }
          } else if lineage.definitionNodeKey == "root" {
            guard object.typeName == package.manifest.object.type else {
              throw MikroKhorosError.persistence(
                "a materialized root has a type different from its definition (\(object.hash))"
              )
            }
          } else if let declaration = package.manifest.ownedObjects.first(where: {
            $0.id == lineage.definitionNodeKey
          }) {
            guard object.typeName == declaration.object.type else {
              throw MikroKhorosError.persistence(
                "a materialized owned object has a type different from its definition (\(object.hash))"
              )
            }
          } else {
            throw MikroKhorosError.persistence(
              "a materialized object references an unknown definition node (\(object.hash))"
            )
          }
        }
      } else if let generatedParentID = generatedParentIDs[object.hash],
        let generatedLineage = generatedLineages[object.hash]
      {
        guard let parent = object.parentSpace?.owner,
          parent.hash == generatedParentID,
          lineage == generatedLineage,
          parent.lineage?.inventoryObjectID == lineage.inventoryObjectID,
          parent.lineage?.packageID == lineage.packageID,
          parent.lineage?.packageVersion == lineage.packageVersion,
          parent.lineage?.packageHash == lineage.packageHash,
          parent.lineage?.definitionID == lineage.definitionID,
          case .objectOperation(let parentObjectID, _) = lineage.materializationReason,
          parentObjectID == generatedParentID
        else {
          throw MikroKhorosError.persistence(
            "a generated World object has invalid materialization evidence or parent attachment (\(object.hash))"
          )
        }
      } else if !isEquipment {
        throw MikroKhorosError.persistence(
          "a visible World object has no materialization event (\(object.hash))"
        )
      }

      // `source` is intentionally retained in this scope: resolving it above
      // is part of the verification contract even though no later branch
      // needs the value.  Keeping the explicit binding makes it harder for a
      // future refactor to accidentally validate only the package hash.
      _ = source
    }

    for rule in restockRules.values {
      try validatePersistedRestockRule(rule)
    }
  }

  /// Validates trusted template metadata, replay ordering, concrete lineage, and
  /// canonical Inventory provenance. Missing deleted components or sources are
  /// returned as repairable diagnostics; contradictory identities are rejected.
  public func validateWorldTemplates(
    catalog: WorldTemplateCatalog = .installedCLI()
  ) throws -> [String] {
    guard
      Set(document.templateApplications.map(\.id)).count
        == document.templateApplications.count,
      Set(document.templateApplications.map(\.templateID)).count
        == document.templateApplications.count
    else {
      throw MikroKhorosError.runtime(
        "world_template.application_corrupt",
        "the world contains duplicate world-template applications"
      )
    }

    var warnings: [String] = []
    var deploymentIDs = Set<String>()
    var concreteIDs = Set<String>()
    var applicationsSeen = Set<String>()
    var objectiveBoardsSeen = Set<String>()
    var librariesSeen = Set<String>()
    var athenasSeen = Set<String>()
    let storedApplications = Dictionary(
      uniqueKeysWithValues: document.templateApplications.map { ($0.id, $0) }
    )

    func validateDeployments(
      _ deployments: [ObjectDeploymentRecord],
      applicationID: String,
      definition: WorldTemplateDefinition
    ) throws {
      for deployment in deployments {
        try validateOwnedDeploymentSnapshot(deployment.snapshot)
        guard deployment.destinationObjectID == harness.world.hash,
          deployment.adapted
            == (deployment.requestedCoordinate != deployment.actualCoordinate),
          deploymentIDs.insert(deployment.snapshot.lineage.deploymentID).inserted,
          concreteIDs.insert(deployment.snapshot.objectID).inserted,
          deployment.snapshot.ownedObjects.allSatisfy({
            concreteIDs.insert($0.objectID).inserted
          }),
          let template = deployment.snapshot.lineage.worldTemplate,
          template.templateID == definition.id,
          template.templateVersion == definition.version,
          template.applicationID == applicationID,
          let component = definition.components.first(where: {
            $0.key == template.componentKey
          }),
          component.packageID == deployment.snapshot.lineage.packageID,
          component.packageVersion == deployment.snapshot.lineage.packageVersion,
          component.ownedObjectKeys == deployment.snapshot.ownedObjects.map(\.localID),
          deployment.snapshot.pickupLock?.reason == component.pickupLockReason
        else {
          throw MikroKhorosError.runtime(
            "world_template.component_invalid",
            "a stored world-template deployment is invalid"
          )
        }
        switch template.componentKey {
        case DefaultKhorosComponent.athena.rawValue:
          athenasSeen.insert(deployment.snapshot.objectID)
        case DefaultKhorosComponent.objectiveBoard.rawValue:
          objectiveBoardsSeen.insert(deployment.snapshot.objectID)
        case DefaultKhorosComponent.library.rawValue:
          librariesSeen.insert(deployment.snapshot.objectID)
        default:
          break
        }
      }
    }

    for event in document.residentEvents {
      switch event {
      case .worldTemplateApplied(let record):
        guard let stored = storedApplications[record.id],
          applicationsSeen.insert(record.id).inserted,
          stored.templateID == record.templateID,
          stored.templateVersion == record.templateVersion,
          stored.templateContentHash == record.templateContentHash,
          stored.appliedAt == record.appliedAt,
          stored.deployments.starts(with: record.deployments)
        else {
          throw MikroKhorosError.runtime(
            "world_template.application_corrupt",
            "a world-template application event is inconsistent"
          )
        }
        let definition = try catalog.resolvePersisted(
          templateID: record.templateID,
          version: record.templateVersion,
          contentHash: record.templateContentHash
        )
        try validateDeployments(
          record.deployments,
          applicationID: record.id,
          definition: definition
        )
      case .worldTemplateComponentsRepaired(let record):
        guard applicationsSeen.contains(record.applicationID),
          let stored = storedApplications[record.applicationID]
        else {
          throw MikroKhorosError.runtime(
            "world_template.application_corrupt",
            "a world-template repair precedes its application"
          )
        }
        let definition = try catalog.resolvePersisted(
          templateID: stored.templateID,
          version: stored.templateVersion,
          contentHash: stored.templateContentHash
        )
        try validateDeployments(
          record.deployments,
          applicationID: record.applicationID,
          definition: definition
        )
      case .objectivePostedAt(let boardID, _, _, _, _, _):
        guard objectiveBoardsSeen.contains(boardID) else {
          throw MikroKhorosError.runtime(
            "world_template.application_corrupt",
            "an objective event references an unavailable Objective Board"
          )
        }
      case .libraryDocumentAddedTo(let libraryID, _, _, _, _, _, _):
        guard librariesSeen.contains(libraryID) else {
          throw MikroKhorosError.runtime(
            "world_template.application_corrupt",
            "a Library event references an unavailable Library"
          )
        }
      case .athenaNoticeFrom(let athenaID, _):
        guard athenasSeen.contains(athenaID) else {
          throw MikroKhorosError.runtime(
            "world_template.application_corrupt",
            "an Athena notice references an unavailable Athena component"
          )
        }
      default:
        break
      }
    }
    guard applicationsSeen == Set(storedApplications.keys) else {
      throw MikroKhorosError.runtime(
        "world_template.application_corrupt",
        "a stored world-template application has no application event"
      )
    }

    for application in document.templateApplications {
      let definition = try catalog.resolvePersisted(
        templateID: application.templateID,
        version: application.templateVersion,
        contentHash: application.templateContentHash
      )
      let knownRoots = Set(application.deployments.map(\.snapshot.objectID))
      guard (application.inactiveRootObjectIDs ?? []).isSubset(of: knownRoots),
        (application.inactiveRootObjectIDs ?? []).allSatisfy({
          harness.findObject($0) == nil
        }),
        Set(application.components.map(\.componentKey))
          == Set(definition.components.map(\.key))
      else {
        throw MikroKhorosError.runtime(
          "world_template.application_corrupt",
          "a world-template application is incomplete or has unknown metadata"
        )
      }
      for component in application.components {
        guard
          let componentDefinition = definition.components.first(where: {
            $0.key == component.componentKey
          }),
          let deployment = application.deployments.last(where: {
            $0.snapshot.objectID == component.rootObjectID
          })
        else {
          throw MikroKhorosError.runtime(
            "world_template.component_invalid",
            "a world-template component has no deployment snapshot"
          )
        }
        if let inventory {
          let source = inventory.allInventoryObjects(includeDeleted: true).first(where: {
            $0.id == component.inventoryObjectID
          })
          let isLegacyTemplateSource =
            source?.templateSource?.templateID == definition.id
            && source?.templateSource?.templateVersion == definition.version
            && source?.templateSource?.componentKey == component.componentKey
          let isCurrentGeneralFork: Bool = {
            guard definition == WorldTemplateDefinition.defaultKhoros,
              let source,
              source.templateSource == nil,
              let provenance = source.forkProvenance,
              source.worldBinding?.worldID == harness.world.hash,
              let generalSource = inventory.allInventoryObjects(includeDeleted: true).first(
                where: { $0.id == provenance.parentInventoryObjectID }
              ),
              !generalSource.deleted,
              generalSource.templateSource == nil,
              generalSource.forkProvenance == nil,
              generalSource.worldBinding == nil,
              source.packageID == componentDefinition.packageID,
              source.packageVersion == componentDefinition.packageVersion,
              generalSource.packageID == componentDefinition.packageID,
              generalSource.packageVersion == componentDefinition.packageVersion,
              source.packageHash == generalSource.packageHash,
              let packageName = componentDefinition.packageSource
                .split(separator: ":", maxSplits: 1)
                .last,
              let expectedPackageHash = try? FirstPartyPackageCatalog.contentHash(
                named: String(packageName)
              ),
              source.packageHash == expectedPackageHash
                || PublishedFacility.matches(
                  id: source.packageID, version: source.packageVersion, hash: source.packageHash
                )
            else {
              return false
            }
            return true
          }()
          guard let source, isLegacyTemplateSource || isCurrentGeneralFork else {
            throw MikroKhorosError.runtime(
              "world_template.source_missing",
              "a world-template component has no retained canonical source",
              details: ["component": component.componentKey]
            )
          }
          if source.deleted {
            warnings.append(
              "canonical source for \(component.componentKey) is deleted and can be recreated"
            )
          }
        }
        guard component.active,
          let object = harness.findObject(component.rootObjectID)
        else {
          warnings.append(
            "component \(component.componentKey) is absent and requires template repair"
          )
          continue
        }
        guard object.parentSpace === harness.world.container,
          object.lineage == deployment.snapshot.lineage,
          object.lineage?.packageID == componentDefinition.packageID,
          object.lockInfo?.reason == componentDefinition.pickupLockReason,
          component.ownedObjectIDs.allSatisfy({ childID in
            guard let child = harness.findObject(childID),
              let childSnapshot = deployment.snapshot.ownedObjects.first(where: {
                $0.objectID == childID
              })
            else { return false }
            return child.parentSpace === object.container
              && child.lineage
                == lineageForDefinitionNode(
                  deployment.snapshot.lineage,
                  nodeKey: childSnapshot.localID
                )
              && child.lockInfo != nil
          })
        else {
          throw MikroKhorosError.runtime(
            "world_template.component_invalid",
            "a live world-template component does not match its deployment snapshot",
            details: ["component": component.componentKey]
          )
        }
      }
    }
    return warnings.sorted()
  }

  /// Shared human-management description consumed by the CLI and future UI.
  public func managementInterface(for inventoryQuery: String) throws -> JSONValue {
    guard let inventory else {
      throw MikroKhorosError.runtime(
        "inventory.store_unavailable",
        "this world runtime has no Inventory store"
      )
    }
    let object = try inventory.resolve(inventoryQuery)
    let package = try inventory.package(contentHash: object.packageHash)
    let readiness = try inventory.readiness(of: object)
    let copies = copies(inventoryID: object.id)
    let rules = restockRules.values.filter { $0.inventoryObjectID == object.id }
      .sorted { $0.id < $1.id }
    let listened = copies.filter { listeners.contains($0.hash) }
    let recentReports = reports.filter { $0.inventoryObjectID == object.id }.suffix(20)
    let encoded = try JSONEncoder().encode(package.manifest.management)
    let objectInterface = try JSONDecoder().decode(JSONValue.self, from: encoded)
    let fork: JSONValue =
      object.forkProvenance.map { provenance in
        .object([
          "parent_inventory_object_id": .string(provenance.parentInventoryObjectID),
          "parent_revision": .number(Double(provenance.parentRevision)),
          "forked_at": .string(ISO8601DateFormatter().string(from: provenance.forkedAt)),
        ])
      } ?? .null
    let identity: JSONValue = .object([
      "inventory_object_id": .string(object.id),
      "name": .string(object.name),
      "revision": .number(Double(object.revision)),
      "deleted": .bool(object.deleted),
      "folder_id": .string(object.folderID),
      "folder_path": .string(inventory.folderPath(for: object.folderID)),
      "world_binding": object.worldBinding.map { .string($0.worldID) } ?? .null,
      "fork": fork,
    ])
    let readinessValue: JSONValue = .object([
      "ready": .bool(readiness.ready),
      "missing_configuration": .array(readiness.missingConfiguration.map(JSONValue.string)),
      "missing_credentials": .array(readiness.missingCredentials.map(JSONValue.string)),
      "missing_capabilities": .array(
        readiness.missingCapabilities.map(\.rawValue).map(JSONValue.string)
      ),
    ])
    let recentReportValues: [JSONValue] = recentReports.map { report in
      .object([
        "id": .string(report.id),
        "object_id": .string(report.objectID),
        "type": .string(report.type),
        "title": .string(report.title),
        "timestamp": .string(ISO8601DateFormatter().string(from: report.timestamp)),
      ])
    }
    let selectedWorld: JSONValue = .object([
      "deployments": .array(
        Set(copies.compactMap { $0.lineage?.deploymentID }).sorted().map(JSONValue.string)
      ),
      "world_objects": .array(copies.map { .string($0.hash) }),
      "restock_rules": .array(rules.map { .string($0.id) }),
      "listeners": .array(listened.map { .string($0.hash) }),
      "recent_notifications": .array(recentReportValues),
    ])
    let controls: JSONValue = .array([
      .object(["id": .string("configure"), "mutating": .bool(true)]),
      .object(["id": .string("deploy"), "mutating": .bool(true)]),
      .object(["id": .string("inspect"), "mutating": .bool(false)]),
      .object(["id": .string("delete"), "mutating": .bool(true)]),
    ])
    let base: JSONValue = .object([
      "identity": identity,
      "readiness": readinessValue,
      "selected_world": selectedWorld,
      "controls": controls,
    ])
    return .object(["base": base, "object": objectInterface])
  }

  public func concreteObjects(
    containerID: String? = nil,
    type: String? = nil,
    packageID: String? = nil,
    inventoryID: String? = nil,
    deploymentID: String? = nil
  ) -> [MikroObject] {
    harness.objects.filter { object in
      object !== harness.world
        && (containerID == nil || object.parentSpace?.owner.hash == containerID)
        && (type == nil || object.typeName == type)
        && (packageID == nil || object.lineage?.packageID == packageID)
        && (inventoryID == nil || object.lineage?.inventoryObjectID == inventoryID)
        && (deploymentID == nil || object.lineage?.deploymentID == deploymentID)
    }
  }

  public func exactWorldObject(_ query: String) throws -> MikroObject {
    let object = try HumanSelectorResolver.resolve(
      query,
      among: harness.objects.filter { $0 !== harness.world },
      id: \.hash,
      name: { $0.name },
      kind: "world object",
      listCommand: "khoros world object list"
    ).value
    try (object as? LiveWorldObject)?.prepareForInteraction(harness: harness)
    return object
  }

  public func resolveDeploymentID(_ query: String, inventoryID: String? = nil) throws -> String {
    let identities = Array(
      Set(
        harness.objects.compactMap { object -> String? in
          guard let lineage = object.lineage,
            inventoryID == nil || lineage.inventoryObjectID == inventoryID
          else { return nil }
          return lineage.deploymentID
        })
    ).sorted()
    return try HumanSelectorResolver.resolve(
      query,
      among: identities,
      id: { $0 },
      kind: "deployment",
      listCommand: inventoryID == nil
        ? "khoros world object list" : "khoros inventory copies list \(inventoryID!)"
    ).value
  }

  public func worldManagementInterface(for objectID: String) throws -> JSONValue {
    let object = try exactWorldObject(objectID)
    // Agent genesis Messenger keeps its native agent function surface, but
    // its human World Using surface is the same typed contract as an
    // installed Messenger source. Resolve that contract before the native
    // provider so CLI and Web receive the three-region presentation instead
    // of the legacy agent-oriented management shape.
    if let messenger = try humanMessengerManagementInterface(for: object) {
      let contract = try worldUsingInterfaceJSON(messenger)
      return .object(["base": worldObjectBaseInterface(object), "object": contract])
    }
    if let native = try nativeManagementInterface(for: object) {
      let contract = try worldUsingInterfaceJSON(native)
      return .object(["base": worldObjectBaseInterface(object), "object": contract])
    }
    guard let lineage = object.lineage, let inventory else {
      return .object([
        "base": worldObjectBaseInterface(object),
        "object": .object([
          "actions": .array([]),
          "views": .array([]),
          "notifications": .array([]),
        ]),
      ])
    }
    let package = try inventory.package(contentHash: lineage.packageHash)
    let management = try effectiveWorldManagementInterface(
      for: object,
      retainedPackage: package
    )
    let contract = try worldUsingInterfaceJSON(management)
    return .object(["base": worldObjectBaseInterface(object), "object": contract])
  }

  /// The world surface is the Human Using surface of an already materialized
  /// object. Inventory Config fields belong to the source and must never be
  /// presented as editable world fields. Keep only world-scoped actions and
  /// views while preserving the canonical notification contract for both
  /// native and package-provided interfaces (including the trusted legacy
  /// Marketplace overlay).
  private func worldUsingInterfaceJSON(
    _ interface: ObjectManagementInterface
  ) throws -> JSONValue {
    let actions = interface.actions.filter { $0.scope.acceptsWorld }
    let views = interface.views.filter { $0.scope.acceptsWorld }
    let encodedActions = try JSONDecoder().decode(
      [JSONValue].self,
      from: JSONEncoder().encode(actions)
    )
    let encodedViews = try JSONDecoder().decode(
      [JSONValue].self,
      from: JSONEncoder().encode(views)
    )
    let encodedNotifications = try JSONDecoder().decode(
      [JSONValue].self,
      from: JSONEncoder().encode(interface.notifications)
    )
    var result: [String: JSONValue] = [
      "actions": .array(encodedActions),
      "views": .array(encodedViews),
      "notifications": .array(encodedNotifications),
    ]
    if let presentation = interface.presentation {
      result["presentation"] = try JSONDecoder().decode(
        JSONValue.self,
        from: JSONEncoder().encode(presentation)
      )
    }
    return .object(result)
  }

  @discardableResult
  public func runWorldManagementAction(
    objectID: String,
    actionID: String,
    inputs: [String]
  ) throws -> JSONValue {
    try runWorldManagementAction(
      objectID: objectID,
      actionID: actionID,
      inputs: inputs,
      mutationAuthorization: nil
    )
  }

  /// Runs one mutating Human Using action while the caller holds the exact
  /// product lock, and commits the Inventory and World documents as one
  /// recoverable unit. This is the only public mutation entry point for a
  /// world management action; the ordinary method remains available for
  /// read-only actions and rejects every mutating descriptor.
  @discardableResult
  public func runWorldManagementActionAtomically(
    objectID: String,
    actionID: String,
    inputs: [String],
    whileHolding productLock: ProductStateLock
  ) throws -> JSONValue {
    try productLock.validate(protecting: productRoot)
    let resolved = try resolveWorldManagementAction(objectID: objectID, actionID: actionID)
    if resolved.action.mutating { try inventory?.requireWritable() }
    guard resolved.action.mutating else {
      return try runWorldManagementAction(
        objectID: objectID,
        actionID: actionID,
        inputs: inputs,
        mutationAuthorization: nil
      )
    }

    let worldID = harness.world.hash
    guard InventoryIdentity.isValid(worldID), document.worldID == worldID else {
      throw MikroKhorosError.runtime(
        "object.management_world_identity_invalid",
        "the runtime cannot prove the exact world document for this mutation"
      )
    }
    let worldURL =
      productRoot
      .appendingPathComponent("worlds", isDirectory: true)
      .appendingPathComponent("\(worldID).json", isDirectory: false)
      .standardizedFileURL
    guard FileManager.default.fileExists(atPath: worldURL.path) else {
      throw MikroKhorosError.runtime(
        "world.not_found",
        "the selected world must be saved before a world Using mutation can run",
        details: ["world": worldID]
      )
    }

    var targets = [worldURL]
    let priorInventory = inventory?.document
    if let inventory {
      let expectedInventoryURL =
        productRoot
        .appendingPathComponent("inventory.json", isDirectory: false)
        .standardizedFileURL
      let actualInventoryURL = inventory.url.resolvingSymlinksInPath().standardizedFileURL
      guard actualInventoryURL == expectedInventoryURL else {
        throw MikroKhorosError.runtime(
          "object.management_storage_mismatch",
          "the runtime Inventory does not belong to the locked product root",
          details: [
            "inventory": actualInventoryURL.path,
            "product_root": productRoot.path,
          ]
        )
      }
      targets.insert(actualInventoryURL, at: 0)
    }

    var priorDocument = document
    let priorCreditSnapshot = creditService.snapshot()
    priorDocument.credit = priorCreditSnapshot
    let transaction = try ProductStateTransaction.begin(
      targets: targets,
      affectedWorldIDs: [worldID],
      root: productRoot
    )
    do {
      let result = try runWorldManagementAction(
        objectID: objectID,
        actionID: actionID,
        inputs: inputs,
        mutationAuthorization: .issue()
      )
      if let inventory {
        let references = activeInventoryArtifactReferences
        try inventory.synchronizeWorldReferences(
          worldID: worldID,
          credentialHandles: references.credentialHandles,
          packageHashes: references.packageHashes,
          persist: false
        )
        try inventory.save(garbageCollectCredentials: false)
      }
      // Registration and replay validation are part of the persistence
      // boundary, not merely a projection concern.  Do this before the world
      // file is written so a source-less or otherwise forged object cannot be
      // committed by a Human Using action.
      try validateInventoryArtifacts()
      try WorldStore.save(
        document,
        to: worldURL,
        maximumBytes: configuration.runtime.maximumWorldBytes
      )
      try transaction.commit()
      return result
    } catch {
      var rollbackFailures: [String] = []
      if let inventory, let priorInventory {
        do {
          try inventory.restoreDocument(priorInventory, persist: false)
        } catch {
          rollbackFailures.append("inventory_memory")
        }
      }
      do {
        try transaction.rollback()
      } catch {
        rollbackFailures.append("durable_documents")
      }
      do {
        try restoreRuntimeState(
          from: priorDocument,
          creditSnapshot: priorCreditSnapshot
        )
      } catch {
        rollbackFailures.append("runtime_memory")
      }
      guard rollbackFailures.isEmpty else {
        let originalCode = (error as? MikroKhorosError)?.issue.code ?? "unexpected_error"
        throw MikroKhorosError.runtime(
          "object.management_recovery_required",
          "the failed world Using transaction could not restore every product document",
          details: [
            "failed_restores": rollbackFailures.joined(separator: ","),
            "original_error": originalCode,
            "world": worldID,
          ],
          suggestions: [
            "stop writing product state and restart mikrokhoros so transaction recovery can run"
          ]
        )
      }
      throw error
    }
  }

  private struct ResolvedWorldManagementAction {
    let object: MikroObject
    let action: ManagementAction
    let package: InstalledObjectPackage?
    let isHumanMessenger: Bool
  }

  private func humanMessengerManagementInterface(
    for object: MikroObject
  ) throws -> ObjectManagementInterface? {
    // `nativeManagedObject` is the authority here: it proves the concrete
    // object is the exact genesis Messenger bound to one agent. A package
    // id/type/name check alone would let an arbitrary installed object
    // impersonate the lifecycle Messenger's human surface.
    guard case .messenger = nativeManagedObject(for: object) else { return nil }
    return try FirstPartyPackageCatalog.manifest(
      named: FirstPartyPackageID.messenger
    ).management
  }

  private func resolveWorldManagementAction(
    objectID: String,
    actionID: String
  ) throws -> ResolvedWorldManagementAction {
    let object = try exactWorldObject(objectID)
    let management: ObjectManagementInterface
    let package: InstalledObjectPackage?
    let isHumanMessenger: Bool
    if let messenger = try humanMessengerManagementInterface(for: object) {
      management = messenger
      package = nil
      isHumanMessenger = true
    } else if let native = try nativeManagementInterface(for: object) {
      management = native
      package = nil
      isHumanMessenger = false
    } else {
      guard let lineage = object.lineage, let inventory else {
        throw MikroKhorosError.runtime(
          "object.management_unavailable",
          "the selected object has no human management interface"
        )
      }
      let retained = try inventory.package(contentHash: lineage.packageHash)
      management = try effectiveWorldManagementInterface(
        for: object,
        retainedPackage: retained
      )
      package = retained
      isHumanMessenger = false
    }
    guard let action = management.actions.first(where: { $0.id == actionID }) else {
      throw MikroKhorosError.runtime(
        "object.management_action_unknown",
        "the object source does not declare this world-object action"
      )
    }
    guard action.scope.acceptsWorld else {
      throw MikroKhorosError.runtime(
        "object.management_scope_denied",
        "this management action is available only on its Inventory source"
      )
    }
    return ResolvedWorldManagementAction(
      object: object,
      action: action,
      package: package,
      isHumanMessenger: isHumanMessenger
    )
  }

  private func runWorldManagementAction(
    objectID: String,
    actionID: String,
    inputs: [String],
    mutationAuthorization: WorldManagementMutationAuthorization?
  ) throws -> JSONValue {
    let resolved = try resolveWorldManagementAction(objectID: objectID, actionID: actionID)
    let object = resolved.object
    let action = resolved.action
    guard !action.mutating || mutationAuthorization != nil else {
      throw worldManagementTransactionRequiredError()
    }
    if resolved.isHumanMessenger {
      guard inputs.count == action.parameters.count else {
        throw MikroKhorosError.runtime(
          "object.management_input_invalid",
          "the world-object action received the wrong inputs"
        )
      }
      for (index, parameter) in action.parameters.enumerated() {
        try validateWorldManagementInput(
          inputs[index],
          type: action.inputTypes[parameter] ?? .text,
          choices: action.inputChoices[parameter] ?? [],
          maximumCharacters: configuration.runtime.maximumModelFieldCharacters,
          parameter: parameter
        )
      }
      let broker = ObjectCapabilityBroker(granted: object.capturedCapabilities)
      for capability in action.requiredCapabilities { try broker.require(capability) }
      let startingRevision = object.instanceRevision
      let managementContext = try WorldObjectManagementContext(
        object: object,
        harness: harness,
        humanHost: try humanUsingHostService(
          for: object,
          mutationAuthorization: mutationAuthorization
        )
      )
      let output = try FirstPartyObjectRuntimeAdapter().runWorldAction(
        action,
        inputs: inputs,
        context: managementContext,
        limits: configuration.runtime
      )
      if action.mutating, object.instanceRevision == startingRevision {
        object.advanceInstanceRevision()
        try harness.notifyObjectStateChanged(object)
      }
      return output
    }
    if resolved.package == nil {
      guard
        let result = try runNativeManagementAction(
          actionID,
          inputs: inputs,
          on: object,
          mutationAuthorization: mutationAuthorization
        )
      else {
        throw MikroKhorosError.runtime(
          "object.management_unavailable",
          "the selected object has no trusted native management provider"
        )
      }
      return result
    }
    guard let package = resolved.package, let inventory else {
      throw MikroKhorosError.runtime(
        "object.management_unavailable",
        "the selected object has no package-backed management provider"
      )
    }
    guard inputs.count == action.parameters.count else {
      throw MikroKhorosError.runtime(
        "object.management_input_invalid", "the world-object action received the wrong inputs")
    }
    for (index, parameter) in action.parameters.enumerated() {
      try validateWorldManagementInput(
        inputs[index],
        type: action.inputTypes[parameter] ?? .text,
        choices: action.inputChoices[parameter] ?? [],
        maximumCharacters: configuration.runtime.maximumModelFieldCharacters,
        parameter: parameter
      )
    }
    let broker = ObjectCapabilityBroker(granted: object.capturedCapabilities)
    for capability in action.requiredCapabilities { try broker.require(capability) }
    guard package.manifest.runtime == .nativeSwift else {
      throw MikroKhorosError.runtime(
        "object.management_runtime_unavailable",
        "this runtime does not provide concrete-instance management actions"
      )
    }
    let startingRevision = object.instanceRevision
    let managementContext = try WorldObjectManagementContext(
      object: object,
      harness: harness,
      humanHost: try humanUsingHostService(
        for: object,
        mutationAuthorization: mutationAuthorization
      )
    )
    let output = try inventory.runtimeRegistry.adapter(for: package.manifest).runWorldAction(
      action,
      inputs: inputs,
      context: managementContext,
      limits: configuration.runtime
    )
    if action.mutating, object.instanceRevision == startingRevision {
      object.advanceInstanceRevision()
      try harness.notifyObjectStateChanged(object)
    }
    return output
  }

  public func renderWorldManagementView(
    objectID: String,
    viewID: String,
    query: String = "",
    enteredValues: [String: JSONValue] = [:]
  ) throws -> JSONValue {
    let object = try exactWorldObject(objectID)
    if let messenger = try humanMessengerManagementInterface(for: object) {
      guard let view = messenger.views.first(where: { $0.id == viewID }) else {
        throw MikroKhorosError.runtime(
          "object.management_view_unknown",
          "the object source does not declare this world-object view"
        )
      }
      guard view.scope.acceptsWorld else {
        throw MikroKhorosError.runtime(
          "object.management_scope_denied",
          "this view is available only on its Inventory source"
        )
      }
      let managementContext = try WorldObjectManagementContext(
        object: object,
        harness: harness,
        humanHost: try humanUsingHostService(for: object)
      )
      return try FirstPartyObjectRuntimeAdapter().renderWorldView(
        view,
        context: managementContext,
        limits: configuration.runtime,
        query: query,
        enteredValues: enteredValues
      )
    }
    if let result = try renderNativeManagementView(viewID, on: object) {
      return result
    }
    guard let lineage = object.lineage, let inventory else {
      throw MikroKhorosError.runtime(
        "object.management_unavailable", "the selected object has no human-facing views")
    }
    let package = try inventory.package(contentHash: lineage.packageHash)
    let management = try effectiveWorldManagementInterface(
      for: object,
      retainedPackage: package
    )
    guard let view = management.views.first(where: { $0.id == viewID }) else {
      throw MikroKhorosError.runtime(
        "object.management_view_unknown",
        "the object source does not declare this world-object view")
    }
    guard view.scope.acceptsWorld else {
      throw MikroKhorosError.runtime(
        "object.management_scope_denied", "this view is available only on its Inventory source")
    }
    guard package.manifest.runtime == .nativeSwift else {
      throw MikroKhorosError.runtime(
        "object.management_runtime_unavailable",
        "this runtime does not provide concrete-instance management views"
      )
    }
    let managementContext = try WorldObjectManagementContext(
      object: object,
      harness: harness,
      humanHost: try humanUsingHostService(for: object)
    )
    return try inventory.runtimeRegistry.adapter(for: package.manifest).renderWorldView(
      view, context: managementContext, limits: configuration.runtime)
  }

  /// Returns the package's persisted management contract, except for the one
  /// explicitly registered default-khoros 1.0 -> 1.1 Marketplace migration.
  /// The overlay is derived from exact persisted template/package identity on
  /// every load, so replay needs no mutable migration flag and cannot create a
  /// second facility or rewrite concrete lineage.
  private func effectiveWorldManagementInterface(
    for object: MikroObject,
    retainedPackage: InstalledObjectPackage
  ) throws -> ObjectManagementInterface {
    if retainedPackage.manifest.id == FirstPartyPackageID.messenger,
      let lineage = object.lineage,
      lineage.packageID == FirstPartyPackageID.messenger,
      lineage.packageHash == retainedPackage.contentHash
    {
      // Both the current 1.1 artifact and the one exact trusted 1.0 artifact
      // use the current contact-scoped Human Using surface. Runtime adapter
      // validation still receives the retained bytes, so this cannot turn an
      // arbitrary same-id package into a Messenger.
      try FirstPartyObjectRuntimeAdapter().validate(manifest: retainedPackage.manifest)
      return try FirstPartyPackageCatalog.manifest(
        named: FirstPartyPackageID.messenger
      ).management
    }
    guard retainedPackage.manifest.id == FirstPartyPackageID.marketplace,
      let lineage = object.lineage,
      lineage.packageID == FirstPartyPackageID.marketplace,
      lineage.packageHash == retainedPackage.contentHash,
      let template = lineage.worldTemplate,
      let application = document.templateApplications.first(where: {
        $0.id == template.applicationID && $0.templateID == template.templateID
      })
    else { return retainedPackage.manifest.management }

    let catalog = WorldTemplateCatalog.installedCLI()
    let persisted = try catalog.resolvePersisted(
      templateID: application.templateID,
      version: application.templateVersion,
      contentHash: application.templateContentHash
    )
    let current = try catalog.resolve(application.templateID)
    guard let migration = catalog.migration(from: persisted, to: current),
      migration.strategy == .canonicalManagementOverlay,
      template.templateVersion == persisted.version,
      migration.trustedPackageContentHashes[FirstPartyPackageID.marketplace]
        == retainedPackage.contentHash,
      application.components.contains(where: {
        $0.componentKey == DefaultKhorosComponent.marketplace.rawValue
          && $0.rootObjectID == object.hash
      })
    else { return retainedPackage.manifest.management }

    // Adapter validation below still receives the exact retained 1.0
    // manifest. Only the Human contract is overlaid from the current trusted
    // built-in definition.
    return try FirstPartyPackageCatalog.manifest(
      named: FirstPartyPackageID.marketplace
    ).management
  }

  @discardableResult
  public func moveWorldObject(
    objectID: String,
    to destinationQuery: String,
    at requestedCoordinate: Coordinate = .origin,
    autoAdapt: Bool = false
  ) throws -> Coordinate {
    let object = try exactWorldObject(objectID)
    guard !harness.agents.contains(where: { $0.backpack === object }) else {
      throw MikroKhorosError.runtime(
        "object.fixed_agent_attachment",
        "the Backpack is a fixed agent attachment and cannot be moved or dropped",
        suggestions: ["use `backpack open` or `backpack close` to change the agent's active space"]
      )
    }
    guard !(object is AnchoredWorldObject) else {
      throw MikroKhorosError.runtime(
        "object.anchored",
        "the projected filesystem object is anchored to its user-workspace projection"
      )
    }
    let destination = try resolveDeploymentDestination(destinationQuery)
    guard let space = destination.container else {
      throw MikroKhorosError.runtime(
        "object.destination_not_container", "the selected destination is not a container")
    }
    let actual: Coordinate
    if deploymentCoordinateIsAvailable(requestedCoordinate, in: space, reserved: []) {
      actual = requestedCoordinate
    } else if autoAdapt {
      actual = nearestDeploymentCoordinate(in: space, around: requestedCoordinate, reserved: [])
    } else {
      throw MikroKhorosError.runtime(
        "placement.occupied", "the requested destination coordinate is occupied",
        suggestions: ["choose another coordinate or enable auto-adapt placement"])
    }
    let previousChain = creditService.chain
    try harness.moveObject(object, to: actual, in: space)
    let revision = object.advanceInstanceRevision()
    document.residentEvents.append(
      .objectMoved(
        objectID: object.hash,
        destinationObjectID: destination.hash,
        coordinate: actual,
        instanceRevision: revision
      )
    )
    document.credit = creditService.snapshot()
    try appendCreditOperation(
      records: creditRecords(after: creditService.chain, comparedTo: previousChain),
      actor: CreditActor.system.rawValue
    )
    return actual
  }

  public func copies(
    inventoryID: String,
    deploymentID: String? = nil,
    listenedOnly: Bool = false
  ) -> [MikroObject] {
    harness.objects.filter { object in
      guard let lineage = object.lineage,
        lineage.inventoryObjectID == inventoryID,
        deploymentID == nil || lineage.deploymentID == deploymentID
      else { return false }
      return !listenedOnly || listeners.contains(object.hash)
    }.sorted { $0.hash < $1.hash }
  }

  public func previewCopyDeletion(
    inventoryID: String,
    scope: WorldCopyDeleteScope,
    recursive: Bool = false
  ) throws -> WorldCopyDeletionPreview {
    let descendants = copies(inventoryID: inventoryID)
    let selected: [MikroObject]
    switch scope {
    case .all:
      selected = descendants
    case .deployments(let deploymentIDs):
      guard !deploymentIDs.isEmpty else {
        throw MikroKhorosError.command("at least one deployment id is required")
      }
      selected = descendants.filter {
        $0.lineage.map { deploymentIDs.contains($0.deploymentID) } == true
      }
    case .objects(let objectIDs):
      guard !objectIDs.isEmpty else {
        throw MikroKhorosError.command("at least one concrete object id is required")
      }
      selected = try objectIDs.map { query in
        let object = try harness.resolveObject(query)
        guard object.lineage?.inventoryObjectID == inventoryID else {
          throw MikroKhorosError.runtime(
            "inventory.copy_scope_mismatch",
            "the selected world object does not descend from this Inventory object",
            details: ["object": object.hash]
          )
        }
        return object
      }
    }
    guard !selected.isEmpty else {
      throw MikroKhorosError.runtime(
        "inventory.copy_not_found",
        "the delete scope resolves to no concrete world objects"
      )
    }
    let selectedIDs = Set(selected.map(\.hash))
    let roots = selected.filter { object in
      var parent = object.parentSpace?.owner
      while let value = parent {
        if selectedIDs.contains(value.hash) { return false }
        parent = value.parentSpace?.owner
      }
      return true
    }
    for object in roots where !recursive && !(object.container?.items.isEmpty ?? true) {
      throw MikroKhorosError.runtime(
        "inventory.copy_container_not_empty",
        "a selected container is not empty",
        details: ["object": object.hash],
        suggestions: ["preview the deletion again with recursive deletion enabled"]
      )
    }
    let affected =
      recursive
      ? roots.flatMap { [$0] + $0.walkContents() }
      : roots
    if recursive {
      for root in roots {
        let rootDeploymentID = root.lineage?.deploymentID
        let foreign = ([root] + root.walkContents()).first { member in
          guard let lineage = member.lineage else { return true }
          return lineage.inventoryObjectID != inventoryID
            || lineage.deploymentID != rootDeploymentID
        }
        if let foreign {
          throw MikroKhorosError.runtime(
            "inventory.copy_foreign_descendant",
            "a recursive Inventory cleanup would include a foreign nested object",
            details: ["object": foreign.hash, "root": root.hash],
            suggestions: [
              "remove the foreign nested object first or select only the exact Inventory deployment"
            ]
          )
        }
      }
    }
    return WorldCopyDeletionPreview(
      rootObjectIDs: roots.map(\.hash),
      affectedObjectIDs: Array(Set(affected.map(\.hash)))
    )
  }

  /// Validate the complete deletion set before the first mutation.  Harness
  /// `removeObject` has the same lifecycle guards, but checking only the root
  /// lets an earlier root be deleted before a later root's nested Wallet is
  /// rejected.  Treat this as the transaction's prepare phase: all concrete
  /// identities, registrations, and active-agent boundaries are checked for
  /// every root/subtree before prices, listeners, template flags, events, or
  /// the object registry are changed.
  private func preflightCopyDeletion(
    inventoryID: String,
    preview: WorldCopyDeletionPreview,
    recursive: Bool
  ) throws -> [MikroObject] {
    var roots: [MikroObject] = []
    var visited = Set<String>()
    let expectedAffected = Set(preview.affectedObjectIDs)

    for rootID in preview.rootObjectIDs {
      guard let root = harness.findObject(rootID),
        root.lineage?.inventoryObjectID == inventoryID
      else {
        throw MikroKhorosError.runtime(
          "inventory.copy_changed",
          "the resolved deletion targets changed before commit",
          suggestions: ["run the deletion preview again"]
        )
      }

      let members = recursive ? [root] + root.walkContents() : [root]
      for member in members {
        guard visited.insert(member.hash).inserted,
          harness.findObject(member.hash) === member
        else {
          throw MikroKhorosError.runtime(
            "inventory.copy_changed",
            "the resolved deletion targets changed before commit",
            suggestions: ["run the deletion preview again"]
          )
        }

        if recursive {
          let rootDeploymentID = root.lineage?.deploymentID
          guard let lineage = member.lineage,
            lineage.inventoryObjectID == inventoryID,
            lineage.deploymentID == rootDeploymentID
          else {
            throw MikroKhorosError.runtime(
              "inventory.copy_foreign_descendant",
              "a recursive Inventory cleanup would include a foreign nested object",
              details: ["object": member.hash, "root": root.hash]
            )
          }
        }

        if let lock = member.lockInfo,
          lock.mode == .allowOnly,
          lock.reason == "purchased_claim"
        {
          throw MikroKhorosError.runtime(
            "inventory.copy_in_use",
            "a selected source contains an item claimed by an agent and awaiting pickup",
            details: ["object": member.hash, "root": root.hash],
            suggestions: ["let the buyer pick up the claimed item before moving the source"]
          )
        }

        if let carrier = agentCustodyCarrier(for: member) {
          throw MikroKhorosError.runtime(
            "inventory.copy_in_use",
            "a selected Inventory object is in an agent's custody",
            details: ["object": member.hash, "agent": carrier.hash],
            suggestions: ["return the object from the agent before moving the source"]
          )
        }

        // A genesis Wallet is a live lifecycle attachment and a registered
        // Wallet remains protected even after its bearer has handed it off or
        // left it ownerless.  Check exact object identity, never a type/name
        // proxy, so a same-shaped unregistered object is still deletable.
        if creditService.registration(for: member.hash) != nil {
          guard member is WalletObject else {
            throw MikroKhorosError.runtime(
              "inventory.copy_changed",
              "a registered wallet identity was replaced in the deletion target",
              details: ["object": member.hash]
            )
          }
          throw MikroKhorosError.runtime(
            "inventory.copy_in_use",
            "a selected object contains a registered Wallet",
            details: ["object": root.hash]
          )
        }
        if let wallet = member as? WalletObject,
          harness.agents.contains(where: { $0.wallet === wallet })
        {
          throw MikroKhorosError.runtime(
            "inventory.copy_in_use",
            "a selected object contains an active Wallet attachment",
            details: ["object": root.hash]
          )
        }

        guard !harness.agents.contains(where: { $0.backpack === member }) else {
          throw MikroKhorosError.runtime(
            "inventory.copy_in_use",
            "a selected object is an agent lifecycle attachment",
            details: ["object": root.hash]
          )
        }
      }

      if root.container != nil,
        harness.activeAgents.contains(where: { $0.space.isInside(root) })
      {
        throw MikroKhorosError.runtime(
          "inventory.copy_in_use",
          "a selected container contains an active agent",
          details: ["object": root.hash]
        )
      }
      roots.append(root)
    }

    guard visited == expectedAffected else {
      throw MikroKhorosError.runtime(
        "inventory.copy_changed",
        "the resolved deletion targets changed before commit",
        suggestions: ["run the deletion preview again"]
      )
    }
    return roots
  }

  /// Returns the exact agent carrying an object either as a holding root or
  /// anywhere below a holding/backpack root.  WorldRuntime's normal removal
  /// path only protects the root backpack and direct holding slots; scope
  /// cleanup must also protect nested carried objects because deleting their
  /// ancestor would otherwise silently revoke the agent's custody.
  private func agentCustodyCarrier(for object: MikroObject) -> Agent? {
    for agent in harness.agents {
      let roots = agent.holdings.occupiedRoots + [agent.backpack]
      for root in roots {
        if root === object || root.walkContents().contains(where: { $0 === object }) {
          return agent
        }
      }
    }
    return nil
  }

  @discardableResult
  public func deleteCopies(
    inventoryID: String,
    scope: WorldCopyDeleteScope,
    recursive: Bool = false
  ) throws -> WorldCopyDeletionPreview {
    let preview = try previewCopyDeletion(
      inventoryID: inventoryID,
      scope: scope,
      recursive: recursive
    )
    let roots = try preflightCopyDeletion(
      inventoryID: inventoryID,
      preview: preview,
      recursive: recursive
    )

    // Commit only after every root has passed the complete preflight above.
    // `Harness.removeObject` repeats these guards; with the world isolated to
    // this synchronous mutation, no fallible work remains between roots and
    // therefore a later protected subtree cannot leave an earlier root
    // partially deleted.
    removeMerchantPrices(for: Set(preview.affectedObjectIDs))
    for object in roots { try harness.removeObject(object) }
    listeners.subtract(preview.affectedObjectIDs)
    let deletedRootIDs = Set(preview.rootObjectIDs)
    for index in document.templateApplications.indices {
      document.templateApplications[index].markInactive(rootObjectIDs: deletedRootIDs)
    }
    document.residentEvents.append(.objectsDeleted(objectIDs: preview.rootObjectIDs))
    retainActiveInventoryReferences()
    return preview
  }

  /// Returns the complete, exact set of world-local state owned by one
  /// Inventory fork.  Scope moves use this prepare-phase snapshot before any
  /// fork is tombstoned: concrete deployments (including descendants),
  /// listeners, merchant Using rules, human notifications, and legacy human
  /// reports are all accounted for in one deterministic record.
  public func previewInventoryUsingCleanup(
    inventoryID: String,
    moveContext: WorldInventoryUsingCleanupContext? = nil
  ) throws -> WorldInventoryUsingCleanupPreview {
    if let moveContext, moveContext.disposition != .removed {
      throw MikroKhorosError.runtime(
        "inventory.using_cleanup_context_forbidden",
        "scope-move cleanup contexts are owned by the product scope-move service"
      )
    }
    return try makeInventoryUsingCleanupPreview(
      inventoryID: inventoryID,
      allowDeletedSource: false,
      validateLifecycleBlockers: true,
      moveContext: moveContext
    )
  }

  /// Prepare the historical projection cleanup used by
  /// `InventoryScopeMoveService`.  This is intentionally internal: callers
  /// cannot manufacture a `.moved` or `.deletedFork` context and append an
  /// event that replay could not authenticate against Inventory's audit.
  func previewInventoryUsingCleanupForScopeMove(
    inventoryID: String,
    moveContext: WorldInventoryUsingCleanupContext
  ) throws -> WorldInventoryUsingCleanupPreview {
    try makeInventoryUsingCleanupPreview(
      inventoryID: inventoryID,
      allowDeletedSource: true,
      validateLifecycleBlockers: true,
      moveContext: moveContext
    )
  }

  /// Removes one fork's complete world-local projection and appends one
  /// replayable cleanup event.  `expected` must be the result of the prepare
  /// call; the exact-ID comparison prevents a concurrent graph change from
  /// broadening or narrowing a destructive move.
  @discardableResult
  public func removeInventoryUsingData(
    inventoryID: String,
    expected: WorldInventoryUsingCleanupPreview? = nil,
    moveContext: WorldInventoryUsingCleanupContext? = nil
  ) throws -> WorldInventoryUsingCleanupPreview {
    let effectiveContext = moveContext ?? expected?.moveContext
    if let effectiveContext, effectiveContext.disposition != .removed {
      throw MikroKhorosError.runtime(
        "inventory.using_cleanup_context_forbidden",
        "scope-move cleanup contexts are owned by the product scope-move service"
      )
    }
    let preview = try makeInventoryUsingCleanupPreview(
      inventoryID: inventoryID,
      allowDeletedSource: false,
      validateLifecycleBlockers: true,
      moveContext: effectiveContext
    )
    if let expected, expected != preview {
      throw MikroKhorosError.runtime(
        "inventory.using_cleanup_changed",
        "the world-local Using data changed after the move preview",
        suggestions: ["run the Inventory move preview again"]
      )
    }
    try applyInventoryUsingCleanup(preview.record, appendEvent: true)
    return preview
  }

  /// Commit a prepared scope-move cleanup.  The service supplies the exact
  /// historical context while the runtime still performs the full graph and
  /// custody preflight before appending the durable event.
  @discardableResult
  func removeInventoryUsingDataForScopeMove(
    inventoryID: String,
    expected: WorldInventoryUsingCleanupPreview,
    moveContext: WorldInventoryUsingCleanupContext
  ) throws -> WorldInventoryUsingCleanupPreview {
    guard moveContext.disposition != .removed || moveContext.sourceAfterDeleted else {
      // `.removed` is also used for an already tombstoned fork whose residual
      // world projection is being cleaned.  It is still a service-owned
      // operation and must not be reachable through the public API.
      throw MikroKhorosError.runtime(
        "inventory.using_cleanup_context_invalid",
        "the scope-move cleanup context is not a service-owned transition"
      )
    }
    let preview = try makeInventoryUsingCleanupPreview(
      inventoryID: inventoryID,
      allowDeletedSource: true,
      validateLifecycleBlockers: true,
      moveContext: moveContext
    )
    guard preview == expected else {
      throw MikroKhorosError.runtime(
        "inventory.using_cleanup_changed",
        "the world-local Using data changed after the move preview",
        suggestions: ["run the Inventory move preview again"]
      )
    }
    try applyInventoryUsingCleanup(preview.record, appendEvent: true)
    return preview
  }

  /// Compatibility spelling for callers that describe the operation as
  /// deleting a fork's world installation rather than removing its Using
  /// projection.
  @discardableResult
  public func deleteInventoryUsingData(
    inventoryID: String,
    expected: WorldInventoryUsingCleanupPreview? = nil
  ) throws -> WorldInventoryUsingCleanupPreview {
    try removeInventoryUsingData(inventoryID: inventoryID, expected: expected)
  }

  private func makeInventoryUsingCleanupPreview(
    inventoryID: String,
    allowDeletedSource: Bool,
    validateLifecycleBlockers: Bool,
    historicalSourceIdentity: WorldInventoryUsingCleanupSourceIdentity? = nil,
    moveContext: WorldInventoryUsingCleanupContext? = nil
  ) throws -> WorldInventoryUsingCleanupPreview {
    guard InventoryIdentity.isValid(inventoryID), let inventory else {
      throw MikroKhorosError.runtime(
        "inventory.using_source_invalid",
        "the world-local Using source is unavailable"
      )
    }
    let source = try inventory.resolve(inventoryID, includeDeleted: true)
    let currentSourceIdentity = WorldInventoryUsingCleanupSourceIdentity(
      packageID: source.packageID,
      packageVersion: source.packageVersion,
      packageHash: source.packageHash,
      inventoryRevision: source.revision,
      forkParentInventoryObjectID: source.forkProvenance?.parentInventoryObjectID,
      forkParentRevision: source.forkProvenance?.parentRevision,
      worldID: source.worldBinding?.worldID,
      sourceDeleted: source.deleted
    )
    let effectiveMoveContext =
      moveContext
      ?? Self.defaultCleanupContext(
        for: source,
        worldID: harness.world.hash
      )
    try validateCleanupContext(effectiveMoveContext)
    let bindingMatchesWorld = source.worldBinding?.worldID == harness.world.hash
    let sourceIdentityMatches =
      historicalSourceIdentity.map {
        Self.matchesHistoricalSource(
          current: currentSourceIdentity,
          historical: $0,
          source: source,
          context: effectiveMoveContext
        )
      } ?? false
    if let historicalSourceIdentity, allowDeletedSource {
      try validateHistoricalCleanupDisposition(
        effectiveMoveContext,
        source: source,
        historicalSourceIdentity: historicalSourceIdentity
      )
    }
    let sourceIsBeforeMove =
      bindingMatchesWorld
      && source.scope == effectiveMoveContext.sourceBeforeScope
      && (!source.deleted
        || (effectiveMoveContext.disposition == .removed
          && effectiveMoveContext.sourceAfterDeleted))
    // Older worlds could contain a direct deployment or merchant Using rule
    // for a General source.  It has no world binding, but its projection is
    // still owned by this world and must be removed before the source is
    // relocated.  This branch is service-only in practice (the public API
    // rejects non-removal contexts) and remains exact because the cleanup
    // record enumerates every affected identity.
    let directGeneralProjection =
      effectiveMoveContext.disposition == .removed
      && effectiveMoveContext.sourceBeforeScope.isGeneral
      && effectiveMoveContext.sourceAfterScope.isGeneral
      && !source.deleted
      && source.scope.isGeneral
    let directGeneralMoveProjection =
      effectiveMoveContext.disposition == .moved
      && effectiveMoveContext.sourceBeforeScope.isGeneral
      && effectiveMoveContext.moveFromScope.isGeneral
      && !effectiveMoveContext.moveToScope.isGeneral
      && effectiveMoveContext.sourceAfterScope == effectiveMoveContext.moveToScope
      && !effectiveMoveContext.sourceAfterDeleted
      && !source.deleted
      && source.scope.isGeneral
    let sourceMatchesCleanup: Bool
    if let historicalSourceIdentity {
      _ = historicalSourceIdentity
      sourceMatchesCleanup = allowDeletedSource && sourceIdentityMatches
    } else {
      sourceMatchesCleanup =
        sourceIsBeforeMove
        || directGeneralProjection
        || directGeneralMoveProjection
    }
    guard sourceMatchesCleanup
    else {
      throw MikroKhorosError.runtime(
        "inventory.using_source_invalid",
        "the Inventory object is not an active world-bound source for this world",
        details: [
          "inventory_object": inventoryID,
          "world": harness.world.hash,
        ]
      )
    }
    // Template sources are canonical facility inputs, not ordinary world
    // Using data.  Their lifecycle is owned by the template transaction and
    // must never be removed by an Inventory scope move.
    guard source.templateSource == nil else {
      throw MikroKhorosError.runtime(
        "inventory.using_template_source",
        "a canonical world-template source cannot be removed as ordinary Using data",
        details: ["inventory_object": inventoryID]
      )
    }

    let allCopies = copies(inventoryID: inventoryID)
    let copyDeletion: WorldCopyDeletionPreview?
    if allCopies.isEmpty {
      copyDeletion = nil
    } else {
      let preview = try previewCopyDeletion(
        inventoryID: inventoryID,
        scope: .all,
        recursive: true
      )
      if validateLifecycleBlockers {
        _ = try preflightCopyDeletion(
          inventoryID: inventoryID,
          preview: preview,
          recursive: true
        )
      }
      copyDeletion = preview
    }

    let concreteIDs = copyDeletion?.affectedObjectIDs ?? []
    let rootIDs = copyDeletion?.rootObjectIDs ?? []
    let concreteSet = Set(concreteIDs)
    let listenerIDs = listeners.filter { concreteSet.contains($0) }.sorted()

    let merchantIDs = Set(
      concreteIDs.compactMap { harness.findObject($0) as? MerchantObject }.map(\.hash)
    )
    let rules = restockRules.values
      .filter {
        $0.inventoryObjectID == inventoryID || merchantIDs.contains($0.merchantID)
      }
      .sorted { $0.id < $1.id }
    for rule in rules {
      // This validates the exact merchant/shop lineage and all material
      // records before anything is removed.  It also rejects a malformed
      // rule that would otherwise leave a stale catalog entry behind.
      try validatePersistedRestockRule(rule)
    }
    let ruleIDs = rules.map(\.id)
    let ruleSet = Set(ruleIDs)
    let notificationIDs =
      restockNotifications
      .filter {
        $0.inventoryObjectID == inventoryID || ruleSet.contains($0.restockRuleID)
      }
      .map(\.id)
      .sorted()
    let reportIDs =
      reports
      .filter {
        $0.inventoryObjectID == inventoryID || concreteSet.contains($0.objectID)
      }
      .map(\.id)
      .sorted()

    return WorldInventoryUsingCleanupPreview(
      worldID: harness.world.hash,
      inventoryObjectID: inventoryID,
      sourceIdentity: currentSourceIdentity,
      moveContext: effectiveMoveContext,
      rootObjectIDs: rootIDs,
      concreteObjectIDs: concreteIDs,
      listenerObjectIDs: listenerIDs,
      restockRuleIDs: ruleIDs,
      restockNotificationIDs: notificationIDs,
      reportIDs: reportIDs
    )
  }

  private func validateHistoricalCleanupDisposition(
    _ context: WorldInventoryUsingCleanupContext,
    source: InventoryObjectRecord,
    historicalSourceIdentity: WorldInventoryUsingCleanupSourceIdentity
  ) throws {
    let historicalDeletionState: Bool =
      context.disposition == .removed ? context.sourceAfterDeleted : false
    guard historicalSourceIdentity.worldID == context.sourceBeforeScope.worldID,
      historicalSourceIdentity.sourceDeleted == historicalDeletionState
    else {
      throw MikroKhorosError.persistence(
        "inventory Using cleanup source history does not match its world boundary"
      )
    }
    switch context.disposition {
    case .removed:
      // Projection-only cleanup deliberately has no scope audit.  It is valid
      // only while the source is still in the exact scope/lineage that owned
      // this world projection.  A later scope move must use `.moved` and its
      // immutable Inventory audit instead.
      guard context.moveSourceRevision == nil,
        source.scope == context.sourceAfterScope,
        source.deleted == context.sourceAfterDeleted
      else {
        throw MikroKhorosError.persistence(
          "inventory Using cleanup removal changed the source state"
        )
      }
    case .moved, .deletedFork:
      guard let moveSourceRevision = context.moveSourceRevision,
        moveSourceRevision > 0
      else {
        throw MikroKhorosError.persistence(
          "inventory Using cleanup move is missing its source revision"
        )
      }
    }

    let historicalParentID = historicalSourceIdentity.forkParentInventoryObjectID
    let historicalParentRevision = historicalSourceIdentity.forkParentRevision
    if let historicalParentID {
      guard InventoryIdentity.isValid(historicalParentID),
        let historicalParentRevision,
        historicalParentRevision > 0,
        let inventory,
        let parent = try? inventory.resolve(historicalParentID, includeDeleted: true),
        parent.revision >= historicalParentRevision
      else {
        throw MikroKhorosError.persistence(
          "inventory Using cleanup source parent lineage is invalid"
        )
      }

      switch context.disposition {
      case .deletedFork:
        // The General source may have moved again (or even been tombstoned)
        // by the time this old world is reloaded.  The immutable audit on the
        // parent is the proof of the exact General -> destination transition;
        // requiring its current scope would make historical worlds unloadable.
        guard source.deleted,
          parent.forkProvenance == nil,
          source.forkProvenance?.parentInventoryObjectID == historicalParentID,
          source.forkProvenance?.parentRevision == historicalParentRevision
        else {
          throw MikroKhorosError.persistence(
            "inventory Using cleanup fork does not match the moved General source"
          )
        }
        guard
          hasMatchingScopeMoveAudit(
            in: parent,
            sourceRevision: context.moveSourceRevision!,
            context: context,
            parentInventoryObjectID: nil,
            parentRevision: nil
          )
        else {
          throw MikroKhorosError.persistence(
            "inventory Using cleanup fork has no matching General-source move audit"
          )
        }
      case .moved:
        // A world fork moved to another world keeps its parent.  A fork moved
        // back to General clears it, and later moves may change the current
        // scope again.  Authenticate the historical transition itself and
        // then prove any cleared parent through a later immutable audit.
        guard
          hasMatchingScopeMoveAudit(
            in: source,
            sourceRevision: context.moveSourceRevision!,
            context: context,
            parentInventoryObjectID: historicalParentID,
            parentRevision: historicalParentRevision
          )
        else {
          throw MikroKhorosError.persistence(
            "inventory Using cleanup source has no matching scope-move audit"
          )
        }
        if let currentParent = source.forkProvenance {
          guard currentParent.parentInventoryObjectID == historicalParentID,
            currentParent.parentRevision == historicalParentRevision
          else {
            throw MikroKhorosError.persistence(
              "inventory Using cleanup source parent lineage changed"
            )
          }
        } else {
          guard
            source.scopeMoveHistory.contains(where: { audit in
              audit.to.isGeneral
                && audit.forkParentInventoryObjectID == historicalParentID
                && audit.forkParentRevision == historicalParentRevision
            })
          else {
            throw MikroKhorosError.persistence(
              "inventory Using cleanup source parent lineage changed"
            )
          }
        }
      case .removed:
        // A projection-only cleanup does not change scope or provenance. The
        // exact current fork relation is sufficient; no move audit should be
        // required for this API.
        guard source.forkProvenance?.parentInventoryObjectID == historicalParentID,
          source.forkProvenance?.parentRevision == historicalParentRevision
        else {
          throw MikroKhorosError.persistence(
            "inventory Using cleanup removal changed fork lineage"
          )
        }
      }
    } else {
      guard historicalParentRevision == nil,
        source.forkProvenance == nil
      else {
        throw MikroKhorosError.persistence(
          "inventory Using cleanup source parent lineage changed"
        )
      }
      if context.disposition == .deletedFork {
        throw MikroKhorosError.persistence(
          "inventory Using cleanup fork is missing its General parent lineage"
        )
      }
      if context.disposition == .moved {
        guard
          hasMatchingScopeMoveAudit(
            in: source,
            sourceRevision: context.moveSourceRevision!,
            context: context,
            parentInventoryObjectID: nil,
            parentRevision: nil
          )
        else {
          throw MikroKhorosError.persistence(
            "inventory Using cleanup source has no matching scope-move audit"
          )
        }
      }
    }
  }

  private func hasMatchingScopeMoveAudit(
    in object: InventoryObjectRecord,
    sourceRevision: Int,
    context: WorldInventoryUsingCleanupContext,
    parentInventoryObjectID: String?,
    parentRevision: Int?
  ) -> Bool {
    object.scopeMoveHistory.contains { audit in
      audit.from == context.moveFromScope
        && audit.to == context.moveToScope
        && audit.sourceRevision == sourceRevision
        && audit.packageID == object.packageID
        && audit.packageVersion == object.packageVersion
        && audit.packageHash == object.packageHash
        && audit.forkParentInventoryObjectID == parentInventoryObjectID
        && audit.forkParentRevision == parentRevision
    }
  }

  private static func matchesHistoricalSource(
    current: WorldInventoryUsingCleanupSourceIdentity,
    historical: WorldInventoryUsingCleanupSourceIdentity,
    source: InventoryObjectRecord,
    context: WorldInventoryUsingCleanupContext
  ) -> Bool {
    guard current.packageID == historical.packageID,
      current.packageVersion == historical.packageVersion,
      current.packageHash == historical.packageHash,
      current.inventoryRevision >= historical.inventoryRevision,
      historical.worldID == context.sourceBeforeScope.worldID,
      historical.sourceDeleted
        == (context.disposition == .removed ? context.sourceAfterDeleted : false)
    else { return false }
    // The source may have undergone later scope moves or been tombstoned
    // after this world event was written.  Those later transitions are
    // validated against the durable ordered audit chain in
    // `validateHistoricalCleanupDisposition`; do not mistake the final
    // binding/deleted flag for the state at this event's boundary.
    _ = source
    return true
  }

  private static func defaultCleanupContext(
    for source: InventoryObjectRecord,
    worldID: String
  ) -> WorldInventoryUsingCleanupContext {
    let scope =
      source.worldBinding.map { InventoryObjectScope.world($0.worldID) }
      ?? .world(worldID)
    return WorldInventoryUsingCleanupContext(
      moveFromScope: scope,
      moveToScope: scope,
      sourceBeforeScope: scope,
      sourceAfterScope: scope,
      sourceAfterDeleted: false,
      disposition: .removed
    )
  }

  private func validateCleanupContext(
    _ context: WorldInventoryUsingCleanupContext
  ) throws {
    let worldID = harness.world.hash
    guard context.moveFromScope.worldID.map(InventoryIdentity.isValid) ?? true,
      context.moveToScope.worldID.map(InventoryIdentity.isValid) ?? true,
      context.sourceAfterScope.worldID.map(InventoryIdentity.isValid) ?? true
    else {
      throw MikroKhorosError.persistence(
        "inventory Using cleanup context contains an invalid world identity"
      )
    }
    let worldBoundSourceContext = context.sourceBeforeScope == .world(worldID)
    let directGeneralSourceContext =
      context.sourceBeforeScope.isGeneral
      && context.moveFromScope.isGeneral
      && context.moveToScope.isGeneral
      && context.sourceAfterScope.isGeneral
    let directGeneralMoveContext =
      context.sourceBeforeScope.isGeneral
      && context.moveFromScope.isGeneral
      && !context.moveToScope.isGeneral
      && context.sourceAfterScope == context.moveToScope
      && !context.sourceAfterDeleted
    guard worldBoundSourceContext || directGeneralSourceContext || directGeneralMoveContext else {
      throw MikroKhorosError.persistence(
        "inventory Using cleanup context is not bound to this world"
      )
    }
    switch context.disposition {
    case .moved:
      let validWorldBoundMove =
        worldBoundSourceContext
        && context.moveFromScope == .world(worldID)
      let validDirectGeneralMove = directGeneralMoveContext
      guard validWorldBoundMove || validDirectGeneralMove,
        context.moveToScope == context.sourceAfterScope,
        !context.sourceAfterDeleted,
        context.moveToScope != context.moveFromScope,
        context.moveSourceRevision.map({ $0 > 0 }) == true
      else {
        throw MikroKhorosError.persistence(
          "inventory Using cleanup move context is inconsistent"
        )
      }
    case .deletedFork:
      guard context.moveFromScope == .general,
        context.moveToScope.worldID != nil,
        context.sourceAfterScope == .world(worldID),
        context.sourceAfterDeleted,
        context.moveSourceRevision.map({ $0 > 0 }) == true
      else {
        throw MikroKhorosError.persistence(
          "inventory Using cleanup fork context is inconsistent"
        )
      }
    case .removed:
      guard context.moveSourceRevision == nil,
        worldBoundSourceContext
          ? context.moveFromScope == .world(worldID)
            && context.moveToScope == .world(worldID)
            && context.sourceAfterScope == .world(worldID)
          : directGeneralSourceContext && !context.sourceAfterDeleted
      else {
        throw MikroKhorosError.persistence(
          "inventory Using cleanup removal context is inconsistent"
        )
      }
    }
  }

  private func validateInventoryUsingCleanupRecord(
    _ record: WorldInventoryUsingCleanupRecord,
    allowDeletedSource: Bool
  ) throws -> WorldInventoryUsingCleanupPreview {
    guard InventoryIdentity.isValid(record.worldID),
      record.worldID == harness.world.hash,
      InventoryIdentity.isValid(record.cleanupID),
      InventoryIdentity.isValid(record.inventoryObjectID),
      Self.isCanonicalCleanupIDs(record.rootObjectIDs),
      Self.isCanonicalCleanupIDs(record.concreteObjectIDs),
      Self.isCanonicalCleanupIDs(record.listenerObjectIDs),
      Self.isCanonicalCleanupIDs(record.restockRuleIDs),
      Self.isCanonicalCleanupIDs(record.restockNotificationIDs),
      Self.isCanonicalCleanupIDs(record.reportIDs),
      Set(record.rootObjectIDs).isSubset(of: Set(record.concreteObjectIDs)),
      Set(record.listenerObjectIDs).isSubset(of: Set(record.concreteObjectIDs))
    else {
      throw MikroKhorosError.persistence(
        "inventory Using cleanup event contains invalid or non-canonical identities"
      )
    }
    if record.isLegacyEncoding {
      guard record.sourceIdentity == nil, record.moveContext == nil else {
        throw MikroKhorosError.persistence(
          "legacy Inventory Using cleanup event contains new identity fields"
        )
      }
      let current = try makeInventoryUsingCleanupPreview(
        inventoryID: record.inventoryObjectID,
        allowDeletedSource: true,
        validateLifecycleBlockers: true
      )
      guard current.record.hasSameProjection(as: record) else {
        throw MikroKhorosError.persistence(
          "legacy Inventory Using cleanup event does not match the world graph"
        )
      }
      return current
    }
    guard let historicalSourceIdentity = record.sourceIdentity,
      let moveContext = record.moveContext
    else {
      throw MikroKhorosError.persistence(
        "inventory Using cleanup event is missing its historical move identity"
      )
    }
    guard historicalSourceIdentity.inventoryRevision > 0,
      (historicalSourceIdentity.forkParentInventoryObjectID == nil)
        == (historicalSourceIdentity.forkParentRevision == nil),
      historicalSourceIdentity.forkParentRevision.map({ $0 > 0 }) ?? true
    else {
      throw MikroKhorosError.persistence(
        "inventory Using cleanup event contains invalid source lineage"
      )
    }
    let current = try makeInventoryUsingCleanupPreview(
      inventoryID: record.inventoryObjectID,
      allowDeletedSource: allowDeletedSource,
      validateLifecycleBlockers: true,
      historicalSourceIdentity: historicalSourceIdentity,
      moveContext: moveContext
    )
    guard current.record.hasSameProjection(as: record) else {
      throw MikroKhorosError.persistence(
        "inventory Using cleanup event does not match the world graph"
      )
    }
    return current
  }

  private static func isCanonicalCleanupIDs(_ ids: [String]) -> Bool {
    Set(ids).count == ids.count
      && ids == ids.sorted()
      && ids.allSatisfy(InventoryIdentity.isValid)
  }

  private func applyInventoryUsingCleanup(
    _ record: WorldInventoryUsingCleanupRecord,
    appendEvent: Bool
  ) throws {
    guard InventoryIdentity.isValid(record.cleanupID) else {
      throw MikroKhorosError.persistence(
        "inventory Using cleanup contains an invalid event identity"
      )
    }
    guard
      record.isLegacyEncoding
        || !appliedInventoryUsingCleanupIDs.contains(record.cleanupID)
    else {
      throw MikroKhorosError.persistence(
        "inventory Using cleanup contains a duplicate event identity"
      )
    }
    let concrete = Set(record.concreteObjectIDs)
    let ruleStockIDs = Set(
      record.restockRuleIDs.flatMap { restockRules[$0]?.createdObjectIDs ?? [] }
    )
    removeMerchantPrices(for: concrete.union(ruleStockIDs))
    let roots = record.rootObjectIDs.compactMap { harness.findObject($0) }
    guard roots.count == record.rootObjectIDs.count else {
      throw MikroKhorosError.persistence(
        "inventory Using cleanup references a missing root object"
      )
    }
    for root in roots {
      try harness.removeObject(root)
    }
    listeners.subtract(record.listenerObjectIDs)
    let rootIDs = Set(record.rootObjectIDs)
    for index in document.templateApplications.indices {
      document.templateApplications[index].markInactive(rootObjectIDs: rootIDs)
    }
    for ruleID in record.restockRuleIDs {
      guard restockRules.removeValue(forKey: ruleID) != nil else {
        throw MikroKhorosError.persistence(
          "inventory Using cleanup references an unknown restock rule"
        )
      }
      deferredRestockRuleBindingChecks.remove(ruleID)
    }
    let notificationIDs = Set(record.restockNotificationIDs)
    restockNotifications.removeAll { notificationIDs.contains($0.id) }
    let reportIDs = Set(record.reportIDs)
    reports.removeAll { reportIDs.contains($0.id) }
    let ruleIDs = Set(record.restockRuleIDs)
    pendingRestockNotifications.removeAll {
      $0.inventoryObjectID == record.inventoryObjectID
        || ruleIDs.contains($0.restockRuleID)
    }
    if appendEvent {
      guard !record.isLegacyEncoding,
        record.sourceIdentity != nil,
        record.moveContext != nil
      else {
        throw MikroKhorosError.persistence(
          "new Inventory Using cleanup events require explicit move identity"
        )
      }
      document.residentEvents.append(.inventoryUsingDataRemoved(record: record))
    }
    if !record.isLegacyEncoding {
      appliedInventoryUsingCleanupIDs.insert(record.cleanupID)
    }
    retainActiveInventoryReferences()
  }

  public func setListener(_ enabled: Bool, objectQuery: String) throws {
    let object = try harness.resolveObject(objectQuery)
    guard object.lineage != nil else {
      throw MikroKhorosError.runtime(
        "inventory.listener_requires_copy",
        "listeners can be enabled only for Inventory-backed world objects"
      )
    }
    if enabled { listeners.insert(object.hash) } else { listeners.remove(object.hash) }
    document.residentEvents.append(.listenerChanged(objectID: object.hash, enabled: enabled))
  }

  public func resolveReport(_ query: String) throws -> ObjectReport {
    try HumanSelectorResolver.resolve(
      query,
      among: reports,
      id: \.id,
      kind: "object report",
      listCommand: "khoros inventory reports list"
    ).value
  }

  @discardableResult
  public func createRestockRule(
    inventoryID: String,
    merchantQuery: String,
    price: Decimal,
    at coordinate: Coordinate = .origin,
    autoAdapt: Bool = true,
    targetStock: Int = 1,
    totalCap: Int = Int.max,
    persistInventorySource: Bool = true
  ) throws -> RestockRule {
    try validateRestockPrice(price)
    try validateRestockQuantities(
      targetStock: targetStock,
      totalCap: totalCap,
      totalCreated: 0
    )
    guard let merchant = try harness.resolveObject(merchantQuery) as? MerchantObject else {
      throw MikroKhorosError.runtime(
        "inventory.restock_merchant_invalid",
        "the selected object is not a merchant"
      )
    }
    let shop = try validateRestockMerchant(merchant)
    let sourceResolution = try resolveRestockSourceID(
      inventoryID,
      persistFork: persistInventorySource
    )
    let resolvedInventoryID = sourceResolution.id
    var rule = RestockRule(
      inventoryObjectID: resolvedInventoryID,
      merchantID: merchant.hash,
      price: price,
      requestedCoordinate: coordinate,
      autoAdapt: autoAdapt,
      targetStock: targetStock,
      totalCap: totalCap
    )
    do {
      let prepared = try prepareRestockBatch(
        rule,
        merchant: merchant,
        count: targetStock,
        shop: shop
      )
      try commitRestockBatch(prepared, rule: &rule, merchant: merchant, shop: shop)
    } catch {
      if let forkID = sourceResolution.createdForkID, let inventory {
        do {
          _ = try inventory.discardUncommittedFork(
            id: forkID,
            worldID: harness.world.hash,
            persist: persistInventorySource
          )
        } catch {
          throw MikroKhorosError.persistence(
            "the failed merchant Using operation left an Inventory fork that could not be rolled back"
          )
        }
      }
      throw error
    }
    let exhaustionNotification = updateExhaustionState(
      for: &rule,
      saleableCount: saleableStockCount(for: rule, merchant: merchant, shop: shop),
      merchant: merchant
    )
    restockRules[rule.id] = rule
    document.residentEvents.append(.restockRuleCreated(rule: rule))
    persistRestockNotification(exhaustionNotification)
    retainActiveInventoryReferences()
    return rule
  }

  public func resolveRestockRule(_ query: String) throws -> RestockRule {
    try HumanSelectorResolver.resolve(
      query,
      among: Array(restockRules.values),
      id: \.id,
      kind: "restock rule",
      listCommand: "khoros inventory restock list"
    ).value
  }

  @discardableResult
  public func runRestockRule(_ query: String, count: Int? = nil) throws -> RestockRule {
    if let count, count <= 0 {
      throw MikroKhorosError.runtime(
        "inventory.restock_count_invalid",
        "restock count must be a positive integer"
      )
    }
    var rule = try resolveRestockRule(query)
    guard rule.enabled else {
      throw MikroKhorosError.runtime(
        "inventory.restock_rule_disabled",
        "the restock rule is disabled"
      )
    }
    guard let merchant = harness.findObject(rule.merchantID) as? MerchantObject else {
      throw MikroKhorosError.runtime(
        "inventory.restock_merchant_missing",
        "the restock rule's merchant is unavailable"
      )
    }
    let shop = try validateRestockMerchant(merchant)
    let saleable = saleableStockCount(for: rule, merchant: merchant, shop: shop)
    let deficit = max(0, rule.targetStock - saleable)
    // `count` is only a cap on this run's repair work.  The target remains
    // the upper bound: a manual run must never manufacture stock above the
    // configured saleable level.
    let desired = min(count ?? deficit, deficit)
    guard desired >= 0 else {
      throw MikroKhorosError.runtime(
        "inventory.restock_count_invalid",
        "restock count must be a non-negative integer"
      )
    }
    let allowed = min(desired, max(0, rule.totalCap - rule.totalCreated))
    let prepared = try prepareRestockBatch(rule, merchant: merchant, count: allowed, shop: shop)
    try commitRestockBatch(prepared, rule: &rule, merchant: merchant, shop: shop)
    let exhaustionNotification = updateExhaustionState(
      for: &rule,
      saleableCount: saleable + prepared.count,
      merchant: merchant
    )
    restockRules[rule.id] = rule
    document.residentEvents.append(.restockRuleUpdated(rule: rule))
    persistRestockNotification(exhaustionNotification)
    retainActiveInventoryReferences()
    return rule
  }

  @discardableResult
  public func updateRestockRule(
    _ query: String,
    price: Decimal? = nil,
    enabled: Bool? = nil,
    targetStock: Int? = nil,
    totalCap: Int? = nil
  ) throws -> RestockRule {
    var rule = try resolveRestockRule(query)
    if let price {
      try validateRestockPrice(price)
      rule.price = price
    }
    if let enabled { rule.enabled = enabled }
    if let targetStock { rule.targetStock = targetStock }
    if let totalCap { rule.totalCap = totalCap }
    try validateRestockQuantities(
      targetStock: rule.targetStock,
      totalCap: rule.totalCap,
      totalCreated: rule.totalCreated
    )
    guard let merchant = harness.findObject(rule.merchantID) as? MerchantObject else {
      throw MikroKhorosError.runtime(
        "inventory.restock_merchant_missing",
        "the restock rule's merchant is unavailable"
      )
    }
    let shop = try validateRestockMerchant(merchant)
    let saleable = saleableStockCount(for: rule, merchant: merchant, shop: shop)
    let desired = max(0, rule.targetStock - saleable)
    let allowed = min(desired, max(0, rule.totalCap - rule.totalCreated))
    var pendingRestockNotification: RestockNotification?
    if rule.enabled, allowed > 0 {
      let prepared = try prepareRestockBatch(rule, merchant: merchant, count: allowed, shop: shop)
      try commitRestockBatch(prepared, rule: &rule, merchant: merchant, shop: shop)
      // A refill which reaches the target closes a prior cap-exhaustion
      // episode. If the cap is still exhausted and the deficit remains, the
      // state is retained and the next persisted update can notify once.
      let exhaustionNotification = updateExhaustionState(
        for: &rule,
        saleableCount: saleable + prepared.count,
        merchant: merchant
      )
      pendingRestockNotification = exhaustionNotification
    } else if rule.enabled {
      let exhaustionNotification = updateExhaustionState(
        for: &rule,
        saleableCount: saleable,
        merchant: merchant
      )
      pendingRestockNotification = exhaustionNotification
    } else {
      rule.exhaustionNotified = false
    }
    restockRules[rule.id] = rule
    document.residentEvents.append(.restockRuleUpdated(rule: rule))
    persistRestockNotification(pendingRestockNotification)
    retainActiveInventoryReferences()
    return rule
  }

  public func deleteRestockRule(_ query: String) throws {
    let rule = try resolveRestockRule(query)
    restockRules.removeValue(forKey: rule.id)
    document.residentEvents.append(.restockRuleDeleted(ruleID: rule.id))
  }

  private func validateRestockPrice(_ price: Decimal) throws {
    do {
      _ = try MerchantObject.creditAmount(for: price)
    } catch {
      throw MikroKhorosError.runtime(
        "inventory.restock_price_invalid",
        "price must be a positive credit value with at most two decimal places"
      )
    }
  }

  /// Restock Using is authorized only for the Merchant child anchored inside
  /// the selected world Marketplace.  A caller cannot inject another native
  /// MerchantObject (or point one at an arbitrary shop) and thereby gain a
  /// durable supply rule.  The package/world-template lineage, graph parent,
  /// local origin, and system locks are all checked together.
  private func validateRestockMerchant(_ merchant: MerchantObject) throws -> MikroObject {
    let expectedShopLock = ObjectLock(
      authority: .system,
      owner: merchant.shopHash,
      reason: "template_anchor"
    )
    let expectedMerchantLock = ObjectLock(
      authority: .system,
      owner: merchant.hash,
      reason: "merchant_anchor"
    )
    guard harness.findObject(merchant.hash) === merchant,
      merchant.origin == .package,
      let merchantLineage = merchant.lineage,
      merchantLineage.packageID == FirstPartyPackageID.marketplace,
      merchantLineage.definitionID == FirstPartyPackageID.marketplace,
      merchantLineage.definitionNodeKey == "merchant",
      let shop = harness.findObject(merchant.shopHash),
      shop.typeName == "shop.object",
      shop.origin == .package,
      shop.lineage == lineageForDefinitionNode(merchantLineage, nodeKey: "root"),
      shop.lineage?.packageID == FirstPartyPackageID.marketplace,
      shop.lineage?.worldTemplate?.templateID == "default-khoros",
      shop.lineage?.worldTemplate?.componentKey == DefaultKhorosComponent.marketplace.rawValue,
      let space = shop.container,
      shop.parentSpace === harness.world.container,
      merchant.parentSpace === space,
      merchant.coordinate == .origin,
      merchant.shopHash == shop.hash,
      shop.lockInfo == expectedShopLock,
      merchant.lockInfo == expectedMerchantLock,
      optionalDefaultKhorosFacility(.marketplace) === shop
    else {
      throw MikroKhorosError.runtime(
        "inventory.restock_merchant_invalid",
        "the restock rule must target the exact Merchant anchored in this world's Marketplace"
      )
    }
    return shop
  }

  private func validateRestockQuantities(
    targetStock: Int,
    totalCap: Int,
    totalCreated: Int
  ) throws {
    guard targetStock >= 0 else {
      throw MikroKhorosError.runtime(
        "inventory.restock_target_invalid",
        "target stock must be a non-negative integer"
      )
    }
    guard totalCap >= 0 else {
      throw MikroKhorosError.runtime(
        "inventory.restock_cap_invalid",
        "total cap must be a non-negative integer"
      )
    }
    guard totalCap >= targetStock else {
      throw MikroKhorosError.runtime(
        "inventory.restock_cap_below_target",
        "total cap cannot be lower than target stock"
      )
    }
    guard totalCreated >= 0, totalCreated <= totalCap else {
      throw MikroKhorosError.runtime(
        "inventory.restock_cap_below_created",
        "total cap cannot be lower than the number of objects already created"
      )
    }
  }

  /// A General Inventory object is not a world Using source. Selecting it for
  /// merchant stock implicitly creates the world-bound fork that the durable
  /// rule records. A source already bound to another world is never accepted.
  private func resolveRestockSourceID(
    _ query: String,
    persistFork: Bool = true
  ) throws
    -> (id: String, createdForkID: String?)
  {
    guard let inventory else {
      throw MikroKhorosError.runtime(
        "inventory.store_unavailable",
        "this world runtime has no Inventory store"
      )
    }
    let source = try inventory.resolve(query)
    guard !FirstPartyPackageID.isFixedAgentAttachment(source.packageID) else {
      throw MikroKhorosError.runtime(
        "object.fixed_agent_attachment",
        "the Backpack source can only be materialized by agent provisioning",
        suggestions: ["add or provision an agent instead of stocking Backpack"]
      )
    }
    if let binding = source.worldBinding {
      guard source.isFork else {
        throw MikroKhorosError.runtime(
          "inventory.restock_source_invalid",
          "a world-bound direct Inventory object cannot be used as merchant stock",
          suggestions: ["select its General source so the world can use a fork"]
        )
      }
      guard !source.deleted, binding.worldID == harness.world.hash else {
        throw MikroKhorosError.runtime(
          source.deleted ? "inventory.object_deleted" : "inventory.world_binding_mismatch",
          source.deleted
            ? "a deleted Inventory fork cannot be used as merchant stock"
            : "this Inventory source is bound to a different world",
          details: [
            "bound_world": binding.worldID,
            "active_world": harness.world.hash,
          ],
          suggestions: ["select a General object to fork it into this world"]
        )
      }
      return (source.id, nil)
    }
    guard source.forkProvenance == nil else {
      throw MikroKhorosError.persistence(
        "an Inventory fork has no world binding"
      )
    }
    guard !source.deleted else {
      throw MikroKhorosError.runtime(
        "inventory.object_deleted",
        "a deleted General Inventory source cannot be used as merchant stock"
      )
    }
    // A source selected from General may already have been installed into
    // this world by another operation. Reuse the one active world fork so a
    // retry or a stock-rule setup cannot silently create a second installation.
    let existingForks = try inventory.forks(
      of: source.id,
      in: harness.world.hash,
      includeDeleted: true
    )
    let activeForks = existingForks.filter { !$0.deleted }
    guard activeForks.count <= 1 else {
      throw MikroKhorosError.runtime(
        "inventory.duplicate_world_fork",
        "this General object has more than one active fork in the selected world",
        details: ["object": source.id, "world": harness.world.hash],
        suggestions: ["remove the duplicate installation before configuring stock"]
      )
    }
    if let existing = activeForks.first {
      return (existing.id, nil)
    }
    let staleDeletedProjection = existingForks.contains { fork in
      restockRules.values.contains(where: { $0.inventoryObjectID == fork.id })
        || !worldUsingObjects(inventoryID: fork.id).isEmpty
        || copies(inventoryID: fork.id).contains(where: { $0.lineage?.restockRuleID != nil })
    }
    guard !staleDeletedProjection else {
      throw MikroKhorosError.runtime(
        "inventory.duplicate_world_fork",
        "a deleted world fork still has a durable world projection",
        details: ["object": source.id, "world": harness.world.hash],
        suggestions: ["repair the world projection before installing this source again"]
      )
    }
    let fork = try inventory.fork(
      id: source.id,
      worldID: harness.world.hash,
      persist: persistFork
    )
    return (fork.id, fork.id)
  }

  /// Resolves an ordinary world installation to a single active source in
  /// this world. General sources are forked lazily; an existing exact fork is
  /// reused, while multiple active forks or stale deleted projections are
  /// rejected rather than guessed. New forks remain in memory by default so
  /// the caller can persist Inventory and the world atomically in one product
  /// transaction; callers that own a narrower persistence boundary may opt in.
  private func resolveOrdinaryWorldSourceID(
    _ query: String,
    persistFork: Bool = false
  ) throws -> (id: String, createdForkID: String?) {
    guard let inventory else {
      throw MikroKhorosError.runtime(
        "inventory.store_unavailable",
        "this world runtime has no Inventory store"
      )
    }
    let source = try inventory.resolve(query)
    let worldID = harness.world.hash
    guard !FirstPartyPackageID.isFixedAgentAttachment(source.packageID) else {
      throw MikroKhorosError.runtime(
        "object.fixed_agent_attachment",
        "the Backpack source can only be materialized by agent provisioning",
        suggestions: ["add or provision an agent instead of installing Backpack in a World"]
      )
    }
    if let binding = source.worldBinding {
      guard binding.worldID == worldID else {
        throw MikroKhorosError.runtime(
          "inventory.world_binding_mismatch",
          "this Inventory source is bound to a different world",
          details: ["bound_world": binding.worldID, "active_world": worldID],
          suggestions: ["select the bound world or fork a source for this world"]
        )
      }
      guard !source.deleted else {
        throw MikroKhorosError.runtime(
          "inventory.object_deleted",
          "a deleted Inventory source cannot be installed"
        )
      }
      return (source.id, nil)
    }
    guard source.forkProvenance == nil, !source.deleted else {
      throw MikroKhorosError.runtime(
        "inventory.install_source_invalid",
        "the selected Inventory source is not an active General object",
        suggestions: ["select a General source or a source already bound to this world"]
      )
    }

    let forks = try inventory.forks(of: source.id, in: worldID, includeDeleted: true)
    let activeForks = forks.filter { !$0.deleted }
    guard activeForks.count <= 1 else {
      throw MikroKhorosError.runtime(
        "inventory.duplicate_world_fork",
        "this General object has more than one active fork in the selected world",
        details: ["object": source.id, "world": worldID],
        suggestions: ["select the intended duplicated Inventory source explicitly"]
      )
    }
    if let activeFork = activeForks.first {
      guard activeFork.worldBinding?.worldID == worldID else {
        throw MikroKhorosError.persistence(
          "an Inventory fork has an invalid world binding"
        )
      }
      return (activeFork.id, nil)
    }
    let staleDeletedProjection = forks.contains { fork in
      !worldUsingObjects(inventoryID: fork.id).isEmpty
        || copies(inventoryID: fork.id).contains { $0.lineage?.restockRuleID != nil }
        || restockRules.values.contains { $0.inventoryObjectID == fork.id }
    }
    guard !staleDeletedProjection else {
      throw MikroKhorosError.runtime(
        "inventory.duplicate_world_fork",
        "a deleted world fork still has a durable world projection",
        details: ["object": source.id, "world": worldID],
        suggestions: ["repair the stale world projection before installing this source again"]
      )
    }
    let fork = try inventory.fork(
      id: source.id,
      worldID: worldID,
      persist: persistFork
    )
    return (fork.id, fork.id)
  }

  private func saleableStockCount(
    for rule: RestockRule,
    merchant: MerchantObject,
    shop: MikroObject
  ) -> Int {
    guard let space = shop.container else { return 0 }
    let stockIDs = Set(rule.createdObjectIDs)
    return space.items.reduce(into: 0) { count, entry in
      let object = entry.object
      guard stockIDs.contains(object.hash),
        object.lineage?.restockRuleID == rule.id,
        object.lineage?.inventoryObjectID == rule.inventoryObjectID,
        MerchantObject.isSaleableItem(object, in: shop, merchantID: merchant.hash),
        merchant.prices[object.hash] != nil
      else { return }
      count += 1
    }
  }

  private func prepareRestockBatch(
    _ rule: RestockRule,
    merchant: MerchantObject,
    count: Int,
    shop: MikroObject
  ) throws -> [(record: ObjectDeploymentRecord, object: MikroObject, space: Space)] {
    guard count >= 0 else {
      throw MikroKhorosError.runtime(
        "inventory.restock_count_invalid",
        "restock count must be a non-negative integer"
      )
    }
    guard count <= rule.totalCap - rule.totalCreated else {
      throw MikroKhorosError.runtime(
        "inventory.restock_cap_exhausted",
        "the merchant's total stock cap has been exhausted"
      )
    }
    guard count <= Self.maximumRestockBatchCount else {
      throw MikroKhorosError.runtime(
        "inventory.restock_batch_too_large",
        "one restock operation exceeds the supported batch size",
        details: ["maximum": String(Self.maximumRestockBatchCount)]
      )
    }
    guard count > 0 else { return [] }
    guard shop.container != nil else {
      throw MikroKhorosError.persistence("the merchant shop has no container capability")
    }
    var reserved: Set<Coordinate> = []
    var prepared: [(record: ObjectDeploymentRecord, object: MikroObject, space: Space)] = []
    for _ in 0..<count {
      let stock = try prepareDeployment(
        rule.inventoryObjectID,
        destinationQuery: shop.hash,
        requestedCoordinate: rule.requestedCoordinate,
        autoAdapt: rule.autoAdapt,
        restockRuleID: rule.id,
        pickupLock: MerchantObject.shopInventoryLock(for: merchant.hash),
        reservedCoordinates: reserved
      )
      reserved.insert(stock.record.actualCoordinate)
      prepared.append(stock)
    }
    return prepared
  }

  private func commitRestockBatch(
    _ prepared: [(record: ObjectDeploymentRecord, object: MikroObject, space: Space)],
    rule: inout RestockRule,
    merchant: MerchantObject,
    shop: MikroObject
  ) throws {
    guard prepared.count <= rule.totalCap - rule.totalCreated else {
      throw MikroKhorosError.runtime(
        "inventory.restock_cap_exhausted",
        "the merchant's total stock cap has been exhausted"
      )
    }
    guard let space = shop.container,
      prepared.allSatisfy({ $0.space === space })
    else {
      throw MikroKhorosError.persistence(
        "restock deployment targets a different merchant shop"
      )
    }
    let startingEventCount = document.residentEvents.count
    let startingCreatedObjects = rule.createdObjects
    var placed: [MikroObject] = []
    do {
      for stock in prepared {
        try harness.place(stock.object, at: stock.record.actualCoordinate, in: space)
        placed.append(stock.object)
        try merchant.addPrice(rule.price, for: stock.record.snapshot.objectID)
        document.residentEvents.append(.objectDeployed(record: stock.record))
        rule.createdObjects.append(
          RestockStockRecord(objectID: stock.record.snapshot.objectID, price: rule.price)
        )
      }
    } catch {
      let operationError = error
      var rollbackFailures: [String] = []
      for object in placed.reversed() {
        merchant.removePrice(for: object.hash)
        do {
          try harness.removeObject(object)
        } catch {
          // A failed rollback is materially different from an ordinary
          // operation error: the concrete object may remain saleable while
          // its deployment event/history is about to be removed. Surface the
          // recovery condition so the host can keep the product transaction
          // open and restore it atomically.
          rollbackFailures.append("\(object.hash): \(error)")
        }
      }
      rule.createdObjects = startingCreatedObjects
      if document.residentEvents.count > startingEventCount {
        document.residentEvents.removeLast(document.residentEvents.count - startingEventCount)
      }
      guard rollbackFailures.isEmpty else {
        throw MikroKhorosError.runtime(
          "inventory.restock_rollback_failed",
          "the restock failed and its rollback is incomplete",
          details: ["failures": rollbackFailures.joined(separator: "; ")],
          suggestions: [
            "stop using the affected world until its persisted transaction is recovered"
          ]
        )
      }
      throw operationError
    }
  }

  private func updateExhaustionState(
    for rule: inout RestockRule,
    saleableCount: Int,
    merchant: MerchantObject
  ) -> RestockNotification? {
    let wasExhausted = rule.exhaustionNotified
    let exhausted = saleableCount < rule.targetStock && rule.totalCreated >= rule.totalCap
    if saleableCount >= rule.targetStock || !exhausted {
      rule.exhaustionNotified = false
      return nil
    }
    rule.exhaustionNotified = true
    guard !wasExhausted else { return nil }
    return makeRestockNotification(
      id: harness.nextRuntimeIdentity(),
      timestamp: harness.runtimeDate(),
      rule: rule,
      merchant: merchant,
      saleableCount: saleableCount
    )
  }

  private func makeRestockNotification(
    id: String,
    timestamp: Date,
    rule: RestockRule,
    merchant: MerchantObject,
    saleableCount: Int
  ) -> RestockNotification {
    let title = "Merchant stock cap reached"
    let body =
      "\(merchant.name) cannot refill to \(rule.targetStock) saleable items because its lifetime cap of \(rule.totalCap) has been reached."
    return RestockNotification(
      id: id,
      timestamp: timestamp,
      worldID: harness.world.hash,
      restockRuleID: rule.id,
      inventoryObjectID: rule.inventoryObjectID,
      merchantID: merchant.hash,
      targetStock: rule.targetStock,
      totalCap: rule.totalCap,
      totalCreated: rule.totalCreated,
      saleableStock: saleableCount,
      title: title,
      body: body,
      payload: .object([
        "kind": .string("merchant-restock-exhausted"),
        "target_stock": exactIntegerJSON(rule.targetStock),
        "total_cap": exactIntegerJSON(rule.totalCap),
        "total_created": exactIntegerJSON(rule.totalCreated),
        "saleable_stock": exactIntegerJSON(saleableCount),
      ])
    )
  }

  /// JSONValue's numeric case is a Double, so values beyond 2^53 cannot be
  /// represented without changing the integer. Keep ordinary values pleasant
  /// for clients while using a decimal string for every unsafe integer.
  private func exactIntegerJSON(_ value: Int) -> JSONValue {
    let number = Double(value)
    return Int(exactly: number) == value ? .number(number) : .string(String(value))
  }

  private func persistRestockNotification(_ notification: RestockNotification?) {
    guard let notification else { return }
    if harness.isAgentActionOperationActive {
      pendingRestockNotifications.append(notification)
      return
    }
    appendRestockNotification(notification)
  }

  private func flushPendingRestockNotifications() {
    guard !pendingRestockNotifications.isEmpty else { return }
    let pending = pendingRestockNotifications
    pendingRestockNotifications.removeAll(keepingCapacity: true)
    for notification in pending {
      appendRestockNotification(notification)
    }
  }

  private func appendRestockNotification(_ notification: RestockNotification) {
    // A generated notification ID is a durable event identity.  Do not add a
    // second projection if a host retries the append before the surrounding
    // transaction has been persisted; replay performs the stricter throwing
    // duplicate check below.
    guard replayedRestockNotificationIDs.insert(notification.id).inserted else { return }
    restockNotifications.append(notification)
    if restockNotifications.count > configuration.runtime.maximumRetainedReports {
      restockNotifications.removeFirst(
        restockNotifications.count - configuration.runtime.maximumRetainedReports
      )
    }
    document.residentEvents.append(
      .restockNotificationDelivered(notification: notification)
    )
  }

  /// A non-consuming provider input for a lock-confined world snapshot.
  package func pendingInvocation(for agent: Agent) throws -> AICompletionInvocation? {
    let session = try session(for: agent)
    guard !agent.pendingBroadcasts.isEmpty else { return nil }
    try prepareProviderWorkingDirectory(for: agent, session: session)
    return try session.pendingInvocation()
  }

  public func handlePendingRequest(
    for agent: Agent,
    using client: (any AICompleting)? = nil
  ) async throws -> AgentTurn? {
    let session = try session(for: agent)
    try prepareProviderWorkingDirectory(for: agent, session: session)
    let resolvedClient: any AICompleting =
      client ?? AICompletionClient(limits: configuration.runtime)
    let previousChain = creditService.chain
    // Capture the exact source events presented to this request. The session
    // removes a source event only after accepted model output; this snapshot
    // lets the world journal persist those acknowledgements after the history
    // checkpoint below, without coupling persistence to a bearer-specific
    // pending queue.
    let broadcastsBefore = agent.pendingBroadcasts.compactMap { event -> AgentBroadcastEvent? in
      guard let source = harness.findObject(event.sourceID) as? BroadcastSource,
        source.unreadEvent(eventID: event.id) == event
      else { return nil }
      return event
    }
    entropy.beginRecording()
    let operationID = harness.nextRuntimeIdentity()
    let purchases = capturePurchases(in: session, operationID: operationID)
    defer { session.recordPurchase = nil }
    let turn: AgentTurn?
    do {
      turn = try await session.handlePendingRequest(
        using: resolvedClient,
        operationID: operationID
      )
    } catch {
      _ = entropy.finishRecording()
      document.providerContinuations.removeValue(forKey: agent.hash)
      throw error
    }
    let generated = entropy.finishRecording()
    guard let turn else { return nil }
    let activities = actionActivity(
      operationID: operationID,
      agentID: agent.hash,
      turn: turn
    )
    // Persist the model-history checkpoint before recording the action that
    // drained broadcasts. A replay must never acknowledge a broadcast whose
    // corresponding history has not been durably captured.
    document.histories[agent.hash] = session.history
    document.providerContinuations[agent.hash] = session.providerContinuation
    let actionPairs = turn.results.compactMap { result -> (index: UInt64, command: String)? in
      guard let command = result.command, result.index > 0 else { return nil }
      return (index: UInt64(result.index - 1), command: command)
    }
    let commands = actionPairs.map(\.command)
    let actionIndexes = actionPairs.map(\.index)
    let accepted =
      !turn.results.isEmpty
      && turn.results.allSatisfy {
        $0.status == .success
      }
    let acknowledgements: [WorldUnreadAcknowledgement] =
      accepted
      ? broadcastsBefore.compactMap { event in
        guard let source = harness.findObject(event.sourceID) as? BroadcastSource,
          source.unreadEvent(eventID: event.id) == nil
        else { return nil }
        return WorldUnreadAcknowledgement(
          agentID: agent.hash,
          eventID: event.id,
          sourceID: event.sourceID
        )
      }
      : []
    if !commands.isEmpty || accepted {
      document.residentEvents.append(
        .actions(
          operationID: operationID,
          agentID: agent.hash,
          commands: commands,
          actionIndexes: actionIndexes,
          drainedBroadcasts: accepted,
          generatedIDs: generated.ids,
          generatedDates: generated.dates
        )
      )
    }
    flushPendingRestockNotifications()
    document.credit = creditService.snapshot()
    try appendCreditOperation(
      records: creditRecords(after: creditService.chain, comparedTo: previousChain),
      actor: CreditActor.agent.rawValue,
      operationID: operationID,
      purchases: purchases,
      acknowledgements: acknowledgements,
      activity: activities
    )
    appendActivity(activities)
    return turn
  }

  public func session(for agent: Agent) throws -> AgentSession {
    guard harness.findAgent(agent.hash) === agent, let session = sessions[agent.hash] else {
      throw MikroKhorosError.command("agent does not belong to this world")
    }
    return session
  }

  private static func providerWorkingDirectory(
    profile: AIProfile?,
    productRoot: URL,
    worldID: String,
    agentID: String
  ) -> String {
    if let custom = profile?.workingDirectory {
      return URL(fileURLWithPath: custom, isDirectory: true)
        .resolvingSymlinksInPath().standardizedFileURL.path
    }
    return
      productRoot
      .appendingPathComponent("agent-workspaces", isDirectory: true)
      .appendingPathComponent(worldID, isDirectory: true)
      .appendingPathComponent(agentID, isDirectory: true)
      .standardizedFileURL.path
  }

  /// Creates only mikrokhoros-owned default workspaces. A user-selected path
  /// must already exist and is canonicalized before it becomes session state.
  private func prepareProviderWorkingDirectory(
    for agent: Agent,
    session: AgentSession
  ) throws {
    guard let profile = agent.aiProfile else { return }
    let proposed = Self.providerWorkingDirectory(
      profile: profile,
      productRoot: productRoot,
      worldID: document.worldID,
      agentID: agent.hash
    )
    guard profile.transport == .localCLI else {
      session.configureProvider(profile: profile, workingDirectory: proposed)
      return
    }

    let manager = FileManager.default
    let canonical: String
    if profile.workingDirectory == nil {
      let workspaceRoot = productRoot.appendingPathComponent("agent-workspaces", isDirectory: true)
      let worldRoot = workspaceRoot.appendingPathComponent(document.worldID, isDirectory: true)
      let agentRoot = worldRoot.appendingPathComponent(agent.hash, isDirectory: true)
      do {
        for directory in [workspaceRoot, worldRoot, agentRoot] {
          try manager.createDirectory(at: directory, withIntermediateDirectories: true)
          #if !os(Windows)
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
          #endif
        }
      } catch {
        throw MikroKhorosError.runtime(
          "ai.working_directory_unavailable",
          "the private agent working directory could not be prepared"
        )
      }
      canonical = agentRoot.resolvingSymlinksInPath().standardizedFileURL.path
    } else {
      let candidate = URL(fileURLWithPath: proposed, isDirectory: true)
        .resolvingSymlinksInPath().standardizedFileURL
      var isDirectory: ObjCBool = false
      guard manager.fileExists(atPath: candidate.path, isDirectory: &isDirectory),
        isDirectory.boolValue
      else {
        throw MikroKhorosError.profile(
          "the local AI working directory must be an existing absolute directory"
        )
      }
      canonical = candidate.path
    }
    session.configureProvider(profile: profile, workingDirectory: canonical)
  }

  private func record(for agent: Agent) throws -> WorldAgentRecord {
    guard let record = document.agents.first(where: { $0.id == agent.hash }) else {
      throw MikroKhorosError.command("agent does not belong to this world")
    }
    return record
  }

  private func validatedEquipmentLineage(
    for record: WorldAgentRecord
  ) throws -> AgentEquipmentLineage {
    guard let equipment = record.equipmentLineage else {
      throw MikroKhorosError.persistence(
        "schema-9 world document is missing visible agent equipment lineage"
      )
    }
    try validateAgentEquipmentLineage(
      equipment,
      agentID: record.id,
      genesis: record.genesis,
      worldID: document.worldID
    )
    return equipment
  }

  private func validateWorldText(
    _ value: String,
    label: String,
    allowNewlines: Bool,
    name: Bool = false
  ) throws {
    let maximum =
      name
      ? min(128, configuration.runtime.maximumModelFieldCharacters)
      : configuration.runtime.maximumModelFieldCharacters
    guard !value.isEmpty, value.count <= maximum,
      allowNewlines || !value.contains(where: { $0.isNewline })
    else {
      throw MikroKhorosError.function(
        "\(label) must be non-empty and fit the configured field limit"
      )
    }
  }

  private func worldObjectBaseInterface(_ object: MikroObject) -> JSONValue {
    let source: JSONValue =
      object.lineage.flatMap { lineage in
        inventory?.allInventoryObjects(includeDeleted: true).first {
          $0.id == lineage.inventoryObjectID
        }
      }.map { record in
        inventorySourceSnapshot(record)
      } ?? .null
    return .object([
      "identity": .object([
        "object_id": .string(object.hash),
        "type": .string(object.typeName),
        "name": .string(object.name),
        "instance_revision": .number(Double(object.instanceRevision)),
      ]),
      "location": .object([
        "container_id": object.parentSpace.map { .string($0.owner.hash) } ?? .null,
        "coordinate": object.coordinate.map { .string($0.description) } ?? .null,
        "anchored": .bool(object is AnchoredWorldObject),
      ]),
      "lineage": object.lineage.map { lineage in
        .object([
          "inventory_object_id": .string(lineage.inventoryObjectID),
          "inventory_revision": .number(Double(lineage.inventoryRevision)),
          "deployment_id": .string(lineage.deploymentID),
        ])
      } ?? .null,
      "inventory_source": source,
      "capabilities": .array(
        object.capturedCapabilities.sorted { $0.rawValue < $1.rawValue }
          .map { .string($0.rawValue) }
      ),
      "functions": .array(
        object.inspect().functions.map { function in
          .object([
            "name": .string(function.name),
            "audience": .string(function.audience.rawValue),
          ])
        }
      ),
    ])
  }

  private func inventorySourceSnapshot(_ object: InventoryObjectRecord) -> JSONValue {
    .object([
      "id": .string(object.id),
      "folder_id": .string(object.folderID),
      "folder_path": inventory.map { .string($0.folderPath(for: object.folderID)) } ?? .null,
      "world_binding": object.worldBinding.map { .string($0.worldID) } ?? .null,
      "fork": object.forkProvenance.map { provenance in
        .object([
          "parent_inventory_object_id": .string(provenance.parentInventoryObjectID),
          "parent_revision": .number(Double(provenance.parentRevision)),
          "forked_at": .string(ISO8601DateFormatter().string(from: provenance.forkedAt)),
        ])
      } ?? .null,
    ])
  }

  private func validateWorldManagementInput(
    _ raw: String,
    type: ManagementFieldKind,
    choices: [String],
    maximumCharacters: Int,
    parameter: String
  ) throws {
    guard raw.count <= maximumCharacters else {
      throw MikroKhorosError.runtime(
        "object.management_input_invalid",
        "the world-object action input exceeds the configured field limit",
        details: ["input": parameter, "limit": String(maximumCharacters)]
      )
    }
    let valid: Bool
    switch type {
    case .text: valid = true
    case .url:
      valid =
        URL(string: raw).flatMap(\.scheme).map {
          ["http", "https"].contains($0.lowercased())
        } == true
    case .path: valid = !raw.isEmpty && !raw.contains("\0")
    case .choice: valid = choices.contains(raw)
    case .secret: valid = false
    case .integer: valid = Int(raw) != nil
    case .decimal: valid = Double(raw).map(\.isFinite) == true
    case .boolean: valid = ["true", "false", "1", "0", "yes", "no"].contains(raw.lowercased())
    }
    guard valid else {
      throw MikroKhorosError.runtime(
        "object.management_input_invalid",
        "the management input does not match its declared type",
        details: ["input": parameter, "type": type.rawValue]
      )
    }
  }

  private func announceThroughAthena(_ body: String) throws {
    guard let athena = optionalDefaultKhorosFacility(.athena) else { return }
    let timestamp = Date()
    var deliveries: [AthenaNoticeDelivery] = []
    for agent in harness.activeAgents {
      guard let record = document.agents.first(where: { $0.id == agent.hash }),
        let messenger = harness.findObject(record.genesis.messenger) as? MessengerObject
      else { continue }
      _ = try messenger.ensureThread(
        id: "#athena",
        title: "Athena",
        contact: .object(athena.hash)
      )
      let messageID = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
      _ = try harness.deliverMessage(
        to: messenger,
        body: body,
        id: messageID,
        sender: "Athena",
        threadID: "#athena",
        timestamp: timestamp
      )
      deliveries.append(
        AthenaNoticeDelivery(
          messengerID: messenger.hash,
          messageID: messageID,
          body: body,
          timestamp: timestamp
        )
      )
    }
    if !deliveries.isEmpty {
      document.residentEvents.append(
        .athenaNoticeFrom(athenaID: athena.hash, deliveries: deliveries))
    }
  }

  private func resolveDeploymentDestination(_ query: String) throws -> MikroObject {
    if query == "world" || query == harness.world.hash { return harness.world }
    if let agent = try? harness.resolveAgent(query) { return agent.backpack }
    return try harness.resolveObject(query)
  }

  private func prepareDeployment(
    _ inventoryID: String,
    destinationQuery: String,
    requestedCoordinate: Coordinate,
    autoAdapt: Bool,
    restockRuleID: String?,
    pickupLock: ObjectLock?,
    worldTemplate: WorldTemplateComponentLineage? = nil,
    templatePickupLockReason: String? = nil,
    reservedCoordinates: Set<Coordinate> = [],
    materializationReason: MaterializationReason? = nil
  ) throws -> (record: ObjectDeploymentRecord, object: MikroObject, space: Space) {
    guard let inventory else {
      throw MikroKhorosError.runtime(
        "inventory.store_unavailable",
        "this world runtime has no Inventory store"
      )
    }
    let source = try inventory.resolve(inventoryID)
    guard !FirstPartyPackageID.isFixedAgentAttachment(source.packageID) else {
      throw MikroKhorosError.runtime(
        "object.fixed_agent_attachment",
        "the Backpack source can only be materialized by agent provisioning",
        suggestions: ["add or provision an agent instead of deploying Backpack"]
      )
    }
    if let binding = source.worldBinding {
      guard binding.worldID == harness.world.hash else {
        throw MikroKhorosError.runtime(
          "inventory.world_binding_mismatch",
          "this Inventory source is bound to a different world",
          details: [
            "bound_world": binding.worldID,
            "active_world": harness.world.hash,
          ],
          suggestions: ["select the bound world or fork a source for this world"]
        )
      }
      // Ordinary world Using may be backed by either a world-direct source
      // or a General fork.  Merchant restock rules are narrower: their
      // source must be a reusable fork (or an unbound General source that the
      // host resolves to a fork before reaching this method).
      if restockRuleID != nil {
        guard source.isFork else {
          throw MikroKhorosError.runtime(
            "inventory.world_source_invalid",
            "a merchant stock source must be a fork of a General object",
            suggestions: ["select a General source so the host can fork it into this world"]
          )
        }
      }
    }
    guard !source.deleted else {
      throw MikroKhorosError.runtime(
        "inventory.object_deleted",
        "a deleted Inventory source cannot be deployed"
      )
    }
    // A normal world installation consumes the selected world-bound source
    // once.  General objects are not an implicit second installation path:
    // the human host must fork/install them first, so retries can reuse the
    // exact world fork and an intentional variant has a distinct Inventory
    // identity.  Template deployments and merchant stock are separate,
    // explicitly identified materializations and are exempt from this
    // one-install guard.
    let ordinaryWorldInstallation =
      restockRuleID == nil
      && worldTemplate == nil
      && (destinationQuery == "world" || destinationQuery == harness.world.hash)
    if ordinaryWorldInstallation {
      guard destinationQuery == "world" || destinationQuery == harness.world.hash else {
        throw MikroKhorosError.runtime(
          "inventory.install_destination_invalid",
          "an ordinary Inventory installation must target the selected world",
          suggestions: [
            "fork the source into this world first, then install the world-bound fork"
          ]
        )
      }
      guard source.worldBinding?.worldID == harness.world.hash else {
        throw MikroKhorosError.runtime(
          "inventory.install_requires_world_source",
          "an ordinary world installation requires a source bound to this world",
          suggestions: [
            "select the General source from the human host so it can fork/install it atomically, or move a world object into this world"
          ]
        )
      }
      guard worldUsingObjects(inventoryID: source.id).isEmpty else {
        throw MikroKhorosError.runtime(
          "inventory.object_already_installed",
          "this Inventory source is already installed in the selected world",
          suggestions: [
            "reuse the existing world object or duplicate the Inventory source explicitly"
          ]
        )
      }
    }
    try inventory.requireReady(source)
    let package = try inventory.validatedPackage(contentHash: source.packageHash)
    // Forks inherit every untouched configuration field from General at read
    // time. Resolve that effective value at the deployment boundary so a
    // later General edit is reflected in new concrete instances while old
    // instances retain their captured snapshot.
    let effectiveConfiguration = inventory.effectiveConfiguration(of: source)
    var sourceForDeployment = source
    sourceForDeployment.configuration = effectiveConfiguration
    sourceForDeployment.credentialHandles = inventory.effectiveCredentialHandles(of: source)
    sourceForDeployment.revision = inventory.effectiveRevision(of: source)
    let destination = try resolveDeploymentDestination(destinationQuery)
    guard let space = destination.container else {
      throw MikroKhorosError.runtime(
        "inventory.destination_not_container",
        "the deployment destination has no container capability",
        details: ["destination": destination.hash]
      )
    }
    let actual: Coordinate
    if deploymentCoordinateIsAvailable(
      requestedCoordinate,
      in: space,
      reserved: reservedCoordinates
    ) {
      actual = requestedCoordinate
    } else if autoAdapt {
      actual = nearestDeploymentCoordinate(
        in: space,
        around: requestedCoordinate,
        reserved: reservedCoordinates
      )
    } else {
      throw MikroKhorosError.runtime(
        "placement.occupied",
        "cannot place the object at an occupied coordinate",
        details: ["position": requestedCoordinate.description],
        suggestions: ["choose another coordinate or enable auto-adapt placement"]
      )
    }
    let lineage = ObjectLineage(
      packageID: source.packageID,
      packageVersion: source.packageVersion,
      packageHash: source.packageHash,
      inventoryObjectID: source.id,
      inventoryRevision: sourceForDeployment.revision,
      deploymentID: InventoryIdentity.make(),
      restockRuleID: restockRuleID,
      worldTemplate: worldTemplate,
      materializationReason: materializationReason
    )
    let adapterIdentity = try inventory.runtimeRegistry.adapterIdentity(for: package.manifest)
    let deploymentState: [String: JSONValue]
    if package.manifest.runtime == .nativeSwift {
      deploymentState = try inventory.runtimeRegistry.adapter(for: package.manifest)
        .captureDeploymentState(record: sourceForDeployment, limits: configuration.runtime)
    } else {
      deploymentState = sourceForDeployment.managementState
    }
    let deployableFields = Set(
      package.manifest.management.fields.filter { $0.deployable }.map(\.id)
    )
    let rootObjectID = InventoryIdentity.make()
    let concreteIDs = Dictionary(
      uniqueKeysWithValues: package.manifest.ownedObjects.map {
        ($0.id, InventoryIdentity.make())
      }
    )
    let ownedSnapshots = package.manifest.ownedObjects.map { owned in
      let objectID = concreteIDs[owned.id]!
      let fixedFacilityPackages = Set([
        FirstPartyPackageID.objectiveBoard,
        FirstPartyPackageID.library,
        FirstPartyPackageID.warehouse,
        FirstPartyPackageID.marketplace,
      ])
      let childLockReason =
        fixedFacilityPackages.contains(package.manifest.id)
        ? (owned.id == "merchant" ? "merchant_anchor" : "template_child") : nil
      return OwnedObjectDeploymentSnapshot(
        localID: owned.id,
        objectID: objectID,
        parentObjectID: owned.parent == "root" ? rootObjectID : concreteIDs[owned.parent]!,
        coordinate: owned.coordinate,
        definition: owned.object,
        privateState: owned.object.state,
        currentDurability: owned.object.durability,
        pickupLock: childLockReason.map { reason in
          ObjectLock(
            authority: .system,
            owner: objectID,
            reason: reason
          )
        }
      )
    }
    let snapshot = ObjectDeploymentSnapshot(
      manifest: package.manifest,
      runtimeAdapterID: adapterIdentity.0,
      runtimeAdapterVersion: adapterIdentity.1,
      objectID: rootObjectID,
      name: source.name,
      configuration: effectiveConfiguration.filter { deployableFields.contains($0.key) },
      credentialHandles: sourceForDeployment.credentialHandles.filter {
        deployableFields.contains($0.key)
      },
      privateState: deploymentState,
      currentDurability: package.manifest.object.durability,
      pickupLock: pickupLock
        ?? templatePickupLockReason.map {
          ObjectLock(authority: .system, owner: rootObjectID, reason: $0)
        },
      capturedCapabilities: source.grantedCapabilities,
      lineage: lineage,
      ownedObjects: ownedSnapshots
    )
    let record = ObjectDeploymentRecord(
      snapshot: snapshot,
      destinationObjectID: destination.hash,
      requestedCoordinate: requestedCoordinate,
      actualCoordinate: actual,
      adapted: actual != requestedCoordinate
    )
    return (record, try instantiate(snapshot), space)
  }

  private func deploymentCoordinateIsAvailable(
    _ coordinate: Coordinate,
    in space: Space,
    reserved: Set<Coordinate>
  ) -> Bool {
    // Agents and their nonmaterial holding roots never occupy material
    // coordinates. Only a concrete object in the target space can block a
    // deployment.
    !reserved.contains(coordinate) && space.object(at: coordinate) == nil
  }

  private func nearestDeploymentCoordinate(
    in space: Space,
    around origin: Coordinate,
    reserved: Set<Coordinate>
  ) -> Coordinate {
    if deploymentCoordinateIsAvailable(origin, in: space, reserved: reserved) { return origin }
    var distance = 1
    while true {
      for offset in deploymentDiamondOffsets(distance: distance) {
        let candidate = origin + offset
        if deploymentCoordinateIsAvailable(candidate, in: space, reserved: reserved) {
          return candidate
        }
      }
      distance += 1
    }
  }

  private func deploymentDiamondOffsets(distance: Int) -> [Coordinate] {
    guard distance > 0 else { return [.origin] }
    var result: [Coordinate] = []
    for index in 0..<distance {
      result.append(Coordinate(x: index, y: -distance + index))
    }
    for index in 0..<distance {
      result.append(Coordinate(x: distance - index, y: index))
    }
    for index in 0..<distance {
      result.append(Coordinate(x: -index, y: distance - index))
    }
    for index in 0..<distance {
      result.append(Coordinate(x: -distance + index, y: -index))
    }
    return result
  }

  private func prepareAutomaticRestock(
    for item: MikroObject,
    merchant: MerchantObject
  ) throws -> InventoryRestockPlan? {
    guard let ruleID = item.lineage?.restockRuleID,
      var rule = restockRules[ruleID],
      rule.enabled
    else { return nil }
    guard rule.merchantID == merchant.hash else {
      throw MikroKhorosError.persistence("restock lineage does not match its merchant")
    }
    let shop = try validateRestockMerchant(merchant)
    guard let stock = rule.createdObjects.first(where: { $0.objectID == item.hash }),
      item.lineage?.inventoryObjectID == rule.inventoryObjectID,
      merchant.prices[item.hash] == stock.price,
      MerchantObject.isSaleableItem(item, in: shop, merchantID: merchant.hash)
    else {
      throw MikroKhorosError.persistence(
        "restock lineage does not match the merchant's durable stock history"
      )
    }
    // Harness invokes this callback before claiming the purchased item. The
    // item is still saleable at that instant, so subtract it from the current
    // count to calculate the post-purchase deficit.
    let currentSaleable = saleableStockCount(for: rule, merchant: merchant, shop: shop)
    let postPurchaseSaleable = max(0, currentSaleable - 1)
    let desired = max(0, rule.targetStock - postPurchaseSaleable)
    let available = max(0, rule.totalCap - rule.totalCreated)
    let count = min(desired, available)
    let prepared = try prepareRestockBatch(
      rule,
      merchant: merchant,
      count: count,
      shop: shop
    )
    let entries = prepared.map {
      InventoryRestockEntry(
        object: $0.object,
        coordinate: $0.record.actualCoordinate,
        price: rule.price
      )
    }
    return InventoryRestockPlan(
      entries: entries
    ) { [weak self, prepared] in
      guard let self else { return }
      // Placement is performed by Harness immediately before this commit;
      // append all deployment records as one durable batch only after the
      // payment and claim have committed.
      for stock in prepared {
        self.document.residentEvents.append(.objectDeployed(record: stock.record))
        rule.createdObjects.append(
          RestockStockRecord(objectID: stock.record.snapshot.objectID, price: rule.price)
        )
      }
      let exhaustionNotification = self.updateExhaustionState(
        for: &rule,
        saleableCount: postPurchaseSaleable + prepared.count,
        merchant: merchant
      )
      self.restockRules[rule.id] = rule
      self.document.residentEvents.append(.restockRuleUpdated(rule: rule))
      self.persistRestockNotification(exhaustionNotification)
    }
  }

  private func instantiate(_ snapshot: ObjectDeploymentSnapshot) throws -> MikroObject {
    try validateOwnedDeploymentSnapshot(snapshot)
    guard snapshot.lineage.packageID == snapshot.manifest.id,
      snapshot.lineage.packageVersion == snapshot.manifest.version,
      snapshot.lineage.definitionID == snapshot.manifest.id,
      snapshot.lineage.definitionNodeKey == "root",
      snapshot.objectID.count <= 128,
      snapshot.currentDurability == nil
        || snapshot.manifest.object.durability.map({ snapshot.currentDurability! <= $0 }) == true,
      snapshot.capturedCapabilities.isSubset(of: snapshot.manifest.requestedCapabilities)
    else {
      throw MikroKhorosError.persistence("deployment snapshot contains invalid lineage or state")
    }
    if let inventory {
      let retainedPackage = try inventory.validatedPackage(
        contentHash: snapshot.lineage.packageHash
      )
      guard retainedPackage.manifest == snapshot.manifest,
        retainedPackage.manifest.id == snapshot.lineage.packageID,
        retainedPackage.manifest.version == snapshot.lineage.packageVersion
      else {
        throw MikroKhorosError.runtime(
          "object_package.content_corrupt",
          "deployment snapshot manifest does not match the retained package artifact",
          details: ["content_hash": snapshot.lineage.packageHash]
        )
      }
    }
    let object: MikroObject
    if snapshot.manifest.runtime == .declarative {
      guard snapshot.runtimeAdapterID == ObjectRuntimeRegistry.declarativeAdapterID,
        snapshot.runtimeAdapterVersion == ObjectRuntimeRegistry.declarativeAdapterVersion
      else { throw MikroKhorosError.persistence("declarative runtime adapter identity is invalid") }
      object = try DeclarativeObject(
        manifest: snapshot.manifest,
        name: snapshot.name,
        configuration: snapshot.configuration,
        credentialHandles: snapshot.credentialHandles,
        privateState: snapshot.privateState,
        currentDurability: snapshot.currentDurability,
        capturedCapabilities: snapshot.capturedCapabilities,
        lineage: snapshot.lineage,
        hash: snapshot.objectID
      )
    } else {
      guard let inventory else {
        throw MikroKhorosError.persistence("native object runtime requires an Inventory store")
      }
      let adapter = try inventory.runtimeRegistry.adapter(for: snapshot.manifest)
      guard adapter.id == snapshot.runtimeAdapterID,
        adapter.version == snapshot.runtimeAdapterVersion
      else { throw MikroKhorosError.persistence("runtime adapter identity or version changed") }
      object = try adapter.instantiate(
        snapshot: snapshot,
        limits: configuration.runtime,
        replaying: harness.isReplayingWorldEvents
      )
    }
    object.setInstanceRevision(snapshot.instanceRevision)
    object.restoreLock(snapshot.pickupLock)
    if let declarative = object as? DeclarativeObject {
      try instantiateOwnedObjects(snapshot.ownedObjects, root: declarative, snapshot: snapshot)
    }
    try validateMaterializedOwnedObjects(snapshot, root: object)
    return object
  }

  private func retainActiveInventoryReferences() {
    guard retainInventoryReferencesEnabled, let inventory else { return }
    let references = activeInventoryArtifactReferences
    inventoryReferencesReleased = false
    inventory.setRuntimeReferences(
      owner: inventoryReferenceOwner,
      credentialHandles: references.credentialHandles,
      packageHashes: references.packageHashes
    )
  }

  /// Releases this runtime's transient Inventory owner.  WorldRuntime keeps
  /// the owner isolated from the durable Inventory document, so short-lived
  /// clones used for preview/transaction work can be collected without
  /// retaining package or credential artifacts.  The method is idempotent and
  /// is also called from `deinit`.
  public func releaseInventoryReferences() {
    guard !inventoryReferencesReleased else { return }
    inventoryReferencesReleased = true
    inventory?.removeRuntimeReferences(owner: inventoryReferenceOwner)
  }

  private func instantiateOwnedObjects(
    _ ownedSnapshots: [OwnedObjectDeploymentSnapshot],
    root: DeclarativeObject,
    snapshot: ObjectDeploymentSnapshot
  ) throws {
    let definitions = Dictionary(
      uniqueKeysWithValues: snapshot.manifest.ownedObjects.map { ($0.id, $0) }
    )
    let grouped = Dictionary(grouping: ownedSnapshots, by: \.localID)
    guard grouped.count == definitions.count,
      grouped.values.allSatisfy({ $0.count == 1 }),
      Set(grouped.keys) == Set(definitions.keys)
    else {
      throw MikroKhorosError.persistence("deployment snapshot has an invalid owned-object graph")
    }
    var objects: [String: DeclarativeObject] = [snapshot.objectID: root]
    var pending = ownedSnapshots
    while !pending.isEmpty {
      var progressed = false
      for index in pending.indices.reversed() {
        let stored = pending[index]
        guard let parent = objects[stored.parentObjectID] else { continue }
        guard let declared = definitions[stored.localID],
          stored.definition == declared.object,
          stored.parentObjectID
            == (declared.parent == "root"
              ? snapshot.objectID
              : grouped[declared.parent]!.first!.objectID),
          InventoryIdentity.isValid(stored.objectID),
          objects[stored.objectID] == nil,
          stored.currentDurability == nil
            || stored.definition.durability.map({ stored.currentDurability! <= $0 }) == true,
          let space = parent.container,
          space.object(at: stored.coordinate) == nil
        else {
          throw MikroKhorosError.persistence("deployment snapshot has invalid owned-object state")
        }
        let object = try DeclarativeObject(
          manifest: snapshot.manifest,
          definition: stored.definition,
          configuration: snapshot.configuration,
          credentialHandles: snapshot.credentialHandles,
          privateState: stored.privateState,
          currentDurability: stored.currentDurability,
          capturedCapabilities: snapshot.capturedCapabilities,
          lineage: lineageForDefinitionNode(snapshot.lineage, nodeKey: stored.localID),
          hash: stored.objectID
        )
        object.restoreLock(stored.pickupLock)
        try space.place(object, at: stored.coordinate)
        objects[stored.objectID] = object
        pending.remove(at: index)
        progressed = true
      }
      guard progressed else {
        throw MikroKhorosError.persistence("deployment snapshot owned-object graph is disconnected")
      }
    }
  }

  /// Validate the complete root/owned-node graph after the selected runtime
  /// adapter has materialized it.  Native first-party adapters and the
  /// declarative adapter therefore share one replay boundary: a changed node
  /// key, definition, parent, coordinate, object ID, or child lineage cannot
  /// be smuggled through a trusted package merely because the root still
  /// looks valid.
  private func validateMaterializedOwnedObjects(
    _ snapshot: ObjectDeploymentSnapshot,
    root: MikroObject
  ) throws {
    guard root.hash == snapshot.objectID,
      root.typeName == snapshot.manifest.object.type,
      root.lineage == snapshot.lineage,
      snapshot.lineage.definitionID == snapshot.manifest.id,
      snapshot.lineage.definitionNodeKey == "root"
    else {
      throw MikroKhorosError.persistence(
        "deployment snapshot root does not match its definition lineage"
      )
    }

    let declarations = Dictionary(grouping: snapshot.manifest.ownedObjects, by: \.id)
    let stored = Dictionary(grouping: snapshot.ownedObjects, by: \.localID)
    guard declarations.values.allSatisfy({ $0.count == 1 }),
      stored.values.allSatisfy({ $0.count == 1 }),
      Set(declarations.keys) == Set(stored.keys)
    else {
      throw MikroKhorosError.persistence(
        "deployment snapshot owned-object definitions are not a unique exact graph"
      )
    }

    let projectionRecords: [ProjectedEntryRecord]
    if snapshot.manifest.id == FirstPartyPackageID.userWorkspace {
      projectionRecords = try userWorkspaceProjectionRecords(
        snapshot.privateState["topology"]
      )
    } else {
      projectionRecords = []
    }
    let projectionIDs = Set(projectionRecords.map(\.id))
    let declaredIDs = Set([snapshot.objectID] + snapshot.ownedObjects.map(\.objectID))
    guard projectionIDs.isDisjoint(with: declaredIDs) else {
      throw MikroKhorosError.persistence(
        "user-workspace projection overlaps its deployment object graph"
      )
    }

    let members = [root] + root.walkContents()
    let memberIDs = members.map(\.hash)
    guard Set(memberIDs).count == members.count,
      Set(memberIDs) == declaredIDs.union(projectionIDs)
    else {
      throw MikroKhorosError.persistence(
        "materialized owned objects do not match the deployment snapshot"
      )
    }

    for record in projectionRecords {
      guard let object = members.first(where: { $0.hash == record.id }),
        object.lineage == snapshot.lineage,
        object.typeName == userWorkspaceProjectionType(record.kind),
        object.coordinate == record.coordinate,
        object.parentSpace?.object(at: record.coordinate) === object
      else {
        throw MikroKhorosError.persistence(
          "materialized user-workspace projection does not match its topology"
        )
      }
      let expectedParentID: String
      if let parentPath = record.parentRelativePath {
        guard
          let parent = projectionRecords.first(where: {
            $0.bindingID == record.bindingID && $0.relativePath == parentPath
          })
        else {
          throw MikroKhorosError.persistence(
            "materialized user-workspace projection has an unknown parent"
          )
        }
        expectedParentID = parent.id
      } else {
        expectedParentID = snapshot.objectID
      }
      guard object.parentSpace?.owner.hash == expectedParentID else {
        throw MikroKhorosError.persistence(
          "materialized user-workspace projection has an invalid parent"
        )
      }
    }

    for entry in snapshot.ownedObjects {
      guard let declaration = declarations[entry.localID]?.first,
        let object = members.first(where: { $0.hash == entry.objectID }),
        InventoryIdentity.isValid(entry.objectID),
        entry.objectID != snapshot.objectID,
        entry.definition == declaration.object,
        entry.parentObjectID
          == (declaration.parent == "root"
            ? snapshot.objectID
            : stored[declaration.parent]?.first?.objectID),
        object.typeName == entry.definition.type,
        object.coordinate == entry.coordinate,
        object.parentSpace?.owner.hash == entry.parentObjectID,
        object.parentSpace?.object(at: entry.coordinate) === object,
        object.lineage == lineageForDefinitionNode(snapshot.lineage, nodeKey: entry.localID),
        object.lockInfo == entry.pickupLock
      else {
        throw MikroKhorosError.persistence(
          "materialized owned object has invalid definition, parent, or node lineage"
        )
      }
    }
  }

  private func deliverReport(from object: MikroObject, draft: HumanObjectReportDraft) throws {
    guard listeners.contains(object.hash) else { return }
    guard let lineage = object.lineage else {
      throw MikroKhorosError.runtime(
        "object.report_lineage_missing",
        "the concrete object has no Inventory lineage"
      )
    }
    guard let inventory else {
      throw MikroKhorosError.runtime(
        "object.report_package_unavailable",
        "the concrete object's retained source implementation is unavailable"
      )
    }
    let package = try inventory.package(contentHash: lineage.packageHash)
    guard package.manifest.id == lineage.packageID,
      package.manifest.version == lineage.packageVersion,
      let definition = package.manifest.management.reports.first(where: {
        $0.type == draft.type
      })
    else {
      throw MikroKhorosError.runtime(
        "object.report_type_unknown",
        "the object source does not declare this notification type",
        details: ["report_type": draft.type]
      )
    }
    guard draft.title.count <= definition.maximumTitleCharacters,
      draft.body.count <= definition.maximumBodyCharacters
    else {
      throw MikroKhorosError.runtime(
        "object.report_contract_invalid",
        "the report title or body exceeds its declared contract"
      )
    }
    try validateReportPayload(draft.payload, definition: definition)
    let payloadBytes = try JSONEncoder().encode(draft.payload).count
    if let packageLimit = definition.maximumPayloadBytes, payloadBytes > packageLimit {
      throw MikroKhorosError.runtime(
        "object.report_too_large",
        "the notification payload exceeds its declared byte limit",
        details: ["limit": String(packageLimit)]
      )
    }
    let report = ObjectReport(
      id: harness.nextRuntimeIdentity(),
      timestamp: harness.runtimeDate(),
      worldID: harness.world.hash,
      objectID: object.hash,
      lineage: lineage,
      type: draft.type,
      title: draft.title,
      body: draft.body,
      payload: draft.payload
    )
    let encoder = JSONEncoder()
    guard try encoder.encode(report).count <= configuration.runtime.maximumReportBytes else {
      throw MikroKhorosError.runtime(
        "object.report_too_large",
        "the report exceeds the configured byte limit",
        details: ["limit": String(configuration.runtime.maximumReportBytes)]
      )
    }
    reports.append(report)
    if reports.count > configuration.runtime.maximumRetainedReports {
      reports.removeFirst(reports.count - configuration.runtime.maximumRetainedReports)
    }
    document.residentEvents.append(.objectReportDelivered(report: report))
    let retainedIDs = Set(reports.map(\.id))
    document.pruneReports(keeping: retainedIDs)
  }

  private func replayObjective(
    boardID: String,
    id: String,
    title: String,
    body: String,
    createdAt: Date,
    coordinate: Coordinate
  ) throws {
    let board = try harness.object(byHash: boardID)
    guard let space = board.container else {
      throw MikroKhorosError.persistence("the Objective Board has no container capability")
    }
    let objectiveLineage = try lineageForGeneratedChild(
      parent: board,
      objectID: id,
      nodeKey: "generated.objective",
      actionID: "post"
    )
    let objective = try ObjectiveObject(
      title: title,
      body: body,
      createdAt: createdAt,
      origin: board.origin == .package ? .package : .native,
      lineage: objectiveLineage,
      hash: id
    )
    try objective.lock(
      authority: .system,
      owner: board.hash,
      reason: "objective_board_entry"
    )
    try harness.place(objective, at: coordinate, in: space)
  }

  private func replayObjectiveAcknowledgement(
    boardID: String,
    objectiveID: String,
    eventID: String
  ) throws {
    let key = ObjectiveAcknowledgementKey(
      boardID: boardID,
      objectiveID: objectiveID,
      eventID: eventID
    ).receiptValue
    guard replayedObjectiveAcknowledgements.insert(key).inserted else { return }
    let board = try harness.object(byHash: boardID)
    guard board is ObjectiveBoardObject,
      let objective = board.container?.items.compactMap({ $0.object as? ObjectiveObject })
        .first(where: { $0.hash == objectiveID }),
      eventID == objective.hash
        || objective.objectiveRecords.contains(where: { $0.id == eventID })
    else {
      throw MikroKhorosError.persistence(
        "objective acknowledgement references an unknown exact event"
      )
    }
  }

  private func replayLibraryDocument(
    libraryID: String,
    id: String,
    title: String,
    sourceURL: String,
    content: String,
    fetchedAt: Date,
    coordinate: Coordinate
  ) throws {
    let library = try harness.object(byHash: libraryID)
    guard let space = library.container else {
      throw MikroKhorosError.persistence("the Library has no container capability")
    }
    let documentLineage = try lineageForGeneratedChild(
      parent: library,
      objectID: id,
      nodeKey: "generated.document",
      actionID: "add-document"
    )
    let documentObject = try LibraryDocumentObject(
      title: title,
      sourceURL: sourceURL,
      content: content,
      fetchedAt: fetchedAt,
      origin: library.origin == .package ? .package : .native,
      lineage: documentLineage,
      hash: id
    )
    try documentObject.lock(
      authority: .system,
      owner: library.hash,
      reason: "library_document"
    )
    try harness.place(documentObject, at: coordinate, in: space)
  }

  private func replayAthenaNotice(
    athenaID: String,
    deliveries: [AthenaNoticeDelivery]
  ) throws {
    let expectedMessengerIDs = try Set(
      harness.activeAgents.map { agent in
        try harness.messenger(for: agent).hash
      }
    )
    let deliveredMessengerIDs = deliveries.map(\.messengerID)
    let deliveredMessageIDs = deliveries.map(\.messageID)
    guard deliveries.count == expectedMessengerIDs.count,
      Set(deliveredMessengerIDs) == expectedMessengerIDs,
      Set(deliveredMessengerIDs).count == deliveredMessengerIDs.count,
      Set(deliveredMessageIDs).count == deliveredMessageIDs.count,
      deliveries.allSatisfy({ delivery in
        delivery.messageID.count == 32
          && delivery.messageID == delivery.messageID.lowercased()
          && delivery.messageID.allSatisfy(\.isHexDigit)
          && delivery.body.count <= MessengerObject.maximumMessageCharacters
          && delivery.timestamp.timeIntervalSinceReferenceDate.isFinite
      }),
      deliveries.dropFirst().allSatisfy({ delivery in
        delivery.body == deliveries.first?.body
          && delivery.timestamp == deliveries.first?.timestamp
      })
    else {
      throw MikroKhorosError.persistence(
        "Athena notice deliveries do not match the exact active-agent Messenger set"
      )
    }
    for delivery in deliveries {
      guard let messenger = try harness.object(byHash: delivery.messengerID) as? MessengerObject
      else {
        throw MikroKhorosError.persistence("Athena notice target is not a messenger")
      }
      _ = try nativeMessengerAgent(messenger)
      _ = try messenger.ensureThread(
        id: "#athena",
        title: "Athena",
        contact: .object(athenaID)
      )
      _ = try harness.deliverMessage(
        to: messenger,
        body: delivery.body,
        id: delivery.messageID,
        sender: "Athena",
        threadID: "#athena",
        timestamp: delivery.timestamp
      )
    }
  }

  private func replayTemplateDeployments(_ deployments: [ObjectDeploymentRecord]) throws {
    guard let worldSpace = harness.world.container else {
      throw MikroKhorosError.persistence("the root world has no container capability")
    }
    for record in deployments {
      guard record.destinationObjectID == harness.world.hash,
        record.snapshot.lineage.worldTemplate != nil,
        record.adapted == (record.requestedCoordinate != record.actualCoordinate)
      else {
        throw MikroKhorosError.persistence("world-template deployment record is invalid")
      }
      try harness.place(
        instantiate(record.snapshot),
        at: record.actualCoordinate,
        in: worldSpace
      )
    }
  }

  /// Consume the original chronology. Compact turns have exactly one
  /// envelope and no effects, so they need no lookup in the financial
  /// index. Their action still runs through the world's replay interpreter.
  private func replayJournal() throws {
    let runs = document.journal?.runs ?? []
    var remaining = document.journal?.packedOperationCount ?? 0
    archivedOperations.reserveCapacity(remaining + runs.reduce(0) { $0 + $1.invocations.count })
    for run in runs { try run.reserveIdentities(in: &archivedOperations) }
    if !archivedOperations.isEmpty {
      for envelope in document.residentOperations {
        guard !archivedOperations.contains(envelope.operationID) else {
          throw MikroKhorosError.persistence("a sealed operation identity is repeated")
        }
        for activity in envelope.activity where activity.id.hasSuffix("-activity-1") {
          if archivedOperations.contains(String(activity.id.dropLast("-activity-1".count))) {
            throw MikroKhorosError.persistence(
              "the world operation journal repeats an activity record")
          }
        }
      }
    }
    var pageRun = 0
    var ordinal = 0
    for index in 0...document.residentEvents.count {
      replayEventIndex = index
      do {
        while pageRun < runs.count && runs[pageRun].before == index {
          let run = runs[pageRun]
          var owners: [String: String?]?
          for i in run.ids.indices {
            let pattern = run.patterns[run.choices[i]]
            let id = run.ids[i]
            if let action = pattern.action(id: id, invocation: run.invocation(at: i)) {
              // A compact turn carries no signed change of bearer. Verify that
              // invariant after each graph-sensitive command. An intermediate
              // drop followed by a pickup cannot cancel an unsigned transition.
              let checkCustody: Bool
              switch pattern.operation {
              case "move", "holding", "backpack": checkCustody = false
              default: checkCustody = true
              }
              if checkCustody, owners == nil { owners = try replayWalletOwners() }
              try replayEvent(action)
              if checkCustody, try replayWalletOwners() != owners {
                throw MikroKhorosError.persistence("a sealed command changed wallet custody")
              }
              ordinal += 1
            }
            if remaining <= 10_000 {
              appendActivity([pattern.activity(id: id, time: run.timestamp(at: i))])
            }
            remaining -= 1
            ordinal += 1
          }
          pageRun += 1
        }
        if index == document.residentEvents.count { break }
        let event = document.residentEvents[index]
        if !archivedOperations.isEmpty, case .actions(let id, _, _, _, _, let tape, _) = event,
          archivedOperations.contains(id) || tape.contains(where: archivedOperations.contains)
        {
          throw MikroKhorosError.persistence("a sealed action identity is repeated")
        }
        try replay(event)
        ordinal += 1
      } catch {
        throw MikroKhorosError.persistence(
          "world event \(ordinal + 1) could not be replayed: \(safeReason(error))"
        )
      }
    }
    guard pendingExhaustionSales.isEmpty, expectedExhaustionNotices.isEmpty else {
      throw MikroKhorosError.persistence("a stock exhaustion event is incomplete")
    }
    guard ordinal == document.eventCount, remaining == 0, pageRun == runs.count else {
      throw WorldJournal.invalid
    }
  }

  private func replay(_ event: WorldEvent) throws {
    if !expectedExhaustionNotices.isEmpty {
      guard case .restockNotificationDelivered = event else {
        throw MikroKhorosError.persistence("missing stock exhaustion notification after a purchase")
      }
    }
    if !pendingExhaustionSales.isEmpty {
      switch event {
      case .actions, .restockRuleUpdated, .objectDeployed, .nestedInvocationReceipt,
        .objectStateChanged, .messengerMessageRecorded, .externalEffectReceipt,
        .objectReportDelivered, .objectiveAcknowledged, .messengerAcknowledged:
        break
      default:
        throw MikroKhorosError.persistence("a stock exhaustion update is missing its purchase")
      }
    }
    if case .operationEnvelope(let envelope) = event {
      try envelope.validateForPersistence()
      guard envelope.worldID == harness.world.hash else {
        throw MikroKhorosError.persistence("operation envelope is invalid for this world")
      }
      try validateReplayCustodyBoundary(envelope)
      try replayEvent(event)
      return
    }
    // A batch is an ordered sequence of independent actions.  Taking one
    // custody snapshot around the entire batch loses transitions that return
    // to the original bearer (for example `drop` followed by `pickup`).
    // Replay each command at its persisted action index instead.
    if case .actions = event {
      try replayActionsEvent(event)
      return
    }
    let before = try replayWalletLocations()
    try replayEvent(event)
    let after = try replayWalletLocations()
    recordReplayCustodyTransitions(before: before, after: after)
  }

  private func replayActionsEvent(_ event: WorldEvent) throws {
    guard
      case .actions(
        let operationID, let id, let commands, let actionIndexes, let drainedBroadcasts,
        let generatedIDs, let generatedDates
      ) = event
    else {
      throw MikroKhorosError.persistence("internal action replay event mismatch")
    }
    let agent = try harness.resolveAgent(id)
    entropy.beginReplay(ids: generatedIDs, dates: generatedDates)
    guard harness.nextRuntimeIdentity() == operationID else {
      throw MikroKhorosError.persistence(
        "action operation identity does not match its entropy tape")
    }
    let relatedEnvelopes = operationIndex.positions(id: operationID)
    if !commands.isEmpty || drainedBroadcasts {
      guard !relatedEnvelopes.isEmpty else {
        throw MikroKhorosError.persistence(
          "an action event has no matching operation envelope"
        )
      }
    }
    guard
      relatedEnvelopes.allSatisfy({
        document.residentOperations[$0].actor == CreditActor.agent.rawValue
      })
    else {
      throw MikroKhorosError.persistence(
        "an action event has a non-agent operation envelope"
      )
    }
    guard actionIndexes.count == commands.count,
      zip(actionIndexes, actionIndexes.dropFirst()).allSatisfy({ $0 < $1 })
    else {
      throw MikroKhorosError.persistence(
        "an action event has missing, duplicate, or reordered action indexes"
      )
    }
    for (command, actionIndex) in zip(commands, actionIndexes) {
      // Ensure every earlier indexed credit checkpoint is available before
      // this command.  This matters when action 0 changes custody and action
      // 1 performs a debit whose signed prior hash includes that custody
      // record.
      try preapplyReplayEnvelopes(
        operationID: operationID,
        through: actionIndex == 0 ? nil : actionIndex - 1
      )
      if let envelope = try replayEnvelope(
        operationID: operationID,
        actionIndex: actionIndex
      ), !envelope.signedCreditRecords.isEmpty,
        envelope.signedCreditRecords.allSatisfy({ $0.unsigned.kind != .custodyChange })
      {
        // Financial records are idempotent checkpoints for the action and
        // must be visible before the command executes.
        try preapplyReplayEnvelope(envelope)
      }
      // These two primitives change a coordinate or a primary slot only.
      // Neither can transfer custody. Every object or container action still
      // checks both sides of the graph, including every command in a batch.
      let head = command.split(maxSplits: 1, whereSeparator: { $0.isWhitespace }).first
      let changesBearer = head != "move" && head != "holding"
      let before = changesBearer ? try replayWalletLocations() : nil
      try replayPersistedAction(
        command,
        for: agent,
        operationID: operationID,
        actionIndex: actionIndex
      )
      if !pendingExhaustionSales.isEmpty,
        let purchase = try replayEnvelope(operationID: operationID, actionIndex: actionIndex)?
          .purchases.first
      {
        try replayExhaustionSale(purchase)
      }
      if let before {
        recordReplayCustodyTransitions(
          before: before,
          after: try replayWalletLocations(),
          operation: WorldOperationIdentity(
            operationID: operationID,
            actionIndex: actionIndex
          )
        )
      }
      // Financial records are pre-applied before their action.  Custody-only
      // records are applied now, after the graph transition they authenticate.
      if let envelope = try replayEnvelope(operationID: operationID, actionIndex: actionIndex),
        !envelope.signedCreditRecords.isEmpty,
        envelope.signedCreditRecords.allSatisfy({ $0.unsigned.kind == .custodyChange })
      {
        try preapplyReplayEnvelope(envelope)
      }
    }
    guard pendingExhaustionSales.isEmpty else {
      throw MikroKhorosError.persistence("the action batch did not exhaust the expected stock")
    }
    if commands.isEmpty, drainedBroadcasts {
      _ = harness.drainBroadcasts(for: agent)
    }
    try entropy.finishReplay()
  }

  private func replayExhaustionSale(_ purchase: WorldPurchaseMutation) throws {
    guard let item = harness.findObject(purchase.itemID),
      let id = item.lineage?.restockRuleID, let rule = pendingExhaustionSales[id]
    else { return }
    guard rule == restockRules[id], rule.merchantID == purchase.merchantID,
      rule.createdObjectIDs.contains(purchase.itemID),
      let merchant = harness.findObject(purchase.merchantID) as? MerchantObject
    else {
      throw MikroKhorosError.persistence("stock exhaustion does not match the purchased item")
    }
    let shop = try validateRestockMerchant(merchant)
    let saleable = saleableStockCount(for: rule, merchant: merchant, shop: shop)
    guard saleable < rule.targetStock else { return }
    // Replay pre-applies the signed claim instead of invoking automatic
    // restock. Consume the notification identity and time at the live point.
    let notice = makeRestockNotification(
      id: harness.nextRuntimeIdentity(), timestamp: harness.runtimeDate(), rule: rule,
      merchant: merchant, saleableCount: saleable
    )
    expectedExhaustionNotices.append(notice)
    pendingExhaustionSales[id] = nil
  }

  private func replayEnvelope(
    operationID: String,
    actionIndex: UInt64
  ) throws -> WorldOperationEnvelope? {
    guard let position = operationIndex.position(id: operationID, action: actionIndex) else {
      return nil
    }
    return document.residentOperations[position]
  }

  private func preapplyReplayEnvelopes(
    operationID: String,
    through actionIndex: UInt64?
  ) throws {
    guard let actionIndex else { return }
    let envelopes = operationIndex.positions(id: operationID)
      .map { document.residentOperations[$0] }
      .filter { $0.actionIndex <= actionIndex }
      .sorted { $0.actionIndex < $1.actionIndex }
    for envelope in envelopes {
      try preapplyReplayEnvelope(envelope)
    }
  }

  private func preapplyReplayEnvelope(_ envelope: WorldOperationEnvelope) throws {
    let identity = WorldOperationIdentity(
      operationID: envelope.operationID,
      actionIndex: envelope.actionIndex
    )
    guard !replayedOperationEnvelopes.keys.contains(identity),
      !preappliedReplayOperationEnvelopes.contains(identity)
    else { return }
    try envelope.validateForPersistence()
    guard envelope.worldID == harness.world.hash else {
      throw MikroKhorosError.persistence("operation envelope is invalid for this world")
    }
    guard envelope.actor == CreditActor.agent.rawValue else {
      throw MikroKhorosError.persistence(
        "an agent action envelope has a non-agent actor"
      )
    }
    // A mixed custody/financial envelope cannot be safely split around a graph
    // command. Live persistence emits one signed action record per operation;
    // reject a malformed mixed envelope rather than reordering its chain.
    let hasCustody = envelope.signedCreditRecords.contains {
      $0.unsigned.kind == .custodyChange
    }
    let hasFinancial = envelope.signedCreditRecords.contains {
      $0.unsigned.kind != .custodyChange
    }
    guard !(hasCustody && hasFinancial) else {
      throw MikroKhorosError.persistence(
        "an action envelope mixes custody and financial records"
      )
    }
    for record in envelope.signedCreditRecords {
      try creditService.apply(record)
    }
    guard try unreadRecords(for: envelope.signedCreditRecords) == envelope.unread else {
      throw MikroKhorosError.persistence(
        "operation envelope unread records conflict with their signed credit records"
      )
    }
    for purchase in envelope.purchases {
      try replayPurchaseMutation(purchase)
    }
    if !envelope.signedCreditRecords.isEmpty {
      preappliedReplayOperationEnvelopes.insert(identity)
      document.credit = creditService.snapshot()
    }
  }

  private func replayPersistedAction(
    _ command: String,
    for agent: Agent,
    operationID: String,
    actionIndex: UInt64
  ) throws {
    let interpreter = ActionInterpreter(harness: harness)
    let queued = harness.performQueuedAction { () -> Result<String, RuntimeIssue> in
      let apply = { () -> Result<String, RuntimeIssue> in
        do {
          return .success(try interpreter.applyPersisted(command, for: agent))
        } catch let error as MikroKhorosError {
          return .failure(error.issue)
        } catch {
          return .failure(
            RuntimeIssue(code: "action.failed", message: "action failed")
          )
        }
      }
      return harness.withCreditOperation(
        operationID: operationID,
        actionIndex: actionIndex,
        apply
      )
    }
    guard case .success = queued.1 else {
      throw MikroKhorosError.persistence("persisted action no longer replays successfully")
    }
    _ = harness.drainBroadcasts(for: agent)
  }

  private func replayEvent(_ event: WorldEvent) throws {
    switch event {
    case .addAgent(let id, let coordinate, let autoAdapt):
      let agent = try harness.resolveAgent(id)
      let record = try record(for: agent)
      let eye =
        agent.hasEnteredWorld
        ? nil
        : try EyeObject(
          lineage: try validatedEquipmentLineage(for: record).eye,
          hash: record.genesis.eye
        )
      _ = try harness.addAgent(agent, at: coordinate, autoAdapt: autoAdapt, eye: eye)
    case .removeAgent(let id):
      try harness.removeAgentFromWorld(try harness.resolveAgent(id))
    case .configureAgent(let id, let maximumActionsPerResponse):
      try harness.setMaximumActionsPerResponse(
        maximumActionsPerResponse,
        for: harness.resolveAgent(id)
      )
    case .attachProfile(let id, let profile):
      try harness.attachProfile(profile, to: harness.resolveAgent(id))
    case .detachProfile(let id):
      harness.detachProfile(from: try harness.resolveAgent(id))
    case .actions(
      let operationID, let id, let commands, let actionIndexes, let drainedBroadcasts,
      let generatedIDs, let generatedDates
    ):
      let agent = try harness.resolveAgent(id)
      entropy.beginReplay(ids: generatedIDs, dates: generatedDates)
      guard harness.nextRuntimeIdentity() == operationID else {
        throw MikroKhorosError.persistence(
          "action operation identity does not match its entropy tape")
      }
      if !commands.isEmpty {
        guard actionIndexes.count == commands.count,
          zip(actionIndexes, actionIndexes.dropFirst()).allSatisfy({ $0 < $1 })
        else {
          throw MikroKhorosError.persistence(
            "an action event has missing, duplicate, or reordered action indexes"
          )
        }
        for (command, actionIndex) in zip(commands, actionIndexes) {
          try replayPersistedAction(
            command,
            for: agent,
            operationID: operationID,
            actionIndex: actionIndex
          )
        }
      } else if drainedBroadcasts {
        _ = harness.drainBroadcasts(for: agent)
      }
      try entropy.finishReplay()
    case .message(
      let messengerID, let id, let body, let sender, let senderAgentID,
      let threadID, let priority, let timestamp
    ):
      guard let messenger = try harness.object(byHash: messengerID) as? MessengerObject else {
        throw MikroKhorosError.persistence("message target is not a messenger")
      }
      let owner = try nativeMessengerAgent(messenger)
      let contact = MessengerContact.agent(owner.hash)
      guard threadID != "#athena" else {
        throw MikroKhorosError.persistence(
          "legacy Messenger messages cannot target the Athena notification channel"
        )
      }
      if let existing = messenger.messages.first(where: { $0.id == id }) {
        guard
          existing
            == MessengerMessage(
              id: id,
              threadID: threadID,
              sender: sender,
              senderAgentID: senderAgentID,
              body: body,
              priority: priority,
              timestamp: timestamp,
              isRead: false
            )
            || existing
              == MessengerMessage(
                id: id,
                threadID: threadID,
                sender: sender,
                senderAgentID: senderAgentID,
                body: body,
                priority: priority,
                timestamp: timestamp,
                isRead: true
              )
        else {
          throw MikroKhorosError.persistence("message event identity has conflicting content")
        }
        guard let thread = messenger.threads.first(where: { $0.id == threadID }),
          thread.contact == nil || thread.contact == contact
        else {
          throw MikroKhorosError.persistence(
            "legacy message is not bound to the exact Agent conversation"
          )
        }
        _ = try messenger.ensureThread(
          id: threadID,
          title: thread.title,
          contact: contact
        )
        return
      }
      if let thread = messenger.threads.first(where: { $0.id == threadID }) {
        guard thread.contact == nil || thread.contact == contact else {
          throw MikroKhorosError.persistence(
            "legacy message is not bound to the exact Agent conversation"
          )
        }
        _ = try messenger.ensureThread(
          id: threadID,
          title: thread.title,
          contact: contact
        )
      } else {
        // Compatibility for journals written before thread/contact evidence
        // existed. A legacy delivery to an Agent's exact Messenger belongs to
        // that Agent contact. New writes always precede the message with a
        // messengerThreadCreated event.
        _ = try messenger.ensureThread(
          id: threadID,
          title: threadID == "#1" ? "Messages" : threadID,
          contact: contact
        )
      }
      _ = try harness.deliverMessage(
        to: messenger,
        body: body,
        id: id,
        sender: sender,
        senderAgentID: senderAgentID,
        threadID: threadID,
        priority: priority,
        timestamp: timestamp
      )
    case .messengerThreadCreated(
      let messengerID, let threadID, let title, let contact
    ):
      guard let messenger = try harness.object(byHash: messengerID) as? MessengerObject else {
        throw MikroKhorosError.persistence("Messenger thread target is not a messenger")
      }
      let expectedStore = try messengerConversationStore(using: messenger, contact: contact)
      guard expectedStore === messenger, threadID != "#athena" else {
        throw MikroKhorosError.persistence(
          "Messenger thread contact does not match its exact conversation store"
        )
      }
      if let existing = messenger.threads.first(where: { $0.id == threadID }) {
        guard existing.title == title,
          existing.contact == nil || existing.contact == contact
        else {
          throw MikroKhorosError.persistence(
            "Messenger thread identity has conflicting persisted contact"
          )
        }
      }
      _ = try messenger.ensureThread(
        id: threadID,
        title: title,
        contact: contact
      )
    case .messengerMessageRecorded(let messengerID, let message):
      guard let messenger = try harness.object(byHash: messengerID) as? MessengerObject,
        let thread = messenger.threads.first(where: { $0.id == message.threadID }),
        thread.contact?.kind == .object,
        thread.id != "#athena"
      else {
        throw MikroKhorosError.persistence(
          "object-addressed Messenger message has no exact persistent conversation"
        )
      }
      let expectedStore = try messengerConversationStore(
        using: messenger,
        contact: thread.contact!
      )
      guard expectedStore === messenger else {
        throw MikroKhorosError.persistence(
          "object-addressed Messenger message uses the wrong conversation store"
        )
      }
      guard message.id.count == 32,
        message.id == message.id.lowercased(),
        message.id.allSatisfy(\.isHexDigit),
        !message.body.isEmpty,
        !message.body.contains("\0"),
        message.body.count <= MessengerObject.maximumMessageCharacters,
        message.sender == "human",
        message.senderAgentID == nil,
        message.isRead,
        message.timestamp.timeIntervalSinceReferenceDate.isFinite
      else {
        throw MikroKhorosError.persistence(
          "object-addressed Messenger message has invalid persisted human transcript metadata"
        )
      }
      _ = try messenger.recordPersisted(message)
    case .messengerAcknowledged(let messengerID, let messageID):
      let acknowledgementKey = "messenger#\(messengerID)#\(messageID)"
      if replayedMessengerAcknowledgements.contains(acknowledgementKey) { return }
      guard let messenger = try harness.object(byHash: messengerID) as? MessengerObject,
        let message = messenger.messages.first(where: { $0.id == messageID })
      else {
        throw MikroKhorosError.persistence("message acknowledgement target is invalid")
      }
      let owner = try nativeMessengerAgent(messenger)
      guard let thread = messenger.threads.first(where: { $0.id == message.threadID }),
        thread.id != "#athena",
        thread.contact == .agent(owner.hash)
      else {
        throw MikroKhorosError.persistence(
          "message acknowledgement is not bound to the exact Agent conversation"
        )
      }
      if !message.isRead {
        guard messenger.acknowledge(eventID: messageID) else {
          throw MikroKhorosError.persistence("message acknowledgement could not be applied")
        }
      }
      replayedMessengerAcknowledgements.insert(acknowledgementKey)
    case .humanInboxAcknowledged(let agentID, let messageID):
      let acknowledgementKey = "human#\(agentID)#\(messageID)"
      if replayedMessengerAcknowledgements.contains(acknowledgementKey) { return }
      let agent = try harness.resolveAgent(agentID)
      guard let message = try harness.humanInbox(for: agent).first(where: { $0.id == messageID })
      else {
        throw MikroKhorosError.persistence(
          "human inbox acknowledgement references an unknown message"
        )
      }
      if !message.isRead {
        guard try harness.acknowledgeHumanInbox(for: agent, messageID: messageID) else {
          throw MikroKhorosError.persistence(
            "human inbox acknowledgement could not be applied"
          )
        }
      }
      replayedMessengerAcknowledgements.insert(acknowledgementKey)
    case .humanMessage(
      let agentID, let id, let body, let sender, let senderAgentID,
      let threadID, let priority, let timestamp
    ):
      let agent = try harness.resolveAgent(agentID)
      // A human-directed send has two durable projections: the source
      // Messenger transcript (already read by its sender) and the separate
      // human inbox copy (unread until the human acknowledges it).  The
      // WorldEvent historically replayed only the latter, which made a
      // restored agent transcript diverge from the live world.  Reconstruct
      // both projections idempotently before considering the event applied.
      guard sender == agent.name, senderAgentID == agent.hash else {
        throw MikroKhorosError.persistence(
          "human message event sender does not match its issuing agent"
        )
      }
      let messenger = try harness.messenger(for: agent)
      let threadTitle =
        messenger.threads.first(where: { $0.id == threadID })?.title
        ?? (threadID == "#1" ? "Messages" : "Human funding requests")
      _ = try messenger.ensureThread(
        id: threadID,
        title: threadTitle,
        contact: .agent(agent.hash)
      )
      let expectedSent = MessengerMessage(
        id: id,
        threadID: threadID,
        sender: agent.name,
        senderAgentID: agent.hash,
        body: body,
        priority: priority,
        timestamp: timestamp,
        isRead: true
      )
      if let existingSent = messenger.messages.first(where: { $0.id == id }) {
        guard existingSent == expectedSent else {
          throw MikroKhorosError.persistence(
            "human message source transcript has conflicting content"
          )
        }
      } else {
        _ = try messenger.recordSent(
          threadID: threadID,
          body: body,
          priority: priority,
          agent: agent,
          id: id,
          timestamp: timestamp
        )
      }
      let expectedInbox = MessengerMessage(
        id: id,
        threadID: threadID,
        sender: sender,
        senderAgentID: senderAgentID,
        body: body,
        priority: priority,
        timestamp: timestamp,
        isRead: false
      )
      if let existing = try harness.humanInbox(for: agent).first(where: { $0.id == id }) {
        guard existing == expectedInbox else {
          throw MikroKhorosError.persistence(
            "human message event identity has conflicting content"
          )
        }
        return
      }
      try harness.replayHumanMessage(from: agent, message: expectedInbox)
    case .operationEnvelope(let envelope):
      try replayOperationEnvelope(envelope)
    case .objectivePostedAt(
      let boardID, let id, let title, let body, let createdAt, let coordinate
    ):
      try replayObjective(
        boardID: boardID,
        id: id,
        title: title,
        body: body,
        createdAt: createdAt,
        coordinate: coordinate
      )
    case .objectiveAcknowledged(let boardID, let objectiveID, let eventID):
      try replayObjectiveAcknowledgement(
        boardID: boardID,
        objectiveID: objectiveID,
        eventID: eventID
      )
    case .libraryDocumentAddedTo(
      let libraryID, let id, let title, let sourceURL, let content, let fetchedAt,
      let coordinate
    ):
      try replayLibraryDocument(
        libraryID: libraryID,
        id: id,
        title: title,
        sourceURL: sourceURL,
        content: content,
        fetchedAt: fetchedAt,
        coordinate: coordinate
      )
    case .athenaNoticeFrom(let athenaID, let deliveries):
      guard harness.findObject(athenaID) is AthenaObject else {
        throw MikroKhorosError.persistence("Athena notice source is not Athena")
      }
      try replayAthenaNotice(athenaID: athenaID, deliveries: deliveries)
    case .worldTemplateApplied(let record):
      try replayTemplateDeployments(record.deployments)
      if let stored = document.templateApplications.first(where: { $0.id == record.id }) {
        guard stored.templateID == record.templateID,
          stored.templateVersion == record.templateVersion,
          stored.templateContentHash == record.templateContentHash
        else {
          throw MikroKhorosError.persistence(
            "world-template application metadata is inconsistent"
          )
        }
      } else {
        document.templateApplications.append(record)
      }
    case .worldTemplateComponentsRepaired(let record):
      guard
        document.templateApplications.contains(where: {
          $0.id == record.applicationID
        })
      else {
        throw MikroKhorosError.persistence("template repair references an unknown application")
      }
      try replayTemplateDeployments(record.deployments)
    case .objectDeployed(let record):
      let destination = try harness.object(byHash: record.destinationObjectID)
      guard let space = destination.container else {
        throw MikroKhorosError.persistence("deployment destination is not a container")
      }
      guard record.adapted == (record.requestedCoordinate != record.actualCoordinate) else {
        throw MikroKhorosError.persistence("deployment adaptation record is inconsistent")
      }
      try harness.place(
        instantiate(record.snapshot),
        at: record.actualCoordinate,
        in: space
      )
    case .objectStateChanged(
      let objectID, let adapterID, let adapterVersion, let state, let revision, let durability
    ):
      guard let object = harness.findObject(objectID) as? (MikroObject & RuntimeAdapterObject),
        object.runtimeAdapterID == adapterID,
        object.runtimeAdapterVersion == adapterVersion
      else {
        throw MikroKhorosError.persistence("object state event has no matching runtime adapter")
      }
      try object.restoreRuntimeAdapterState(state, revision: revision)
      object.restoreDurability(durability)
      if let workspace = object as? UserWorkspaceObject {
        try workspace.restoreProjectedTopology(harness: harness)
      }
    case .objectMoved(let objectID, let destinationID, let coordinate, let revision):
      guard let object = harness.findObject(objectID),
        let destination = harness.findObject(destinationID),
        let space = destination.container,
        revision > object.instanceRevision
      else { throw MikroKhorosError.persistence("object movement event is invalid") }
      try harness.moveObject(object, to: coordinate, in: space)
      object.setInstanceRevision(revision)
    case .externalEffectReceipt(let id, let objectID, let operation, let result, _):
      guard InventoryIdentity.isValid(id), harness.findObject(objectID) != nil,
        !operation.isEmpty, operation.count <= 128, result.count <= 512
      else { throw MikroKhorosError.persistence("external-effect receipt is invalid") }
    case .nestedInvocationReceipt(
      let rootID, let currentID, let sourceID, let targetID, let agentID,
      let function, let result, let depth
    ):
      guard InventoryIdentity.isValid(rootID), InventoryIdentity.isValid(currentID),
        rootID != currentID,
        harness.findObject(sourceID) != nil,
        harness.findObject(targetID) != nil,
        harness.findAgent(agentID) != nil,
        !function.isEmpty, function.count <= 128,
        result.count <= configuration.runtime.maximumActionCharacters,
        depth > 0, depth <= configuration.runtime.maximumObjectInvocationDepth
      else { throw MikroKhorosError.persistence("nested-invocation receipt is invalid") }
    case .objectsDeleted(let objectIDs):
      let deletedRootIDs = Set(objectIDs)
      for index in document.templateApplications.indices {
        document.templateApplications[index].markInactive(rootObjectIDs: deletedRootIDs)
      }
      for id in objectIDs {
        if let object = harness.findObject(id) {
          let affected = Set(([object] + object.walkContents()).map(\.hash))
          removeMerchantPrices(for: affected)
          listeners.subtract(affected)
          try harness.removeObject(object)
        }
      }
    case .inventoryUsingDataRemoved(let record):
      _ = try validateInventoryUsingCleanupRecord(record, allowDeletedSource: true)
      try applyInventoryUsingCleanup(record, appendEvent: false)
    case .listenerChanged(let objectID, let enabled):
      guard harness.findObject(objectID)?.lineage != nil else {
        throw MikroKhorosError.persistence("listener target is not an Inventory-backed object")
      }
      if enabled { listeners.insert(objectID) } else { listeners.remove(objectID) }
    case .objectReportDelivered(let report):
      guard report.worldID == harness.world.hash,
        listeners.contains(report.objectID),
        let object = harness.findObject(report.objectID) as? DeclarativeObject,
        object.lineage?.inventoryObjectID == report.inventoryObjectID,
        object.lineage?.inventoryRevision == report.inventoryRevision,
        object.lineage?.packageID == report.packageID,
        object.lineage?.packageVersion == report.packageVersion,
        let definition = object.packageManifest.management.reports.first(where: {
          $0.type == report.type
        }),
        report.title.count <= definition.maximumTitleCharacters,
        report.body.count <= definition.maximumBodyCharacters,
        try JSONEncoder().encode(report).count <= configuration.runtime.maximumReportBytes
      else { throw MikroKhorosError.persistence("object report failed lineage validation") }
      try validateReportPayload(report.payload, definition: definition)
      if let packageLimit = definition.maximumPayloadBytes {
        guard try JSONEncoder().encode(report.payload).count <= packageLimit else {
          throw MikroKhorosError.persistence(
            "object notification exceeds its declared payload limit")
        }
      }
      reports.append(report)
      if reports.count > configuration.runtime.maximumRetainedReports {
        reports.removeFirst(reports.count - configuration.runtime.maximumRetainedReports)
      }
    case .restockNotificationDelivered(let notification):
      guard InventoryIdentity.isValid(notification.id),
        notification.worldID == harness.world.hash,
        InventoryIdentity.isValid(notification.restockRuleID),
        InventoryIdentity.isValid(notification.inventoryObjectID),
        InventoryIdentity.isValid(notification.merchantID),
        notification.targetStock >= 0,
        notification.totalCap >= notification.targetStock,
        notification.totalCreated == notification.totalCap,
        notification.saleableStock >= 0,
        notification.saleableStock < notification.targetStock,
        !notification.title.isEmpty,
        notification.title.count <= 256,
        !notification.body.isEmpty,
        notification.body.count <= 4_096,
        try JSONEncoder().encode(notification).count <= configuration.runtime.maximumReportBytes,
        let rule = restockRules[notification.restockRuleID],
        rule.inventoryObjectID == notification.inventoryObjectID,
        rule.merchantID == notification.merchantID,
        rule.targetStock == notification.targetStock,
        rule.totalCap == notification.totalCap,
        rule.totalCreated == notification.totalCreated,
        rule.totalCreated == rule.totalCap,
        rule.exhaustionNotified,
        !replayedRestockNotificationIDs.contains(notification.id)
      else {
        throw MikroKhorosError.persistence(
          "restock exhaustion notification failed rule validation"
        )
      }
      guard let merchant = harness.findObject(notification.merchantID) as? MerchantObject else {
        throw MikroKhorosError.persistence(
          "restock exhaustion notification references an invalid merchant"
        )
      }
      let shop = try validateRestockMerchant(merchant)
      let currentSaleable = saleableStockCount(
        for: rule,
        merchant: merchant,
        shop: shop
      )
      let expected: RestockNotification
      if let captured = expectedExhaustionNotices.first, captured.restockRuleID == rule.id {
        expected = captured
        expectedExhaustionNotices.removeFirst()
      } else {
        expected = makeRestockNotification(
          id: notification.id,
          timestamp: notification.timestamp,
          rule: rule,
          merchant: merchant,
          saleableCount: currentSaleable
        )
      }
      guard notification == expected else {
        throw MikroKhorosError.persistence(
          "restock exhaustion notification content does not match the current merchant state"
        )
      }
      guard replayedRestockNotificationIDs.insert(notification.id).inserted else {
        throw MikroKhorosError.persistence(
          "duplicate restock exhaustion notification event identity"
        )
      }
      restockNotifications.append(notification)
      if restockNotifications.count > configuration.runtime.maximumRetainedReports {
        restockNotifications.removeFirst(
          restockNotifications.count - configuration.runtime.maximumRetainedReports
        )
      }
    case .restockRuleCreated(let rule):
      guard restockRules[rule.id] == nil else {
        throw MikroKhorosError.persistence("duplicate restock rule identity")
      }
      try validatePersistedRestockRule(
        rule,
        allowDeletedSource: true
      )
      restockRules[rule.id] = rule
      try restoreMerchantCatalog(for: rule)
    case .restockRuleUpdated(let rule):
      guard restockRules[rule.id] != nil else {
        throw MikroKhorosError.persistence("restock update references an unknown rule")
      }
      try validatePersistedRestockRule(rule)
      restockRules[rule.id] = rule
      try restoreMerchantCatalog(for: rule)
    case .restockRuleDeleted(let ruleID):
      // A source-binding mismatch deferred from a preceding create/update
      // cannot be discharged merely by deleting the rule.  A valid scope move
      // must carry an exact inventoryUsingDataRemoved event, which validates
      // the source lineage and consumes this deferred ID first.
      guard !deferredRestockRuleBindingChecks.contains(ruleID) else {
        throw MikroKhorosError.persistence(
          "restock deletion cannot discharge an unresolved source binding"
        )
      }
      guard restockRules.removeValue(forKey: ruleID) != nil else {
        throw MikroKhorosError.persistence("restock deletion references an unknown rule")
      }
    }
  }

  /// Compare every registered wallet, including those currently unowned.
  /// Compact turns have no custody records. Full location commitments are
  /// computed only on the path that can carry a signed transition.
  private func replayWalletOwners() throws -> [String: String?] {
    let index = try replayLocationIndex()
    var result: [String: String?] = [:]
    for registration in creditService.registrations {
      guard let location = index.location(for: registration.walletID) else {
        throw MikroKhorosError.persistence("a registered wallet has no replay location")
      }
      result.updateValue(location.owner?.agentID, forKey: registration.walletID)
    }
    return result
  }

  private func replayLocationIndex() throws -> ObjectLocationIndex {
    try ObjectLocationIndex(
      world: harness.world,
      registeredObjects: harness.objects,
      agents: harness.agents,
      maxDepth: try worldLocationIndexDepth(
        configuration.runtime.maximumObjectInvocationDepth
      )
    )
  }

  private func replayWalletLocations() throws -> [String: ReplayWalletLocation] {
    let index = try replayLocationIndex()
    var result: [String: ReplayWalletLocation] = [:]
    for registration in creditService.registrations {
      guard let location = index.location(for: registration.walletID) else {
        throw MikroKhorosError.persistence("a registered wallet has no replay location")
      }
      result[registration.walletID] = ReplayWalletLocation(
        ownerID: location.owner?.agentID,
        locationCommitment: try index.locationCommitment(for: registration.walletID)
      )
    }
    return result
  }

  private func recordReplayCustodyTransitions(
    before: [String: ReplayWalletLocation],
    after: [String: ReplayWalletLocation],
    operation: WorldOperationIdentity? = nil
  ) {
    for walletID in before.keys.sorted() {
      guard let old = before[walletID], let new = after[walletID], old.ownerID != new.ownerID else {
        continue
      }
      pendingReplayCustodyTransitions.append(
        ReplayCustodyTransition(
          walletID: walletID,
          oldOwner: old.ownerID,
          newOwner: new.ownerID,
          oldLocationCommitment: old.locationCommitment,
          newLocationCommitment: new.locationCommitment,
          operation: operation
        )
      )
    }
  }

  private func validateReplayCustodyBoundary(_ envelope: WorldOperationEnvelope) throws {
    let identity = WorldOperationIdentity(
      operationID: envelope.operationID,
      actionIndex: envelope.actionIndex
    )
    if let existing = replayedOperationEnvelopes[identity] {
      guard existing == envelope else {
        throw MikroKhorosError.persistence(
          "operation envelope identity has conflicting content"
        )
      }
      return
    }
    var signedTransitions: [ReplayCustodyTransition] = []
    for record in envelope.signedCreditRecords where record.unsigned.kind == .custodyChange {
      for custody in record.unsigned.custody {
        signedTransitions.append(
          ReplayCustodyTransition(
            walletID: custody.wallet,
            oldOwner: custody.oldOwner,
            newOwner: custody.newOwner,
            oldLocationCommitment: custody.oldLocationCommitment,
            newLocationCommitment: custody.newLocationCommitment,
            operation: envelope.actor == CreditActor.agent.rawValue ? identity : nil
          )
        )
      }
    }
    // A single `.actions` event may contain several indexed commands while
    // its envelopes follow as separate events. Consume only the custody
    // transitions carried by this envelope; later envelopes consume the
    // remaining transitions, and the final-load check rejects any orphan.
    for transition in signedTransitions {
      guard let pending = pendingReplayCustodyTransitions.first,
        pending == transition
      else {
        throw MikroKhorosError.persistence(
          "operation envelope custody commitments do not match the replayed graph boundary"
        )
      }
      pendingReplayCustodyTransitions.removeFirst()
    }
  }

  private func replayOperationEnvelope(_ envelope: WorldOperationEnvelope) throws {
    try envelope.validateForPersistence()
    guard envelope.worldID == harness.world.hash else {
      throw MikroKhorosError.persistence("operation envelope is invalid for this world")
    }
    let operation = WorldOperationIdentity(
      operationID: envelope.operationID,
      actionIndex: envelope.actionIndex
    )
    if let existing = replayedOperationEnvelopes[operation] {
      guard existing == envelope else {
        throw MikroKhorosError.persistence(
          "operation envelope identity has conflicting content"
        )
      }
      return
    }
    guard
      envelope.signedCreditRecords.allSatisfy({
        $0.unsigned.operationID == envelope.operationID
          && $0.unsigned.worldID == envelope.worldID
      })
    else {
      throw MikroKhorosError.persistence(
        "operation envelope credit records have a conflicting operation identity"
      )
    }
    for record in envelope.signedCreditRecords {
      try creditService.apply(record)
    }
    // The exact indexed envelope was checked in preapplyReplayEnvelope before
    // executing buy. Later actions in this turn can legitimately move the item
    // or change custody. Never reapply a claim after its successful pickup.
    if envelope.purchases.isEmpty || !preappliedReplayOperationEnvelopes.contains(operation) {
      guard try unreadRecords(for: envelope.signedCreditRecords) == envelope.unread else {
        throw MikroKhorosError.persistence(
          "operation envelope unread records conflict with their signed credit records"
        )
      }
      for purchase in envelope.purchases {
        try replayPurchaseMutation(purchase)
      }
    }
    for receipt in envelope.receipts where receipt.kind == "objective_acknowledgement" {
      guard replayedObjectiveAcknowledgements.contains(receipt.value) else {
        throw MikroKhorosError.persistence(
          "objective acknowledgement receipt is not bound to its durable event"
        )
      }
    }
    for receipt in envelope.receipts where receipt.kind == "messenger_acknowledgement" {
      guard replayedMessengerAcknowledgements.contains(receipt.value) else {
        throw MikroKhorosError.persistence(
          "messenger acknowledgement receipt is not bound to its durable event"
        )
      }
    }
    for receipt in envelope.receipts where receipt.kind == "human_inbox_acknowledgement" {
      guard replayedMessengerAcknowledgements.contains(receipt.value) else {
        throw MikroKhorosError.persistence(
          "human inbox acknowledgement receipt is not bound to its durable event"
        )
      }
    }
    preappliedReplayOperationEnvelopes.remove(operation)
    reconcileWalletBroadcastQueues(for: envelope.signedCreditRecords)
    for mutation in envelope.objectMutations {
      guard let object = harness.findObject(mutation.objectID) else {
        throw MikroKhorosError.persistence("operation envelope references an unknown object")
      }
      if let priorRevision = mutation.priorRevision {
        guard object.instanceRevision == priorRevision else {
          throw MikroKhorosError.persistence(
            "operation envelope object revision does not match the graph"
          )
        }
      }
      if let revision = mutation.nextRevision {
        guard revision >= object.instanceRevision else {
          throw MikroKhorosError.persistence("operation envelope object revision regressed")
        }
        object.setInstanceRevision(revision)
      }
    }
    for unread in envelope.unread {
      guard let wallet = harness.findObject(unread.sourceID) as? WalletObject,
        harness.findObject(wallet.hash) === wallet,
        creditService.registration(for: wallet.hash) != nil,
        unread.event.sourceID == wallet.hash,
        unread.event.sourceType == "wallet.object"
      else {
        throw MikroKhorosError.persistence("operation envelope unread record is invalid")
      }
      if let existing = wallet.unreadEvent(eventID: unread.eventID) {
        guard existing == unread.event else {
          throw MikroKhorosError.persistence(
            "operation envelope unread identity has conflicting content"
          )
        }
      } else {
        guard wallet.recordBroadcast(unread.event) else {
          throw MikroKhorosError.persistence("operation envelope unread event could not be applied")
        }
      }
      // The wallet queue is authoritative. A bearer-specific pending queue is
      // only a delivery cache; ownerless wallets intentionally remain queued
      // on the Wallet until a future bearer carries it.
      if let ownerID = creditService.custodyOwner(for: wallet.hash),
        let owner = harness.findAgent(ownerID), owner.aiProfile != nil,
        harness.isCarried(wallet, by: owner),
        !owner.pendingBroadcasts.contains(where: {
          $0.sourceID == unread.event.sourceID && $0.id == unread.event.id
        })
      {
        owner.pendingBroadcasts.append(unread.event)
      }
    }
    for acknowledgement in envelope.acknowledgements {
      guard let sourceObject = harness.findObject(acknowledgement.sourceID),
        let source = sourceObject as? BroadcastSource,
        let agent = harness.findAgent(acknowledgement.agentID),
        harness.isCarried(sourceObject, by: agent),
        let event = source.unreadEvent(eventID: acknowledgement.eventID)
      else {
        throw MikroKhorosError.persistence(
          "operation envelope acknowledgement target is invalid"
        )
      }
      if let wallet = sourceObject as? WalletObject {
        guard creditService.registration(for: wallet.hash) != nil,
          creditService.custodyOwner(for: wallet.hash) == agent.hash
        else {
          throw MikroKhorosError.persistence(
            "operation envelope wallet acknowledgement bearer is invalid"
          )
        }
      }
      _ = source.acknowledge(eventID: event.id)
      for queuedAgent in harness.agents {
        queuedAgent.pendingBroadcasts.removeAll {
          $0.sourceID == acknowledgement.sourceID && $0.id == acknowledgement.eventID
        }
      }
    }
    // Schema 9 stores signed effects in chain order, which can put a
    // transfer before an earlier unsigned action from the same response.
    // Restore the visible activity in action order without touching the
    // signed records, payloads, or the order in which effects are applied.
    let positions = operationIndex.positions(id: envelope.operationID)
    if positions.count == 1 {
      appendActivity(envelope.activity)
    } else if let first = positions.first,
      document.residentOperations[first].actionIndex == envelope.actionIndex
    {
      let ordered = positions.map { document.residentOperations[$0] }.sorted {
        $0.actionIndex < $1.actionIndex
      }
      for item in ordered { appendActivity(item.activity) }
    }
    replayedOperationEnvelopes[operation] = envelope
    document.credit = creditService.snapshot()
  }

  private func replayPurchaseMutation(_ purchase: WorldPurchaseMutation) throws {
    guard let record = creditService.chain.first(where: { $0.recordID == purchase.recordID }) else {
      throw MikroKhorosError.persistence(
        "operation envelope purchase record is unavailable"
      )
    }
    let buyer = try validatePurchasePayer(
      record: record,
      walletID: purchase.payerWalletID,
      buyerAgentID: purchase.buyerAgentID
    )
    guard let merchant = harness.findObject(purchase.merchantID) as? MerchantObject,
      let item = harness.findObject(purchase.itemID)
    else {
      throw MikroKhorosError.persistence(
        "operation envelope purchase graph conflicts with its signed identities"
      )
    }
    let merchantShop = try validateRestockMerchant(merchant)
    guard item.parentSpace?.owner === merchantShop,
      let price = merchant.prices[purchase.itemID],
      try MerchantObject.creditAmount(for: price).minorUnits
        == purchase.nominalAmount.minorUnits
    else {
      throw MikroKhorosError.persistence(
        "operation envelope purchase graph conflicts with its signed identities"
      )
    }
    let claim = ObjectLock(
      mode: .allowOnly,
      authority: .system,
      owner: merchant.hash,
      reason: "purchased_claim",
      allowedAgentIDs: [buyer.hash],
      clearsOnPickup: true
    )
    if item.lockInfo != claim {
      guard
        MerchantObject.isSaleableItem(
          item,
          in: merchantShop,
          merchantID: merchant.hash
        )
      else {
        throw MikroKhorosError.persistence(
          "operation envelope purchase claim conflicts with the item lock"
        )
      }
      try item.claimPickup(
        for: buyer.hash,
        authority: .system,
        owner: merchant.hash,
        reason: "purchased_claim",
        clearsOnPickup: true
      )
    }
    for replacement in purchase.replacements {
      guard let object = harness.findObject(replacement.objectID),
        let lineage = object.lineage,
        lineage.restockRuleID == replacement.restockRuleID,
        lineage.inventoryObjectID == replacement.inventoryObjectID,
        lineage.inventoryRevision == replacement.inventoryRevision,
        lineage.deploymentID == replacement.deploymentID,
        object.coordinate == replacement.coordinate,
        MerchantObject.isSaleableItem(object, in: merchantShop, merchantID: merchant.hash),
        let replacementPrice = merchant.prices[replacement.objectID],
        try MerchantObject.creditAmount(for: replacementPrice).minorUnits
          == replacement.price.minorUnits,
        let rule = restockRules[replacement.restockRuleID],
        rule.merchantID == merchant.hash,
        rule.inventoryObjectID == replacement.inventoryObjectID,
        let stock = rule.createdObjects.first(where: { $0.objectID == replacement.objectID }),
        rule.createdObjects.filter({ $0.objectID == replacement.objectID }).count == 1,
        try MerchantObject.creditAmount(for: stock.price).minorUnits
          == replacement.price.minorUnits,
        document.residentEvents.contains(where: { event in
          guard case .objectDeployed(let deployment) = event else { return false }
          return deployment.snapshot.objectID == replacement.objectID
            && deployment.snapshot.lineage == lineage
            && deployment.destinationObjectID == merchant.shopHash
            && deployment.actualCoordinate == replacement.coordinate
        })
      else {
        throw MikroKhorosError.persistence(
          "operation envelope purchase replacement conflicts with its durable restock transaction"
        )
      }
    }
  }

  private func validatePurchasePayer(
    record: SignedCreditRecord,
    walletID: String,
    buyerAgentID: String
  ) throws -> Agent {
    let index = try ObjectLocationIndex(
      world: harness.world,
      registeredObjects: harness.objects,
      agents: harness.agents,
      maxDepth: try worldLocationIndexDepth(
        configuration.runtime.maximumObjectInvocationDepth
      )
    )
    guard let buyer = harness.findAgent(buyerAgentID),
      let registration = creditService.registration(for: walletID),
      registration.walletID == walletID,
      registration.worldID == harness.world.hash,
      let wallet = harness.findObject(walletID) as? WalletObject,
      harness.findObject(wallet.hash) === wallet,
      index.location(for: walletID) != nil,
      index.currentOwner(of: walletID)?.agentID == buyerAgentID,
      creditService.custodyOwner(for: walletID) == buyerAgentID,
      let latestCustodyCommitment = creditService.custodyCommitment(for: walletID),
      !latestCustodyCommitment.isEmpty,
      record.unsigned.sourceWalletID == walletID,
      record.unsigned.sourceWalletOwner == buyerAgentID,
      record.unsigned.sourceWalletCustodyCommitment == latestCustodyCommitment
    else {
      throw MikroKhorosError.persistence(
        "operation envelope purchase payer conflicts with current Wallet custody"
      )
    }
    return buyer
  }

  private func restoreMerchantCatalog(for rule: RestockRule) throws {
    guard let merchant = harness.findObject(rule.merchantID) as? MerchantObject else {
      throw MikroKhorosError.persistence("restock rule merchant is unavailable")
    }
    let shop = try validateRestockMerchant(merchant)
    guard let space = shop.container else {
      throw MikroKhorosError.persistence("restock rule merchant shop is unavailable")
    }
    for stock in rule.createdObjects {
      guard let object = harness.findObject(stock.objectID),
        object.parentSpace === space,
        object.lineage?.restockRuleID == rule.id,
        object.lineage?.inventoryObjectID == rule.inventoryObjectID
      else { continue }
      let isAvailable = MerchantObject.isShopInventoryLock(
        object.lockInfo,
        merchantID: merchant.hash
      )
      let isReserved = MerchantObject.isPurchasedClaim(
        object.lockInfo,
        merchantID: merchant.hash
      )
      guard isAvailable || isReserved else { continue }
      try merchant.addPrice(stock.price, for: stock.objectID)
    }
  }

  private func validatePersistedRestockRule(
    _ rule: RestockRule,
    allowDeletedSource: Bool = false
  ) throws {
    guard InventoryIdentity.isValid(rule.id),
      InventoryIdentity.isValid(rule.inventoryObjectID),
      InventoryIdentity.isValid(rule.merchantID),
      (try? MerchantObject.creditAmount(for: rule.price)) != nil,
      rule.targetStock >= 0,
      rule.totalCap >= rule.targetStock,
      rule.totalCreated <= rule.totalCap,
      Set(rule.createdObjectIDs).count == rule.createdObjectIDs.count,
      rule.createdObjects.allSatisfy({
        InventoryIdentity.isValid($0.objectID)
          && (try? MerchantObject.creditAmount(for: $0.price)) != nil
      })
    else {
      throw MikroKhorosError.persistence("world contains an invalid restock rule")
    }
    guard let inventory else {
      throw MikroKhorosError.persistence(
        "a persisted restock rule requires its retained Inventory source"
      )
    }
    let source = try inventory.resolve(rule.inventoryObjectID, includeDeleted: true)
    let package = try inventory.validatedPackage(contentHash: source.packageHash)
    guard package.manifest.id == source.packageID,
      package.manifest.version == source.packageVersion
    else {
      throw MikroKhorosError.persistence(
        "a persisted restock rule source package identity is invalid"
      )
    }
    let bindingMatches =
      source.isFork
      && source.worldBinding?.worldID == harness.world.hash
      && !source.deleted
    let legacyGeneralSource =
      source.worldBinding == nil
      && source.forkProvenance == nil
      && !source.deleted
    if !bindingMatches && !legacyGeneralSource {
      guard harness.isReplayingWorldEvents else {
        throw MikroKhorosError.persistence(
          "a persisted restock rule source is not bound to this world"
        )
      }
      deferredRestockRuleBindingChecks.insert(rule.id)
    }
    if source.deleted && !allowDeletedSource && !harness.isReplayingWorldEvents {
      throw MikroKhorosError.persistence(
        "a persisted restock rule source is not bound to this world"
      )
    }
    guard let merchant = harness.findObject(rule.merchantID) as? MerchantObject else {
      throw MikroKhorosError.persistence("a persisted restock rule merchant shop is invalid")
    }
    let shop = try validateRestockMerchant(merchant)
    guard let space = shop.container else {
      throw MikroKhorosError.persistence("a persisted restock rule merchant shop is invalid")
    }
    let saleable = saleableStockCount(for: rule, merchant: merchant, shop: shop)
    if rule.exhaustionNotified {
      guard rule.totalCreated == rule.totalCap else {
        throw MikroKhorosError.persistence("stock exhaustion requires the lifetime cap")
      }
      if saleable >= rule.targetStock {
        // Only the flag can change while an otherwise full shelf awaits
        // its own sale. Creation, administrative edits and final validation
        // must always agree with the currently materialized inventory.
        guard harness.isReplayingWorldEvents, let index = replayEventIndex,
          document.residentEvents.indices.contains(index),
          case .restockRuleUpdated(let update) = document.residentEvents[index],
          update == rule, rule.enabled, rule.targetStock > 0,
          var previous = restockRules[rule.id],
          !previous.exhaustionNotified || pendingExhaustionSales[rule.id] == rule
        else {
          throw MikroKhorosError.persistence(
            "a persisted restock rule has an inconsistent exhaustion notification state"
          )
        }
        previous.exhaustionNotified = true
        guard previous == rule else {
          throw MikroKhorosError.persistence("a pending sale changed its stock configuration")
        }
        pendingExhaustionSales[rule.id] = rule
      }
    }
    // A historical rule event can only authenticate deployments that have
    // already appeared in the journal.  Once replay is complete, use the
    // complete journal for the final bidirectional history check.
    let validationEvents =
      replayEventIndex.map {
        Array(document.residentEvents.prefix($0 + 1))
      } ?? document.residentEvents
    let deploymentHistory = validationEvents.compactMap { event -> ObjectDeploymentRecord? in
      guard case .objectDeployed(let deployment) = event else { return nil }
      return deployment
    }
    let ruleHistory = validationEvents.compactMap { event -> RestockRule? in
      switch event {
      case .restockRuleCreated(let historicalRule), .restockRuleUpdated(let historicalRule):
        return historicalRule
      default:
        return nil
      }
    }
    // Authenticate the history in both directions.  Checking only that each
    // RestockStockRecord has a matching deployment lets an attacker append
    // extra `.objectDeployed` events for the same rule (or leave a concrete
    // saleable object outside createdObjects).  The durable rule's stock set
    // and the event journal must be an exact one-to-one projection.
    let ruleDeployments = deploymentHistory.filter { deployment in
      deployment.snapshot.lineage.restockRuleID == rule.id
    }
    let createdIDs = Set(rule.createdObjectIDs)
    let deploymentCounts = Dictionary(
      ruleDeployments.map { ($0.snapshot.objectID, 1) },
      uniquingKeysWith: +
    )
    guard
      ruleDeployments.allSatisfy({
        $0.snapshot.lineage.inventoryObjectID == rule.inventoryObjectID
      }),
      ruleDeployments.count == createdIDs.count,
      Set(ruleDeployments.map { $0.snapshot.objectID }) == createdIDs,
      deploymentCounts.values.allSatisfy({ $0 == 1 })
    else {
      throw MikroKhorosError.persistence(
        "a persisted restock rule has an unauthenticated deployment history"
      )
    }
    for stock in rule.createdObjects {
      guard
        let deployment = ruleDeployments.first(where: {
          $0.snapshot.objectID == stock.objectID
        }),
        deployment.destinationObjectID == merchant.shopHash,
        deployment.snapshot.lineage.restockRuleID == rule.id,
        deployment.snapshot.lineage.inventoryObjectID == rule.inventoryObjectID,
        deployment.snapshot.lineage.packageID == source.packageID,
        deployment.snapshot.lineage.packageVersion == source.packageVersion,
        deployment.snapshot.lineage.packageHash == source.packageHash,
        deployment.snapshot.lineage.inventoryRevision > 0,
        deployment.snapshot.lineage.inventoryRevision
          <= inventory.effectiveRevision(of: source),
        ruleHistory.contains(where: {
          $0.id == rule.id && $0.createdObjects.contains(stock)
        })
      else {
        throw MikroKhorosError.persistence(
          "a persisted restock stock record has no authenticated deployment history"
        )
      }
      guard let object = harness.findObject(stock.objectID) else { continue }
      guard object.lineage?.restockRuleID == rule.id,
        object.lineage?.inventoryObjectID == rule.inventoryObjectID,
        object.lineage?.packageID == source.packageID,
        object.lineage?.packageVersion == source.packageVersion,
        object.lineage?.packageHash == source.packageHash,
        (object.lineage?.inventoryRevision ?? 0) > 0,
        object.lineage?.inventoryRevision == deployment.snapshot.lineage.inventoryRevision
      else {
        throw MikroKhorosError.persistence(
          "a persisted restock stock record does not match its merchant lineage"
        )
      }
      // A historical stock object may have been purchased and picked up. It
      // remains in the world graph (and in createdObjects) but is no longer a
      // member of the merchant shop, so only validate shop-lock state while it
      // is still physically there.
      guard object.parentSpace === space else { continue }
      let lock = object.lockInfo
      let validAvailable = MerchantObject.isShopInventoryLock(
        lock,
        merchantID: merchant.hash
      )
      let validReserved = MerchantObject.isPurchasedClaim(
        lock,
        merchantID: merchant.hash
      )
      guard validAvailable || validReserved else {
        throw MikroKhorosError.persistence(
          "a persisted restock stock record has an invalid shop lock"
        )
      }
    }
  }

  private func removeMerchantPrices(for objectIDs: Set<String>) {
    for merchant in harness.objects.compactMap({ $0 as? MerchantObject }) {
      for id in objectIDs { merchant.removePrice(for: id) }
    }
  }

  private func validateReportPayload(
    _ payload: JSONValue,
    definition: ObjectReportDefinition
  ) throws {
    guard !definition.payload.isEmpty else { return }
    guard case .object(let values) = payload,
      Set(values.keys) == Set(definition.payload.keys)
    else {
      throw MikroKhorosError.runtime(
        "object.report_contract_invalid",
        "the report payload does not match its declared fields"
      )
    }
    for (key, type) in definition.payload {
      let value = values[key]!
      let valid: Bool
      switch (type, value) {
      case (.text, .string), (.choice, .string), (.url, .string), (.path, .string):
        valid = true
      case (.integer, .number(let number)):
        valid = number.isFinite && number.rounded() == number
      case (.decimal, .number(let number)):
        valid = number.isFinite
      case (.boolean, .bool):
        valid = true
      case (.secret, _):
        valid = false
      default:
        valid = false
      }
      guard valid else {
        throw MikroKhorosError.runtime(
          "object.report_contract_invalid",
          "a report payload field does not match its declared type",
          details: ["field": key, "type": type.rawValue]
        )
      }
    }
  }

  private func registerNewAgentWallet(_ agent: Agent) throws {
    guard creditService.registration(for: agent.wallet.hash) == nil else {
      throw MikroKhorosError.persistence(
        "a newly registered agent already has a wallet registration"
      )
    }
    let index = try ObjectLocationIndex(
      world: harness.world,
      registeredObjects: harness.objects,
      agents: harness.agents,
      maxDepth: try worldLocationIndexDepth(
        configuration.runtime.maximumObjectInvocationDepth
      )
    )
    _ = try creditService.register(
      walletID: agent.wallet.hash,
      agentID: agent.hash,
      backpackID: agent.backpack.hash,
      locationCommitment: try index.locationCommitment(for: agent.wallet.hash),
      actor: .system
    )
  }

  private func creditRecords(
    after chain: [SignedCreditRecord],
    comparedTo previous: [SignedCreditRecord]
  ) throws -> [SignedCreditRecord] {
    if chain == previous { return [] }
    guard chain.count >= previous.count,
      chain.starts(with: previous)
    else {
      throw MikroKhorosError.persistence("credit chain changed outside the current operation")
    }
    return Array(chain.dropFirst(previous.count))
  }

  /// Build the bounded model-facing projection for signed financial records.
  /// The signed record remains the accounting authority; this allowlisted
  /// event is only a durable notification carried by the exact native Wallet.
  private func walletModesByRecordID() throws -> [String: [String: WalletMode]] {
    var current: [String: WalletMode] = [:]
    var result: [String: [String: WalletMode]] = [:]
    for record in creditService.chain {
      var modes: [String: WalletMode] = [:]
      for walletID in record.unsigned.accounts {
        switch record.unsigned.kind {
        case .registration:
          guard current[walletID] == nil else {
            throw MikroKhorosError.persistence("wallet mode history repeats a registration")
          }
          current[walletID] = record.unsigned.mode
        case .modeChange:
          guard current[walletID] != nil else {
            throw MikroKhorosError.persistence("wallet mode history has an unknown wallet")
          }
          current[walletID] = record.unsigned.mode
        default:
          guard current[walletID] != nil else {
            throw MikroKhorosError.persistence("wallet mode history has an unknown wallet")
          }
        }
        modes[walletID] = current[walletID]
      }
      result[record.recordID] = modes
    }
    return result
  }

  private struct PurchaseCheckpoint {
    let record: SignedCreditRecord
    let unread: [WorldUnreadRecord]
    let mutations: [WorldPurchaseMutation]
    let receipts: [WorldOperationReceipt]
  }

  private final class TurnPurchases {
    var entries: [String: Result<PurchaseCheckpoint, Error>] = [:]
  }

  /// Capture the exact graph, custody and restock checks at the purchase boundary.
  /// The session is synchronous while applying actions. Defer any validation error
  /// to the enclosing persistence transaction so a partial turn cannot be saved.
  private func capturePurchases(in session: AgentSession, operationID: String) -> TurnPurchases {
    let purchases = TurnPurchases()
    session.recordPurchase = { [weak self] record, action in
      guard let self, record.unsigned.operationID == operationID else { return }
      purchases.entries[record.recordID] = Result {
        guard let arguments = persistedPurchaseActionArguments(action),
          record.unsigned.sourceWalletID == arguments.walletID,
          record.unsigned.causalItemIDs.first?.hasPrefix(arguments.itemSelector) == true
        else {
          throw MikroKhorosError.persistence("purchase does not match the executing buy command")
        }
        let unread = try self.unreadRecords(for: [record])
        let components = try self.purchaseEnvelopeComponents(for: [record], unread: unread)
        return PurchaseCheckpoint(
          record: record, unread: unread, mutations: components.mutations,
          receipts: components.receipts
        )
      }
    }
    return purchases
  }

  private func purchaseEnvelopeComponents(
    for records: [SignedCreditRecord],
    unread: [WorldUnreadRecord]
  ) throws -> (mutations: [WorldPurchaseMutation], receipts: [WorldOperationReceipt]) {
    var mutations: [WorldPurchaseMutation] = []
    var receipts: [WorldOperationReceipt] = []
    for record in records where record.unsigned.kind == .purchase {
      guard let payerWalletID = record.unsigned.sourceWalletID,
        let buyerAgentID = record.unsigned.sourceWalletOwner
      else {
        throw MikroKhorosError.persistence(
          "committed purchase has no signed payer custody"
        )
      }
      _ = try validatePurchasePayer(
        record: record,
        walletID: payerWalletID,
        buyerAgentID: buyerAgentID
      )
      guard
        record.unsigned.causalMerchantIDs.count == 1,
        let merchantID = record.unsigned.causalMerchantIDs.first,
        let merchant = harness.findObject(merchantID) as? MerchantObject,
        record.unsigned.causalItemIDs.count == 1,
        let itemID = record.unsigned.causalItemIDs.first,
        let item = harness.findObject(itemID),
        let nominalAmount = record.unsigned.nominalPurchaseAmount,
        let appliedAmount = record.unsigned.appliedPurchaseAmount,
        let itemPrice = merchant.prices[itemID],
        try MerchantObject.creditAmount(for: itemPrice).minorUnits == nominalAmount.minorUnits,
        item.parentSpace?.owner.hash == merchant.shopHash,
        item.lockInfo
          == ObjectLock(
            mode: .allowOnly,
            authority: .system,
            owner: merchantID,
            reason: "purchased_claim",
            allowedAgentIDs: [buyerAgentID],
            clearsOnPickup: true
          )
      else {
        throw MikroKhorosError.persistence(
          "committed purchase state conflicts with its signed credit record"
        )
      }
      let replacementIDs = record.unsigned.causalObjectIDs.filter {
        $0 != payerWalletID && $0 != itemID
      }
      if !replacementIDs.isEmpty || item.lineage?.restockRuleID != nil {
        _ = try validateRestockMerchant(merchant)
      }
      guard Set(replacementIDs).count == replacementIDs.count else {
        throw MikroKhorosError.persistence(
          "committed purchase contains duplicate signed replacements"
        )
      }
      var replacementMutations: [WorldPurchaseRestockMutation] = []
      for replacementID in replacementIDs {
        guard let replacement = harness.findObject(replacementID),
          let lineage = replacement.lineage,
          let restockRuleID = lineage.restockRuleID,
          let coordinate = replacement.coordinate,
          replacement.parentSpace?.owner.hash == merchant.shopHash,
          replacement.lockInfo
            == ObjectLock(
              authority: .system,
              owner: merchantID,
              reason: "shop_inventory"
            ),
          let rule = restockRules[restockRuleID],
          rule.merchantID == merchantID,
          rule.inventoryObjectID == lineage.inventoryObjectID,
          let stock = rule.createdObjects.first(where: { $0.objectID == replacementID }),
          rule.createdObjects.filter({ $0.objectID == replacementID }).count == 1,
          merchant.prices[replacementID] == stock.price,
          let deployment = document.residentEvents.compactMap({ event -> ObjectDeploymentRecord? in
            guard case .objectDeployed(let deployment) = event,
              deployment.snapshot.objectID == replacementID
            else { return nil }
            return deployment
          }).last,
          deployment.destinationObjectID == merchant.shopHash,
          deployment.actualCoordinate == coordinate,
          deployment.snapshot.lineage == lineage
        else {
          throw MikroKhorosError.persistence(
            "committed purchase replacement conflicts with its Inventory transaction"
          )
        }
        let replacementAmount = try MerchantObject.creditAmount(for: stock.price)
        replacementMutations.append(
          WorldPurchaseRestockMutation(
            objectID: replacementID,
            restockRuleID: restockRuleID,
            inventoryObjectID: lineage.inventoryObjectID,
            inventoryRevision: lineage.inventoryRevision,
            deploymentID: lineage.deploymentID,
            coordinate: coordinate,
            price: try CreditBalance(minorUnits: replacementAmount.minorUnits)
          ))
      }
      guard
        let unreadRecord = unread.first(where: {
          $0.sourceID == payerWalletID && $0.timestamp == record.unsigned.time
        }),
        unread.filter({
          $0.sourceID == payerWalletID && $0.timestamp == record.unsigned.time
        }).count == 1
      else {
        throw MikroKhorosError.persistence(
          "committed purchase has no unique payer notification"
        )
      }
      let receiptID = WorldOperationEnvelope.purchaseReceiptID(for: record.recordID)
      mutations.append(
        WorldPurchaseMutation(
          recordID: record.recordID,
          payerWalletID: payerWalletID,
          buyerAgentID: buyerAgentID,
          merchantID: merchantID,
          itemID: itemID,
          nominalAmount: nominalAmount,
          appliedAmount: appliedAmount,
          replacements: replacementMutations,
          receiptID: receiptID,
          unreadEventID: unreadRecord.eventID
        )
      )
      receipts.append(
        WorldOperationReceipt(
          id: receiptID,
          kind: "merchant_purchase",
          value: record.recordID
        )
      )
    }
    return (mutations, receipts)
  }

  private func unreadRecords(
    for records: [SignedCreditRecord]
  ) throws -> [WorldUnreadRecord] {
    guard !records.isEmpty else { return [] }
    let modesByRecordID = try walletModesByRecordID()
    var result: [WorldUnreadRecord] = []
    for record in records {
      switch record.unsigned.kind {
      case .deposit, .deduction, .transfer, .purchase, .modeChange:
        break
      case .registration, .custodyChange:
        continue
      }
      for (index, walletID) in record.unsigned.accounts.enumerated() {
        guard let wallet = harness.findObject(walletID) as? WalletObject,
          harness.findObject(walletID) === wallet,
          creditService.registration(for: walletID) != nil
        else {
          throw MikroKhorosError.persistence(
            "a signed financial record targets a non-native registered wallet"
          )
        }
        let transactionID = PromptSafety.yamlScalar(
          record.unsigned.transactionID,
          limit: 256
        )
        let kind = PromptSafety.yamlScalar(record.unsigned.kind.rawValue, limit: 32)
        let timestamp = PromptSafety.yamlScalar(
          ISO8601DateFormatter().string(from: record.unsigned.time),
          limit: 64
        )
        let finiteShadowBalance = PromptSafety.yamlScalar(
          record.unsigned.postBalances[index].decimalText,
          limit: 64
        )
        guard let walletMode = modesByRecordID[record.recordID]?[walletID] else {
          throw MikroKhorosError.persistence("wallet notification mode history is unavailable")
        }
        let mode = PromptSafety.yamlScalar(walletMode.rawValue, limit: 32)
        let signedDelta = PromptSafety.yamlScalar(
          record.unsigned.amounts[index].decimalText,
          limit: 64
        )
        var fields = [
          "wallet_id: \(PromptSafety.yamlScalar(walletID, limit: 128))",
          "transaction_id: \(transactionID)",
          "kind: \(kind)",
          "timestamp: \(timestamp)",
          "resulting_shadow_balance: \(finiteShadowBalance)",
          "mode: \(mode)",
          "signed_delta: \(signedDelta)",
        ]
        if let nominal = record.unsigned.nominalPurchaseAmount {
          fields.append(
            "nominal_amount: \(PromptSafety.yamlScalar(nominal.decimalText, limit: 64))"
          )
        }
        if let applied = record.unsigned.appliedPurchaseAmount {
          fields.append(
            "applied_amount: \(PromptSafety.yamlScalar(applied.decimalText, limit: 64))"
          )
        }
        // `note` is optional in the model allowlist. A valid signed note may
        // be 256 characters and YAML escaping can expand it further, so omit
        // only that optional field when the bounded event would overflow.
        // Mandatory accounting fields remain deterministic and are always
        // present; notification projection can never reject an already-signed
        // credit record after the ledger has committed it.
        // WalletObject's durable native queue uses the shared broadcast bound.
        // Keep the required signed projection labels while avoiding optional
        // presentation whitespace that would push a purchase over that cap.
        let baseBody = fields.joined(separator: ";")
        var body = baseBody
        if !record.unsigned.note.isEmpty {
          let note = PromptSafety.yamlScalar(
            record.unsigned.note,
            limit: UnsignedCreditRecord.maxNoteLength
          )
          let withNote = baseBody + "; note: \(note)"
          if withNote.count <= AgentBroadcastEvent.maximumBodyCharacters {
            body = withNote
          }
        }
        guard body.count <= AgentBroadcastEvent.maximumBodyCharacters else {
          throw MikroKhorosError.persistence(
            "wallet notification mandatory fields exceed the model event limit"
          )
        }
        // Keep the event identity opaque and bounded even when a valid caller
        // supplies a long transaction identifier. The digest is derived only
        // from the stable transaction/action/account coordinates; it is not a
        // ledger record hash and is never surfaced in the event body.
        let eventSeed =
          "\(record.unsigned.transactionID)\u{0}\(record.unsigned.actionIndex)\u{0}\(walletID)\u{0}\(index)"
        let eventID = "credit-\(String(SHA256Digest.hex(Data(eventSeed.utf8)).prefix(48)))"
        let event = AgentBroadcastEvent(
          id: eventID,
          timestamp: record.unsigned.time,
          sourceID: walletID,
          sourceType: "wallet.object",
          title: "Wallet credit update",
          body: body
        )
        result.append(
          WorldUnreadRecord(
            agentID: creditService.custodyOwner(for: walletID),
            event: event
          )
        )
      }
    }
    return result
  }

  private func actionActivity(
    operationID: String,
    agentID: String,
    turn: AgentTurn
  ) -> [ActivityRecord] {
    turn.results.map { result in
      let operation: String
      if let command = result.command,
        let head = command.split(whereSeparator: { $0.isWhitespace }).first,
        AgentActionKind(rawValue: head.lowercased()) != nil
      {
        operation = head.lowercased()
      } else {
        operation = "action"
      }
      let suffix = result.index > 0 ? "-\(result.index)" : ""
      return ActivityRecord(
        id: "\(operationID)-activity\(suffix)",
        timestamp: harness.runtimeDate(),
        agentID: agentID,
        operation: operation,
        success: result.status == .success,
        code: result.error?.code
      )
    }
  }

  private func activityActionIndex(
    _ record: ActivityRecord,
    operationID: String
  ) -> UInt64? {
    let prefix = "\(operationID)-activity"
    guard record.id == prefix || record.id.hasPrefix(prefix + "-") else { return nil }
    guard record.id != prefix else { return 0 }
    let suffix = String(record.id.dropFirst(prefix.count + 1))
    guard let resultIndex = UInt64(suffix), resultIndex > 0 else { return nil }
    // AgentActionResult.index is one-based, while credit envelopes are
    // explicitly zero-based.
    return resultIndex - 1
  }

  private func appendActivity(_ records: [ActivityRecord]) {
    activityWindow.append(records)
  }

  private func appendCreditOperation(
    records: [SignedCreditRecord],
    actor: String,
    operationID: String? = nil,
    actionIndex: UInt64 = 0,
    purchases: TurnPurchases? = nil,
    acknowledgements: [WorldUnreadAcknowledgement] = [],
    activity: [ActivityRecord] = []
  ) throws {
    guard !records.isEmpty || !acknowledgements.isEmpty || !activity.isEmpty else { return }

    // A single agent turn may perform more than one purchase. CreditService
    // gives each financial mutation its own operation identity, so preserve
    // the signed-chain order while emitting one envelope per contiguous
    // operation. Interleaving records from one identity would make replay
    // ambiguous and is rejected instead of silently reordering the chain.
    var groups: [[SignedCreditRecord]] = []
    var currentOperation: WorldOperationIdentity?
    var closedOperations = Set<WorldOperationIdentity>()
    for record in records {
      guard record.unsigned.worldID == harness.world.hash else {
        throw MikroKhorosError.persistence(
          "credit record belongs to a different world"
        )
      }
      let operationID = record.unsigned.operationID
      let operation = WorldOperationIdentity(
        operationID: operationID,
        actionIndex: record.unsigned.actionIndex
      )
      if operation != currentOperation {
        if let currentOperation { closedOperations.insert(currentOperation) }
        guard !closedOperations.contains(operation) else {
          throw MikroKhorosError.persistence(
            "credit records for one operation are not contiguous in the signed chain"
          )
        }
        groups.append([])
        currentOperation = operation
      }
      groups[groups.count - 1].append(record)
    }

    var envelopes: [WorldOperationEnvelope] = []
    var assignedActivity = Set<Int>()
    for (offset, group) in groups.enumerated() {
      let groupOperation = WorldOperationIdentity(
        operationID: group[0].unsigned.operationID,
        actionIndex: group[0].unsigned.actionIndex
      )
      var groupActivity: [ActivityRecord] = []
      for (activityOffset, record) in activity.enumerated() {
        guard
          let activityIndex = activityActionIndex(
            record,
            operationID: groupOperation.operationID
          )
        else {
          // Preserve an activity record with an unrecognised generated id in
          // the first envelope rather than silently discarding audit data.
          if offset == 0, assignedActivity.insert(activityOffset).inserted {
            groupActivity.append(record)
          }
          continue
        }
        if activityIndex == groupOperation.actionIndex,
          assignedActivity.insert(activityOffset).inserted
        {
          groupActivity.append(record)
        }
      }
      let purchase: PurchaseCheckpoint?
      if group.contains(where: { $0.unsigned.kind == .purchase }) {
        guard group.count == 1,
          let checkpoint = try purchases?.entries[group[0].recordID]?.get(),
          checkpoint.record == group[0]
        else {
          throw MikroKhorosError.persistence("missing or conflicting purchase checkpoint")
        }
        purchase = checkpoint
      } else {
        purchase = nil
      }
      let groupUnread = try purchase?.unread ?? unreadRecords(for: group)
      envelopes.append(
        WorldOperationEnvelope(
          operationID: group[0].unsigned.operationID,
          worldID: harness.world.hash,
          actor: actor,
          timestamp: group[0].unsigned.time,
          actionIndex: group[0].unsigned.actionIndex,
          signedCreditRecords: group,
          purchases: purchase?.mutations ?? [],
          receipts: purchase?.receipts ?? [],
          unread: groupUnread,
          acknowledgements: offset == 0 ? acknowledgements : [],
          activity: groupActivity
        )
      )
    }
    let fallbackActivityOperationID = operationID ?? groups.first?.first?.unsigned.operationID
    if !activity.isEmpty, let fallbackActivityOperationID {
      var orphanActivity: [UInt64: [ActivityRecord]] = [:]
      for (offset, record) in activity.enumerated() where !assignedActivity.contains(offset) {
        let index =
          activityActionIndex(
            record,
            operationID: fallbackActivityOperationID
          ) ?? actionIndex
        orphanActivity[index, default: []].append(record)
      }
      for index in orphanActivity.keys.sorted() {
        guard let recordsForIndex = orphanActivity[index], !recordsForIndex.isEmpty else {
          continue
        }
        envelopes.append(
          WorldOperationEnvelope(
            operationID: fallbackActivityOperationID,
            worldID: harness.world.hash,
            actor: actor,
            timestamp: recordsForIndex[0].timestamp,
            actionIndex: index,
            activity: recordsForIndex
          )
        )
      }
    }
    if records.isEmpty {
      guard let operationID else {
        throw MikroKhorosError.persistence(
          "an acknowledgement envelope requires an operation identity"
        )
      }
      if envelopes.isEmpty {
        envelopes = [
          WorldOperationEnvelope(
            operationID: operationID,
            worldID: harness.world.hash,
            actor: actor,
            timestamp: activity.first?.timestamp ?? harness.runtimeDate(),
            actionIndex: actionIndex,
            acknowledgements: acknowledgements,
            activity: activity
          )
        ]
      } else {
        envelopes[0] = WorldOperationEnvelope(
          operationID: envelopes[0].operationID,
          worldID: envelopes[0].worldID,
          actor: envelopes[0].actor,
          timestamp: envelopes[0].timestamp,
          actionIndex: envelopes[0].actionIndex,
          signedCreditRecords: envelopes[0].signedCreditRecords,
          purchases: envelopes[0].purchases,
          objectMutations: envelopes[0].objectMutations,
          receipts: envelopes[0].receipts,
          unread: envelopes[0].unread,
          acknowledgements: acknowledgements,
          activity: envelopes[0].activity,
          idempotencyKey: envelopes[0].idempotencyKey
        )
      }
    }
    for envelope in envelopes { try envelope.validateForPersistence() }
    for envelope in envelopes {
      for unread in envelope.unread {
        guard let wallet = harness.findObject(unread.sourceID) as? WalletObject,
          harness.findObject(wallet.hash) === wallet
        else {
          throw MikroKhorosError.persistence(
            "operation envelope unread record targets a non-native wallet"
          )
        }
        if let existing = wallet.unreadEvent(eventID: unread.eventID) {
          guard existing == unread.event else {
            throw MikroKhorosError.persistence(
              "wallet notification identity has conflicting content"
            )
          }
        }
      }
    }
    for envelope in envelopes {
      guard !archivedOperations.contains(envelope.operationID) else {
        throw MikroKhorosError.persistence("operation identity belongs to a sealed turn")
      }
      if let index = operationIndex.position(
        id: envelope.operationID, action: envelope.actionIndex
      ) {
        guard document.residentOperations[index] == envelope else {
          throw MikroKhorosError.persistence(
            "credit operation identity has a conflicting envelope"
          )
        }
      }
    }
    // All identity/content checks complete before changing any Wallet queue.
    // This keeps a conflicting operation from publishing a partial native
    // notification when document mutation is rejected.
    reconcileWalletBroadcastQueues(
      for: envelopes.flatMap { $0.signedCreditRecords }
    )
    for envelope in envelopes {
      for unread in envelope.unread {
        guard let wallet = harness.findObject(unread.sourceID) as? WalletObject,
          wallet.unreadEvent(eventID: unread.eventID) != nil
            || wallet.recordBroadcast(unread.event)
        else {
          throw MikroKhorosError.persistence("wallet notification could not be recorded")
        }
        if let ownerID = creditService.custodyOwner(for: wallet.hash),
          let owner = harness.findAgent(ownerID), owner.aiProfile != nil,
          harness.isCarried(wallet, by: owner),
          !owner.pendingBroadcasts.contains(where: {
            $0.sourceID == unread.sourceID && $0.id == unread.eventID
          })
        {
          owner.pendingBroadcasts.append(unread.event)
        }
      }
    }
    for envelope in envelopes {
      guard operationIndex.insert(envelope, at: document.residentOperations.count) else { continue }
      document.residentOperations.append(envelope)
      document.residentEvents.append(.operationEnvelope(envelope))
    }
  }

  /// A pending agent queue is only a delivery cache.  A signed custody change
  /// can invalidate the old bearer's cache while the Wallet's own unread queue
  /// remains authoritative, so drop stale copies before re-queuing for the new
  /// bearer below (or leaving the event ownerless on the Wallet).
  private func reconcileWalletBroadcastQueues(
    for records: [SignedCreditRecord]
  ) {
    let walletIDs = Set(
      records
        .filter { $0.unsigned.kind == .custodyChange }
        .flatMap { $0.unsigned.custody.map(\.wallet) }
    )
    guard !walletIDs.isEmpty else { return }
    for agent in harness.agents {
      agent.pendingBroadcasts.removeAll { walletIDs.contains($0.sourceID) }
    }
  }

  /// Every agent financial envelope is an effect checkpoint for one exact
  /// command in the unsigned action journal. The signed envelope remains the
  /// accounting authority, but a persisted world must not be able to remove,
  /// shrink, or reorder the command journal and still replay the debit.
  private func validatePersistedAgentActionBindings() throws {
    var actionEvents:
      [String: (
        eventIndex: Int,
        agentID: String,
        commands: [String],
        actionIndexes: [UInt64]
      )] = [:]
    var envelopeEventIndexes: [WorldOperationIdentity: [Int]] = [:]
    var seenEventIdentities = Set<WorldOperationIdentity>()
    var seenOperationIdentities = Set<WorldOperationIdentity>()

    for (index, event) in document.residentEvents.enumerated() {
      switch event {
      case .actions(
        let operationID, let agentID, let commands, let actionIndexes, _, _, _
      ):
        guard actionEvents[operationID] == nil else {
          throw MikroKhorosError.persistence(
            "the world contains duplicate action journals for one operation"
          )
        }
        guard actionIndexes.count == commands.count,
          zip(actionIndexes, actionIndexes.dropFirst()).allSatisfy({ $0 < $1 })
        else {
          throw MikroKhorosError.persistence(
            "an action event has missing, duplicate, or reordered action indexes"
          )
        }
        actionEvents[operationID] = (
          eventIndex: index,
          agentID: agentID,
          commands: commands,
          actionIndexes: actionIndexes
        )
      case .operationEnvelope(let envelope):
        let identity = WorldOperationIdentity(
          operationID: envelope.operationID,
          actionIndex: envelope.actionIndex
        )
        guard seenEventIdentities.insert(identity).inserted else {
          throw MikroKhorosError.persistence(
            "the world contains duplicate operation envelopes"
          )
        }
        envelopeEventIndexes[identity, default: []].append(index)
      default:
        continue
      }
    }

    var operationEntries: [String: [(actionIndex: UInt64, eventIndex: Int)]] = [:]
    for envelope in document.residentOperations {
      let identity = WorldOperationIdentity(
        operationID: envelope.operationID,
        actionIndex: envelope.actionIndex
      )
      guard seenOperationIdentities.insert(identity).inserted else {
        throw MikroKhorosError.persistence(
          "the world contains duplicate operation envelopes"
        )
      }
      guard let eventIndexes = envelopeEventIndexes[identity], eventIndexes.count == 1 else {
        throw MikroKhorosError.persistence(
          "the operation index is missing its unique ordered envelope event"
        )
      }
      let isAgentFinancialEnvelope =
        envelope.actor == CreditActor.agent.rawValue
        && (!envelope.signedCreditRecords.isEmpty || !envelope.purchases.isEmpty)
      guard isAgentFinancialEnvelope else { continue }
      guard let action = actionEvents[envelope.operationID] else {
        throw MikroKhorosError.persistence(
          "an agent financial envelope has no corresponding action journal"
        )
      }
      guard action.eventIndex < eventIndexes[0],
        action.actionIndexes.contains(envelope.actionIndex)
      else {
        throw MikroKhorosError.persistence(
          "an agent financial envelope is not bound to one persisted command"
        )
      }
      if !envelope.purchases.isEmpty {
        guard envelope.purchases.count == 1,
          let purchase = envelope.purchases.first,
          action.agentID == purchase.buyerAgentID,
          let commandOffset = action.actionIndexes.firstIndex(of: envelope.actionIndex),
          commandOffset < action.commands.count
        else {
          throw MikroKhorosError.persistence(
            "a purchase envelope is not bound to its canonical buy command"
          )
        }
        let command = action.commands[commandOffset]
        guard let purchaseArguments = persistedPurchaseActionArguments(command),
          purchaseArguments.walletID == purchase.payerWalletID,
          !purchaseArguments.itemSelector.isEmpty,
          purchase.itemID == purchaseArguments.itemSelector
            || purchase.itemID.hasPrefix(purchaseArguments.itemSelector)
        else {
          throw MikroKhorosError.persistence(
            "a purchase envelope is not bound to its canonical buy command"
          )
        }
      }
      operationEntries[envelope.operationID, default: []].append(
        (actionIndex: envelope.actionIndex, eventIndex: eventIndexes[0])
      )
    }

    for entries in operationEntries.values {
      let ordered = entries.sorted { $0.actionIndex < $1.actionIndex }
      guard zip(ordered, ordered.dropFirst()).allSatisfy({ $0.eventIndex < $1.eventIndex }) else {
        throw MikroKhorosError.persistence(
          "operation envelope events are reordered relative to their action indexes"
        )
      }
    }
  }

  private func validatePersistedOperationJournal(
    expectedCredit: CreditServiceSnapshot? = nil
  ) throws {
    let eventEnvelopes = document.residentEvents.compactMap { event -> WorldOperationEnvelope? in
      guard case .operationEnvelope(let envelope) = event else { return nil }
      return envelope
    }
    guard eventEnvelopes == document.residentOperations else {
      throw MikroKhorosError.persistence(
        "the world operation index does not match its ordered event journal"
      )
    }
    // Action bindings and the uniqueness of each indexed envelope were
    // checked before replay. The ordered equality above also covers bodies.
    var flattened: [SignedCreditRecord] = []
    var seenRecords = Set<String>()
    var seenUnread = Set<String>()
    var seenAcknowledgements = Set<String>()
    var seenReceipts = Set<String>()
    var seenActivity = Set<String>()
    for envelope in eventEnvelopes {
      try envelope.validateForPersistence()
      guard envelope.worldID == harness.world.hash else {
        throw MikroKhorosError.persistence("the world contains an invalid operation envelope")
      }
      guard
        envelope.signedCreditRecords.allSatisfy({
          $0.unsigned.operationID == envelope.operationID
            && $0.unsigned.worldID == envelope.worldID
        })
      else {
        throw MikroKhorosError.persistence(
          "an operation envelope contains a credit record for another operation"
        )
      }
      for record in envelope.signedCreditRecords {
        guard seenRecords.insert(record.recordID).inserted else {
          throw MikroKhorosError.persistence(
            "the world operation journal repeats a credit record"
          )
        }
        flattened.append(record)
      }
      for unread in envelope.unread {
        let identity = "\(unread.sourceID)#\(unread.eventID)"
        guard seenUnread.insert(identity).inserted else {
          throw MikroKhorosError.persistence(
            "the world operation journal repeats a wallet notification"
          )
        }
      }
      for acknowledgement in envelope.acknowledgements {
        let identity =
          "\(acknowledgement.sourceID)#\(acknowledgement.eventID)#\(acknowledgement.agentID)"
        guard seenAcknowledgements.insert(identity).inserted else {
          throw MikroKhorosError.persistence(
            "the world operation journal repeats a notification acknowledgement"
          )
        }
      }
      for receipt in envelope.receipts {
        guard seenReceipts.insert(receipt.id).inserted else {
          throw MikroKhorosError.persistence(
            "the world operation journal repeats an operation receipt"
          )
        }
      }
      for activityRecord in envelope.activity {
        guard seenActivity.insert(activityRecord.id).inserted else {
          throw MikroKhorosError.persistence(
            "the world operation journal repeats an activity record"
          )
        }
      }
    }

    let expectedChain = expectedCredit?.chain ?? creditService.chain
    guard flattened == expectedChain else {
      throw MikroKhorosError.persistence(
        "the persisted signed credit chain does not match its operation envelopes"
      )
    }
    guard creditService.chain == expectedChain else {
      throw MikroKhorosError.persistence(
        "replaying the world changed the persisted signed credit chain"
      )
    }
  }

  private func validateLoadedWorldState() throws {
    guard pendingReplayCustodyTransitions.isEmpty else {
      throw MikroKhorosError.persistence(
        "the replayed graph contains an owner change without a custody envelope"
      )
    }
    let index = try ObjectLocationIndex(
      world: harness.world,
      registeredObjects: harness.objects,
      agents: harness.agents,
      maxDepth: try worldLocationIndexDepth(
        configuration.runtime.maximumObjectInvocationDepth
      )
    )
    let worldAgents = Dictionary(uniqueKeysWithValues: document.agents.map { ($0.id, $0) })
    let registeredWallets = creditService.registrations
    guard registeredWallets.count == worldAgents.count else {
      throw MikroKhorosError.persistence(
        "the world wallet registrations do not match its agent graph"
      )
    }
    for record in document.agents {
      guard let agent = harness.findAgent(record.id),
        agent.name == record.name,
        agent.backpack.hash == record.genesis.backpack,
        agent.wallet.hash == record.genesis.wallet,
        let registration = creditService.registration(for: agent.wallet.hash),
        registration.walletID == agent.wallet.hash,
        registration.agentID == agent.hash,
        registration.issuerID == agent.hash,
        registration.worldID == harness.world.hash,
        registration.backpackID == agent.backpack.hash,
        registration.coordinate == Coordinate(x: 4, y: 0),
        harness.findObject(agent.wallet.hash) === agent.wallet,
        agent.wallet.origin == .genesis,
        index.location(for: agent.wallet.hash) != nil,
        let issuance = creditService.chain.first(where: {
          $0.unsigned.kind == .registration
            && $0.unsigned.accounts == [agent.wallet.hash]
        }),
        issuance.unsigned.issuanceAgentID == agent.hash,
        issuance.unsigned.issuanceBackpackID == agent.backpack.hash,
        issuance.unsigned.issuanceCoordinate == Coordinate(x: 4, y: 0),
        issuance.unsigned.issuanceLocationCommitment?.isEmpty == false,
        issuance.unsigned.owner == agent.hash,
        creditService.custodyCommitment(for: agent.wallet.hash)?.isEmpty == false,
        creditService.custodyLocationCommitment(for: agent.wallet.hash)?.isEmpty == false
      else {
        throw MikroKhorosError.persistence(
          "the world wallet registration does not match its exact genesis provenance"
        )
      }

      // Issuance provenance is immutable, but custody is not. A wallet may
      // later be held by another agent or placed in world space without a
      // signed record for every same-owner move. Compare only the current
      // bearer projection here; owner-changing location commitments are
      // checked at their operation-envelope boundary during replay.
      let indexedOwner = index.currentOwner(of: agent.wallet)?.agentID
      guard indexedOwner == creditService.custodyOwner(for: agent.wallet.hash) else {
        throw MikroKhorosError.persistence(
          "the registered wallet current owner conflicts with its credit projection"
        )
      }
    }
    for registration in registeredWallets {
      guard
        worldAgents.values.contains(where: {
          $0.id == registration.agentID && $0.genesis.wallet == registration.walletID
        })
      else {
        throw MikroKhorosError.persistence(
          "the credit chain contains a wallet for an unknown agent"
        )
      }
    }
  }

  private func safeReason(_ error: Error) -> String {
    if let error = error as? MikroKhorosError { return error.description }
    return "invalid persisted state"
  }
}

extension WorldRuntime: NativeObjectManagementProvider {
  public func managementInterface(for object: MikroObject) throws -> ObjectManagementInterface {
    try requireRegisteredNativeObject(object)
    switch object {
    case is WalletObject:
      return try Self.walletManagementInterface()
    case is MessengerObject:
      return try Self.messengerManagementInterface()
    case is ObjectiveBoardObject:
      return try Self.objectiveBoardManagementInterface()
    default:
      throw MikroKhorosError.runtime(
        "object.management_unavailable",
        "the selected object has no trusted native management provider"
      )
    }
  }

  @discardableResult
  public func runManagementAction(
    _ actionID: String,
    inputs: [String],
    on object: MikroObject
  ) throws -> JSONValue {
    let interface = try managementInterface(for: object)
    guard let action = interface.actions.first(where: { $0.id == actionID }) else {
      throw MikroKhorosError.runtime(
        "object.management_action_unknown",
        "the selected native object does not declare this action"
      )
    }
    guard !action.mutating else {
      throw worldManagementTransactionRequiredError()
    }
    return try executeNativeManagementAction(actionID, inputs: inputs, on: object)
  }

  /// Internal capability-bearing path used only after the WorldRuntime atomic
  /// boundary has opened the product transaction. The opaque authorization is
  /// deliberately not constructible by SDK clients.
  internal func runAuthorizedNativeManagementAction(
    _ actionID: String,
    inputs: [String],
    on object: MikroObject,
    mutationAuthorization: WorldManagementMutationAuthorization
  ) throws -> JSONValue {
    _ = mutationAuthorization
    return try executeNativeManagementAction(actionID, inputs: inputs, on: object)
  }

  private func executeNativeManagementAction(
    _ actionID: String,
    inputs: [String],
    on object: MikroObject
  ) throws -> JSONValue {
    try requireRegisteredNativeObject(object)
    switch object {
    case let wallet as WalletObject:
      return try runWalletManagementAction(
        actionID,
        inputs: inputs,
        wallet: wallet,
        operationID: CreditService.makeID()
      )
    case let messenger as MessengerObject:
      return try runMessengerManagementAction(actionID, inputs: inputs, messenger: messenger)
    case let board as ObjectiveBoardObject:
      return try runObjectiveBoardManagementAction(actionID, inputs: inputs, board: board)
    default:
      throw MikroKhorosError.runtime(
        "object.management_unavailable",
        "the selected object has no trusted native management provider"
      )
    }
  }

  private func nativeMessengerAgent(_ messenger: MessengerObject) throws -> Agent {
    guard
      let record = document.agents.first(where: {
        $0.genesis.messenger == messenger.hash
      }), let agent = harness.findAgent(record.id),
      (try? harness.messenger(for: agent)) === messenger
    else {
      throw MikroKhorosError.runtime(
        "messenger.management_identity_invalid",
        "the selected messenger is not bound to its exact world agent"
      )
    }
    return agent
  }

  private func mergedNativeMessengerMessages(
    _ messenger: MessengerObject
  ) throws -> [MessengerMessage] {
    let agent = try nativeMessengerAgent(messenger)
    var merged = messenger.messages
    let humanMessages = try harness.humanInbox(for: agent)
    for humanMessage in humanMessages {
      if let index = merged.firstIndex(where: { $0.id == humanMessage.id }) {
        // The durable human inbox is authoritative for its own messages,
        // especially read state; the source sent copy is only a transcript.
        merged[index] = humanMessage
      } else {
        merged.append(humanMessage)
      }
    }
    return merged
  }

  public func renderManagementView(_ viewID: String, on object: MikroObject) throws -> JSONValue {
    try requireRegisteredNativeObject(object)
    switch object {
    case let wallet as WalletObject:
      let creditService = self.creditService
      switch viewID {
      case "balance":
        let balance = try creditService.balance(for: wallet.hash)
        let mode = try creditService.mode(for: wallet.hash)
        return .object([
          "wallet_id": .string(wallet.hash),
          "balance": .string(balance.decimalText),
          "mode": .string(mode.rawValue),
        ])
      case "statement":
        let modesByRecordID = try walletModesByRecordID()
        let records = creditService.chain
          .filter { $0.unsigned.accounts.contains(wallet.hash) }
          .suffix(128)
          .reversed()
        return .array(
          records.map { record in
            let index = record.unsigned.accounts.firstIndex(of: wallet.hash)!
            return .object([
              "event_id": .string(record.recordID),
              "transaction_id": .string(record.unsigned.transactionID),
              "kind": .string(record.unsigned.kind.rawValue),
              "delta": .string(record.unsigned.amounts[index].decimalText),
              "resulting_balance": .string(record.unsigned.postBalances[index].decimalText),
              "mode": .string(
                modesByRecordID[record.recordID]?[wallet.hash]?.rawValue
                  ?? record.unsigned.mode.rawValue
              ),
              "timestamp": .string(ISO8601DateFormatter().string(from: record.unsigned.time)),
              "note": .string(record.unsigned.note),
            ])
          })
      case "verify":
        try creditService.verify()
        return .object(["verified": .bool(true), "wallet_id": .string(wallet.hash)])
      default:
        throw MikroKhorosError.runtime("object.management_view_unknown", "unknown wallet view")
      }
    case let messenger as MessengerObject:
      let mergedMessages = try mergedNativeMessengerMessages(messenger)
      switch viewID {
      case "threads":
        return .array(
          messenger.threads.filter { $0.id != "#athena" }.map { thread in
            .object([
              "id": .string(thread.id),
              "title": .string(thread.title),
              "unread": .number(
                Double(
                  mergedMessages.filter {
                    $0.threadID == thread.id && !$0.isRead
                  }.count)),
            ])
          })
      case "inbox", "unread":
        let messages = mergedMessages.filter { viewID == "inbox" || !$0.isRead }.suffix(128)
        return .array(messages.map(Self.messageJSON))
      default:
        throw MikroKhorosError.runtime("object.management_view_unknown", "unknown messenger view")
      }
    case let board as ObjectiveBoardObject:
      let objectives = board.container?.items.compactMap { $0.object as? ObjectiveObject } ?? []
      switch viewID {
      case "objectives":
        return .array(objectives.sorted { $0.hash < $1.hash }.map(Self.objectiveJSON))
      case "attention":
        let acknowledged = Set(
          document.residentEvents.compactMap { event -> ObjectiveAcknowledgementKey? in
            guard
              case .objectiveAcknowledged(let boardID, let objectiveID, let eventID) = event,
              boardID == board.hash
            else { return nil }
            return ObjectiveAcknowledgementKey(
              boardID: boardID,
              objectiveID: objectiveID,
              eventID: eventID
            )
          }
        )
        // Attention is the unseen projection over exact objective/submission
        // identities. Acknowledgements remain append-only receipts and never
        // remove the underlying objective or its activity history. The bound
        // is applied after filtering so acknowledged entries do not hide later
        // unseen work.
        let events: [JSONValue] = objectives.sorted { $0.hash < $1.hash }.flatMap {
          objective -> [JSONValue] in
          if objective.objectiveRecords.isEmpty {
            let key = ObjectiveAcknowledgementKey(
              boardID: board.hash,
              objectiveID: objective.hash,
              eventID: objective.hash
            )
            guard !acknowledged.contains(key) else { return [] }
            return [
              .object([
                "objective_id": .string(objective.hash),
                "event_id": .string(objective.hash),
                "kind": .string("objective"),
                "title": .string(objective.title),
                "body": .string(objective.body),
                "timestamp": .string(ISO8601DateFormatter().string(from: objective.createdAt)),
              ])
            ]
          }
          return objective.objectiveRecords.compactMap { record in
            let key = ObjectiveAcknowledgementKey(
              boardID: board.hash,
              objectiveID: objective.hash,
              eventID: record.id
            )
            guard !acknowledged.contains(key) else { return nil }
            return .object([
              "objective_id": .string(objective.hash),
              "event_id": .string(record.id),
              "kind": .string(record.kind.rawValue),
              "agent_id": .string(record.agentID),
              "body": .string(record.body),
              "timestamp": .string(ISO8601DateFormatter().string(from: record.timestamp)),
            ])
          }
        }
        return .array(Array(events.prefix(128)))
      case "activity":
        return .array(activity.map { Self.activityJSON($0) })
      default:
        throw MikroKhorosError.runtime(
          "object.management_view_unknown", "unknown Objective Board view")
      }
    default:
      throw MikroKhorosError.runtime(
        "object.management_unavailable",
        "the selected object has no trusted native management provider"
      )
    }
  }

  private func requireRegisteredNativeObject(_ object: MikroObject) throws {
    guard nativeManagedObject(for: object) != nil else {
      throw MikroKhorosError.runtime(
        "object.management_identity_invalid",
        "the selected object is not the exact trusted native world instance"
      )
    }
  }

  private func walletServiceUnavailable() -> MikroKhorosError {
    .runtime("wallet.unavailable", "the wallet service is unavailable")
  }

  private func runWalletManagementAction(
    _ actionID: String,
    inputs: [String],
    wallet: WalletObject,
    operationID: String
  ) throws -> JSONValue {
    let creditService = self.creditService
    guard creditService.registration(for: wallet.hash) != nil else {
      throw MikroKhorosError.runtime(
        "wallet.unknown", "the wallet is not registered in this world")
    }
    switch actionID {
    case "deposit":
      guard inputs.count == 1 || inputs.count == 2 else {
        throw nativeManagementInputError("deposit requires amount and an optional note")
      }
      let amount = try CreditAmount.parse(inputs[0])
      let note = try nativeManagementNote(inputs, index: 1)
      let previousChain = creditService.chain
      let balance = try creditService.deposit(
        walletID: wallet.hash,
        amount: amount,
        actor: .human,
        operationID: operationID,
        note: note
      )
      document.credit = creditService.snapshot()
      try appendCreditOperation(
        records: creditRecords(after: creditService.chain, comparedTo: previousChain),
        actor: CreditActor.human.rawValue
      )
      return .object(["wallet_id": .string(wallet.hash), "balance": .string(balance.decimalText)])
    case "deduct":
      guard inputs.count == 1 || inputs.count == 2 else {
        throw nativeManagementInputError("deduct requires amount and an optional note")
      }
      let amount = try CreditAmount.parse(inputs[0])
      let note = try nativeManagementNote(inputs, index: 1)
      let previousChain = creditService.chain
      let balance = try creditService.deduct(
        walletID: wallet.hash,
        amount: amount,
        actor: .human,
        operationID: operationID,
        allowExposure: true,
        sourceOwner: creditService.custodyOwner(for: wallet.hash),
        sourceCustodyCommitment: creditService.custodyCommitment(for: wallet.hash),
        note: note
      )
      document.credit = creditService.snapshot()
      try appendCreditOperation(
        records: creditRecords(after: creditService.chain, comparedTo: previousChain),
        actor: CreditActor.human.rawValue
      )
      return .object(["wallet_id": .string(wallet.hash), "balance": .string(balance.decimalText)])
    case "setMode", "set-mode":
      guard inputs.count == 1 || inputs.count == 2,
        let mode = WalletMode(rawValue: inputs[0])
      else {
        throw nativeManagementInputError(
          "setMode requires finite or unlimited and an optional note")
      }
      let note = try nativeManagementNote(inputs, index: 1)
      let previousChain = creditService.chain
      try creditService.setMode(
        walletID: wallet.hash,
        mode: mode,
        actor: .human,
        operationID: operationID,
        note: note
      )
      document.credit = creditService.snapshot()
      try appendCreditOperation(
        records: creditRecords(after: creditService.chain, comparedTo: previousChain),
        actor: CreditActor.human.rawValue
      )
      return .object(["wallet_id": .string(wallet.hash), "mode": .string(mode.rawValue)])
    default:
      throw MikroKhorosError.runtime("object.management_action_unknown", "unknown wallet action")
    }
  }

  private func runMessengerManagementAction(
    _ actionID: String,
    inputs: [String],
    messenger: MessengerObject
  ) throws -> JSONValue {
    switch actionID {
    case "send":
      guard inputs.count == 3 || inputs.count == 4 else {
        throw nativeManagementInputError(
          "send requires recipient, thread, body, and optional priority")
      }
      let recipient = try harness.resolveAgent(inputs[0])
      let destination = try harness.messenger(for: recipient)
      let priority = inputs.count == 4 ? try BroadcastPriority.parse(inputs[3]) : nil
      let threadID = inputs[1]
      guard threadID != "#athena" else {
        throw MikroKhorosError.runtime(
          "object.human_using_thread_not_found",
          "Athena broadcasts are notifications, not a conversation thread"
        )
      }
      let createdThread = !destination.threads.contains(where: { $0.id == threadID })
      _ = try destination.ensureThread(
        id: threadID,
        title: threadID == "#1" ? "Messages" : threadID,
        contact: .agent(recipient.hash)
      )
      if createdThread {
        document.residentEvents.append(
          .messengerThreadCreated(
            messengerID: destination.hash,
            threadID: threadID,
            title: threadID == "#1" ? "Messages" : threadID,
            contact: .agent(recipient.hash)
          )
        )
      }
      let message = try harness.deliverMessage(
        to: destination,
        body: inputs[2],
        id: harness.nextRuntimeIdentity(),
        sender: "human",
        threadID: threadID,
        priority: priority,
        timestamp: harness.runtimeDate()
      )
      document.residentEvents.append(
        .message(
          messengerID: destination.hash,
          id: message.id,
          body: message.body,
          sender: message.sender,
          senderAgentID: message.senderAgentID,
          threadID: message.threadID,
          priority: message.priority,
          timestamp: message.timestamp
        )
      )
      return .object(["message_id": .string(message.id), "recipient": .string(recipient.hash)])
    case "read", "ack", "acknowledge":
      guard inputs.count == 1 else { throw nativeManagementInputError("ack requires event_id") }
      let owner = try nativeMessengerAgent(messenger)
      if let humanMessage = try harness.humanInbox(for: owner).first(where: {
        $0.id == inputs[0]
      }) {
        let changed = try harness.acknowledgeHumanInbox(for: owner, messageID: humanMessage.id)
        if changed {
          document.residentEvents.append(
            .humanInboxAcknowledged(agentID: owner.hash, messageID: humanMessage.id)
          )
          try appendReceiptOperation(
            operationID: CreditService.makeID(),
            kind: "human_inbox_acknowledgement",
            value: "human#\(owner.hash)#\(humanMessage.id)"
          )
        }
        return .object(["acknowledged": .bool(changed)])
      }
      guard let message = messenger.messages.first(where: { $0.id == inputs[0] }),
        let thread = messenger.threads.first(where: { $0.id == message.threadID }),
        thread.id != "#athena",
        thread.contact == .agent(owner.hash)
      else {
        throw MikroKhorosError.runtime(
          "object.human_using_message_not_found",
          "the selected message does not belong to this Agent conversation"
        )
      }
      let changed = messenger.acknowledge(eventID: inputs[0])
      if changed {
        document.residentEvents.append(
          .messengerAcknowledged(messengerID: messenger.hash, messageID: inputs[0])
        )
        try appendReceiptOperation(
          operationID: CreditService.makeID(),
          kind: "messenger_acknowledgement",
          value: "messenger#\(messenger.hash)#\(inputs[0])"
        )
      }
      return .object(["acknowledged": .bool(changed)])
    default:
      throw MikroKhorosError.runtime("object.management_action_unknown", "unknown messenger action")
    }
  }

  private func runObjectiveBoardManagementAction(
    _ actionID: String,
    inputs: [String],
    board: ObjectiveBoardObject
  ) throws -> JSONValue {
    switch actionID {
    case "post":
      guard inputs.count == 2 else {
        throw nativeManagementInputError("post requires title and body")
      }
      let objective = try postObjective(title: inputs[0], body: inputs[1])
      return .object(["objective_id": .string(objective.hash)])
    case "ack", "acknowledge":
      guard inputs.count == 1 else {
        throw nativeManagementInputError("ack requires an exact event_id")
      }
      let acknowledged = try acknowledgeObjectiveEvent(board: board, eventID: inputs[0])
      return .object(["acknowledged": .bool(acknowledged), "event_id": .string(inputs[0])])
    default:
      throw MikroKhorosError.runtime(
        "object.management_action_unknown", "unknown Objective Board action")
    }
  }

  private func nativeManagementInputError(_ message: String) -> MikroKhorosError {
    .runtime("object.management_input_invalid", message)
  }

  private func nativeManagementNote(_ inputs: [String], index: Int) throws -> String {
    guard inputs.count > index else { return "" }
    let note = inputs[index]
    guard note.count <= 256, !note.contains(where: { $0.isNewline }) else {
      throw nativeManagementInputError(
        "the optional note must be at most 256 characters on one line")
    }
    return note
  }

  private func parseNativeBool(_ value: String) throws -> Bool {
    switch value.lowercased() {
    case "true", "1", "yes": return true
    case "false", "0", "no": return false
    default: throw nativeManagementInputError("boolean input must be true or false")
    }
  }

  private static func walletManagementInterface() throws -> ObjectManagementInterface {
    return try ObjectManagementInterface(
      actions: [
        try ManagementAction(
          id: "deposit", summary: "Deposit credit as the human administrator.",
          parameters: ["amount", "note"],
          inputTypes: ["amount": .decimal, "note": .text],
          inputDefaults: ["note": .string("")],
          mutating: true, scope: .world, action: try DeclarativeAction(kind: .return)
        ),
        try ManagementAction(
          id: "deduct", summary: "Deduct credit as the human administrator.",
          parameters: ["amount", "note"],
          inputTypes: ["amount": .decimal, "note": .text],
          inputDefaults: ["note": .string("")],
          mutating: true, scope: .world,
          action: try DeclarativeAction(kind: .return)
        ),
        try ManagementAction(
          id: "setMode", summary: "Set finite or unlimited purchase mode.",
          parameters: ["mode", "note"],
          inputTypes: ["mode": .choice, "note": .text],
          inputDefaults: ["note": .string("")],
          inputChoices: ["mode": WalletMode.allCases.map(\.rawValue)],
          mutating: true, scope: .world,
          action: try DeclarativeAction(kind: .return)
        ),
      ],
      views: [
        try ManagementView(id: "balance", source: "state", scope: .world),
        try ManagementView(id: "statement", source: "state", scope: .world),
        try ManagementView(id: "verify", source: "state", scope: .world),
      ]
    )
  }

  private static func messengerManagementInterface() throws -> ObjectManagementInterface {
    try ObjectManagementInterface(
      actions: [
        try ManagementAction(
          id: "send", summary: "Send a human-mediated message to one agent.",
          parameters: ["recipient", "thread", "body", "priority_optional"],
          mutating: true, scope: .world, action: try DeclarativeAction(kind: .return)
        ),
        try ManagementAction(
          id: "read", summary: "Mark one exact message as read.",
          parameters: ["event_id"],
          mutating: true, scope: .world, action: try DeclarativeAction(kind: .return)
        ),
        try ManagementAction(
          id: "ack", summary: "Acknowledge one exact unread message.", parameters: ["event_id"],
          mutating: true, scope: .world, action: try DeclarativeAction(kind: .return)
        ),
      ],
      views: [
        try ManagementView(id: "threads", source: "state", scope: .world),
        try ManagementView(id: "inbox", source: "state", scope: .world),
        try ManagementView(id: "unread", source: "state", scope: .world),
      ]
    )
  }

  private static func objectiveBoardManagementInterface() throws -> ObjectManagementInterface {
    try ObjectManagementInterface(
      actions: [
        try ManagementAction(
          id: "post", summary: "Post an objective without a review or payment gate.",
          parameters: ["title", "body"], mutating: true, scope: .world,
          action: try DeclarativeAction(kind: .return)
        ),
        try ManagementAction(
          id: "ack",
          summary: "Acknowledge one exact objective or submission event.",
          parameters: ["event_id"],
          mutating: true,
          scope: .world,
          action: try DeclarativeAction(kind: .return)
        ),
      ],
      views: [
        try ManagementView(id: "objectives", source: "state", scope: .world),
        try ManagementView(id: "attention", source: "state", scope: .world),
        try ManagementView(id: "activity", source: "state", scope: .world),
      ]
    )
  }

  private static func messageJSON(_ message: MessengerMessage) -> JSONValue {
    .object([
      "id": .string(message.id),
      "thread": .string(message.threadID),
      "sender": .string(message.sender),
      "body": .string(message.body),
      "read": .bool(message.isRead),
      "timestamp": .string(ISO8601DateFormatter().string(from: message.timestamp)),
    ])
  }

  private static func objectiveJSON(_ objective: ObjectiveObject) -> JSONValue {
    let status = objective.participantAgentIDs.isEmpty ? "open" : "in_progress"
    return .object([
      "id": .string(objective.hash),
      "title": .string(objective.title),
      "body": .string(objective.body),
      "status": .string(status),
    ])
  }

  private static func activityJSON(_ record: ActivityRecord) -> JSONValue {
    .object([
      "id": .string(record.id),
      "operation": .string(record.operation),
      "success": .bool(record.success),
      "code": record.code.map(JSONValue.string) ?? .null,
      "timestamp": .string(ISO8601DateFormatter().string(from: record.timestamp)),
    ])
  }
}

public enum WorldStore {
  public static var directoryURL: URL {
    MikroKhorosPaths.root.appendingPathComponent("worlds", isDirectory: true)
  }

  public static func url(for worldID: String) throws -> URL {
    guard InventoryIdentity.isValid(worldID) else {
      throw MikroKhorosError.runtime(
        "world.identity_invalid",
        "the world id must be a complete runtime-issued identity"
      )
    }
    return directoryURL.appendingPathComponent("\(worldID).json", isDirectory: false)
  }

  public static func load(
    from url: URL,
    maximumBytes: Int = RuntimeLimits.defaults.maximumWorldBytes
  ) throws -> WorldDocument {
    try loadStored(from: url, maximumBytes: maximumBytes).document
  }

  /// Read the on-disk version and the validated projection from one decoder.
  /// WorldDocument upgrades older schemas in memory, so its version alone
  /// cannot prove that the file was current.
  package struct StoredWorld: Decodable {
    package let schemaVersion: Int
    package let document: WorldDocument

    private enum Key: CodingKey { case schemaVersion }

    init(current document: WorldDocument) {
      schemaVersion = WorldDocument.currentSchemaVersion
      self.document = document
    }

    package init(from decoder: Decoder) throws {
      let container = try decoder.container(keyedBy: Key.self)
      schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
      document = try WorldDocument(from: decoder)
    }
  }

  package static func loadStored(from url: URL, maximumBytes: Int) throws -> StoredWorld {
    guard FileManager.default.fileExists(atPath: url.path) else {
      throw MikroKhorosError.runtime(
        "world.not_found",
        "the selected world document is unavailable"
      )
    }
    do {
      let data = try WorldJournalFiles.read(url, maximumBytes: maximumBytes)
      let decoder = JSONDecoder()
      decoder.dateDecodingStrategy = .iso8601
      if WorldJournalFiles.isHead(data) {
        return try StoredWorld(
          current: WorldJournalStore.open(
            data, at: url, maximumBytes: maximumBytes, decoder: decoder))
      }
      return try decoder.decode(StoredWorld.self, from: data)
    } catch let error as MikroKhorosError {
      throw error
    } catch {
      throw MikroKhorosError.persistence("could not read the world JSON")
    }
  }

  /// Loads a world and durably upgrades schema 7/8 to schema 9. Callers must
  /// hold the product lock; the recoverable transaction keeps a failed save
  /// from leaving a partially migrated world behind.
  public static func loadMigratingIfNeeded(
    from url: URL,
    maximumBytes: Int = RuntimeLimits.defaults.maximumWorldBytes,
    root: URL = MikroKhorosPaths.root,
    expectedRecord: WorldCatalogRecord? = nil
  ) throws -> WorldDocument {
    let stored = try loadStored(from: url, maximumBytes: maximumBytes)
    let document = stored.document
    if let expectedRecord {
      guard document.worldID == expectedRecord.id, document.worldName == expectedRecord.name else {
        throw MikroKhorosError.persistence("the selected world does not match its catalog entry")
      }
    }
    guard stored.schemaVersion < WorldDocument.currentSchemaVersion else { return document }

    let transaction = try ProductStateTransaction.begin(
      targets: [url],
      affectedWorldIDs: [document.worldID],
      root: root
    )
    do {
      try save(document, to: url, maximumBytes: maximumBytes)
      try transaction.commit()
      return document
    } catch let operationError {
      do {
        try transaction.rollback()
      } catch let recoveryError {
        throw MikroKhorosError.runtime(
          "world_template.transaction_recovery_required",
          "the world schema migration could not restore the original document",
          details: [
            "path": url.path,
            "operation_error": String(describing: operationError),
            "recovery_error": String(describing: recoveryError),
          ],
          suggestions: [
            "stop writing product state and run `khoros doctor` after restoring access to the affected paths"
          ]
        )
      }
      throw operationError
    }
  }

  public static func save(
    _ document: WorldDocument,
    to url: URL,
    maximumBytes: Int = RuntimeLimits.defaults.maximumWorldBytes
  ) throws {
    _ = try persist(document, to: url, maximumBytes: maximumBytes)
  }

  static func persist(
    _ document: WorldDocument, to url: URL, maximumBytes: Int
  ) throws -> WorldDocument {
    guard document.schemaVersion == WorldDocument.currentSchemaVersion else {
      throw MikroKhorosError.persistence(
        "unsupported world schema version found \(document.schemaVersion); required \(WorldDocument.currentSchemaVersion)"
      )
    }
    do {
      let directory = url.deletingLastPathComponent()
      try FileManager.default.createDirectory(
        at: directory,
        withIntermediateDirectories: true
      )
      return try WorldJournalStore.persist(document, to: url, maximumBytes: maximumBytes)
    } catch let error as MikroKhorosError {
      throw error
    } catch {
      throw MikroKhorosError.persistence("could not write the world JSON")
    }
  }

}
