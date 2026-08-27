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

/// Opaque, call-scoped capability issued only by WorldRuntime's atomic
/// management boundary.  Human Using providers must not be able to mutate an
/// Inventory or a world when they are invoked through an ordinary public
/// read/action context, because that would permit a partially persisted
/// cross-document mutation.
///
/// The initializer is private on purpose.  Code outside this module can use
/// the public host service, but cannot manufacture the authorization required
/// by its mutating closures.
final class WorldManagementMutationAuthorization: @unchecked Sendable {
  private init() {}

  static func issue() -> WorldManagementMutationAuthorization {
    WorldManagementMutationAuthorization()
  }
}

/// One stable error for every public path that attempts to mutate a world
/// management surface without the product lock and recoverable transaction.
/// Keeping this helper inside the core module also prevents CLI/Web adapters
/// from inventing weaker, caller-specific mutation rules.
func worldManagementTransactionRequiredError() -> MikroKhorosError {
  MikroKhorosError.runtime(
    "object.management_transaction_required",
    "world Using mutations must run through the host's atomic product transaction",
    suggestions: [
      "invoke the action through WorldRuntime.runWorldManagementActionAtomically"
    ]
  )
}

/// A call-scoped, host-owned bridge between an ObjectSDK Human Using action
/// and the selected world. The box is Sendable only so it can be captured by
/// the SDK's synchronous `@Sendable` closures; it is never shared beyond the
/// management invocation which created it.
private final class WorldHumanUsingAuthority: @unchecked Sendable {
  private let runtime: WorldRuntime
  private let callerObjectID: String
  private let mutationAuthorization: WorldManagementMutationAuthorization?

  init(
    runtime: WorldRuntime,
    callerObjectID: String,
    mutationAuthorization: WorldManagementMutationAuthorization? = nil
  ) {
    self.runtime = runtime
    self.callerObjectID = callerObjectID
    self.mutationAuthorization = mutationAuthorization
  }

  func listGeneralObjects() throws -> [GeneralObjectReference] {
    let inventory = try requireInventory()
    return try inventory.generalObjects().map { source in
      let package = try inventory.package(contentHash: source.packageHash)
      return try GeneralObjectReference(
        id: source.id,
        displayName: source.name,
        type: package.manifest.object.type,
        summary: package.manifest.object.summary,
        revision: source.revision
      )
    }
  }

