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

final class BackpackMaterializationPolicyTests: XCTestCase {
  func testBackpackIsPublicGeneralSourceButHasFixedLifecyclePolicy() throws {
    let backpack = try XCTUnwrap(
      BuiltinObjectCatalog.publicSources.first { $0.subtitle == "backpack" }
    )

    XCTAssertEqual(backpack.definition.exposure, .generalSource)
    XCTAssertEqual(backpack.definition.materializationPolicy, .fixedBackpackAttachment)
    XCTAssertEqual(backpack.definition.rootNode.title, "Backpack")
  }

  func testProvisioningUsesCanonicalSourcesAndFixedBackpackAttachment() throws {
    var fixture = try makeFixture()
    let agent = try AgentProvisioningService(catalog: fixture.catalog).provision(
      request(for: fixture.catalog),
      inventory: fixture.inventory,
      world: &fixture.world
    )

    XCTAssertEqual(agent.equipment.count, 6)
    XCTAssertEqual(fixture.world.objectIndex.objects.count, 6)
    let backpackID = try XCTUnwrap(agent.equipment[.backpack])
    let backpack = try XCTUnwrap(fixture.world.objectIndex.object(backpackID))
    XCTAssertEqual(
      backpack.location,
      .attachment(agentID: agent.id, role: .backpack)
    )
    XCTAssertEqual(backpack.lineage.materializationPolicy, .fixedBackpackAttachment)
    XCTAssertEqual(
      backpack.lineage.reason,
      .agentProvisioning(agentID: agent.id, role: .backpack)
    )
  }

  func testRoleSourceMismatchFailsBeforeAnyEquipmentIsMaterialized() throws {
    var fixture = try makeFixture()
    var request = request(for: fixture.catalog)
    request = AgentProvisioningRequest(
      agentID: request.agentID,
      worldID: request.worldID,
      operationID: request.operationID,
      equipmentSourceIDs: request.equipmentSourceIDs.merging(
        [.backpack: sourceID("eye", in: fixture.catalog)],
        uniquingKeysWith: { _, replacement in replacement }
      ),
      equipmentObjectIDs: request.equipmentObjectIDs,
      backpackSpaceID: request.backpackSpaceID
    )

    XCTAssertThrowsError(
      try AgentProvisioningService(catalog: fixture.catalog).provision(
        request,
        inventory: fixture.inventory,
        world: &fixture.world
      )
    ) { error in
      XCTAssertEqual(error as? ApplicationError, .equipmentSourceMismatch(.backpack))
    }
    XCTAssertTrue(fixture.world.objectIndex.objects.isEmpty)
    XCTAssertNil(fixture.world.agents.agent(request.agentID))
  }

  func testBackpackCannotBeOrdinarilyInstalledDuplicatedTemplatedOrRestocked() throws {
    var fixture = try makeFixture()
    let service = ObjectInstallationService(catalog: fixture.catalog)
    let reasons: [MaterializationReason] = [
      .humanInstall,
      .explicitDuplicate,
      .template(templateID: TemplateID("template"), nodeID: TemplateNodeID("node")),
      .restock(ruleID: RestockRuleID("rule")),
    ]

    for (index, reason) in reasons.enumerated() {
      XCTAssertThrowsError(
        try service.install(
          InstallObjectRequest(
            worldID: fixture.world.id,
            sourceID: sourceID("backpack", in: fixture.catalog),
            operationID: OperationID("backpack-attempt-\(index)"),
            objectID: ObjectID("backpack-attempt-\(index)"),
            location: .space(
              spaceID: fixture.worldSpaceID,
              coordinate: Coordinate(x: index + 1, y: 0)
            ),
            reason: reason
          ),
          inventory: fixture.inventory,
          world: &fixture.world
        )
      ) { error in
        XCTAssertEqual(error as? DomainError, .backpackMaterializationRestricted)
      }
    }
    XCTAssertTrue(fixture.world.objectIndex.objects.isEmpty)
  }

  func testOrdinaryObjectCannotTargetTheBackpackAttachment() throws {
    var fixture = try makeFixture()
    let service = ObjectInstallationService(catalog: fixture.catalog)

    XCTAssertThrowsError(
      try service.install(
        InstallObjectRequest(
          worldID: fixture.world.id,
          sourceID: sourceID("paper", in: fixture.catalog),
          operationID: OperationID("fake-backpack-target"),
          objectID: ObjectID("paper"),
          location: .attachment(agentID: AgentID("not-an-agent"), role: .backpack)
        ),
        inventory: fixture.inventory,
        world: &fixture.world
      )
    ) { error in
      XCTAssertEqual(error as? DomainError, .backpackAttachmentReserved)
    }
    XCTAssertTrue(fixture.world.objectIndex.objects.isEmpty)
  }

