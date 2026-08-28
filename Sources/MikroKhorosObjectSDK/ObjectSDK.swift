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

// MARK: - Declarative definition graph

public struct ObjectDefinitionNode: Equatable, Codable, Sendable {
  public let key: ObjectDefinitionNodeKey
  public let objectType: String
  public let title: String
  public let subtitle: String
  public let ownedChildren: [ObjectDefinitionNodeKey]
  public let localOffset: Coordinate?

  public init(
    key: ObjectDefinitionNodeKey,
    objectType: String,
    title: String,
    subtitle: String,
    ownedChildren: [ObjectDefinitionNodeKey] = [],
    localOffset: Coordinate? = nil
  ) {
    self.key = key
    self.objectType = objectType
    self.title = title
    self.subtitle = subtitle
    self.ownedChildren = ownedChildren
    self.localOffset = localOffset
  }
}

public enum ObjectDefinitionExposure: String, Codable, Sendable {
  case generalSource
  case ownedChild
  case kernelOnly
}

public enum ObjectCapability: String, Codable, Hashable, Sendable {
  case container
  case humanUsing
  case agentAction
  case messaging
  case commerce
  case notification
  case navigation
  case fileSelection
}

public enum ManagementFieldControl: String, Codable, Sendable {
  case singleLine
  case multiline
  case integer
  case decimal
  case toggle
  case list
  case objectSelector
  case navigation
  case file
}

public enum ManagementOptionSource: Equatable, Codable, Sendable {
  case staticValues([ObjectValue])
  case dynamic(actionID: String)
}

/// A typed field definition shared by all human clients.
public struct ManagementField: Equatable, Codable, Sendable {
  public let id: String
  public let label: String
  public let help: String?
  public let control: ManagementFieldControl
  public let required: Bool
  public let secret: Bool
  public let defaultValue: ObjectValue?
  public let optionSource: ManagementOptionSource?

  public init(
    id: String,
    label: String,
    help: String? = nil,
    control: ManagementFieldControl = .singleLine,
    required: Bool = false,
    secret: Bool = false,
    defaultValue: ObjectValue? = nil,
    optionSource: ManagementOptionSource? = nil
  ) {
    self.id = id
    self.label = label
    self.help = help
    self.control = control
    self.required = required
    self.secret = secret
    self.defaultValue = defaultValue
    self.optionSource = optionSource
  }
}

public struct ConfigurationSchema: Equatable, Codable, Sendable {
  public let fields: [ManagementField]

  public init(fields: [ManagementField] = []) {
    self.fields = fields
  }
}

public struct UsingSchema: Equatable, Codable, Sendable {
  public let fields: [ManagementField]
  public let actions: [ObjectAction]
  public let views: [ObjectView]

  public init(
    fields: [ManagementField] = [],
    actions: [ObjectAction] = [],
    views: [ObjectView] = []
  ) {
    self.fields = fields
    self.actions = actions
    self.views = views
  }
}

public struct ObjectDefinition: Equatable, Codable, Sendable {
  public let id: ObjectDefinitionID
  public let version: SemanticVersion
  public let contentHash: ContentHash
  public let rootNode: ObjectDefinitionNode
  public let ownedNodes: [ObjectDefinitionNode]
  public let configuration: ConfigurationSchema
  public let using: UsingSchema
  public let presentation: ManagementPresentation?
  public let capabilities: Set<ObjectCapability>
  public let exposure: ObjectDefinitionExposure
  public let materializationPolicy: ObjectMaterializationPolicy

  private enum CodingKeys: String, CodingKey {
    case id
    case version
    case contentHash
    case rootNode
    case ownedNodes
    case configuration
    case using
    case presentation
    case capabilities
    case exposure
    case materializationPolicy
  }

  public init(
    id: ObjectDefinitionID,
    version: SemanticVersion,
    contentHash: ContentHash,
    rootNode: ObjectDefinitionNode,
    ownedNodes: [ObjectDefinitionNode] = [],
    configuration: ConfigurationSchema = ConfigurationSchema(),
    using: UsingSchema = UsingSchema(),
    presentation: ManagementPresentation? = nil,
    capabilities: Set<ObjectCapability> = [],
    exposure: ObjectDefinitionExposure = .generalSource,
    materializationPolicy: ObjectMaterializationPolicy = .ordinary
  ) {
    self.id = id
    self.version = version
    self.contentHash = contentHash
    self.rootNode = rootNode
    self.ownedNodes = ownedNodes
    self.configuration = configuration
    self.using = using
    self.presentation = presentation
    self.capabilities = capabilities
    self.exposure = exposure
    self.materializationPolicy = materializationPolicy
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(ObjectDefinitionID.self, forKey: .id)
    version = try container.decode(SemanticVersion.self, forKey: .version)
    contentHash = try container.decode(ContentHash.self, forKey: .contentHash)
    rootNode = try container.decode(ObjectDefinitionNode.self, forKey: .rootNode)
    ownedNodes =
      try container.decodeIfPresent(
        [ObjectDefinitionNode].self,
        forKey: .ownedNodes
      ) ?? []
    configuration =
      try container.decodeIfPresent(
        ConfigurationSchema.self,
        forKey: .configuration
      ) ?? ConfigurationSchema()
    using = try container.decodeIfPresent(UsingSchema.self, forKey: .using) ?? UsingSchema()
    presentation = try container.decodeIfPresent(
      ManagementPresentation.self,
      forKey: .presentation
    )
    capabilities =
      try container.decodeIfPresent(
        Set<ObjectCapability>.self,
        forKey: .capabilities
      ) ?? []
    exposure =
      try container.decodeIfPresent(
        ObjectDefinitionExposure.self,
        forKey: .exposure
      ) ?? .generalSource
    // Definitions written before materialization policies were introduced are
    // ordinary.  A verified artifact can therefore be decoded without
    // weakening the new Backpack policy for current definitions.
    materializationPolicy =
      try container.decodeIfPresent(
        ObjectMaterializationPolicy.self,
        forKey: .materializationPolicy
      ) ?? .ordinary
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(id, forKey: .id)
    try container.encode(version, forKey: .version)
    try container.encode(contentHash, forKey: .contentHash)
    try container.encode(rootNode, forKey: .rootNode)
    try container.encode(ownedNodes, forKey: .ownedNodes)
    try container.encode(configuration, forKey: .configuration)
    try container.encode(using, forKey: .using)
    try container.encodeIfPresent(presentation, forKey: .presentation)
    try container.encode(capabilities, forKey: .capabilities)
    try container.encode(exposure, forKey: .exposure)
    try container.encode(materializationPolicy, forKey: .materializationPolicy)
  }

