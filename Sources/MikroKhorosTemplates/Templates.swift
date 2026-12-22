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
import MikroKhorosDomain
import MikroKhorosObjectSDK

// MARK: - Selection and catalog

/// The source of a template as it is presented to a human.
///
/// The UI calls the second case “My template”.  Built-in compatibility and
/// migration metadata intentionally do not leak into the primary selector.
public enum WorldTemplateOrigin: String, Codable, Equatable, Sendable {
  case builtIn = "built-in"
  case user = "user"
}

public struct WorldTemplateCompatibilityIdentity: Codable, Equatable, Sendable {
  public let version: SemanticVersion
  public let contentHash: ContentHash
  public let trustedPackageContentHashes: [String: ContentHash]

  public init(
    version: SemanticVersion,
    contentHash: ContentHash,
    trustedPackageContentHashes: [String: ContentHash] = [:]
  ) {
    self.version = version
    self.contentHash = contentHash
    self.trustedPackageContentHashes = trustedPackageContentHashes
  }
}

/// A built-in choice is a descriptor.  Its materialization definition stays
/// in the host's artifact/template bridge; user templates carry their complete
/// immutable definition below.  This keeps old built-in hashes available
/// without substituting current bytes for a legacy application.
public struct BuiltInWorldTemplate: Codable, Equatable, Sendable {
  public let id: TemplateID
  public let version: SemanticVersion
  public let displayName: String
  public let summary: String
  public let contentHash: ContentHash?
  public let isDefault: Bool
  public let compatibility: [WorldTemplateCompatibilityIdentity]

  public init(
    id: TemplateID,
    version: SemanticVersion,
    displayName: String,
    summary: String,
    contentHash: ContentHash? = nil,
    isDefault: Bool = false,
    compatibility: [WorldTemplateCompatibilityIdentity] = []
  ) throws {
    guard WorldTemplateValidation.validIdentifier(id.rawValue),
      WorldTemplateValidation.validText(displayName, max: 128),
      WorldTemplateValidation.validText(summary, max: 512)
    else {
      throw WorldTemplateError.invalid("invalid built-in template descriptor")
    }
    self.id = id
    self.version = version
    self.displayName = displayName
    self.summary = summary
    self.contentHash = contentHash
    self.isDefault = isDefault
    self.compatibility = compatibility
  }

  public static var defaultKhoros: BuiltInWorldTemplate {
    // The current bytes and hash are supplied by the compatibility bridge. A
    // selector never silently changes an existing persisted application.
    try! BuiltInWorldTemplate(
      id: TemplateID("default-khoros"),
      version: SemanticVersion(major: 1, minor: 1, patch: 0),
      displayName: "default-khoros",
      summary: "The standard World foundation.",
      isDefault: true,
      compatibility: [
        WorldTemplateCompatibilityIdentity(
          version: SemanticVersion(major: 1, minor: 0, patch: 0),
          contentHash: ContentHash(
            "49b2abe3c8bd7337cfcd3c4593495a3c8115a87cab3122b227db9984e3b87adc"
          ),
          trustedPackageContentHashes: [
            "org.mikrokhoros.marketplace": ContentHash(
              "7a0109fc0c7a207c113f0edc13693b16fd08f617e55791602c2472d5ef14c8d5"
            )
          ]
        )
      ]
    )
  }

  /// Produces a descriptor for an exact historical identity while retaining
  /// the compatibility metadata of the current built-in.  Runtime code can
  /// therefore choose the old artifact by hash and still expose the current
  /// management overlay without treating old bytes as current bytes.
  public func resolvedDescriptor(
    for identity: WorldTemplateCompatibilityIdentity
  ) -> BuiltInWorldTemplate {
    try! BuiltInWorldTemplate(
      id: id,
      version: identity.version,
      displayName: displayName,
      summary: summary,
      contentHash: identity.contentHash,
      isDefault: false,
      compatibility: compatibility
    )
  }
}

public enum WorldTemplateSelection: Equatable, Codable, Sendable {
  case empty
  case builtIn(id: TemplateID)
  case user(
    id: TemplateID,
    version: SemanticVersion?,
    contentHash: ContentHash?
  )

  public static var `default`: WorldTemplateSelection {
    .builtIn(id: TemplateID("default-khoros"))
  }

  public static var defaultKhoros: WorldTemplateSelection { .default }

  private enum CodingKeys: String, CodingKey {
    case kind, id, version, contentHash
  }

  private enum Kind: String, Codable {
    case empty
    case builtIn = "built-in"
    case user
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let kind = try container.decode(Kind.self, forKey: .kind)
    switch kind {
    case .empty:
      self = .empty
    case .builtIn:
      self = .builtIn(id: try container.decode(TemplateID.self, forKey: .id))
    case .user:
      self = .user(
        id: try container.decode(TemplateID.self, forKey: .id),
        version: try container.decodeIfPresent(SemanticVersion.self, forKey: .version),
        contentHash: try container.decodeIfPresent(ContentHash.self, forKey: .contentHash)
      )
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .empty:
      try container.encode(Kind.empty, forKey: .kind)
    case .builtIn(let id):
      try container.encode(Kind.builtIn, forKey: .kind)
      try container.encode(id, forKey: .id)
    case .user(let id, let version, let contentHash):
      try container.encode(Kind.user, forKey: .kind)
      try container.encode(id, forKey: .id)
      try container.encodeIfPresent(version, forKey: .version)
      try container.encodeIfPresent(contentHash, forKey: .contentHash)
    }
  }
}

public struct WorldTemplateChoice: Codable, Equatable, Sendable {
  public let selection: WorldTemplateSelection
  public let origin: WorldTemplateOrigin
  public let id: TemplateID
  public let version: SemanticVersion
  public let displayName: String
  public let summary: String
  public let contentHash: ContentHash?
  public let isDefault: Bool

  public init(
    selection: WorldTemplateSelection,
    origin: WorldTemplateOrigin,
    id: TemplateID,
    version: SemanticVersion,
    displayName: String,
    summary: String,
    contentHash: ContentHash? = nil,
    isDefault: Bool = false
  ) {
    self.selection = selection
    self.origin = origin
    self.id = id
    self.version = version
    self.displayName = displayName
    self.summary = summary
    self.contentHash = contentHash
    self.isDefault = isDefault
  }
}

public enum WorldTemplateResolvedSelection: Equatable, Sendable {
  case empty
  case builtIn(BuiltInWorldTemplate)
  case user(UserWorldTemplateDefinition)
}

public final class WorldTemplateCatalog: @unchecked Sendable {
  public let builtIns: [BuiltInWorldTemplate]
  public let userStore: UserWorldTemplateStore?

  public init(
    builtIns: [BuiltInWorldTemplate] = [BuiltInWorldTemplate.defaultKhoros],
    userStore: UserWorldTemplateStore? = nil
  ) throws {
    guard Set(builtIns.map(\.id)).count == builtIns.count else {
      throw WorldTemplateError.invalid("duplicate built-in template identifier")
    }
    guard builtIns.filter(\.isDefault).count <= 1 else {
      throw WorldTemplateError.invalid("more than one default built-in template")
    }
    if !builtIns.isEmpty, let userStore,
      !Set(userStore.choices().map(\.id)).isDisjoint(with: Set(builtIns.map(\.id)))
    {
      throw WorldTemplateError.invalid("a user template cannot shadow a built-in template")
    }
    self.builtIns = builtIns.sorted { $0.id.rawValue < $1.id.rawValue }
    self.userStore = userStore
  }

  public static var standard: WorldTemplateCatalog { try! WorldTemplateCatalog() }

  public func choices(includeEmpty: Bool = true) -> [WorldTemplateChoice] {
    var result: [WorldTemplateChoice] = []
    if includeEmpty {
      result.append(
        WorldTemplateChoice(
          selection: .empty,
          origin: .builtIn,
          id: TemplateID("empty"),
          version: SemanticVersion(major: 1, minor: 0, patch: 0),
          displayName: "Empty",
          summary: "Start with no template objects."
        )
      )
    }
    result += builtIns.map {
      WorldTemplateChoice(
        selection: .builtIn(id: $0.id),
        origin: .builtIn,
        id: $0.id,
        version: $0.version,
        displayName: $0.displayName,
        summary: $0.summary,
        contentHash: $0.contentHash,
        isDefault: $0.isDefault
      )
    }
    if let userStore {
      result += userStore.choices().map {
        WorldTemplateChoice(
          selection: .user(id: $0.id, version: $0.version, contentHash: $0.contentHash),
          origin: .user,
          id: $0.id,
          version: $0.version,
          displayName: $0.displayName,
          summary: $0.summary,
          contentHash: $0.contentHash,
          isDefault: false
        )
      }
    }
    return result
  }

  public func resolve(_ selection: WorldTemplateSelection) throws -> WorldTemplateResolvedSelection
  {
    switch selection {
    case .empty:
      return .empty
    case .builtIn(let id):
      guard let descriptor = builtIns.first(where: { $0.id == id }) else {
        throw WorldTemplateError.notFound(id.rawValue)
      }
      return .builtIn(descriptor)
    case .user(let id, let version, let contentHash):
      guard version != nil || contentHash == nil else {
        throw WorldTemplateError.invalid("a user template hash requires a version")
      }
      guard let userStore else { throw WorldTemplateError.notFound(id.rawValue) }
      return .user(try userStore.resolve(id: id, version: version, contentHash: contentHash))
    }
  }

