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

public enum WorldProjectionState: String, Codable, Equatable, Sendable {
  case available
  case empty
  case unavailable
}

public struct WorldPickerEntry: Codable, Equatable, Sendable {
  public let id: String
  public let name: String
  public let isCurrent: Bool

  public init(id: String, name: String, isCurrent: Bool) {
    self.id = id
    self.name = name
    self.isCurrent = isCurrent
  }
}

public struct WorldContainerSnapshot: Codable, Equatable, Sendable {
  public let id: String
  public let name: String
  public let path: String
  public let parentContainerID: String?

  public init(id: String, name: String, path: String, parentContainerID: String?) {
    self.id = id
    self.name = name
    self.path = path
    self.parentContainerID = parentContainerID
  }
}

public struct WorldCoordinateSnapshot: Codable, Equatable, Sendable {
  public let x: Int
  public let y: Int

  public init(_ coordinate: Coordinate) {
    x = coordinate.x
    y = coordinate.y
  }

  public init(x: Int, y: Int) {
    self.x = x
    self.y = y
  }
}

/// The bounded deterministic visual identity exposed to presentation clients.
/// Shape and color are intentionally independent so neither surface can infer
/// private runtime state or depend on process-specific hashing.
public struct WorldVisualIdentitySnapshot: Codable, Equatable, Sendable {
  public let shapeIndex: Int
  public let colorIndex: Int

  public init(shapeIndex: Int, colorIndex: Int) {
    self.shapeIndex = shapeIndex
    self.colorIndex = colorIndex
  }
}

/// The World page needs only the selected holding's visual identity. It does
/// not receive held-object selectors, names, contents, or management data.
public struct WorldHeldObjectSnapshot: Codable, Equatable, Sendable {
  public let visual: WorldVisualIdentitySnapshot

  public init(visual: WorldVisualIdentitySnapshot) {
    self.visual = visual
  }
}

public struct WorldAgentSnapshot: Codable, Equatable, Sendable {
  public let id: String
  public let name: String
  public let containerID: String
  public let coordinate: WorldCoordinateSnapshot
  public let path: String
  public let visual: WorldVisualIdentitySnapshot
  public let primaryHeldObject: WorldHeldObjectSnapshot?
  public let isFocused: Bool

  public init(
    id: String,
    name: String,
    containerID: String,
    coordinate: WorldCoordinateSnapshot,
    path: String,
    visual: WorldVisualIdentitySnapshot,
    primaryHeldObject: WorldHeldObjectSnapshot? = nil,
    isFocused: Bool
  ) {
    self.id = id
    self.name = name
    self.containerID = containerID
    self.coordinate = coordinate
    self.path = path
    self.visual = visual
    self.primaryHeldObject = primaryHeldObject
    self.isFocused = isFocused
  }
}

public struct WorldObjectSnapshot: Codable, Equatable, Sendable {
  public let id: String
  /// Exact reusable source and immutable definition-node provenance.  These
  /// fields distinguish a concrete World instance from its Inventory source
  /// without exposing package-installation UI or private state.
  public let sourceID: String?
  public let sourceRevision: Int?
  public let definitionID: String?
  /// Content hash of the verified definition artifact used to materialize
  /// this exact instance.  The browser may display this as a stable lineage
  /// identity; it must never be used as an authority shortcut.
  public let definitionHash: String?
  public let definitionNodeKey: String?
  public let materializationOperationID: String?
  /// A bounded, human-readable spelling of the immutable materialization
  /// reason. Associated identity remains in the exact lineage and is not
  /// interpreted by presentation clients.
  public let materializationReason: String?
  public let name: String
  public let type: String
  public let summary: String
  /// World-space objects have a coordinate. Agent-held and agent-attached
  /// objects deliberately do not: their exact structural location is exposed
  /// through `path` rather than inventing a world coordinate.
  public let coordinate: WorldCoordinateSnapshot?
  public let hasContainer: Bool
  /// Whether the exact object can be moved through the world-object move
  /// operation from its current structural location.
  public let canMove: Bool
  /// Exact host authority for lifecycle-fixed attachments. This must not be
  /// inferred from a generic inability to move or delete an anchored object.
  public let fixedAttachment: Bool
  public let attachmentRole: String?
  public let canDrop: Bool
  public let canDelete: Bool
  public let deleteBlockReason: String?
  public let pinEligible: Bool
  public let locationKind: String
  public let path: String
  public let visual: WorldVisualIdentitySnapshot

  public init(
    id: String,
    sourceID: String? = nil,
    sourceRevision: Int? = nil,
    definitionID: String? = nil,
    definitionHash: String? = nil,
    definitionNodeKey: String? = nil,
    materializationOperationID: String? = nil,
    materializationReason: String? = nil,
    name: String,
    type: String,
    summary: String,
    coordinate: WorldCoordinateSnapshot?,
    hasContainer: Bool,
    canMove: Bool,
    fixedAttachment: Bool = false,
    attachmentRole: String? = nil,
    canDrop: Bool = false,
    canDelete: Bool = true,
    deleteBlockReason: String? = nil,
    pinEligible: Bool = true,
    locationKind: String = "space",
    path: String,
    visual: WorldVisualIdentitySnapshot
  ) {
    self.id = id
    self.sourceID = sourceID
    self.sourceRevision = sourceRevision
    self.definitionID = definitionID
    self.definitionHash = definitionHash
    self.definitionNodeKey = definitionNodeKey
    self.materializationOperationID = materializationOperationID
    self.materializationReason = materializationReason
    self.name = name
    self.type = type
    self.summary = summary
    self.coordinate = coordinate
    self.hasContainer = hasContainer
    self.canMove = canMove
    self.fixedAttachment = fixedAttachment
    self.attachmentRole = attachmentRole
    self.canDrop = canDrop
    self.canDelete = canDelete
    self.deleteBlockReason = deleteBlockReason
    self.pinEligible = pinEligible
    self.locationKind = locationKind
    self.path = path
    self.visual = visual
  }
}

/// A cursor-paged exact-object index for one World.  The page is derived from
/// the authoritative ``ObjectLocationIndex`` and therefore includes objects
/// in world space, nested containers, agent holdings, and fixed attachments.
/// `concreteObjectCount` is the complete count, not the current page length.
public struct WorldObjectIndexPageSnapshot: Codable, Equatable, Sendable {
  public let state: WorldProjectionState
  public let message: String?
  public let worldID: String?
  public let objects: [WorldObjectSnapshot]
  public let concreteObjectCount: Int
  public let nextCursor: String?
  public let availability: WebProjectionAvailability

  private enum CodingKeys: String, CodingKey {
    case state, message, worldID, objects, concreteObjectCount, nextCursor, availability
  }

  public init(
    state: WorldProjectionState,
    message: String? = nil,
    worldID: String? = nil,
    objects: [WorldObjectSnapshot] = [],
    concreteObjectCount: Int = 0,
    nextCursor: String? = nil,
    availability: WebProjectionAvailability = .ready
  ) {
    self.state = state
    self.message = message
    self.worldID = worldID
    self.objects = objects
    self.concreteObjectCount = concreteObjectCount
    self.nextCursor = nextCursor
    self.availability = availability
  }
}

/// The origin of a human-facing notification.
///
/// `object` is the compatibility name for notifications emitted by an
/// installed ObjectSDK object.  `restock` is emitted by the host for a
/// world-local merchant Using rule when its lifetime supply cap prevents a
/// refill.  Keeping the origin in the common envelope lets CLI, Web, and
/// other clients consume one ordered stream without guessing from titles or
/// payload keys.
public enum WorldNotificationSource: String, Codable, Equatable, Sendable {
  case object
  case restock
}

/// A human-facing notification retained by a world and exposed to
/// presentation clients.  ObjectSDK reports and host-owned restock notices
/// intentionally share this envelope.  The old `WorldReportSnapshot` name
/// remains a decoding/source-compatibility alias below; new wire payloads use
/// the `notifications` key.
public struct WorldNotificationSnapshot: Codable, Equatable, Sendable {
  public let id: String
  public let timestamp: Date
  public let worldID: String
  public let source: WorldNotificationSource
  public let objectID: String
  public let inventoryObjectID: String
  public let inventoryRevision: Int
  public let type: String
  public let title: String
  public let body: String
  public let payload: JSONValue
  /// Source-specific fields are carried without changing the common
  /// notification envelope.  Object notifications use `.null`; restock
  /// notifications expose the rule, merchant, target, cap, and current
  /// saleable count here.  The event's original `payload` remains intact.
  public let sourceMetadata: JSONValue

  private enum CodingKeys: String, CodingKey {
    case id, timestamp, worldID, source, objectID, inventoryObjectID
    case inventoryRevision, type, title, body, payload
    case sourceMetadata
  }

