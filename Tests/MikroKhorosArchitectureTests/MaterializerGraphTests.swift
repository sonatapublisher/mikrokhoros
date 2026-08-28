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
import MikroKhorosArtifacts
import MikroKhorosDomain
import MikroKhorosInventory
import MikroKhorosObjectSDK
import MikroKhorosWorld
import XCTest

final class MaterializerGraphTests: XCTestCase {
  func testMaterializeGraphCreatesOwnedNodesTopologicallyWithStableRelations() throws {
    let definition = makeDefinition()
    let sourceID = InventorySourceID("general.device")
    var inventory = InventoryStore()
    try inventory.insert(InventorySource(id: sourceID, definition: definition.reference))

    let worldID = WorldID("materializer-world")
    let worldSpaceID = SpaceID("world-space")
    var world = WorldAggregate(id: worldID)
    try world.addWorldSpace(WorldSpace(id: worldSpaceID, worldID: worldID))

    let request = MaterializeObjectGraphRequest(
      worldID: worldID,
      sourceID: sourceID,
      operationID: OperationID("install-device"),
      rootObjectID: ObjectID("device"),
      rootLocation: .space(
        spaceID: worldSpaceID,
        coordinate: Coordinate(x: 4, y: 5)
      )
    )
    let result = try ObjectInstallationService(
      artifactResolver: StaticResolver(definition: definition)
    ).materializeGraph(request, inventory: inventory, world: &world)

    XCTAssertEqual(
      result.instances.map(\.id),
      [
        ObjectID("device"),
        ObjectID("device:child-a"),
        ObjectID("device:grandchild"),
        ObjectID("device:child-b"),
      ])
    XCTAssertEqual(result.root.id, ObjectID("device"))
    XCTAssertEqual(result.ownedInstances.count, 3)
    XCTAssertEqual(world.objectIndex.objects.count, 4)
    XCTAssertEqual(
      world.events.compactMap { record -> ObjectInstance? in
        guard case .objectMaterialized(let instance) = record.event else { return nil }
        return instance
      }.count,
      4
    )

    let rootSpace = try XCTUnwrap(world.graph.space(SpaceID("owned-space:device:root")))
    XCTAssertEqual(rootSpace.owner, .container(ObjectID("device")))
    let childSpace = try XCTUnwrap(
      world.graph.space(SpaceID("owned-space:device:child-a"))
    )
    XCTAssertEqual(childSpace.owner, .container(ObjectID("device:child-a")))

    let root = try XCTUnwrap(world.objectIndex.object(ObjectID("device")))
    XCTAssertEqual(
      root.location,
      .space(spaceID: worldSpaceID, coordinate: Coordinate(x: 4, y: 5))
    )
    let childA = try XCTUnwrap(world.objectIndex.object(ObjectID("device:child-a")))
    XCTAssertEqual(
      childA.location,
      .space(
        spaceID: SpaceID("owned-space:device:root"),
        coordinate: Coordinate(x: 2, y: 3)
      )
    )
    let childB = try XCTUnwrap(world.objectIndex.object(ObjectID("device:child-b")))
    XCTAssertEqual(
      childB.location,
      .space(
        spaceID: SpaceID("owned-space:device:root"),
        coordinate: Coordinate(x: 1, y: 0)
      )
    )
    let grandchild = try XCTUnwrap(world.objectIndex.object(ObjectID("device:grandchild")))
    XCTAssertEqual(
      grandchild.location,
      .space(
        spaceID: SpaceID("owned-space:device:child-a"),
        coordinate: Coordinate(x: 0, y: 7)
      )
    )

    XCTAssertTrue(
      result.instances.allSatisfy { instance in
        instance.lineage.sourceID == sourceID
          && instance.lineage.definition == definition.reference
          && instance.lineage.materializationOperationID == request.operationID
          && instance.lineage.reason == request.reason
      })
    XCTAssertEqual(
      result.instances.map(\.lineage.definitionNode),
      [
        ObjectDefinitionNodeKey("root"),
        ObjectDefinitionNodeKey("child-a"),
        ObjectDefinitionNodeKey("grandchild"),
        ObjectDefinitionNodeKey("child-b"),
      ]
    )
  }

  func testRetryReturnsExistingGraphWithoutAddingObjectsOrEvents() throws {
    let definition = makeDefinition()
    let sourceID = InventorySourceID("general.device")
    var inventory = InventoryStore()
    try inventory.insert(InventorySource(id: sourceID, definition: definition.reference))
    let worldID = WorldID("retry-world")
    let spaceID = SpaceID("world-space")
    var world = WorldAggregate(id: worldID)
    try world.addWorldSpace(WorldSpace(id: spaceID, worldID: worldID))
    let service = ObjectInstallationService(
      artifactResolver: StaticResolver(definition: definition)
    )
    let request = MaterializeObjectGraphRequest(
      worldID: worldID,
      sourceID: sourceID,
      operationID: OperationID("retry-install"),
      rootObjectID: ObjectID("retry-device"),
      rootLocation: .space(spaceID: spaceID, coordinate: Coordinate(x: 0, y: 0))
    )

    let first = try service.materializeGraph(request, inventory: inventory, world: &world)
    let firstEvents = world.events
    let second = try service.materializeGraph(request, inventory: inventory, world: &world)

    XCTAssertEqual(second.instances, first.instances)
    XCTAssertEqual(world.objectIndex.objects.count, first.instances.count)
    XCTAssertEqual(world.events, firstEvents)
  }

