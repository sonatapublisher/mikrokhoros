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
import MikroKhorosServices
import XCTest

@testable import MikroKhoros
@testable import MikroKhorosCLIKit

final class BetaCompatibilityTests: XCTestCase {
  func testVersionUsesCatalogAndDoesNotOpenProductData() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer {
      if FileManager.default.fileExists(atPath: root.path) {
        try? FileManager.default.removeItem(at: root)
      }
    }
    for spelling in ["version", "-V", "--version"] {
      let args = ["--output", "json", spelling]
      let command = try CommandParser.parse(args)
      XCTAssertEqual(command.kind, .version)
      XCTAssertEqual(CommandExecutor.route(for: command.kind), .version)
      let result = await CommandExecutor.executeTranscript(
        arguments: args, layout: ProductLayout(canonicalRoot: root), maximumOutputBytes: 4_096)
      XCTAssertEqual(result.exitStatus, 0, result.standardError)
      let json = try XCTUnwrap(
        JSONSerialization.jsonObject(with: Data(result.standardOutput.utf8)) as? [String: Any])
      XCTAssertEqual(json["product"] as? String, "mikrokhoros")
      XCTAssertEqual(json["version"] as? String, KhorosVersion().version)
      XCTAssertEqual(json["schemas"] as? [String: Int], KhorosVersion().schemas)
      XCTAssertEqual(json["revision"] as? String, KhorosVersion().revision)
      XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }
    XCTAssertThrowsError(try CommandParser.parse(["--version", "init"]))
    XCTAssertThrowsError(
      try CommandParser.parse(["inventory", "package", "show", "sample.lamp", "--version", "1.0.0"])
    ) { error in
      XCTAssertEqual((error as? MikroKhorosError)?.issue.code, "command.removed")
    }
    let scoped = try CommandParser.parse(["shell", "agent", "--action", "--version"])
    XCTAssertEqual(scoped.kind, .agentShell)
    XCTAssertEqual(scoped.fieldValues["action"], ["--version"])
  }

  func testReportAndNotificationCompareEqualOnlyWithIdenticalArguments() throws {
    let legacy = try DeclarativeAction(
      kind: .report, key: "status", argument: 0, amount: 1, value: .string("lamp"))
    let decoded = try JSONDecoder().decode(
      DeclarativeAction.self, from: JSONEncoder().encode(legacy))
    XCTAssertEqual(decoded.kind, .notification)
    XCTAssertEqual(decoded, legacy)
    for other in [
      try DeclarativeAction(
        kind: .get, key: "status", argument: 0, amount: 1, value: .string("lamp")),
      try DeclarativeAction(
        kind: .notification, key: "other", argument: 0, amount: 1, value: .string("lamp")),
      try DeclarativeAction(
        kind: .notification, key: "status", argument: 1, amount: 1, value: .string("lamp")),
      try DeclarativeAction(
        kind: .notification, key: "status", argument: 0, amount: 2, value: .string("lamp")),
      try DeclarativeAction(
        kind: .notification, key: "status", argument: 0, amount: 1, value: .string("other")),
    ] {
      XCTAssertNotEqual(legacy, other)
    }
  }
}
