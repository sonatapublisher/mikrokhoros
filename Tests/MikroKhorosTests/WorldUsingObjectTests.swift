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

final class WorldUsingObjectTests: XCTestCase {
  func testHumanUsingProjectionListsInstallationsNotEveryConcreteObject() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }

    let template = WorldTemplateService()
    _ = try template.apply(
      template.preflight(
        templateID: "default-khoros",
        inventory: fixture.inventory,
        runtime: fixture.runtime
      ),
      inventory: fixture.inventory,
      runtime: fixture.runtime
    )
    let agent = try fixture.runtime.createAgent(name: "operator")
    _ = try fixture.runtime.addAgent(agent)

    let concreteNames = Set(fixture.runtime.concreteObjects().map(\.name))
    XCTAssertTrue(concreteNames.contains("Library Catalog"))
    XCTAssertTrue(concreteNames.contains("merchant"))
    XCTAssertTrue(concreteNames.contains("backpack"))
    XCTAssertTrue(concreteNames.contains("Eye"))

    let usingObjects = fixture.runtime.worldUsingObjects()
    XCTAssertEqual(
      usingObjects.map(\.name),
      ["Athena", "Library", "Marketplace", "Objective Board", "Warehouse"]
    )
    XCTAssertFalse(usingObjects.contains { $0.name == "Library Catalog" })
    XCTAssertFalse(usingObjects.contains { $0.name == "merchant" })
    XCTAssertFalse(usingObjects.contains { $0.name == "backpack" })
    XCTAssertFalse(usingObjects.contains { $0.name == "Eye" })
  }

  func testUsingSelectorDoesNotResolveAgentLifecycleOrOwnedChildren() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }

    let template = WorldTemplateService()
    _ = try template.apply(
      template.preflight(
        templateID: "default-khoros",
        inventory: fixture.inventory,
        runtime: fixture.runtime
      ),
      inventory: fixture.inventory,
      runtime: fixture.runtime
    )
    let agent = try fixture.runtime.createAgent(name: "operator")
    _ = try fixture.runtime.addAgent(agent)

    XCTAssertEqual(try fixture.runtime.exactWorldUsingObject("Library").name, "Library")
    XCTAssertThrowsError(try fixture.runtime.exactWorldUsingObject("Library Catalog")) { error in
      XCTAssertEqual((error as? MikroKhorosError)?.issue.code, "selector.not_found")
    }
    XCTAssertThrowsError(try fixture.runtime.exactWorldUsingObject("Eye")) { error in
      XCTAssertEqual((error as? MikroKhorosError)?.issue.code, "selector.not_found")
    }

    // Concrete inspection remains a distinct administrative/Agent surface.
    XCTAssertEqual(try fixture.runtime.exactWorldObject("Library Catalog").name, "Library Catalog")
    XCTAssertTrue(try fixture.runtime.exactWorldObject("Eye") === agent.primaryHeldObject)
  }

  private func makeFixture() throws -> (
    root: URL,
    inventory: InventoryStore,
    runtime: WorldRuntime
  ) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "mikrokhoros-world-using-tests-\(UUID().uuidString)",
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
    return (root, inventory, try testWorldRuntime(inventory: inventory))
  }
}
