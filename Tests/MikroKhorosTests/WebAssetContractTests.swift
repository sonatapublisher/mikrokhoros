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

import Crypto
import Foundation
import XCTest

@testable import MikroKhorosWeb

final class WebAssetContractTests: XCTestCase {
  func testShippedWebResourcesMatchTheExecutableContract() {
    XCTAssertEqual(
      WebAssetContract.report(),
      WebAssetContractReport(status: .compatible, contractVersion: 1)
    )
  }

  func testMissingManifestAndAssetAreDistinguished() throws {
    XCTAssertEqual(
      WebAssetContract.report(resourceData: { _ in nil }),
      WebAssetContractReport(status: .missing, contractVersion: nil)
    )

    var resources = fixtureResources()
    resources.removeValue(forKey: "app.js")
    XCTAssertEqual(
      WebAssetContract.report(resourceData: { resources[$0] }),
      WebAssetContractReport(status: .incomplete, contractVersion: 1)
    )

    resources = fixtureResources()
    resources.removeValue(forKey: "google-sans-flex-latin.woff2")
    XCTAssertEqual(
      WebAssetContract.report(resourceData: { resources[$0] }),
      WebAssetContractReport(status: .incomplete, contractVersion: 1)
    )
  }

  func testChangedAssetAndContractVersionAreRejected() throws {
    var resources = fixtureResources()
    resources["app.js"] = Data("changed".utf8)
    XCTAssertEqual(
      WebAssetContract.report(resourceData: { resources[$0] }),
      WebAssetContractReport(status: .mismatch, contractVersion: 1)
    )

    resources = fixtureResources(contractVersion: 2)
    XCTAssertEqual(
      WebAssetContract.report(resourceData: { resources[$0] }),
      WebAssetContractReport(status: .mismatch, contractVersion: 2)
    )

    resources = fixtureResources()
    resources["ph-shield.svg"] = Data("changed icon".utf8)
    XCTAssertEqual(
      WebAssetContract.report(resourceData: { resources[$0] }),
      WebAssetContractReport(status: .mismatch, contractVersion: 1)
    )
  }

  func testMissingAdjacentBundleIsReportedWithoutUsingTheFatalModuleAccessor() throws {
    let emptyDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "mikrokhoros-missing-web-bundle-\(UUID().uuidString)",
      isDirectory: true
    )
    try FileManager.default.createDirectory(
      at: emptyDirectory,
      withIntermediateDirectories: true
    )
    defer { try? FileManager.default.removeItem(at: emptyDirectory) }

    XCTAssertNil(WebAssetContract.resourceBundle(candidateDirectories: [emptyDirectory]))
  }

  private func fixtureResources(contractVersion: Int = 1) -> [String: Data] {
    let assets = Dictionary(
      uniqueKeysWithValues: WebAssetContract.requiredAssets.map { name in
        (name, Data("fixture:\(name)".utf8))
      }
    )
    let manifest: [String: Any] = [
      "schema_version": 1,
      "contract_version": contractVersion,
      "assets": assets.mapValues(digest),
    ]
    var resources = assets
    resources["web-contract.json"] = try! JSONSerialization.data(
      withJSONObject: manifest,
      options: [.sortedKeys]
    )
    return resources
  }

  private func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
}