  func forkAndInstall(
    _ request: ObjectForkAndInstallRequest
  ) throws -> ObjectForkAndInstallResult {
    try requireMutationAuthorization()
    try validateWorld(request.worldID)
    _ = try marketplaceRootAndMerchant()
    let inventory = try requireInventory()
    let source = try inventory.resolve(request.generalObjectID)
    guard source.scope.isGeneral, !source.isFork else {
      throw MikroKhorosError.runtime(
        "object.fork_install_source_invalid",
        "only an object in Inventory General can be installed into this world"
      )
    }
    let worldID = runtime.harness.world.hash
    // Installing the same General source is retryable. Reuse the one active
    // fork already bound to this world instead of silently creating another
    // world-local source and a second concrete installation. Multiple active
    // forks are only valid when the user explicitly created them elsewhere;
    // this ordinary install path refuses to guess which one is authoritative.
    let forks = try inventory.forks(of: source.id, in: worldID, includeDeleted: true)
    let activeForks = forks.filter { !$0.deleted }
    guard activeForks.count <= 1 else {
      throw MikroKhorosError.runtime(
        "object.fork_install_duplicate",
        "this General object has multiple active forks in the selected world",
        suggestions: ["select the intended world fork explicitly"]
      )
    }
    if let existingFork = activeForks.first {
      let installations = runtime.worldUsingObjects(inventoryID: existingFork.id)
      guard installations.count <= 1 else {
        throw MikroKhorosError.runtime(
          "object.fork_install_duplicate",
          "the selected world already contains duplicate installations of this object",
          suggestions: ["remove the duplicate world installation before retrying"]
        )
      }
      if let installed = installations.first {
        return try ObjectForkAndInstallResult(
          generalObjectID: source.id,
          forkedObjectID: existingFork.id,
          installedObjectID: installed.hash,
          worldID: worldID
        )
      }
      do {
        let deployment = try runtime.deployInventoryObject(
          existingFork.id,
          to: "world",
          at: .origin,
          autoAdapt: true
        )
        return try ObjectForkAndInstallResult(
          generalObjectID: source.id,
          forkedObjectID: existingFork.id,
          installedObjectID: deployment.snapshot.objectID,
          worldID: worldID
        )
      } catch {
        // The existing fork belongs to the user's world state. Never tombstone
        // it as rollback for a retry of an already-persisted install.
        throw error
      }
    }
    if let deletedFork = forks.first(where: { $0.deleted }),
      !runtime.worldUsingObjects(inventoryID: deletedFork.id).isEmpty
    {
      throw MikroKhorosError.runtime(
        "object.fork_install_stale_duplicate",
        "a deleted fork still has a concrete installation in this world",
        suggestions: ["clean up the stale world installation before retrying"]
      )
    }

    // The host operation is a composite Inventory + World mutation. Keep the
    // new fork in memory until the caller's product transaction commits both
    // documents; persisting it here would leave an orphan fork if deployment
    // or the subsequent world save fails.
    let fork = try inventory.fork(
      id: source.id,
      worldID: worldID,
      persist: false
    )
    do {
      let deployment = try runtime.deployInventoryObject(
        fork.id,
        to: "world",
        at: .origin,
        autoAdapt: true
      )
      return try ObjectForkAndInstallResult(
        generalObjectID: source.id,
        forkedObjectID: fork.id,
        installedObjectID: deployment.snapshot.objectID,
        worldID: worldID
      )
    } catch {
      do {
        _ = try inventory.discardUncommittedFork(
          id: fork.id,
          worldID: worldID,
          persist: false
        )
      } catch {
        throw MikroKhorosError.persistence(
          "the failed General-object installation could not roll back its Inventory fork"
        )
      }
      throw error
    }
  }

  func perform(_ request: ObjectHumanUsingOperationRequest) throws -> JSONValue {
    try validateWorld(request.worldID)
    switch request.operationID {
    case FirstPartyPackageID.marketplaceConfigureStockOperation:
      return try configureMarketplaceStock(request.payload)
    case FirstPartyPackageID.marketplaceStockStatusOperation:
      return try marketplaceStockStatus(request.payload)
    default:
      throw MikroKhorosError.runtime(
        "object.human_using_operation_denied",
        "the selected object is not authorized for this world Using operation"
      )
    }
  }

  /// Resolves the dynamic options declared by the selected object's typed
  /// management contract. The client never dispatches on Marketplace names;
  /// it asks this host boundary for options using the package-declared action
  /// and field ids. This keeps object-specific lookup and authorization here,
  /// beside the existing Using operation authority.
  func resolveManagementOptions(
    _ request: ObjectManagementOptionRequest
  ) throws -> [ObjectManagementOption] {
    try validateWorld(request.worldID)
    guard request.objectID == callerObjectID else {
      throw MikroKhorosError.runtime(
        "object.management_options_object_mismatch",
        "dynamic options were requested for a different world object"
      )
    }
    _ = try marketplaceRootAndMerchant()
    let options: [ObjectManagementOption]
    switch (request.actionID, request.fieldID) {
    case ("stock-add", "source-object"):
      options = try sourceOptions()
    case ("stock-update", "stock-id"):
      options = try stockOptions()
    default:
      // An unrecognized dynamic field is not an authority to enumerate
      // anything. Returning an empty set leaves the typed field editable and
      // lets the runtime perform the final package-defined validation.
      return []
    }
    let query = request.query.trimmingCharacters(in: .whitespacesAndNewlines)
    let filtered = options.filter { option in
      query.isEmpty
        || option.value.localizedCaseInsensitiveContains(query)
        || option.label?.localizedCaseInsensitiveContains(query) == true
        || option.summary?.localizedCaseInsensitiveContains(query) == true
    }
    return Array(filtered.prefix(64))
  }

