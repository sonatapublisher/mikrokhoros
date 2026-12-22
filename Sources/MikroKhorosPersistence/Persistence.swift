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
import MikroKhorosArtifacts
import MikroKhorosDomain
import MikroKhorosInventory
import MikroKhorosTemplates
import MikroKhorosWorld

// MARK: - Versioned document envelopes

public struct InventoryDocumentEnvelope: Equatable, Codable, Sendable {
  public static let currentSchemaVersion = 5
  public let schemaVersion: Int
  public var sources: [InventorySource]

  public init(
    schemaVersion: Int = InventoryDocumentEnvelope.currentSchemaVersion,
    sources: [InventorySource] = []
  ) {
    self.schemaVersion = schemaVersion
    self.sources = sources
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
    guard schemaVersion == Self.currentSchemaVersion else {
      throw PersistenceError.unsupportedSchema(schemaVersion)
    }
    self.schemaVersion = schemaVersion
    self.sources = try container.decode([InventorySource].self, forKey: .sources)
    try ModularPersistenceValidation.validate(self)
  }

  public func encode(to encoder: Encoder) throws {
    try ModularPersistenceValidation.validate(self)
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(schemaVersion, forKey: .schemaVersion)
    try container.encode(sources, forKey: .sources)
  }

  private enum CodingKeys: String, CodingKey {
    case schemaVersion
    case sources
  }
}

public struct WorldDocumentEnvelope: Equatable, Codable, Sendable {
  public static let currentSchemaVersion = 9
  public let schemaVersion: Int
  public var world: WorldAggregate

  public init(
    schemaVersion: Int = WorldDocumentEnvelope.currentSchemaVersion,
    world: WorldAggregate
  ) {
    self.schemaVersion = schemaVersion
    self.world = world
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
    guard schemaVersion == Self.currentSchemaVersion else {
      throw PersistenceError.unsupportedSchema(schemaVersion)
    }
    self.schemaVersion = schemaVersion
    self.world = try container.decode(WorldAggregate.self, forKey: .world)
    try validateReplay()
  }

  public func encode(to encoder: Encoder) throws {
    try validateReplay()
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(schemaVersion, forKey: .schemaVersion)
    try container.encode(world, forKey: .world)
  }

  public func validateReplay() throws {
    guard schemaVersion == Self.currentSchemaVersion else {
      throw PersistenceError.unsupportedSchema(schemaVersion)
    }
    let replayed: WorldAggregate
    do {
      replayed = try WorldReducer().replay(worldID: world.id, events: world.events)
    } catch {
      throw PersistenceError.corruptedDocument
    }
    guard replayed == world else { throw PersistenceError.corruptedDocument }
  }

  private enum CodingKeys: String, CodingKey {
    case schemaVersion
    case world
  }
}

public struct TemplateDocumentEnvelope: Equatable, Codable, Sendable {
  public static let currentSchemaVersion = 1
  public let schemaVersion: Int
  public var payload: Data

  public init(
    schemaVersion: Int = TemplateDocumentEnvelope.currentSchemaVersion,
    payload: Data = Data()
  ) {
    self.schemaVersion = schemaVersion
    self.payload = payload
  }
}

// MARK: - Repository/lock seams

public protocol DocumentRepository: Sendable {
  associatedtype Document: Codable & Sendable
  func load() throws -> Document
  func save(_ document: Document) throws
}

/// A deterministic in-memory repository for application hosts and tests.  It
/// deliberately has the same load/save contract as the file repository below,
/// so an Application use case cannot accidentally gain a test-only mutation
/// path that bypasses persistence semantics.
public final class InMemoryDocumentRepository<Document: Codable & Sendable>: DocumentRepository,
  @unchecked Sendable
{
  private let lock = NSLock()
  private var value: Document

  public init(_ document: Document) {
    value = document
  }

  public func load() throws -> Document {
    lock.lock()
    defer { lock.unlock() }
    return value
  }

  public func save(_ document: Document) throws {
    lock.lock()
    defer { lock.unlock() }
    value = document
  }
}

/// Small JSON repository used by the new Application/Persistence boundary.
/// It owns bounded decode/encode and atomic replacement of one document.  A
/// product host composes several instances under one ProductStateTransaction;
/// this type never pretends that saving one document is a cross-file commit.
public final class JSONFileDocumentRepository<Document: Codable & Sendable>: DocumentRepository,
  @unchecked Sendable
{
  public let url: URL
  public let maximumBytes: Int
  private let codec: JSONDocumentCodec<Document>
  private let lock = NSLock()

  public init(
    url: URL,
    codec: JSONDocumentCodec<Document> = JSONDocumentCodec(),
    maximumBytes: Int = 16 * 1024 * 1024
  ) throws {
    guard maximumBytes > 0 else { throw PersistenceError.invalidDocumentLimit }
    self.url = url
    self.codec = codec
    self.maximumBytes = maximumBytes
  }

  public func load() throws -> Document {
    lock.lock()
    defer { lock.unlock() }
    guard FileManager.default.fileExists(atPath: url.path) else {
      throw PersistenceError.documentNotFound
    }
    let data: Data
    do {
      data = try Data(contentsOf: url, options: [.mappedIfSafe])
    } catch {
      throw PersistenceError.corruptedDocument
    }
    guard data.count <= maximumBytes else { throw PersistenceError.documentTooLarge }
    do {
      return try codec.decode(data)
    } catch let error as PersistenceError {
      throw error
    } catch {
      throw PersistenceError.corruptedDocument
    }
  }

  public func save(_ document: Document) throws {
    lock.lock()
    defer { lock.unlock() }
    let data: Data
    do {
      data = try codec.encode(document)
    } catch let error as PersistenceError {
      throw error
    } catch {
      throw PersistenceError.corruptedDocument
    }
    guard data.count <= maximumBytes else { throw PersistenceError.documentTooLarge }
    do {
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
      )
      try data.write(to: url, options: [.atomic])
    } catch {
      throw PersistenceError.writeFailed
    }
  }
}

