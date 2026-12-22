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
import MikroKhoros
import MikroKhorosServices
import XCTest

@testable import MikroKhorosCLIKit

/// Exercise production files through both hosts. The modular reducer's
/// WorldEnvelope fixtures have a separate format and cannot cover this path.
final class ProductionWorldContractTests: XCTestCase {
  private func fixture() -> ProductLayout {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("production-world-\(UUID().uuidString)", isDirectory: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    return ProductLayout(canonicalRoot: root)
  }

  @discardableResult private func command(
    _ layout: ProductLayout, _ args: [String], succeeds: Bool = true,
    file: StaticString = #filePath, line: UInt = #line
  ) async -> String {
    let result = await CommandExecutor.executeTranscript(
      arguments: args, layout: layout, maximumOutputBytes: 131_072)
    XCTAssertEqual(
      result.exitStatus == 0, succeeds, "\(args) \(result.standardError)", file: file, line: line)
    return result.standardOutput + result.standardError
  }

  func testProductionJournalReopensWithTransferredCustodyAndRejectedAction() async throws {
    let layout = fixture()
    await command(layout, ["init"])
    let id = try XCTUnwrap(WorldCatalogStore(url: layout.catalogURL).currentWorld?.id)
    let url = try layout.worldURL(for: id)
    let eye: String
    do {
      let read = try ProductReadContext(layout: layout)
      let world = try read.worldRuntime(worldID: id)
      let agent = try XCTUnwrap(world.harness.agents.first)
      eye = try XCTUnwrap(world.harness.holdings(for: agent)[0]?.hash)
    }
    await command(layout, ["agent", "create", "Linh"])
    await command(layout, ["agent", "add", "Linh", "--at", "2,0"])
    await command(layout, ["shell", "agent", "--action", "drop east"])
    await command(
      layout,
      [
        "shell", "Linh", "--action", "drop east", "--action", "move west",
        "--action", "pickup", "--action", "move north",
      ])
    await command(layout, ["shell", "agent", "--action", "move east"])
    let before = try WorldStore.load(from: url)
    let failure = await command(layout, ["shell", "agent", "--action", "pickup"], succeeds: false)
    XCTAssertTrue(failure.contains("pickup.empty"))
    let after = try WorldStore.load(from: url)
    XCTAssertEqual(after.events.count, before.events.count + 1)
    XCTAssertEqual(after.operations.count, before.operations.count + 1)
    guard case .operationEnvelope(let envelope) = after.events.last else {
      return XCTFail("missing action")
    }
    XCTAssertTrue(envelope.objectMutations.isEmpty)
    let health = await command(layout, ["doctor"])
    XCTAssertTrue(health.contains("status: ok"))
    let listing = await command(layout, ["world", "object", "list", "--type", "eye.object"])
    XCTAssertEqual(listing.components(separatedBy: eye).count - 1, 1)
    let read = try ProductReadContext(layout: layout)
    let receiver = try read.agentStore().resolve("Linh")
    let reopened = try read.worldRuntime(worldID: id)
    let agent = try XCTUnwrap(reopened.harness.findAgent(receiver.id))
    XCTAssertEqual(agent.coordinate.x, 1)
    XCTAssertEqual(agent.coordinate.y, -1)
    XCTAssertEqual(try reopened.harness.holdings(for: agent)[0]?.hash, eye)
    XCTAssertEqual(reopened.document.operations.count, after.operations.count)
    XCTAssertTrue(listing.contains("agent:\(receiver.id):holding:1"))
  }

  func testCatalogMutationBindsIdentityAndDeletionClearsOnlyThatWorld() async throws {
    let layout = fixture()
    await command(layout, ["init"])
    let first = try XCTUnwrap(WorldCatalogStore(url: layout.catalogURL).currentWorld)
    let other = try WorldCreationService(layout: layout).createBareWorld(name: "Other")
    await command(layout, ["world", "use", first.id])
    await command(layout, ["world", "rename", first.id, "New name"])
    let firstURL = try layout.worldURL(for: first.id)
    let otherURL = try layout.worldURL(for: other.id)
    let saved = try Data(contentsOf: firstURL)
    let untouched = try Data(contentsOf: otherURL)
    let catalog = try Data(contentsOf: layout.catalogURL)
    let agents = try Data(contentsOf: layout.agentURL)
    let inventory = try Data(contentsOf: layout.inventoryURL)
    XCTAssertEqual(try WorldStore.load(from: firstURL).worldName, "New name")
    XCTAssertEqual(try WorldCatalogStore(url: layout.catalogURL).currentWorld?.name, "New name")

    // Simulate a misplaced file in a disposable product.
    try untouched.write(to: firstURL, options: .atomic)
    for args in [
      ["world", "rename", first.id, "Incorrect"], ["world", "delete", first.id, "--yes"],
      ["world", "use", first.id], ["shell", "agent", "--action", "move east"],
    ] {
      await command(layout, args, succeeds: false)
      XCTAssertEqual(try Data(contentsOf: firstURL), untouched)
      XCTAssertEqual(try Data(contentsOf: layout.catalogURL), catalog)
      XCTAssertEqual(try Data(contentsOf: layout.agentURL), agents)
      XCTAssertEqual(try Data(contentsOf: layout.inventoryURL), inventory)
    }
    try saved.write(to: firstURL, options: .atomic)
    await command(layout, ["world", "delete", first.id, "--yes"])
    XCTAssertFalse(FileManager.default.fileExists(atPath: firstURL.path))
    XCTAssertEqual(try Data(contentsOf: otherURL), untouched)
    let read = try ProductReadContext(layout: layout)
    XCTAssertEqual(try read.catalog().currentWorld?.id, other.id)
    XCTAssertNil(try read.agentStore().resolve("agent").worldAssignment)
    XCTAssertNil(try read.inventoryStore().document.worldReferences[first.id])
  }

  func testOnlyValidatedSelectionUpgradesAnOldWorldAndReadsAreInert() async throws {
    let layout = fixture()
    let creation = WorldCreationService(layout: layout)
    let legacy = try creation.createBareWorld(name: "Legacy")
    let other = try creation.createBareWorld(name: "Other")
    let url = try layout.worldURL(for: legacy.id)
    let sibling = try layout.worldURL(for: other.id)
    let valid = try Data(contentsOf: sibling)
    var value = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    value["schemaVersion"] = 8
    let bytes = try JSONSerialization.data(withJSONObject: value)
    try bytes.write(to: url, options: .atomic)
    let catalog = try Data(contentsOf: layout.catalogURL)

    for path in [
      ["world", "show"], ["world", "notifications", "list"], ["inventory", "reports", "list"],
    ] {
      await command(layout, ["--world", legacy.id] + path, succeeds: false)
      XCTAssertEqual(try Data(contentsOf: url), bytes)
    }
    try Data("{".utf8).write(to: sibling, options: .atomic)
    await command(layout, ["world", "use", legacy.id], succeeds: false)
    XCTAssertEqual(try Data(contentsOf: url), bytes)
    XCTAssertEqual(try Data(contentsOf: layout.catalogURL), catalog)
    try valid.write(to: sibling, options: .atomic)

    await command(layout, ["world", "use", legacy.id])
    XCTAssertEqual(
      try ProductMigrationService.storedSchemaVersion(
        from: url, maximumBytes: RuntimeLimits.defaults.maximumWorldBytes),
      WorldDocument.currentSchemaVersion)
    let current = try Data(contentsOf: url)
    await command(layout, ["world", "show"])
    await command(layout, ["world", "notifications", "list"])
    await command(layout, ["inventory", "reports", "list"])
    XCTAssertEqual(try Data(contentsOf: url), current)
    XCTAssertEqual(try Data(contentsOf: sibling), valid)
  }

  func testTransactionRejectsReadContextsAndForeignArtifactRootsBeforeTheBody() throws {
    let layout = fixture()
    let session = try PersistentProductApplicationSession(layout: layout)
    let agents = try session.agentStore()
    let catalog = try session.catalog()
    let inventory = try InventoryStore(
      url: layout.inventoryURL, packageDirectory: fixture().packagesDirectoryURL,
      runtimeRegistry: .installedCLI())
    let lock = try ProductStateLock(root: layout.canonicalRoot, acquisitionTimeout: 0.25)
    let coordinator = ProductApplicationTransactionCoordinator(layout: layout)
    XCTAssertThrowsError(
      try coordinator.runLoaded(.agentCreation, whileHolding: lock, agents: agents) {
        XCTFail("entered the mutation with a read-only agent store")
      })
    XCTAssertThrowsError(
      try coordinator.runLoaded(.worldSelection, whileHolding: lock, worlds: catalog) {
        XCTFail("entered the mutation with a read-only world catalog")
      })
    XCTAssertThrowsError(
      try coordinator.runLoaded(.inventoryAction, whileHolding: lock, inventory: inventory) {
        XCTFail("entered the mutation with a foreign artifact root")
      })
  }

  func testLoadedMutationRejectsAnotherProductBeforeEnteringTheBody() throws {
    let layout = fixture()
    let other = fixture()
    let lock = try ProductStateLock(root: layout.canonicalRoot)
    let wrong = try WorldCatalogStore(url: other.catalogURL)
    XCTAssertThrowsError(
      try ProductApplicationTransactionCoordinator(layout: layout).runLoaded(
        .worldSelection, whileHolding: lock, worlds: wrong
      ) { XCTFail("entered the wrong root") }
    )
    XCTAssertFalse(FileManager.default.fileExists(atPath: other.catalogURL.path))
  }
}
