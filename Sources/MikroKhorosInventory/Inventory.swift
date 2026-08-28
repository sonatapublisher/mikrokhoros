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

// MARK: - Source state

public enum InventoryScope: Equatable, Codable, Sendable {
  case general
  case world(WorldID)
}

public struct ConfigurationState: Equatable, Codable, Sendable {
  public var values: [String: ObjectValue]
  public var overrides: Set<String>

  public init(values: [String: ObjectValue] = [:], overrides: Set<String> = []) {
    self.values = values
    self.overrides = overrides
  }
}

public enum CredentialInheritanceMode: String, Codable, Sendable {
  case inherited
  case cleared
}

public struct CredentialInheritanceState: Equatable, Codable, Sendable {
  /// Handles are opaque references.  Plaintext credentials never belong in a
  /// source snapshot, template, or presentation model.
  public var localHandles: [String: String]
  public var modes: [String: CredentialInheritanceMode]

  public init(
    localHandles: [String: String] = [:],
    modes: [String: CredentialInheritanceMode] = [:]
  ) {
    self.localHandles = localHandles
    self.modes = modes
  }

  public func state(for fieldID: String) -> CredentialInheritanceMode? {
    modes[fieldID]
  }

  public var hasLocalCredentials: Bool { !localHandles.isEmpty }
}

public struct DuplicateProvenance: Equatable, Codable, Sendable {
  public let parentSourceID: InventorySourceID
  public let parentRevision: UInt64

  public init(parentSourceID: InventorySourceID, parentRevision: UInt64) {
    self.parentSourceID = parentSourceID
    self.parentRevision = parentRevision
  }
}

public struct InventorySource: Equatable, Codable, Sendable {
  public let id: InventorySourceID
  public let definition: ObjectDefinitionReference
  public var scope: InventoryScope
  public var configuration: ConfigurationState
  public var credentials: CredentialInheritanceState
  public var revision: UInt64
  public var duplicateProvenance: DuplicateProvenance?
  public var deleted: Bool

  public init(
    id: InventorySourceID,
    definition: ObjectDefinitionReference,
    scope: InventoryScope = .general,
    configuration: ConfigurationState = ConfigurationState(),
    credentials: CredentialInheritanceState = CredentialInheritanceState(),
    revision: UInt64 = 1,
    duplicateProvenance: DuplicateProvenance? = nil,
    deleted: Bool = false
  ) {
    self.id = id
    self.definition = definition
    self.scope = scope
    self.configuration = configuration
    self.credentials = credentials
    self.revision = max(1, revision)
    self.duplicateProvenance = duplicateProvenance
    self.deleted = deleted
  }

  public var isGeneral: Bool {
    if case .general = scope { return true }
    return false
  }

  public var isWorldBound: Bool {
    if case .world = scope { return true }
    return false
  }
}

public struct InventorySourceSnapshot: Equatable, Codable, Sendable {
  public let id: InventorySourceID
  public let definition: ObjectDefinitionReference
  public let revision: UInt64
  public let configuration: [String: ObjectValue]
  public let credentialHandles: [String: String]

  public init(
    id: InventorySourceID,
    definition: ObjectDefinitionReference,
    revision: UInt64,
    configuration: [String: ObjectValue],
    credentialHandles: [String: String] = [:]
  ) {
    self.id = id
    self.definition = definition
    self.revision = revision
    self.configuration = configuration
    self.credentialHandles = credentialHandles
  }
}

public struct InventorySourceDescriptor: Equatable, Codable, Sendable {
  public let id: InventorySourceID
  public let definition: ObjectDefinitionReference

  public init(id: InventorySourceID, definition: ObjectDefinitionReference) {
    self.id = id
    self.definition = definition
  }
}

public struct InventoryConfigurationPatch: Equatable, Codable, Sendable {
  public let values: [String: ObjectValue]
  public let clearFields: Set<String>
  public let useFromGeneralFields: Set<String>

