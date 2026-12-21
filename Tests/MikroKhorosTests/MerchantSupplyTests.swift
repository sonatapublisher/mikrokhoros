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

final class MerchantSupplyTests: XCTestCase {
  private struct Fixture {
    let root: URL
    let inventory: InventoryStore
    let source: InventoryObjectRecord
  }

  private func fixture() throws -> Fixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "mikrokhoros-merchant-supply-tests-\(UUID().uuidString)",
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
    let installation = try inventory.install(
      data: FirstPartyPackageCatalog.data(named: "paper")
    )
    let source = try XCTUnwrap(installation.inventoryObject)
    return Fixture(root: root, inventory: inventory, source: source)
  }

  private func runtime(_ fixture: Fixture) throws -> WorldRuntime {
    let runtime = try testWorldRuntime(inventory: fixture.inventory)
    let service = WorldTemplateService()
    let plan = try service.preflight(
      templateID: "default-khoros",
      inventory: fixture.inventory,
      runtime: runtime
    )
    _ = try service.apply(plan, inventory: fixture.inventory, runtime: runtime)
    return runtime
  }

  private func merchant(in runtime: WorldRuntime) throws -> MerchantObject {
    try XCTUnwrap(
      try runtime.defaultKhorosFacility(.marketplace).container?.object(at: .origin)
        as? MerchantObject
    )
  }

  private func buyer(in runtime: WorldRuntime, name: String = "buyer") throws -> Agent {
    let agent = try runtime.createAgent(name: name)
    _ = try runtime.addAgent(agent, at: DefaultKhorosLayout.marketplace)
    try runtime.deposit(try CreditAmount.parse("100"), to: agent.wallet)
    return agent
  }

  /// Legacy auto-restock fixtures still need the same immutable materialization
  /// evidence as production objects.  This keeps the test focused on the
  /// durable-world rejection instead of relying on a source-less constructor.
  private func legacyAutoRestockShop() throws -> (
    shop: MikroObject,
    merchant: MerchantObject,
    item: MikroObject
  ) {
    let packageHash = String(repeating: "a", count: 64)
    let sourceID = InventoryIdentity.make()
    func lineage() -> ObjectLineage {
      let operationID = InventoryIdentity.make()
      return ObjectLineage(
        packageID: "legacy.shop.fixture",
        packageVersion: "1.0.0",
        packageHash: packageHash,
        inventoryObjectID: sourceID,
        inventoryRevision: 1,
        deploymentID: operationID,
        materializationOperationID: operationID,
        materializationReason: .legacyMigration
      )
    }

    let shop = try MikroObject(
      typeName: "shop.object",
      name: "Legacy Shop",
      summary: "A legacy compatibility shop.",
      origin: .package,
      lineage: lineage(),
      hash: InventoryIdentity.make()
    )
    try shop.addContainerCapability()
    let item = try MikroObject(
      typeName: "apple.object",
      name: "apple",
      summary: "A legacy compatibility item.",
      durability: 3,
      origin: .package,
      lineage: lineage(),
      hash: InventoryIdentity.make()
    )
    let merchant = try MerchantObject(
      shopHash: shop.hash,
      prices: [item.hash: Decimal(string: "2.00")!],
      autoRestock: true,
      origin: .package,
      lineage: lineage(),
      hash: InventoryIdentity.make()
    )
    try merchant.lock(authority: .system, owner: merchant.hash, reason: "merchant_anchor")
    try shop.container!.place(merchant, at: .origin)
    try item.lock(MerchantObject.shopInventoryLock(for: merchant.hash))
    try shop.container!.place(item, at: Coordinate(x: 1, y: 0))
    return (shop: shop, merchant: merchant, item: item)
  }

  /// Removing a concrete item is a world mutation, not a test-only graph
  /// shortcut.  Keep the journal in sync so replay sees the same deletion
  /// before it replays later deployment events.
  private func removeAndJournal(
    _ ids: [String],
    inventoryID: String,
    from runtime: WorldRuntime
  ) throws {
    _ = try runtime.deleteCopies(
      inventoryID: inventoryID,
      scope: .objects(Set(ids))
    )
  }

  func testCreateFillsTargetWithDeterministicNearestCoordinates() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let runtime = try runtime(fixture)
    let merchant = try merchant(in: runtime)

    let rule = try runtime.createRestockRule(
      inventoryID: fixture.source.id,
      merchantQuery: merchant.hash,
      price: 2,
      at: Coordinate(x: 1, y: 0),
      autoAdapt: true,
      targetStock: 3,
      totalCap: 5
    )

    XCTAssertEqual(rule.totalCreated, 3)
    XCTAssertEqual(
      rule.createdObjectIDs.compactMap { runtime.harness.findObject($0)?.coordinate },
      [Coordinate(x: 1, y: 0), Coordinate(x: 1, y: -1), Coordinate(x: 2, y: 0)]
    )
    XCTAssertTrue(
      rule.createdObjectIDs.allSatisfy {
        runtime.harness.findObject($0)?.lockInfo
          == ObjectLock(authority: .system, owner: merchant.hash, reason: "shop_inventory")
      }
    )
    let forks = try fixture.inventory.forks(
      of: fixture.source.id,
      in: runtime.harness.world.hash
    )
    XCTAssertEqual(forks.count, 1)
    XCTAssertEqual(rule.inventoryObjectID, forks[0].id)
  }

  func testPurchaseImmediatelyFillsTheWholeDeficitAsOneBatch() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let runtime = try runtime(fixture)
    let merchant = try merchant(in: runtime)
    let rule = try runtime.createRestockRule(
      inventoryID: fixture.source.id,
      merchantQuery: merchant.hash,
      price: 2,
      targetStock: 3,
      totalCap: 6
    )
    let removedIDs = Array(rule.createdObjectIDs.prefix(2))
    try removeAndJournal(removedIDs, inventoryID: rule.inventoryObjectID, from: runtime)
    let itemID = try XCTUnwrap(rule.createdObjectIDs.last)
    let agent = try buyer(in: runtime)

    let turn = try runtime.run(
      "holding select 2\ncontainer in\nobject (buy (\(itemID)) (\(agent.wallet.hash)))",
      for: agent
    )

    XCTAssertTrue(turn.results.allSatisfy { $0.status == .success })
    let purchase = try XCTUnwrap(
      runtime.document.operations.first(where: { !$0.purchases.isEmpty })?.purchases.first
    )
    XCTAssertEqual(purchase.replacements.count, 3)
    let updated = try runtime.resolveRestockRule(rule.id)
    XCTAssertEqual(updated.totalCreated, 6)
    XCTAssertFalse(updated.exhaustionNotified)
    XCTAssertEqual(runtime.restockNotifications.count, 0)
    let shop = try runtime.harness.object(byHash: merchant.shopHash)
    XCTAssertTrue(
      purchase.replacements.allSatisfy {
        runtime.harness.findObject($0.objectID)?.parentSpace?.owner === shop
      }
    )
    let restored = try testWorldRuntime(document: runtime.document, inventory: fixture.inventory)
    XCTAssertEqual(try restored.resolveRestockRule(rule.id).totalCreated, 6)
    XCTAssertEqual(
      purchase.replacements.compactMap { restored.harness.findObject($0.objectID) }.count,
      3
    )
  }

  func testCapExhaustionDoesNotOverCreateAndNotifiesOncePerEpisode() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let runtime = try runtime(fixture)
    let merchant = try merchant(in: runtime)
    let rule = try runtime.createRestockRule(
      inventoryID: fixture.source.id,
      merchantQuery: merchant.hash,
      price: 2,
      targetStock: 2,
      totalCap: 2
    )
    let agent = try buyer(in: runtime)
    let firstID = rule.createdObjectIDs[0]
    let secondID = rule.createdObjectIDs[1]

    _ = try runtime.harness.purchase(
      itemSelector: firstID,
      walletID: agent.wallet.hash,
      from: merchant,
      for: agent
    )
    XCTAssertEqual(runtime.restockNotifications.count, 1)
    XCTAssertEqual(
      runtime.restockNotifications[0].body,
      "\(merchant.name) cannot refill to 2 saleable items because its lifetime cap of 2 has been reached."
    )
    XCTAssertEqual(try runtime.resolveRestockRule(rule.id).totalCreated, 2)
    XCTAssertTrue(try runtime.resolveRestockRule(rule.id).exhaustionNotified)

    _ = try runtime.harness.purchase(
      itemSelector: secondID,
      walletID: agent.wallet.hash,
      from: merchant,
      for: agent
    )
    XCTAssertEqual(runtime.restockNotifications.count, 1)
    XCTAssertEqual(try runtime.resolveRestockRule(rule.id).totalCreated, 2)

    // Reaching the lowered target closes the episode. Raising it again with
    // no remaining cap starts exactly one new episode.
    _ = try runtime.updateRestockRule(rule.id, targetStock: 0)
    XCTAssertFalse(try runtime.resolveRestockRule(rule.id).exhaustionNotified)
    _ = try runtime.updateRestockRule(rule.id, targetStock: 2)
    XCTAssertEqual(runtime.restockNotifications.count, 2)
  }

  func testRunCountCapsAtCurrentTargetDeficit() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let runtime = try runtime(fixture)
    let merchant = try merchant(in: runtime)
    let rule = try runtime.createRestockRule(
      inventoryID: fixture.source.id,
      merchantQuery: merchant.hash,
      price: 2,
      targetStock: 3,
      totalCap: 10
    )
    try removeAndJournal(
      [rule.createdObjectIDs[0]],
      inventoryID: rule.inventoryObjectID,
      from: runtime
    )

    // A large interactive `count` is a repair upper bound, not permission to
    // create stock above the configured target.
    let repaired = try runtime.runRestockRule(rule.id, count: 100)
    XCTAssertEqual(repaired.totalCreated, 4)
    XCTAssertEqual(repaired.targetStock, 3)
  }

  func testPersistentRuntimeRejectsLegacyAutoRestockForDirectHostPurchase() throws {
    let runtime = try testWorldRuntime()
    let buyer = try runtime.createAgent(name: "direct-buyer")
    _ = try runtime.addAgent(buyer)
    try runtime.deposit(try CreditAmount.parse("5"), to: buyer.wallet)
    let shop = try legacyAutoRestockShop()
    let item = shop.item
    try runtime.harness.place(shop.shop)

    let balanceBefore = try runtime.creditService.balance(for: buyer.wallet.hash)
    let lockBefore = item.lockInfo
    XCTAssertThrowsError(
      try runtime.harness.purchase(
        itemSelector: item.hash,
        walletID: buyer.wallet.hash,
        from: shop.merchant,
        for: buyer
      )
    ) { error in
      XCTAssertEqual(
        (error as? MikroKhorosError)?.issue.code,
        "purchase.restock_not_durable"
      )
    }
    XCTAssertEqual(try runtime.creditService.balance(for: buyer.wallet.hash), balanceBefore)
    XCTAssertEqual(item.lockInfo, lockBefore)
    XCTAssertEqual(shop.merchant.prices.keys.sorted(), [item.hash])
  }

  func testTargetReductionKeepsExcessAndCapIncreaseRefillsImmediately() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let runtime = try runtime(fixture)
    let merchant = try merchant(in: runtime)
    let rule = try runtime.createRestockRule(
      inventoryID: fixture.source.id,
      merchantQuery: merchant.hash,
      price: 2,
      targetStock: 3,
      totalCap: 6
    )
    let reduced = try runtime.updateRestockRule(rule.id, targetStock: 1)
    XCTAssertEqual(reduced.totalCreated, 3)
    XCTAssertEqual(reduced.createdObjectIDs.count, 3)
    XCTAssertEqual(merchant.prices.count, 3)
    XCTAssertEqual(
      reduced.createdObjectIDs.filter {
        runtime.harness.findObject($0)?.lockInfo?.reason == "shop_inventory"
      }.count,
      3
    )

    let capped = try runtime.createRestockRule(
      inventoryID: fixture.source.id,
      merchantQuery: merchant.hash,
      price: 3,
      targetStock: 3,
      totalCap: 3
    )
    try removeAndJournal(
      Array(capped.createdObjectIDs.prefix(2)),
      inventoryID: capped.inventoryObjectID,
      from: runtime
    )
    let increased = try runtime.updateRestockRule(capped.id, totalCap: 6)
    XCTAssertEqual(increased.totalCreated, 5)
    XCTAssertEqual(increased.targetStock, 3)
  }

  func testCapCannotBeLoweredBelowTotalCreated() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let runtime = try runtime(fixture)
    let merchant = try merchant(in: runtime)
    let rule = try runtime.createRestockRule(
      inventoryID: fixture.source.id,
      merchantQuery: merchant.hash,
      price: 2,
      targetStock: 3,
      totalCap: 5
    )

    XCTAssertThrowsError(
      try runtime.updateRestockRule(rule.id, targetStock: 1, totalCap: 2)
    ) { error in
      XCTAssertEqual(
        (error as? MikroKhorosError)?.issue.code,
        "inventory.restock_cap_below_created"
      )
    }
    XCTAssertEqual(try runtime.resolveRestockRule(rule.id), rule)
  }

  func testWorldIsolationRejectsForeignForkAndCreatesIndependentLocalFork() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let first = try runtime(fixture)
    let second = try runtime(fixture)
    let firstMerchant = try merchant(in: first)
    let secondMerchant = try merchant(in: second)
    let firstRule = try first.createRestockRule(
      inventoryID: fixture.source.id,
      merchantQuery: firstMerchant.hash,
      price: 2
    )
    XCTAssertThrowsError(
      try second.createRestockRule(
        inventoryID: firstRule.inventoryObjectID,
        merchantQuery: secondMerchant.hash,
        price: 2
      )
    ) { error in
      XCTAssertEqual(
        (error as? MikroKhorosError)?.issue.code,
        "inventory.world_binding_mismatch"
      )
    }
    let secondRule = try second.createRestockRule(
      inventoryID: fixture.source.id,
      merchantQuery: secondMerchant.hash,
      price: 2
    )
    XCTAssertNotEqual(firstRule.inventoryObjectID, secondRule.inventoryObjectID)
    XCTAssertNotEqual(firstRule.merchantID, secondRule.merchantID)
    XCTAssertEqual(
      try fixture.inventory.resolve(firstRule.inventoryObjectID).worldBinding?.worldID,
      first.harness.world.hash
    )
    XCTAssertEqual(
      try fixture.inventory.resolve(secondRule.inventoryObjectID).worldBinding?.worldID,
      second.harness.world.hash
    )
  }

  func testFailedInitialFillRollsBackAutoFork() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let runtime = try runtime(fixture)
    let merchant = try merchant(in: runtime)

    XCTAssertThrowsError(
      try runtime.createRestockRule(
        inventoryID: fixture.source.id,
        merchantQuery: merchant.hash,
        price: 2,
        targetStock: 10_001,
        totalCap: 10_001
      )
    )
    XCTAssertTrue(
      try fixture.inventory.forks(
        of: fixture.source.id,
        in: runtime.harness.world.hash
      ).isEmpty
    )
  }

  func testTamperedExhaustionNotificationCannotReplay() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let runtime = try runtime(fixture)
    let merchant = try merchant(in: runtime)
    let rule = try runtime.createRestockRule(
      inventoryID: fixture.source.id,
      merchantQuery: merchant.hash,
      price: 2,
      targetStock: 1,
      totalCap: 1
    )
    let agent = try buyer(in: runtime)
    let turn = try runtime.run(
      "holding select 2\ncontainer in\nobject (buy (\(rule.createdObjectIDs[0])) (\(agent.wallet.hash)))",
      for: agent
    )
    XCTAssertTrue(turn.results.allSatisfy { $0.status == .success })
    XCTAssertEqual(runtime.restockNotifications.count, 1)
    var tampered = runtime.document
    tampered.events = tampered.events.map { event in
      guard case .restockNotificationDelivered(let notification) = event else {
        return event
      }
      return .restockNotificationDelivered(
        notification: RestockNotification(
          id: notification.id,
          timestamp: notification.timestamp,
          worldID: notification.worldID,
          restockRuleID: notification.restockRuleID,
          inventoryObjectID: notification.inventoryObjectID,
          merchantID: notification.merchantID,
          targetStock: notification.targetStock,
          totalCap: notification.totalCap,
          totalCreated: notification.totalCreated,
          saleableStock: notification.targetStock,
          title: notification.title,
          body: notification.body,
          payload: notification.payload
        )
      )
    }
    XCTAssertThrowsError(try testWorldRuntime(document: tampered, inventory: fixture.inventory))

    var bodyTampered = runtime.document
    bodyTampered.events = bodyTampered.events.map { event in
      guard case .restockNotificationDelivered(let notification) = event else {
        return event
      }
      return .restockNotificationDelivered(
        notification: RestockNotification(
          id: notification.id,
          timestamp: notification.timestamp,
          worldID: notification.worldID,
          restockRuleID: notification.restockRuleID,
          inventoryObjectID: notification.inventoryObjectID,
          merchantID: notification.merchantID,
          targetStock: notification.targetStock,
          totalCap: notification.totalCap,
          totalCreated: notification.totalCreated,
          saleableStock: notification.saleableStock,
          title: notification.title,
          body: "forged notification body",
          payload: notification.payload
        )
      )
    }
    XCTAssertThrowsError(try testWorldRuntime(document: bodyTampered, inventory: fixture.inventory))

    var payloadTampered = runtime.document
    payloadTampered.events = payloadTampered.events.map { event in
      guard case .restockNotificationDelivered(let notification) = event else {
        return event
      }
      return .restockNotificationDelivered(
        notification: RestockNotification(
          id: notification.id,
          timestamp: notification.timestamp,
          worldID: notification.worldID,
          restockRuleID: notification.restockRuleID,
          inventoryObjectID: notification.inventoryObjectID,
          merchantID: notification.merchantID,
          targetStock: notification.targetStock,
          totalCap: notification.totalCap,
          totalCreated: notification.totalCreated,
          saleableStock: notification.saleableStock,
          title: notification.title,
          body: notification.body,
          payload: .object(["kind": .string("forged")])
        )
      )
    }
    XCTAssertThrowsError(
      try testWorldRuntime(document: payloadTampered, inventory: fixture.inventory)
    )
  }

  func testRestockRuleRoundTripsTargetCapAndExhaustionState() throws {
    let rule = RestockRule(
      inventoryObjectID: "inventory-source",
      merchantID: "merchant",
      price: Decimal(string: "2.50")!,
      createdObjects: [
        RestockStockRecord(objectID: "stock-1", price: Decimal(string: "2.50")!),
        RestockStockRecord(objectID: "stock-2", price: Decimal(string: "2.50")!),
      ],
      targetStock: 4,
      totalCap: 8,
      exhaustionNotified: true
    )

    let data = try JSONEncoder().encode(rule)
    let restored = try JSONDecoder().decode(RestockRule.self, from: data)
    XCTAssertEqual(restored, rule)
    XCTAssertEqual(restored.totalCreated, 2)
  }

  func testLegacyRestockRulePayloadDefaultsToOneAndUnlimited() throws {
    let rule = RestockRule(
      inventoryObjectID: "inventory-source",
      merchantID: "merchant",
      price: 2
    )
    let encoded = try JSONEncoder().encode(rule)
    var payload = try XCTUnwrap(
      JSONSerialization.jsonObject(with: encoded) as? [String: Any]
    )
    payload.removeValue(forKey: "targetStock")
    payload.removeValue(forKey: "totalCap")
    payload.removeValue(forKey: "exhaustionNotified")
    let legacyData = try JSONSerialization.data(withJSONObject: payload)

    let restored = try JSONDecoder().decode(RestockRule.self, from: legacyData)
    XCTAssertEqual(restored.targetStock, 1)
    XCTAssertEqual(restored.totalCap, Int.max)
    XCTAssertFalse(restored.exhaustionNotified)
  }

  func testPurchaseMutationPersistsEveryBatchReplacement() throws {
    let replacements = [
      WorldPurchaseRestockMutation(
        objectID: "stock-1",
        restockRuleID: "rule",
        inventoryObjectID: "inventory-source",
        inventoryRevision: 2,
        deploymentID: "deployment-1",
        coordinate: Coordinate(x: 0, y: -1),
        price: try CreditBalance(minorUnits: 250)
      ),
      WorldPurchaseRestockMutation(
        objectID: "stock-2",
        restockRuleID: "rule",
        inventoryObjectID: "inventory-source",
        inventoryRevision: 2,
        deploymentID: "deployment-2",
        coordinate: Coordinate(x: 1, y: 0),
        price: try CreditBalance(minorUnits: 250)
      ),
    ]
    let mutation = WorldPurchaseMutation(
      recordID: "record",
      payerWalletID: "wallet",
      buyerAgentID: "buyer",
      merchantID: "merchant",
      itemID: "item",
      nominalAmount: try CreditBalance(minorUnits: 100),
      appliedAmount: try CreditBalance(minorUnits: 100),
      replacements: replacements,
      receiptID: "receipt",
      unreadEventID: "unread"
    )

    let restored = try JSONDecoder().decode(
      WorldPurchaseMutation.self,
      from: JSONEncoder().encode(mutation)
    )
    XCTAssertEqual(restored.replacements, replacements)
    XCTAssertEqual(restored.replacement?.objectID, "stock-1")
  }

  func testPurchaseMutationRejectsMixedLegacyAndBatchShapes() throws {
    let replacement = WorldPurchaseRestockMutation(
      objectID: "stock-1",
      restockRuleID: "rule",
      inventoryObjectID: "inventory-source",
      inventoryRevision: 1,
      deploymentID: "deployment-1",
      coordinate: .origin,
      price: try CreditBalance(minorUnits: 1)
    )
    let mutation = WorldPurchaseMutation(
      recordID: "record",
      payerWalletID: "wallet",
      buyerAgentID: "buyer",
      merchantID: "merchant",
      itemID: "item",
      nominalAmount: try CreditBalance(minorUnits: 1),
      appliedAmount: try CreditBalance(minorUnits: 1),
      replacements: [replacement],
      receiptID: "receipt",
      unreadEventID: "unread"
    )
    var payload = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(mutation)) as? [String: Any]
    )
    payload["replacement"] = try JSONSerialization.jsonObject(
      with: JSONEncoder().encode(replacement)
    )
    let mixed = try JSONSerialization.data(withJSONObject: payload)
    XCTAssertThrowsError(
      try JSONDecoder().decode(WorldPurchaseMutation.self, from: mixed)
    )
  }
}