  private func sourceOptions() throws -> [ObjectManagementOption] {
    let inventory = try requireInventory()
    let worldID = runtime.harness.world.hash
    var options: [ObjectManagementOption] = []

    for source in inventory.generalObjects() {
      let package = try inventory.package(contentHash: source.packageHash)
      options.append(
        try ObjectManagementOption(
          value: source.id,
          label: source.name,
          summary: "General · revision \(source.revision) · \(package.manifest.object.type)"
        )
      )
    }

    let forks = try inventory.worldObjects(worldID: worldID).filter { $0.isFork }
    for fork in forks {
      let package = try inventory.package(contentHash: fork.packageHash)
      options.append(
        try ObjectManagementOption(
          value: fork.id,
          label: fork.name,
          summary: "World fork · revision \(fork.revision) · \(package.manifest.object.type)"
        )
      )
    }
    return options.sorted { $0.value < $1.value }
  }

  private func stockOptions() throws -> [ObjectManagementOption] {
    let (_, merchant) = try marketplaceRootAndMerchant()
    let inventory = try requireInventory()
    return try runtime.restockRules.values
      .filter { $0.merchantID == merchant.hash }
      .sorted { $0.id < $1.id }
      .map { rule in
        let sourceName =
          (try? inventory.resolve(rule.inventoryObjectID).name) ?? rule.inventoryObjectID
        let price = NSDecimalNumber(decimal: rule.price).stringValue
        return try ObjectManagementOption(
          value: rule.id,
          label: sourceName,
          summary: "\(sourceName) · target \(rule.targetStock) · cap \(rule.totalCap)",
          resolvedValues: [
            "price": .string(price),
            "target-stock": exactIntegerJSON(rule.targetStock),
            "total-cap": exactIntegerJSON(rule.totalCap),
          ]
        )
      }
  }

  private func configureMarketplaceStock(_ payload: JSONValue) throws -> JSONValue {
    try requireMutationAuthorization()
    let values = try payloadObject(payload)
    let action = try requiredString("action", in: values)
    let (_, merchant) = try validateMarketplacePayload(values)
    switch action {
    case "stock-add":
      try requireKeys(
        values,
        exactly: [
          "action", "marketplace_object_id", "merchant_id", "source_object_id",
          "source_scope", "price", "target_stock", "total_cap",
        ]
      )
      let sourceID = try requiredString("source_object_id", in: values)
      let claimedScope = try requiredString("source_scope", in: values)
      let price = try requiredPrice(in: values)
      let target = try requiredInteger("target_stock", in: values)
      let cap = try requiredInteger("total_cap", in: values)
      try validateSource(sourceID, claimedScope: claimedScope)
      let rule = try runtime.createRestockRule(
        inventoryID: sourceID,
        merchantQuery: merchant.hash,
        price: price,
        at: .origin,
        autoAdapt: true,
        targetStock: target,
        totalCap: cap,
        persistInventorySource: false
      )
      return try stockRuleJSON(rule, merchant: merchant)

    case "stock-update":
      try requireKeys(
        values,
        exactly: [
          "action", "marketplace_object_id", "merchant_id", "stock_id", "price",
          "target_stock", "total_cap",
        ]
      )
      let rule = try exactRule(
        try requiredString("stock_id", in: values),
        merchant: merchant
      )
      let updated = try runtime.updateRestockRule(
        rule.id,
        price: try requiredPrice(in: values),
        targetStock: try requiredInteger("target_stock", in: values),
        totalCap: try requiredInteger("total_cap", in: values)
      )
      return try stockRuleJSON(updated, merchant: merchant)

    case "stock-remove":
      try requireKeys(
        values,
        exactly: ["action", "marketplace_object_id", "merchant_id", "stock_id"]
      )
      let rule = try exactRule(
        try requiredString("stock_id", in: values),
        merchant: merchant
      )
      try runtime.deleteRestockRule(rule.id)
      return .object(["removed": .bool(true)])

    default:
      throw MikroKhorosError.runtime(
        "object.human_using_operation_denied",
        "Marketplace does not authorize the requested stock operation"
      )
    }
  }

