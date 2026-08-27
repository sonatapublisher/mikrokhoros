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
@testable import MikroKhorosCLIKit
@testable import MikroKhorosServices

final class NotificationProjectionTests: XCTestCase {
  func testWorldPageEncodesCanonicalNotificationsKeyOnly() throws {
    let notification = makeNotification(id: String(repeating: "a", count: 32))
    let page = WorldPageSnapshot(
      state: .available,
      notifications: [notification],
      // Supplying the legacy argument as well must not duplicate the row.
      reports: [notification]
    )

    let object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(page)) as? [String: Any]
    )
    let notifications = try XCTUnwrap(object["notifications"] as? [[String: Any]])
    XCTAssertEqual(notifications.count, 1)
    XCTAssertNil(object["reports"])
    XCTAssertNil(notifications[0]["packageID"])
    XCTAssertNil(notifications[0]["packageVersion"])
  }

  func testWorldPageDecodesLegacyReportsKeyIntoNotifications() throws {
    let notification = makeNotification(id: String(repeating: "b", count: 32))
    let canonical = WorldPageSnapshot(state: .available, notifications: [notification])
    var object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(canonical)) as? [String: Any]
    )
    object["reports"] = object.removeValue(forKey: "notifications")

    let legacyData = try JSONSerialization.data(withJSONObject: object)
    let decoded = try JSONDecoder().decode(WorldPageSnapshot.self, from: legacyData)
    XCTAssertEqual(decoded.notifications, [notification])
  }

  func testLegacyNotificationRowIgnoresRemovedPackageLineageFields() throws {
    let notification = makeNotification(id: String(repeating: "9", count: 32))
    var object = try XCTUnwrap(
      JSONSerialization.jsonObject(
        with: JSONEncoder().encode(notification)
      ) as? [String: Any]
    )
    // Old WorldReportSnapshot rows included these ObjectSDK lineage fields.
    // They remain accepted as unknown compatibility data but must not return
    // to the canonical human-facing DTO.
    object["packageID"] = "org.example.legacy"
    object["packageVersion"] = "1.0.0"
    let data = try JSONSerialization.data(withJSONObject: object)

    let decoded = try JSONDecoder().decode(WorldNotificationSnapshot.self, from: data)
    XCTAssertEqual(decoded.id, notification.id)
    let encoded = try XCTUnwrap(
      JSONSerialization.jsonObject(
        with: JSONEncoder().encode(decoded)
      ) as? [String: Any]
    )
    XCTAssertNil(encoded["packageID"])
    XCTAssertNil(encoded["packageVersion"])
  }

  func testCanonicalNotificationsWinWhenBothWireKeysArePresent() throws {
    let canonicalNotification = makeNotification(id: String(repeating: "c", count: 32))
    let legacyNotification = makeNotification(id: String(repeating: "d", count: 32))
    let canonical = WorldPageSnapshot(
      state: .available,
      notifications: [canonicalNotification]
    )
    var object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(canonical)) as? [String: Any]
    )
    let legacyPage = WorldPageSnapshot(state: .available, reports: [legacyNotification])
    let legacyObject = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(legacyPage)) as? [String: Any]
    )
    object["reports"] = legacyObject["notifications"]

    let data = try JSONSerialization.data(withJSONObject: object)
    let decoded = try JSONDecoder().decode(WorldPageSnapshot.self, from: data)
    XCTAssertEqual(decoded.notifications, [canonicalNotification])
    XCTAssertEqual(decoded.notifications.count, 1)
  }

  func testRestockNoticeUsesTheCommonEnvelopeAndKeepsRuleMetadata() throws {
    let notice = RestockNotification(
      id: String(repeating: "a", count: 32),
      timestamp: Date(timeIntervalSince1970: 10),
      worldID: String(repeating: "b", count: 32),
      restockRuleID: String(repeating: "c", count: 32),
      inventoryObjectID: String(repeating: "d", count: 32),
      merchantID: String(repeating: "e", count: 32),
      targetStock: 8,
      totalCap: 16,
      totalCreated: 16,
      saleableStock: 0,
      title: "Merchant stock exhausted",
      body: "The merchant cannot refill its stock."
    )

    let snapshot = WorldNotificationSnapshot(notice)
    XCTAssertEqual(snapshot.source, .restock)
    XCTAssertEqual(snapshot.objectID, notice.merchantID)
    XCTAssertEqual(snapshot.inventoryObjectID, notice.inventoryObjectID)
    XCTAssertEqual(snapshot.inventoryRevision, 0)
    XCTAssertEqual(snapshot.type, "merchant-restock-exhausted")
    XCTAssertEqual(
      snapshot.sourceMetadata,
      .object([
        "restock_rule_id": .string(notice.restockRuleID),
        "merchant_id": .string(notice.merchantID),
        "target_stock": .number(8),
        "total_cap": .number(16),
        "total_created": .number(16),
        "saleable_stock": .number(0),
      ])
    )
    XCTAssertTrue(WorldNotificationProjection.isRenderable(snapshot))
  }

  func testCommonNotificationBoundIsNewestFirstAcrossSources() throws {
    let object = makeNotification(id: String(repeating: "f", count: 32))
    let restock = WorldNotificationSnapshot(
      RestockNotification(
        id: String(repeating: "1", count: 32),
        timestamp: Date(timeIntervalSince1970: 2),
        worldID: object.worldID,
        restockRuleID: String(repeating: "2", count: 32),
        inventoryObjectID: object.inventoryObjectID,
        merchantID: object.objectID,
        targetStock: 1,
        totalCap: 1,
        totalCreated: 1,
        saleableStock: 0,
        title: "Exhausted",
        body: "No stock remains."
      )
    )

    let bounded = try WorldNotificationProjection.bounded(
      [object, restock],
      limit: 2
    )
    XCTAssertEqual(bounded.map(\.id), [restock.id, object.id])
    XCTAssertEqual(bounded.map(\.source), [.restock, .object])
  }

  func testCanonicalAndLegacyNotificationRoutesShareTheCommandKind() throws {
    let canonical = try CommandParser.parse(["world", "notifications", "list"])
    XCTAssertEqual(canonical.kind, .inventoryReportsList)

    let legacy = try CommandParser.parse(["inventory", "reports", "list"])
    XCTAssertEqual(legacy.kind, .inventoryReportsList)
  }

  private func makeNotification(id: String) -> WorldNotificationSnapshot {
    let lineage = ObjectLineage(
      packageID: "org.mikrokhoros.notification-tests",
      packageVersion: "1.0.0",
      packageHash: String(repeating: "e", count: 64),
      inventoryObjectID: String(repeating: "f", count: 32),
      inventoryRevision: 1,
      deploymentID: String(repeating: "1", count: 32)
    )
    let report = ObjectReport(
      id: id,
      timestamp: Date(timeIntervalSince1970: 1),
      worldID: String(repeating: "2", count: 32),
      objectID: String(repeating: "3", count: 32),
      lineage: lineage,
      type: "status",
      title: "Ready",
      body: "The object is ready.",
      payload: .object(["severity": .string("info")])
    )
    return WorldNotificationSnapshot(report)
  }
}