extension MerchantSupplyTests {
  private struct BuyClient: AICompleting {
    let actions: String

    func complete(_ invocation: AICompletionInvocation) async throws -> AICompletionResult {
      AICompletionResult(assistantText: actions)
    }
  }

  func testTurnPurchaseReopensWithEverySupportedArgumentSpelling() throws {
    for style in ["quoted", "flat", "nested"] {
      let fixture = try fixture()
      defer { try? FileManager.default.removeItem(at: fixture.root) }
      let runtime = try runtime(fixture)
      let agent = try buyer(in: runtime)
      let rule = try runtime.createRestockRule(
        inventoryID: fixture.source.id, merchantQuery: merchant(in: runtime).hash,
        price: 2, totalCap: 2
      )
      let item = try XCTUnwrap(rule.createdObjectIDs.first)
      let wallet = agent.wallet.hash
      let command: String
      switch style {
      case "quoted": command = "object (buy (\"\(item)\") (\"\(wallet)\"))"
      case "flat": command = "OBJECT BuY \(item) \(wallet)"
      default: command = "object (buy ((\(item.prefix(16)))) (\(wallet)))"
      }
      let turn = try runtime.run("holding select 2\ncontainer in\n\(command)", for: agent)
      XCTAssertEqual(turn.status, .success, style)
      let restored = try testWorldRuntime(document: runtime.document, inventory: fixture.inventory)
      XCTAssertEqual(try restored.creditService.balance(for: wallet).minorUnits, 9800)
      XCTAssertEqual(restored.harness.findObject(item)?.lockInfo?.allowedAgentIDs, [agent.hash])
      XCTAssertEqual(try restored.resolveRestockRule(rule.id).totalCreated, 2)
    }
  }