  private func marketplaceStockStatus(_ payload: JSONValue) throws -> JSONValue {
    let values = try payloadObject(payload)
    try requireKeys(
      values,
      exactly: ["marketplace_object_id", "merchant_id"]
    )
    let (shop, merchant) = try validateMarketplacePayload(values)
    let rules = runtime.restockRules.values
      .filter { $0.merchantID == merchant.hash }
      .sorted { $0.id < $1.id }
    let entries = try rules.map { try stockRuleJSON($0, merchant: merchant) }
    let saleable = rules.reduce(0) { partial, rule in
      partial + saleableCount(rule, merchant: merchant, shop: shop)
    }
    return .object([
      "merchant_id": .string(merchant.hash),
      "shop_id": .string(shop.hash),
      "saleable_count": .number(Double(saleable)),
      "stock": .array(entries),
    ])
  }

  private func stockRuleJSON(
    _ rule: RestockRule,
    merchant: MerchantObject
  ) throws -> JSONValue {
    let shop = try marketplaceRootAndMerchant().shop
    let inventory = try requireInventory()
    let source = try inventory.resolve(rule.inventoryObjectID, includeDeleted: true)
    let saleable = saleableCount(rule, merchant: merchant, shop: shop)
    let exhausted = saleable < rule.targetStock && rule.totalCreated >= rule.totalCap
    let stockIDs = Set(rule.createdObjectIDs)
    let concrete =
      shop.container?.items.compactMap { item -> JSONValue? in
        guard stockIDs.contains(item.object.hash),
          item.object.parentSpace === shop.container,
          item.object.lineage?.restockRuleID == rule.id,
          item.object.lineage?.inventoryObjectID == rule.inventoryObjectID
        else { return nil }
        let state: String
        if MerchantObject.isSaleableItem(item.object, in: shop, merchantID: merchant.hash) {
          state = "available"
        } else if MerchantObject.isReservedItem(item.object, in: shop, merchantID: merchant.hash) {
          state = "reserved"
        } else {
          state = "unavailable"
        }
        return .object([
          "object_id": .string(item.object.hash),
          "name": .string(item.object.name),
          "coordinate": .string(item.coordinate.description),
          "state": .string(state),
        ])
      }.sorted {
        ($0.objectValue?["object_id"]?.stringValue ?? "")
          < ($1.objectValue?["object_id"]?.stringValue ?? "")
      } ?? []
    return .object([
      "rule_id": .string(rule.id),
      "source_object_id": .string(rule.inventoryObjectID),
      "source_name": .string(source.name),
      "price": .number(NSDecimalNumber(decimal: rule.price).doubleValue),
      "target_stock": exactIntegerJSON(rule.targetStock),
      "total_cap": exactIntegerJSON(rule.totalCap),
      "total_created": exactIntegerJSON(rule.totalCreated),
      "saleable_count": exactIntegerJSON(saleable),
      "exhausted": .bool(exhausted),
      "notification_sent": .bool(rule.exhaustionNotified),
      "objects": .array(concrete),
    ])
  }

