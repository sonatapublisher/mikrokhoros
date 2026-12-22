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

final class BuiltInInventoryTests: XCTestCase {
  private func temporaryRoot() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(
      "mikrokhoros-built-in-inventory-tests-\(UUID().uuidString)",
      isDirectory: true
    )
  }

  private func inventory(at root: URL) throws -> InventoryStore {
    try InventoryStore(
      url: root.appendingPathComponent("inventory.json"),
      packageDirectory: root.appendingPathComponent("packages", isDirectory: true),
      credentialStore: FileCredentialStore(
        directory: root.appendingPathComponent("credentials", isDirectory: true)
      ),
      runtimeRegistry: .installedCLI()
    )
  }

  func testBootstrapCreatesEveryBuiltInSourceButNotOwnedChildCards() throws {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try inventory(at: root)

    let sources = try store.ensureBuiltInSources(
      date: Date(timeIntervalSince1970: 1_725_000_000)
    )
    let sourcePackageIDs = Set(sources.map(\.packageID))
    XCTAssertEqual(sourcePackageIDs, Set(FirstPartyPackageID.all))
    XCTAssertEqual(sources.count, FirstPartyPackageID.all.count)
    XCTAssertEqual(
      Set(sources.map(\.id)),
      Set(FirstPartyPackageID.all.map(FirstPartyPackageCatalog.builtInSourceID(for:)))
    )
    XCTAssertTrue(sources.allSatisfy { $0.worldBinding == nil && !$0.deleted })

    let expectedChildren: [String: String] = [
      FirstPartyPackageID.objectiveBoard: "index",
      FirstPartyPackageID.library: "catalog",
      FirstPartyPackageID.warehouse: "directory",
      FirstPartyPackageID.marketplace: "merchant",
    ]
    for (packageID, childID) in expectedChildren {
      let manifest = try FirstPartyPackageCatalog.manifest(named: packageID)
      XCTAssertEqual(manifest.ownedObjects.map(\.id), [childID])
    }
    var childTypes = Set<String>()
    for (packageID, childID) in expectedChildren {
      let manifest = try FirstPartyPackageCatalog.manifest(named: packageID)
      childTypes.formUnion(
        manifest.ownedObjects.filter { $0.id == childID }.map { $0.object.type }
      )
    }
    XCTAssertEqual(
      childTypes,
      Set([
        "merchant.object", "objective-index.object", "library-catalog.object",
        "warehouse-directory.object",
      ])
    )

    let provisionedIDs = Set(FirstPartyPackageID.agentProvisionedSources)
    XCTAssertEqual(
      provisionedIDs,
      Set([
        FirstPartyPackageID.backpack, FirstPartyPackageID.wallet, FirstPartyPackageID.eye,
        FirstPartyPackageID.scratchpad, FirstPartyPackageID.messenger,
        FirstPartyPackageID.calculator,
      ])
    )
    XCTAssertEqual(
      Set(FirstPartyPackageID.fixedAgentAttachmentSources),
      Set([FirstPartyPackageID.backpack])
    )
    XCTAssertTrue(
      sources.filter { provisionedIDs.contains($0.packageID) }
        .allSatisfy { $0.configuration.isEmpty && $0.managementState.isEmpty }
    )
  }

  func testBootstrapIsIdempotentAndPersistsStableSourceIdentity() throws {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try inventory(at: root)

    let first = try store.ensureBuiltInSources(
      date: Date(timeIntervalSince1970: 1_725_000_000)
    )
    let firstDocument = store.document
    let firstBytes = try Data(contentsOf: store.url, options: [.mappedIfSafe])
    let second = try store.ensureBuiltInSources(
      date: Date(timeIntervalSince1970: 1_900_000_000)
    )

    XCTAssertEqual(first.map(\.id), second.map(\.id))
    XCTAssertEqual(firstDocument, store.document)
    XCTAssertEqual(
      firstBytes,
      try Data(contentsOf: store.url, options: [.mappedIfSafe]),
      "an idempotent bootstrap must not rewrite canonical Inventory bytes"
    )

    let reopened = try inventory(at: root)
    XCTAssertEqual(store.document.objects, reopened.document.objects)
    XCTAssertEqual(store.document.packages, reopened.document.packages)
    XCTAssertEqual(store.document.worldReferences, reopened.document.worldReferences)
    for packageID in FirstPartyPackageID.all {
      let manifest = try FirstPartyPackageCatalog.manifest(named: packageID)
      let source = try XCTUnwrap(
        reopened.document.objects.first(where: { $0.packageID == packageID })
      )
      XCTAssertEqual(source.id, FirstPartyPackageCatalog.builtInSourceID(for: packageID))
      XCTAssertEqual(source.name, manifest.displayName)
    }
  }

  func testInventoryStoreReadDoesNotMutateAndExplicitBootstrapWorksAtCanonicalPath() throws {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }

    try MikroKhorosPathContext.$canonicalRootOverride.withValue(root) {
      let store = try InventoryStore(runtimeRegistry: .installedCLI())
      XCTAssertTrue(store.generalObjects().isEmpty)
      _ = try store.ensureBuiltInSources(
        date: Date(timeIntervalSince1970: 1_725_000_000)
      )
      XCTAssertEqual(Set(store.generalObjects().map(\.packageID)), Set(FirstPartyPackageID.all))

      let reopened = try InventoryStore(runtimeRegistry: .installedCLI())
      XCTAssertEqual(store.document.objects, reopened.document.objects)
      XCTAssertEqual(store.document.packages, reopened.document.packages)
      XCTAssertEqual(store.document.worldReferences, reopened.document.worldReferences)
    }
  }

  func testMessengerCatalogKeepsHumanAndRuntimeSpellingsResolvable() throws {
    let messenger = try FirstPartyPackageCatalog.manifest(named: "messenger")
    let legacySpelling = try FirstPartyPackageCatalog.manifest(named: "messager")

    XCTAssertEqual(messenger, legacySpelling)
    XCTAssertEqual(messenger.id, FirstPartyPackageID.messenger)
    XCTAssertEqual(messenger.object.type, "messager.object")
    XCTAssertEqual(messenger.object.name, "messenger")
    XCTAssertTrue(messenger.object.functions.keys.contains("send"))
  }

  func testRetainedTemplateSourcesStayOutOfHumanGeneralInventory() throws {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try inventory(at: root)
    _ = try store.ensureBuiltInSources(
      date: Date(timeIntervalSince1970: 1_725_000_000)
    )

    let retained = try store.createTemplateSource(
      packageID: FirstPartyPackageID.pencil,
      version: "1.0.0",
      name: "Legacy Pencil template source",
      folderID: InventoryFolderIdentity.rootID,
      provenance: InventoryTemplateSourceProvenance(
        templateID: "default-khoros",
        templateVersion: "1.0.0",
        componentKey: "pencil"
      )
    )

    XCTAssertEqual(store.allInventoryObjects().count, FirstPartyPackageID.all.count + 1)
    XCTAssertEqual(store.humanInventoryObjects().count, FirstPartyPackageID.all.count)
    XCTAssertEqual(store.generalObjects().count, FirstPartyPackageID.all.count)
    XCTAssertFalse(store.generalObjects().contains(where: { $0.id == retained.id }))

    let projection = try WebProjectionService(
      layout: ProductLayout(canonicalRoot: root)
    ).inventory()
    XCTAssertEqual(projection.sources.count, FirstPartyPackageID.all.count)
    XCTAssertEqual(projection.counts.sources, FirstPartyPackageID.all.count)
    XCTAssertFalse(projection.sources.contains(where: { $0.id == retained.id }))

    let worldProjection = try WorldProjectionService(
      layout: ProductLayout(canonicalRoot: root)
    ).snapshot()
    XCTAssertEqual(worldProjection.inventoryObjectCount, FirstPartyPackageID.all.count)

    let settingsProjection = try WebProjectionService(
      layout: ProductLayout(canonicalRoot: root)
    ).settings()
    XCTAssertEqual(settingsProjection.counts.inventorySources, FirstPartyPackageID.all.count)
  }

  func testPersistentBootstrapOwnsTheRecoverableMutationBoundary() throws {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let layout = ProductLayout(canonicalRoot: root)
    let service = PersistentProductBootstrapService(layout: layout)

    let first = try service.bootstrap()
    let second = try service.bootstrap()

    XCTAssertEqual(first.map(\.id), second.map(\.id))
    XCTAssertEqual(Set(first.map(\.packageID)), Set(FirstPartyPackageID.all))
    let transactionRoot = root.appendingPathComponent("transactions", isDirectory: true)
    let pendingTransactions =
      FileManager.default.fileExists(atPath: transactionRoot.path)
      ? try FileManager.default.contentsOfDirectory(
        at: transactionRoot,
        includingPropertiesForKeys: nil,
        options: [.skipsHiddenFiles]
      )
      : []
    XCTAssertTrue(pendingTransactions.isEmpty)
    let reopened = try InventoryStore(
      url: layout.inventoryURL,
      packageDirectory: layout.packagesDirectoryURL,
      runtimeRegistry: .installedCLI()
    )
    XCTAssertEqual(Set(reopened.generalObjects().map(\.packageID)), Set(FirstPartyPackageID.all))
  }
}
