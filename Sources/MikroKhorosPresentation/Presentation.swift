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

import MikroKhorosApplication
import MikroKhorosDomain
import MikroKhorosObjectSDK

public struct InventorySourcePresentation: Equatable, Codable, Sendable {
  public let id: InventorySourceID
  public let title: String
  public let subtitle: String
  public let scope: String
  public let revision: UInt64
  public let deleted: Bool

  public init(
    id: InventorySourceID,
    title: String,
    subtitle: String,
    scope: String,
    revision: UInt64,
    deleted: Bool = false
  ) {
    self.id = id
    self.title = title
    self.subtitle = subtitle
    self.scope = scope
    self.revision = revision
    self.deleted = deleted
  }
}

public struct ConcreteObjectPresentation: Equatable, Codable, Sendable {
  public let id: ObjectID
  public let sourceID: InventorySourceID
  public let definitionNode: ObjectDefinitionNodeKey
  public let location: ObjectLocation
  public let revision: UInt64
  public let pinned: Bool

  public init(
    id: ObjectID,
    sourceID: InventorySourceID,
    definitionNode: ObjectDefinitionNodeKey,
    location: ObjectLocation,
    revision: UInt64,
    pinned: Bool = false
  ) {
    self.id = id
    self.sourceID = sourceID
    self.definitionNode = definitionNode
    self.location = location
    self.revision = revision
    self.pinned = pinned
  }
}

public struct InventoryProjection: Equatable, Codable, Sendable {
  public let general: [InventorySourcePresentation]
  public let worlds: [WorldID: [InventorySourcePresentation]]

  public init(
    general: [InventorySourcePresentation] = [],
    worlds: [WorldID: [InventorySourcePresentation]] = [:]
  ) {
    self.general = general
    self.worlds = worlds
  }
}

public struct WorldProjection: Equatable, Codable, Sendable {
  public let worldID: WorldID
  public let objects: [ConcreteObjectPresentation]

  public init(worldID: WorldID, objects: [ConcreteObjectPresentation]) {
    self.worldID = worldID
    self.objects = objects
  }
}

public struct ObjectInspectorProjection: Equatable, Codable, Sendable {
  public let overview: ConcreteObjectPresentation
  public let using: [String: ObjectValue]
  public let availableViews: [String]
  public let availableActions: [String]

  public init(
    overview: ConcreteObjectPresentation,
    using: [String: ObjectValue] = [:],
    availableViews: [String] = [],
    availableActions: [String] = []
  ) {
    self.overview = overview
    self.using = using
    self.availableViews = availableViews
    self.availableActions = availableActions
  }
}

public struct PresentationProjectionBuilder: Sendable {
  public init() {}

  /// Builds the bounded presentation model from Domain values supplied by an
  /// Application query.  Presentation deliberately does not accept a mutable
  /// World aggregate: Application owns that dependency and decides which
  /// exact instances are safe to expose.
  public func world(
    worldID: WorldID,
    objects: [ObjectInstance]
  ) -> WorldProjection {
    WorldProjection(
      worldID: worldID,
      objects: objects.map {
        ConcreteObjectPresentation(
          id: $0.id,
          sourceID: $0.lineage.sourceID,
          definitionNode: $0.lineage.definitionNode,
          location: $0.location,
          revision: $0.revision
        )
      }
    )
  }

  public func inspector(
    _ object: ObjectInstance,
    using: [String: ObjectValue] = [:],
    definition: ObjectDefinition? = nil
  ) -> ObjectInspectorProjection {
    ObjectInspectorProjection(
      overview: ConcreteObjectPresentation(
        id: object.id,
        sourceID: object.lineage.sourceID,
        definitionNode: object.lineage.definitionNode,
        location: object.location,
        revision: object.revision
      ),
      using: using,
      availableViews: definition?.using.views.map(\.id) ?? [],
      availableActions: definition?.using.actions.map(\.id) ?? []
    )
  }
}
