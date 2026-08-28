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

final class MessengerUsingTests: XCTestCase {
  private final class RequestBox: @unchecked Sendable {
    var action: ObjectHumanUsingActionRequest?
    var view: ObjectHumanUsingViewRequest?
    var legacy: ObjectHumanUsingOperationRequest?
  }

  func testMessengerDeclaresThreeRegionHumanUsingSurface() throws {
    let manifest = try FirstPartyPackageCatalog.manifest(named: "messenger")
    let management = manifest.management

    XCTAssertTrue(management.fields.isEmpty)
    XCTAssertEqual(
      management.actions.map(\.id),
      ["send", "read", "acknowledge"]
    )
    XCTAssertTrue(management.actions.allSatisfy { $0.scope == .world })
    XCTAssertTrue(management.views.allSatisfy { $0.scope == .world })

    let send = try XCTUnwrap(management.actions.first { $0.id == "send" })
    XCTAssertEqual(send.parameters, ["agent", "thread", "message", "priority"])
    XCTAssertTrue(send.inputFields.contains { $0.id == "agent" && $0.control == .objectSelector })
    XCTAssertTrue(send.inputFields.contains { $0.id == "thread" && $0.control == .autocomplete })
    XCTAssertTrue(send.inputFields.contains { $0.id == "message" && $0.control == .longText })
    XCTAssertTrue(send.inputFields.contains { $0.id == "priority" && $0.control == .select })

    let read = try XCTUnwrap(management.actions.first { $0.id == "read" })
    XCTAssertFalse(read.mutating)
    let acknowledge = try XCTUnwrap(management.actions.first { $0.id == "acknowledge" })
    XCTAssertTrue(acknowledge.mutating)

    let presentation = try XCTUnwrap(management.presentation)
    XCTAssertEqual(presentation.regions.map(\.id), ["agents", "threads", "conversation"])
    XCTAssertEqual(presentation.regions.map(\.role), [.context, .navigation, .detail])
    XCTAssertEqual(presentation.regions.last?.viewID, "conversation")
    XCTAssertEqual(presentation.regions.last?.actionID, "send")

    let roundTrip = try JSONDecoder().decode(
      ObjectPackageManifest.self,
      from: JSONEncoder().encode(manifest)
    )
    XCTAssertEqual(roundTrip.management.presentation, presentation)
    XCTAssertEqual(roundTrip.management.actions.map(\.id), management.actions.map(\.id))
  }

  func testMessengerAdapterUsesTypedExactObjectHostRequest() throws {
    let manifest = try FirstPartyPackageCatalog.manifest(named: "messenger")
    let action = try XCTUnwrap(manifest.management.actions.first { $0.id == "send" })
    let objectID = String(repeating: "a", count: 64)
    let object = try MessengerObject(
      origin: .package,
      lineage: ObjectLineage(
        packageID: FirstPartyPackageID.messenger,
        packageVersion: manifest.version,
        packageHash: String(repeating: "c", count: 64),
        inventoryObjectID: String(repeating: "d", count: 64),
        inventoryRevision: 1,
        deploymentID: String(repeating: "e", count: 64)
      ),
      hash: objectID
    )
    let harness = try Harness()
    try harness.place(object)
    let worldID = harness.world.hash
    let box = RequestBox()
    let host = ObjectHumanHostService(
      listGeneralObjects: { [] },
      forkAndInstall: { request in
        try ObjectForkAndInstallResult(
          generalObjectID: request.generalObjectID,
          forkedObjectID: String(repeating: "f", count: 64),
          installedObjectID: objectID,
          worldID: request.worldID
        )
      },
      performUsingAction: { request in
        box.action = request
        return .object(["accepted": .bool(true)])
      },
      renderUsingView: { request in
        box.view = request
        return .object(["rendered": .bool(true)])
      }
    )
    let context = try WorldObjectManagementContext(
      object: object,
      harness: harness,
      humanHost: host
    )

    let result = try FirstPartyObjectRuntimeAdapter().runWorldAction(
      action,
      inputs: ["agent-id", "thread-id", "hello", "none"],
      context: context,
      limits: .defaults
    )
    XCTAssertEqual(result, .object(["accepted": .bool(true)]))
    XCTAssertEqual(box.action?.objectID, objectID)
    XCTAssertEqual(box.action?.worldID, worldID)
    XCTAssertEqual(box.action?.actionID, FirstPartyPackageID.messengerSendOperation)
    XCTAssertEqual(box.action?.values["agent"], .string("agent-id"))
    XCTAssertEqual(box.action?.values["thread"], .string("thread-id"))
    XCTAssertEqual(box.action?.values["message"], .string("hello"))

    let view = try XCTUnwrap(manifest.management.views.first { $0.id == "conversation" })
    let viewResult = try FirstPartyObjectRuntimeAdapter().renderWorldView(
      view,
      context: context,
      limits: .defaults
    )
    XCTAssertEqual(viewResult, .object(["rendered": .bool(true)]))
    XCTAssertEqual(box.view?.objectID, objectID)
    XCTAssertEqual(box.view?.worldID, worldID)
    XCTAssertEqual(
      box.view?.viewID,
      FirstPartyPackageID.messengerConversationViewOperation
    )
  }

