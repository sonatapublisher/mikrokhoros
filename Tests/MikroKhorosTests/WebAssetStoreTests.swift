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

@testable import MikroKhorosServices
@testable import MikroKhorosWeb

final class WebAssetStoreTests: XCTestCase {
  func testSourceResourcesAreAvailableWithoutAContractManifest() {
    let store = WebAssetStore(assetRoot: sourceResourcesURL)

    XCTAssertTrue(store.isAvailable)
    XCTAssertNotNil(store.asset(for: "/"))
    XCTAssertNotNil(store.asset(for: "/styles.css"))
    XCTAssertNotNil(store.asset(for: "/app.js"))
    XCTAssertNotNil(store.asset(for: "/catalog.js"))
    XCTAssertEqual(store.asset(for: "/brand.svg")?.contentType, "image/svg+xml")
  }

  func testChangedAssetIsReadOnTheNextRequestWithoutRestart() throws {
    let root = try makeAssetRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    try writeShellFiles(to: root, app: "first")

    let store = WebAssetStore(assetRoot: root)
    XCTAssertEqual(
      String(data: try XCTUnwrap(store.asset(for: "/app.js")).data, encoding: .utf8),
      "first"
    )

    try Data("second".utf8).write(
      to: root.appendingPathComponent("app.js"),
      options: .atomic
    )
    XCTAssertEqual(
      String(data: try XCTUnwrap(store.asset(for: "/app.js")).data, encoding: .utf8),
      "second"
    )
  }

  func testOnlyAllowlistedFilesAreServedAndSymlinksAreRejected() throws {
    let root = try makeAssetRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    try writeShellFiles(to: root, app: "safe")

    let outside = root.deletingLastPathComponent()
      .appendingPathComponent("mikrokhoros-web-outside-\(UUID().uuidString).js")
    try Data("outside".utf8).write(to: outside, options: .atomic)
    defer { try? FileManager.default.removeItem(at: outside) }
    try FileManager.default.removeItem(at: root.appendingPathComponent("app.js"))
    try FileManager.default.createSymbolicLink(
      at: root.appendingPathComponent("app.js"),
      withDestinationURL: outside
    )

    let store = WebAssetStore(assetRoot: root)
    XCTAssertFalse(store.isAvailable)
    XCTAssertNil(store.asset(for: "/app.js"))
    XCTAssertNil(store.asset(for: "/not-allowlisted.js"))
    XCTAssertNil(store.asset(for: "/icons/phosphor/../app.js"))
  }

  func testOversizedFilesAreUnavailable() throws {
    let root = try makeAssetRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    try writeShellFiles(to: root, app: "small")
    try Data(repeating: 0, count: 2 * 1_024 * 1_024 + 1).write(
      to: root.appendingPathComponent("app.js"),
      options: .atomic
    )

    let store = WebAssetStore(assetRoot: root)
    XCTAssertFalse(store.isAvailable)
    XCTAssertNil(store.asset(for: "/app.js"))
  }

  func testAdjacentBundleFallbackIsAvailable() throws {
    let testBundle = Bundle(for: WebAssetStoreTests.self)
    // SwiftPM can copy the Web bundle into the test resources or place it
    // next to the .xctest product. Both layouts must use the built assets.
    var directories = [testBundle.resourceURL].compactMap { $0 }
    if testBundle.bundleURL.pathExtension == "xctest" {
      directories.append(testBundle.bundleURL.deletingLastPathComponent())
    }
    let bundle = try XCTUnwrap(
      directories.lazy.compactMap { directory in
        ["bundle", "resources"].lazy.compactMap { suffix in
          Bundle(
            url: directory.appendingPathComponent(
              "MikroKhoros_MikroKhorosWeb.\(suffix)", isDirectory: true))
        }.first
      }.first,
      "Missing built Web resources in \(directories.map(\.path))"
    )
    let store = WebAssetStore(bundle: bundle)

    XCTAssertTrue(store.isAvailable)
    XCTAssertNotNil(store.asset(for: "/app.js"))
    XCTAssertNotNil(store.asset(for: "/fonts/google-sans-flex-latin.woff2"))
    XCTAssertNotNil(store.asset(for: "/icons/phosphor/archive.svg"))
  }

  func testServerDiagnosticReportsOnlyAvailability() {
    XCTAssertEqual(
      KhorosWebServer().webResourceDiagnostic(),
      WebResourceDiagnostic(availability: .available)
    )
  }

  private var sourceResourcesURL: URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("Sources/MikroKhorosWeb/Resources", isDirectory: true)
  }

  private func makeAssetRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("mikrokhoros-web-assets-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(
      at: root,
      withIntermediateDirectories: true
    )
    return root
  }

  private func writeShellFiles(to root: URL, app: String) throws {
    try Data("index".utf8).write(
      to: root.appendingPathComponent("index.html"),
      options: .atomic
    )
    try Data("styles".utf8).write(
      to: root.appendingPathComponent("styles.css"),
      options: .atomic
    )
    try Data("export {};".utf8).write(
      to: root.appendingPathComponent("catalog.js"),
      options: .atomic
    )
    try Data(app.utf8).write(
      to: root.appendingPathComponent("app.js"),
      options: .atomic
    )
  }
}