  /// Exact persisted identity resolution.  A version without its content
  /// hash is intentionally insufficient for a world document.
  public func resolvePersisted(
    origin: WorldTemplateOrigin,
    id: TemplateID,
    version: SemanticVersion,
    contentHash: ContentHash
  ) throws -> WorldTemplateResolvedSelection {
    switch origin {
    case .builtIn:
      guard
        let descriptor = builtIns.first(where: {
          $0.id == id && $0.version == version && $0.contentHash == contentHash
        })
      else {
        guard let current = builtIns.first(where: { $0.id == id }),
          let compatibility = current.compatibility.first(where: {
            $0.version == version && $0.contentHash == contentHash
          })
        else {
          throw WorldTemplateError.corrupt("unknown built-in template identity")
        }
        return .builtIn(current.resolvedDescriptor(for: compatibility))
      }
      return .builtIn(descriptor)
    case .user:
      guard let userStore else {
        throw WorldTemplateError.corrupt("user template store is unavailable")
      }
      return .user(
        try userStore.resolvePersisted(id: id, version: version, contentHash: contentHash))
    }
  }
}

// MARK: - World creation request

public struct WorldCreationRequest: Codable, Equatable, Sendable {
  public let name: String
  public let template: WorldTemplateSelection

  /// Omitting the field means an explicitly empty world at the API boundary.
  /// Human Web UI sends `.builtIn(default-khoros)` itself; this prevents a
  /// backend default from being confused with a user's intentional choice.
  public init(name: String, template: WorldTemplateSelection = .empty) throws {
    guard WorldTemplateValidation.validText(name, max: 128) else {
      throw WorldTemplateError.invalid("invalid world name")
    }
    self.name = name
    self.template = template
  }
}

public typealias CreateWorldRequest = WorldCreationRequest

// MARK: - User template definition

public enum WorldTemplateSourceScope: Codable, Equatable, Sendable {
  case general
  case world(WorldID)

  private enum CodingKeys: String, CodingKey { case kind, worldID }
  private enum Kind: String, Codable { case general, world }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    switch try container.decode(Kind.self, forKey: .kind) {
    case .general:
      self = .general
    case .world:
      self = .world(try container.decode(WorldID.self, forKey: .worldID))
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .general:
      try container.encode(Kind.general, forKey: .kind)
    case .world(let worldID):
      try container.encode(Kind.world, forKey: .kind)
      try container.encode(worldID, forKey: .worldID)
    }
  }
}

public struct UserWorldTemplateSource: Codable, Equatable, Sendable {
  public let id: InventorySourceID
  public let definition: ObjectDefinitionReference
  public let sourceRevision: UInt64
  public let scope: WorldTemplateSourceScope
  /// Only non-secret configuration values are captured.  Credential handles,
  /// private state, and management state never enter a template.
  public let configuration: [String: ObjectValue]
  public let displayName: String?

  public init(
    id: InventorySourceID,
    definition: ObjectDefinitionReference,
    sourceRevision: UInt64,
    scope: WorldTemplateSourceScope,
    configuration: [String: ObjectValue] = [:],
    displayName: String? = nil
  ) throws {
    guard WorldTemplateValidation.validIdentifier(id.rawValue), sourceRevision > 0,
      configuration.keys.allSatisfy(WorldTemplateValidation.validIdentifier),
      displayName.map({ WorldTemplateValidation.validText($0, max: 128) }) != false
    else {
      throw WorldTemplateError.invalid("invalid template source")
    }
    self.id = id
    self.definition = definition
    self.sourceRevision = sourceRevision
    self.scope = scope
    self.configuration = configuration
    self.displayName = displayName
  }
}

public struct UserWorldTemplateNode: Codable, Equatable, Sendable {
  public let id: TemplateNodeID
  public let parentID: TemplateNodeID?
  public let sourceID: InventorySourceID
  public let definition: ObjectDefinitionReference
  public let definitionNode: ObjectDefinitionNodeKey
  public let spaceID: SpaceID
  public let coordinate: Coordinate
  public let objectType: String
  public let title: String
  public let subtitle: String

  public init(
    id: TemplateNodeID,
    parentID: TemplateNodeID? = nil,
    sourceID: InventorySourceID,
    definition: ObjectDefinitionReference,
    definitionNode: ObjectDefinitionNodeKey,
    spaceID: SpaceID,
    coordinate: Coordinate,
    objectType: String,
    title: String,
    subtitle: String
  ) throws {
    guard WorldTemplateValidation.validIdentifier(id.rawValue),
      WorldTemplateValidation.validIdentifier(sourceID.rawValue),
      WorldTemplateValidation.validIdentifier(definitionNode.rawValue),
      WorldTemplateValidation.validIdentifier(spaceID.rawValue),
      parentID.map({ WorldTemplateValidation.validIdentifier($0.rawValue) }) != false,
      WorldTemplateValidation.validText(objectType, max: 128),
      WorldTemplateValidation.validText(title, max: 128),
      WorldTemplateValidation.validText(subtitle, max: 512),
      abs(coordinate.x) <= WorldTemplateValidation.coordinateLimit,
      abs(coordinate.y) <= WorldTemplateValidation.coordinateLimit
    else {
      throw WorldTemplateError.invalid("invalid template node")
    }
    self.id = id
    self.parentID = parentID
    self.sourceID = sourceID
    self.definition = definition
    self.definitionNode = definitionNode
    self.spaceID = spaceID
    self.coordinate = coordinate
    self.objectType = objectType
    self.title = title
    self.subtitle = subtitle
  }
}

public struct UserWorldTemplateDefinition: Codable, Equatable, Sendable {
  public static let currentSchemaVersion = 1

  public let schemaVersion: Int
  public let id: TemplateID
  public let version: SemanticVersion
  public let displayName: String
  public let summary: String
  public let sources: [UserWorldTemplateSource]
  public let nodes: [UserWorldTemplateNode]
  public let capturedFromWorldID: WorldID?
  public let capturedFromWorldName: String?
  public let createdAt: Date
  public let contentHash: ContentHash

  public init(
    schemaVersion: Int = UserWorldTemplateDefinition.currentSchemaVersion,
    id: TemplateID,
    version: SemanticVersion = SemanticVersion(major: 1, minor: 0, patch: 0),
    displayName: String,
    summary: String = "",
    sources: [UserWorldTemplateSource],
    nodes: [UserWorldTemplateNode],
    capturedFromWorldID: WorldID? = nil,
    capturedFromWorldName: String? = nil,
    createdAt: Date = Date()
  ) throws {
    try Self.validate(
      schemaVersion: schemaVersion,
      id: id,
      displayName: displayName,
      summary: summary,
      sources: sources,
      nodes: nodes
    )
    self.schemaVersion = schemaVersion
    self.id = id
    self.version = version
    self.displayName = displayName
    self.summary = summary
    self.sources = sources.sorted { $0.id.rawValue < $1.id.rawValue }
    self.nodes = nodes
    self.capturedFromWorldID = capturedFromWorldID
    self.capturedFromWorldName = capturedFromWorldName
    self.createdAt = createdAt
    self.contentHash = try Self.hashContent(
      schemaVersion: schemaVersion,
      id: id,
      version: version,
      displayName: displayName,
      summary: summary,
      sources: self.sources,
      nodes: nodes
    )
  }

  private enum CodingKeys: String, CodingKey {
    case schemaVersion, id, version, displayName, summary, sources, nodes
    case capturedFromWorldID, capturedFromWorldName, createdAt, contentHash
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
    let id = try container.decode(TemplateID.self, forKey: .id)
    let version = try container.decode(SemanticVersion.self, forKey: .version)
    let displayName = try container.decode(String.self, forKey: .displayName)
    let summary = try container.decode(String.self, forKey: .summary)
    let sources = try container.decode([UserWorldTemplateSource].self, forKey: .sources)
    let nodes = try container.decode([UserWorldTemplateNode].self, forKey: .nodes)
    let decodedHash = try container.decode(ContentHash.self, forKey: .contentHash)
    let createdAt = try container.decode(Date.self, forKey: .createdAt)
    try self.init(
      schemaVersion: schemaVersion,
      id: id,
      version: version,
      displayName: displayName,
      summary: summary,
      sources: sources,
      nodes: nodes,
      capturedFromWorldID: try container.decodeIfPresent(
        WorldID.self, forKey: .capturedFromWorldID),
      capturedFromWorldName: try container.decodeIfPresent(
        String.self, forKey: .capturedFromWorldName),
      createdAt: createdAt
    )
    guard decodedHash == contentHash else {
      throw WorldTemplateError.corrupt("template content hash does not match its definition")
    }
  }

  private struct Content: Codable {
    let schemaVersion: Int
    let id: TemplateID
    let version: SemanticVersion
    let displayName: String
    let summary: String
    let sources: [UserWorldTemplateSource]
    let nodes: [UserWorldTemplateNode]
  }

  private static func hashContent(
    schemaVersion: Int,
    id: TemplateID,
    version: SemanticVersion,
    displayName: String,
    summary: String,
    sources: [UserWorldTemplateSource],
    nodes: [UserWorldTemplateNode]
  ) throws -> ContentHash {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let data = try encoder.encode(
      Content(
        schemaVersion: schemaVersion,
        id: id,
        version: version,
        displayName: displayName,
        summary: summary,
        sources: sources.sorted { $0.id.rawValue < $1.id.rawValue },
        nodes: nodes
      ))
    return ContentHash(TemplateSHA256.hex(data))
  }