  func testTurnPurchaseAndPickupReplayAtTheOriginalActionForPlayerAndModel() async throws {
    for model in [false, true] {
      let fixture = try fixture()
      defer { try? FileManager.default.removeItem(at: fixture.root) }
      let runtime = try runtime(fixture)
      let agent = try buyer(in: runtime)
      let rule = try runtime.createRestockRule(
        inventoryID: fixture.source.id, merchantQuery: merchant(in: runtime).hash,
        price: 2, at: Coordinate(x: 1, y: 0), totalCap: 2
      )
      let item = try XCTUnwrap(rule.createdObjectIDs.first)
      let wallet = agent.wallet.hash
      let actions = """
        holding select 2
        container in
        object (buy ("\(item)") ("\(wallet)"))
        move east
        pickup
        container out
        """
      let turn: AgentTurn
      if model {
        let profile = try AIProfile(
          name: "Local", adapterID: "codex", transport: .localCLI, model: "test"
        )
        try runtime.attachProfile(profile, to: agent)
        _ = try runtime.sendMessage(to: agent, body: "Buy the paper", sender: "human")
        let response = try await runtime.handlePendingRequest(
          for: agent, using: BuyClient(actions: actions)
        )
        turn = try XCTUnwrap(response)
      } else {
        turn = try runtime.run(actions, for: agent)
      }
      XCTAssertEqual(turn.results.count, 6)
      XCTAssertEqual(turn.status, .success)
      XCTAssertEqual(agent.primaryHeldObject?.hash, item)
      var document = runtime.document
      for _ in 1...2 {
        let restored = try testWorldRuntime(document: document, inventory: fixture.inventory)
        let buyer = try restored.harness.resolveAgent(agent.hash)
        XCTAssertEqual(buyer.primaryHeldObject?.hash, item)
        XCTAssertNil(buyer.primaryHeldObject?.lockInfo)
        XCTAssertEqual(try restored.creditService.balance(for: wallet).minorUnits, 9800)
        XCTAssertEqual(try restored.resolveRestockRule(rule.id).totalCreated, 2)
        let sales = restored.document.operations.filter { !$0.purchases.isEmpty }
        XCTAssertEqual(sales.count, 1)
        XCTAssertEqual(sales.first?.actionIndex, 2)
        XCTAssertEqual(sales.first?.receipts.count, 1)
        XCTAssertEqual(sales.first?.unread.count, 1)
        document = restored.document
      }
    }
  }

