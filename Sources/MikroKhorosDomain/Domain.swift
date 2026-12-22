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

// MARK: - Stable references

/// A small, opaque identifier used at a domain boundary.
///
/// IDs deliberately remain strings at the persistence boundary.  The wrapper
/// prevents accidentally passing an object ID where a world or source ID is
/// required, while keeping the wire representation simple and portable.
public protocol StableIdentifier:
  RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible
where RawValue == String {}

extension StableIdentifier {
  public init(_ rawValue: String) { self.init(rawValue: rawValue)! }

  public var description: String { rawValue }
}

public struct ObjectDefinitionID: StableIdentifier {
  public let rawValue: String
  public init(rawValue: String) { self.rawValue = rawValue }
}

public struct ObjectDefinitionNodeKey: StableIdentifier {
  public let rawValue: String
  public init(rawValue: String) { self.rawValue = rawValue }
}

public struct InventorySourceID: StableIdentifier {
  public let rawValue: String
  public init(rawValue: String) { self.rawValue = rawValue }
}

public struct ObjectID: StableIdentifier {
  public let rawValue: String
  public init(rawValue: String) { self.rawValue = rawValue }
}

public struct WorldID: StableIdentifier {
  public let rawValue: String
  public init(rawValue: String) { self.rawValue = rawValue }
}

public struct AgentID: StableIdentifier {
  public let rawValue: String
  public init(rawValue: String) { self.rawValue = rawValue }
}

public struct OperationID: StableIdentifier {
  public let rawValue: String
  public init(rawValue: String) { self.rawValue = rawValue }
}

public struct TemplateID: StableIdentifier {
  public let rawValue: String
  public init(rawValue: String) { self.rawValue = rawValue }
}

public struct TemplateNodeID: StableIdentifier {
  public let rawValue: String
  public init(rawValue: String) { self.rawValue = rawValue }
}

public struct SpaceID: StableIdentifier {
  public let rawValue: String
  public init(rawValue: String) { self.rawValue = rawValue }
}

public struct RestockRuleID: StableIdentifier {
  public let rawValue: String
  public init(rawValue: String) { self.rawValue = rawValue }
}

public struct ThreadID: StableIdentifier {
  public let rawValue: String
  public init(rawValue: String) { self.rawValue = rawValue }
}

public struct SemanticVersion: Hashable, Codable, Comparable, Sendable, CustomStringConvertible {
  public let major: Int
  public let minor: Int
  public let patch: Int

  public init(major: Int, minor: Int, patch: Int) {
    self.major = max(0, major)
    self.minor = max(0, minor)
    self.patch = max(0, patch)
  }

  public init(_ value: String) {
    let pieces = value.split(separator: ".", omittingEmptySubsequences: false)
    self.init(
      major: Int(pieces[safe: 0] ?? "0") ?? 0,
      minor: Int(pieces[safe: 1] ?? "0") ?? 0,
      patch: Int(pieces[safe: 2] ?? "0") ?? 0
    )
  }

  public var description: String { "\(major).\(minor).\(patch)" }

  public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
    (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
  }
}

public struct ContentHash: Hashable, Codable, Sendable, CustomStringConvertible {
  public let rawValue: String
  public init(_ rawValue: String) { self.rawValue = rawValue }
  public var description: String { rawValue }
}

public struct Coordinate: Hashable, Codable, Comparable, Sendable, CustomStringConvertible {
  public let x: Int
  public let y: Int

  public init(x: Int, y: Int) {
    self.x = x
    self.y = y
  }

  public static func < (lhs: Coordinate, rhs: Coordinate) -> Bool {
    (lhs.y, lhs.x) < (rhs.y, rhs.x)
  }

  public var description: String { "(\(x),\(y))" }
}

// MARK: - Exact values and immutable definition references

