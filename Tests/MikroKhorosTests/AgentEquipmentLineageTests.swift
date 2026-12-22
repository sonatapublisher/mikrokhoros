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
import XCTest

@testable import MikroKhoros

final class AgentEquipmentLineageTests: XCTestCase {
  private func encode(_ document: WorldDocument) throws -> Data {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    return try encoder.encode(document)
  }

  private func decode(_ data: Data) throws -> WorldDocument {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(WorldDocument.self, from: data)
  }

  func testAgentGenesisMaterializesSixTrustedLineagedObjects() throws {
    let runtime = try testWorldRuntime()
    let agent = try runtime.createAgent(name: "lineaged-agent")
    let record = try XCTUnwrap(runtime.document.agents.first(where: { $0.id == agent.hash }))
    let equipment = try XCTUnwrap(record.equipmentLineage)

    XCTAssertNil(agent.backpack.parentSpace)
    XCTAssertNil(agent.primaryHeldObject)
    let entries: [(String, String, ObjectLineage)] = [
      ("backpack", record.genesis.backpack, equipment.backpack),
      ("wallet", record.genesis.wallet, equipment.wallet),
      ("eye", record.genesis.eye, equipment.eye),
      ("scratchpad", record.genesis.scratchpad, equipment.scratchpad),
      ("messenger", record.genesis.messenger, equipment.messenger),
      ("calculator", record.genesis.calculator, equipment.calculator),
    ]
    XCTAssertEqual(Set(entries.map { $0.1 }).count, 6)
    XCTAssertEqual(Set(entries.map { $0.2.deploymentID }).count, 6)
    XCTAssertEqual(Set(entries.map { $0.2.materializationOperationID }).count, 6)

    for (role, objectID, lineage) in entries {
      if role == "eye" { continue }
      let object = try XCTUnwrap(runtime.harness.findObject(objectID))
      XCTAssertEqual(object.lineage, lineage, role)
      XCTAssertEqual(lineage.definitionNodeKey, "root", role)
      XCTAssertEqual(lineage.provisioning?.scope, .agentGenesis, role)
      XCTAssertEqual(lineage.provisioning?.sourceWorldID, runtime.document.worldID, role)
      guard
        case .agentProvisioning(let materializedAgentID, let materializedRole) =
          lineage.materializationReason
      else {
        return XCTFail("\(role) did not retain agent provisioning reason")
      }
      XCTAssertEqual(materializedAgentID, agent.hash, role)
      XCTAssertEqual(materializedRole, role)
      if role == "backpack" {
        XCTAssertTrue(object === agent.backpack)
      } else {
        XCTAssertTrue(object.parentSpace === agent.backpack.container, role)
      }
    }

    _ = try runtime.addAgent(agent)
    XCTAssertEqual(agent.primaryHeldObject?.hash, record.genesis.eye)

    let encoded = try encode(runtime.document)
    let decoded = try decode(encoded)
    XCTAssertEqual(decoded.schemaVersion, WorldDocument.currentSchemaVersion)
    XCTAssertEqual(decoded.agents.first?.equipmentLineage, equipment)

    let restored = try testWorldRuntime(document: decoded)
    let restoredAgent = try restored.harness.resolveAgent(agent.hash)
    XCTAssertEqual(restoredAgent.primaryHeldObject?.hash, record.genesis.eye)
    XCTAssertEqual(
      restored.harness.objects.filter { object in
        entries.contains(where: { entry in entry.1 == object.hash })
      }.count,
      entries.count
    )
    for (_, objectID, lineage) in entries {
      XCTAssertEqual(restored.harness.findObject(objectID)?.lineage, lineage)
    }
  }