  func testTurnEmptySelectorDoesNotBuyTheOnlyItem() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let runtime = try runtime(fixture)
    let agent = try buyer(in: runtime)
    let rule = try runtime.createRestockRule(
      inventoryID: fixture.source.id, merchantQuery: merchant(in: runtime).hash, price: 2
    )
    let turn = try runtime.run(
      "holding select 2\ncontainer in\nobject (buy (\"\") (\(agent.wallet.hash)))", for: agent
    )
    XCTAssertEqual(turn.results.last?.status, .error)
    XCTAssertEqual(try runtime.creditService.balance(for: agent.wallet.hash).minorUnits, 10000)
    XCTAssertEqual(try runtime.resolveRestockRule(rule.id).totalCreated, 1)
    _ = try testWorldRuntime(document: runtime.document, inventory: fixture.inventory)
  }
}

extension MerchantSupplyTests {
  func testTurnReplayStillRequiresTheSignedItemAndWalletAfterSameTurnPickup() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let runtime = try runtime(fixture)
    let agent = try buyer(in: runtime)
    let other = try runtime.createAgent(name: "other")
    let rule = try runtime.createRestockRule(
      inventoryID: fixture.source.id, merchantQuery: merchant(in: runtime).hash,
      price: 2, at: Coordinate(x: 1, y: 0), targetStock: 2, totalCap: 3
    )
    let item = rule.createdObjectIDs[0]
    let wallet = agent.wallet.hash
    let turn = try runtime.run(
      """
      holding select 2
      container in
      object (buy ("\(item)") ("\(wallet)"))
      move east
      pickup
      """, for: agent
    )
    XCTAssertEqual(turn.status, .success)
    let sale = try XCTUnwrap(runtime.document.operations.first { !$0.purchases.isEmpty })
    for command in [
      "object (buy (\"\(item)\") (\"\(other.wallet.hash)\"))",
      "object (buy (\"\(rule.createdObjectIDs[1])\") (\"\(wallet)\"))",
      "object (buy (\"\") (\"\(wallet)\"))",
      "object (buy (\"\(item)\") (\"\(wallet)\") (extra))",
      "object (buy (\"\(item)\") (\"\(wallet)\")) extra",
      "object (catalog)",
    ] {
      var document = runtime.document
      document.events = document.events.map { event in
        guard
          case .actions(
            let id, let who, var actions, let indexes, let drained, let ids, let dates) = event,
          id == sale.operationID, let offset = indexes.firstIndex(of: sale.actionIndex)
        else { return event }
        actions[offset] = command
        return .actions(
          operationID: id, agentID: who, commands: actions, actionIndexes: indexes,
          drainedBroadcasts: drained, generatedIDs: ids, generatedDates: dates
        )
      }
      XCTAssertThrowsError(try testWorldRuntime(document: document, inventory: fixture.inventory)) {
        XCTAssertTrue(String(describing: $0).contains("canonical buy command"))
      }
    }
  }
}