/// JSON-compatible values with an exact integer/decimal transport.
///
/// Integer and decimal values intentionally carry their canonical base-10
/// spelling instead of going through a binary floating-point representation.
public indirect enum ObjectValue: Equatable, Hashable, Codable, Sendable, CustomStringConvertible {
  case null
  case boolean(Bool)
  case string(String)
  case integer(String)
  case decimal(String)
  case list([ObjectValue])
  case object([String: ObjectValue])

  private enum CodingKeys: String, CodingKey { case kind, value }
  private enum Kind: String, Codable {
    case null
    case boolean
    case string
    case integer
    case decimal
    case list
    case object
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let kind = try container.decode(Kind.self, forKey: .kind)
    switch kind {
    case .null:
      self = .null
    case .boolean:
      self = .boolean(try container.decode(Bool.self, forKey: .value))
    case .string:
      self = .string(try container.decode(String.self, forKey: .value))
    case .integer:
      self = .integer(try container.decode(String.self, forKey: .value))
    case .decimal:
      self = .decimal(try container.decode(String.self, forKey: .value))
    case .list:
      self = .list(try container.decode([ObjectValue].self, forKey: .value))
    case .object:
      self = .object(try container.decode([String: ObjectValue].self, forKey: .value))
    }
    try validate()
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .null:
      try container.encode(Kind.null, forKey: .kind)
    case .boolean(let value):
      try container.encode(Kind.boolean, forKey: .kind)
      try container.encode(value, forKey: .value)
    case .string(let value):
      try container.encode(Kind.string, forKey: .kind)
      try container.encode(value, forKey: .value)
    case .integer(let value):
      try container.encode(Kind.integer, forKey: .kind)
      try container.encode(value, forKey: .value)
    case .decimal(let value):
      try container.encode(Kind.decimal, forKey: .kind)
      try container.encode(value, forKey: .value)
    case .list(let value):
      try container.encode(Kind.list, forKey: .kind)
      try container.encode(value, forKey: .value)
    case .object(let value):
      try container.encode(Kind.object, forKey: .kind)
      try container.encode(value, forKey: .value)
    }
  }

  public var description: String {
    switch self {
    case .null: return "null"
    case .boolean(let value): return value ? "true" : "false"
    case .string(let value): return "\"\(value)\""
    case .integer(let value), .decimal(let value): return value
    case .list(let value): return "[\(value.map(\.description).joined(separator: ","))]"
    case .object(let value):
      return
        "{\(value.keys.sorted().map { "\($0):\(value[$0]!.description)" }.joined(separator: ","))}"
    }
  }

  /// Rejects lossy or ambiguous numeric spellings before they cross an SDK,
  /// persistence, CLI, or Web boundary.  Exact values never round-trip
  /// through `Double`; one semantic integer/decimal has one base-10 spelling.
  public func validate(depth: Int = 0) throws {
    guard depth <= 32 else { throw DomainError.invalidValue("value nesting exceeds 32") }
    switch self {
    case .null, .boolean, .string:
      return
    case .integer(let value):
      guard Self.isCanonicalInteger(value) else {
        throw DomainError.invalidValue("integer is not canonical base-10")
      }
    case .decimal(let value):
      guard Self.isCanonicalDecimal(value) else {
        throw DomainError.invalidValue("decimal is not canonical base-10")
      }
    case .list(let values):
      guard values.count <= 4_096 else {
        throw DomainError.invalidValue("list contains too many values")
      }
      for value in values { try value.validate(depth: depth + 1) }
    case .object(let values):
      guard values.count <= 4_096,
        values.keys.allSatisfy({ !$0.isEmpty && $0.count <= 256 })
      else { throw DomainError.invalidValue("object contains invalid fields") }
      for value in values.values { try value.validate(depth: depth + 1) }
    }
  }

  private static func isCanonicalInteger(_ value: String) -> Bool {
    guard !value.isEmpty, value.count <= 4_096 else { return false }
    if value == "0" { return true }
    let digits: Substring
    if value.first == "-" {
      digits = value.dropFirst()
    } else {
      digits = Substring(value)
    }
    guard !digits.isEmpty, digits.first != "0" else { return false }
    return digits.allSatisfy(Self.isASCIIDigit)
  }

  private static func isCanonicalDecimal(_ value: String) -> Bool {
    guard !value.isEmpty, value.count <= 4_096, value != "-0" else { return false }
    let unsigned = value.first == "-" ? value.dropFirst() : Substring(value)
    let pieces = unsigned.split(separator: ".", omittingEmptySubsequences: false)
    guard pieces.count <= 2, let whole = pieces.first,
      whole == "0" || (whole.first != "0" && whole.allSatisfy(Self.isASCIIDigit))
    else { return false }
    guard pieces.count == 2 else { return whole.allSatisfy(Self.isASCIIDigit) }
    let fraction = pieces[1]
    return !fraction.isEmpty
      && fraction.allSatisfy(Self.isASCIIDigit)
      && fraction.last != "0"
  }

  private static func isASCIIDigit(_ character: Character) -> Bool {
    guard character.unicodeScalars.count == 1, let scalar = character.unicodeScalars.first else {
      return false
    }
    return (48...57).contains(scalar.value)
  }
}