  private static func validate(
    schemaVersion: Int,
    id: TemplateID,
    displayName: String,
    summary: String,
    sources: [UserWorldTemplateSource],
    nodes: [UserWorldTemplateNode]
  ) throws {
    guard schemaVersion == currentSchemaVersion,
      WorldTemplateValidation.validIdentifier(id.rawValue),
      WorldTemplateValidation.validText(displayName, max: 128),
      summary.isEmpty || WorldTemplateValidation.validText(summary, max: 512),
      Set(sources.map(\.id)).count == sources.count,
      Set(nodes.map(\.id)).count == nodes.count
    else {
      throw WorldTemplateError.invalid("invalid user template definition")
    }
    let sourceIDs = Set(sources.map(\.id))
    let sourceDefinitions = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0.definition) })
    guard
      nodes.allSatisfy({
        sourceIDs.contains($0.sourceID) && sourceDefinitions[$0.sourceID] == $0.definition
      })
    else {
      throw WorldTemplateError.invalid("template node refers to an unknown source")
    }
    let nodeIDs = Set(nodes.map(\.id))
    guard
      nodes.allSatisfy({ node in
        node.parentID == nil || node.parentID != node.id && nodeIDs.contains(node.parentID!)
      })
    else {
      throw WorldTemplateError.invalid("template node has an invalid parent")
    }
    // A template is a graph, not a flat list.  Reject cycles before the graph
    // reaches a world materializer.
    var visiting = Set<TemplateNodeID>()
    var visited = Set<TemplateNodeID>()
    func visit(_ id: TemplateNodeID) throws {
      if visited.contains(id) { return }
      guard visiting.insert(id).inserted else {
        throw WorldTemplateError.invalid("template node graph contains a cycle")
      }
      if let parentID = nodes.first(where: { $0.id == id })?.parentID {
        try visit(parentID)
      }
      visiting.remove(id)
      visited.insert(id)
    }
    for node in nodes { try visit(node.id) }
  }
}

public typealias UserTemplateDefinition = UserWorldTemplateDefinition

// MARK: - Persistent user-template store

public enum UserWorldTemplateRecordState: String, Codable, Equatable, Sendable {
  case active
  case deleted
}

public struct UserWorldTemplateRecord: Codable, Equatable, Sendable {
  public let definition: UserWorldTemplateDefinition
  public let state: UserWorldTemplateRecordState
  public let isCurrent: Bool
  public let updatedAt: Date

  public init(
    definition: UserWorldTemplateDefinition,
    state: UserWorldTemplateRecordState = .active,
    isCurrent: Bool = true,
    updatedAt: Date = Date()
  ) {
    self.definition = definition
    self.state = state
    self.isCurrent = isCurrent
    self.updatedAt = updatedAt
  }

  public var id: TemplateID { definition.id }
  public var version: SemanticVersion { definition.version }
  public var displayName: String { definition.displayName }
  public var summary: String { definition.summary }
  public var contentHash: ContentHash { definition.contentHash }
}

public struct UserWorldTemplateStoreDocument: Codable, Equatable, Sendable {
  public static let currentSchemaVersion = 1

  public let schemaVersion: Int
  public var templates: [UserWorldTemplateRecord]

  public init(
    schemaVersion: Int = UserWorldTemplateStoreDocument.currentSchemaVersion,
    templates: [UserWorldTemplateRecord] = []
  ) throws {
    guard schemaVersion == Self.currentSchemaVersion else {
      throw WorldTemplateError.unsupportedSchema(schemaVersion)
    }
    self.schemaVersion = schemaVersion
    self.templates = templates
    try validate()
  }

  private enum CodingKeys: String, CodingKey { case schemaVersion, templates }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      schemaVersion: container.decode(Int.self, forKey: .schemaVersion),
      templates: container.decode([UserWorldTemplateRecord].self, forKey: .templates)
    )
  }

  public func validate() throws {
    guard schemaVersion == Self.currentSchemaVersion else {
      throw WorldTemplateError.unsupportedSchema(schemaVersion)
    }
    let identities = templates.map {
      "\($0.id.rawValue)\u{0}\($0.version)\u{0}\($0.contentHash.rawValue)"
    }
    guard Set(identities).count == identities.count else {
      throw WorldTemplateError.corrupt("duplicate user template identity")
    }
    let grouped = Dictionary(grouping: templates, by: \.id)
    guard
      grouped.values.allSatisfy({ records in
        records.filter { $0.state == .active && $0.isCurrent }.count <= 1
      })
    else {
      throw WorldTemplateError.corrupt("multiple current versions of a user template")
    }
  }
}

public struct UserWorldTemplateChoice: Codable, Equatable, Sendable {
  public let id: TemplateID
  public let version: SemanticVersion
  public let displayName: String
  public let summary: String
  public let contentHash: ContentHash
  public let state: UserWorldTemplateRecordState

  public init(record: UserWorldTemplateRecord) {
    id = record.id
    version = record.version
    displayName = record.displayName
    summary = record.summary
    contentHash = record.contentHash
    state = record.state
  }
}

/// Durable storage for human-authored templates.  The store is deliberately
/// independent of WorldPersistence: its caller owns the product lock and must
/// include this URL in the same recoverable transaction as a world mutation.
public final class UserWorldTemplateStore: @unchecked Sendable {
  public static let defaultRelativePath = ".mikrokhoros/templates.json"
  public static let defaultMaximumBytes = 16 * 1024 * 1024

  public let url: URL
  public let maximumBytes: Int
  public private(set) var document: UserWorldTemplateStoreDocument

  /// A read projection can outlive its product lock. Restrict it permanently
  /// before it escapes so a later lock cannot turn stale data into a write.
  package private(set) var isReadOnlySnapshot = false

  package func restrictToReadOnlySnapshot() {
    isReadOnlySnapshot = true
  }

  public init(
    document: UserWorldTemplateStoreDocument = try! UserWorldTemplateStoreDocument()
  ) {
    url = URL(fileURLWithPath: "/dev/null")
    maximumBytes = Self.defaultMaximumBytes
    self.document = document
  }

  public init(
    document: UserWorldTemplateStoreDocument,
    url: URL,
    maximumBytes: Int = UserWorldTemplateStore.defaultMaximumBytes
  ) throws {
    guard maximumBytes > 0 else {
      throw WorldTemplateError.invalid("invalid template store size limit")
    }
    self.url = url
    self.maximumBytes = maximumBytes
    self.document = document
  }

  public init(
    url: URL,
    maximumBytes: Int = UserWorldTemplateStore.defaultMaximumBytes,
    loadIfPresent: Bool = true
  ) throws {
    guard maximumBytes > 0 else {
      throw WorldTemplateError.invalid("invalid template store size limit")
    }
    self.url = url
    self.maximumBytes = maximumBytes
    if loadIfPresent, FileManager.default.fileExists(atPath: url.path) {
      let data = try Data(contentsOf: url)
      guard data.count <= maximumBytes else {
        throw WorldTemplateError.corrupt("template store exceeds its size limit")
      }
      do {
        document = try JSONDecoder().decode(UserWorldTemplateStoreDocument.self, from: data)
      } catch let error as WorldTemplateError {
        throw error
      } catch {
        throw WorldTemplateError.corrupt("template store cannot be decoded")
      }
    } else {
      document = try UserWorldTemplateStoreDocument()
    }
  }

  public static func loadDefault(
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
  ) throws -> UserWorldTemplateStore {
    try UserWorldTemplateStore(
      url: homeDirectory.appendingPathComponent(defaultRelativePath)
    )
  }

  public func choices(includeDeleted: Bool = false) -> [UserWorldTemplateChoice] {
    document.templates
      .filter { includeDeleted || $0.state == .active }
      .filter { includeDeleted || $0.isCurrent }
      .sorted {
        if $0.displayName != $1.displayName { return $0.displayName < $1.displayName }
        if $0.id != $1.id { return $0.id.rawValue < $1.id.rawValue }
        return $0.version < $1.version
      }
      .map(UserWorldTemplateChoice.init(record:))
  }

  public func records(includeDeleted: Bool = false) -> [UserWorldTemplateRecord] {
    document.templates
      .filter { includeDeleted || $0.state == .active }
      .sorted {
        if $0.id != $1.id { return $0.id.rawValue < $1.id.rawValue }
        return $0.version < $1.version
      }
  }

  public func resolve(
    id: TemplateID,
    version: SemanticVersion? = nil,
    contentHash: ContentHash? = nil
  ) throws -> UserWorldTemplateDefinition {
    let candidates = document.templates.filter {
      $0.state == .active && $0.id == id
        && (version == nil || $0.version == version)
        && (contentHash == nil || $0.contentHash == contentHash)
    }
    guard !candidates.isEmpty else { throw WorldTemplateError.notFound(id.rawValue) }
    if version != nil && contentHash != nil {
      guard candidates.count == 1 else {
        throw WorldTemplateError.corrupt("ambiguous template identity")
      }
      return candidates[0].definition
    }
    guard let current = candidates.first(where: \.isCurrent) else {
      throw WorldTemplateError.corrupt("user template has no current version")
    }
    return current.definition
  }