public typealias TemplateDocumentRepository = JSONFileDocumentRepository<
  UserWorldTemplateStoreDocument
>
public typealias InventoryEnvelopeRepository = JSONFileDocumentRepository<InventoryDocumentEnvelope>

/// Schema-9 World repository with mandatory journal/snapshot equivalence.
/// A generic JSON decode is insufficient: accepting a snapshot that cannot be
/// produced by its typed events would make replay, fault recovery, and audit
/// depend on whichever representation a caller happened to trust.
public final class WorldEnvelopeRepository: DocumentRepository, @unchecked Sendable {
  public let url: URL
  public let maximumBytes: Int
  private let storage: JSONFileDocumentRepository<WorldDocumentEnvelope>

  public init(
    url: URL,
    codec: JSONDocumentCodec<WorldDocumentEnvelope> = JSONDocumentCodec(),
    maximumBytes: Int = 16 * 1024 * 1024
  ) throws {
    self.url = url
    self.maximumBytes = maximumBytes
    storage = try JSONFileDocumentRepository(
      url: url,
      codec: codec,
      maximumBytes: maximumBytes
    )
  }

  public func load() throws -> WorldDocumentEnvelope {
    let document = try storage.load()
    try document.validateReplay()
    return document
  }

  public func save(_ document: WorldDocumentEnvelope) throws {
    try document.validateReplay()
    try storage.save(document)
  }
}

/// Persistence's transaction executor is intentionally independent of the
/// Application module to keep the dependency graph acyclic.  An application
/// host adapts this one seam to `ProductTransactionBoundary`; both clients
/// therefore execute the same resource-scoped lifecycle.
public protocol ProductPersistenceTransactionExecutor: Sendable {
  func transact<T: Sendable>(
    resources: [String],
    _ operation: @Sendable (inout ProductStateTransaction) throws -> T
  ) throws -> T
}

public protocol ProductStateLock: Sendable {
  func withLock<T: Sendable>(_ operation: @Sendable () throws -> T) throws -> T
}

public protocol DocumentMigrator: Sendable {
  associatedtype Document: Codable & Sendable
  func migrate(_ document: Document) throws -> Document
}

/// A product-level transaction seam.  Concrete file backup/restore belongs in
/// the application host; this type provides the deterministic lifecycle used
/// by services and test doubles.
public struct ProductStateTransaction: Sendable {
  public enum State: String, Codable, Sendable {
    case prepared
    case committed
    case rolledBack
  }

  public let resourceKeys: [String]
  public private(set) var state: State

  public init(resourceKeys: [String]) {
    self.resourceKeys = resourceKeys.sorted()
    state = .prepared
  }

  public mutating func commit() throws {
    guard state == .prepared else { throw PersistenceError.invalidTransactionState }
    state = .committed
  }

  public mutating func rollback() throws {
    guard state == .prepared else {
      if state == .rolledBack { return }
      throw PersistenceError.invalidTransactionState
    }
    state = .rolledBack
  }
}

public struct JSONDocumentCodec<Document: Codable & Sendable>: Sendable {
  public var encoder: JSONEncoder
  public var decoder: JSONDecoder

  public init(
    encoder: JSONEncoder = JSONEncoder(),
    decoder: JSONDecoder = JSONDecoder()
  ) {
    self.encoder = encoder
    self.decoder = decoder
  }

  public func encode(_ document: Document) throws -> Data {
    try encoder.encode(document)
  }

  public func decode(_ data: Data) throws -> Document {
    try decoder.decode(Document.self, from: data)
  }
}

public struct ProductPersistenceCoordinator: Sendable {
  public init() {}

  public func transact<T: Sendable>(
    resources: [String],
    _ operation: @Sendable (inout ProductStateTransaction) throws -> T
  ) throws -> T {
    var transaction = ProductStateTransaction(resourceKeys: resources)
    do {
      let result = try operation(&transaction)
      if transaction.state == .prepared { try transaction.commit() }
      return result
    } catch {
      let operationError = error
      guard transaction.state == .prepared else { throw operationError }
      do {
        try transaction.rollback()
      } catch {
        throw PersistenceError.transactionRecoveryRequired
      }
      throw operationError
    }
  }
}

extension ProductPersistenceCoordinator: ProductPersistenceTransactionExecutor {}

public enum PersistenceError: Error, Equatable, Sendable {
  case invalidTransactionState
  case invalidDocumentLimit
  case documentNotFound
  case documentTooLarge
  case writeFailed
  case unsupportedSchema(Int)
  case corruptedDocument
  case migrationSchemaMismatch(kind: ModularMigratedDocumentKind, version: Int)
  case migrationArtifactUnavailable(ObjectDefinitionReference)
  case migrationEvidenceMissing(ObjectID)
  case migrationEvidenceMismatch(ObjectID)
  case migrationSourceUnavailable(InventorySourceID)
  case migrationLineageMismatch(ObjectID)
  case migrationInvalid(String)
  case transactionRecoveryRequired
}