public struct ObjectDefinitionReference: Hashable, Codable, Sendable {
  public let id: ObjectDefinitionID
  public let version: SemanticVersion
  public let contentHash: ContentHash

  public init(id: ObjectDefinitionID, version: SemanticVersion, contentHash: ContentHash) {
    self.id = id
    self.version = version
    self.contentHash = contentHash
  }
}

public struct ObjectState: Equatable, Codable, Sendable {
  public var values: [String: ObjectValue]
  public var privateValues: [String: ObjectValue]

  public init(values: [String: ObjectValue] = [:], privateValues: [String: ObjectValue] = [:]) {
    self.values = values
    self.privateValues = privateValues
  }
}

// MARK: - Location and custody

public enum EquipmentRole: Hashable, Codable, Sendable {
  case backpack
  case wallet
  case eye
  case scratchpad
  case messenger
  case calculator
  case custom(String)

  public var slug: String {
    switch self {
    case .backpack: return "backpack"
    case .wallet: return "wallet"
    case .eye: return "eye"
    case .scratchpad: return "scratchpad"
    case .messenger: return "messenger"
    case .calculator: return "calculator"
    case .custom(let value): return value
    }
  }
}

public enum ObjectLocation: Hashable, Codable, Sendable {
  case space(spaceID: SpaceID, coordinate: Coordinate)
  case holding(agentID: AgentID, slot: Int)
  case attachment(agentID: AgentID, role: EquipmentRole)

  public var isBackpackAttachment: Bool {
    if case .attachment(_, .backpack) = self { return true }
    return false
  }

  /// Backpack is a fixed agent attachment.  It cannot be dropped or
  /// converted into a normal space location.  Other equipment follows the
  /// ordinary custody/attachment lifecycle.
  public func canRelocate(to destination: ObjectLocation) -> Bool {
    guard isBackpackAttachment else { return true }
    return self == destination
  }
}

public enum SpaceOwner: Hashable, Codable, Sendable {
  case world(WorldID)
  case container(ObjectID)
}

public struct Space: Hashable, Codable, Sendable {
  public let id: SpaceID
  public let owner: SpaceOwner

  public init(id: SpaceID, owner: SpaceOwner) {
    self.id = id
    self.owner = owner
  }
}

public struct ObjectLock: Equatable, Codable, Sendable {
  public enum Kind: String, Codable, Sendable {
    case denyAll
    case allowOnly
    case claim
  }

  public let kind: Kind
  public let ownerID: String?
  public let allowedAgentIDs: [AgentID]
  public let clearsOnPickup: Bool

  public init(
    kind: Kind,
    ownerID: String? = nil,
    allowedAgentIDs: [AgentID] = [],
    clearsOnPickup: Bool = false
  ) {
    self.kind = kind
    self.ownerID = ownerID
    self.allowedAgentIDs = allowedAgentIDs.sorted { $0.rawValue < $1.rawValue }
    self.clearsOnPickup = clearsOnPickup
  }
}