  private func validateSource(_ id: String, claimedScope: String) throws {
    let source = try requireInventory().resolve(id)
    switch claimedScope {
    case "general":
      guard source.scope.isGeneral, !source.isFork else {
        throw MikroKhorosError.runtime(
          "object.human_using_source_scope_invalid",
          "the selected stock source is not in Inventory General"
        )
      }
    case "world_bound_fork":
      guard source.isFork,
        source.worldBinding?.worldID == runtime.harness.world.hash
      else {
        throw MikroKhorosError.runtime(
          "object.human_using_source_scope_invalid",
          "the selected stock source is not a fork bound to this world"
        )
      }
    default:
      throw MikroKhorosError.runtime(
        "object.human_using_source_scope_invalid",
        "the stock source scope is invalid"
      )
    }
  }

  private func exactRule(_ id: String, merchant: MerchantObject) throws -> RestockRule {
    guard InventoryIdentity.isValid(id),
      let rule = runtime.restockRules[id],
      rule.merchantID == merchant.hash
    else {
      throw MikroKhorosError.runtime(
        "inventory.restock_rule_not_found",
        "the exact world-local stock entry does not exist for this Merchant"
      )
    }
    return rule
  }

  private func validateMarketplacePayload(
    _ values: [String: JSONValue]
  ) throws -> (shop: MikroObject, merchant: MerchantObject) {
    let marketplaceID = try requiredString("marketplace_object_id", in: values)
    let merchantID = try requiredString("merchant_id", in: values)
    guard marketplaceID == callerObjectID else {
      throw MikroKhorosError.runtime(
        "object.human_using_object_mismatch",
        "the Using operation targets a different world object"
      )
    }
    let resolved = try marketplaceRootAndMerchant()
    guard resolved.merchant.hash == merchantID else {
      throw MikroKhorosError.runtime(
        "object.human_using_object_mismatch",
        "the Using operation targets a different Merchant"
      )
    }
    return resolved
  }

  private func marketplaceRootAndMerchant() throws
    -> (shop: MikroObject, merchant: MerchantObject)
  {
    let shop = try runtime.exactWorldUsingObject(callerObjectID)
    let canonical = try runtime.defaultKhorosFacility(.marketplace)
    guard shop === canonical,
      shop.typeName == "shop.object",
      shop.origin == .package,
      shop.lineage?.packageID == FirstPartyPackageID.marketplace,
      shop.parentSpace === runtime.harness.world.container,
      let space = shop.container,
      let merchant = space.object(at: .origin) as? MerchantObject,
      merchant.origin == .package,
      merchant.parentSpace === space,
      merchant.shopHash == shop.hash,
      merchant.lineage == shop.lineage,
      shop.lockInfo
        == ObjectLock(authority: .system, owner: shop.hash, reason: "template_anchor"),
      merchant.lockInfo
        == ObjectLock(authority: .system, owner: merchant.hash, reason: "merchant_anchor")
    else {
      throw MikroKhorosError.runtime(
        "inventory.restock_merchant_invalid",
        "Marketplace Using requires the exact Merchant anchored in this world's Marketplace"
      )
    }
    return (shop, merchant)
  }

  private func saleableCount(
    _ rule: RestockRule,
    merchant: MerchantObject,
    shop: MikroObject
  ) -> Int {
    let stockIDs = Set(rule.createdObjectIDs)
    return shop.container?.items.reduce(into: 0) { count, item in
      guard stockIDs.contains(item.object.hash),
        item.object.lineage?.restockRuleID == rule.id,
        item.object.lineage?.inventoryObjectID == rule.inventoryObjectID,
        MerchantObject.isSaleableItem(item.object, in: shop, merchantID: merchant.hash),
        merchant.prices[item.object.hash] != nil
      else { return }
      count += 1
    } ?? 0
  }

  private func validateWorld(_ worldID: String) throws {
    guard worldID == runtime.harness.world.hash else {
      throw MikroKhorosError.runtime(
        "object.human_using_world_mismatch",
        "the Using operation targets a different world"
      )
    }
  }

  private func requireInventory() throws -> InventoryStore {
    guard let inventory = runtime.inventory else {
      throw MikroKhorosError.runtime(
        "inventory.store_unavailable",
        "this world runtime has no Inventory store"
      )
    }
    return inventory
  }

