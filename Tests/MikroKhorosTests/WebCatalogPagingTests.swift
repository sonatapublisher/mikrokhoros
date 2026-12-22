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
import MikroKhorosDomain
import MikroKhorosServices
import MikroKhorosTemplates
import MikroKhorosWeb
import XCTest

@testable import MikroKhorosCLIKit

final class WebCatalogPagingTests: XCTestCase {
  private func layout() throws -> ProductLayout {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("web-catalog-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    return ProductLayout(canonicalRoot: root)
  }

  private func route(_ router: KhorosWebRouter, _ uri: String, body: String? = nil)
    -> KhorosWebResponse
  {
    router.route(
      KhorosWebRequest(
        method: body == nil ? "GET" : "POST", uri: uri,
        headers: [
          "host": ["127.0.0.1:43261"], "origin": ["http://127.0.0.1:43261"],
          "content-type": ["application/json"],
        ],
        body: Data((body ?? "").utf8)
      ))
  }

  func testFirstAgentPastDefaultLimitIsReachableByOffsetExactIdentityAndSearch() throws {
    let layout = try layout()
    let store = try AgentStore(
      url: layout.agentURL, maximumBytes: RuntimeLimits.defaults.maximumAgentStoreBytes)
    for index in 0...256 {
      _ = try store.create(name: "Study \(index) sample", maximumActionsPerResponse: 4)
    }
    try store.save()
    let target = try XCTUnwrap(store.allAgents().last)
    let service = WebProjectionService(layout: layout)
    let first = try service.agents()
    XCTAssertEqual(first.count, 257)
    XCTAssertEqual(first.agents.count, 256)
    XCTAssertEqual(first.page?.nextOffset, 256)
    XCTAssertNil(first.page?.previousOffset)
    let after = try service.agents(request: .init(offset: 256))
    XCTAssertEqual(after.agents.map(\.id), [target.id])
    XCTAssertEqual(after.page?.previousOffset, 0)
    XCTAssertNil(after.page?.nextOffset)
    XCTAssertEqual(try service.agents(request: .init(focus: target.id)), after)
    let router = KhorosWebRouter(projection: WorldProjectionService(layout: layout))
    router.setEndpoint(port: 43_261)
    let query = target.name.uppercased().replacingOccurrences(of: " ", with: "%20")
    let filtered = route(router, "/api/v1/agents?q=\(query)&limit=1")
    XCTAssertEqual(filtered.statusCode, 200)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let result = try decoder.decode(NativeAgentManagerSnapshot.self, from: filtered.body)
    XCTAssertEqual(result.count, 257)
    XCTAssertEqual(result.page?.total, 1)
    XCTAssertEqual(result.agents.map(\.id), [target.id])
    for bad in [
      "offset=-1", "offset=3&offset=2", "offset=01", "limit=0", "limit=1025",
      "limit=99999999999999999999999", "focus=invalid", "focus=\(target.id)&offset=0",
      "partOffset=2", "q=%00", "q=" + String(repeating: "a", count: 129), "extra=yes",
    ] {
      XCTAssertEqual(route(router, "/api/v1/agents?\(bad)").statusCode, 400, bad)
    }
    XCTAssertEqual(route(router, "/api/v1/settings?limit=1").statusCode, 400)
    XCTAssertEqual(route(router, "/api/v1/inventory?partOffset=1").statusCode, 400)
    XCTAssertEqual(route(router, "/api/v1/templates?profile=\(target.id)").statusCode, 400)
  }

  func testWorldAddAgentCanSelectBeyondTheFirstPageWithoutWideningTheWriteBody() throws {
    let layout = try layout()
    let world = try WorldCreationService(layout: layout).createBareWorld(name: "Study")
    let store = try AgentStore(url: layout.agentURL)
    for index in 0...256 {
      _ = try store.create(name: "Candidate \(index)", maximumActionsPerResponse: 4)
    }
    try store.save()
    let target = try XCTUnwrap(store.allAgents().last)
    let router = KhorosWebRouter(projection: WorldProjectionService(layout: layout))
    router.setEndpoint(port: 43_261)
    let path = "/api/v1/world-agents?world=\(world.id)"
    func read(_ suffix: String) throws -> [String: Any] {
      let response = route(router, path + suffix)
      XCTAssertEqual(response.statusCode, 200)
      return try XCTUnwrap(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
    }
    let first = try read("")
    XCTAssertEqual((first["agents"] as? [Any])?.count, 256)
    XCTAssertEqual((first["page"] as? [String: Int])?["nextOffset"], 256)
    let last = try read("&offset=256")
    XCTAssertEqual(
      (last["agents"] as? [[String: Any]])?.compactMap { $0["id"] as? String }, [target.id])
    XCTAssertEqual((last["page"] as? [String: Int])?["previousOffset"], 0)
    for bad in ["offset=-1", "offset=0&offset=0", "offset=00", "offset=1&extra=1", "offset="] {
      XCTAssertEqual(route(router, path + "&" + bad).statusCode, 400)
    }
    let fields =
      #""worldID":"\#(world.id)","agentID":"\#(target.id)","x":0,"y":0,"autoAdapt":false"#
    let post = "/api/v1/world-agents"
    XCTAssertEqual(route(router, post, body: "{" + fields + ",\"offset\":256}").statusCode, 400)
    XCTAssertEqual(route(router, post, body: "{" + fields + "}").statusCode, 201)
    XCTAssertEqual(
      try AgentStore(url: layout.agentURL).resolve(target.id).worldAssignment?.worldID, world.id)
  }

  func testLastUserTemplateAndPlacementAtProductionLimitsStayBoundToTheSameDefinition() throws {
    let layout = try layout()
    let store = try UserWorldTemplateStore(url: layout.templateStoreURL)
    // One shipped template plus 63 empty user layouts fill the first window.
    for index in 1...63 {
      try store.create(
        UserWorldTemplateDefinition(
          id: TemplateID("layout-\(index)"), displayName: "Layout \(index)", sources: [], nodes: []),
        persist: false)
    }
    let reference = ObjectDefinitionReference(
      id: ObjectDefinitionID("device"), version: SemanticVersion(major: 1, minor: 0, patch: 0),
      contentHash: ContentHash(String(repeating: "b", count: 64)))
    let source = try UserWorldTemplateSource(
      id: InventorySourceID("reading"), definition: reference, sourceRevision: 1, scope: .general)
    let nodes = try (0...128).map { index in
      try UserWorldTemplateNode(
        id: TemplateNodeID("node-\(index)"), parentID: index == 0 ? nil : TemplateNodeID("node-0"),
        sourceID: source.id, definition: reference,
        definitionNode: ObjectDefinitionNodeKey("part-\(index)"),
        spaceID: SpaceID("main"), coordinate: .init(x: index, y: 0),
        objectType: "device.object", title: "Part \(index)", subtitle: "Sensor")
    }
    let last = try UserWorldTemplateDefinition(
      id: TemplateID("study"), displayName: "Study", sources: [source], nodes: nodes)
    _ = try store.create(last, persist: true)
    let service = WebProjectionService(layout: layout)
    let first = try service.templates()
    XCTAssertEqual(first.count, 65)
    XCTAssertEqual(first.templates.count, 64)
    XCTAssertEqual(first.page?.nextOffset, 64)
    let next = try service.templates(request: .init(offset: 64))
    XCTAssertEqual(next.templates.map(\.id), [last.id.rawValue])
    XCTAssertEqual(next.templates.first?.placements.count, 128)
    XCTAssertEqual(next.templates.first?.partPage?.nextOffset, 128)
    let focus = "\(last.id.rawValue)@\(last.version)#\(last.contentHash.rawValue)"
    let tail = try service.templates(request: .init(focus: focus, partOffset: 128))
    XCTAssertEqual(tail.page?.offset, 64)
    let row = try XCTUnwrap(tail.templates.first)
    XCTAssertEqual(row.contentHash, last.contentHash.rawValue)
    XCTAssertEqual(row.partPage?.total, 129)
    XCTAssertEqual(row.placements.map(\.id), ["node-128"])
    XCTAssertEqual(row.placements.first?.parentID, "node-0")
    XCTAssertEqual(row.components.first?.ownedObjectKeys, ["node-128"])
  }

  func testInventoryAndTemplatePagesPreserveExactSourceAndComponentOwnership() async throws {
    let layout = try layout()
    let result = await CommandExecutor.executeTranscript(
      arguments: ["init"], layout: layout, maximumOutputBytes: 32_768)
    XCTAssertEqual(result.exitStatus, 0, result.standardError)
    let router = KhorosWebRouter(projection: WorldProjectionService(layout: layout))
    router.setEndpoint(port: 43_261)
    let newWorld = route(
      router, "/api/v1/worlds", body: #"{"name":"New source","templateID":null}"#)
    XCTAssertEqual(newWorld.statusCode, 201)
    let world = try XCTUnwrap(JSONSerialization.jsonObject(with: newWorld.body) as? [String: Any])
    let worldID = try XCTUnwrap(world["id"] as? String)
    let body =
      #"{"display_name":"Selected template","summary":"A capture","template_id":"selected-template","version":"1.0.0","world_id":"\#(worldID)"}"#
    XCTAssertEqual(route(router, "/api/v1/templates", body: body).statusCode, 201)

    let bounded = WebProjectionService(
      layout: layout, maximumSources: 1, maximumTemplates: 1, maximumComponents: 1)
    let full = WebProjectionService(layout: layout)
    let sources = try full.inventory().sources
    let first = try bounded.inventory()
    XCTAssertEqual(first.page?.total, sources.count)
    XCTAssertEqual(first.page?.nextOffset, 1)
    let last = try XCTUnwrap(sources.last)
    let focused = try bounded.inventory(request: .init(focus: last.id))
    XCTAssertEqual(focused.sources.map(\.id), [last.id])
    XCTAssertEqual(focused.page?.offset, sources.count - 1)
    let owner = try XCTUnwrap(sources.first { $0.composition.count > 1 })
    let child = try XCTUnwrap(
      bounded.inventory(request: .init(focus: owner.id, partOffset: 1)).sources.first)
    XCTAssertEqual(child.partPage?.total, owner.composition.count)
    XCTAssertEqual(child.composition, [owner.composition[1]])
    let catalog = try full.templates()
    let page = try bounded.templates()
    XCTAssertEqual(page.count, catalog.templates.count)
    XCTAssertEqual(page.page?.nextOffset, 1)
    let user = try XCTUnwrap(catalog.templates.first { $0.id == "selected-template" })
    let key = "\(user.id)@\(user.version)#\(user.contentHash)"
    let selected = try bounded.templates(request: .init(focus: key))
    XCTAssertEqual(selected.templates.map(\.id), [user.id])
    XCTAssertEqual(selected.page?.previousOffset, 0)
    let builtIn = try XCTUnwrap(catalog.templates.first { $0.isBuiltIn == true })
    XCTAssertGreaterThan(builtIn.placements.count, 1)
    var collected: [NativeTemplatePlacementRow] = []
    for index in builtIn.placements.indices {
      let part = try XCTUnwrap(
        bounded.templates(request: .init(focus: builtIn.id, partOffset: index)).templates.first)
      XCTAssertEqual(part.partPage?.total, builtIn.placements.count)
      XCTAssertEqual(part.components.map(\.key), [builtIn.placements[index].componentKey])
      collected.append(contentsOf: part.placements)
    }
    XCTAssertEqual(collected, builtIn.placements)
  }
}