public enum MaterializationReason: Equatable, Codable, Sendable {
  case humanInstall
  case explicitDuplicate
  case agentProvisioning(agentID: AgentID, role: EquipmentRole)
  case template(templateID: TemplateID, nodeID: TemplateNodeID)
  case restock(ruleID: RestockRuleID)
  case objectOperation(parentObjectID: ObjectID, actionID: String)
  case legacyMigration
}

/// Authority policy attached to an object definition and carried into every
/// materialized instance.
///
/// Most definitions are ordinary: they may be materialized by the normal
/// human, template, restock, and object-operation flows, subject to the
/// containing application's authority checks.  Backpack is deliberately
/// different.  It is a public Inventory source, but its only legal
/// materialization is the six-object agent lifecycle, at the agent's fixed
/// backpack attachment.  Keeping this rule in the domain makes it impossible
/// for a client-specific UI or a convenience constructor to turn Backpack
/// into a droppable World object.
public enum ObjectMaterializationPolicy: Equatable, Codable, Sendable {
  case ordinary
  case fixedAgentAttachment(EquipmentRole)

  public static var fixedBackpackAttachment: Self {
    .fixedAgentAttachment(.backpack)
  }

  public func validate(
    reason: MaterializationReason,
    location: ObjectLocation
  ) throws {
    switch self {
    case .ordinary:
      if location.isBackpackAttachment {
        throw DomainError.backpackAttachmentReserved
      }
    case .fixedAgentAttachment(let role):
      guard role == .backpack else {
        throw DomainError.invalidMaterializationPolicy
      }
      guard case .agentProvisioning(let agentID, let provisioningRole) = reason,
        provisioningRole == .backpack,
        case .attachment(let locationAgentID, let locationRole) = location,
        locationAgentID == agentID,
        locationRole == .backpack
      else {
        throw DomainError.backpackMaterializationRestricted
      }
    }
  }

  /// Validates a relocation using the policy captured by the exact instance.
  /// Registration of an attachment's agent is handled by WorldAggregate,
  /// because the domain policy deliberately does not own the agent registry.
  public func validateRelocation(
    from: ObjectLocation,
    to: ObjectLocation
  ) throws {
    switch self {
    case .ordinary:
      if to.isBackpackAttachment {
        throw DomainError.backpackAttachmentReserved
      }
    case .fixedAgentAttachment(let role):
      guard role == .backpack,
        case .attachment(let fromAgentID, let fromRole) = from,
        case .attachment(let toAgentID, let toRole) = to,
        fromAgentID == toAgentID,
        fromRole == .backpack,
        toRole == .backpack
      else {
        throw DomainError.fixedBackpackAttachment
      }
    }
  }
}

public struct ObjectInstanceLineage: Equatable, Codable, Sendable {
  public let sourceID: InventorySourceID
  public let sourceRevision: UInt64
  public let definition: ObjectDefinitionReference
  public let definitionNode: ObjectDefinitionNodeKey
  public let materializationOperationID: OperationID
  public let reason: MaterializationReason
  public let materializationPolicy: ObjectMaterializationPolicy

  private enum CodingKeys: String, CodingKey {
    case sourceID
    case sourceRevision
    case definition
    case definitionNode
    case materializationOperationID
    case reason
    case materializationPolicy
  }

  public init(
    sourceID: InventorySourceID,
    sourceRevision: UInt64,
    definition: ObjectDefinitionReference,
    definitionNode: ObjectDefinitionNodeKey,
    materializationOperationID: OperationID,
    reason: MaterializationReason,
    materializationPolicy: ObjectMaterializationPolicy = .ordinary
  ) {
    self.sourceID = sourceID
    self.sourceRevision = sourceRevision
    self.definition = definition
    self.definitionNode = definitionNode
    self.materializationOperationID = materializationOperationID
    self.reason = reason
    self.materializationPolicy = materializationPolicy
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    sourceID = try container.decode(InventorySourceID.self, forKey: .sourceID)
    sourceRevision = try container.decode(UInt64.self, forKey: .sourceRevision)
    definition = try container.decode(ObjectDefinitionReference.self, forKey: .definition)
    definitionNode = try container.decode(ObjectDefinitionNodeKey.self, forKey: .definitionNode)
    materializationOperationID = try container.decode(
      OperationID.self,
      forKey: .materializationOperationID
    )
    reason = try container.decode(MaterializationReason.self, forKey: .reason)
    // Modular snapshots written before the policy field are ordinary.  The
    // verified artifact/source path still revalidates the current policy when
    // a new materialization is attempted.
    materializationPolicy =
      try container.decodeIfPresent(
        ObjectMaterializationPolicy.self,
        forKey: .materializationPolicy
      ) ?? .ordinary
  }
}