  func testSchemaEightWithoutEquipmentLineageMigratesByGenesisIdentity() throws {
    let runtime = try testWorldRuntime()
    let agent = try runtime.createAgent(name: "legacy-agent")
    var encoded = try XCTUnwrap(
      JSONSerialization.jsonObject(with: encode(runtime.document)) as? [String: Any]
    )
    encoded["schemaVersion"] = 8
    var agents = try XCTUnwrap(encoded["agents"] as? [[String: Any]])
    agents[0].removeValue(forKey: "equipmentLineage")
    encoded["agents"] = agents
    let data = try JSONSerialization.data(withJSONObject: encoded, options: [.sortedKeys])

    var schemaSeven = encoded
    schemaSeven["schemaVersion"] = 7
    schemaSeven.removeValue(forKey: "providerContinuations")
    let schemaSevenData = try JSONSerialization.data(
      withJSONObject: schemaSeven,
      options: [.sortedKeys]
    )
    let migratedSeven = try decode(schemaSevenData)
    XCTAssertEqual(migratedSeven.schemaVersion, WorldDocument.currentSchemaVersion)
    XCTAssertEqual(
      migratedSeven.agents.first?.equipmentLineage?.backpack.materializationReason,
      .legacyMigration)

    let migrated = try decode(data)
    XCTAssertEqual(migrated.schemaVersion, WorldDocument.currentSchemaVersion)
    let record = try XCTUnwrap(migrated.agents.first(where: { $0.id == agent.hash }))
    let equipment = try XCTUnwrap(record.equipmentLineage)
    for lineage in [
      equipment.backpack,
      equipment.wallet,
      equipment.eye,
      equipment.scratchpad,
      equipment.messenger,
      equipment.calculator,
    ] {
      XCTAssertEqual(lineage.materializationReason, .legacyMigration)
      XCTAssertEqual(lineage.definitionNodeKey, "root")
      XCTAssertEqual(lineage.provisioning?.scope, .agentGenesis)
    }

    let restored = try testWorldRuntime(document: migrated)
    XCTAssertEqual(
      restored.harness.objects.filter { object in
        [
          record.genesis.backpack,
          record.genesis.wallet,
          record.genesis.eye,
          record.genesis.scratchpad,
          record.genesis.messenger,
          record.genesis.calculator,
        ].contains(object.hash)
      }.count, 5)
    XCTAssertEqual(restored.harness.findAgent(agent.hash)?.backpack.hash, record.genesis.backpack)

    // The file-level migration persists the in-memory schema-9 projection;
    // accepting an old document must not leave the next startup on schema 8.
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "mikrokhoros-agent-equipment-migration-\(UUID().uuidString)",
        isDirectory: true)
    let url = root.appendingPathComponent("world.json")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try data.write(to: url, options: [.atomic])
    let loaded = try WorldStore.loadMigratingIfNeeded(from: url, root: root)
    XCTAssertEqual(loaded.schemaVersion, WorldDocument.currentSchemaVersion)
    let persisted =
      try JSONSerialization.jsonObject(with: Data(contentsOf: url))
      as! [String: Any]
    XCTAssertEqual(persisted["schemaVersion"] as? Int, WorldDocument.currentSchemaVersion)
    let persistedAgents = persisted["agents"] as! [[String: Any]]
    XCTAssertNotNil(persistedAgents[0]["equipmentLineage"])
  }

  func testSchemaNineRequiresAndAuthenticatesVisibleEquipmentLineage() throws {
    let runtime = try testWorldRuntime()
    _ = try runtime.createAgent(name: "current-agent")
    let encoded = try JSONSerialization.jsonObject(with: encode(runtime.document)) as! [String: Any]

    var missing = encoded
    var missingAgents = missing["agents"] as! [[String: Any]]
    missingAgents[0].removeValue(forKey: "equipmentLineage")
    missing["agents"] = missingAgents
    let missingData = try JSONSerialization.data(withJSONObject: missing, options: [.sortedKeys])
    XCTAssertThrowsError(try decode(missingData)) { error in
      XCTAssertTrue(String(describing: error).contains("equipment lineage"))
    }

    var forged = encoded
    var forgedAgents = forged["agents"] as! [[String: Any]]
    var lineage = forgedAgents[0]["equipmentLineage"] as! [String: Any]
    var backpack = lineage["backpack"] as! [String: Any]
    backpack["definitionNodeKey"] = "forged-node"
    lineage["backpack"] = backpack
    forgedAgents[0]["equipmentLineage"] = lineage
    forged["agents"] = forgedAgents
    let forgedData = try JSONSerialization.data(withJSONObject: forged, options: [.sortedKeys])
    XCTAssertThrowsError(try decode(forgedData)) { error in
      XCTAssertTrue(String(describing: error).contains("trusted source projection"))
    }
  }

  func testSchemaNineAcceptsOnlyTheExactLegacyMessengerEquipmentArtifact() throws {
    let runtime = try testWorldRuntime()
    _ = try runtime.createAgent(name: "legacy-messenger-agent")
    var encoded = try XCTUnwrap(
      JSONSerialization.jsonObject(with: encode(runtime.document)) as? [String: Any]
    )
    var agents = try XCTUnwrap(encoded["agents"] as? [[String: Any]])
    var equipment = try XCTUnwrap(agents[0]["equipmentLineage"] as? [String: Any])
    var messenger = try XCTUnwrap(equipment["messenger"] as? [String: Any])
    messenger["packageVersion"] = "1.0.0"
    messenger["packageHash"] = try FirstPartyPackageCatalog.legacyMessengerV1ContentHash()
    equipment["messenger"] = messenger
    agents[0]["equipmentLineage"] = equipment
    encoded["agents"] = agents

    let exactLegacy = try JSONSerialization.data(
      withJSONObject: encoded,
      options: [.sortedKeys]
    )
    let decoded = try decode(exactLegacy)
    XCTAssertEqual(
      decoded.agents.first?.equipmentLineage?.messenger.packageVersion,
      "1.0.0"
    )

    messenger["packageHash"] = String(repeating: "f", count: 64)
    equipment["messenger"] = messenger
    agents[0]["equipmentLineage"] = equipment
    encoded["agents"] = agents
    let forged = try JSONSerialization.data(
      withJSONObject: encoded,
      options: [.sortedKeys]
    )
    XCTAssertThrowsError(try decode(forged)) { error in
      XCTAssertTrue(String(describing: error).contains("trusted source projection"))
    }
  }
}