  public func resolvePersisted(
    id: TemplateID,
    version: SemanticVersion,
    contentHash: ContentHash,
    includeDeleted: Bool = true
  ) throws -> UserWorldTemplateDefinition {
    let candidates = document.templates.filter {
      $0.id == id && $0.version == version && $0.contentHash == contentHash
        && (includeDeleted || $0.state == .active)
    }
    guard candidates.count == 1 else {
      throw WorldTemplateError.corrupt("user template identity is not exact")
    }
    return candidates[0].definition
  }

  @discardableResult
  public func create(
    _ definition: UserWorldTemplateDefinition,
    persist: Bool = true
  ) throws -> UserWorldTemplateRecord {
    guard
      !document.templates.contains(where: {
        $0.id == definition.id && $0.version == definition.version
      })
    else {
      throw WorldTemplateError.invalid("a template with this id and version already exists")
    }
    let prior = document
    do {
      document.templates = document.templates.map { record in
        guard record.id == definition.id else { return record }
        return UserWorldTemplateRecord(
          definition: record.definition,
          state: record.state,
          isCurrent: false,
          updatedAt: record.updatedAt
        )
      }
      let record = UserWorldTemplateRecord(definition: definition)
      document.templates.append(record)
      try document.validate()
      if persist { try save() }
      return record
    } catch {
      document = prior
      throw error
    }
  }

  @discardableResult
  public func update(
    id: TemplateID,
    definition: UserWorldTemplateDefinition,
    persist: Bool = true
  ) throws -> UserWorldTemplateRecord {
    guard definition.id == id else { throw WorldTemplateError.invalid("template id cannot change") }
    guard document.templates.contains(where: { $0.id == id && $0.state == .active }) else {
      throw WorldTemplateError.notFound(id.rawValue)
    }
    return try create(definition, persist: persist)
  }

  public func delete(id: TemplateID, persist: Bool = true) throws {
    guard document.templates.contains(where: { $0.id == id && $0.state == .active }) else {
      throw WorldTemplateError.notFound(id.rawValue)
    }
    let prior = document
    do {
      document.templates = document.templates.map { record in
        guard record.id == id else { return record }
        return UserWorldTemplateRecord(
          definition: record.definition,
          state: .deleted,
          isCurrent: false,
          updatedAt: Date()
        )
      }
      try document.validate()
      if persist { try save() }
    } catch {
      document = prior
      throw error
    }
  }

  public func restore(_ document: UserWorldTemplateStoreDocument) throws {
    try document.validate()
    self.document = document
  }

  public func save() throws {
    guard !isReadOnlySnapshot else {
      throw WorldTemplateError.invalid("a read-only template snapshot cannot be persisted")
    }
    try document.validate()
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let data = try encoder.encode(document)
    guard data.count <= maximumBytes else {
      throw WorldTemplateError.invalid("template store exceeds its size limit")
    }
    let directory = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try data.write(to: url, options: [.atomic])
  }
}

public typealias WorldTemplateStore = UserWorldTemplateStore

// MARK: - World capture input and sanitized output

public struct WorldTemplateAgentSnapshot: Codable, Equatable, Sendable {
  public let id: AgentID
  public let equipmentObjectIDs: [ObjectID]
  public let holdingObjectIDs: [ObjectID]

  public init(
    id: AgentID,
    equipmentObjectIDs: [ObjectID] = [],
    holdingObjectIDs: [ObjectID] = []
  ) {
    self.id = id
    self.equipmentObjectIDs = equipmentObjectIDs
    self.holdingObjectIDs = holdingObjectIDs
  }

  public var custodyRootIDs: Set<ObjectID> {
    Set(equipmentObjectIDs + holdingObjectIDs)
  }
}

/// A read-only world projection supplied by World/Application.  The template
/// module does not import a runtime or an inventory implementation; this seam
/// is what makes one sanitizer usable by CLI, Web, and future clients.
public struct WorldTemplateObjectSnapshot: Codable, Equatable, Sendable {
  public let instance: ObjectInstance
  public let parentObjectID: ObjectID?
  public let definition: ObjectDefinition
  public let sourceScope: WorldTemplateSourceScope
  public let sourceConfiguration: [String: ObjectValue]
  public let sourceDisplayName: String?
  public let isUsing: Bool

  public init(
    instance: ObjectInstance,
    parentObjectID: ObjectID? = nil,
    definition: ObjectDefinition,
    sourceScope: WorldTemplateSourceScope = .general,
    sourceConfiguration: [String: ObjectValue] = [:],
    sourceDisplayName: String? = nil,
    isUsing: Bool = false
  ) {
    self.instance = instance
    self.parentObjectID = parentObjectID
    self.definition = definition
    self.sourceScope = sourceScope
    self.sourceConfiguration = sourceConfiguration
    self.sourceDisplayName = sourceDisplayName
    self.isUsing = isUsing
  }
}

public struct WorldTemplateWorldSnapshot: Codable, Equatable, Sendable {
  public let worldID: WorldID
  public let worldName: String
  public let objects: [WorldTemplateObjectSnapshot]
  public let agents: [WorldTemplateAgentSnapshot]
  public let usingObjectIDs: Set<ObjectID>
  public let fingerprint: String

  public init(
    worldID: WorldID,
    worldName: String,
    objects: [WorldTemplateObjectSnapshot],
    agents: [WorldTemplateAgentSnapshot] = [],
    usingObjectIDs: Set<ObjectID> = [],
    fingerprint: String? = nil
  ) throws {
    guard WorldTemplateValidation.validIdentifier(worldID.rawValue),
      WorldTemplateValidation.validText(worldName, max: 128)
    else { throw WorldTemplateError.invalid("invalid world template capture source") }
    self.worldID = worldID
    self.worldName = worldName
    self.objects = objects
    self.agents = agents
    self.usingObjectIDs = usingObjectIDs
    self.fingerprint =
      fingerprint
      ?? Self.makeFingerprint(
        worldID: worldID,
        worldName: worldName,
        objects: objects,
        agents: agents,
        usingObjectIDs: usingObjectIDs
      )
  }

  private struct FingerprintInput: Codable {
    let worldID: WorldID
    let worldName: String
    let objects: [FingerprintObject]
    let agents: [WorldTemplateAgentSnapshot]
    let usingObjectIDs: [ObjectID]
  }

  private struct FingerprintObject: Codable {
    let id: ObjectID
    let parentObjectID: ObjectID?
    let lineage: ObjectInstanceLineage
    let location: ObjectLocation
    let sourceScope: WorldTemplateSourceScope
    let sourceConfiguration: [String: ObjectValue]
    let isUsing: Bool
  }

  private static func makeFingerprint(
    worldID: WorldID,
    worldName: String,
    objects: [WorldTemplateObjectSnapshot],
    agents: [WorldTemplateAgentSnapshot],
    usingObjectIDs: Set<ObjectID>
  ) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let input = FingerprintInput(
      worldID: worldID,
      worldName: worldName,
      objects: objects.map { object in
        FingerprintObject(
          id: object.instance.id,
          parentObjectID: object.parentObjectID,
          lineage: object.instance.lineage,
          location: object.instance.location,
          sourceScope: object.sourceScope,
          sourceConfiguration: object.sourceConfiguration.filter { fieldID, _ in
            !(object.definition.configuration.fields.first { $0.id == fieldID }?.secret ?? false)
          },
          isUsing: object.isUsing
        )
      }.sorted { $0.id.rawValue < $1.id.rawValue },
      agents: agents.sorted { $0.id.rawValue < $1.id.rawValue },
      usingObjectIDs: usingObjectIDs.sorted { $0.rawValue < $1.rawValue }
    )
    guard let data = try? encoder.encode(input) else { return "" }
    return TemplateSHA256.hex(data)
  }
}

public enum WorldTemplateExclusionReason: String, Codable, Equatable, Sendable {
  case agentAttachment = "agent_attachment"
  case agentHolding = "agent_holding"
  case childOfAgentCustody = "child_of_agent_custody"
  case using = "using"
  case childOfUsing = "child_of_using"
  case fixedBackpack = "fixed_backpack"
}

public struct WorldTemplateExclusion: Codable, Equatable, Sendable {
  public let objectID: ObjectID
  public let reason: WorldTemplateExclusionReason
  public let ancestorObjectID: ObjectID?

  public init(
    objectID: ObjectID,
    reason: WorldTemplateExclusionReason,
    ancestorObjectID: ObjectID? = nil
  ) {
    self.objectID = objectID
    self.reason = reason
    self.ancestorObjectID = ancestorObjectID
  }
}

public struct WorldTemplateCaptureIssue: Codable, Equatable, Sendable {
  public let objectID: ObjectID?
  public let code: String
  public let message: String

  public init(objectID: ObjectID? = nil, code: String, message: String) {
    self.objectID = objectID
    self.code = code
    self.message = message
  }
}

public struct WorldTemplateCapturePreview: Codable, Equatable, Sendable {
  public let worldID: WorldID
  public let worldName: String
  public let worldFingerprint: String
  public let includedObjectCount: Int
  public let includedSourceCount: Int
  public let exclusions: [WorldTemplateExclusion]
  public let issues: [WorldTemplateCaptureIssue]

  public init(
    worldID: WorldID,
    worldName: String,
    worldFingerprint: String,
    includedObjectCount: Int,
    includedSourceCount: Int,
    exclusions: [WorldTemplateExclusion] = [],
    issues: [WorldTemplateCaptureIssue] = []
  ) {
    self.worldID = worldID
    self.worldName = worldName
    self.worldFingerprint = worldFingerprint
    self.includedObjectCount = includedObjectCount
    self.includedSourceCount = includedSourceCount
    self.exclusions = exclusions.sorted { $0.objectID.rawValue < $1.objectID.rawValue }
    self.issues = issues
  }