  /// Full public envelope initializer.  Package lineage deliberately is not
  /// part of the human notification domain: it belongs to the legacy
  /// ``ObjectReport`` persistence/validation layer.  New callers normally use
  /// one of the typed ObjectReport/RestockNotification initializers below.
  public init(
    id: String,
    timestamp: Date,
    worldID: String,
    objectID: String,
    inventoryObjectID: String,
    inventoryRevision: Int,
    type: String,
    title: String,
    body: String,
    payload: JSONValue,
    source: WorldNotificationSource = .object,
    sourceMetadata: JSONValue = .null
  ) {
    self.id = id
    self.timestamp = timestamp
    self.worldID = worldID
    self.source = source
    self.objectID = objectID
    self.inventoryObjectID = inventoryObjectID
    self.inventoryRevision = inventoryRevision
    self.type = type
    self.title = title
    self.body = body
    self.payload = payload
    self.sourceMetadata = sourceMetadata
  }

  /// A short compatibility spelling for clients that call the source-specific
  /// envelope data simply `metadata`.
  public var metadata: JSONValue { sourceMetadata }

  public init(_ notification: ObjectReport) {
    id = notification.id
    timestamp = notification.timestamp
    worldID = notification.worldID
    source = .object
    objectID = notification.objectID
    inventoryObjectID = notification.inventoryObjectID
    inventoryRevision = notification.inventoryRevision
    type = notification.type
    title = notification.title
    body = notification.body
    payload = notification.payload
    sourceMetadata = .null
  }

  public init(_ notification: RestockNotification) {
    id = notification.id
    timestamp = notification.timestamp
    worldID = notification.worldID
    source = .restock
    // A restock notice is scoped to its merchant object.  This keeps the
    // common `--object` filter useful while the complete rule identity stays
    // in sourceMetadata.
    objectID = notification.merchantID
    inventoryObjectID = notification.inventoryObjectID
    // Host-owned stock has no ObjectSDK revision.  Zero is an explicit,
    // stable sentinel rather than pretending that a package revision exists.
    inventoryRevision = 0
    type = "merchant-restock-exhausted"
    title = notification.title
    body = notification.body
    payload = notification.payload
    sourceMetadata = .object([
      "restock_rule_id": .string(notification.restockRuleID),
      "merchant_id": .string(notification.merchantID),
      "target_stock": .number(Double(notification.targetStock)),
      "total_cap": .number(Double(notification.totalCap)),
      "total_created": .number(Double(notification.totalCreated)),
      "saleable_stock": .number(Double(notification.saleableStock)),
    ])
  }

  /// Backwards-compatible decoding for snapshots written before the unified
  /// notification envelope.  Those rows are ObjectSDK notifications because
  /// restock notices did not yet participate in the projection.
  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    id = try values.decode(String.self, forKey: .id)
    timestamp = try values.decode(Date.self, forKey: .timestamp)
    worldID = try values.decode(String.self, forKey: .worldID)
    source = try values.decodeIfPresent(WorldNotificationSource.self, forKey: .source) ?? .object
    objectID = try values.decode(String.self, forKey: .objectID)
    inventoryObjectID = try values.decode(String.self, forKey: .inventoryObjectID)
    inventoryRevision = try values.decode(Int.self, forKey: .inventoryRevision)
    type = try values.decode(String.self, forKey: .type)
    title = try values.decode(String.self, forKey: .title)
    body = try values.decode(String.self, forKey: .body)
    payload = try values.decode(JSONValue.self, forKey: .payload)
    sourceMetadata = try values.decodeIfPresent(JSONValue.self, forKey: .sourceMetadata) ?? .null
  }
}

/// Compatibility name for clients compiled against the pre-notification
/// projection.  Encoding is identical because this is a type alias, while
/// `WorldPageSnapshot` below controls the canonical top-level wire key.
@available(*, deprecated, renamed: "WorldNotificationSnapshot")
public typealias WorldReportSnapshot = WorldNotificationSnapshot

/// The bounded, read-only world projection returned to the browser.
public struct WorldPageSnapshot: Codable, Equatable, Sendable {
  public let state: WorldProjectionState
  public let message: String?
  public let worlds: [WorldPickerEntry]
  public let currentWorldID: String?
  public let selectedWorldID: String?
  public let worldName: String?
  public let container: WorldContainerSnapshot?
  public let focusedAgentID: String?
  public let primaryAgents: [WorldAgentSnapshot]
  public let otherAgents: [WorldAgentSnapshot]
  /// Installed Human-facing object roots in this World. This is intentionally
  /// separate from ``objects``: the latter is the physical occupancy of the
  /// selected map container, while this collection is the navigation surface
  /// for objects installed at the World level.
  public let usingObjects: [WorldObjectSnapshot]
  /// Every exact concrete object reachable from the World object graph,
  /// including nested objects, held objects, and fixed agent attachments.
  /// This is deliberately distinct from both Inventory sources and the
  /// selected-space occupancy in ``objects``.
  public let objectIndex: [WorldObjectSnapshot]
  public let objects: [WorldObjectSnapshot]
  /// The complete concrete-object count before the bounded projection is
  /// applied. Clients can therefore say “Concrete objects” without confusing
  /// this value with ``inventoryObjectCount`` or silently presenting a
  /// truncated row count as the World total.
  public let concreteObjectCount: Int
  public let notifications: [WorldNotificationSnapshot]

  /// Compatibility accessor for older clients.  It is intentionally derived
  /// from the canonical collection so a snapshot can never contain two copies
  /// of the same notification merely because a caller uses the old spelling.
  @available(*, deprecated, renamed: "notifications")
  public var reports: [WorldNotificationSnapshot] { notifications }
  public let inventoryObjectCount: Int
  /// Additive read completeness metadata. Older clients may omit it and
  /// decode the snapshot as ready.
  public let availability: WebProjectionAvailability

  private enum CodingKeys: String, CodingKey {
    case state, message, worlds, currentWorldID, selectedWorldID, worldName
    case container, focusedAgentID, primaryAgents, otherAgents, usingObjects, objectIndex, objects
    case notifications, reports
    case inventoryObjectCount, concreteObjectCount, availability
  }

  public init(
    state: WorldProjectionState,
    message: String? = nil,
    worlds: [WorldPickerEntry] = [],
    currentWorldID: String? = nil,
    selectedWorldID: String? = nil,
    worldName: String? = nil,
    container: WorldContainerSnapshot? = nil,
    focusedAgentID: String? = nil,
    primaryAgents: [WorldAgentSnapshot] = [],
    otherAgents: [WorldAgentSnapshot] = [],
    usingObjects: [WorldObjectSnapshot] = [],
    objectIndex: [WorldObjectSnapshot] = [],
    objects: [WorldObjectSnapshot] = [],
    notifications: [WorldNotificationSnapshot] = [],
    reports: [WorldNotificationSnapshot] = [],
    inventoryObjectCount: Int = 0,
    concreteObjectCount: Int = 0,
    availability: WebProjectionAvailability = .ready
  ) {
    self.state = state
    self.message = message
    self.worlds = worlds
    self.currentWorldID = currentWorldID
    self.selectedWorldID = selectedWorldID
    self.worldName = worldName
    self.container = container
    self.focusedAgentID = focusedAgentID
    self.primaryAgents = primaryAgents
    self.otherAgents = otherAgents
    self.usingObjects = usingObjects
    self.objectIndex = objectIndex
    self.objects = objects
    // New callers use `notifications`; old callers can still pass `reports`.
    // Prefer the canonical argument whenever it has content and otherwise
    // fall back to the legacy argument.  This keeps the common compatibility
    // initializer source-compatible without ever concatenating duplicates.
    self.notifications = notifications.isEmpty ? reports : notifications
    self.inventoryObjectCount = inventoryObjectCount
    self.concreteObjectCount = concreteObjectCount
    self.availability = availability
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    state = try values.decode(WorldProjectionState.self, forKey: .state)
    message = try values.decodeIfPresent(String.self, forKey: .message)
    worlds = try values.decode([WorldPickerEntry].self, forKey: .worlds)
    currentWorldID = try values.decodeIfPresent(String.self, forKey: .currentWorldID)
    selectedWorldID = try values.decodeIfPresent(String.self, forKey: .selectedWorldID)
    worldName = try values.decodeIfPresent(String.self, forKey: .worldName)
    container = try values.decodeIfPresent(WorldContainerSnapshot.self, forKey: .container)
    focusedAgentID = try values.decodeIfPresent(String.self, forKey: .focusedAgentID)
    primaryAgents = try values.decode([WorldAgentSnapshot].self, forKey: .primaryAgents)
    otherAgents = try values.decode([WorldAgentSnapshot].self, forKey: .otherAgents)
    // The World Using root projection was added after the first wire shape.
    // An older persisted/browser response simply has no installed-root list.
    usingObjects =
      try values.decodeIfPresent(
        [WorldObjectSnapshot].self,
        forKey: .usingObjects
      ) ?? []
    objectIndex =
      try values.decodeIfPresent(
        [WorldObjectSnapshot].self,
        forKey: .objectIndex
      ) ?? []
    objects = try values.decode([WorldObjectSnapshot].self, forKey: .objects)
    let hasCanonicalNotifications = values.contains(.notifications)
    notifications =
      hasCanonicalNotifications
      ? (try values.decodeIfPresent(
        [WorldNotificationSnapshot].self,
        forKey: .notifications
      ) ?? [])
      : (try values.decodeIfPresent(
        [WorldNotificationSnapshot].self,
        forKey: .reports
      ) ?? [])
    inventoryObjectCount = try values.decode(Int.self, forKey: .inventoryObjectCount)
    concreteObjectCount =
      try values.decodeIfPresent(Int.self, forKey: .concreteObjectCount)
      ?? objectIndex.count
    availability =
      try values.decodeIfPresent(
        WebProjectionAvailability.self,
        forKey: .availability
      ) ?? .ready
  }

