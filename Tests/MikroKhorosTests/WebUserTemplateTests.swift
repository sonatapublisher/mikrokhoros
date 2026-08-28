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
import MikroKhorosWeb
import XCTest

final class WebUserTemplateTests: XCTestCase {
  func testCapturePreviewAndCreateUseTheBoundedProductService() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "mikrokhoros-web-user-template-\(UUID().uuidString)",
      isDirectory: true
    )
    defer { try? FileManager.default.removeItem(at: root) }

    let layout = ProductLayout(canonicalRoot: root)
    let router = KhorosWebRouter(projection: WorldProjectionService(layout: layout))
    router.setEndpoint(port: 43_261)
    let worldResponse = router.route(
      request(
        port: 43_261,
        path: "/api/v1/worlds",
        body: Data(#"{"name":"Template source","templateID":null}"#.utf8)
      )
    )
    XCTAssertEqual(worldResponse.statusCode, 201)
    let world = try jsonObject(worldResponse)
    let worldID = try XCTUnwrap(world["id"] as? String)
    XCTAssertEqual(world["templateID"] as? String, nil)

    let bodyJSON =
      #"{"display_name":"My template","summary":"A captured World","template_id":"my-template","version":"1.0.0","world_id":"\#(worldID)"}"#
    let body = Data(bodyJSON.utf8)
    let preview = router.route(
      request(port: 43_261, path: "/api/v1/templates/preview", body: body)
    )
    XCTAssertEqual(preview.statusCode, 200)
    let previewJSON = try jsonObject(preview)
    XCTAssertEqual(previewJSON["state"] as? String, "preview")
    XCTAssertEqual(previewJSON["world_id"] as? String, worldID)
    XCTAssertEqual(previewJSON["template_id"] as? String, "my-template")
    XCTAssertEqual(previewJSON["version"] as? String, "1.0.0")
    XCTAssertEqual(previewJSON["can_create"] as? Bool, true)
    XCTAssertEqual(previewJSON["included_object_count"] as? Int, 0)
    XCTAssertEqual(previewJSON["excluded_object_count"] as? Int, 0)
    XCTAssertNil(previewJSON["content_hash"])

    let created = router.route(
      request(port: 43_261, path: "/api/v1/templates", body: body)
    )
    XCTAssertEqual(created.statusCode, 201)
    let createdJSON = try jsonObject(created)
    XCTAssertEqual(createdJSON["state"] as? String, "created")
    let contentHash = try XCTUnwrap(createdJSON["content_hash"] as? String)
    XCTAssertEqual(contentHash.count, 64)
    XCTAssertTrue(contentHash.allSatisfy { $0.isHexDigit && $0.isLowercase || $0.isNumber })

    let templates = router.route(
      KhorosWebRequest(
        method: "GET",
        uri: "/api/v1/templates",
        headers: ["host": ["127.0.0.1:43261"]]
      )
    )
    XCTAssertEqual(templates.statusCode, 200)
    let templatesJSON = try jsonObject(templates)
    let rows = try XCTUnwrap(templatesJSON["templates"] as? [[String: Any]])
    let row = try XCTUnwrap(rows.first { $0["id"] as? String == "my-template" })
    XCTAssertEqual(row["version"] as? String, "1.0.0")
    XCTAssertEqual(row["contentHash"] as? String, contentHash)
    XCTAssertEqual(row["origin"] as? String, "user")
    XCTAssertEqual(row["isBuiltIn"] as? Bool, false)

    let unknownJSON =
      #"{"display_name":"My template","summary":"","template_id":"my-template","version":"1.0.0","world_id":"\#(worldID)","unexpected":true}"#
    let unknown = router.route(
      request(
        port: 43_261,
        path: "/api/v1/templates/preview",
        body: Data(unknownJSON.utf8)
      )
    )
    XCTAssertEqual(unknown.statusCode, 400)
  }

  func testTemplateAndWorldCreationAssetsExposeCanonicalControls() throws {
    let assets = WebAssetStore()
    let markup = try XCTUnwrap(
      String(data: try XCTUnwrap(assets.asset(for: "/")).data, encoding: .utf8)
    )
    XCTAssertTrue(markup.contains("Create new template"))
    XCTAssertTrue(markup.contains("id=\"worldTemplateChoiceTrigger\""))
    XCTAssertTrue(markup.contains("default-khoros"))
    XCTAssertTrue(markup.contains("Empty"))

    let script = try XCTUnwrap(
      String(data: try XCTUnwrap(assets.asset(for: "/app.js")).data, encoding: .utf8)
    )
    for text in [
      "function openTemplateCreateDialog",
      "function directWorldCreateButton",
      "directWorldCreateButton(\"Create World…\")",
      "openWorldCreateDialog(templateSelection, { returnFocus: button })",
      "id: \"default-khoros\"",
      "id: \"empty\"",
      "/api/v1/templates/preview",
      "/api/v1/templates",
      "Built-in",
      "My templates",
      "Object",
      "Definition",
      "Placement",
      "templateContentHash",
    ] {
      XCTAssertTrue(script.contains(text), text)
    }
    XCTAssertFalse(
      script.contains(
        "nativeActionButton(\"Create World…\", \"globe\", NATIVE_ACTION_CANDIDATES.createWorld"
      )
    )
  }

  func testTemplateDetailUsesHumanDefinitionLabelsNotPackageIdentity() throws {
    let script = try XCTUnwrap(
      String(data: try XCTUnwrap(WebAssetStore().asset(for: "/app.js")).data, encoding: .utf8)
    )

    XCTAssertTrue(
      script.contains("const definitionLabel = objectLabel;")
    )
    XCTAssertTrue(script.contains("function humanTemplateObjectLabel(value)"))
    XCTAssertFalse(script.contains("component.packageID"))
    XCTAssertFalse(script.contains("component.packageVersion"))
  }

  private func request(port: Int, path: String, body: Data) -> KhorosWebRequest {
    KhorosWebRequest(
      method: "POST",
      uri: path,
      headers: [
        "host": ["127.0.0.1:\(port)"],
        "origin": ["http://127.0.0.1:\(port)"],
        "content-type": ["application/json"],
      ],
      body: body
    )
  }

  private func jsonObject(_ response: KhorosWebResponse) throws -> [String: Any] {
    try XCTUnwrap(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
  }
}