  public var canCreate: Bool { issues.isEmpty }
  public var excludedObjectCount: Int { exclusions.count }
}

public struct WorldTemplateCapturePlan: Codable, Equatable, Sendable {
  public let definition: UserWorldTemplateDefinition
  public let preview: WorldTemplateCapturePreview

  public init(definition: UserWorldTemplateDefinition, preview: WorldTemplateCapturePreview) {
    self.definition = definition
    self.preview = preview
  }
}

public typealias UserWorldTemplateCapturePreview = WorldTemplateCapturePreview
public typealias UserWorldTemplateCapturePlan = WorldTemplateCapturePlan

// MARK: - Deterministic world sanitizer

public struct WorldTemplateSanitizedCapture: Sendable {
  public let preview: WorldTemplateCapturePreview
  public let definition: UserWorldTemplateDefinition?

  public init(
    preview: WorldTemplateCapturePreview,
    definition: UserWorldTemplateDefinition?
  ) {
    self.preview = preview
    self.definition = definition
  }
}

/// Creates a user template from a complete world projection.  It preserves
/// ordinary objects, spatial placement, and parent/child composition while
/// removing state that belongs to a live world or an agent custody lifecycle.
public struct WorldTemplateSanitizer: Sendable {
  public init() {}

  public func preview(
    world: WorldTemplateWorldSnapshot
  ) throws -> WorldTemplateCapturePreview {
    try sanitize(world: world, makeDefinition: false).preview
  }

  public func sanitize(
    world: WorldTemplateWorldSnapshot,
    id: TemplateID,
    version: SemanticVersion = SemanticVersion(major: 1, minor: 0, patch: 0),
    displayName: String,
    summary: String = ""
  ) throws -> WorldTemplateSanitizedCapture {
    let result = try sanitize(world: world, makeDefinition: true)
    if let issue = result.preview.issues.first {
      if let objectID = issue.objectID {
        throw WorldTemplateError.objectUnmaterializable(objectID)
      }
      throw WorldTemplateError.invalid(issue.message)
    }
    guard let definition = result.definition else {
      throw WorldTemplateError.invalid("template cannot be created from this world")
    }
    let finalDefinition = try UserWorldTemplateDefinition(
      id: id,
      version: version,
      displayName: displayName,
      summary: summary,
      sources: definition.sources,
      nodes: definition.nodes,
      capturedFromWorldID: world.worldID,
      capturedFromWorldName: world.worldName
    )
    return WorldTemplateSanitizedCapture(
      preview: result.preview,
      definition: finalDefinition
    )
  }

  private struct ClassifiedObject {
    let object: WorldTemplateObjectSnapshot
    let exclusion: WorldTemplateExclusion?
  }

  private struct InternalResult {
    let preview: WorldTemplateCapturePreview
    let definition: UserWorldTemplateDefinition?
  }

  private func sanitize(
    world: WorldTemplateWorldSnapshot,
    makeDefinition: Bool
  ) throws -> InternalResult {
    var issues: [WorldTemplateCaptureIssue] = []
    var objectsByID: [ObjectID: WorldTemplateObjectSnapshot] = [:]
    for object in world.objects {
      guard objectsByID[object.instance.id] == nil else {
        issues.append(
          WorldTemplateCaptureIssue(
            objectID: object.instance.id,
            code: "template.duplicate_object",
            message: "the world projection contains the same object more than once"
          )
        )
        continue
      }
      objectsByID[object.instance.id] = object
    }

    let agentRoots = world.agents.reduce(into: Set<ObjectID>()) { result, agent in
      result.formUnion(agent.custodyRootIDs)
    }
    let usingRoots = world.usingObjectIDs.union(
      world.objects.compactMap { object in
        if case .restock = object.instance.lineage.reason { return object.instance.id }
        return object.isUsing ? object.instance.id : nil
      }
    )

    for object in world.objects {
      if let parentID = object.parentObjectID, objectsByID[parentID] == nil {
        issues.append(
          WorldTemplateCaptureIssue(
            objectID: object.instance.id,
            code: "template.parent_missing",
            message: "an object refers to a parent absent from the world projection"
          )
        )
      }
    }

    let parentByID = Dictionary(
      world.objects.map { ($0.instance.id, $0.parentObjectID) },
      uniquingKeysWith: { first, _ in first }
    )
    var classificationCache: [ObjectID: WorldTemplateExclusion?] = [:]
    var visiting = Set<ObjectID>()

    func classify(_ id: ObjectID) -> WorldTemplateExclusion? {
      if let cached = classificationCache[id] { return cached }
      guard let object = objectsByID[id] else { return nil }
      guard visiting.insert(id).inserted else {
        issues.append(
          WorldTemplateCaptureIssue(
            objectID: id,
            code: "template.parent_cycle",
            message: "the world object graph contains a parent cycle"
          )
        )
        return WorldTemplateExclusion(objectID: id, reason: .childOfAgentCustody)
      }
      defer { visiting.remove(id) }

      let direct: WorldTemplateExclusion?
      switch object.instance.location {
      case .attachment(_, let role):
        direct =
          role == .backpack
          ? WorldTemplateExclusion(objectID: id, reason: .fixedBackpack)
          : WorldTemplateExclusion(objectID: id, reason: .agentAttachment)
      case .holding:
        direct = WorldTemplateExclusion(objectID: id, reason: .agentHolding)
      case .space:
        if agentRoots.contains(id) {
          direct = WorldTemplateExclusion(objectID: id, reason: .agentAttachment)
        } else if usingRoots.contains(id) {
          direct = WorldTemplateExclusion(objectID: id, reason: .using)
        } else {
          direct = nil
        }
      }
      if let direct {
        classificationCache[id] = direct
        return direct
      }
      if let parentID = parentByID[id], let parentID {
        if let parentExclusion = classify(parentID) {
          let reason: WorldTemplateExclusionReason
          switch parentExclusion.reason {
          case .using, .childOfUsing:
            reason = .childOfUsing
          case .agentAttachment, .agentHolding, .childOfAgentCustody, .fixedBackpack:
            reason = .childOfAgentCustody
          }
          let result = WorldTemplateExclusion(
            objectID: id,
            reason: reason,
            ancestorObjectID: parentExclusion.ancestorObjectID ?? parentExclusion.objectID
          )
          classificationCache[id] = result
          return result
        }
      }
      classificationCache[id] = nil
      return nil
    }

    var classified: [ClassifiedObject] = []
    for object in world.objects.sorted(by: { $0.instance.id.rawValue < $1.instance.id.rawValue }) {
      classified.append(ClassifiedObject(object: object, exclusion: classify(object.instance.id)))
    }
    let exclusions = classified.compactMap(\.exclusion)
    let included = classified.filter { $0.exclusion == nil }.map(\.object)

    // A malformed parent is never silently dropped.  If it was an excluded
    // parent, the child was already excluded; otherwise it is an issue and the
    // resulting preview cannot be applied.
    for object in included {
      guard case .space(let spaceID, _) = object.instance.location,
        WorldTemplateValidation.validIdentifier(spaceID.rawValue)
      else {
        issues.append(
          WorldTemplateCaptureIssue(
            objectID: object.instance.id,
            code: "template.location_unmaterializable",
            message: "an included object has no materializable world location"
          )
        )
        continue
      }
      let lineage = object.instance.lineage
      guard lineage.sourceRevision > 0,
        WorldTemplateValidation.validIdentifier(lineage.sourceID.rawValue),
        lineage.definition == object.definition.reference,
        object.definition.exposure != .kernelOnly,
        object.definition.node(for: lineage.definitionNode) != nil
      else {
        issues.append(
          WorldTemplateCaptureIssue(
            objectID: object.instance.id,
            code: "template.object_unmaterializable",
            message: "an included object does not have a trusted materialization definition"
          )
        )
        continue
      }
      let declaredFields = Dictionary(
        object.definition.configuration.fields.map { ($0.id, $0) },
        uniquingKeysWith: { first, _ in first }
      )
      if Set(object.definition.configuration.fields.map(\.id)).count
        != object.definition.configuration.fields.count
      {
        issues.append(
          WorldTemplateCaptureIssue(
            objectID: object.instance.id,
            code: "template.definition_invalid",
            message: "an included object has duplicate configuration field IDs"
          )
        )
      }
      if object.sourceConfiguration.keys.contains(where: { declaredFields[$0] == nil }) {
        issues.append(
          WorldTemplateCaptureIssue(
            objectID: object.instance.id,
            code: "template.configuration_unmaterializable",
            message: "an included object contains an undeclared configuration field"
          )
        )
      }
    }

    var sourcesByID: [InventorySourceID: UserWorldTemplateSource] = [:]
    for object in included {
      guard object.instance.lineage.sourceRevision > 0,
        object.instance.lineage.definition == object.definition.reference
      else { continue }
      let declaredFields = Dictionary(
        object.definition.configuration.fields.map { ($0.id, $0) },
        uniquingKeysWith: { first, _ in first }
      )
      let sanitizedValues = object.sourceConfiguration.filter { fieldID, _ in
        guard let field = declaredFields[fieldID] else { return false }
        return !field.secret
      }
      guard
        let source = try? UserWorldTemplateSource(
          id: object.instance.lineage.sourceID,
          definition: object.definition.reference,
          sourceRevision: object.instance.lineage.sourceRevision,
          scope: object.sourceScope,
          configuration: sanitizedValues,
          displayName: object.sourceDisplayName
        )
      else { continue }
      if let existing = sourcesByID[source.id], existing != source {
        issues.append(
          WorldTemplateCaptureIssue(
            objectID: object.instance.id,
            code: "template.source_conflict",
            message: "one source ID has incompatible definitions or configuration"
          )
        )
      } else {
        sourcesByID[source.id] = source
      }
    }

    let preview = WorldTemplateCapturePreview(
      worldID: world.worldID,
      worldName: world.worldName,
      worldFingerprint: world.fingerprint,
      includedObjectCount: included.count,
      includedSourceCount: sourcesByID.count,
      exclusions: exclusions,
      issues: issues
    )
    guard makeDefinition, issues.isEmpty else {
      return InternalResult(preview: preview, definition: nil)
    }
    let nodes = try makeNodes(included)
    let definition = try UserWorldTemplateDefinition(
      id: TemplateID("capture-placeholder"),
      displayName: "Capture",
      sources: Array(sourcesByID.values),
      nodes: nodes,
      capturedFromWorldID: world.worldID,
      capturedFromWorldName: world.worldName
    )
    return InternalResult(preview: preview, definition: definition)
  }

