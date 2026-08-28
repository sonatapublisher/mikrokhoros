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
import MikroKhorosPersistence
import MikroKhorosPresentation
import MikroKhorosTemplates
import MikroKhorosWorld
import XCTest

final class ArchitectureTests: XCTestCase {
  func testAllModularTargetsCanBeImportedThroughTheDeclaredDAG() {
    let catalog = BuiltinObjectCatalog.standard
    XCTAssertGreaterThanOrEqual(catalog.publicSources.count, 15)
    XCTAssertTrue(catalog.publicSources.contains { $0.title == "Eye" })
    XCTAssertTrue(catalog.publicSources.contains { $0.title == "Messenger" })

    var inventory = InventoryStore()
    let application = MikroKhorosApplication(catalog: catalog)
    let result = application.bootstrap(inventory: &inventory)
    XCTAssertEqual(result.seededSourceIDs.count, catalog.publicSources.count)
    XCTAssertEqual(inventory.generalSources().count, catalog.publicSources.count)
  }

  func testBackpackAttachmentIsNotAWorldDropTransition() {
    let backpack = ObjectLocation.attachment(
      agentID: AgentID("agent"),
      role: .backpack
    )
    let worldSpace = ObjectLocation.space(
      spaceID: SpaceID("world-space"),
      coordinate: Coordinate(x: 0, y: 0)
    )
    XCTAssertFalse(backpack.canRelocate(to: worldSpace))
    XCTAssertTrue(backpack.canRelocate(to: backpack))
  }

  func testAgentEquipmentUsesOrdinaryObjectLocations() throws {
    let agent = AgentID("agent")
    let backpack = ObjectID("backpack")
    let backpackSpace = SpaceID("backpack-space")
    XCTAssertEqual(
      try AgentProvisioningService.location(
        for: .backpack,
        agentID: agent,
        backpackObjectID: backpack,
        backpackSpaceID: backpackSpace
      ),
      .attachment(agentID: agent, role: .backpack)
    )
    XCTAssertEqual(
      try AgentProvisioningService.location(
        for: .eye,
        agentID: agent,
        backpackObjectID: backpack,
        backpackSpaceID: backpackSpace
      ),
      .holding(agentID: agent, slot: 1)
    )
    XCTAssertEqual(
      try AgentProvisioningService.location(
        for: .messenger,
        agentID: agent,
        backpackObjectID: backpack,
        backpackSpaceID: backpackSpace
      ),
      .space(spaceID: backpackSpace, coordinate: Coordinate(x: 2, y: 0))
    )
  }

  func testAgentProvisioningMaterializesOneAtomicOrdinaryObjectGraph() throws {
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
    let agent = try AgentProvisioningService().provision(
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

    XCTAssertEqual(agent.equipment.count, 6)
    XCTAssertEqual(world.objectIndex.objects.count, 6)
    XCTAssertEqual(
      world.objectIndex.object(ObjectID("object-backpack"))?.location,
      .attachment(agentID: AgentID("agent"), role: .backpack)
    )
    XCTAssertEqual(
      world.objectIndex.object(ObjectID("object-messenger"))?.location,
      .space(
        spaceID: SpaceID("backpack-space:object-backpack"),
        coordinate: Coordinate(x: 2, y: 0)
      )
    )
    XCTAssertEqual(
      world.objectIndex.object(ObjectID("object-eye"))?.location,
      .holding(agentID: AgentID("agent"), slot: 1)
    )
    XCTAssertTrue(world.objectIndex.objects.allSatisfy { $0.lineage.sourceRevision > 0 })
  }

  func testDefinitionHashAndOwnedChildrenAreCanonical() throws {
    let catalog = BuiltinObjectCatalog.standard
    let marketplace = try XCTUnwrap(
      catalog.publicSources.first { $0.title == "Marketplace" }
    )
    let artifact = ObjectDefinitionArtifact(definition: marketplace.definition)
    XCTAssertNoThrow(try artifact.verify())
    for source in catalog.publicSources {
      let sourceArtifact = catalog.artifact(for: source.definition.reference)
      XCTAssertNotNil(sourceArtifact)
      XCTAssertNoThrow(try sourceArtifact?.verify())
    }
    XCTAssertTrue(
      catalog.ownedChildren.contains {
        $0.parentSourceID == marketplace.sourceID && $0.node.title == "Merchant"
      }
    )
  }

  func testExactValuesRejectLossyOrAmbiguousNumbers() throws {
    XCTAssertNoThrow(try ObjectValue.integer("9007199254740993").validate())
    XCTAssertNoThrow(try ObjectValue.integer(String(Int.max)).validate())
    XCTAssertNoThrow(try ObjectValue.decimal("0.125").validate())
    XCTAssertThrowsError(try ObjectValue.integer("01").validate())
    XCTAssertThrowsError(try ObjectValue.integer("-0").validate())
    XCTAssertThrowsError(try ObjectValue.decimal("1.20").validate())
    XCTAssertThrowsError(try ObjectValue.decimal("1e3").validate())
  }

  func testCustodyRelocationRequiresTheExactAgentAndKeepsIdentity() throws {
    let catalog = BuiltinObjectCatalog.standard
    let eyeSource = try XCTUnwrap(catalog.publicSources.first { $0.subtitle == "eye" })
    var inventory = InventoryStore()
    inventory.seed([
      InventorySourceDescriptor(id: eyeSource.sourceID, definition: eyeSource.definition.reference)
    ])
    let worldID = WorldID("world")
    let worldSpace = SpaceID("world-space")
    let objectID = ObjectID("eye")
    let agentID = AgentID("agent")
    var world = WorldAggregate(id: worldID)
    try world.addWorldSpace(WorldSpace(id: worldSpace, worldID: worldID))
    _ = try ObjectInstallationService().install(
      InstallObjectRequest(
        worldID: worldID,
        sourceID: eyeSource.sourceID,
        operationID: OperationID("eye-install"),
        objectID: objectID,
        location: .holding(agentID: agentID, slot: 1),
        reason: .agentProvisioning(agentID: agentID, role: .eye)
      ),
      inventory: inventory,
      world: &world
    )

    XCTAssertThrowsError(
      try world.relocate(
        ObjectRelocationCommand(
          objectID: objectID,
          expectedCurrentLocation: .holding(agentID: agentID, slot: 1),
          destination: .space(spaceID: worldSpace, coordinate: Coordinate(x: 2, y: 3))
        ),
        operationID: OperationID("unauthorized-drop")
      )
    )
    try world.relocate(
      ObjectRelocationCommand(
        objectID: objectID,
        expectedCurrentLocation: .holding(agentID: agentID, slot: 1),
        destination: .space(spaceID: worldSpace, coordinate: Coordinate(x: 2, y: 3)),
        actingAgentID: agentID
      ),
      operationID: OperationID("drop")
    )
    let dropped = try XCTUnwrap(world.objectIndex.object(objectID))
    XCTAssertEqual(dropped.id, objectID)
    XCTAssertEqual(dropped.lineage.sourceID, eyeSource.sourceID)
    XCTAssertEqual(dropped.revision, 2)
  }
}
