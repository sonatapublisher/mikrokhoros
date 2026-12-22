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

final class LegacyWorldTemplateBoundaryTests: XCTestCase {
  func testLegacyApplyRestoresInventoryAndLoadedWorldAfterPreparationFailure() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "mikrokhoros-legacy-template-boundary-\(UUID().uuidString)",
      isDirectory: true
    )
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

    let inventory = try InventoryStore(
      url: root.appendingPathComponent("inventory.json"),
      packageDirectory: root.appendingPathComponent("packages", isDirectory: true),
      credentialStore: FileCredentialStore(
        directory: root.appendingPathComponent("credentials", isDirectory: true)
      ),
      runtimeRegistry: .installedCLI()
    )
    let runtime = try testWorldRuntime(inventory: inventory)
    let service = WorldTemplateService()
    let plan = try service.preflight(
      templateID: WorldTemplateDefinition.defaultKhoros.id,
      inventory: inventory,
      runtime: runtime
    )
    let priorInventory = inventory.document
    let priorWorld = runtime.document
    let failingPlan = WorldTemplatePlan(
      definition: plan.definition,
      worldID: plan.worldID,
      applicationID: plan.applicationID,
      packagesToInstall: ["builtin:athena", "builtin:missing-package"],
      packagesToReactivate: plan.packagesToReactivate,
      foldersToCreate: plan.foldersToCreate,
      sourcesToCreate: plan.sourcesToCreate,
      worldForksToCreate: plan.worldForksToCreate,
      components: plan.components,
      inventoryFingerprint: plan.inventoryFingerprint,
      worldFingerprint: plan.worldFingerprint,
      migration: plan.migration
    )

    XCTAssertThrowsError(
      try service.apply(failingPlan, inventory: inventory, runtime: runtime)
    ) { error in
      XCTAssertNotNil(error as? MikroKhorosError)
    }
    XCTAssertEqual(inventory.document, priorInventory)
    XCTAssertEqual(runtime.document, priorWorld)
    XCTAssertTrue(runtime.harness.world.container?.items.isEmpty == true)
  }
}