  public func encode(to encoder: Encoder) throws {
    var values = encoder.container(keyedBy: CodingKeys.self)
    try values.encode(state, forKey: .state)
    try values.encodeIfPresent(message, forKey: .message)
    try values.encode(worlds, forKey: .worlds)
    try values.encodeIfPresent(currentWorldID, forKey: .currentWorldID)
    try values.encodeIfPresent(selectedWorldID, forKey: .selectedWorldID)
    try values.encodeIfPresent(worldName, forKey: .worldName)
    try values.encodeIfPresent(container, forKey: .container)
    try values.encodeIfPresent(focusedAgentID, forKey: .focusedAgentID)
    try values.encode(primaryAgents, forKey: .primaryAgents)
    try values.encode(otherAgents, forKey: .otherAgents)
    try values.encode(usingObjects, forKey: .usingObjects)
    try values.encode(objectIndex, forKey: .objectIndex)
    try values.encode(objects, forKey: .objects)
    // Encode only the canonical key.  `reports` is accepted solely when
    // decoding legacy snapshots.
    try values.encode(notifications, forKey: .notifications)
    try values.encode(inventoryObjectCount, forKey: .inventoryObjectCount)
    try values.encode(concreteObjectCount, forKey: .concreteObjectCount)
    try values.encode(availability, forKey: .availability)
  }

  public static let emptyMessage = "No world is selected."
  public static let unavailableMessage = "World data is unavailable."
}

public struct WorldObjectPageSnapshot: Codable, Equatable, Sendable {
  public let state: WorldProjectionState
  public let message: String?
  public let worldID: String?
  public let object: WorldObjectSnapshot?
  public let `interface`: JSONValue?
  public let availability: WebProjectionAvailability

  private enum CodingKeys: String, CodingKey {
    case state, message, worldID, object, `interface`, availability
  }

  public init(
    state: WorldProjectionState,
    message: String? = nil,
    worldID: String? = nil,
    object: WorldObjectSnapshot? = nil,
    interface: JSONValue? = nil,
    availability: WebProjectionAvailability = .ready
  ) {
    self.state = state
    self.message = message
    self.worldID = worldID
    self.object = object
    self.interface = interface
    self.availability = availability
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    state = try values.decode(WorldProjectionState.self, forKey: .state)
    message = try values.decodeIfPresent(String.self, forKey: .message)
    worldID = try values.decodeIfPresent(String.self, forKey: .worldID)
    object = try values.decodeIfPresent(WorldObjectSnapshot.self, forKey: .object)
    `interface` = try values.decodeIfPresent(JSONValue.self, forKey: .interface)
    availability =
      try values.decodeIfPresent(
        WebProjectionAvailability.self,
        forKey: .availability
      ) ?? .ready
  }
}

public enum WorldProjectionError: Error, Equatable, Sendable {
  case invalidSelector
  case invalidVisualIdentity
  case unavailable
}

/// The single canonical human-notification stream used by every presentation
/// surface.  A WorldRuntime retains ObjectSDK notifications and host-owned
/// restock notifications in separate durable collections for authority and
/// replay, but humans must not have to know that storage detail.
public enum WorldNotificationProjection {
  public static let defaultLimit = 100
  public static let maximumLimit = 128
  public static let maximumBytes = 256 * 1024

  /// Returns the retained rows in deterministic newest-first order before a
  /// presentation-specific limit is applied.  The ID tie-breaker makes equal
  /// timestamps stable across reloads and clients.
  public static func orderedSnapshots(from runtime: WorldRuntime) -> [WorldNotificationSnapshot] {
    let objectNotifications = runtime.reports.map { WorldNotificationSnapshot($0) }
    let restockNotifications = runtime.restockNotifications.map { WorldNotificationSnapshot($0) }
    let sorted = (objectNotifications + restockNotifications).sorted {
      if $0.timestamp == $1.timestamp { return $0.id > $1.id }
      return $0.timestamp > $1.timestamp
    }
    var seenIDs = Set<String>()
    return sorted.filter { seenIDs.insert($0.id).inserted }
  }

  /// Projects the one bounded stream exposed to a human client.  Invalid
  /// optional rows are omitted so one damaged report cannot hide healthy
  /// notifications from the same world.
  public static func snapshots(
    from runtime: WorldRuntime,
    limit: Int = 100,
    maximumBytes: Int = 256 * 1024
  ) -> [WorldNotificationSnapshot] {
    let valid = orderedSnapshots(from: runtime).filter { isRenderable($0) }
    return (try? bounded(valid, limit: limit, maximumBytes: maximumBytes)) ?? []
  }

  /// Resolves an exact ID, unique prefix, or (when a caller supplies one) a
  /// human-facing name through the same merged collection used by list/follow.
  public static func resolve(
    _ query: String,
    from runtime: WorldRuntime,
    listCommand: String = "khoros world notifications list"
  ) throws -> WorldNotificationSnapshot {
    try HumanSelectorResolver.resolve(
      query,
      among: orderedSnapshots(from: runtime).filter { isRenderable($0) },
      id: \.id,
      kind: "human notification",
      listCommand: listCommand
    ).value
  }

  /// Applies both the row count and aggregate wire-size limits to the common
  /// envelope.  Rows remain newest-first and the first oversized row ends the
  /// prefix so the result cannot contain a later, older row out of order.
  public static func bounded(
    _ notifications: [WorldNotificationSnapshot],
    limit: Int,
    maximumBytes: Int = 256 * 1024
  ) throws -> [WorldNotificationSnapshot] {
    guard limit > 0, maximumBytes > 0 else { return [] }
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    var projected: [WorldNotificationSnapshot] = []
    var usedBytes = 2
    let candidates =
      notifications
      .sorted {
        if $0.timestamp == $1.timestamp { return $0.id > $1.id }
        return $0.timestamp > $1.timestamp
      }
      .prefix(min(limit, maximumLimit))
    for notification in candidates {
      let encodedBytes = try encoder.encode(notification).count
      let separatorBytes = projected.isEmpty ? 0 : 1
      guard encodedBytes <= maximumBytes - usedBytes - separatorBytes else { break }
      projected.append(notification)
      usedBytes += encodedBytes + separatorBytes
    }
    return projected
  }

  /// Validation is deliberately source-aware.  Package lineage is not a
  /// human-notification field; it remains validated on the retained legacy
  /// ObjectReport before this projection is built.
  public static func isRenderable(_ notification: WorldNotificationSnapshot) -> Bool {
    guard InventoryIdentity.isValid(notification.id),
      InventoryIdentity.isValid(notification.worldID),
      InventoryIdentity.isValid(notification.objectID),
      InventoryIdentity.isValid(notification.inventoryObjectID),
      !notification.type.isEmpty
    else { return false }

    if notification.source == .restock {
      // Host-owned rows must carry their rule context explicitly.  This keeps
      // a hand-crafted or damaged `restock` envelope from being mistaken for
      // a complete exhaustion notice merely because its common fields look
      // valid.
      guard case .object(let metadata) = notification.sourceMetadata,
        [
          "restock_rule_id", "merchant_id", "target_stock", "total_cap", "total_created",
          "saleable_stock",
        ].allSatisfy({ metadata[$0] != nil }),
        case .string(let ruleID)? = metadata["restock_rule_id"], !ruleID.isEmpty,
        case .string(let merchantID)? = metadata["merchant_id"], !merchantID.isEmpty,
        case .number(let targetStock)? = metadata["target_stock"], targetStock.isFinite,
        case .number(let totalCap)? = metadata["total_cap"], totalCap.isFinite,
        case .number(let totalCreated)? = metadata["total_created"], totalCreated.isFinite,
        case .number(let saleableStock)? = metadata["saleable_stock"], saleableStock.isFinite
      else { return false }
    }

    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    return (try? encoder.encode(notification)) != nil
  }
}

/// A pure projection service. It creates a fresh runtime from persisted data
/// for each call and never persists, synchronizes, bootstraps, or accesses
/// credential and treasury material.
public final class WorldProjectionService: @unchecked Sendable {
  /// The World page reads persisted collections whose storage limits remain
  /// configurable. Presentation projections therefore carry independent,
  /// deterministic entry ceilings.
  static let maximumWorldPickerEntries = 128
  static let maximumOtherAgentEntries = 128
  static let maximumObjectEntries = 256

