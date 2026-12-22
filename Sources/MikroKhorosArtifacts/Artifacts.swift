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

import Crypto
import Foundation
import MikroKhorosDomain
import MikroKhorosObjectSDK

/// A content-addressed definition artifact.  The artifact is immutable once
/// published; any change creates a new version/hash.
public struct ObjectDefinitionArtifact: Equatable, Codable, Sendable {
  public let definition: ObjectDefinition
  public let payload: Data?

  public init(definition: ObjectDefinition, payload: Data? = nil) {
    self.definition = definition
    self.payload = payload
  }

  public var reference: ObjectDefinitionReference { definition.reference }

  public func verify() throws {
    let currentHash = ArtifactHasher.contentHash(for: definition)
    let legacyHash = ArtifactHasher.legacyContentHash(for: definition)
    guard
      currentHash == definition.contentHash
        || (definition.materializationPolicy == .ordinary
          && legacyHash == definition.contentHash)
    else {
      throw ArtifactError.contentHashMismatch
    }
  }
}

public struct VerifiedObjectDefinitionArtifact: Equatable, Codable, Sendable {
  public let artifact: ObjectDefinitionArtifact

  public init(_ artifact: ObjectDefinitionArtifact) throws {
    try artifact.verify()
    self.artifact = artifact
  }

  public var definition: ObjectDefinition { artifact.definition }
  public var reference: ObjectDefinitionReference { artifact.reference }
}

/// Application services resolve artifacts through this boundary before a
/// world can materialize an instance.  Resolvers must match definition ID,
/// version, and content hash exactly; fallback to a merely similar artifact is
/// intentionally outside this protocol.
public protocol ObjectDefinitionArtifactResolver: Sendable {
  func verifiedArtifact(
    for reference: ObjectDefinitionReference
  ) throws -> VerifiedObjectDefinitionArtifact
}

public struct BuiltinObjectSource: Equatable, Codable, Sendable {
  public let sourceID: InventorySourceID
  public let definition: ObjectDefinition

  public init(sourceID: InventorySourceID, definition: ObjectDefinition) {
    self.sourceID = sourceID
    self.definition = definition
  }

  public var title: String { definition.rootNode.title }
  public var subtitle: String { definition.rootNode.subtitle }
}

public struct BuiltinOwnedChild: Equatable, Codable, Sendable {
  public let parentSourceID: InventorySourceID
  public let node: ObjectDefinitionNode

  public init(parentSourceID: InventorySourceID, node: ObjectDefinitionNode) {
    self.parentSourceID = parentSourceID
    self.node = node
  }
}

/// The one canonical list used by bootstrap and presentation.  UI layers do
/// not maintain a second list of built-ins, so adding a public source here is
/// enough for it to appear in General after an idempotent bootstrap.
public struct BuiltinObjectCatalog: Equatable, Sendable {
  public let publicSources: [BuiltinObjectSource]
  public let ownedChildren: [BuiltinOwnedChild]

  public init(
    publicSources: [BuiltinObjectSource]? = nil,
    ownedChildren: [BuiltinOwnedChild]? = nil
  ) {
    let sources = publicSources ?? Self.makePublicSources()
    self.publicSources = sources
    self.ownedChildren =
      ownedChildren
      ?? sources.flatMap { source in
        source.definition.ownedNodes.map {
          BuiltinOwnedChild(parentSourceID: source.sourceID, node: $0)
        }
      }
  }

  public static var standard: BuiltinObjectCatalog { BuiltinObjectCatalog() }

  public static var publicSources: [BuiltinObjectSource] {
    standard.publicSources
  }

  public func source(id: InventorySourceID) -> BuiltinObjectSource? {
    publicSources.first { $0.sourceID == id }
  }

  public func artifact(for reference: ObjectDefinitionReference) -> ObjectDefinitionArtifact? {
    let source = publicSources.first {
      $0.definition.reference == reference
    }
    return source.map { ObjectDefinitionArtifact(definition: $0.definition) }
  }