  func testRelocationToBackpackAttachmentRequiresCanonicalBackpackAndRegisteredAgent() throws {
    var fixture = try makeFixture()
    let paper = try ObjectInstallationService(catalog: fixture.catalog).install(
      InstallObjectRequest(
        worldID: fixture.world.id,
        sourceID: sourceID("paper", in: fixture.catalog),
        operationID: OperationID("paper-install"),
        objectID: ObjectID("paper"),
        location: .space(spaceID: fixture.worldSpaceID, coordinate: Coordinate(x: 1, y: 1))
      ),
      inventory: fixture.inventory,
      world: &fixture.world
    )

    XCTAssertThrowsError(
      try fixture.world.relocate(
        ObjectRelocationCommand(
          objectID: paper.id,
          expectedCurrentLocation: paper.location,
          destination: .attachment(agentID: AgentID("missing"), role: .backpack)
        ),
        operationID: OperationID("paper-fake-attachment")
      )
    ) { error in
      XCTAssertEqual(error as? DomainError, .backpackAttachmentReserved)
    }
    XCTAssertEqual(fixture.world.objectIndex.object(paper.id)?.location, paper.location)
  }

  func testNormalBackpackContentsCanRelocateWithoutChangingIdentity() throws {
    var fixture = try makeFixture()
    let agent = try AgentProvisioningService(catalog: fixture.catalog).provision(
      request(for: fixture.catalog),
      inventory: fixture.inventory,
      world: &fixture.world
    )
    let messengerID = try XCTUnwrap(agent.equipment[.messenger])
    let messenger = try XCTUnwrap(fixture.world.objectIndex.object(messengerID))

    try fixture.world.relocate(
      ObjectRelocationCommand(
        objectID: messengerID,
        expectedCurrentLocation: messenger.location,
        destination: .space(
          spaceID: fixture.worldSpaceID,
          coordinate: Coordinate(x: 8, y: 8)
        )
      ),
      operationID: OperationID("drop-messenger")
    )

    let dropped = try XCTUnwrap(fixture.world.objectIndex.object(messengerID))
    XCTAssertEqual(dropped.id, messenger.id)
    XCTAssertEqual(dropped.lineage, messenger.lineage)
    XCTAssertEqual(
      dropped.location,
      .space(
        spaceID: fixture.worldSpaceID,
        coordinate: Coordinate(x: 8, y: 8)
      ))
    XCTAssertEqual(dropped.revision, messenger.revision + 1)
  }

  private struct Fixture {
    let catalog: BuiltinObjectCatalog
    let inventory: InventoryStore
    var world: WorldAggregate
    let worldSpaceID: SpaceID
  }

  private func makeFixture() throws -> Fixture {
    let catalog = BuiltinObjectCatalog.standard
    var inventory = InventoryStore()
    _ = MikroKhorosApplication(catalog: catalog).bootstrap(inventory: &inventory)
    let worldID = WorldID("policy-world")
    let worldSpaceID = SpaceID("policy-world-space")
    var world = WorldAggregate(id: worldID)
    try world.addWorldSpace(WorldSpace(id: worldSpaceID, worldID: worldID))
    return Fixture(
      catalog: catalog,
      inventory: inventory,
      world: world,
      worldSpaceID: worldSpaceID
    )
  }

  private func request(for catalog: BuiltinObjectCatalog) -> AgentProvisioningRequest {
    let roles: [(EquipmentRole, String)] = [
      (.backpack, "backpack"), (.wallet, "wallet"), (.eye, "eye"),
      (.scratchpad, "scratchpad"), (.messenger, "messenger"),
      (.calculator, "calculator"),
    ]
    return AgentProvisioningRequest(
      agentID: AgentID("policy-agent"),
      worldID: WorldID("policy-world"),
      operationID: OperationID("policy-provision"),
      equipmentSourceIDs: Dictionary(
        uniqueKeysWithValues: roles.map { role, slug in
          (role, sourceID(slug, in: catalog))
        }),
      equipmentObjectIDs: Dictionary(
        uniqueKeysWithValues: roles.map { role, slug in
          (role, ObjectID("policy-object-\(slug)"))
        })
    )
  }

  private func sourceID(_ slug: String, in catalog: BuiltinObjectCatalog) -> InventorySourceID {
    catalog.publicSources.first { $0.subtitle == slug }!.sourceID
  }
}
