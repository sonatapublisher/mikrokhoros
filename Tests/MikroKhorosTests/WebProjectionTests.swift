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
@testable import MikroKhorosServices

final class WebProjectionTests: XCTestCase {
  func testAvailabilityIsBoundedAndLegacySnapshotsDecodeAsReady() throws {
    let issues = (0..<100).map { index in
      WebProjectionIssue(
        code: "issue-\(index)",
        scope: "scope-\(index)",
        subjectID: String(repeating: "x", count: 200)
      )
    }
    let availability = WebProjectionAvailability(issues: issues)

    XCTAssertEqual(availability.state, "degraded")
    XCTAssertEqual(availability.issues.count, 32)
    XCTAssertEqual(availability.issues.first?.code, "issue-0")
    XCTAssertEqual(availability.issues.first?.subjectID?.count, 128)

    let legacy = Data(#"{"agents":[],"count":0}"#.utf8)
    let snapshot = try JSONDecoder().decode(NativeAgentManagerSnapshot.self, from: legacy)
    XCTAssertEqual(snapshot.agents, [])
    XCTAssertEqual(snapshot.count, 0)
    XCTAssertEqual(snapshot.availability, .ready)

    let legacyInventory = Data(
      #"{"folders":[],"sources":[],"counts":{"folders":0,"sources":0,"readySources":0}}"#.utf8
    )
    XCTAssertEqual(
      try JSONDecoder().decode(NativeInventorySnapshot.self, from: legacyInventory)
        .availability,
      .ready
    )

    let legacyPackages = Data(
      #"{"packages":[],"retainedPackages":[],"counts":{"available":0,"retained":0}}"#.utf8
    )
    XCTAssertEqual(
      try JSONDecoder().decode(NativePackagesSnapshot.self, from: legacyPackages)
        .availability,
      .ready
    )

    let legacyTemplates = Data(#"{"templates":[],"count":0}"#.utf8)
    XCTAssertEqual(
      try JSONDecoder().decode(NativeTemplatesSnapshot.self, from: legacyTemplates)
        .availability,
      .ready
    )

    let legacySettings = Data(
      #"""
      {"groups":[],"currentWorld":null,"status":{"state":"ready","hasCurrentWorld":false},"counts":{"worlds":0,"agents":0,"inventorySources":0,"packages":0,"templates":0},"adapters":[]}
      """#.utf8
    )
    XCTAssertEqual(
      try JSONDecoder().decode(NativeSettingsSnapshot.self, from: legacySettings)
        .availability,
      .ready
    )

    let encoded =
      try JSONSerialization.jsonObject(
        with: JSONEncoder().encode(snapshot)
      ) as? [String: Any]
    XCTAssertNotNil(encoded?["availability"])
  }

  func testIndependentProjectionsDoNotLoadMalformedAgentStore() throws {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data(#"{"not":"an agent store"}"#.utf8).write(
      to: root.appendingPathComponent("agents.json"),
      options: .atomic
    )

    let service = WebProjectionService(layout: ProductLayout(canonicalRoot: root))
    let inventory = try service.inventory()
    XCTAssertEqual(inventory.counts.sources, 0)
    XCTAssertEqual(inventory.availability, .ready)

    let packages = try service.packages()
    XCTAssertEqual(packages.availability, .ready)

    let settings = try service.settings()
    XCTAssertEqual(settings.availability.state, "degraded")
    XCTAssertTrue(
      settings.availability.issues.contains {
        $0.code == "agent_store_unavailable" && $0.scope == "settings"
      }
    )
    XCTAssertEqual(settings.status.state, "degraded")
  }

  func testTemplatesKeepDeclaredRowsAndReportUnavailablePackageManifest() throws {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

    let service = WebProjectionService(
      layout: ProductLayout(canonicalRoot: root),
      templateManifestLoader: { packageID in
        guard packageID != FirstPartyPackageID.objectiveBoard else {
          throw WebProjectionFailure.internalFailure
        }
        return try FirstPartyPackageCatalog.manifest(named: packageID)
      }
    )

    let snapshot = try service.templates()
    XCTAssertEqual(snapshot.availability.state, "degraded")
    XCTAssertTrue(
      snapshot.availability.issues.contains {
        $0.code == "template_package_unavailable"
          && $0.scope == "template_component"
          && $0.subjectID == FirstPartyPackageID.objectiveBoard
      }
    )

    let template = try XCTUnwrap(
      snapshot.templates.first(where: { $0.id == "default-khoros" })
    )
    let objectiveBoard = try XCTUnwrap(
      template.components.first(where: { $0.packageID == FirstPartyPackageID.objectiveBoard })
    )
    XCTAssertTrue(
      template.placements.contains {
        $0.componentKey == objectiveBoard.key && $0.kind == "root" && $0.id == "root"
      }
    )
    XCTAssertTrue(
      template.placements.contains {
        $0.componentKey == objectiveBoard.key
          && $0.kind == "owned"
          && $0.id == "index"
          && $0.displayName == "index"
      }
    )
  }

  func testMissingAssignedWorldIsExplicitlyDegradedPresence() throws {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

    let worldID = "0123456789abcdef0123456789abcdef"
    let agentStore = try AgentStore(
      url: root.appendingPathComponent("agents.json"),
      maximumBytes: RuntimeLimits.defaults.maximumAgentStoreBytes
    )
    let agent = try agentStore.create(name: "Assigned agent", maximumActionsPerResponse: 8)
    _ = try agentStore.assign(agent.id, toWorld: worldID)
    try agentStore.save()

    let service = WebProjectionService(layout: ProductLayout(canonicalRoot: root))
    let snapshot = try service.agents()
    XCTAssertEqual(snapshot.count, 1)
    XCTAssertNil(snapshot.agents[0].activePresence)
    XCTAssertEqual(snapshot.availability.state, "degraded")
    XCTAssertTrue(
      snapshot.availability.issues.contains {
        $0.code == "world_presence_unavailable" && $0.subjectID == worldID
      }
    )
  }

  func testStrictWorldProjectionMapsItsBoundedReadLockDeadlineToProductBusy() throws {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let retainedLock = try ProductStateLock(root: root)
    let service = WorldProjectionService(
      layout: ProductLayout(canonicalRoot: root),
      readLockTimeout: 0.05,
      propagateOperationalFailures: true
    )

    XCTAssertThrowsError(try service.snapshotExact()) { error in
      XCTAssertEqual(error as? WebProjectionFailure, .productBusy)
    }
    withExtendedLifetime(retainedLock) {}
  }

  func testMissingSelectedWorldKeepsPickerAndReportsDegradedAvailability() throws {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let layout = ProductLayout(canonicalRoot: root)
    try FileManager.default.createDirectory(
      at: layout.worldsDirectoryURL,
      withIntermediateDirectories: true
    )
    try JSONEncoder().encode(RuntimeConfiguration.defaults).write(
      to: layout.configurationURL,
      options: .atomic
    )

    let worldID = "0123456789abcdef0123456789abcdef"
    let record = try WorldCatalogRecord(id: worldID, name: "Missing world")
    let catalog = WorldCatalogDocument(currentWorldID: worldID, worlds: [record])
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(catalog).write(to: layout.catalogURL, options: .atomic)

    let snapshot = try WorldProjectionService(layout: layout).snapshotExact()

    XCTAssertEqual(snapshot.state, .unavailable)
    XCTAssertEqual(snapshot.message, WorldPageSnapshot.unavailableMessage)
    XCTAssertEqual(
      snapshot.worlds,
      [
        WorldPickerEntry(id: worldID, name: "Missing world", isCurrent: true)
      ])
    XCTAssertEqual(snapshot.selectedWorldID, worldID)
    XCTAssertEqual(snapshot.availability.state, "degraded")
    XCTAssertTrue(
      snapshot.availability.issues.contains {
        $0.code == "world_document_unavailable"
          && $0.scope == "world"
          && $0.subjectID == worldID
      }
    )
  }

  func testNoCurrentWorldRemainsAStableEmptyHTTP200Projection() throws {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let layout = ProductLayout(canonicalRoot: root)
    try FileManager.default.createDirectory(
      at: layout.worldsDirectoryURL,
      withIntermediateDirectories: true
    )
    try JSONEncoder().encode(RuntimeConfiguration.defaults).write(
      to: layout.configurationURL,
      options: .atomic
    )

    let firstID = "0123456789abcdef0123456789abcdef"
    let secondID = "fedcba9876543210fedcba9876543210"
    let catalog = WorldCatalogDocument(
      currentWorldID: nil,
      worlds: [
        try WorldCatalogRecord(id: firstID, name: "First world"),
        try WorldCatalogRecord(id: secondID, name: "Second world"),
      ]
    )
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(catalog).write(to: layout.catalogURL, options: .atomic)

    let snapshot = try WorldProjectionService(layout: layout).snapshotExact()

    XCTAssertEqual(snapshot.state, .empty)
    XCTAssertEqual(snapshot.message, WorldPageSnapshot.emptyMessage)
    XCTAssertNil(snapshot.currentWorldID)
    XCTAssertNil(snapshot.selectedWorldID)
    XCTAssertEqual(snapshot.worlds.count, 2)
    XCTAssertEqual(snapshot.availability, .ready)
  }

  func testWorldAgentOptionsUseTheBoundedReadLockWithoutChangingMutationDeadlines() throws {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let retainedLock = try ProductStateLock(root: root)
    let service = WorldAgentPresenceService(
      layout: ProductLayout(canonicalRoot: root),
      readLockTimeout: 0.05
    )

    XCTAssertThrowsError(
      try service.options(worldID: "0123456789abcdef0123456789abcdef")
    ) { error in
      XCTAssertEqual(error as? WebProjectionFailure, .productBusy)
    }
    withExtendedLifetime(retainedLock) {}
  }

  func testProductReadContextRecoversPendingTransactionAndCachesEachLazyStore() throws {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

    do {
      _ = try ProductStateTransaction.begin(
        targets: [root.appendingPathComponent("pending-marker")],
        root: root
      )
    }
    let transactionDirectory = root.appendingPathComponent("transactions", isDirectory: true)
    XCTAssertTrue(FileManager.default.fileExists(atPath: transactionDirectory.path))

    let context = try ProductReadContext(layout: ProductLayout(canonicalRoot: root))
    XCTAssertFalse(FileManager.default.fileExists(atPath: transactionDirectory.path))
    let firstConfiguration = try context.configuration()
    let secondConfiguration = try context.configuration()
    XCTAssertEqual(firstConfiguration, secondConfiguration)
    let firstCatalog = try context.catalog()
    let secondCatalog = try context.catalog()
    XCTAssertTrue(firstCatalog === secondCatalog)
    let firstAgentStore = try context.agentStore()
    let secondAgentStore = try context.agentStore()
    XCTAssertTrue(firstAgentStore === secondAgentStore)
    let firstInventory = try context.inventoryStore()
    let secondInventory = try context.inventoryStore()
    XCTAssertTrue(firstInventory === secondInventory)

    XCTAssertThrowsError(
      try context.worldDocument(worldID: "0123456789abcdef0123456789abcdef")
    ) { error in
      XCTAssertEqual(error as? WebProjectionFailure, .missingRequiredResource)
    }
  }

  func testProductReadContextClassifiesInvalidStateAndRejectsMixedLayouts() throws {
    let invalidRoot = temporaryRoot()
    let otherRoot = temporaryRoot()
    defer {
      try? FileManager.default.removeItem(at: invalidRoot)
      try? FileManager.default.removeItem(at: otherRoot)
    }
    try FileManager.default.createDirectory(
      at: invalidRoot,
      withIntermediateDirectories: true
    )
    try FileManager.default.createDirectory(
      at: otherRoot,
      withIntermediateDirectories: true
    )
    try Data(#"{"version":"invalid"}"#.utf8).write(
      to: invalidRoot.appendingPathComponent("config.json"),
      options: .atomic
    )

    // Startup/read contexts validate their root configuration before exposing
    // lazy stores.  A malformed config therefore fails at context creation,
    // rather than being deferred to the first configuration read.
    XCTAssertThrowsError(
      try ProductReadContext(layout: ProductLayout(canonicalRoot: invalidRoot))
    ) { error in
      XCTAssertEqual(error as? WebProjectionFailure, .invalidRequiredState)
    }

    let otherContext = try ProductReadContext(
      layout: ProductLayout(canonicalRoot: otherRoot)
    )
    XCTAssertThrowsError(
      try WebProjectionService(layout: ProductLayout(canonicalRoot: invalidRoot))
        .inventory(readContext: otherContext)
    ) { error in
      XCTAssertEqual(error as? WebProjectionFailure, .invalidRequiredState)
    }
  }

  private func temporaryRoot() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(
      "mikrokhoros-web-projections-\(UUID().uuidString)",
      isDirectory: true
    )
  }
}