  /// The World response carries the merged object and host notifications.
  /// Keep their aggregate encoded size finite independently of the stored
  /// notification and World-document limits.
  static let maximumProjectedNotificationBytes = 256 * 1024

  /// Compatibility spelling for tests and hosts compiled against the old
  /// report projection.  The value is shared so the two names cannot drift.
  @available(*, deprecated, renamed: "maximumProjectedNotificationBytes")
  static let maximumProjectedReportBytes = maximumProjectedNotificationBytes
  /// Keep issue accumulation bounded before it reaches the shared public
  /// availability value.  This prevents a damaged world containing many bad
  /// rows from allocating an issue for every row in the document.
  private static let maximumAvailabilityIssues = 32

  public let layout: ProductLayout
  public let defaultWorldSelector: String?
  private let notificationLimit: Int
  private let readLockTimeout: TimeInterval?
  private let propagateOperationalFailures: Bool

  public init(
    layout: ProductLayout,
    defaultWorldSelector: String? = nil,
    reportLimit: Int = 32,
    readLockTimeout: TimeInterval? = nil,
    propagateOperationalFailures: Bool = false
  ) {
    self.layout = layout
    self.defaultWorldSelector = defaultWorldSelector
    self.notificationLimit = max(1, min(reportLimit, 128))
    self.readLockTimeout = readLockTimeout
    self.propagateOperationalFailures = propagateOperationalFailures
  }

  /// Canonical spelling for callers configuring the notification projection
  /// limit.  The `reportLimit` initializer above remains source-compatible
  /// with older hosts.
  public convenience init(
    layout: ProductLayout,
    defaultWorldSelector: String? = nil,
    notificationLimit: Int,
    readLockTimeout: TimeInterval? = nil,
    propagateOperationalFailures: Bool = false
  ) {
    self.init(
      layout: layout,
      defaultWorldSelector: defaultWorldSelector,
      reportLimit: notificationLimit,
      readLockTimeout: readLockTimeout,
      propagateOperationalFailures: propagateOperationalFailures
    )
  }

  /// Resolves the optional selector using the human catalog rules. The web
  /// transport calls ``snapshotExact`` so query selectors remain exact IDs.
  public func snapshot(
    world: String? = nil,
    container: String? = nil,
    focus: String? = nil
  ) throws -> WorldPageSnapshot {
    return try withReadContext { context in
      try snapshot(
        world: world ?? defaultWorldSelector,
        container: container,
        focus: focus,
        requireExactWorld: false,
        readContext: context
      )
    }
  }

  /// Projects using a context owned by the caller. This overload lets a Web
  /// router compose a World read with other reads without acquiring a second
  /// product lock.
  public func snapshot(
    world: String? = nil,
    container: String? = nil,
    focus: String? = nil,
    readContext: ProductReadContext
  ) throws -> WorldPageSnapshot {
    guard readContext.layout == layout else {
      throw WebProjectionFailure.invalidRequiredState
    }
    return try snapshot(
      world: world ?? defaultWorldSelector,
      container: container,
      focus: focus,
      requireExactWorld: false,
      readContext: readContext
    )
  }

  public func snapshotExact(
    world: String? = nil,
    container: String? = nil,
    focus: String? = nil
  ) throws -> WorldPageSnapshot {
    try withReadContext { context in
      try snapshot(
        world: world,
        container: container,
        focus: focus,
        requireExactWorld: true,
        readContext: context
      )
    }
  }

  /// Exact-selector World projection using an existing read transaction.
  public func snapshotExact(
    world: String? = nil,
    container: String? = nil,
    focus: String? = nil,
    readContext: ProductReadContext
  ) throws -> WorldPageSnapshot {
    guard readContext.layout == layout else {
      throw WebProjectionFailure.invalidRequiredState
    }
    return try snapshot(
      world: world,
      container: container,
      focus: focus,
      requireExactWorld: true,
      readContext: readContext
    )
  }

  public func objectSnapshot(
    world exactWorldID: String,
    object exactObjectID: String
  ) throws -> WorldObjectPageSnapshot {
    try withReadContext { context in
      try objectSnapshot(
        world: exactWorldID,
        object: exactObjectID,
        readContext: context
      )
    }
  }

  /// Exact object projection using an existing read transaction.
  public func objectSnapshot(
    world exactWorldID: String,
    object exactObjectID: String,
    readContext: ProductReadContext
  ) throws -> WorldObjectPageSnapshot {
    guard readContext.layout == layout else {
      throw WebProjectionFailure.invalidRequiredState
    }
    guard InventoryIdentity.isValid(exactWorldID), InventoryIdentity.isValid(exactObjectID)
    else { throw WorldProjectionError.invalidSelector }

    // The catalog is a required top-level dependency for this endpoint. Keep
    // failures while loading it outside the selected-world handling below so
    // a corrupt/missing catalog remains an operational error (and therefore
    // a Web 503 when this service is configured to propagate failures).
    let catalog: WorldCatalogStore
    do {
      catalog = try readContext.catalog()
    } catch let error as WebProjectionFailure {
      if propagateOperationalFailures { throw error }
      return unavailableObjectSnapshot(
        worldID: exactWorldID,
        issue: WebProjectionIssue(
          code: error == .productBusy ? "product_busy" : "world_catalog_unavailable",
          scope: "world_object"
        )
      )
    } catch {
      if propagateOperationalFailures { throw WebProjectionFailure.internalFailure }
      return unavailableObjectSnapshot(
        worldID: exactWorldID,
        issue: WebProjectionIssue(
          code: "world_catalog_unavailable",
          scope: "world_object"
        )
      )
    }

    do {
      return try readContext.withCanonicalRoot {
        guard let record = catalog.document.worlds.first(where: { $0.id == exactWorldID }) else {
          throw WorldProjectionError.invalidSelector
        }
        let document = try readContext.worldDocument(worldID: record.id)
        guard document.worldID == exactWorldID, document.credit != nil else {
          throw WorldProjectionError.unavailable
        }
        let runtime = try readContext.worldRuntime(worldID: record.id)
        guard let object = runtime.harness.findObject(exactObjectID),
          object !== runtime.harness.world
        else { throw WorldProjectionError.invalidSelector }
        let locations = try makeObjectLocationIndex(runtime: runtime)
        guard let location = locations.location(for: object) else {
          throw WorldProjectionError.invalidSelector
        }
        let objectDTO = try makeObjectPageSnapshot(
          object,
          location: location,
          runtime: runtime
        )
        return WorldObjectPageSnapshot(
          state: .available,
          worldID: exactWorldID,
          object: objectDTO,
          interface: try makeObjectManagementInterface(
            object,
            location: location,
            runtime: runtime
          )
        )
      }
    } catch WorldProjectionError.invalidSelector {
      throw WorldProjectionError.invalidSelector
    } catch WorldProjectionError.unavailable {
      return unavailableObjectSnapshot(
        worldID: exactWorldID,
        issue: WebProjectionIssue(
          code: "world_object_unavailable",
          scope: "world_object",
          subjectID: exactObjectID
        )
      )
    } catch let error as WebProjectionFailure {
      switch error {
      case .notInitialized, .missingRequiredResource:
        return unavailableObjectSnapshot(
          worldID: exactWorldID,
          issue: WebProjectionIssue(
            code: error == .missingRequiredResource
              ? "world_document_unavailable"
              : "world_not_initialized",
            scope: "world_object",
            subjectID: exactWorldID
          )
        )
      default:
        if propagateOperationalFailures { throw error }
        return unavailableObjectSnapshot(
          worldID: exactWorldID,
          issue: WebProjectionIssue(
            code: error == .productBusy ? "product_busy" : "world_object_unavailable",
            scope: "world_object",
            subjectID: exactWorldID
          )
        )
      }
    } catch {
      if propagateOperationalFailures { throw WebProjectionFailure.internalFailure }
      return unavailableObjectSnapshot(
        worldID: exactWorldID,
        issue: WebProjectionIssue(
          code: "world_object_unavailable",
          scope: "world_object",
          subjectID: exactWorldID
        )
      )
    }
  }

  public func projectWorld(
    world: String? = nil,
    container: String? = nil,
    focus: String? = nil
  ) throws -> WorldPageSnapshot {
    try snapshot(world: world, container: container, focus: focus)
  }

  public func projectObject(world: String, object: String) throws -> WorldObjectPageSnapshot {
    try objectSnapshot(world: world, object: object)
  }

