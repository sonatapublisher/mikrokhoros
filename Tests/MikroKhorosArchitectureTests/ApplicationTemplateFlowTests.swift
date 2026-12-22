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
import MikroKhorosInventory
import MikroKhorosPersistence
import MikroKhorosTemplates
import XCTest

final class ApplicationTemplateFlowTests: XCTestCase {
  func testCreateTemplateCapturesThenPublishesInsideOneTransaction() throws {
    let world = try WorldTemplateWorldSnapshot(
      worldID: WorldID("world-create-template"),
      worldName: "Example",
      objects: []
    )
    let snapshotRepository = ClosureWorldTemplateSnapshotRepository { requestedID in
      XCTAssertEqual(requestedID, world.worldID)
      return world
    }
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("mikrokhoros-template-flow-(UUID().uuidString).json")
    let store = try UserWorldTemplateStore(url: url, loadIfPresent: false)
    defer { try? FileManager.default.removeItem(at: url) }
    let transaction = RecordingProductTransaction()
    let service = UserWorldTemplateCreationService(transaction: transaction)
    let request = CreateUserWorldTemplateRequest(
      worldID: world.worldID,
      templateID: TemplateID("saved-world"),
      displayName: "Saved World"
    )

    let result = try service.create(
      request,
      from: snapshotRepository,
      in: store
    )

    XCTAssertEqual(transaction.runCount, 1)
    XCTAssertEqual(result.record.id, request.templateID)
    XCTAssertEqual(result.record.summary, "")
    XCTAssertEqual(result.preview.worldFingerprint, world.fingerprint)
    let reloaded = try UserWorldTemplateStore(url: url)
    XCTAssertEqual(
      try reloaded.resolvePersisted(
        id: request.templateID,
        version: request.version,
        contentHash: result.record.contentHash
      ),
      result.record.definition
    )
  }

  func testCreateWorldResolvesEmptyAndExplicitDefaultThroughSameExecutorSeam() throws {
    let resolver = WorldTemplateCatalog.standard
    let executor = RecordingWorldCreationExecutor()
    let transaction = RecordingProductTransaction()
    let service = WorldCreationApplicationService(
      resolver: resolver,
      executor: executor,
      transaction: transaction
    )

    let emptyRequest = try WorldCreationRequest(name: "Bare")
    let emptyResult = try service.create(emptyRequest)
    XCTAssertEqual(emptyResult.selection, .empty)
    XCTAssertEqual(executor.requests.count, 1)
    guard case .empty = executor.requests[0].selection else {
      return XCTFail("an omitted template must resolve to explicit empty")
    }

    let defaultRequest = try WorldCreationRequest(
      name: "Default",
      template: .builtIn(id: TemplateID("default-khoros"))
    )
    let defaultResult = try service.create(
      defaultRequest,
      operationID: OperationID("world.create.default")
    )
    XCTAssertEqual(defaultResult.selection, defaultRequest.template)
    XCTAssertEqual(executor.requests.count, 2)
    guard case .builtIn(let template) = executor.requests[1].selection else {
      return XCTFail("the Web/default path must send an explicit built-in selection")
    }
    XCTAssertEqual(template.id, TemplateID("default-khoros"))
    XCTAssertEqual(transaction.runCount, 2)
  }

  func testCreateWorldResolvesAnExactUserTemplateForTheExecutor() throws {
    let store = UserWorldTemplateStore()
    let definition = try UserWorldTemplateDefinition(
      id: TemplateID("saved-layout"),
      displayName: "Saved layout",
      sources: [],
      nodes: []
    )
    _ = try store.create(definition, persist: false)
    let catalog = try WorldTemplateCatalog(userStore: store)
    let executor = RecordingWorldCreationExecutor()
    let service = WorldCreationApplicationService(
      resolver: catalog,
      executor: executor
    )
    let request = try WorldCreationRequest(
      name: "From saved layout",
      template: .user(
        id: definition.id,
        version: definition.version,
        contentHash: definition.contentHash
      )
    )

    let result = try service.create(request)

    XCTAssertEqual(result.selection, request.template)
    guard case .user(let resolved) = executor.requests[0].selection else {
      return XCTFail("an exact user selection must reach the executor as a user template")
    }
    XCTAssertEqual(resolved, definition)
  }

  func testMissingExplicitTemplateFailsBeforeTransactionOrExecutor() throws {
    let executor = RecordingWorldCreationExecutor()
    let transaction = RecordingProductTransaction()
    let service = WorldCreationApplicationService(
      resolver: WorldTemplateCatalog.standard,
      executor: executor,
      transaction: transaction
    )
    let request = try WorldCreationRequest(
      name: "Missing",
      template: .user(
        id: TemplateID("does-not-exist"),
        version: SemanticVersion(major: 1, minor: 0, patch: 0),
        contentHash: ContentHash(String(repeating: "a", count: 64))
      )
    )

    XCTAssertThrowsError(try service.create(request))
    XCTAssertEqual(transaction.runCount, 0)
    XCTAssertTrue(executor.requests.isEmpty)
  }

  func testJSONRepositoryIsBoundedAndProductCoordinatorCommitsOneResourceSet() throws {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("mikrokhoros-envelope-(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: url) }
    let repository = try JSONFileDocumentRepository<InventoryDocumentEnvelope>(
      url: url,
      maximumBytes: 16 * 1024
    )
    let document = InventoryDocumentEnvelope(
      sources: [
        InventorySource(
          id: InventorySourceID("general.example"),
          definition: ObjectDefinitionReference(
            id: ObjectDefinitionID("org.example.object"),
            version: SemanticVersion(major: 1, minor: 0, patch: 0),
            contentHash: ContentHash("hash")
          )
        )
      ]
    )
    try repository.save(document)
    XCTAssertEqual(try repository.load(), document)

    let coordinator = ProductPersistenceCoordinator()
    let state = try coordinator.transact(resources: ["world.json", "inventory.json"]) {
      transaction in
      XCTAssertEqual(transaction.resourceKeys, ["inventory.json", "world.json"])
      XCTAssertEqual(transaction.state, .prepared)
      return transaction.state
    }
    XCTAssertEqual(state, .prepared)
  }
}

private final class RecordingProductTransaction: ProductTransactionBoundary, @unchecked Sendable {
  private(set) var runCount = 0

  func run<T: Sendable>(_ operation: @Sendable () throws -> T) throws -> T {
    runCount += 1
    return try operation()
  }
}

private final class RecordingWorldCreationExecutor: WorldCreationExecutor, @unchecked Sendable {
  private(set) var requests: [WorldCreationExecutionRequest] = []

  func execute(_ request: WorldCreationExecutionRequest) throws -> WorldCreationExecutionResult {
    requests.append(request)
    return WorldCreationExecutionResult(
      worldID: WorldID("created-(requests.count)"),
      name: request.request.name
    )
  }
}
