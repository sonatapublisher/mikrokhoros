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

  private func temporaryRoot(_ label: String) -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(
      "mikrokhoros-messenger-\(label)-\(UUID().uuidString)",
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

  func testMessengerDeclaresThreeRegionHumanUsingSurface() throws {
    let manifest = try FirstPartyPackageCatalog.manifest(named: "messenger")
    let management = manifest.management

    XCTAssertTrue(management.fields.isEmpty)
    XCTAssertEqual(
      management.actions.map(\.id),
      ["thread-create", "send", "read", "acknowledge"]
    )
    XCTAssertTrue(management.actions.allSatisfy { $0.scope == .world })
    XCTAssertTrue(management.views.allSatisfy { $0.scope == .world })

    let send = try XCTUnwrap(management.actions.first { $0.id == "send" })
    XCTAssertEqual(send.parameters, ["contact", "thread", "message", "priority"])
    XCTAssertTrue(
      send.inputFields.contains { $0.id == "contact" && $0.control == .objectSelector }
    )
    XCTAssertTrue(send.inputFields.contains { $0.id == "thread" && $0.control == .autocomplete })
    XCTAssertTrue(send.inputFields.contains { $0.id == "message" && $0.control == .longText })
    XCTAssertTrue(send.inputFields.contains { $0.id == "priority" && $0.control == .select })

    let read = try XCTUnwrap(management.actions.first { $0.id == "read" })
    XCTAssertFalse(read.mutating)
    let acknowledge = try XCTUnwrap(management.actions.first { $0.id == "acknowledge" })
    XCTAssertTrue(acknowledge.mutating)

    let presentation = try XCTUnwrap(management.presentation)
    XCTAssertEqual(presentation.regions.map(\.id), ["contacts", "threads", "conversation"])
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
      inputs: ["agent:agent-id", "thread-id", "hello", "none"],
      context: context,
      limits: .defaults
    )
    XCTAssertEqual(result, .object(["accepted": .bool(true)]))
    XCTAssertEqual(box.action?.objectID, objectID)
    XCTAssertEqual(box.action?.worldID, worldID)
    XCTAssertEqual(box.action?.actionID, FirstPartyPackageID.messengerSendOperation)
    XCTAssertEqual(box.action?.values["contact"], .string("agent:agent-id"))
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
    XCTAssertEqual(result.objectValue?["threads"]?.arrayValue?.count, 0)
    XCTAssertTrue(messenger.threads.isEmpty)
  }

  func testFirstRealInboundMessageCreatesCompatibilityThreadWithoutSyntheticBootstrap() throws {
    let messenger = try MessengerObject()

    XCTAssertTrue(messenger.threads.isEmpty)

    let message = try messenger.receive(
      "A real inbound message",
      id: String(repeating: "9", count: 32),
      sender: "human"
    )

    XCTAssertEqual(message.threadID, "#1")
    XCTAssertEqual(messenger.threads, [MessengerThread(id: "#1", title: "Messages")])
    XCTAssertEqual(messenger.messages, [message])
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

    let created = try runtime.createMessengerThread(
      using: messenger,
      contact: .agent(agent.hash),
      title: "Conversation with Sol"
    )

    let read = try runtime.runWorldManagementAction(
      objectID: messenger.hash,
      actionID: "read",
      inputs: ["agent:\(agent.hash)", created.id]
    )
    XCTAssertEqual(read.objectValue?["contact_id"], .string(agent.hash))
    XCTAssertEqual(read.objectValue?["thread_id"], .string(created.id))

    let threads = try runtime.renderWorldManagementView(
      objectID: messenger.hash,
      viewID: "threads",
      enteredValues: ["contact": .string("agent:\(agent.hash)")]
    )
    XCTAssertEqual(threads.objectValue?["threads"]?.arrayValue?.count, 1)
    XCTAssertEqual(threads.objectValue?["contact_id"], .string(agent.hash))

    let conversation = try runtime.renderWorldManagementView(
      objectID: messenger.hash,
      viewID: "conversation",
      enteredValues: [
        "contact": .string("agent:\(agent.hash)"),
        "thread": .string(created.id),
      ]
    )
    XCTAssertEqual(conversation.objectValue?["messages"]?.arrayValue?.count, 0)

    // The native provider remains the agent-facing function surface. It is
    // intentionally not replaced by the human World Using contract.
    XCTAssertNotNil(try runtime.nativeManagementInterface(for: messenger))
  }

  func testContactsSeparateAgentsObjectsAndBroadcastsFromThreads() throws {
    let root = temporaryRoot("contacts")
    defer { try? FileManager.default.removeItem(at: root) }
    let inventory = try inventory(at: root)
    _ = try inventory.ensureBuiltInSources()
    let runtime = try WorldRuntime(
      inventory: inventory,
      treasuryAuthority: testTreasuryAuthorityState,
      productRoot: root
    )
    let template = WorldTemplateService()
    let plan = try template.preflight(
      templateID: "default-khoros",
      inventory: inventory,
      runtime: runtime
    )
    _ = try template.apply(plan, inventory: inventory, runtime: runtime)

    let sol = try runtime.createAgent(name: "Sol")
    _ = try runtime.addAgent(sol)
    let messenger = try runtime.harness.messenger(for: sol)
    let athena = try runtime.defaultKhorosFacility(.athena)
    XCTAssertEqual(
      messenger.threads.first(where: { $0.id == "#athena" })?.contact,
      .object(athena.hash)
    )
    XCTAssertFalse(messenger.messages.filter { $0.threadID == "#athena" }.isEmpty)

    let host = try XCTUnwrap(runtime.humanUsingHostService(for: messenger))
    let contacts = try host.renderUsingView(
      ObjectHumanUsingViewRequest(
        worldID: runtime.harness.world.hash,
        objectID: messenger.hash,
        viewID: FirstPartyPackageID.messengerContactsViewOperation
      )
    )
    let rows = try XCTUnwrap(contacts.objectValue?["contacts"]?.arrayValue)
    XCTAssertTrue(
      rows.contains {
        $0.objectValue?["kind"] == .string("agent")
          && $0.objectValue?["id"] == .string(sol.hash)
      })
    XCTAssertTrue(
      rows.contains {
        $0.objectValue?["kind"] == .string("object")
          && $0.objectValue?["id"] == .string(athena.hash)
      })

    for contact in [MessengerContact.agent(sol.hash), .object(athena.hash)] {
      let threads = try host.renderUsingView(
        ObjectHumanUsingViewRequest(
          worldID: runtime.harness.world.hash,
          objectID: messenger.hash,
          viewID: FirstPartyPackageID.messengerThreadsViewOperation,
          enteredValues: ["contact": .string(contact.selectionValue)]
        )
      )
      XCTAssertEqual(threads.objectValue?["threads"]?.arrayValue?.count, 0)
    }
  }

  func testMessengerContactSelectionScopesPersistentThreadsAndRejectsForeignConversation()
    throws
  {
    let root = temporaryRoot("contact-thread-scope")
    defer { try? FileManager.default.removeItem(at: root) }
    let inventory = try inventory(at: root)
    _ = try inventory.ensureBuiltInSources()
    let runtime = try WorldRuntime(
      inventory: inventory,
      treasuryAuthority: testTreasuryAuthorityState,
      productRoot: root
    )
    let template = WorldTemplateService()
    let plan = try template.preflight(
      templateID: "default-khoros",
      inventory: inventory,
      runtime: runtime
    )
    _ = try template.apply(plan, inventory: inventory, runtime: runtime)

    let operatorAgent = try runtime.createAgent(name: "Operator")
    _ = try runtime.addAgent(operatorAgent)
    let sol = try runtime.createAgent(name: "Sol")
    _ = try runtime.addAgent(sol)
    let messenger = try runtime.harness.messenger(for: operatorAgent)
    let athena = try runtime.defaultKhorosFacility(.athena)
    let worldID = runtime.harness.world.hash
    let solContact = MessengerContact.agent(sol.hash)
    let athenaContact = MessengerContact.object(athena.hash)

    let solThread = try runtime.createMessengerThread(
      using: messenger,
      contact: solContact,
      title: "Sol only"
    )
    _ = try runtime.sendHumanMessengerMessage(
      using: messenger,
      contact: solContact,
      threadID: solThread.id,
      body: "A message for Sol",
      priority: nil
    )
    _ = try runtime.createMessengerThread(
      using: messenger,
      contact: athenaContact,
      title: "Athena first"
    )
    let athenaThread = try runtime.createMessengerThread(
      using: messenger,
      contact: athenaContact,
      title: "Athena second"
    )
    _ = try runtime.sendHumanMessengerMessage(
      using: messenger,
      contact: athenaContact,
      threadID: athenaThread.id,
      body: "A message for Athena",
      priority: nil
    )

    let host = try XCTUnwrap(runtime.humanUsingHostService(for: messenger))
    let contacts = try host.renderUsingView(
      ObjectHumanUsingViewRequest(
        worldID: worldID,
        objectID: messenger.hash,
        viewID: FirstPartyPackageID.messengerContactsViewOperation
      )
    )
    let contactRows = try XCTUnwrap(contacts.objectValue?["contacts"]?.arrayValue)
    XCTAssertTrue(
      contactRows.contains {
        $0.objectValue?["kind"] == .string("agent")
          && $0.objectValue?["id"] == .string(operatorAgent.hash)
      }
    )
    XCTAssertTrue(
      contactRows.contains {
        $0.objectValue?["kind"] == .string("agent")
          && $0.objectValue?["id"] == .string(sol.hash)
      }
    )
    XCTAssertTrue(
      contactRows.contains {
        $0.objectValue?["kind"] == .string("object")
          && $0.objectValue?["id"] == .string(athena.hash)
      }
    )

    let contactOptions = try host.resolveManagementOptions(
      ObjectManagementOptionRequest(
        worldID: worldID,
        objectID: messenger.hash,
        actionID: "send",
        fieldID: "contact"
      )
    )
    XCTAssertTrue(contactOptions.contains { $0.value == solContact.selectionValue })
    XCTAssertTrue(contactOptions.contains { $0.value == athenaContact.selectionValue })

    let solThreads = try host.renderUsingView(
      ObjectHumanUsingViewRequest(
        worldID: worldID,
        objectID: messenger.hash,
        viewID: FirstPartyPackageID.messengerThreadsViewOperation,
        enteredValues: ["contact": .string(solContact.selectionValue)]
      )
    )
    let solThreadRows = try XCTUnwrap(solThreads.objectValue?["threads"]?.arrayValue)
    XCTAssertEqual(solThreads.objectValue?["contact_id"], .string(sol.hash))
    XCTAssertEqual(solThreads.objectValue?["contact_kind"], .string("agent"))
    XCTAssertEqual(solThreadRows.map { $0.objectValue?["title"] }, [.string("Sol only")])
    XCTAssertTrue(
      solThreadRows.allSatisfy {
        $0.objectValue?["resolved_values"]?.objectValue?["contact"]
          == .string(solContact.selectionValue)
      }
    )

    let solThreadOptions = try host.resolveManagementOptions(
      ObjectManagementOptionRequest(
        worldID: worldID,
        objectID: messenger.hash,
        actionID: "send",
        fieldID: "thread",
        enteredValues: ["contact": .string(solContact.selectionValue)]
      )
    )
    XCTAssertEqual(solThreadOptions.map(\.value), [solThread.id])

    let athenaThreads = try host.renderUsingView(
      ObjectHumanUsingViewRequest(
        worldID: worldID,
        objectID: messenger.hash,
        viewID: FirstPartyPackageID.messengerThreadsViewOperation,
        enteredValues: ["contact": .string(athenaContact.selectionValue)]
      )
    )
    let athenaThreadRows = try XCTUnwrap(athenaThreads.objectValue?["threads"]?.arrayValue)
    XCTAssertEqual(athenaThreads.objectValue?["contact_id"], .string(athena.hash))
    XCTAssertEqual(athenaThreads.objectValue?["contact_kind"], .string("object"))
    XCTAssertEqual(
      athenaThreadRows.map { $0.objectValue?["title"] },
      [.string("Athena first"), .string("Athena second")]
    )
    XCTAssertFalse(
      athenaThreadRows.contains { $0.objectValue?["title"] == .string("Sol only") }
    )

    let athenaThreadOptions = try host.resolveManagementOptions(
      ObjectManagementOptionRequest(
        worldID: worldID,
        objectID: messenger.hash,
        actionID: "send",
        fieldID: "thread",
        enteredValues: ["contact": .string(athenaContact.selectionValue)]
      )
    )
    XCTAssertEqual(athenaThreadOptions.map(\.value), ["#1", athenaThread.id])

    let conversation = try host.renderUsingView(
      ObjectHumanUsingViewRequest(
        worldID: worldID,
        objectID: messenger.hash,
        viewID: FirstPartyPackageID.messengerConversationViewOperation,
        enteredValues: [
          "contact": .string(athenaContact.selectionValue),
          "thread": .string(athenaThread.id),
        ]
      )
    )
    XCTAssertEqual(conversation.objectValue?["contact_id"], .string(athena.hash))
    XCTAssertEqual(conversation.objectValue?["messages"]?.arrayValue?.count, 1)
    XCTAssertEqual(
      conversation.objectValue?["messages"]?.arrayValue?.first?.objectValue?["body"],
      .string("A message for Athena")
    )

    let foreignConversation = try ObjectHumanUsingActionRequest(
      worldID: worldID,
      objectID: messenger.hash,
      actionID: FirstPartyPackageID.messengerReadOperation,
      values: [
        "contact": .string(solContact.selectionValue),
        "thread": .string(athenaThread.id),
      ]
    )
    XCTAssertThrowsError(try host.performUsingAction(foreignConversation)) { error in
      guard let runtimeError = error as? MikroKhorosError else {
        return XCTFail("expected a typed Messenger rejection, got (error)")
      }
      guard case .runtime(let issue) = runtimeError else {
        return XCTFail("expected a runtime Messenger rejection, got (runtimeError)")
      }
      XCTAssertEqual(issue.code, "object.human_using_thread_not_found")
    }
  }

  func testObjectContactConversationPersistsAndRejectsForgedAgentBinding() throws {
    let runtime = try testWorldRuntime()
    let sol = try runtime.createAgent(name: "Sol")
    _ = try runtime.addAgent(sol)
    let messenger = try runtime.harness.messenger(for: sol)
    let eye = try XCTUnwrap(sol.primaryHeldObject as? EyeObject)
    let eyeContact = MessengerContact.object(eye.hash)
    let thread = try runtime.createMessengerThread(
      using: messenger,
      contact: eyeContact,
      title: "Eye observations"
    )
    let message = try runtime.sendHumanMessengerMessage(
      using: messenger,
      contact: eyeContact,
      threadID: thread.id,
      body: "Record what this exact Eye sees.",
      priority: nil
    )
    XCTAssertTrue(message.isRead)
    XCTAssertEqual(messenger.threads(for: eyeContact).map(\.id), [thread.id])

    let restored = try testWorldRuntime(document: runtime.document)
    let restoredSol = try restored.harness.resolveAgent(sol.hash)
    let restoredMessenger = try restored.harness.messenger(for: restoredSol)
    XCTAssertEqual(restoredMessenger.threads(for: eyeContact).map(\.id), [thread.id])
    XCTAssertEqual(restoredMessenger.messages.first(where: { $0.id == message.id }), message)

    let other = try runtime.createAgent(name: "Other")
    _ = try runtime.addAgent(other)
    var forged = runtime.document
    forged.events.append(
      .messengerThreadCreated(
        messengerID: messenger.hash,
        threadID: "#forged",
        title: "Forged",
        contact: .agent(other.hash)
      )
    )
    XCTAssertThrowsError(try testWorldRuntime(document: forged))
  }

  func testObjectContactReplayRejectsForgedHumanTranscriptMetadata() throws {
    let runtime = try testWorldRuntime()
    let sol = try runtime.createAgent(name: "Sol")
    _ = try runtime.addAgent(sol)
    let messenger = try runtime.harness.messenger(for: sol)
    let eye = try XCTUnwrap(sol.primaryHeldObject as? EyeObject)
    let contact = MessengerContact.object(eye.hash)
    let thread = try runtime.createMessengerThread(
      using: messenger,
      contact: contact,
      title: "Eye observations"
    )

    let forgedMessages = [
      MessengerMessage(
        id: String(repeating: "a", count: 32),
        threadID: thread.id,
        sender: "Athena",
        body: "forged sender",
        isRead: true
      ),
      MessengerMessage(
        id: String(repeating: "b", count: 32),
        threadID: thread.id,
        sender: "human",
        senderAgentID: sol.hash,
        body: "forged agent binding",
        isRead: true
      ),
      MessengerMessage(
        id: String(repeating: "c", count: 32),
        threadID: thread.id,
        sender: "human",
        body: "forged unread transcript",
        isRead: false
      ),
    ]

    for message in forgedMessages {
      var forged = runtime.document
      forged.events.append(
        .messengerMessageRecorded(messengerID: messenger.hash, message: message)
      )
      XCTAssertThrowsError(try testWorldRuntime(document: forged))
    }
  }

  func testLegacyHumanMessageReplaysIntoItsExactAgentContact() throws {
    let runtime = try testWorldRuntime()
    let sol = try runtime.createAgent(name: "Sol")
    _ = try runtime.addAgent(sol)
    let messageID = String(repeating: "d", count: 32)
    var document = runtime.document
    document.events.append(
      .humanMessage(
        agentID: sol.hash,
        id: messageID,
        body: "A legacy human-directed message",
        sender: sol.name,
        senderAgentID: sol.hash,
        threadID: "#1",
        priority: nil,
        timestamp: Date(timeIntervalSince1970: 1_725_000_000)
      )
    )

    let restored = try testWorldRuntime(document: document)
    let restoredSol = try restored.harness.resolveAgent(sol.hash)
    let messenger = try restored.harness.messenger(for: restoredSol)
    XCTAssertEqual(
      messenger.threads.first(where: { $0.id == "#1" })?.contact,
      .agent(sol.hash)
    )
    XCTAssertEqual(
      messenger.messages.first(where: { $0.id == messageID })?.senderAgentID,
      sol.hash
    )
  }

  func testReplayRejectsAthenaAcknowledgementAndDuplicateMessengerDelivery() throws {
    let root = temporaryRoot("athena-replay-tamper")
    defer { try? FileManager.default.removeItem(at: root) }
    let inventory = try inventory(at: root)
    _ = try inventory.ensureBuiltInSources()
    let runtime = try WorldRuntime(
      inventory: inventory,
      treasuryAuthority: testTreasuryAuthorityState,
      productRoot: root
    )
    let template = WorldTemplateService()
    let plan = try template.preflight(
      templateID: "default-khoros",
      inventory: inventory,
      runtime: runtime
    )
    _ = try template.apply(plan, inventory: inventory, runtime: runtime)
    let sol = try runtime.createAgent(name: "Sol")
    _ = try runtime.addAgent(sol)
    let messenger = try runtime.harness.messenger(for: sol)
    let athenaMessage = try XCTUnwrap(
      messenger.messages.first(where: { $0.threadID == "#athena" })
    )

    var forgedAcknowledgement = runtime.document
    forgedAcknowledgement.events.append(
      .messengerAcknowledged(
        messengerID: messenger.hash,
        messageID: athenaMessage.id
      )
    )
    XCTAssertThrowsError(
      try WorldRuntime(
        document: forgedAcknowledgement,
        inventory: inventory,
        treasuryAuthority: testTreasuryAuthorityState,
        productRoot: root
      )
    )

    let second = try runtime.createAgent(name: "Second")
    _ = try runtime.addAgent(second)
    let secondMessenger = try runtime.harness.messenger(for: second)
    let athena = try runtime.defaultKhorosFacility(.athena)
    let timestamp = Date(timeIntervalSince1970: 1_725_000_001)
    var forgedDelivery = runtime.document
    forgedDelivery.events.append(
      .athenaNoticeFrom(
        athenaID: athena.hash,
        deliveries: [
          AthenaNoticeDelivery(
            messengerID: messenger.hash,
            messageID: String(repeating: "e", count: 32),
            body: "forged duplicate target",
            timestamp: timestamp
          ),
          AthenaNoticeDelivery(
            messengerID: messenger.hash,
            messageID: String(repeating: "f", count: 32),
            body: "forged duplicate target",
            timestamp: timestamp
          ),
        ]
      )
    )
    XCTAssertNotEqual(messenger.hash, secondMessenger.hash)
    XCTAssertThrowsError(
      try WorldRuntime(
        document: forgedDelivery,
        inventory: inventory,
        treasuryAuthority: testTreasuryAuthorityState,
        productRoot: root
      )
    )
  }

  func testExactLegacyMessengerArtifactUpgradesOneGeneralSourceWithoutCollision() throws {
    let root = temporaryRoot("legacy-bootstrap")
    defer { try? FileManager.default.removeItem(at: root) }
    let packages = root.appendingPathComponent("packages", isDirectory: true)
    try FileManager.default.createDirectory(at: packages, withIntermediateDirectories: true)
    let legacyManifest = try FirstPartyPackageCatalog.legacyMessengerV1Manifest()
    let legacyData = try FirstPartyPackageCatalog.legacyMessengerV1Data()
    let legacyHash = try FirstPartyPackageCatalog.legacyMessengerV1ContentHash()
    XCTAssertEqual(
      legacyHash,
      "a8dc31061a659f9417cfa46aab2de27d274bcce8358a05bc29dfab8dd4bb1ce7"
    )
    try legacyData.write(
      to: packages.appendingPathComponent("\(legacyHash).json"),
      options: .atomic
    )
    let sourceID = FirstPartyPackageCatalog.builtInSourceID(
      for: FirstPartyPackageID.messenger
    )
    let document = InventoryDocument(
      packages: [
        InstalledObjectPackage(
          manifest: legacyManifest,
          contentHash: legacyHash,
          installedAt: Date(timeIntervalSince1970: 1_725_000_000)
        )
      ],
      objects: [
        InventoryObjectRecord(
          id: sourceID,
          name: "Messenger",
          packageID: FirstPartyPackageID.messenger,
          packageVersion: "1.0.0",
          packageHash: legacyHash,
          revision: 7
        )
      ]
    )
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(document).write(
      to: root.appendingPathComponent("inventory.json"),
      options: .atomic
    )

    let store = try inventory(at: root)
    let runtime = try WorldRuntime(
      inventory: store,
      treasuryAuthority: testTreasuryAuthorityState,
      productRoot: root
    )
    let legacyDeployment = try runtime.deployInventoryObject(
      sourceID,
      at: Coordinate(x: 3, y: 3)
    )
    let legacyInterface = try runtime.worldManagementInterface(
      for: legacyDeployment.snapshot.objectID
    )
    let legacyContract = try XCTUnwrap(legacyInterface.objectValue?["object"]?.objectValue)
    XCTAssertTrue(
      legacyContract["views"]?.arrayValue?.contains {
        $0.objectValue?["id"] == .string("contacts")
      } == true
    )
    XCTAssertTrue(
      legacyContract["actions"]?.arrayValue?.contains {
        $0.objectValue?["id"] == .string("thread-create")
      } == true
    )

    _ = try store.ensureBuiltInSources()
    let messengerSources = store.generalObjects().filter {
      $0.packageID == FirstPartyPackageID.messenger
    }
    XCTAssertEqual(messengerSources.count, 1)
    XCTAssertEqual(messengerSources.first?.id, sourceID)
    XCTAssertEqual(messengerSources.first?.packageVersion, "1.1.0")
    XCTAssertEqual(messengerSources.first?.revision, 8)
    XCTAssertTrue(
      store.document.packages.contains {
        $0.manifest == legacyManifest && $0.contentHash == legacyHash
      })
    XCTAssertTrue(
      store.document.packages.contains {
        $0.manifest.id == FirstPartyPackageID.messenger && $0.manifest.version == "1.1.0"
      })
    let retainedLegacyForks = try store.forks(of: sourceID, in: runtime.harness.world.hash)
    XCTAssertTrue(
      retainedLegacyForks.contains {
        $0.packageVersion == "1.0.0" && $0.packageHash == legacyHash
      })
  }

  func testLegacyMessengerWithScopeMoveAuditKeepsHistoricalArtifactAndAvoidsDuplicateSource()
    throws
  {
    let root = temporaryRoot("legacy-audit-bootstrap")
    defer { try? FileManager.default.removeItem(at: root) }
    let packages = root.appendingPathComponent("packages", isDirectory: true)
    try FileManager.default.createDirectory(at: packages, withIntermediateDirectories: true)
    let legacyManifest = try FirstPartyPackageCatalog.legacyMessengerV1Manifest()
    let legacyData = try FirstPartyPackageCatalog.legacyMessengerV1Data()
    let legacyHash = try FirstPartyPackageCatalog.legacyMessengerV1ContentHash()
    try legacyData.write(
      to: packages.appendingPathComponent("\(legacyHash).json"),
      options: .atomic
    )
    let sourceID = FirstPartyPackageCatalog.builtInSourceID(
      for: FirstPartyPackageID.messenger
    )
    var legacySource = InventoryObjectRecord(
      id: sourceID,
      name: "Messenger",
      packageID: FirstPartyPackageID.messenger,
      packageVersion: "1.0.0",
      packageHash: legacyHash,
      revision: 7
    )
    let audit = InventoryScopeMoveAudit(
      id: String(repeating: "a", count: 32),
      from: .world(String(repeating: "b", count: 32)),
      to: .general,
      sourceRevision: 7,
      packageID: FirstPartyPackageID.messenger,
      packageVersion: "1.0.0",
      packageHash: legacyHash
    )
    legacySource.scopeMoveHistory = [audit]
    let document = InventoryDocument(
      packages: [
        InstalledObjectPackage(
          manifest: legacyManifest,
          contentHash: legacyHash,
          installedAt: Date(timeIntervalSince1970: 1_725_000_000)
        )
      ],
      objects: [legacySource]
    )
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(document).write(
      to: root.appendingPathComponent("inventory.json"),
      options: .atomic
    )

    let store = try inventory(at: root)
    _ = try store.ensureBuiltInSources()
    let messengerSources = store.generalObjects().filter {
      $0.packageID == FirstPartyPackageID.messenger
    }
    XCTAssertEqual(messengerSources.count, 1)
    XCTAssertEqual(messengerSources.first?.id, sourceID)
    XCTAssertEqual(messengerSources.first?.packageVersion, "1.0.0")
    XCTAssertEqual(messengerSources.first?.packageHash, legacyHash)
    XCTAssertEqual(messengerSources.first?.revision, 7)
    XCTAssertEqual(messengerSources.first?.scopeMoveHistory, [audit])
    XCTAssertTrue(
      store.document.packages.contains {
        $0.manifest.id == FirstPartyPackageID.messenger && $0.manifest.version == "1.1.0"
      })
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
