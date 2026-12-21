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

final class MessengerReplayIntegrityTests: XCTestCase {
  private func temporaryRoot(_ label: String) -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(
      "mikrokhoros-messenger-replay-\(label)-\(UUID().uuidString)",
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

  func testLegacyMessageReplayBindsTheExactAgentContact() throws {
    let runtime = try testWorldRuntime()
    let agent = try runtime.createAgent(name: "legacy-message-agent")
    _ = try runtime.addAgent(agent)
    let messenger = try runtime.harness.messenger(for: agent)
    let messageID = String(repeating: "a", count: 32)
    var document = runtime.document
    document.events.append(
      .message(
        messengerID: messenger.hash,
        id: messageID,
        body: "legacy message",
        sender: "human",
        senderAgentID: nil,
        threadID: "#legacy",
        priority: nil,
        timestamp: Date(timeIntervalSince1970: 1_725_000_100)
      )
    )

    let restored = try testWorldRuntime(document: document)
    let restoredAgent = try restored.harness.resolveAgent(agent.hash)
    let restoredMessenger = try restored.harness.messenger(for: restoredAgent)
    XCTAssertEqual(
      restoredMessenger.threads.first(where: { $0.id == "#legacy" })?.contact,
      .agent(agent.hash)
    )
  }

  func testReplayRejectsLegacyMessageInAnObjectContactThread() throws {
    let runtime = try testWorldRuntime()
    let agent = try runtime.createAgent(name: "legacy-object-contact-agent")
    _ = try runtime.addAgent(agent)
    let messenger = try runtime.harness.messenger(for: agent)
    let eye = try XCTUnwrap(agent.primaryHeldObject as? EyeObject)
    let contact = MessengerContact.object(eye.hash)
    let thread = try runtime.createMessengerThread(
      using: messenger,
      contact: contact,
      title: "Eye observations"
    )
    var forged = runtime.document
    forged.events.append(
      .message(
        messengerID: messenger.hash,
        id: String(repeating: "b", count: 32),
        body: "forged legacy delivery",
        sender: "human",
        senderAgentID: nil,
        threadID: thread.id,
        priority: nil,
        timestamp: Date(timeIntervalSince1970: 1_725_000_101)
      )
    )

    XCTAssertThrowsError(try testWorldRuntime(document: forged))
  }

  func testReplayRejectsEmptyObjectContactTranscript() throws {
    let runtime = try testWorldRuntime()
    let agent = try runtime.createAgent(name: "empty-object-transcript-agent")
    _ = try runtime.addAgent(agent)
    let messenger = try runtime.harness.messenger(for: agent)
    let eye = try XCTUnwrap(agent.primaryHeldObject as? EyeObject)
    let contact = MessengerContact.object(eye.hash)
    let thread = try runtime.createMessengerThread(
      using: messenger,
      contact: contact,
      title: "Eye observations"
    )
    var forged = runtime.document
    forged.events.append(
      .messengerMessageRecorded(
        messengerID: messenger.hash,
        message: MessengerMessage(
          id: String(repeating: "c", count: 32),
          threadID: thread.id,
          sender: "human",
          body: "",
          isRead: true
        )
      )
    )

    XCTAssertThrowsError(try testWorldRuntime(document: forged))
  }

  func testHumanConversationReceiptIsExactLiveAndReplayable() throws {
    let root = temporaryRoot("human-receipt")
    defer { try? FileManager.default.removeItem(at: root) }
    let inventoryStore = try inventory(at: root)
    _ = try inventoryStore.ensureBuiltInSources()
    let runtime = try WorldRuntime(
      inventory: inventoryStore,
      treasuryAuthority: testTreasuryAuthorityState,
      productRoot: root
    )
    let sol = try runtime.createAgent(name: "Sol")
    _ = try runtime.addAgent(sol)
    let messenger = try runtime.harness.messenger(for: sol)
    let message = try runtime.harness.sendMessage(
      from: sol,
      using: messenger,
      to: "human",
      threadID: "#1",
      body: "Please review this exact conversation."
    )
    let contact = MessengerContact.agent(sol.hash)
    let host = try XCTUnwrap(runtime.humanUsingHostService(for: messenger))

    let threads = try host.renderUsingView(
      ObjectHumanUsingViewRequest(
        worldID: runtime.harness.world.hash,
        objectID: messenger.hash,
        viewID: FirstPartyPackageID.messengerThreadsViewOperation,
        enteredValues: ["contact": .string(contact.selectionValue)]
      )
    )
    XCTAssertEqual(
      threads.objectValue?["threads"]?.arrayValue?.map { $0.objectValue?["id"] },
      [.string("#1")]
    )

    let conversation = try host.renderUsingView(
      ObjectHumanUsingViewRequest(
        worldID: runtime.harness.world.hash,
        objectID: messenger.hash,
        viewID: FirstPartyPackageID.messengerConversationViewOperation,
        enteredValues: [
          "contact": .string(contact.selectionValue),
          "thread": .string("#1"),
        ]
      )
    )
    let liveMessage = try XCTUnwrap(
      conversation.objectValue?["messages"]?.arrayValue?.first?.objectValue
    )
    XCTAssertEqual(liveMessage["id"], .string(message.id))
    XCTAssertEqual(liveMessage["body"], .string(message.body))
    XCTAssertEqual(liveMessage["read"], .bool(false))

    let receiptOptions = try host.resolveManagementOptions(
      ObjectManagementOptionRequest(
        worldID: runtime.harness.world.hash,
        objectID: messenger.hash,
        actionID: "acknowledge",
        fieldID: "message-id",
        enteredValues: ["contact": .string(contact.selectionValue)]
      )
    )
    XCTAssertEqual(receiptOptions.map(\.value), [message.id])

    let worldURL = root.appendingPathComponent("worlds", isDirectory: true)
      .appendingPathComponent("\(runtime.harness.world.hash).json", isDirectory: false)
    try inventoryStore.save(garbageCollectCredentials: false)
    try WorldStore.save(runtime.document, to: worldURL)

    let lock = try ProductStateLock(root: root)
    let acknowledgement = try runtime.runWorldManagementActionAtomically(
      objectID: messenger.hash,
      actionID: "acknowledge",
      inputs: [contact.selectionValue, message.id],
      whileHolding: lock
    )
    XCTAssertEqual(acknowledgement.objectValue?["acknowledged"], .bool(true))
    XCTAssertTrue(
      runtime.document.events.contains {
        if case .humanInboxAcknowledged(let agentID, let messageID) = $0 {
          return agentID == sol.hash && messageID == message.id
        }
        return false
      }
    )

    let reloadedInventory = try self.inventory(at: root)
    let restored = try WorldRuntime(
      document: WorldStore.load(from: worldURL),
      inventory: reloadedInventory,
      treasuryAuthority: testTreasuryAuthorityState,
      productRoot: root
    )
    let restoredSol = try restored.harness.resolveAgent(sol.hash)
    let restoredMessenger = try restored.harness.messenger(for: restoredSol)
    let restoredHost: ObjectHumanHostService = try XCTUnwrap(
      restored.humanUsingHostService(for: restoredMessenger)
    )
    let restoredConversation = try restoredHost.renderUsingView(
      ObjectHumanUsingViewRequest(
        worldID: restored.harness.world.hash,
        objectID: restoredMessenger.hash,
        viewID: FirstPartyPackageID.messengerConversationViewOperation,
        enteredValues: [
          "contact": .string(contact.selectionValue),
          "thread": .string("#1"),
        ]
      )
    )
    let restoredMessage = try XCTUnwrap(
      restoredConversation.objectValue?["messages"]?.arrayValue?.first?.objectValue
    )
    XCTAssertEqual(restoredMessage["id"], .string(message.id))
    XCTAssertEqual(restoredMessage["read"], .bool(true))
  }

  func testHumanReceiptCannotAcknowledgeHumanAuthoredAgentMessage() throws {
    let root = temporaryRoot("receipt-direction")
    defer { try? FileManager.default.removeItem(at: root) }
    let inventory = try inventory(at: root)
    _ = try inventory.ensureBuiltInSources()
    let runtime = try WorldRuntime(
      inventory: inventory,
      treasuryAuthority: testTreasuryAuthorityState,
      productRoot: root
    )
    let sol = try runtime.createAgent(name: "Sol")
    _ = try runtime.addAgent(sol)
    let messenger = try runtime.harness.messenger(for: sol)
    let contact = MessengerContact.agent(sol.hash)
    let _ = try runtime.createMessengerThread(
      using: messenger,
      contact: contact,
      title: "Sol"
    )
    let message = try runtime.sendHumanMessengerMessage(
      using: messenger,
      contact: contact,
      threadID: "#1",
      body: "This is addressed to Sol.",
      priority: nil
    )
    let host = try XCTUnwrap(runtime.humanUsingHostService(for: messenger))
    let options = try host.resolveManagementOptions(
      ObjectManagementOptionRequest(
        worldID: runtime.harness.world.hash,
        objectID: messenger.hash,
        actionID: "acknowledge",
        fieldID: "message-id",
        enteredValues: ["contact": .string(contact.selectionValue)]
      )
    )
    XCTAssertFalse(options.contains { $0.value == message.id })

    let worldURL = root.appendingPathComponent("worlds", isDirectory: true)
      .appendingPathComponent("\(runtime.harness.world.hash).json", isDirectory: false)
    try inventory.save(garbageCollectCredentials: false)
    try WorldStore.save(runtime.document, to: worldURL)
    let lock = try ProductStateLock(root: root)
    XCTAssertThrowsError(
      try runtime.runWorldManagementActionAtomically(
        objectID: messenger.hash,
        actionID: "acknowledge",
        inputs: [contact.selectionValue, message.id],
        whileHolding: lock
      )
    ) { error in
      XCTAssertEqual(
        (error as? MikroKhorosError)?.issue.code,
        "object.human_using_message_not_found"
      )
    }
    XCTAssertFalse(
      runtime.document.events.contains {
        if case .messengerAcknowledged(let messengerID, let messageID) = $0 {
          return messengerID == messenger.hash && messageID == message.id
        }
        return false
      }
    )
  }
}
