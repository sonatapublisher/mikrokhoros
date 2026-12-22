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

final class InventoryScopeTests: XCTestCase {
  private struct Fixture {
    let root: URL
    let inventory: InventoryStore
  }

  private func fixture() throws -> Fixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "mikrokhoros-inventory-scope-tests-\(UUID().uuidString)",
      isDirectory: true
    )
    let inventory = try InventoryStore(
      url: root.appendingPathComponent("inventory.json"),
      packageDirectory: root.appendingPathComponent("packages", isDirectory: true),
      credentialStore: FileCredentialStore(
        directory: root.appendingPathComponent("credentials", isDirectory: true)
      ),
      runtimeRegistry: .installedCLI()
    )
    return Fixture(root: root, inventory: inventory)
  }

  private func manifest(version: String = "1.0.0") throws -> ObjectPackageManifest {
    try ObjectPackageManifest(
      id: "scope.fixture",
      version: version,
      displayName: "Scope fixture",
      installation: PackageInstallationPolicy(
        onInstall: .createInventoryObject,
        additionalInventoryObjects: .allow
      ),
      object: DeclarativeObjectDefinition(
        type: "scope.fixture.object",
        name: "scope fixture",
        state: ["value": .number(0)],
        durability: 10
      ),
      management: ObjectManagementInterface(
        fields: [
          try ManagementField(
            id: "label",
            label: "Label",
            kind: .text,
            defaultValue: .string("general-a")
          ),
          try ManagementField(
            id: "mode",
            label: "Mode",
            kind: .choice,
            defaultValue: .string("normal"),
            choices: ["normal", "quiet"]
          ),
        ]
      )
    )
  }

  private func source(in fixture: Fixture) throws -> InventoryObjectRecord {
    try XCTUnwrap(
      fixture.inventory.install(data: JSONEncoder().encode(manifest())).inventoryObject
    )
  }

  func testNewForkFollowsGeneralUntilFieldIsOverriddenAndCanResumeInheritance() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let general = try source(in: fixture)
    let worldID = String(repeating: "a", count: 32)
    let fork = try fixture.inventory.fork(id: general.id, worldID: worldID)

    XCTAssertEqual(general.scope, .general)
    XCTAssertEqual(general.origin, .general)
    XCTAssertEqual(fork.scope, .world(worldID))
    XCTAssertEqual(fork.origin, .forkedFromGeneral(parentInventoryObjectID: general.id))
    XCTAssertTrue(fork.configurationOverrides.isEmpty)
    XCTAssertEqual(
      fixture.inventory.effectiveConfiguration(of: fork)["label"], .string("general-a"))

    _ = try fixture.inventory.configure(
      id: general.id,
      setting: ["label": .string("general-b")]
    )
    let following = try fixture.inventory.resolve(fork.id)
    XCTAssertEqual(
      fixture.inventory.effectiveConfiguration(of: following)["label"],
      .string("general-b")
    )

    let overridden = try fixture.inventory.configure(
      id: fork.id,
      setting: ["label": .string("fork-only")]
    )
    XCTAssertEqual(overridden.configurationOverrides["label"], .string("fork-only"))
    _ = try fixture.inventory.configure(
      id: general.id,
      setting: ["label": .string("general-c")]
    )
    let overriddenEffectiveLabel = try fixture.inventory.effectiveConfiguration(of: fork.id)[
      "label"]
    XCTAssertEqual(overriddenEffectiveLabel, .string("fork-only"))

    let inherited = try fixture.inventory.useFromGeneral(id: fork.id, fieldID: "label")
    XCTAssertNil(inherited.configurationOverrides["label"])
    let inheritedEffectiveLabel = fixture.inventory.effectiveConfiguration(of: inherited)["label"]
    XCTAssertEqual(inheritedEffectiveLabel, .string("general-c"))
  }

  func testGeneralAndWorldQueriesKeepDirectObjectsOutOfGeneralAndAllowMultipleForks() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let general = try source(in: fixture)
    let direct = try fixture.inventory.create(packageID: "scope.fixture")
    let worldA = String(repeating: "b", count: 32)
    let worldB = String(repeating: "c", count: 32)
    let first = try fixture.inventory.fork(id: general.id, worldID: worldA, name: "First")
    let second = try fixture.inventory.fork(id: general.id, worldID: worldA, name: "Second")
    let third = try fixture.inventory.fork(id: general.id, worldID: worldB, name: "Third")
    let movedDirect = try fixture.inventory.move(id: direct.id, to: .world(worldA))

    XCTAssertEqual(fixture.inventory.generalObjects().map(\.id), [general.id])
    XCTAssertEqual(
      try fixture.inventory.worldObjects(worldID: worldA).map(\.id).sorted(),
      [first.id, movedDirect.id, second.id].sorted()
    )
    XCTAssertEqual(try fixture.inventory.worldObjects(worldID: worldB).map(\.id), [third.id])
    XCTAssertEqual(
      try fixture.inventory.forks(of: general.id, in: worldA).map(\.id).sorted(),
      [first.id, second.id].sorted()
    )
    XCTAssertEqual(
      try fixture.inventory.dependentForks(of: general.id).map(\.id).sorted(),
      [first.id, second.id, third.id].sorted()
    )
  }

  func testMovingForkBackToGeneralPreservesEffectiveDataAndMakesItForkableAgain() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let general = try source(in: fixture)
    let worldID = String(repeating: "d", count: 32)
    let fork = try fixture.inventory.fork(id: general.id, worldID: worldID)
    _ = try fixture.inventory.configure(
      id: fork.id,
      setting: ["label": .string("moved-value")]
    )

    let plan = try fixture.inventory.planMove(id: fork.id, to: .general)
    XCTAssertEqual(plan.from, .world(worldID))
    XCTAssertEqual(plan.to, .general)
    XCTAssertFalse(plan.requiresDependentForkCleanup)
    let moved = try fixture.inventory.move(id: fork.id, to: .general)

    XCTAssertEqual(moved.scope, .general)
    XCTAssertEqual(moved.origin, .general)
    XCTAssertNil(moved.forkProvenance)
    XCTAssertTrue(moved.configurationOverrides.isEmpty)
    XCTAssertEqual(moved.configuration["label"], .string("moved-value"))
    let refork = try fixture.inventory.fork(id: moved.id, worldID: worldID)
    XCTAssertEqual(refork.forkProvenance?.parentInventoryObjectID, moved.id)
  }

  func testMovingGeneralWithForksReturnsPlanAndRequiresDependentCleanup() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let general = try source(in: fixture)
    let fork = try fixture.inventory.fork(
      id: general.id,
      worldID: String(repeating: "e", count: 32)
    )
    let destination = String(repeating: "f", count: 32)
    let plan = try fixture.inventory.planMove(id: general.id, to: .world(destination))

    XCTAssertEqual(plan.dependentForkIDs, [fork.id])
    XCTAssertThrowsError(try fixture.inventory.move(id: general.id, to: .world(destination))) {
      error in
      XCTAssertEqual(
        (error as? MikroKhorosError)?.issue.code,
        "inventory.move_has_dependent_forks"
      )
    }
    XCTAssertEqual(try fixture.inventory.resolve(general.id).scope, .general)
  }

  func testLegacyForkWithoutOverrideMapTreatsCopiedConfigurationAsOverrides() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let general = try source(in: fixture)
    let fork = try fixture.inventory.fork(
      id: general.id,
      worldID: String(repeating: "1", count: 32)
    )
    let encoded =
      try JSONSerialization.jsonObject(
        with: JSONEncoder().encode(fork)
      ) as! [String: Any]
    var legacy = encoded
    legacy.removeValue(forKey: "configurationOverrides")
    let data = try JSONSerialization.data(withJSONObject: legacy)
    let decoded = try JSONDecoder().decode(InventoryObjectRecord.self, from: data)

    XCTAssertEqual(decoded.configurationOverrides, decoded.configuration)
    XCTAssertTrue(decoded.isFork)
    XCTAssertEqual(
      fixture.inventory.effectiveConfiguration(of: decoded),
      decoded.configuration
    )
  }
}
