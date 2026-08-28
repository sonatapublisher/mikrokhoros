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
import MikroKhorosWorld
import XCTest

final class WorldMutationTests: XCTestCase {
  func testLeafDeletionCleansWorldLocalUsingWithCompactImpact() throws {
    let fixture = try makeFixture()
    var world = fixture.world
    let paper = try materialize(
      slug: "paper",
      objectID: ObjectID("paper"),
      location: .space(spaceID: fixture.worldSpaceID, coordinate: Coordinate(x: 1, y: 1)),
      fixture: fixture,
      world: &world
    )
    try world.setUsing(UsingState(values: ["draft": .string("kept only in World")]), for: paper.id)

    let impact = try world.previewDeletion(of: paper.id)
    XCTAssertEqual(impact.objectIDs, [paper.id])
    XCTAssertEqual(impact.usingObjectIDs, [paper.id])
    XCTAssertFalse(impact.requiresTwoStepConfirmation)

    try world.delete(impact, operationID: OperationID("delete-paper"))
    XCTAssertNil(world.objectIndex.object(paper.id))
    XCTAssertNil(world.using[paper.id])
    XCTAssertEqual(world.events.last?.event, .objectDeleted(paper.id))
  }

  func testContainerDeletionPreviewsAndCleansExactSubtreeAndAgentBinding() throws {
    let fixture = try makeFixture()
    var world = fixture.world
    let container = try materialize(
      slug: "user-workspace",
      objectID: ObjectID("container"),
      location: .space(spaceID: fixture.worldSpaceID, coordinate: Coordinate(x: 2, y: 2)),
      fixture: fixture,
      world: &world
    )
    let containerSpaceID = SpaceID("container-space")
    try world.addContainerSpace(containerSpaceID, owner: container.id)
    let nested = try materialize(
      slug: "paper",
      objectID: ObjectID("nested-paper"),
      location: .space(spaceID: containerSpaceID, coordinate: Coordinate(x: 0, y: 0)),
      fixture: fixture,
      world: &world
    )
    try world.setUsing(UsingState(values: ["selected": .boolean(true)]), for: nested.id)
    world.register(
      AgentRecord(
        id: AgentID("agent"),
        equipment: [.custom("notebook"): nested.id]
      )
    )

    let impact = try world.previewDeletion(of: container.id)
    XCTAssertEqual(Set(impact.objectIDs), Set([container.id, nested.id]))
    XCTAssertEqual(impact.usingObjectIDs, [nested.id])
    XCTAssertEqual(impact.equipmentBindings.count, 1)
    XCTAssertTrue(impact.requiresTwoStepConfirmation)

    try world.delete(impact, operationID: OperationID("delete-container"))
    XCTAssertTrue(world.objectIndex.objects.isEmpty)
    XCTAssertNil(world.graph.space(containerSpaceID))
    XCTAssertTrue(try XCTUnwrap(world.agents.agent(AgentID("agent"))).equipment.isEmpty)
  }

  func testTypedJournalReplaysSpacesUsingAgentsRelocationAndDeletion() throws {
    let fixture = try makeFixture()
    var world = fixture.world
    let container = try materialize(
      slug: "user-workspace",
      objectID: ObjectID("replay-container"),
      location: .space(spaceID: fixture.worldSpaceID, coordinate: Coordinate(x: 3, y: 3)),
      fixture: fixture,
      world: &world
    )
    let containerSpaceID = SpaceID("replay-container-space")
    try world.addContainerSpace(
      containerSpaceID,
      owner: container.id,
      operationID: OperationID("add-container-space")
    )
    let nested = try materialize(
      slug: "paper",
      objectID: ObjectID("replay-paper"),
      location: .space(spaceID: containerSpaceID, coordinate: Coordinate(x: 0, y: 0)),
      fixture: fixture,
      world: &world
    )
    try world.setUsing(
      UsingState(values: ["selected": .boolean(true)]),
      for: nested.id,
      operationID: OperationID("set-using")
    )
    world.register(
      AgentRecord(
        id: AgentID("replay-agent"),
        equipment: [.custom("notebook"): nested.id]
      ),
      operationID: OperationID("register-agent")
    )
    try world.relocate(
      ObjectRelocationCommand(
        objectID: nested.id,
        expectedCurrentLocation: nested.location,
        destination: .space(
          spaceID: containerSpaceID,
          coordinate: Coordinate(x: 1, y: 0)
        )
      ),
      operationID: OperationID("relocate-paper")
    )
    let impact = try world.previewDeletion(of: container.id)
    try world.delete(impact, operationID: OperationID("delete-container"))

    let replayed = try WorldReducer().replay(worldID: world.id, events: world.events)
    XCTAssertEqual(replayed.graph, world.graph)
    XCTAssertEqual(replayed.using, world.using)
    XCTAssertEqual(replayed.agents, world.agents)
    XCTAssertEqual(replayed.events, world.events)
  }