public struct ObjectInstance: Equatable, Codable, Sendable {
  public let id: ObjectID
  public let lineage: ObjectInstanceLineage
  public var revision: UInt64
  public var state: ObjectState
  public var location: ObjectLocation
  public var lock: ObjectLock?

  public init(
    id: ObjectID,
    lineage: ObjectInstanceLineage,
    revision: UInt64 = 1,
    state: ObjectState = ObjectState(),
    location: ObjectLocation,
    lock: ObjectLock? = nil
  ) {
    self.id = id
    self.lineage = lineage
    self.revision = max(1, revision)
    self.state = state
    self.location = location
    self.lock = lock
  }
}

public struct ObjectMaterializationRequest: Equatable, Codable, Sendable {
  public let operationID: OperationID
  public let worldID: WorldID
  public let sourceID: InventorySourceID
  public let sourceRevision: UInt64
  public let definition: ObjectDefinitionReference
  public let reason: MaterializationReason
  public let rootNode: ObjectDefinitionNodeKey
  public let materializationPolicy: ObjectMaterializationPolicy

  private enum CodingKeys: String, CodingKey {
    case operationID
    case worldID
    case sourceID
    case sourceRevision
    case definition
    case reason
    case rootNode
    case materializationPolicy
  }

  public init(
    operationID: OperationID,
    worldID: WorldID,
    sourceID: InventorySourceID,
    sourceRevision: UInt64,
    definition: ObjectDefinitionReference,
    reason: MaterializationReason,
    rootNode: ObjectDefinitionNodeKey,
    materializationPolicy: ObjectMaterializationPolicy = .ordinary
  ) {
    self.operationID = operationID
    self.worldID = worldID
    self.sourceID = sourceID
    self.sourceRevision = sourceRevision
    self.definition = definition
    self.reason = reason
    self.rootNode = rootNode
    self.materializationPolicy = materializationPolicy
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    operationID = try container.decode(OperationID.self, forKey: .operationID)
    worldID = try container.decode(WorldID.self, forKey: .worldID)
    sourceID = try container.decode(InventorySourceID.self, forKey: .sourceID)
    sourceRevision = try container.decode(UInt64.self, forKey: .sourceRevision)
    definition = try container.decode(ObjectDefinitionReference.self, forKey: .definition)
    reason = try container.decode(MaterializationReason.self, forKey: .reason)
    rootNode = try container.decode(ObjectDefinitionNodeKey.self, forKey: .rootNode)
    materializationPolicy =
      try container.decodeIfPresent(
        ObjectMaterializationPolicy.self,
        forKey: .materializationPolicy
      ) ?? .ordinary
  }
}

public struct PinnedObjectReference: Equatable, Codable, Hashable, Sendable {
  public let worldID: WorldID
  public let objectID: ObjectID

  public init(worldID: WorldID, objectID: ObjectID) {
    self.worldID = worldID
    self.objectID = objectID
  }
}

public enum DomainError: Error, Equatable, Sendable {
  case invalidIdentifier
  case invalidValue(String)
  case fixedBackpackAttachment
  case backpackAttachmentReserved
  case backpackMaterializationRestricted
  case invalidMaterializationPolicy
  case objectNotFound(ObjectID)
  case sourceNotFound(InventorySourceID)
  case duplicateObject(ObjectID)
}

extension Collection {
  fileprivate subscript(safe index: Index) -> Element? {
    indices.contains(index) ? self[index] : nil
  }
}
