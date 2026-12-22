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
import MikroKhorosTemplates
import XCTest

final class UserWorldTemplatesTests: XCTestCase {
  func testWorldCreationDefaultsToExplicitEmptyAndCatalogOffersDefaultKhoros() throws {
    let request = try WorldCreationRequest(name: "blank")
    XCTAssertEqual(request.template, .empty)

    let choices = WorldTemplateCatalog.standard.choices()
    XCTAssertEqual(choices.first?.id, TemplateID("empty"))
    let defaultChoice = try XCTUnwrap(choices.first { $0.id == TemplateID("default-khoros") })
    XCTAssertTrue(defaultChoice.isDefault)
    XCTAssertEqual(defaultChoice.origin, .builtIn)
    XCTAssertEqual(defaultChoice.version, SemanticVersion(major: 1, minor: 1, patch: 0))

    let resolvedLegacy = try WorldTemplateCatalog.standard.resolvePersisted(
      origin: .builtIn,
      id: TemplateID("default-khoros"),
      version: SemanticVersion(major: 1, minor: 0, patch: 0),
      contentHash: ContentHash(
        "49b2abe3c8bd7337cfcd3c4593495a3c8115a87cab3122b227db9984e3b87adc"
      )
    )
    guard case .builtIn(let legacy) = resolvedLegacy else {
      return XCTFail("legacy built-in must resolve through its exact compatibility identity")
    }
    XCTAssertEqual(legacy.version, SemanticVersion(major: 1, minor: 0, patch: 0))
    XCTAssertEqual(
      legacy.contentHash,
      ContentHash("49b2abe3c8bd7337cfcd3c4593495a3c8115a87cab3122b227db9984e3b87adc")
    )
  }