  /// Returns one deterministic cursor page of every exact object in a World.
  /// The cursor is the last object ID returned by the previous page.  A
  /// missing cursor object is tolerated by seeking to the first greater ID,
  /// which lets a stored browser cursor survive deletion without duplicating
  /// or exposing an unbounded response.
  public func objectIndexSnapshot(
    world exactWorldID: String,
    cursor: String? = nil,
    limit requestedLimit: Int = 128
  ) throws -> WorldObjectIndexPageSnapshot {
    guard InventoryIdentity.isValid(exactWorldID) else {
      throw WorldProjectionError.invalidSelector
    }
    if let cursor, !InventoryIdentity.isValid(cursor) {
      throw WorldProjectionError.invalidSelector
    }
    guard (1...Self.maximumObjectEntries).contains(requestedLimit) else {
      throw WorldProjectionError.invalidSelector
    }

    return try withReadContext { context in
      try objectIndexSnapshot(
        world: exactWorldID,
        cursor: cursor,
        limit: requestedLimit,
        readContext: context
      )
    }
  }

  /// Cursor-paged exact-object projection using an existing read transaction.
  /// This is used by Web routes that already coordinate several reads under a
  /// single ProductReadContext.
  public func objectIndexSnapshot(
    world exactWorldID: String,
    cursor: String? = nil,
    limit requestedLimit: Int = 128,
    readContext: ProductReadContext
  ) throws -> WorldObjectIndexPageSnapshot {
    guard readContext.layout == layout else {
      throw WebProjectionFailure.invalidRequiredState
    }
    guard InventoryIdentity.isValid(exactWorldID),
      (1...Self.maximumObjectEntries).contains(requestedLimit),
      cursor == nil || InventoryIdentity.isValid(cursor!)
    else { throw WorldProjectionError.invalidSelector }

    do {
      let catalog = try readContext.catalog()
      return try readContext.withCanonicalRoot {
        guard let record = catalog.document.worlds.first(where: { $0.id == exactWorldID }) else {
          throw WorldProjectionError.invalidSelector
        }
        let document = try readContext.worldDocument(worldID: record.id)
        guard document.worldID == exactWorldID, document.credit != nil else {
          throw WorldProjectionError.unavailable
        }
        let runtime = try readContext.worldRuntime(worldID: record.id)
        let locationIndex = try makeObjectLocationIndex(runtime: runtime)
        let records = locationIndex.records
        let startIndex: Int
        if let cursor {
          startIndex = records.firstIndex(where: { $0.objectHash > cursor }) ?? records.count
        } else {
          startIndex = 0
        }
        let pageRecords = Array(records.dropFirst(startIndex).prefix(requestedLimit))
        let page = try pageRecords.map { location -> WorldObjectSnapshot in
          guard let object = runtime.harness.findObject(location.objectHash),
            object !== runtime.harness.world
          else { throw WorldProjectionError.unavailable }
          return try makeObjectPageSnapshot(
            object,
            location: location,
            runtime: runtime
          )
        }
        let nextCursor: String?
        if startIndex + page.count < records.count, let last = page.last {
          nextCursor = last.id
        } else {
          nextCursor = nil
        }
        return WorldObjectIndexPageSnapshot(
          state: .available,
          worldID: exactWorldID,
          objects: page,
          concreteObjectCount: records.count,
          nextCursor: nextCursor,
          availability: .ready
        )
      }
    } catch WorldProjectionError.invalidSelector {
      throw WorldProjectionError.invalidSelector
    } catch WorldProjectionError.unavailable {
      return WorldObjectIndexPageSnapshot(
        state: .unavailable,
        message: WorldPageSnapshot.unavailableMessage,
        worldID: exactWorldID,
        availability: WebProjectionAvailability(
          issues: [
            WebProjectionIssue(
              code: "world_object_index_unavailable",
              scope: "world_object_index",
              subjectID: exactWorldID
            )
          ]
        )
      )
    } catch let error as WebProjectionFailure {
      if propagateOperationalFailures { throw error }
      return WorldObjectIndexPageSnapshot(
        state: .unavailable,
        message: WorldPageSnapshot.unavailableMessage,
        worldID: exactWorldID,
        availability: WebProjectionAvailability(
          issues: [
            WebProjectionIssue(
              code: error == .productBusy ? "product_busy" : "world_object_index_unavailable",
              scope: "world_object_index",
              subjectID: exactWorldID
            )
          ]
        )
      )
    } catch {
      if propagateOperationalFailures { throw WebProjectionFailure.internalFailure }
      return WorldObjectIndexPageSnapshot(
        state: .unavailable,
        message: WorldPageSnapshot.unavailableMessage,
        worldID: exactWorldID,
        availability: WebProjectionAvailability(
          issues: [
            WebProjectionIssue(
              code: "world_object_index_unavailable",
              scope: "world_object_index",
              subjectID: exactWorldID
            )
          ]
        )
      )
    }
  }

  private func snapshot(
    world worldSelector: String?,
    container containerID: String?,
    focus focusID: String?,
    requireExactWorld: Bool,
    readContext: ProductReadContext
  ) throws -> WorldPageSnapshot {
    do {
      let catalog = try readContext.catalog()
      let inventory = try readContext.inventoryStore()
      let humanInventorySourceCount = inventory.humanInventoryObjects().count
      return try readContext.withCanonicalRoot {
        let worlds = Self.boundedWorldPickerEntries(
          catalog.allWorlds().map {
            WorldPickerEntry(
              id: $0.id,
              name: $0.name,
              isCurrent: catalog.document.currentWorldID == $0.id
            )
          }
        )
        guard !catalog.document.worlds.isEmpty else {
          return WorldPageSnapshot(
            state: .empty,
            message: WorldPageSnapshot.emptyMessage,
            worlds: worlds,
            currentWorldID: catalog.document.currentWorldID,
            inventoryObjectCount: humanInventorySourceCount
          )
        }

        let record: WorldCatalogRecord
        if let selector = worldSelector {
          guard !requireExactWorld || InventoryIdentity.isValid(selector) else {
            throw WorldProjectionError.invalidSelector
          }
          if requireExactWorld {
            guard let exact = catalog.document.worlds.first(where: { $0.id == selector }) else {
              throw WorldProjectionError.invalidSelector
            }
            record = exact
          } else {
            record = try catalog.resolve(selector)
          }
        } else {
          let selectedByDefault: WorldCatalogRecord?
          if requireExactWorld, let defaultWorldSelector {
            selectedByDefault = try catalog.resolve(defaultWorldSelector)
          } else {
            selectedByDefault = catalog.currentWorld
          }
          guard let current = selectedByDefault else {
            return WorldPageSnapshot(
              state: .empty,
              message: WorldPageSnapshot.emptyMessage,
              worlds: worlds,
              currentWorldID: catalog.document.currentWorldID,
              inventoryObjectCount: humanInventorySourceCount
            )
          }
          record = current
        }

        do {
          let document = try readContext.worldDocument(worldID: record.id)
          guard document.worldID == record.id, document.credit != nil else {
            throw WorldProjectionError.unavailable
          }
          let runtime = try readContext.worldRuntime(worldID: record.id)
          return try makeWorldSnapshot(
            runtime: runtime,
            worlds: worlds,
            currentWorldID: catalog.document.currentWorldID,
            selectedWorldID: record.id,
            containerID: containerID,
            focusID: focusID,
            inventoryObjectCount: humanInventorySourceCount
          )
        } catch WorldProjectionError.invalidSelector {
          throw WorldProjectionError.invalidSelector
        } catch WorldProjectionError.unavailable {
          return unavailableWorldSnapshot(
            worlds: worlds,
            currentWorldID: catalog.document.currentWorldID,
            selectedWorldID: record.id,
            worldName: record.name,
            inventoryObjectCount: humanInventorySourceCount,
            issue: WebProjectionIssue(
              code: "world_unavailable",
              scope: "world",
              subjectID: record.id
            )
          )
        } catch let error as WebProjectionFailure {
          switch error {
          case .notInitialized:
            return unavailableWorldSnapshot(
              worlds: worlds,
              currentWorldID: catalog.document.currentWorldID,
              selectedWorldID: record.id,
              worldName: record.name,
              inventoryObjectCount: humanInventorySourceCount,
              issue: WebProjectionIssue(
                code: "world_not_initialized",
                scope: "world",
                subjectID: record.id
              )
            )
          case .missingRequiredResource:
            // A catalog entry is itself useful to the picker even if its
            // document has disappeared.  Keep that index entry and expose a
            // typed unavailable state rather than turning the entire page
            // into an empty projection.
            return unavailableWorldSnapshot(
              worlds: worlds,
              currentWorldID: catalog.document.currentWorldID,
              selectedWorldID: record.id,
              worldName: record.name,
              inventoryObjectCount: humanInventorySourceCount,
              issue: WebProjectionIssue(
                code: "world_document_unavailable",
                scope: "world",
                subjectID: record.id
              )
            )
          default:
            if propagateOperationalFailures { throw error }
            return unavailableWorldSnapshot(
              worlds: worlds,
              currentWorldID: catalog.document.currentWorldID,
              selectedWorldID: record.id,
              worldName: record.name,
              inventoryObjectCount: humanInventorySourceCount,
              issue: WebProjectionIssue(
                code: "world_projection_unavailable",
                scope: "world",
                subjectID: record.id
              )
            )
          }
        } catch {
          if propagateOperationalFailures { throw WebProjectionFailure.internalFailure }
          return unavailableWorldSnapshot(
            worlds: worlds,
            currentWorldID: catalog.document.currentWorldID,
            selectedWorldID: record.id,
            worldName: record.name,
            inventoryObjectCount: humanInventorySourceCount,
            issue: WebProjectionIssue(
              code: "world_projection_unavailable",
              scope: "world",
              subjectID: record.id
            )
          )
        }
      }
    } catch WorldProjectionError.invalidSelector {
      throw WorldProjectionError.invalidSelector
    } catch let error as WebProjectionFailure {
      if propagateOperationalFailures { throw error }
      return unavailableWorldSnapshot(
        issue: WebProjectionIssue(
          code: error == .productBusy ? "product_busy" : "world_projection_unavailable",
          scope: "world"
        )
      )
    } catch {
      if propagateOperationalFailures { throw WebProjectionFailure.internalFailure }
      return unavailableWorldSnapshot(
        issue: WebProjectionIssue(
          code: "world_projection_unavailable",
          scope: "world"
        )
      )
    }
  }