  /// Resolves only the exact definition identity advertised by this catalog.
  /// There is no version or hash fallback: a source cannot silently run a
  /// different artifact just because its definition ID happens to match.
  public func verifiedArtifact(
    for reference: ObjectDefinitionReference
  ) throws -> VerifiedObjectDefinitionArtifact {
    guard let artifact = artifact(for: reference) else {
      throw ArtifactError.notFound(reference)
    }
    return try VerifiedObjectDefinitionArtifact(artifact)
  }

  private static func makePublicSources() -> [BuiltinObjectSource] {
    [
      makeSource("user-workspace", title: "User Workspace", type: "user-workspace.object"),
      makeSource("pencil", title: "Pencil", type: "pencil.object"),
      makeSource("printer", title: "Printer", type: "printer.object"),
      makeSource("paper", title: "Paper", type: "paper.object"),
      makeSource("athena", title: "Athena", type: "athena.object"),
      makeSource(
        "objective-board",
        title: "Objective Board",
        type: "objective-board.object",
        ownedNodes: [
          ownedNode("objective-index", title: "Objective Index", type: "objective-index.object")
        ]
      ),
      makeSource(
        "library",
        title: "Library",
        type: "library.object",
        ownedNodes: [
          ownedNode("library-catalog", title: "Library Catalog", type: "library-catalog.object")
        ]
      ),
      makeSource(
        "warehouse",
        title: "Warehouse",
        type: "warehouse.object",
        ownedNodes: [
          ownedNode(
            "warehouse-directory", title: "Warehouse Directory", type: "warehouse-directory.object")
        ]
      ),
      makeSource(
        "marketplace",
        title: "Marketplace",
        type: "marketplace.object",
        ownedNodes: [ownedNode("merchant", title: "Merchant", type: "merchant.object")]
      ),
      makeSource(
        "backpack",
        title: "Backpack",
        type: "backpack.object",
        materializationPolicy: .fixedBackpackAttachment
      ),
      makeSource("wallet", title: "Wallet", type: "wallet.object"),
      makeSource("eye", title: "Eye", type: "eye.object"),
      makeSource("scratchpad", title: "Scratchpad", type: "scratchpad.object"),
      makeSource("messenger", title: "Messenger", type: "messenger.object"),
      makeSource("calculator", title: "Calculator", type: "calculator.object"),
    ]
  }

  private static func makeSource(
    _ slug: String,
    title: String,
    type: String,
    exposure: ObjectDefinitionExposure = .generalSource,
    ownedNodes: [ObjectDefinitionNode] = [],
    materializationPolicy: ObjectMaterializationPolicy = .ordinary
  ) -> BuiltinObjectSource {
    let id = ObjectDefinitionID("org.mikrokhoros.\(slug)")
    // Keep the modular catalog and the compatibility bootstrap on one exact
    // stable source identity.  Definition version/hash may advance without
    // replacing the human's General card or breaking concrete lineage.
    let sourceID = InventorySourceID(builtInSourceIdentity(for: id.rawValue))
    let version = SemanticVersion(major: 1, minor: 0, patch: 0)
    let node = ObjectDefinitionNode(
      key: ObjectDefinitionNodeKey("root"),
      objectType: type,
      title: title,
      subtitle: slug,
      ownedChildren: ownedNodes.map(\.key)
    )
    let definition = ObjectDefinition(
      id: id,
      version: version,
      contentHash: ContentHash("builtin-\(slug)-1.0.0"),
      rootNode: node,
      ownedNodes: ownedNodes,
      exposure: exposure,
      materializationPolicy: materializationPolicy
    )
    let hash = ArtifactHasher.contentHash(for: definition)
    let canonicalDefinition = ObjectDefinition(
      id: definition.id,
      version: definition.version,
      contentHash: hash,
      rootNode: definition.rootNode,
      ownedNodes: definition.ownedNodes.sorted { $0.key.rawValue < $1.key.rawValue },
      configuration: definition.configuration,
      using: definition.using,
      presentation: definition.presentation,
      capabilities: definition.capabilities,
      exposure: definition.exposure,
      materializationPolicy: definition.materializationPolicy
    )
    return BuiltinObjectSource(sourceID: sourceID, definition: canonicalDefinition)
  }

  private static func builtInSourceIdentity(for definitionID: String) -> String {
    let seed = Data(
      "org.mikrokhoros.inventory.builtin-source\u{0}\(definitionID)".utf8
    )
    let digest = SHA256.hash(data: seed)
    return String(digest.map { String(format: "%02x", $0) }.joined().prefix(32))
  }