  func testCaptureKeepsOrdinaryGraphAndDropsCustodyUsingAndSecrets() throws {
    let normalDefinition = makeDefinition(
      id: "org.example.device",
      rootKey: "root",
      childKey: "child"
    )
    let backpackDefinition = makeDefinition(
      id: "org.example.backpack",
      rootKey: "root",
      childKey: "child"
    )
    let normalSource = InventorySourceID("general.device")
    let normalRoot = makeInstance(
      id: ObjectID("normal-root"),
      sourceID: normalSource,
      definition: normalDefinition,
      node: "root",
      operation: "op-normal-root",
      location: .space(spaceID: SpaceID("main"), coordinate: Coordinate(x: 2, y: 3))
    )
    let normalChild = makeInstance(
      id: ObjectID("normal-child"),
      sourceID: normalSource,
      definition: normalDefinition,
      node: "child",
      operation: "op-normal-child",
      location: .space(spaceID: SpaceID("main"), coordinate: Coordinate(x: 3, y: 3))
    )
    let backpack = makeInstance(
      id: ObjectID("backpack"),
      sourceID: InventorySourceID("general.backpack"),
      definition: backpackDefinition,
      node: "root",
      operation: "op-backpack",
      location: .attachment(agentID: AgentID("agent"), role: .backpack)
    )
    let backpackChild = makeInstance(
      id: ObjectID("backpack-child"),
      sourceID: InventorySourceID("general.backpack"),
      definition: backpackDefinition,
      node: "child",
      operation: "op-backpack-child",
      location: .space(spaceID: SpaceID("main"), coordinate: Coordinate(x: 4, y: 3))
    )
    let usingRoot = makeInstance(
      id: ObjectID("using-root"),
      sourceID: InventorySourceID("general.device"),
      definition: normalDefinition,
      node: "root",
      operation: "op-using",
      location: .space(spaceID: SpaceID("main"), coordinate: Coordinate(x: 5, y: 3)),
      reason: .restock(ruleID: RestockRuleID("rule"))
    )
    let usingChild = makeInstance(
      id: ObjectID("using-child"),
      sourceID: InventorySourceID("general.device"),
      definition: normalDefinition,
      node: "child",
      operation: "op-using-child",
      location: .space(spaceID: SpaceID("main"), coordinate: Coordinate(x: 6, y: 3))
    )
    let world = try WorldTemplateWorldSnapshot(
      worldID: WorldID("world-1"),
      worldName: "Example",
      objects: [
        WorldTemplateObjectSnapshot(
          instance: normalRoot,
          definition: normalDefinition,
          sourceScope: .general,
          sourceConfiguration: [
            "label": .string("saved"),
            "credential": .string("must-not-be-captured"),
          ]
        ),
        WorldTemplateObjectSnapshot(
          instance: normalChild,
          parentObjectID: normalRoot.id,
          definition: normalDefinition,
          sourceScope: .general,
          sourceConfiguration: [
            "label": .string("saved"),
            "credential": .string("must-not-be-captured"),
          ]
        ),
        WorldTemplateObjectSnapshot(
          instance: backpack,
          definition: backpackDefinition,
          sourceScope: .general
        ),
        WorldTemplateObjectSnapshot(
          instance: backpackChild,
          parentObjectID: backpack.id,
          definition: backpackDefinition,
          sourceScope: .general
        ),
        WorldTemplateObjectSnapshot(
          instance: usingRoot,
          definition: normalDefinition,
          sourceScope: .general,
          isUsing: true
        ),
        WorldTemplateObjectSnapshot(
          instance: usingChild,
          parentObjectID: usingRoot.id,
          definition: normalDefinition,
          sourceScope: .general
        ),
      ],
      agents: [WorldTemplateAgentSnapshot(id: AgentID("agent"), equipmentObjectIDs: [backpack.id])]
    )

    let sanitizer = WorldTemplateSanitizer()
    let preview = try sanitizer.preview(world: world)
    XCTAssertEqual(preview.includedObjectCount, 2)
    XCTAssertEqual(preview.includedSourceCount, 1)
    XCTAssertTrue(preview.exclusions.contains { $0.reason == .fixedBackpack })
    XCTAssertTrue(preview.exclusions.contains { $0.reason == .childOfAgentCustody })
    XCTAssertTrue(preview.exclusions.contains { $0.reason == .using })
    XCTAssertTrue(preview.exclusions.contains { $0.reason == .childOfUsing })
    XCTAssertTrue(preview.canCreate)

    let capture = try sanitizer.sanitize(
      world: world,
      id: TemplateID("my-world"),
      displayName: "My World",
      summary: "Saved layout"
    )
    let definition = try XCTUnwrap(capture.definition)
    XCTAssertEqual(definition.nodes.count, 2)
    XCTAssertEqual(definition.sources.count, 1)
    XCTAssertEqual(definition.sources[0].configuration["label"], .string("saved"))
    XCTAssertNil(definition.sources[0].configuration["credential"])
    XCTAssertNotEqual(definition.contentHash.rawValue, "")
    XCTAssertEqual(
      definition.contentHash,
      try sanitizer.sanitize(
        world: world,
        id: TemplateID("my-world"),
        displayName: "My World",
        summary: "Saved layout"
      ).definition?.contentHash
    )
  }

  func testCreatePersistsExactUserTemplateIdentity() throws {
    let definition = makeDefinition(id: "org.example.simple", rootKey: "root", childKey: "child")
    let instance = makeInstance(
      id: ObjectID("simple"),
      sourceID: InventorySourceID("source.simple"),
      definition: definition,
      node: "root",
      operation: "op-simple",
      location: .space(spaceID: SpaceID("main"), coordinate: Coordinate(x: 0, y: 0))
    )
    let world = try WorldTemplateWorldSnapshot(
      worldID: WorldID("world-2"),
      worldName: "Example",
      objects: [WorldTemplateObjectSnapshot(instance: instance, definition: definition)]
    )
    let service = WorldTemplateService()
    let plan = try service.planCreate(
      from: world,
      id: TemplateID("simple-template"),
      displayName: "Simple"
    )
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("mikrokhoros-user-template-\(UUID().uuidString).json")
    let store = try UserWorldTemplateStore(url: url, loadIfPresent: false)
    defer { try? FileManager.default.removeItem(at: url) }
    let created = try service.create(plan, in: store)
    let reloaded = try UserWorldTemplateStore(url: url)
    XCTAssertEqual(
      try reloaded.resolvePersisted(
        id: created.id,
        version: created.version,
        contentHash: created.contentHash
      ),
      created.definition
    )
  }