  private func unavailableWorldSnapshot(
    worlds: [WorldPickerEntry] = [],
    currentWorldID: String? = nil,
    selectedWorldID: String? = nil,
    worldName: String? = nil,
    inventoryObjectCount: Int = 0,
    issue: WebProjectionIssue? = nil
  ) -> WorldPageSnapshot {
    WorldPageSnapshot(
      state: .unavailable,
      message: WorldPageSnapshot.unavailableMessage,
      worlds: worlds,
      currentWorldID: currentWorldID,
      selectedWorldID: selectedWorldID,
      worldName: worldName,
      inventoryObjectCount: inventoryObjectCount,
      availability: issue.map { WebProjectionAvailability(issues: [$0]) } ?? .ready
    )
  }

  private func unavailableObjectSnapshot(
    worldID: String,
    issue: WebProjectionIssue? = nil
  ) -> WorldObjectPageSnapshot {
    WorldObjectPageSnapshot(
      state: .unavailable,
      message: WorldPageSnapshot.unavailableMessage,
      worldID: worldID,
      availability: issue.map { WebProjectionAvailability(issues: [$0]) } ?? .ready
    )
  }

  private func withReadContext<Value>(
    _ body: (ProductReadContext) throws -> Value
  ) throws -> Value {
    let context = try ProductReadContext(
      layout: layout,
      acquisitionTimeout: readLockTimeout ?? 30
    )
    return try body(context)
  }

  private func makeWorldSnapshot(
    runtime: WorldRuntime,
    worlds: [WorldPickerEntry],
    currentWorldID: String?,
    selectedWorldID: String,
    containerID requestedContainerID: String?,
    focusID requestedFocusID: String?,
    inventoryObjectCount: Int
  ) throws -> WorldPageSnapshot {
    var issues: [WebProjectionIssue] = []

    func recordIssue(code: String, scope: String, subjectID: String? = nil) {
      guard issues.count < Self.maximumAvailabilityIssues else { return }
      let publicSubjectID = subjectID.flatMap {
        InventoryIdentity.isValid($0) ? $0 : nil
      }
      issues.append(
        WebProjectionIssue(
          code: code,
          scope: scope,
          subjectID: publicSubjectID
        )
      )
    }

    let activeAgents = runtime.harness.activeAgents
    let activeByID = Dictionary(uniqueKeysWithValues: activeAgents.map { ($0.hash, $0) })
    var focusedAgent: Agent?
    var selectedContainer: MikroObject?

    if let requestedFocusID {
      guard InventoryIdentity.isValid(requestedFocusID) else {
        throw WorldProjectionError.invalidSelector
      }
      if let agent = activeByID[requestedFocusID] {
        focusedAgent = agent
        selectedContainer = agent.space.owner
      } else if let object = runtime.harness.findObject(requestedFocusID), object.container != nil {
        focusedAgent = nil
        selectedContainer = object
      } else {
        throw WorldProjectionError.invalidSelector
      }
    } else if let requestedContainerID {
      guard InventoryIdentity.isValid(requestedContainerID),
        let object = runtime.harness.findObject(requestedContainerID), object.container != nil
      else { throw WorldProjectionError.invalidSelector }
      focusedAgent = nil
      selectedContainer = object
    } else {
      focusedAgent = nil
      selectedContainer = runtime.harness.world
    }

    guard let selectedContainer, let selectedSpace = selectedContainer.container else {
      throw WorldProjectionError.unavailable
    }
    let selectedContainerDTO = WorldContainerSnapshot(
      id: selectedContainer.hash,
      name: selectedContainer.name,
      path: objectPath(selectedContainer, runtime: runtime),
      parentContainerID: selectedContainer.parentSpace?.owner.hash
    )

    let primary: [Agent]
    if let focusedAgent {
      let nearby =
        activeAgents
        .filter { $0.hash != focusedAgent.hash && $0.space === selectedSpace }
        .sorted {
          let leftDistance = $0.coordinate.manhattanDistance(to: focusedAgent.coordinate)
          let rightDistance = $1.coordinate.manhattanDistance(to: focusedAgent.coordinate)
          return leftDistance == rightDistance ? $0.hash < $1.hash : leftDistance < rightDistance
        }
      primary = [focusedAgent] + Array(nearby.prefix(2))
    } else {
      primary =
        activeAgents
        .filter { $0.space === selectedSpace }
        .sorted {
          let leftDistance = $0.coordinate.manhattanDistance(to: .origin)
          let rightDistance = $1.coordinate.manhattanDistance(to: .origin)
          return leftDistance == rightDistance ? $0.hash < $1.hash : leftDistance < rightDistance
        }
        .prefix(3)
        .map { $0 }
    }
    let primaryIDs = Set(primary.map(\.hash))
    let primaryDTO = primary.compactMap { agent -> WorldAgentSnapshot? in
      do {
        return try makeAgentSnapshot(
          agent,
          focused: agent.hash == focusedAgent?.hash,
          runtime: runtime
        )
      } catch {
        recordIssue(code: "agent_unavailable", scope: "agent", subjectID: agent.hash)
        return nil
      }
    }
    let otherDTO =
      activeAgents
      .filter { !primaryIDs.contains($0.hash) }
      .sorted { $0.hash < $1.hash }
      .compactMap { agent -> WorldAgentSnapshot? in
        do {
          return try makeAgentSnapshot(agent, focused: false, runtime: runtime)
        } catch {
          recordIssue(code: "agent_unavailable", scope: "agent", subjectID: agent.hash)
          return nil
        }
      }
    let objectDTO = selectedSpace.items.compactMap { item -> WorldObjectSnapshot? in
      do {
        return try makeObjectSnapshot(
          item.object,
          parent: selectedSpace,
          coordinate: item.coordinate,
          runtime: runtime
        )
      } catch {
        recordIssue(code: "object_unavailable", scope: "world_object", subjectID: item.object.hash)
        return nil
      }
    }
    // Human-facing Using roots are a world-level navigation surface, not a
    // second interpretation of the selected map cell. Keep this projection
    // independent from the physical occupancy list so a container's children
    // and merchant stock cannot appear as installed applications.
    let usingObjectDTO = runtime.worldUsingObjects().prefix(Self.maximumObjectEntries).compactMap {
      object -> WorldObjectSnapshot? in
      do {
        return try makeUsingObjectSnapshot(object, runtime: runtime)
      } catch {
        recordIssue(code: "using_object_unavailable", scope: "world_using", subjectID: object.hash)
        return nil
      }
    }
    // The universal index is derived from the authoritative structural graph,
    // not from Inventory records and not from the selected map container.  It
    // therefore keeps exact identities visible while an object moves between
    // a World space, a nested container, an agent holding, or a fixed
    // attachment such as the Backpack.
    let locationIndex = try makeObjectLocationIndex(runtime: runtime)
    let concreteObjectCount = locationIndex.records.count
    let indexedObjectDTO = locationIndex.records.prefix(Self.maximumObjectEntries).compactMap {
      location -> WorldObjectSnapshot? in
      do {
        guard let object = runtime.harness.findObject(location.objectHash),
          object !== runtime.harness.world
        else { throw WorldProjectionError.unavailable }
        return try makeObjectPageSnapshot(
          object,
          location: location,
          runtime: runtime
        )
      } catch {
        recordIssue(
          code: "object_index_entry_unavailable",
          scope: "world_object_index",
          subjectID: location.objectHash
        )
        return nil
      }
    }
    let notifications = projectedNotifications(runtime, recordIssue: recordIssue)
    return WorldPageSnapshot(
      state: .available,
      worlds: worlds,
      currentWorldID: currentWorldID,
      selectedWorldID: selectedWorldID,
      worldName: runtime.document.worldName,
      container: selectedContainerDTO,
      focusedAgentID: primaryDTO.first(where: \.isFocused)?.id,
      primaryAgents: primaryDTO,
      otherAgents: Self.boundedOtherAgentEntries(otherDTO),
      usingObjects: Array(usingObjectDTO),
      objectIndex: Array(indexedObjectDTO),
      objects: Self.boundedObjectEntries(objectDTO),
      notifications: notifications,
      inventoryObjectCount: inventoryObjectCount,
      concreteObjectCount: concreteObjectCount,
      availability: WebProjectionAvailability(issues: issues)
    )
  }