  public init(
    values: [String: ObjectValue] = [:],
    clearFields: Set<String> = [],
    useFromGeneralFields: Set<String> = []
  ) {
    self.values = values
    self.clearFields = clearFields
    self.useFromGeneralFields = useFromGeneralFields
  }
}

// MARK: - Small source store used by application services

public struct InventoryStore: Equatable, Sendable {
  public private(set) var sources: [InventorySourceID: InventorySource]

  public init(sources: [InventorySourceID: InventorySource] = [:]) {
    self.sources = sources
  }

  public func source(_ id: InventorySourceID) -> InventorySource? {
    sources[id]
  }

  public func generalSources(includeDeleted: Bool = false) -> [InventorySource] {
    sources.values
      .filter { $0.isGeneral && (includeDeleted || !$0.deleted) }
      .sorted { $0.id.rawValue < $1.id.rawValue }
  }

  public func worldSources(
    in worldID: WorldID,
    includeDeleted: Bool = false
  ) -> [InventorySource] {
    sources.values
      .filter {
        guard case .world(let boundWorld) = $0.scope else { return false }
        return boundWorld == worldID && (includeDeleted || !$0.deleted)
      }
      .sorted { $0.id.rawValue < $1.id.rawValue }
  }

  public mutating func insert(_ source: InventorySource) throws {
    guard sources[source.id] == nil else {
      throw DomainError.invalidValue("duplicate inventory source")
    }
    sources[source.id] = source
  }

  public mutating func upsert(_ source: InventorySource) {
    sources[source.id] = source
  }

  /// Idempotent first-run seeding.  A descriptor is deliberately enough for
  /// Inventory; artifact bytes remain owned by the Artifacts module.
  public mutating func seed(_ descriptors: [InventorySourceDescriptor]) {
    for descriptor in descriptors.sorted(by: { $0.id.rawValue < $1.id.rawValue }) {
      guard sources[descriptor.id] == nil else { continue }
      sources[descriptor.id] = InventorySource(
        id: descriptor.id,
        definition: descriptor.definition,
        scope: .general
      )
    }
  }

  /// Creates the user-facing “Duplicate” of a General source in a World.
  /// The internal provenance field is the only fork terminology exposed by
  /// this module; clients should label the operation Duplicate.
  public mutating func duplicate(
    sourceID: InventorySourceID,
    into worldID: WorldID,
    duplicateID: InventorySourceID? = nil
  ) throws -> InventorySource {
    guard let source = sources[sourceID], !source.deleted, source.isGeneral else {
      throw DomainError.sourceNotFound(sourceID)
    }
    let id = duplicateID ?? InventorySourceID("\(sourceID.rawValue)@world:\(worldID.rawValue)")
    guard sources[id] == nil else { throw DomainError.invalidValue("duplicate inventory source") }
    let duplicate = InventorySource(
      id: id,
      definition: source.definition,
      scope: .world(worldID),
      // A Duplicate starts with no local overrides.  Its effective values
      // come from General until a field is explicitly changed.
      configuration: ConfigurationState(),
      credentials: CredentialInheritanceState(),
      revision: source.revision,
      duplicateProvenance: DuplicateProvenance(
        parentSourceID: source.id,
        parentRevision: source.revision
      )
    )
    sources[id] = duplicate
    return duplicate
  }

  public mutating func configure(
    sourceID: InventorySourceID,
    patch: InventoryConfigurationPatch
  ) throws {
    guard var source = sources[sourceID], !source.deleted else {
      throw DomainError.sourceNotFound(sourceID)
    }
    for (fieldID, value) in patch.values {
      source.configuration.values[fieldID] = value
      source.configuration.overrides.insert(fieldID)
    }
    for fieldID in patch.clearFields {
      source.configuration.values.removeValue(forKey: fieldID)
      source.configuration.overrides.insert(fieldID)
    }
    for fieldID in patch.useFromGeneralFields {
      source.configuration.overrides.remove(fieldID)
      source.configuration.values.removeValue(forKey: fieldID)
    }
    source.revision = source.revision == UInt64.max ? UInt64.max : source.revision + 1
    sources[sourceID] = source
  }

