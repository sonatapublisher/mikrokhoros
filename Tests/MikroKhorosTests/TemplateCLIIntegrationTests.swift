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

@testable import MikroKhorosCLIKit

final class TemplateCLIIntegrationTests: XCTestCase {
  func testCreateTemplateCommandIsCanonicalAndUsesPreviewFields() throws {
    let definition = try XCTUnwrap(CommandCatalog.find(path: "world template create"))
    XCTAssertEqual(definition.kind, .worldTemplateCreate)
    XCTAssertTrue(definition.requiresSelectedWorld)
    XCTAssertTrue(definition.mayRequestForegroundInput)
    XCTAssertEqual(
      definition.fields.map(\.id),
      ["template-id", "name", "summary", "yes"]
    )
    XCTAssertTrue(definition.longDescription.contains("included"))
    XCTAssertTrue(definition.longDescription.contains("excluded"))
    XCTAssertTrue(CommandCatalog.canonical.contains { $0.kind == .worldTemplateCreate })

    let parsed = try CommandParser.parse([
      "world", "template", "create", "research", "--name", "Research",
      "--summary", "A saved World", "--yes",
    ])
    XCTAssertEqual(parsed.kind, .worldTemplateCreate)
    XCTAssertEqual(parsed.fieldValues["template-id"], ["research"])
    XCTAssertEqual(parsed.fieldValues["name"], ["Research"])
    XCTAssertEqual(parsed.fieldValues["summary"], ["A saved World"])
    XCTAssertEqual(parsed.fieldValues["yes"], ["true"])
  }

  func testWorldCreateKeepsEmptyAsExplicitParserSelectionAndDefaultAsGuidedChoice() throws {
    let definition = CommandCatalog.definition(for: .worldCreate)
    let template = try XCTUnwrap(definition.fields.first { $0.id == "template" })

    // Omitted template is intentionally absent from one-shot arguments. The
    // runner maps that absence to Empty for script compatibility.
    let omitted = try CommandParser.parse(["world", "create"])
    XCTAssertNil(omitted.fieldValues["template"])

    let empty = try CommandParser.parse(["world", "create", "--template", "empty"])
    XCTAssertEqual(empty.fieldValues["template"], ["empty"])
    XCTAssertEqual(template.defaultValue, nil)
    XCTAssertEqual(template.interactiveAliases.canonicalValue(for: "Empty"), "empty")
    XCTAssertEqual(
      template.interactiveAliases.displayValue(for: "default-khoros"),
      "default-khoros"
    )
  }

  func testCreateTemplatePrintsCompletePreviewAndPersistsImmutableRecord() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "mikrokhoros-template-cli-\(UUID().uuidString)",
      isDirectory: true
    )
    defer { try? FileManager.default.removeItem(at: root) }

    let layout = ProductLayout(canonicalRoot: root)
    let world = try WorldCreationService(layout: layout).createBareWorld(name: "Captured World")
    let transcript = await CommandExecutor.executeTranscript(
      arguments: [
        "--world", world.id,
        "world", "template", "create", "captured-world",
        "--name", "Captured World",
        "--summary", "A reusable empty World",
        "--yes",
      ],
      layout: layout,
      maximumOutputBytes: 32_768
    )

    XCTAssertEqual(transcript.exitStatus, 0, transcript.standardError)
    XCTAssertTrue(transcript.standardOutput.contains("template_preview:"))
    XCTAssertTrue(transcript.standardOutput.contains("included_object_count:"))
    XCTAssertTrue(transcript.standardOutput.contains("excluded_object_count:"))
    XCTAssertTrue(transcript.standardOutput.contains("can_create: true"))
    XCTAssertTrue(transcript.standardOutput.contains("immutable: true"))

    let service = PersistentWorldTemplateProductService(layout: layout)
    let choices = try service.choices(includeEmpty: true)
    let choice = try XCTUnwrap(
      choices.first {
        $0.id.rawValue == "captured-world" && $0.origin == .user
      }
    )
    XCTAssertEqual(choice.version.description, "1.0.0")
    guard
      case .user(let id, let version, let contentHash) = choice.selection,
      let version,
      let contentHash
    else {
      return XCTFail("the CLI-created template must expose an exact user selection")
    }
    let exactSelection = "\(id.rawValue)@\(version)#\(contentHash.rawValue)"
    let createdWorld = await CommandExecutor.executeTranscript(
      arguments: [
        "world", "create", "--name", "From Captured World",
        "--template", exactSelection, "--yes",
      ],
      layout: layout,
      maximumOutputBytes: 32_768
    )
    XCTAssertEqual(createdWorld.exitStatus, 0, createdWorld.standardError)
    XCTAssertTrue(
      createdWorld.standardOutput.contains("template: \"captured-world\""),
      createdWorld.standardOutput
    )
    XCTAssertTrue(
      createdWorld.standardOutput.contains("template_version: 1.0.0"),
      createdWorld.standardOutput
    )
    XCTAssertTrue(
      createdWorld.standardOutput.contains("template_content_hash: \(contentHash.rawValue)")
    )
    guard
      case .user(let definition) = try service.resolve(
        .user(id: id, version: version, contentHash: contentHash)
      )
    else {
      return XCTFail("the exact user selection did not resolve")
    }
    XCTAssertEqual(definition.version, version)
    XCTAssertEqual(definition.contentHash, contentHash)
    XCTAssertEqual(definition.displayName, "Captured World")
  }
}