  public var reference: ObjectDefinitionReference {
    ObjectDefinitionReference(id: id, version: version, contentHash: contentHash)
  }

  public var allNodes: [ObjectDefinitionNode] { [rootNode] + ownedNodes }

  public func node(for key: ObjectDefinitionNodeKey) -> ObjectDefinitionNode? {
    allNodes.first { $0.key == key }
  }
}

// MARK: - Human presentation contract

public enum ManagementRegionRole: String, Codable, Sendable {
  case context
  case navigation
  case collection
  case detail
  case composer
}

public struct ManagementRegion: Equatable, Codable, Sendable {
  public let id: String
  public let role: ManagementRegionRole
  public let viewID: String

  public init(id: String, role: ManagementRegionRole, viewID: String) {
    self.id = id
    self.role = role
    self.viewID = viewID
  }
}

public struct ManagementPresentation: Equatable, Codable, Sendable {
  public let regions: [ManagementRegion]

  public init(regions: [ManagementRegion] = []) {
    self.regions = regions
  }
}

public struct ObjectView: Equatable, Codable, Sendable {
  public let id: String
  public let title: String
  public let description: String?
  public let regionRole: ManagementRegionRole?

  public init(
    id: String,
    title: String,
    description: String? = nil,
    regionRole: ManagementRegionRole? = nil
  ) {
    self.id = id
    self.title = title
    self.description = description
    self.regionRole = regionRole
  }
}

public struct ObjectAction: Equatable, Codable, Sendable {
  public let id: String
  public let title: String
  public let operationID: String
  public let fields: [ManagementField]

  public init(
    id: String,
    title: String,
    operationID: String = "",
    fields: [ManagementField] = []
  ) {
    self.id = id
    self.title = title
    self.operationID = operationID.isEmpty ? id : operationID
    self.fields = fields
  }
}

public enum ManagementFieldPatch: Equatable, Codable, Sendable {
  case keepCurrent
  case set(ObjectValue)
  case clear
  case useFromGeneral
}

public enum ManagementValueState: String, Codable, Sendable {
  case defaultValue
  case local
  case inherited
  case cleared
  case unset
}

public struct ResolvedManagementFieldValue: Equatable, Codable, Sendable {
  public let fieldID: String
  public let currentValue: ObjectValue?
  public let effectiveValue: ObjectValue?
  public let defaultValue: ObjectValue?
  public let state: ManagementValueState
  public let secret: Bool

  public init(
    fieldID: String,
    currentValue: ObjectValue?,
    effectiveValue: ObjectValue?,
    defaultValue: ObjectValue? = nil,
    state: ManagementValueState,
    secret: Bool = false
  ) {
    self.fieldID = fieldID
    self.currentValue = currentValue
    self.effectiveValue = effectiveValue
    self.defaultValue = defaultValue
    self.state = state
    self.secret = secret
  }
}

// MARK: - Dynamic options and host-neutral requests

public struct ObjectManagementOptionRequest: Equatable, Codable, Sendable {
  public let worldID: WorldID?
  public let objectID: ObjectID?
  public let actionID: String
  public let fieldID: String
  public let query: String
  public let enteredValues: [String: ObjectValue]

  public init(
    worldID: WorldID? = nil,
    objectID: ObjectID? = nil,
    actionID: String,
    fieldID: String,
    query: String = "",
    enteredValues: [String: ObjectValue] = [:]
  ) {
    self.worldID = worldID
    self.objectID = objectID
    self.actionID = actionID
    self.fieldID = fieldID
    self.query = query
    self.enteredValues = enteredValues
  }
}

public struct ObjectManagementOption: Equatable, Codable, Sendable {
  public let value: ObjectValue
  public let label: String?
  public let summary: String?
  public let resolvedValues: [String: ObjectValue]

  public init(
    value: ObjectValue,
    label: String? = nil,
    summary: String? = nil,
    resolvedValues: [String: ObjectValue] = [:]
  ) {
    self.value = value
    self.label = label
    self.summary = summary
    self.resolvedValues = resolvedValues
  }
}

public struct ObjectHumanActionRequest: Equatable, Codable, Sendable {
  public let worldID: WorldID
  public let objectID: ObjectID
  public let actionID: String
  public let values: [String: ObjectValue]

  public init(
    worldID: WorldID,
    objectID: ObjectID,
    actionID: String,
    values: [String: ObjectValue] = [:]
  ) {
    self.worldID = worldID
    self.objectID = objectID
    self.actionID = actionID
    self.values = values
  }
}

public protocol ObjectHumanHost: Sendable {
  func resolveOptions(_ request: ObjectManagementOptionRequest) throws -> [ObjectManagementOption]
  func perform(_ request: ObjectHumanActionRequest) throws -> ObjectValue
}
