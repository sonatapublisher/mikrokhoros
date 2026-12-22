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

final class MarketplaceUsingTests: XCTestCase {
  private final class RequestBox: @unchecked Sendable {
    var value: ObjectHumanUsingOperationRequest?
  }

  private struct MarketplaceFixture {
    let root: URL
    let inventory: InventoryStore
    let runtime: WorldRuntime
    let marketplace: MikroObject
  }

  private func marketplaceFixture() throws -> MarketplaceFixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "mikrokhoros-marketplace-using-tests-\(UUID().uuidString)",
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
    let runtime = try WorldRuntime(
      inventory: inventory,
      treasuryAuthority: testTreasuryAuthorityState,
      productRoot: root
    )
    let templates = WorldTemplateService()
    let plan = try templates.preflight(
      templateID: "default-khoros",
      inventory: inventory,
      runtime: runtime
    )
    _ = try templates.apply(plan, inventory: inventory, runtime: runtime)
    return MarketplaceFixture(
      root: root,
      inventory: inventory,
      runtime: runtime,
      marketplace: try runtime.defaultKhorosFacility(.marketplace)
    )
  }

  func testMarketplaceDeclaresOnlyWorldUsingActionsWithExplicitTypedControls() throws {
    let manifest = try FirstPartyPackageCatalog.manifest(named: "marketplace")

    XCTAssertEqual(manifest.version, "1.1.0")
    // Stock is Using data. It must not accidentally appear in Inventory
    // Config just because the package has a management interface.
    XCTAssertTrue(manifest.management.fields.isEmpty)
    XCTAssertTrue(manifest.management.actions.allSatisfy { $0.scope == .world })
    XCTAssertTrue(manifest.management.views.allSatisfy { $0.scope == .world })

    let add = try XCTUnwrap(manifest.management.actions.first { $0.id == "stock-add" })
    XCTAssertEqual(add.parameters, ["source-object", "price", "target-stock", "total-cap"])
    let source = try XCTUnwrap(add.inputFields.first { $0.id == "source-object" })
    XCTAssertEqual(source.kind, .text)
    XCTAssertEqual(source.control, .autocomplete)
    XCTAssertEqual(source.optionSource, .dynamic)
    XCTAssertEqual(source.completion?.minimumCharacters, 0)
    XCTAssertEqual(source.valueShape, .scalar)

    let price = try XCTUnwrap(add.inputFields.first { $0.id == "price" })
    XCTAssertEqual(price.kind, .decimal)
    XCTAssertEqual(price.control, .decimal)
    XCTAssertEqual(price.minimum, 0.01)

    let target = try XCTUnwrap(add.inputFields.first { $0.id == "target-stock" })
    XCTAssertEqual(target.kind, .integer)
    XCTAssertEqual(target.control, .integer)
    XCTAssertEqual(target.minimum, 0)

    let cap = try XCTUnwrap(add.inputFields.first { $0.id == "total-cap" })
    XCTAssertEqual(cap.kind, .integer)
    XCTAssertEqual(cap.control, .integer)
    XCTAssertEqual(cap.minimum, 0)

    XCTAssertNotNil(manifest.management.actions.first { $0.id == "stock-update" })
    XCTAssertNotNil(manifest.management.actions.first { $0.id == "stock-remove" })
    XCTAssertNotNil(manifest.management.views.first { $0.id == "stock" })

    let encoded =
      try JSONSerialization.jsonObject(
        with: JSONEncoder().encode(manifest)
      ) as? [String: Any]
    let management = try XCTUnwrap(encoded?["management"] as? [String: Any])
    XCTAssertNotNil(management["notifications"])
    XCTAssertNil(management["reports"])
  }

  func testRuntimeAcceptsOnlyTheExactLegacyMarketplaceContract() throws {
    let legacy = try FirstPartyPackageCatalog.legacyMarketplaceV1Manifest()
    XCTAssertEqual(legacy.version, "1.0.0")
    XCTAssertTrue(legacy.management.actions.isEmpty)
    XCTAssertNoThrow(try FirstPartyObjectRuntimeAdapter().validate(manifest: legacy))

    let encoded = try JSONEncoder().encode(legacy)
    let encodedObject = try XCTUnwrap(
      JSONSerialization.jsonObject(with: encoded) as? [String: Any]
    )
    let encodedManagement = try XCTUnwrap(
      encodedObject["management"] as? [String: Any]
    )
    XCTAssertNil(encodedManagement["notifications"])
    XCTAssertNotNil(encodedManagement["reports"])
    var payload = try XCTUnwrap(
      JSONSerialization.jsonObject(with: encoded) as? [String: Any]
    )
    payload["display_name"] = "Impostor Marketplace"
    let tampered = try JSONDecoder().decode(
      ObjectPackageManifest.self,
      from: JSONSerialization.data(withJSONObject: payload)
    )
    XCTAssertThrowsError(
      try FirstPartyObjectRuntimeAdapter().validate(manifest: tampered)
    ) { error in
      XCTAssertEqual(
        (error as? MikroKhorosError)?.issue.code,
        "object_package.adapter_mismatch"
      )
    }
  }

  func testMarketplaceUsingRequiresHostAndDoesNotMutateMerchantDirectly() throws {
    let fixture = try marketplaceFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let runtime = fixture.runtime
    let marketplace = fixture.marketplace
    let merchant = try XCTUnwrap(marketplace.container?.object(at: .origin) as? MerchantObject)
    XCTAssertTrue(merchant.prices.isEmpty)

    let manifest = try FirstPartyPackageCatalog.manifest(named: "marketplace")
    let action = try XCTUnwrap(manifest.management.actions.first { $0.id == "stock-add" })
    let context = try WorldObjectManagementContext(object: marketplace, harness: runtime.harness)
    XCTAssertThrowsError(
      try FirstPartyObjectRuntimeAdapter().runWorldAction(
        action,
        inputs: ["general-object", "2.50", "3", "8"],
        context: context,
        limits: .defaults
      )
    ) { error in
      XCTAssertEqual(
        (error as? MikroKhorosError)?.issue.code,
        "object.human_using_unavailable"
      )
    }
    XCTAssertTrue(merchant.prices.isEmpty)
  }

  func testMarketplaceUsingSendsGenericOperationWithSourceScope() throws {
    let fixture = try marketplaceFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let runtime = fixture.runtime
    let marketplace = fixture.marketplace
    let manifest = try FirstPartyPackageCatalog.manifest(named: "marketplace")
    let action = try XCTUnwrap(manifest.management.actions.first { $0.id == "stock-add" })
    let general = try GeneralObjectReference(
      id: "general-object",
      displayName: "General object",
      type: "example.object"
    )
    let worldID = runtime.harness.world.hash
    let received = RequestBox()
    let host = ObjectHumanHostService(
      listGeneralObjects: { [general] },
      forkAndInstall: { _ in
        try ObjectForkAndInstallResult(
          generalObjectID: general.id,
          forkedObjectID: "forked-object",
          installedObjectID: "installed-object",
          worldID: worldID
        )
      },
      performUsingOperation: { request in
        received.value = request
        return .object(["accepted": .bool(true)])
      }
    )
    let context = try WorldObjectManagementContext(
      object: marketplace,
      harness: runtime.harness,
      humanHost: host
    )

    let output = try FirstPartyObjectRuntimeAdapter().runWorldAction(
      action,
      inputs: ["general-object", "2.50", "3", "8"],
      context: context,
      limits: .defaults
    )
    XCTAssertEqual(output, .object(["accepted": .bool(true)]))
    XCTAssertEqual(
      received.value?.operationID, FirstPartyPackageID.marketplaceConfigureStockOperation)
    XCTAssertEqual(received.value?.worldID, worldID)
    XCTAssertEqual(
      received.value?.payload.objectValue?["source_scope"],
      .string("general")
    )
    XCTAssertEqual(
      received.value?.payload.objectValue?["source_object_id"],
      .string("general-object")
    )
    XCTAssertEqual(received.value?.payload.objectValue?["target_stock"], .number(3))
    XCTAssertEqual(received.value?.payload.objectValue?["total_cap"], .number(8))
  }

  func testRuntimeHostAtomicallyForksGeneralSourceAndCreatesWorldStock() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "mikrokhoros-marketplace-host-\(UUID().uuidString)",
      isDirectory: true
    )
    defer { try? FileManager.default.removeItem(at: root) }
    let inventory = try InventoryStore(
      url: root.appendingPathComponent("inventory.json"),
      packageDirectory: root.appendingPathComponent("packages", isDirectory: true),
      credentialStore: FileCredentialStore(
        directory: root.appendingPathComponent("credentials", isDirectory: true)
      ),
      runtimeRegistry: .installedCLI()
    )
    let paper = try XCTUnwrap(
      inventory.install(data: FirstPartyPackageCatalog.data(named: "paper")).inventoryObject
    )
    let runtime = try WorldRuntime(
      inventory: inventory,
      treasuryAuthority: testTreasuryAuthorityState,
      productRoot: root
    )
    let templates = WorldTemplateService()
    _ = try templates.apply(
      templates.preflight(
        templateID: "default-khoros",
        inventory: inventory,
        runtime: runtime
      ),
      inventory: inventory,
      runtime: runtime
    )
    let marketplace = try runtime.defaultKhorosFacility(.marketplace)
    let worldURL =
      root
      .appendingPathComponent("worlds", isDirectory: true)
      .appendingPathComponent("\(runtime.harness.world.hash).json", isDirectory: false)
    try inventory.save(garbageCollectCredentials: false)
    try WorldStore.save(runtime.document, to: worldURL)

    XCTAssertThrowsError(
      try runtime.runWorldManagementAction(
        objectID: marketplace.hash,
        actionID: "stock-add",
        inputs: [paper.id, "2.50", "3", "5"]
      )
    ) { error in
      XCTAssertEqual(
        (error as? MikroKhorosError)?.issue.code,
        "object.management_transaction_required"
      )
    }
    let directHost = try XCTUnwrap(runtime.humanUsingHostService(for: marketplace))
    XCTAssertThrowsError(
      try directHost.forkAndInstall(
        generalObjectID: paper.id,
        intoWorldID: runtime.harness.world.hash
      )
    ) { error in
      XCTAssertEqual(
        (error as? MikroKhorosError)?.issue.code,
        "object.management_transaction_required"
      )
    }

    let productLock = try ProductStateLock(root: root)

    let result = try runtime.runWorldManagementActionAtomically(
      objectID: marketplace.hash,
      actionID: "stock-add",
      inputs: [paper.id, "2.50", "3", "5"],
      whileHolding: productLock
    )

    let resultValues = try XCTUnwrap(result.objectValue)
    let ruleID = try XCTUnwrap(resultValues["rule_id"]?.stringValue)
    let rule = try XCTUnwrap(runtime.restockRules[ruleID])
    XCTAssertEqual(rule.targetStock, 3)
    XCTAssertEqual(rule.totalCap, 5)
    XCTAssertEqual(rule.totalCreated, 3)
    XCTAssertNotEqual(rule.inventoryObjectID, paper.id)
    XCTAssertEqual(
      try inventory.resolve(rule.inventoryObjectID).worldBinding?.worldID,
      runtime.harness.world.hash
    )
    XCTAssertEqual(
      try inventory.resolve(rule.inventoryObjectID).forkProvenance?.parentInventoryObjectID,
      paper.id
    )

    let status = try runtime.renderWorldManagementView(
      objectID: marketplace.hash,
      viewID: "stock"
    )
    let stock = try XCTUnwrap(status.objectValue?["stock"]?.arrayValue)
    XCTAssertEqual(stock.count, 1)
    XCTAssertEqual(stock[0].objectValue?["target_stock"], .number(3))
    XCTAssertEqual(stock[0].objectValue?["total_cap"], .number(5))
    XCTAssertEqual(status.objectValue?["saleable_count"], .number(3))

    // JSONValue's numeric representation is Double-backed. Updating the
    // existing rule (target zero avoids manufacturing a huge stock) must
    // preserve an unsafe integer cap as an exact decimal string all the way
    // through the generic ObjectSDK host boundary.
    let largeCap = "9007199254740993"
    _ = try runtime.runWorldManagementActionAtomically(
      objectID: marketplace.hash,
      actionID: "stock-update",
      inputs: [ruleID, "2.50", "0", largeCap],
      whileHolding: productLock
    )
    XCTAssertEqual(runtime.restockRules[ruleID]?.totalCap, Int(largeCap))
    var largeStatus = try runtime.renderWorldManagementView(
      objectID: marketplace.hash,
      viewID: "stock"
    )
    let largeEntry = try XCTUnwrap(
      largeStatus.objectValue?["stock"]?.arrayValue?.first {
        $0.objectValue?["rule_id"] == .string(ruleID)
      }
    )
    XCTAssertEqual(largeEntry.objectValue?["target_stock"], .number(0))
    XCTAssertEqual(largeEntry.objectValue?["total_cap"], .string(largeCap))

    let maximumCap = String(Int.max)
    _ = try runtime.runWorldManagementActionAtomically(
      objectID: marketplace.hash,
      actionID: "stock-update",
      inputs: [ruleID, "2.50", "0", maximumCap],
      whileHolding: productLock
    )
    XCTAssertEqual(runtime.restockRules[ruleID]?.totalCap, Int.max)
    largeStatus = try runtime.renderWorldManagementView(
      objectID: marketplace.hash,
      viewID: "stock"
    )
    let maximumEntry = try XCTUnwrap(
      largeStatus.objectValue?["stock"]?.arrayValue?.first {
        $0.objectValue?["rule_id"] == .string(ruleID)
      }
    )
    XCTAssertEqual(maximumEntry.objectValue?["total_cap"], .string(maximumCap))

    let reloadedInventory = try InventoryStore(
      url: root.appendingPathComponent("inventory.json"),
      packageDirectory: root.appendingPathComponent("packages", isDirectory: true),
      credentialStore: FileCredentialStore(
        directory: root.appendingPathComponent("credentials", isDirectory: true)
      ),
      runtimeRegistry: .installedCLI()
    )
    let reloadedRuntime = try WorldRuntime(
      document: WorldStore.load(from: worldURL),
      inventory: reloadedInventory,
      treasuryAuthority: testTreasuryAuthorityState,
      productRoot: root
    )
    XCTAssertEqual(reloadedRuntime.restockRules[ruleID]?.totalCap, Int.max)
    XCTAssertEqual(
      try reloadedInventory.resolve(rule.inventoryObjectID).forkProvenance?
        .parentInventoryObjectID,
      paper.id
    )
  }

  func testExactLegacyMarketplaceGetsCurrentUsingOverlayWithoutNewFacility() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "mikrokhoros-marketplace-legacy-overlay-\(UUID().uuidString)",
      isDirectory: true
    )
    defer { try? FileManager.default.removeItem(at: root) }
    let inventory = try InventoryStore(
      url: root.appendingPathComponent("inventory.json"),
      packageDirectory: root.appendingPathComponent("packages", isDirectory: true),
      credentialStore: FileCredentialStore(
        directory: root.appendingPathComponent("credentials", isDirectory: true)
      ),
      runtimeRegistry: .installedCLI()
    )
    for name in ["athena", "objective-board", "library", "warehouse"] {
      _ = try inventory.install(data: FirstPartyPackageCatalog.data(named: name))
    }
    let legacyEncoder = JSONEncoder()
    legacyEncoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let legacyMarketplaceData = try legacyEncoder.encode(
      FirstPartyPackageCatalog.legacyMarketplaceV1Manifest()
    )
    XCTAssertEqual(
      SHA256Digest.hex(legacyMarketplaceData),
      "7a0109fc0c7a207c113f0edc13693b16fd08f617e55791602c2472d5ef14c8d5"
    )
    _ = try inventory.install(data: legacyMarketplaceData)
    let paper = try XCTUnwrap(
      inventory.install(data: FirstPartyPackageCatalog.data(named: "paper")).inventoryObject
    )

    let legacy = WorldTemplateDefinition.defaultKhorosV1
    let application = WorldTemplateApplicationRecord(
      id: InventoryIdentity.make(),
      templateID: legacy.id,
      templateVersion: legacy.version,
      templateContentHash: legacy.contentHash,
      appliedAt: Date(timeIntervalSince1970: 1),
      deployments: []
    )
    var document = WorldDocument()
    document.templateApplications = [application]
    document.events = [.worldTemplateApplied(record: application)]
    let runtime = try WorldRuntime(
      document: document,
      inventory: inventory,
      treasuryAuthority: testTreasuryAuthorityState,
      productRoot: root
    )
    let templates = WorldTemplateService()
    let plan = try templates.preflight(
      templateID: "default-khoros",
      inventory: inventory,
      runtime: runtime
    )
    XCTAssertEqual(plan.definition, legacy)
    XCTAssertEqual(plan.applicationID, application.id)
    XCTAssertEqual(plan.migration?.strategy, .canonicalManagementOverlay)
    _ = try templates.apply(plan, inventory: inventory, runtime: runtime)

    let beforeIDs = Set(runtime.worldUsingObjects().map(\.hash))
    let marketplace = try runtime.defaultKhorosFacility(.marketplace)
    XCTAssertEqual(marketplace.lineage?.packageVersion, "1.0.0")
    XCTAssertEqual(marketplace.lineage?.worldTemplate?.templateVersion, "1.0.0")
    XCTAssertNoThrow(try runtime.validateWorldTemplates())

    let interface = try runtime.worldManagementInterface(for: marketplace.hash)
    let encodedInterface = interface.description
    XCTAssertTrue(encodedInterface.contains("stock-add"))
    XCTAssertTrue(encodedInterface.contains("target-stock"))
    XCTAssertTrue(encodedInterface.contains("total-cap"))

    let worldURL =
      root
      .appendingPathComponent("worlds", isDirectory: true)
      .appendingPathComponent("\(runtime.harness.world.hash).json", isDirectory: false)
    try inventory.save(garbageCollectCredentials: false)
    try WorldStore.save(runtime.document, to: worldURL)
    let productLock = try ProductStateLock(root: root)
    _ = try runtime.runWorldManagementActionAtomically(
      objectID: marketplace.hash,
      actionID: "stock-add",
      inputs: [paper.id, "1.25", "2", "4"],
      whileHolding: productLock
    )
    XCTAssertEqual(runtime.restockRules.values.first?.targetStock, 2)
    XCTAssertEqual(Set(runtime.worldUsingObjects().map(\.hash)), beforeIDs)
    XCTAssertEqual(
      runtime.document.templateApplications.first?.id,
      application.id
    )
    XCTAssertEqual(
      runtime.document.templateApplications.first?.templateVersion,
      "1.0.0"
    )
  }

  func testBackpackSourceCannotBeInstalledOrStockedThroughHumanUsingHost() throws {
    let fixture = try marketplaceFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    _ = try fixture.inventory.ensureBuiltInSources()
    let backpack = try XCTUnwrap(
      fixture.inventory.generalObjects().first {
        $0.packageID == FirstPartyPackageID.backpack
      }
    )
    let worldURL =
      fixture.root
      .appendingPathComponent("worlds", isDirectory: true)
      .appendingPathComponent(
        "\(fixture.runtime.harness.world.hash).json",
        isDirectory: false
      )
    try fixture.inventory.save(garbageCollectCredentials: false)
    try WorldStore.save(fixture.runtime.document, to: worldURL)
    let lock = try ProductStateLock(root: fixture.root)

    XCTAssertThrowsError(
      try fixture.runtime.runWorldManagementActionAtomically(
        objectID: fixture.marketplace.hash,
        actionID: "stock-add",
        inputs: [backpack.id, "1", "0", "0"],
        whileHolding: lock
      )
    ) { error in
      XCTAssertEqual(
        (error as? MikroKhorosError)?.issue.code,
        "object.fixed_agent_attachment"
      )
    }
    XCTAssertTrue(fixture.runtime.restockRules.isEmpty)
    XCTAssertTrue(
      fixture.inventory.generalObjects().contains(where: {
        $0.id == backpack.id && !$0.deleted
      })
    )
  }
}