  /// Projects retained notifications independently.  One malformed optional
  /// notification must not discard a valid notification prefix or make the whole World page
  /// unavailable.  The callback keeps the same bounded issue accumulator as
  /// agents and world objects.
  private func projectedNotifications(
    _ runtime: WorldRuntime,
    recordIssue: (String, String, String?) -> Void
  ) -> [WorldNotificationSnapshot] {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    // Validate the merged stream before applying the row limit.  Otherwise a
    // malformed newest row could hide an older valid row even though the
    // projection contract promises that optional damaged records do not make
    // the whole human feed disappear.
    let candidates = WorldNotificationProjection.orderedSnapshots(from: runtime)
    var valid: [WorldNotificationSnapshot] = []
    valid.reserveCapacity(candidates.count)
    for notification in candidates {
      do {
        // Validate both serialization and the public identity contract before
        // passing a row to the bounded aggregate helper.  JSONEncoder also
        // rejects non-finite JSONValue numbers here.
        guard WorldNotificationProjection.isRenderable(notification) else {
          throw WorldProjectionError.unavailable
        }
        _ = try encoder.encode(notification)
        valid.append(notification)
      } catch {
        recordIssue("notification_unavailable", "notification", notification.id)
      }
    }
    do {
      return try WorldNotificationProjection.bounded(
        valid,
        limit: notificationLimit,
        maximumBytes: Self.maximumProjectedNotificationBytes
      )
    } catch {
      recordIssue("notification_unavailable", "notifications", nil)
      return []
    }
  }

  /// Projects the newest notification prefix that fits within a single bounded
  /// browser response segment. The result remains newest-first; an oversized
  /// notification ends the prefix rather than allowing a retained payload to exceed
  /// the transport budget.
  static func boundedNotifications(
    _ notifications: [ObjectReport],
    limit: Int,
    maximumBytes: Int = maximumProjectedNotificationBytes
  ) throws -> [WorldNotificationSnapshot] {
    try WorldNotificationProjection.bounded(
      notifications.map { WorldNotificationSnapshot($0) },
      limit: limit,
      maximumBytes: maximumBytes
    )
  }

  /// Compatibility spelling for callers using the old report terminology.
  /// New projection code should call ``boundedNotifications``.
  @available(*, deprecated, renamed: "boundedNotifications")
  static func boundedReports(
    _ reports: [ObjectReport],
    limit: Int,
    maximumBytes: Int = maximumProjectedNotificationBytes
  ) throws -> [WorldNotificationSnapshot] {
    try boundedNotifications(reports, limit: limit, maximumBytes: maximumBytes)
  }

  static func boundedWorldPickerEntries(
    _ entries: [WorldPickerEntry]
  ) -> [WorldPickerEntry] {
    Array(entries.prefix(maximumWorldPickerEntries))
  }

  static func boundedOtherAgentEntries(
    _ entries: [WorldAgentSnapshot]
  ) -> [WorldAgentSnapshot] {
    Array(entries.prefix(maximumOtherAgentEntries))
  }

  static func boundedObjectEntries(
    _ entries: [WorldObjectSnapshot]
  ) -> [WorldObjectSnapshot] {
    Array(entries.prefix(maximumObjectEntries))
  }

  private func makeAgentSnapshot(
    _ agent: Agent,
    focused: Bool,
    runtime: WorldRuntime
  ) throws -> WorldAgentSnapshot {
    let primaryHeldObject = try agent.primaryHeldObject.map {
      WorldHeldObjectSnapshot(visual: try StableVisualIdentity.snapshot(for: $0.hash))
    }
    return WorldAgentSnapshot(
      id: agent.hash,
      name: agent.name,
      containerID: agent.space.owner.hash,
      coordinate: WorldCoordinateSnapshot(agent.coordinate),
      path: runtime.harness.agentPath(agent),
      visual: try StableVisualIdentity.snapshot(for: agent.hash),
      primaryHeldObject: primaryHeldObject,
      isFocused: focused
    )
  }

  private func makeObjectSnapshot(
    _ object: MikroObject,
    parent: Space,
    coordinate: Coordinate,
    runtime: WorldRuntime
  ) throws -> WorldObjectSnapshot {
    let lineage = try visibleLineage(for: object, runtime: runtime)
    return WorldObjectSnapshot(
      id: object.hash,
      sourceID: lineage?.inventoryObjectID,
      sourceRevision: lineage?.inventoryRevision,
      definitionID: lineage?.definitionID,
      definitionHash: lineage?.packageHash,
      definitionNodeKey: lineage?.definitionNodeKey,
      materializationOperationID: lineage?.materializationOperationID,
      materializationReason: lineage.map {
        materializationReasonDescription($0.materializationReason)
      },
      name: humanObjectName(object, lineage: lineage),
      type: object.typeName,
      summary: object.summary,
      coordinate: WorldCoordinateSnapshot(coordinate),
      hasContainer: object.container != nil,
      canMove: !(object is AnchoredWorldObject),
      canDelete: !(object is AnchoredWorldObject),
      deleteBlockReason: object is AnchoredWorldObject ? "protected anchored object" : nil,
      locationKind: parent.owner === runtime.harness.world ? "world-space" : "container-space",
      path: objectPath(object, parent: parent, coordinate: coordinate, runtime: runtime),
      visual: try StableVisualIdentity.snapshot(for: object.hash)
    )
  }

  private func makeUsingObjectSnapshot(
    _ object: MikroObject,
    runtime: WorldRuntime
  ) throws -> WorldObjectSnapshot {
    let lineage = try visibleLineage(for: object, runtime: runtime)
    return WorldObjectSnapshot(
      id: object.hash,
      sourceID: lineage?.inventoryObjectID,
      sourceRevision: lineage?.inventoryRevision,
      definitionID: lineage?.definitionID,
      definitionHash: lineage?.packageHash,
      definitionNodeKey: lineage?.definitionNodeKey,
      materializationOperationID: lineage?.materializationOperationID,
      materializationReason: lineage.map {
        materializationReasonDescription($0.materializationReason)
      },
      name: humanObjectName(object, lineage: lineage),
      type: object.typeName,
      summary: object.summary,
      coordinate: object.coordinate.map(WorldCoordinateSnapshot.init),
      hasContainer: object.container != nil,
      canMove: !(object is AnchoredWorldObject),
      canDelete: !(object is AnchoredWorldObject),
      deleteBlockReason: object is AnchoredWorldObject ? "protected anchored object" : nil,
      locationKind: object.parentSpace?.owner === runtime.harness.world
        ? "world-space"
        : "container-space",
      path: objectPath(object, runtime: runtime),
      visual: try StableVisualIdentity.snapshot(for: object.hash)
    )
  }

  /// The object endpoint can resolve every exact registered object in the
  /// selected world. Unlike the map projection, an object carried by an agent
  /// or attached to an agent is not assigned a fabricated world coordinate.
  private func makeObjectPageSnapshot(
    _ object: MikroObject,
    location: AgentLocationRecord,
    runtime: WorldRuntime
  ) throws -> WorldObjectSnapshot {
    let lineage = try visibleLineage(for: object, runtime: runtime)
    let coordinate = object.coordinate.map(WorldCoordinateSnapshot.init)
    let path: String
    if location.owner != nil {
      // Agent-owned subtrees retain their complete canonical location even
      // when an attached container gives a nested object a local coordinate.
      // The generic Harness path loses that agent ownership root.
      path = location.locationPath.description
    } else if let parent = object.parentSpace, let objectCoordinate = object.coordinate {
      path = objectPath(object, parent: parent, coordinate: objectCoordinate, runtime: runtime)
    } else {
      path = location.locationPath.description
    }
    let attachmentRole = fixedAttachmentRole(
      object,
      location: location,
      runtime: runtime
    )
    let fixedAttachment = attachmentRole != nil
    let anchored = object is AnchoredWorldObject
    let locationKind: String
    if fixedAttachment {
      locationKind = "attachment"
    } else if location.owner?.holding != nil {
      locationKind = "holding"
    } else if location.owner != nil {
      locationKind = "agent-container"
    } else if object.parentSpace?.owner === runtime.harness.world {
      locationKind = "world-space"
    } else {
      locationKind = "container-space"
    }
    return WorldObjectSnapshot(
      id: object.hash,
      sourceID: lineage?.inventoryObjectID,
      sourceRevision: lineage?.inventoryRevision,
      definitionID: lineage?.definitionID,
      definitionHash: lineage?.packageHash,
      definitionNodeKey: lineage?.definitionNodeKey,
      materializationOperationID: lineage?.materializationOperationID,
      materializationReason: lineage.map {
        materializationReasonDescription($0.materializationReason)
      },
      name: humanObjectName(object, lineage: lineage),
      type: object.typeName,
      summary: object.summary,
      coordinate: coordinate,
      hasContainer: object.container != nil,
      canMove: canMove(object, location: location),
      fixedAttachment: fixedAttachment,
      attachmentRole: attachmentRole,
      canDrop: !fixedAttachment && location.owner?.holding != nil,
      canDelete: !fixedAttachment && !anchored,
      deleteBlockReason: fixedAttachment
        ? "The Backpack is a fixed agent attachment. Use backpack open or backpack close."
        : anchored ? "protected anchored object" : nil,
      pinEligible: true,
      locationKind: locationKind,
      path: path,
      visual: try StableVisualIdentity.snapshot(for: object.hash)
    )
  }