  func testReplayRejectsNonCanonicalSequenceAndUsingBeforeMaterialization() throws {
    let worldID = WorldID("replay-invalid-world")
    let invalidSequence = WorldEventRecord(
      sequence: 2,
      operationID: OperationID("invalid-sequence"),
      event: .spaceAdded(Space(id: SpaceID("world-space"), owner: .world(worldID)))
    )
    XCTAssertThrowsError(
      try WorldReducer().replay(worldID: worldID, events: [invalidSequence])
    ) { error in
      XCTAssertEqual(error as? WorldError, .invalidEventSequence)
    }

    let missingObjectUsing = WorldEventRecord(
      sequence: 1,
      operationID: OperationID("invalid-using"),
      event: .usingStateSet(
        objectID: ObjectID("missing"),
        state: UsingState(values: ["value": .integer("1")])
      )
    )
    XCTAssertThrowsError(
      try WorldReducer().replay(worldID: worldID, events: [missingObjectUsing])
    ) { error in
      XCTAssertEqual(error as? WorldError, .replayStateMismatch)
    }
  }

  func testStaleDeletionPreviewCannotDeleteAChangedSubtree() throws {
    let fixture = try makeFixture()
    var world = fixture.world
    let container = try materialize(
      slug: "user-workspace",
      objectID: ObjectID("container"),
      location: .space(spaceID: fixture.worldSpaceID, coordinate: Coordinate(x: 2, y: 2)),
      fixture: fixture,
      world: &world
    )
    let containerSpaceID = SpaceID("container-space")
    try world.addContainerSpace(containerSpaceID, owner: container.id)
    let staleImpact = try world.previewDeletion(of: container.id)
    let nested = try materialize(
      slug: "paper",
      objectID: ObjectID("late-child"),
      location: .space(spaceID: containerSpaceID, coordinate: .init(x: 0, y: 0)),
      fixture: fixture,
      world: &world
    )

    XCTAssertThrowsError(
      try world.delete(staleImpact, operationID: OperationID("stale-delete"))
    ) { error in
      XCTAssertEqual(error as? WorldError, .deletionPreviewChanged)
    }
    XCTAssertNotNil(world.objectIndex.object(container.id))
    XCTAssertNotNil(world.objectIndex.object(nested.id))
  }

  func testFixedBackpackAttachmentCannotBePreviewedForDeletion() throws {
    let catalog = BuiltinObjectCatalog.standard
    var inventory = InventoryStore()
    _ = MikroKhorosApplication(catalog: catalog).bootstrap(inventory: &inventory)
    let roles: [(EquipmentRole, String)] = [
      (.backpack, "backpack"), (.wallet, "wallet"), (.eye, "eye"),
      (.scratchpad, "scratchpad"), (.messenger, "messenger"),
      (.calculator, "calculator"),
    ]
    let sourceIDs = Dictionary(
      uniqueKeysWithValues: roles.map { role, slug in
        (role, catalog.publicSources.first { $0.subtitle == slug }!.sourceID)
      })
    let objectIDs = Dictionary(
      uniqueKeysWithValues: roles.map { role, slug in
        (role, ObjectID("object-\(slug)"))
      })
    let worldID = WorldID("world")
    var world = WorldAggregate(id: worldID)
    try world.addWorldSpace(WorldSpace(id: SpaceID("world-space"), worldID: worldID))
    _ = try AgentProvisioningService().provision(
      AgentProvisioningRequest(
        agentID: AgentID("agent"),
        worldID: worldID,
        operationID: OperationID("provision"),
        equipmentSourceIDs: sourceIDs,
        equipmentObjectIDs: objectIDs
      ),
      inventory: inventory,
      world: &world
    )

    let backpackID = try XCTUnwrap(objectIDs[.backpack])
    XCTAssertThrowsError(try world.previewDeletion(of: backpackID)) { error in
      XCTAssertEqual(error as? DomainError, .fixedBackpackAttachment)
    }
    XCTAssertEqual(world.objectIndex.objects.count, 6)
  }

  private struct Fixture {
    let catalog: BuiltinObjectCatalog
    let inventory: InventoryStore
    let world: WorldAggregate
    let worldSpaceID: SpaceID
  }

  private func makeFixture() throws -> Fixture {
    let catalog = BuiltinObjectCatalog.standard
    var inventory = InventoryStore()
    _ = MikroKhorosApplication(catalog: catalog).bootstrap(inventory: &inventory)
    let worldID = WorldID("world")
    let worldSpaceID = SpaceID("world-space")
    var world = WorldAggregate(id: worldID)
    try world.addWorldSpace(WorldSpace(id: worldSpaceID, worldID: worldID))
    return Fixture(
      catalog: catalog,
      inventory: inventory,
      world: world,
      worldSpaceID: worldSpaceID
    )
  }

  private func materialize(
    slug: String,
    objectID: ObjectID,
    location: ObjectLocation,
    fixture: Fixture,
    world: inout WorldAggregate
  ) throws -> ObjectInstance {
    let source = try XCTUnwrap(fixture.catalog.publicSources.first { $0.subtitle == slug })
    return try ObjectInstallationService().install(
      InstallObjectRequest(
        worldID: world.id,
        sourceID: source.sourceID,
        operationID: OperationID("install-\(objectID.rawValue)"),
        objectID: objectID,
        location: location
      ),
      inventory: fixture.inventory,
      world: &world
    )
  }
}