  private func makeNodes(_ objects: [WorldTemplateObjectSnapshot]) throws -> [UserWorldTemplateNode]
  {
    let byID = Dictionary(
      objects.map { ($0.instance.id, $0) },
      uniquingKeysWith: { first, _ in first }
    )
    let children = Dictionary(grouping: objects) { $0.parentObjectID }
    var nodes: [UserWorldTemplateNode] = []
    var nodeIDByObjectID: [ObjectID: TemplateNodeID] = [:]

    func signature(_ object: WorldTemplateObjectSnapshot) -> String {
      let location: String
      switch object.instance.location {
      case .space(let spaceID, let coordinate):
        location = "\(spaceID.rawValue)\u{0}\(coordinate.x)\u{0}\(coordinate.y)"
      case .holding, .attachment:
        location = "custody"
      }
      let lineage = object.instance.lineage
      return [
        lineage.sourceID.rawValue,
        lineage.definition.id.rawValue,
        lineage.definition.version.description,
        lineage.definition.contentHash.rawValue,
        lineage.definitionNode.rawValue,
        location,
      ].joined(separator: "\u{0}")
    }

    func walk(_ object: WorldTemplateObjectSnapshot, path: String, siblingOrdinal: Int) throws {
      guard case .space(let spaceID, let coordinate) = object.instance.location else {
        throw WorldTemplateError.invalid("included object is not in a world space")
      }
      let nodePathSeed = "\(path)\u{0}\(signature(object))\u{0}\(siblingOrdinal)"
      let nodeID = TemplateNodeID(
        "node-\(TemplateSHA256.hex(Data(nodePathSeed.utf8)).prefix(32))"
      )
      guard nodeIDByObjectID[object.instance.id] == nil else {
        throw WorldTemplateError.invalid("object graph cannot assign a unique template node")
      }
      nodeIDByObjectID[object.instance.id] = nodeID
      nodes.append(
        try UserWorldTemplateNode(
          id: nodeID,
          parentID: object.parentObjectID.flatMap { nodeIDByObjectID[$0] },
          sourceID: object.instance.lineage.sourceID,
          definition: object.definition.reference,
          definitionNode: object.instance.lineage.definitionNode,
          spaceID: spaceID,
          coordinate: coordinate,
          objectType: object.definition.node(for: object.instance.lineage.definitionNode)!
            .objectType,
          title: object.definition.node(for: object.instance.lineage.definitionNode)!.title,
          subtitle: object.definition.node(for: object.instance.lineage.definitionNode)!.subtitle
        ))
      let childObjects = (children[object.instance.id] ?? []).sorted {
        let left = signature($0)
        let right = signature($1)
        if left != right { return left < right }
        return $0.instance.id.rawValue < $1.instance.id.rawValue
      }
      for (index, child) in childObjects.enumerated() {
        try walk(child, path: nodePathSeed, siblingOrdinal: index)
      }
    }

    let roots = (children[nil] ?? []).sorted {
      let left = signature($0)
      let right = signature($1)
      if left != right { return left < right }
      return $0.instance.id.rawValue < $1.instance.id.rawValue
    }
    for (index, root) in roots.enumerated() {
      try walk(root, path: "root", siblingOrdinal: index)
    }
    guard nodes.count == byID.count else {
      throw WorldTemplateError.invalid("included object graph has an unreachable node")
    }
    return nodes
  }
}

// MARK: - Template application planning

public enum WorldTemplateSourceAction: Codable, Equatable, Sendable {
  case reuseGeneral
  case reuseWorld(WorldID)
  /// Copy a source bound to another World into the destination.  Applying a
  /// template must not silently move or invalidate the source World.
  case duplicateIntoWorld(WorldID)
  case generalizeWorld(WorldID)
  case materializeGeneral
}

public struct WorldTemplateSourceAvailability: Codable, Equatable, Sendable {
  public let sourceID: InventorySourceID
  public let definition: ObjectDefinitionReference
  public let revision: UInt64
  public let scope: WorldTemplateSourceScope
  public let isActive: Bool
  public let hasResidualProjection: Bool

  public init(
    sourceID: InventorySourceID,
    definition: ObjectDefinitionReference,
    revision: UInt64,
    scope: WorldTemplateSourceScope,
    isActive: Bool = true,
    hasResidualProjection: Bool = false
  ) {
    self.sourceID = sourceID
    self.definition = definition
    self.revision = revision
    self.scope = scope
    self.isActive = isActive
    self.hasResidualProjection = hasResidualProjection
  }

  public var isValid: Bool {
    WorldTemplateValidation.validIdentifier(sourceID.rawValue)
      && revision > 0
      && definition.id.rawValue.isEmpty == false
      && WorldTemplateValidation.validScope(scope)
  }
}

public struct WorldTemplateOccupiedLocation: Codable, Equatable, Sendable {
  public let spaceID: SpaceID
  public let coordinate: Coordinate
  public let objectID: ObjectID?

  public init(spaceID: SpaceID, coordinate: Coordinate, objectID: ObjectID? = nil) {
    self.spaceID = spaceID
    self.coordinate = coordinate
    self.objectID = objectID
  }
}

public struct WorldTemplateApplyWorldSnapshot: Codable, Equatable, Sendable {
  public let worldID: WorldID
  public let worldFingerprint: String
  public let occupiedLocations: [WorldTemplateOccupiedLocation]
  public let sources: [WorldTemplateSourceAvailability]

  public init(
    worldID: WorldID,
    worldFingerprint: String,
    occupiedLocations: [WorldTemplateOccupiedLocation] = [],
    sources: [WorldTemplateSourceAvailability] = []
  ) throws {
    guard WorldTemplateValidation.validIdentifier(worldID.rawValue),
      worldFingerprint.count <= WorldTemplateValidation.fingerprintLimit,
      Set(
        occupiedLocations.map {
          "\($0.spaceID.rawValue)\u{0}\($0.coordinate.x)\u{0}\($0.coordinate.y)"
        }
      ).count == occupiedLocations.count,
      sources.allSatisfy(\.isValid),
      Set(sources.map(\.sourceID)).count == sources.count
    else { throw WorldTemplateError.invalid("invalid template destination snapshot") }
    self.worldID = worldID
    self.worldFingerprint = worldFingerprint
    self.occupiedLocations = occupiedLocations
    self.sources = sources
  }
}

public struct WorldTemplatePlannedSource: Codable, Equatable, Sendable {
  public let source: UserWorldTemplateSource
  public let action: WorldTemplateSourceAction
  public let currentRevision: UInt64?

  public init(
    source: UserWorldTemplateSource,
    action: WorldTemplateSourceAction,
    currentRevision: UInt64? = nil
  ) {
    self.source = source
    self.action = action
    self.currentRevision = currentRevision
  }
}

public struct WorldTemplatePlannedNode: Codable, Equatable, Sendable {
  public let node: UserWorldTemplateNode
  public let actualSpaceID: SpaceID
  public let actualCoordinate: Coordinate
  public let collisionObjectID: ObjectID?

  public init(
    node: UserWorldTemplateNode,
    actualSpaceID: SpaceID,
    actualCoordinate: Coordinate,
    collisionObjectID: ObjectID? = nil
  ) {
    self.node = node
    self.actualSpaceID = actualSpaceID
    self.actualCoordinate = actualCoordinate
    self.collisionObjectID = collisionObjectID
  }

  public var requiresPlacement: Bool { collisionObjectID == nil }
}

public struct WorldTemplateApplyPlan: Codable, Equatable, Sendable {
  public let templateID: TemplateID
  public let templateVersion: SemanticVersion
  public let templateContentHash: ContentHash
  public let worldID: WorldID
  public let operationID: OperationID
  public let expectedWorldFingerprint: String
  public let sources: [WorldTemplatePlannedSource]
  public let nodes: [WorldTemplatePlannedNode]
  public let requiresConfirmation: Bool