  /// Schema 9 has no source-less visible concrete objects.  Legacy schema 7/8
  /// projections retain their optional compatibility fields, but a migrated
  /// schema-9 graph fails closed instead of emitting a row that a client could
  /// mistake for a valid object.
  private func visibleLineage(
    for object: MikroObject,
    runtime: WorldRuntime
  ) throws -> ObjectLineage? {
    guard let lineage = object.lineage else {
      if runtime.document.schemaVersion >= WorldDocument.currentSchemaVersion {
        throw WorldProjectionError.unavailable
      }
      return nil
    }
    return lineage
  }

  /// Canonical human title for a concrete object. Persisted native runtime
  /// names retain legacy spellings such as `messager`; human projections use
  /// the verified first-party definition graph instead of leaking those
  /// compatibility details.
  private func humanObjectName(
    _ object: MikroObject,
    lineage: ObjectLineage?
  ) -> String {
    guard let lineage,
      FirstPartyPackageID.all.contains(lineage.packageID),
      let manifest = try? FirstPartyPackageCatalog.manifest(named: lineage.packageID)
    else { return object.name }
    if lineage.definitionNodeKey == "root" { return manifest.displayName }
    guard let owned = manifest.ownedObjects.first(where: { $0.id == lineage.definitionNodeKey })
    else { return object.name }
    let name = owned.object.name
    guard let first = name.first else { return object.name }
    return first.uppercased() + name.dropFirst()
  }

  private func materializationReasonDescription(_ reason: MaterializationReason) -> String {
    switch reason {
    case .deployment: return "deployment"
    case .humanInstall: return "human_install"
    case .explicitDuplicate: return "explicit_duplicate"
    case .agentProvisioning: return "agent_provisioning"
    case .template: return "template"
    case .restock: return "restock"
    case .objectOperation: return "object_operation"
    case .legacyMigration: return "legacy_migration"
    }
  }

  private func makeObjectLocationIndex(runtime: WorldRuntime) throws -> ObjectLocationIndex {
    let (maximumDepth, overflow) = runtime.harness.limits.maximumObjectInvocationDepth
      .multipliedReportingOverflow(by: 64)
    guard !overflow else {
      throw WorldProjectionError.unavailable
    }
    return try ObjectLocationIndex(
      world: runtime.harness.world,
      registeredObjects: runtime.harness.objects,
      agents: runtime.harness.agents,
      maxDepth: maximumDepth
    )
  }

  private func canMove(_ object: MikroObject, location: AgentLocationRecord) -> Bool {
    guard !(object is AnchoredWorldObject) else { return false }
    if object.parentSpace != nil && object.coordinate != nil { return true }
    return location.owner?.holding != nil
  }

  private func fixedAttachmentRole(
    _ object: MikroObject,
    location: AgentLocationRecord,
    runtime: WorldRuntime
  ) -> String? {
    guard location.owner?.holding == nil,
      runtime.harness.agents.contains(where: { $0.backpack === object })
    else { return nil }
    return "backpack"
  }

  /// Adapts the world runtime's object interface into the same bounded,
  /// presentation-safe contract used by the native Inventory projection.
  /// The runtime's raw interface is an internal product representation and
  /// includes fields such as declarative action implementation metadata which
  /// are not part of the web contract.
  private func makeObjectManagementInterface(
    _ object: MikroObject,
    location: AgentLocationRecord,
    runtime: WorldRuntime
  ) throws -> JSONValue {
    let raw = try runtime.worldManagementInterface(for: object.hash)
    guard case .object(let wrapper) = raw,
      let declared = wrapper["object"]
    else { throw WorldProjectionError.unavailable }
    let managementData = try JSONEncoder().encode(declared)
    let management = try JSONDecoder().decode(ObjectManagementInterface.self, from: managementData)
    let contract = WebProjectionService(layout: layout).managementContract(
      for: management
    )
    let contractData = try JSONEncoder().encode(contract)
    let encodedContract = try JSONDecoder().decode(JSONValue.self, from: contractData)
    guard case .object(var contractValues) = encodedContract else {
      throw WorldProjectionError.unavailable
    }
    // Top-level management fields are the object's reusable Inventory Config.
    // A concrete World object exposes only its Using surface: typed action
    // inputs, views, and human notifications.  Omitting the key entirely also
    // prevents Web clients from manufacturing an empty Config tab in World.
    contractValues.removeValue(forKey: "fields")
    let contractJSON = JSONValue.object(contractValues)
    return .object([
      "base": makeSafeObjectBaseInterface(object, location: location),
      "object": contractJSON,
    ])
  }

  /// A bounded subset of object identity and structural location for the
  /// browser. It intentionally excludes runtime state, public-data blobs,
  /// source configuration, credentials, and unbounded function metadata.
  private func makeSafeObjectBaseInterface(
    _ object: MikroObject,
    location: AgentLocationRecord
  ) -> JSONValue {
    let capabilities = object.capturedCapabilities
      .map(\.rawValue)
      .sorted()
      .prefix(32)
      .map(JSONValue.string)
    let functions = object.inspect().functions
      .prefix(64)
      .map {
        JSONValue.object([
          "name": .string(String($0.name.prefix(128))),
          "audience": .string($0.audience.rawValue),
        ])
      }
    let lineage: JSONValue
    if let objectLineage = object.lineage {
      lineage = .object([
        "inventory_object_id": .string(objectLineage.inventoryObjectID),
        "inventory_revision": .number(Double(objectLineage.inventoryRevision)),
        "deployment_id": .string(objectLineage.deploymentID),
        "definition_id": .string(objectLineage.definitionID),
        "definition_hash": .string(objectLineage.packageHash),
        "definition_node_key": .string(objectLineage.definitionNodeKey),
        "materialization_operation_id": .string(objectLineage.materializationOperationID),
        "materialization_reason": .string(
          materializationReasonDescription(objectLineage.materializationReason)
        ),
      ])
    } else {
      lineage = .null
    }
    return .object([
      "identity": .object([
        "object_id": .string(object.hash),
        "type": .string(String(object.typeName.prefix(256))),
        "name": .string(String(humanObjectName(object, lineage: object.lineage).prefix(256))),
        "instance_revision": .number(Double(object.instanceRevision)),
      ]),
      "location": .object([
        "container_id": object.parentSpace.map { .string($0.owner.hash) } ?? .null,
        "coordinate": object.coordinate.map { .string($0.description) } ?? .null,
        "structural_path": .string(location.locationPath.description),
        "anchored": .bool(object is AnchoredWorldObject),
      ]),
      "lineage": lineage,
      "capabilities": .array(Array(capabilities)),
      "functions": .array(functions),
    ])
  }

  private func objectPath(_ object: MikroObject, runtime: WorldRuntime) -> String {
    guard let parent = object.parentSpace, let coordinate = object.coordinate else {
      return object === runtime.harness.world ? "world" : object.hash
    }
    return objectPath(object, parent: parent, coordinate: coordinate, runtime: runtime)
  }

  private func objectPath(
    _ object: MikroObject,
    parent: Space,
    coordinate: Coordinate,
    runtime: WorldRuntime
  ) -> String {
    let parentPath = runtime.harness.spacePath(parent)
    return "\(parentPath)/\(coordinate)"
  }
}

public enum StableVisualIdentity {
  public static func snapshot(for exactHexID: String) throws -> WorldVisualIdentitySnapshot {
    guard InventoryIdentity.isValid(exactHexID), exactHexID.count == 32 else {
      throw WorldProjectionError.invalidVisualIdentity
    }
    let firstEnd = exactHexID.index(exactHexID.startIndex, offsetBy: 2)
    let secondEnd = exactHexID.index(firstEnd, offsetBy: 2)
    guard let firstByte = UInt8(String(exactHexID[..<firstEnd]), radix: 16),
      let secondByte = UInt8(String(exactHexID[firstEnd..<secondEnd]), radix: 16)
    else { throw WorldProjectionError.invalidVisualIdentity }
    return WorldVisualIdentitySnapshot(
      shapeIndex: Int(firstByte) / 32,
      colorIndex: Int(secondByte) % 12
    )
  }
}