  private func payloadObject(_ payload: JSONValue) throws -> [String: JSONValue] {
    guard let values = payload.objectValue else {
      throw MikroKhorosError.runtime(
        "object.human_using_payload_invalid",
        "the Using operation payload must be an object"
      )
    }
    return values
  }

  private func requireKeys(
    _ values: [String: JSONValue],
    exactly expected: Set<String>
  ) throws {
    guard Set(values.keys) == expected else {
      throw MikroKhorosError.runtime(
        "object.human_using_payload_invalid",
        "the Using operation payload has missing or unknown fields"
      )
    }
  }

  private func requiredString(
    _ key: String,
    in values: [String: JSONValue]
  ) throws -> String {
    guard let value = values[key]?.stringValue, !value.isEmpty, value.count <= 256 else {
      throw MikroKhorosError.runtime(
        "object.human_using_payload_invalid",
        "the Using operation field '\(key)' must be a non-empty bounded string"
      )
    }
    return value
  }

  private func requiredInteger(
    _ key: String,
    in values: [String: JSONValue]
  ) throws -> Int {
    let value: Int?
    if let text = values[key]?.stringValue {
      let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
      value = trimmed.isEmpty ? nil : Int(trimmed)
    } else {
      value = values[key]?.intValue
    }
    guard let value, value >= 0 else {
      throw MikroKhorosError.runtime(
        "object.human_using_payload_invalid",
        "the Using operation field '\(key)' must be a non-negative integer"
      )
    }
    return value
  }

  /// JSONValue stores numbers as Double. Keep ordinary small values as JSON
  /// numbers for compatibility, but transport integers which cannot be
  /// represented exactly by Double as decimal strings. The receiving host
  /// accepts both forms and therefore round-trips Int.max and values above
  /// 2^53 without silently changing a cap.
  private func exactIntegerJSON(_ value: Int) -> JSONValue {
    let numeric = Double(value)
    return Int(exactly: numeric) == value ? .number(numeric) : .string(String(value))
  }

  private func requiredPrice(in values: [String: JSONValue]) throws -> Decimal {
    guard let text = values["price"]?.stringValue,
      let price = Decimal(string: text),
      price > 0
    else {
      throw MikroKhorosError.runtime(
        "object.human_using_payload_invalid",
        "the Using operation price is invalid"
      )
    }
    _ = try MerchantObject.creditAmount(for: price)
    return price
  }

  private func requireMutationAuthorization() throws {
    guard mutationAuthorization != nil else {
      throw worldManagementTransactionRequiredError()
    }
  }
}

extension WorldRuntime {
  /// Creates the generic host boundary only for an exact Marketplace Using
  /// root. This grants no authority to a child/concrete object and keeps every
  /// mutation inside the selected runtime and its outer product transaction.
  public func humanUsingHostService(for object: MikroObject) throws -> ObjectHumanHostService? {
    try humanUsingHostService(for: object, mutationAuthorization: nil)
  }

  /// Internal variant used only by the atomic WorldRuntime management path.
  /// Keeping the authorization parameter out of the public API prevents a
  /// direct SDK caller from manufacturing a mutating host context.
  func humanUsingHostService(
    for object: MikroObject,
    mutationAuthorization: WorldManagementMutationAuthorization?
  ) throws -> ObjectHumanHostService? {
    guard object.lineage?.packageID == FirstPartyPackageID.marketplace,
      (try? exactWorldUsingObject(object.hash)) === object
    else { return nil }
    let authority = WorldHumanUsingAuthority(
      runtime: self,
      callerObjectID: object.hash,
      mutationAuthorization: mutationAuthorization
    )
    return ObjectHumanHostService(
      listGeneralObjects: { try authority.listGeneralObjects() },
      forkAndInstall: { try authority.forkAndInstall($0) },
      performUsingOperation: { try authority.perform($0) },
      resolveManagementOptions: { try authority.resolveManagementOptions($0) }
    )
  }
}