extension MerchantSupplyTests {
  func testTurnAtStockCapReplaysTheNoticeAtTheSaleThatTriggeredIt() throws {
    for count in [1, 2] {
      let fixture = try fixture()
      defer { try? FileManager.default.removeItem(at: fixture.root) }
      let runtime = try runtime(fixture)
      let agent = try buyer(in: runtime)
      let rule = try runtime.createRestockRule(
        inventoryID: fixture.source.id, merchantQuery: merchant(in: runtime).hash,
        price: 2, at: Coordinate(x: 1, y: 0), targetStock: count, totalCap: count
      )
      let purchases = rule.createdObjectIDs.map { "object (buy (\($0)) (\(agent.wallet.hash)))" }
      let actions = ["holding select 2", "container in"] + purchases + ["move east", "pickup"]
      let turn = try runtime.run(actions.joined(separator: "\n"), for: agent)
      XCTAssertEqual(turn.status, .success)
      let restored = try testWorldRuntime(document: runtime.document, inventory: fixture.inventory)
      XCTAssertEqual(restored.restockNotifications.count, 1)
      XCTAssertEqual(restored.restockNotifications.first?.saleableStock, count - 1)
      XCTAssertTrue(try restored.resolveRestockRule(rule.id).exhaustionNotified)
      XCTAssertEqual(
        try restored.harness.resolveAgent(agent.hash).primaryHeldObject?.hash,
        rule.createdObjectIDs.first)
      XCTAssertEqual(
        try restored.creditService.balance(for: agent.wallet.hash).minorUnits,
        10000 - Int64(count * 200))

      var missing = runtime.document
      missing.events.removeAll {
        if case .restockNotificationDelivered = $0 { true } else { false }
      }
      XCTAssertThrowsError(try testWorldRuntime(document: missing, inventory: fixture.inventory))
      var early = runtime.document
      let update = try XCTUnwrap(
        early.events.lastIndex {
          if case .restockRuleUpdated = $0 { true } else { false }
        })
      early.events = Array(early.events.prefix(update + 1))
      early.operations = early.events.compactMap {
        guard case .operationEnvelope(let value) = $0 else { return nil }
        return value
      }
      XCTAssertThrowsError(try testWorldRuntime(document: early, inventory: fixture.inventory))
    }
  }
}