  func testInvalidGraphOrCollisionLeavesWorldUntouched() throws {
    let definition = makeDefinition()
    let occupyingDefinition = makeDefinition(id: "org.example.other-device")
    let sourceID = InventorySourceID("general.device")
    let occupyingSourceID = InventorySourceID("general.other-device")
    var inventory = InventoryStore()
    try inventory.insert(InventorySource(id: sourceID, definition: definition.reference))
    try inventory.insert(
      InventorySource(id: occupyingSourceID, definition: occupyingDefinition.reference)
    )
    let worldID = WorldID("atomic-world")
    let spaceID = SpaceID("world-space")
    var world = WorldAggregate(id: worldID)
    try world.addWorldSpace(WorldSpace(id: spaceID, worldID: worldID))

    let occupyingService = ObjectInstallationService(
      artifactResolver: StaticResolver(definition: occupyingDefinition)
    )
    _ = try occupyingService.materializeGraph(
      MaterializeObjectGraphRequest(
        worldID: worldID,
        sourceID: occupyingSourceID,
        operationID: OperationID("occupying-operation"),
        rootObjectID: ObjectID("atomic-device"),
        rootLocation: .space(spaceID: spaceID, coordinate: Coordinate(x: 8, y: 8))
      ),
      inventory: inventory,
      world: &world
    )
    let eventsBefore = world.events
    let objectsBefore = world.objectIndex.objects

    XCTAssertThrowsError(
      try ObjectInstallationService(artifactResolver: StaticResolver(definition: definition))
        .materializeGraph(
          MaterializeObjectGraphRequest(
            worldID: worldID,
            sourceID: sourceID,
            operationID: OperationID("atomic-operation"),
            rootObjectID: ObjectID("atomic-device"),
            rootLocation: .space(spaceID: spaceID, coordinate: Coordinate(x: 0, y: 0))
          ),
          inventory: inventory,
          world: &world
        )
    )
    XCTAssertEqual(world.objectIndex.objects, objectsBefore)
    XCTAssertEqual(world.events, eventsBefore)
  }

  private struct StaticResolver: ObjectDefinitionArtifactResolver {
    let definition: ObjectDefinition

    func verifiedArtifact(
      for reference: ObjectDefinitionReference
    ) throws -> VerifiedObjectDefinitionArtifact {
      guard reference == definition.reference else {
        throw ArtifactError.notFound(reference)
      }
      return try VerifiedObjectDefinitionArtifact(
        ObjectDefinitionArtifact(definition: definition)
      )
    }
  }

  private func makeDefinition(id: String = "org.example.device") -> ObjectDefinition {
    let root = ObjectDefinitionNode(
      key: ObjectDefinitionNodeKey("root"),
      objectType: "device.object",
      title: "Device",
      subtitle: "device",
      ownedChildren: [
        ObjectDefinitionNodeKey("child-b"),
        ObjectDefinitionNodeKey("child-a"),
      ]
    )
    let childA = ObjectDefinitionNode(
      key: ObjectDefinitionNodeKey("child-a"),
      objectType: "child-a.object",
      title: "Child A",
      subtitle: "child-a",
      ownedChildren: [ObjectDefinitionNodeKey("grandchild")],
      localOffset: Coordinate(x: 2, y: 3)
    )
    let childB = ObjectDefinitionNode(
      key: ObjectDefinitionNodeKey("child-b"),
      objectType: "child-b.object",
      title: "Child B",
      subtitle: "child-b"
    )
    let grandchild = ObjectDefinitionNode(
      key: ObjectDefinitionNodeKey("grandchild"),
      objectType: "grandchild.object",
      title: "Grandchild",
      subtitle: "grandchild",
      localOffset: Coordinate(x: 0, y: 7)
    )
    let provisional = ObjectDefinition(
      id: ObjectDefinitionID(id),
      version: SemanticVersion(major: 1, minor: 0, patch: 0),
      contentHash: ContentHash("placeholder"),
      rootNode: root,
      ownedNodes: [childB, childA, grandchild]
    )
    return ObjectDefinition(
      id: provisional.id,
      version: provisional.version,
      contentHash: ArtifactHasher.contentHash(for: provisional),
      rootNode: provisional.rootNode,
      ownedNodes: provisional.ownedNodes,
      configuration: provisional.configuration,
      using: provisional.using,
      presentation: provisional.presentation,
      capabilities: provisional.capabilities,
      exposure: provisional.exposure,
      materializationPolicy: provisional.materializationPolicy
    )
  }
}