  private static func ownedNode(
    _ slug: String,
    title: String,
    type: String
  ) -> ObjectDefinitionNode {
    ObjectDefinitionNode(
      key: ObjectDefinitionNodeKey(slug),
      objectType: type,
      title: title,
      subtitle: slug
    )
  }
}

public enum ArtifactError: Error, Equatable, Sendable {
  case contentHashMismatch
  case notFound(ObjectDefinitionReference)
}

extension BuiltinObjectCatalog: ObjectDefinitionArtifactResolver {}

public enum ArtifactHasher {
  public static func contentHash(for definition: ObjectDefinition) -> ContentHash {
    let canonical = ObjectDefinitionFingerprint(
      id: definition.id,
      version: definition.version,
      rootNode: definition.rootNode,
      ownedNodes: definition.ownedNodes.sorted { $0.key.rawValue < $1.key.rawValue },
      configuration: definition.configuration,
      using: definition.using,
      presentation: definition.presentation,
      capabilities: definition.capabilities.sorted { $0.rawValue < $1.rawValue },
      exposure: definition.exposure,
      materializationPolicy: definition.materializationPolicy
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = (try? encoder.encode(canonical)) ?? Data()
    let digest = SHA256.hash(data: data)
    return ContentHash(digest.map { String(format: "%02x", $0) }.joined())
  }

  /// Hash used by the first modular definition codec, before materialization
  /// policy became part of the persisted definition.  It is accepted only for
  /// an ordinary decoded definition; current fixed-attachment artifacts must
  /// carry the policy-bound hash and cannot silently fall back to this shape.
  public static func legacyContentHash(for definition: ObjectDefinition) -> ContentHash {
    let canonical = LegacyObjectDefinitionFingerprint(
      id: definition.id,
      version: definition.version,
      rootNode: definition.rootNode,
      ownedNodes: definition.ownedNodes.sorted { $0.key.rawValue < $1.key.rawValue },
      configuration: definition.configuration,
      using: definition.using,
      presentation: definition.presentation,
      capabilities: definition.capabilities.sorted { $0.rawValue < $1.rawValue },
      exposure: definition.exposure
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = (try? encoder.encode(canonical)) ?? Data()
    let digest = SHA256.hash(data: data)
    return ContentHash(digest.map { String(format: "%02x", $0) }.joined())
  }

  private struct ObjectDefinitionFingerprint: Codable, Sendable {
    let id: ObjectDefinitionID
    let version: SemanticVersion
    let rootNode: ObjectDefinitionNode
    let ownedNodes: [ObjectDefinitionNode]
    let configuration: ConfigurationSchema
    let using: UsingSchema
    let presentation: ManagementPresentation?
    let capabilities: [ObjectCapability]
    let exposure: ObjectDefinitionExposure
    let materializationPolicy: ObjectMaterializationPolicy
  }

  private struct LegacyObjectDefinitionFingerprint: Codable, Sendable {
    let id: ObjectDefinitionID
    let version: SemanticVersion
    let rootNode: ObjectDefinitionNode
    let ownedNodes: [ObjectDefinitionNode]
    let configuration: ConfigurationSchema
    let using: UsingSchema
    let presentation: ManagementPresentation?
    let capabilities: [ObjectCapability]
    let exposure: ObjectDefinitionExposure
  }
}

public protocol ObjectRuntimeAdapter: Sendable {
  func validate(_ artifact: VerifiedObjectDefinitionArtifact) throws
  func instantiate(
    request: ObjectMaterializationRequest,
    artifact: VerifiedObjectDefinitionArtifact
  ) throws -> ObjectState
}

public struct RuntimeAdapterRegistry: Sendable {
  private let adapters: [ObjectDefinitionID: any ObjectRuntimeAdapter]

  public init(adapters: [ObjectDefinitionID: any ObjectRuntimeAdapter] = [:]) {
    self.adapters = adapters
  }

  public func adapter(for definitionID: ObjectDefinitionID) -> (any ObjectRuntimeAdapter)? {
    adapters[definitionID]
  }
}