  public mutating func useFromGeneral(
    sourceID: InventorySourceID,
    fields: Set<String>
  ) throws {
    try configure(
      sourceID: sourceID,
      patch: InventoryConfigurationPatch(useFromGeneralFields: fields)
    )
  }

  public mutating func move(sourceID: InventorySourceID, to scope: InventoryScope) throws {
    guard var source = sources[sourceID], !source.deleted else {
      throw DomainError.sourceNotFound(sourceID)
    }
    if case .general = scope,
      source.duplicateProvenance != nil,
      case .world = source.scope
    {
      source.configuration = ConfigurationState(
        values: try effectiveConfiguration(of: sourceID),
        overrides: Set(try effectiveConfiguration(of: sourceID).keys)
      )
      source.credentials = CredentialInheritanceState(
        localHandles: try effectiveCredentialHandles(of: sourceID),
        modes: [:]
      )
      source.duplicateProvenance = nil
    }
    source.scope = scope
    source.revision = source.revision == UInt64.max ? UInt64.max : source.revision + 1
    sources[sourceID] = source
  }

  public func effectiveConfiguration(of sourceID: InventorySourceID) throws -> [String: ObjectValue]
  {
    guard let source = sources[sourceID], !source.deleted else {
      throw DomainError.sourceNotFound(sourceID)
    }
    guard let provenance = source.duplicateProvenance,
      case .world = source.scope,
      let parent = sources[provenance.parentSourceID], !parent.deleted
    else {
      return source.configuration.values
    }
    var result = parent.configuration.values
    for fieldID in source.configuration.overrides {
      if let value = source.configuration.values[fieldID] {
        result[fieldID] = value
      } else {
        result.removeValue(forKey: fieldID)
      }
    }
    return result
  }

  public func effectiveRevision(of sourceID: InventorySourceID) throws -> UInt64 {
    guard let source = sources[sourceID], !source.deleted else {
      throw DomainError.sourceNotFound(sourceID)
    }
    guard let provenance = source.duplicateProvenance,
      let parent = sources[provenance.parentSourceID], !parent.deleted
    else { return source.revision }
    return max(source.revision, parent.revision)
  }

  public func snapshot(of sourceID: InventorySourceID) throws -> InventorySourceSnapshot {
    guard let source = sources[sourceID], !source.deleted else {
      throw DomainError.sourceNotFound(sourceID)
    }
    return InventorySourceSnapshot(
      id: source.id,
      definition: source.definition,
      revision: try effectiveRevision(of: sourceID),
      configuration: try effectiveConfiguration(of: sourceID),
      credentialHandles: try effectiveCredentialHandles(of: sourceID)
    )
  }

  /// Resolves opaque credential handles without ever exposing credential
  /// plaintext.  A legacy duplicate with no mode map remains locally
  /// isolated; current duplicates can opt a field into inherited/cleared.
  public func effectiveCredentialHandles(
    of sourceID: InventorySourceID
  ) throws -> [String: String] {
    guard let source = sources[sourceID], !source.deleted else {
      throw DomainError.sourceNotFound(sourceID)
    }
    guard let provenance = source.duplicateProvenance,
      case .world = source.scope,
      let parent = sources[provenance.parentSourceID], !parent.deleted,
      !source.credentials.modes.isEmpty
    else {
      return source.credentials.localHandles
    }
    var result = try effectiveCredentialHandles(of: parent.id)
    for (fieldID, mode) in source.credentials.modes {
      switch mode {
      case .inherited:
        if let local = source.credentials.localHandles[fieldID] { result[fieldID] = local }
      case .cleared:
        result.removeValue(forKey: fieldID)
      }
    }
    for (fieldID, local) in source.credentials.localHandles {
      result[fieldID] = local
    }
    return result
  }
}