  func testGenesisMessengerIsPinnableAndGetsTheHumanUsingHost() throws {
    let runtime = try testWorldRuntime()
    let agent = try runtime.createAgent(name: "human-surface-agent")
    _ = try runtime.addAgent(agent)
    let messenger = try runtime.harness.messenger(for: agent)

    XCTAssertFalse(runtime.worldUsingObjects().contains { $0 === messenger })
    XCTAssertTrue(runtime.isPinnableWorldUsingObject(messenger))
    XCTAssertTrue(try runtime.exactPinnableWorldUsingObject(messenger.hash) === messenger)

    let host = try XCTUnwrap(runtime.humanUsingHostService(for: messenger))
    let view = try ObjectHumanUsingViewRequest(
      worldID: runtime.harness.world.hash,
      objectID: messenger.hash,
      viewID: FirstPartyPackageID.messengerThreadsViewOperation
    )
    let result = try host.renderUsingView(view)
    XCTAssertEqual(result.objectValue?["threads"]?.arrayValue?.count, 1)
    XCTAssertEqual(
      result.objectValue?["threads"]?.arrayValue?.first?.objectValue?["resolved_values"]?
        .objectValue?["agent"],
      .string(agent.hash)
    )
    XCTAssertEqual(
      result.objectValue?["threads"]?.arrayValue?.first?.objectValue?["resolved_values"]?
        .objectValue?["thread"],
      .string("#1")
    )
  }

  func testGenesisMessengerWorldRuntimeUsesTypedHumanInterfaceAndDispatch() throws {
    let runtime = try testWorldRuntime()
    let agent = try runtime.createAgent(name: "world-management-agent")
    _ = try runtime.addAgent(agent)
    let messenger = try runtime.harness.messenger(for: agent)

    let interface = try runtime.worldManagementInterface(for: messenger.hash)
    let contract = try XCTUnwrap(interface.objectValue?["object"]?.objectValue)
    XCTAssertNotNil(contract["presentation"]?.objectValue)
    XCTAssertTrue(
      contract["actions"]?.arrayValue?.contains {
        $0.objectValue?["id"] == .string("send")
      } == true
    )
    XCTAssertTrue(
      contract["views"]?.arrayValue?.contains {
        $0.objectValue?["id"] == .string("conversation")
      } == true
    )

    let read = try runtime.runWorldManagementAction(
      objectID: messenger.hash,
      actionID: "read",
      inputs: [agent.hash, "#1"]
    )
    XCTAssertEqual(read.objectValue?["agent_id"], .string(agent.hash))
    XCTAssertEqual(read.objectValue?["thread_id"], .string("#1"))
    XCTAssertNotNil(read.objectValue?["messages"]?.arrayValue)

    let threads = try runtime.renderWorldManagementView(
      objectID: messenger.hash,
      viewID: "threads",
      enteredValues: ["agent": .string(agent.hash)]
    )
    XCTAssertEqual(threads.objectValue?["threads"]?.arrayValue?.count, 1)
    XCTAssertEqual(threads.objectValue?["agent_id"], .string(agent.hash))
    XCTAssertEqual(
      threads.objectValue?["threads"]?.arrayValue?.first?.objectValue?["resolved_values"]?
        .objectValue?["agent"],
      .string(agent.hash)
    )

    let conversation = try runtime.renderWorldManagementView(
      objectID: messenger.hash,
      viewID: "conversation",
      enteredValues: [
        "agent": .string(agent.hash),
        "thread": .string("#1"),
      ]
    )
    XCTAssertEqual(conversation.objectValue?["agent_id"], .string(agent.hash))
    XCTAssertEqual(conversation.objectValue?["thread_id"], .string("#1"))
    XCTAssertNotNil(conversation.objectValue?["messages"]?.arrayValue)

    // The native provider remains the agent-facing function surface. It is
    // intentionally not replaced by the human World Using contract.
    XCTAssertNotNil(try runtime.nativeManagementInterface(for: messenger))
  }

  func testUsingRequestIdentityAndLargeIntegerCodecAreBackwardCompatible() throws {
    let objectID = String(repeating: "a", count: 64)
    let worldID = String(repeating: "b", count: 64)
    let box = RequestBox()
    let host = ObjectHumanHostService(
      listGeneralObjects: { [] },
      forkAndInstall: { _ in
        try ObjectForkAndInstallResult(
          generalObjectID: objectID,
          forkedObjectID: objectID,
          installedObjectID: objectID,
          worldID: worldID
        )
      },
      performUsingOperation: { request in
        box.legacy = request
        return .null
      }
    )
    let request = try ObjectHumanUsingActionRequest(
      worldID: worldID,
      objectID: objectID,
      actionID: "send",
      values: ["cap": ManagementValueCodec.encodeInteger(9_007_199_254_740_993)]
    )
    _ = try host.performUsingAction(request)
    XCTAssertEqual(box.legacy?.objectID, objectID)
    XCTAssertEqual(box.legacy?.operationID, "send")
    XCTAssertEqual(
      box.legacy?.payload.objectValue?["cap"],
      .string("9007199254740993")
    )

    let legacyLineage = try JSONSerialization.data(
      withJSONObject: [
        "packageID": "example.object",
        "packageVersion": "1.0.0",
        "packageHash": String(repeating: "c", count: 64),
        "inventoryObjectID": objectID,
        "inventoryRevision": 1,
        "deploymentID": String(repeating: "d", count: 64),
      ]
    )
    let decoded = try JSONDecoder().decode(ObjectLineage.self, from: legacyLineage)
    XCTAssertEqual(decoded.definitionID, "example.object")
    XCTAssertEqual(decoded.definitionNodeKey, "root")
    XCTAssertEqual(decoded.materializationOperationID, decoded.deploymentID)
    XCTAssertEqual(decoded.materializationReason, .deployment)
  }
}