  func testApplyPreflightReusesGeneralAndAdaptsRootAndDescendantsTogether() throws {
    let definition = makeDefinition(id: "org.example.device", rootKey: "root", childKey: "child")
    let source = try UserWorldTemplateSource(
      id: InventorySourceID("source.device"),
      definition: definition.reference,
      sourceRevision: 3,
      scope: .general,
      configuration: ["label": .string("saved")]
    )
    let root = try UserWorldTemplateNode(
      id: TemplateNodeID("root-node"),
      sourceID: source.id,
      definition: definition.reference,
      definitionNode: ObjectDefinitionNodeKey("root"),
      spaceID: SpaceID("main"),
      coordinate: Coordinate(x: 0, y: 0),
      objectType: "device.object",
      title: "Device",
      subtitle: "device"
    )
    let child = try UserWorldTemplateNode(
      id: TemplateNodeID("child-node"),
      parentID: root.id,
      sourceID: source.id,
      definition: definition.reference,
      definitionNode: ObjectDefinitionNodeKey("child"),
      spaceID: SpaceID("main"),
      coordinate: Coordinate(x: 1, y: 0),
      objectType: "child.object",
      title: "Child",
      subtitle: "child"
    )
    let template = try UserWorldTemplateDefinition(
      id: TemplateID("layout"),
      displayName: "Layout",
      sources: [source],
      nodes: [root, child]
    )
    let target = try WorldTemplateApplyWorldSnapshot(
      worldID: WorldID("world-3"),
      worldFingerprint: "fingerprint",
      occupiedLocations: [
        WorldTemplateOccupiedLocation(
          spaceID: SpaceID("main"),
          coordinate: Coordinate(x: 0, y: 0),
          objectID: ObjectID("existing")
        )
      ],
      sources: [
        WorldTemplateSourceAvailability(
          sourceID: source.id,
          definition: source.definition,
          revision: 3,
          scope: .general
        )
      ]
    )
    let resolver = DictionaryDefinitionResolver(definitions: [definition])
    let plan = try WorldTemplateService().preflightApply(
      template: template,
      target: target,
      autoAdapt: true,
      definitionResolver: resolver
    )
    XCTAssertEqual(plan.sources.first?.action, .reuseGeneral)
    XCTAssertTrue(plan.collisions.isEmpty)
    XCTAssertNotEqual(plan.nodes[0].actualCoordinate, root.coordinate)
    XCTAssertEqual(
      plan.nodes[1].actualCoordinate.x - plan.nodes[0].actualCoordinate.x,
      child.coordinate.x - root.coordinate.x
    )
  }

  private struct DictionaryDefinitionResolver: WorldTemplateDefinitionResolver {
    let definitions: [ObjectDefinition]

    func resolveDefinition(_ reference: ObjectDefinitionReference) throws -> ObjectDefinition {
      guard let definition = definitions.first(where: { $0.reference == reference }) else {
        throw WorldTemplateError.sourceUnavailable(reference.id.rawValue)
      }
      return definition
    }
  }

  private func makeDefinition(
    id: String,
    rootKey: String,
    childKey: String
  ) -> ObjectDefinition {
    ObjectDefinition(
      id: ObjectDefinitionID(id),
      version: SemanticVersion(major: 1, minor: 0, patch: 0),
      contentHash: ContentHash("hash-\(id)"),
      rootNode: ObjectDefinitionNode(
        key: ObjectDefinitionNodeKey(rootKey),
        objectType: "device.object",
        title: "Device",
        subtitle: "device",
        ownedChildren: [ObjectDefinitionNodeKey(childKey)]
      ),
      ownedNodes: [
        ObjectDefinitionNode(
          key: ObjectDefinitionNodeKey(childKey),
          objectType: "child.object",
          title: "Child",
          subtitle: "child"
        )
      ],
      configuration: ConfigurationSchema(fields: [
        ManagementField(id: "label", label: "Label"),
        ManagementField(id: "credential", label: "Credential", secret: true),
      ])
    )
  }

  private func makeInstance(
    id: ObjectID,
    sourceID: InventorySourceID,
    definition: ObjectDefinition,
    node: String,
    operation: String,
    location: ObjectLocation,
    reason: MaterializationReason = .humanInstall
  ) -> ObjectInstance {
    ObjectInstance(
      id: id,
      lineage: ObjectInstanceLineage(
        sourceID: sourceID,
        sourceRevision: 1,
        definition: definition.reference,
        definitionNode: ObjectDefinitionNodeKey(node),
        materializationOperationID: OperationID(operation),
        reason: reason
      ),
      location: location
    )
  }
}