  public init(
    template: UserWorldTemplateDefinition,
    worldID: WorldID,
    operationID: OperationID,
    expectedWorldFingerprint: String,
    sources: [WorldTemplatePlannedSource],
    nodes: [WorldTemplatePlannedNode],
    requiresConfirmation: Bool = false
  ) {
    templateID = template.id
    templateVersion = template.version
    templateContentHash = template.contentHash
    self.worldID = worldID
    self.operationID = operationID
    self.expectedWorldFingerprint = expectedWorldFingerprint
    self.sources = sources
    self.nodes = nodes
    self.requiresConfirmation = requiresConfirmation
  }

  public var collisions: [WorldTemplatePlannedNode] {
    nodes.filter { $0.collisionObjectID != nil }
  }

  public var isEmpty: Bool { nodes.isEmpty }
}

public struct WorldTemplateApplicationResult: Codable, Equatable, Sendable {
  public let operationID: OperationID
  public let templateID: TemplateID
  public let worldID: WorldID
  public let createdObjectIDs: [ObjectID]
  public let reusedSourceIDs: [InventorySourceID]

  public init(
    operationID: OperationID,
    templateID: TemplateID,
    worldID: WorldID,
    createdObjectIDs: [ObjectID] = [],
    reusedSourceIDs: [InventorySourceID] = []
  ) {
    self.operationID = operationID
    self.templateID = templateID
    self.worldID = worldID
    self.createdObjectIDs = createdObjectIDs.sorted { $0.rawValue < $1.rawValue }
    self.reusedSourceIDs = reusedSourceIDs.sorted { $0.rawValue < $1.rawValue }
  }
}

/// The Application/World host owns ProductStateLock, backups, event journal,
/// and replay.  A direct implementation must make template source changes and
/// concrete materialization one atomic operation; this protocol intentionally
/// does not provide a non-transactional default.
public protocol WorldTemplateApplicationBoundary: Sendable {
  func applyTemplate(_ plan: WorldTemplateApplyPlan) throws -> WorldTemplateApplicationResult
}

public protocol WorldTemplateDefinitionResolver: Sendable {
  func resolveDefinition(_ reference: ObjectDefinitionReference) throws -> ObjectDefinition
}

public struct EmptyWorldTemplateDefinitionResolver: WorldTemplateDefinitionResolver {
  public init() {}

  public func resolveDefinition(_ reference: ObjectDefinitionReference) throws -> ObjectDefinition {
    throw WorldTemplateError.sourceUnavailable(reference.id.rawValue)
  }
}

/// Shared service used by Web and CLI adapters.  All mutating entry points
/// stop at a host boundary so the same plan can be committed under the product
/// transaction in either client.
public final class WorldTemplateService: @unchecked Sendable {
  public let catalog: WorldTemplateCatalog
  public let sanitizer: WorldTemplateSanitizer

  public init(
    catalog: WorldTemplateCatalog = .standard,
    sanitizer: WorldTemplateSanitizer = WorldTemplateSanitizer()
  ) {
    self.catalog = catalog
    self.sanitizer = sanitizer
  }

  public func templateChoices(includeEmpty: Bool = true) -> [WorldTemplateChoice] {
    catalog.choices(includeEmpty: includeEmpty)
  }

  public func previewCapture(
    from world: WorldTemplateWorldSnapshot
  ) throws -> WorldTemplateCapturePreview {
    try sanitizer.preview(world: world)
  }

  public func planCreate(
    from world: WorldTemplateWorldSnapshot,
    id: TemplateID,
    version: SemanticVersion = SemanticVersion(major: 1, minor: 0, patch: 0),
    displayName: String,
    summary: String = ""
  ) throws -> WorldTemplateCapturePlan {
    let capture = try sanitizer.sanitize(
      world: world,
      id: id,
      version: version,
      displayName: displayName,
      summary: summary
    )
    guard let definition = capture.definition else {
      throw WorldTemplateError.invalid("template capture did not produce a definition")
    }
    return WorldTemplateCapturePlan(definition: definition, preview: capture.preview)
  }

  @discardableResult
  public func create(
    _ plan: WorldTemplateCapturePlan,
    in store: UserWorldTemplateStore,
    persist: Bool = true
  ) throws -> UserWorldTemplateRecord {
    guard plan.preview.canCreate else {
      throw WorldTemplateError.invalid("template capture preview contains unmaterializable objects")
    }
    return try store.create(plan.definition, persist: persist)
  }

  public func preflightApply(
    template: UserWorldTemplateDefinition,
    target: WorldTemplateApplyWorldSnapshot,
    operationID: OperationID = OperationID("template.apply"),
    autoAdapt: Bool = false,
    definitionResolver: WorldTemplateDefinitionResolver = EmptyWorldTemplateDefinitionResolver()
  ) throws -> WorldTemplateApplyPlan {
    guard WorldTemplateValidation.validIdentifier(operationID.rawValue) else {
      throw WorldTemplateError.invalid("invalid template application operation ID")
    }
    var availability = Dictionary(
      target.sources.map { ($0.sourceID, $0) },
      uniquingKeysWith: { first, _ in first }
    )
    guard availability.count == target.sources.count else {
      throw WorldTemplateError.invalid("template destination has duplicate source availability")
    }
    var plannedSources: [WorldTemplatePlannedSource] = []
    for source in template.sources.sorted(by: { $0.id.rawValue < $1.id.rawValue }) {
      let availabilityEntry = availability.removeValue(forKey: source.id)
      if let availabilityEntry {
        guard availabilityEntry.definition == source.definition else {
          throw WorldTemplateError.sourceUnavailable(source.id.rawValue)
        }
        // Existing availability already carries an exact immutable reference;
        // hosts may still resolve the bytes for stronger checks, but a custom
        // resolver is not required merely to reuse an installed source.
        if let resolved = try? definitionResolver.resolveDefinition(source.definition) {
          guard resolved.reference == source.definition else {
            throw WorldTemplateError.sourceUnavailable(source.id.rawValue)
          }
        }
      } else {
        let resolved: ObjectDefinition
        do {
          resolved = try definitionResolver.resolveDefinition(source.definition)
        } catch {
          throw WorldTemplateError.sourceUnavailable(source.id.rawValue)
        }
        guard resolved.reference == source.definition else {
          throw WorldTemplateError.sourceUnavailable(source.id.rawValue)
        }
      }
      let action: WorldTemplateSourceAction
      let revision: UInt64?
      if let availabilityEntry, availabilityEntry.isActive {
        revision = availabilityEntry.revision
        switch availabilityEntry.scope {
        case .general:
          action = .reuseGeneral
        case .world(let worldID):
          if worldID == target.worldID {
            action = .reuseWorld(worldID)
          } else {
            action = .duplicateIntoWorld(target.worldID)
          }
        }
      } else {
        if let availabilityEntry, availabilityEntry.hasResidualProjection {
          throw WorldTemplateError.sourceUnavailable(
            "source \(source.id.rawValue) has residual world data"
          )
        }
        revision = nil
        action = .materializeGeneral
      }
      plannedSources.append(
        WorldTemplatePlannedSource(source: source, action: action, currentRevision: revision)
      )
    }

    let occupied = Dictionary(
      target.occupiedLocations.map {
        (LocationKey(spaceID: $0.spaceID, coordinate: $0.coordinate), $0.objectID)
      }, uniquingKeysWith: { existing, _ in existing }
    )
    var reserved = Set(occupied.keys)
    var rootsActual: [TemplateNodeID: Coordinate] = [:]
    var plannedNodes: [WorldTemplatePlannedNode] = []
    let nodesByID = Dictionary(uniqueKeysWithValues: template.nodes.map { ($0.id, $0) })
    for node in template.nodes {
      let rootID = try rootID(for: node, nodes: nodesByID)
      let baseCoordinate =
        rootsActual[rootID]
        ?? template.nodes.first(where: { $0.id == rootID })!.coordinate
      let rootCoordinate = template.nodes.first(where: { $0.id == rootID })!.coordinate
      let delta = Coordinate(
        x: baseCoordinate.x - rootCoordinate.x, y: baseCoordinate.y - rootCoordinate.y)
      let actual = Coordinate(x: node.coordinate.x + delta.x, y: node.coordinate.y + delta.y)
      let key = LocationKey(spaceID: node.spaceID, coordinate: actual)
      var collision: ObjectID? = occupied[key] ?? nil
      if collision != nil || reserved.contains(key) && !occupied.keys.contains(key) {
        if node.id == rootID, autoAdapt {
          let adapted = try nearestAvailable(
            original: node.coordinate,
            spaceID: node.spaceID,
            reserved: reserved
          )
          rootsActual[rootID] = adapted
          let adaptedDelta = Coordinate(
            x: adapted.x - rootCoordinate.x,
            y: adapted.y - rootCoordinate.y
          )
          let shifted = Coordinate(
            x: node.coordinate.x + adaptedDelta.x,
            y: node.coordinate.y + adaptedDelta.y
          )
          let shiftedKey = LocationKey(spaceID: node.spaceID, coordinate: shifted)
          collision = occupied[shiftedKey] ?? nil
          plannedNodes.append(
            WorldTemplatePlannedNode(
              node: node,
              actualSpaceID: node.spaceID,
              actualCoordinate: shifted,
              collisionObjectID: collision
            )
          )
          reserved.insert(shiftedKey)
          continue
        }
      }
      plannedNodes.append(
        WorldTemplatePlannedNode(
          node: node,
          actualSpaceID: node.spaceID,
          actualCoordinate: actual,
          collisionObjectID: collision
        )
      )
      reserved.insert(key)
      if node.id == rootID { rootsActual[rootID] = actual }
    }

    return WorldTemplateApplyPlan(
      template: template,
      worldID: target.worldID,
      operationID: operationID,
      expectedWorldFingerprint: target.worldFingerprint,
      sources: plannedSources,
      nodes: plannedNodes,
      requiresConfirmation: !plannedNodes.isEmpty
    )
  }

  public func apply(
    _ plan: WorldTemplateApplyPlan,
    through boundary: WorldTemplateApplicationBoundary
  ) throws -> WorldTemplateApplicationResult {
    guard plan.collisions.isEmpty else {
      throw WorldTemplateError.placementConflict
    }
    return try boundary.applyTemplate(plan)
  }

  private struct LocationKey: Hashable {
    let spaceID: SpaceID
    let coordinate: Coordinate
  }

  private func rootID(
    for node: UserWorldTemplateNode,
    nodes: [TemplateNodeID: UserWorldTemplateNode]
  ) throws -> TemplateNodeID {
    var current = node
    var visited = Set<TemplateNodeID>()
    while let parentID = current.parentID {
      guard visited.insert(current.id).inserted, let parent = nodes[parentID] else {
        throw WorldTemplateError.invalid("template node parent graph is invalid")
      }
      current = parent
    }
    return current.id
  }

  private func nearestAvailable(
    original: Coordinate,
    spaceID: SpaceID,
    reserved: Set<LocationKey>
  ) throws -> Coordinate {
    for radius in 0...WorldTemplateValidation.adaptationRadius {
      var candidates: [Coordinate] = []
      for x in -radius...radius {
        let y = radius - abs(x)
        candidates.append(Coordinate(x: original.x + x, y: original.y + y))
        if y != 0 { candidates.append(Coordinate(x: original.x + x, y: original.y - y)) }
      }
      for candidate in candidates.sorted()
      where !reserved.contains(
        LocationKey(spaceID: spaceID, coordinate: candidate)
      ) {
        return candidate
      }
    }
    throw WorldTemplateError.placementConflict
  }
}

public typealias UserWorldTemplateService = WorldTemplateService

// MARK: - Stable validation and digest helpers

public enum WorldTemplateError: Error, Equatable, Sendable, CustomStringConvertible {
  case invalid(String)
  case notFound(String)
  case corrupt(String)
  case unsupportedSchema(Int)
  case sourceUnavailable(String)
  case objectUnmaterializable(ObjectID)
  case placementConflict
  case stalePlan
  case transactionRequired

  public var code: String {
    switch self {
    case .invalid: return "world_template.invalid"
    case .notFound: return "world_template.not_found"
    case .corrupt: return "world_template.corrupt"
    case .unsupportedSchema: return "world_template.unsupported_schema"
    case .sourceUnavailable: return "world_template.source_unavailable"
    case .objectUnmaterializable: return "world_template.object_unmaterializable"
    case .placementConflict: return "world_template.placement_conflict"
    case .stalePlan: return "world_template.plan_stale"
    case .transactionRequired: return "world_template.transaction_required"
    }
  }

  public var description: String {
    switch self {
    case .invalid(let message), .corrupt(let message), .sourceUnavailable(let message):
      return "\(code): \(message)"
    case .notFound(let id): return "\(code): \(id)"
    case .unsupportedSchema(let schema): return "\(code): \(schema)"
    case .objectUnmaterializable(let objectID): return "\(code): \(objectID.rawValue)"
    case .placementConflict: return code
    case .stalePlan: return code
    case .transactionRequired: return code
    }
  }
}

private enum WorldTemplateValidation {
  static let coordinateLimit = 1_000_000
  static let fingerprintLimit = 256
  static let adaptationRadius = 1_024

  static func validIdentifier(_ value: String) -> Bool {
    !value.isEmpty && value.count <= 512
      && value.unicodeScalars.allSatisfy { scalar in
        !CharacterSet.whitespacesAndNewlines.contains(scalar)
      }
  }

  static func validText(_ value: String, max: Int) -> Bool {
    !value.isEmpty && value.count <= max && !value.contains(where: \.isNewline)
  }

  static func validScope(_ scope: WorldTemplateSourceScope) -> Bool {
    switch scope {
    case .general:
      return true
    case .world(let worldID):
      return validIdentifier(worldID.rawValue)
    }
  }
}

/// Preserves the legacy identifiers used by user templates and node paths.
/// Despite its historical name, this codec produces nonstandard values.
/// New integrity checks use Swift Crypto, including the world journal.
private enum TemplateSHA256 {
  private static let roundConstants: [UInt32] = [
    0x428a_2f98, 0x7137_4491, 0xb5c0_fbcf, 0xe9b5_dba5,
    0x3956_c25b, 0x59f1_11f1, 0x923f_82a4, 0xab1c_5ed5,
    0xd807_aa98, 0x1283_5b01, 0x2431_85be, 0x550c_7dc3,
    0x72be_5d74, 0x80de_b1fe, 0x9bdc_06a7, 0xc19b_f174,
    0xe49b_69c1, 0xefbe_4786, 0x0fc1_9dc6, 0x240c_a1cc,
    0x2de9_2c6f, 0x4a74_84aa, 0x5cb0_a9dc, 0x76f9_88da,
    0x983e_5152, 0xa831_c66d, 0xb003_27c8, 0xbf59_7fc7,
    0xc6e0_0bf3, 0xd5a7_9147, 0x06ca_6351, 0x1429_2967,
    0x27b7_0a85, 0x2e1b_2138, 0x4d2c_6dfc, 0x5338_0d13,
    0x650a_7354, 0x766a_0abb, 0x81c2_c92e, 0x9272_2c85,
    0xa2bf_e8a1, 0xa81a_664b, 0xc24b_8b70, 0xc76c_51a3,
    0xd192_e819, 0xd699_0624, 0xf40e_3585, 0x106a_a070,
    0x19a4_c116, 0x1e37_6c08, 0x2748_774c, 0x34b0_bcb5,
    0x391c_0cb3, 0x4ed8_aa4a, 0x5b9c_ca4f, 0x682e_6ff3,
    0x748f_82ee, 0x78a5_636f, 0x84c8_7814, 0x8cc7_0208,
    0x90be_fffa, 0xa450_6ceb, 0xbef9_a3f7, 0xc671_78f2,
  ]

  static func hex(_ data: Data) -> String {
    var bytes = Array(data)
    let bitLength = UInt64(bytes.count) * 8
    bytes.append(0x80)
    while bytes.count % 64 != 56 { bytes.append(0) }
    bytes.append(contentsOf: [
      UInt8((bitLength >> 56) & 0xff), UInt8((bitLength >> 48) & 0xff),
      UInt8((bitLength >> 40) & 0xff), UInt8((bitLength >> 32) & 0xff),
      UInt8((bitLength >> 24) & 0xff), UInt8((bitLength >> 16) & 0xff),
      UInt8((bitLength >> 8) & 0xff), UInt8(bitLength & 0xff),
    ])

    var hash: [UInt32] = [
      0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a,
      0x510e_527f, 0x9b05_688c, 0x1f83_d9ab, 0x5be0_cd19,
    ]
    for chunkStart in stride(from: 0, to: bytes.count, by: 64) {
      var schedule = Array(repeating: UInt32(0), count: 64)
      for index in 0..<16 {
        let offset = chunkStart + index * 4
        schedule[index] =
          UInt32(bytes[offset]) << 24
          | UInt32(bytes[offset + 1]) << 16
          | UInt32(bytes[offset + 2]) << 8
          | UInt32(bytes[offset + 3])
      }
      for index in 16..<64 {
        let value =
          schedule[index - 2].rotateRight(17)
          ^ schedule[index - 2].rotateRight(19)
          ^ (schedule[index - 2] >> 10)
        let value2 =
          schedule[index - 15].rotateRight(7)
          ^ schedule[index - 15].rotateRight(18)
          ^ (schedule[index - 15] >> 3)
        schedule[index] = schedule[index - 16] &+ value2 &+ schedule[index - 7] &+ value
      }

      var working = hash
      for index in 0..<64 {
        let s1 = working[4].rotateRight(6) ^ working[4].rotateRight(11) ^ working[4].rotateRight(25)
        let choose = (working[4] & working[5]) ^ (~working[4] & working[6])
        let first = working[7] &+ s1 &+ choose &+ roundConstants[index] &+ schedule[index]
        let s0 = working[0].rotateRight(2) ^ working[0].rotateRight(13) ^ working[0].rotateRight(22)
        let majority =
          (working[0] & working[1]) ^ (working[0] & working[2]) ^ (working[1] & working[2])
        let second = s0 &+ majority
        working = [
          first &+ second, working[0], working[1], working[2],
          working[3] &+ first, working[5], working[6], working[7],
        ]
      }
      for index in 0..<8 { hash[index] = hash[index] &+ working[index] }
    }
    let digits = Array("0123456789abcdef".utf8)
    var encoded: [UInt8] = []
    encoded.reserveCapacity(hash.count * 8)
    for word in hash {
      for shift in stride(from: 28, through: 0, by: -4) {
        let digit = Int((word >> shift) & 0x0f)
        encoded.append(digits[digit])
      }
    }
    return String(decoding: encoded, as: UTF8.self)
  }
}

extension UInt32 {
  fileprivate func rotateRight(_ amount: UInt32) -> UInt32 {
    (self >> amount) | (self << (32 - amount))
  }
}
