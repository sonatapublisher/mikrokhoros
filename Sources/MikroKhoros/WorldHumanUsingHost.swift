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

/// Opaque, call-scoped capability issued only by WorldRuntime's atomic
/// management boundary.  Human Using providers must not be able to mutate an
/// Inventory or a world when they are invoked through an ordinary public
/// read/action context, because that would permit a partially persisted
/// cross-document mutation.
///
/// The initializer is private on purpose.  Code outside this module can use
/// the public host service, but cannot manufacture the authorization required
/// by its mutating closures.
final class WorldManagementMutationAuthorization: @unchecked Sendable {
  private init() {}

  static func issue() -> WorldManagementMutationAuthorization {
    WorldManagementMutationAuthorization()
  }
}

/// One stable error for every public path that attempts to mutate a world
/// management surface without the product lock and recoverable transaction.
/// Keeping this helper inside the core module also prevents CLI/Web adapters
/// from inventing weaker, caller-specific mutation rules.
func worldManagementTransactionRequiredError() -> MikroKhorosError {
  MikroKhorosError.runtime(
    "object.management_transaction_required",
    "world Using mutations must run through the host's atomic product transaction",
    suggestions: [
      "invoke the action through WorldRuntime.runWorldManagementActionAtomically"
    ]
  )
}

/// A call-scoped, host-owned bridge between an ObjectSDK Human Using action
/// and the selected world. The box is Sendable only so it can be captured by
/// the SDK's synchronous `@Sendable` closures; it is never shared beyond the
/// management invocation which created it.
private final class WorldHumanUsingAuthority: @unchecked Sendable {
  private let runtime: WorldRuntime
  private let callerObjectID: String
  private let mutationAuthorization: WorldManagementMutationAuthorization?

  init(
    runtime: WorldRuntime,
    callerObjectID: String,
    mutationAuthorization: WorldManagementMutationAuthorization? = nil
  ) {
    self.runtime = runtime
    self.callerObjectID = callerObjectID
    self.mutationAuthorization = mutationAuthorization
  }

  func listGeneralObjects() throws -> [GeneralObjectReference] {
    let inventory = try requireInventory()
    return try inventory.generalObjects().map { source in
      let package = try inventory.package(contentHash: source.packageHash)
      return try GeneralObjectReference(
        id: source.id,
        displayName: source.name,
        type: package.manifest.object.type,
        summary: package.manifest.object.summary,
        revision: source.revision
      )
    }
  }

  func forkAndInstall(
    _ request: ObjectForkAndInstallRequest
  ) throws -> ObjectForkAndInstallResult {
    try requireMutationAuthorization()
    try validateWorld(request.worldID)
    let inventory = try requireInventory()
    let source = try inventory.resolve(request.generalObjectID)
    guard source.scope.isGeneral, !source.isFork else {
      throw MikroKhorosError.runtime(
        "object.fork_install_source_invalid",
        "only an object in Inventory General can be installed into this world"
      )
    }
    guard !FirstPartyPackageID.isFixedAgentAttachment(source.packageID) else {
      throw MikroKhorosError.runtime(
        "object.fixed_agent_attachment",
        "the Backpack is a fixed agent attachment and cannot be installed into a World",
        suggestions: ["use backpack open or backpack close for the carrying agent"]
      )
    }
    let worldID = runtime.harness.world.hash
    // Installing the same General source is retryable. Reuse the one active
    // fork already bound to this world instead of silently creating another
    // world-local source and a second concrete installation. Multiple active
    // forks are only valid when the user explicitly created them elsewhere;
    // this ordinary install path refuses to guess which one is authoritative.
    let forks = try inventory.forks(of: source.id, in: worldID, includeDeleted: true)
    let activeForks = forks.filter { !$0.deleted }
    guard activeForks.count <= 1 else {
      throw MikroKhorosError.runtime(
        "object.fork_install_duplicate",
        "this General object has multiple active forks in the selected world",
        suggestions: ["select the intended world fork explicitly"]
      )
    }
    if let existingFork = activeForks.first {
      let installations = runtime.worldUsingObjects(inventoryID: existingFork.id)
      guard installations.count <= 1 else {
        throw MikroKhorosError.runtime(
          "object.fork_install_duplicate",
          "the selected world already contains duplicate installations of this object",
          suggestions: ["remove the duplicate world installation before retrying"]
        )
      }
      if let installed = installations.first {
        return try ObjectForkAndInstallResult(
          generalObjectID: source.id,
          forkedObjectID: existingFork.id,
          installedObjectID: installed.hash,
          worldID: worldID
        )
      }
      do {
        let deployment = try runtime.deployInventoryObject(
          existingFork.id,
          to: "world",
          at: .origin,
          autoAdapt: true
        )
        return try ObjectForkAndInstallResult(
          generalObjectID: source.id,
          forkedObjectID: existingFork.id,
          installedObjectID: deployment.snapshot.objectID,
          worldID: worldID
        )
      } catch {
        // The existing fork belongs to the user's world state. Never tombstone
        // it as rollback for a retry of an already-persisted install.
        throw error
      }
    }
    if let deletedFork = forks.first(where: { $0.deleted }),
      !runtime.worldUsingObjects(inventoryID: deletedFork.id).isEmpty
    {
      throw MikroKhorosError.runtime(
        "object.fork_install_stale_duplicate",
        "a deleted fork still has a concrete installation in this world",
        suggestions: ["clean up the stale world installation before retrying"]
      )
    }

    // The host operation is a composite Inventory + World mutation. Keep the
    // new fork in memory until the caller's product transaction commits both
    // documents; persisting it here would leave an orphan fork if deployment
    // or the subsequent world save fails.
    let fork = try inventory.fork(
      id: source.id,
      worldID: worldID,
      persist: false
    )
    do {
      let deployment = try runtime.deployInventoryObject(
        fork.id,
        to: "world",
        at: .origin,
        autoAdapt: true
      )
      return try ObjectForkAndInstallResult(
        generalObjectID: source.id,
        forkedObjectID: fork.id,
        installedObjectID: deployment.snapshot.objectID,
        worldID: worldID
      )
    } catch {
      do {
        _ = try inventory.discardUncommittedFork(
          id: fork.id,
          worldID: worldID,
          persist: false
        )
      } catch {
        throw MikroKhorosError.persistence(
          "the failed General-object installation could not roll back its Inventory fork"
        )
      }
      throw error
    }
  }

  func perform(_ request: ObjectHumanUsingOperationRequest) throws -> JSONValue {
    try validateWorld(request.worldID)
    if let objectID = request.objectID, objectID != callerObjectID {
      throw MikroKhorosError.runtime(
        "object.human_using_object_mismatch",
        "the Using operation targets a different world object"
      )
    }
    switch request.operationID {
    case FirstPartyPackageID.marketplaceConfigureStockOperation:
      return try configureMarketplaceStock(request.payload)
    case FirstPartyPackageID.marketplaceStockStatusOperation:
      return try marketplaceStockStatus(request.payload)
    case FirstPartyPackageID.messengerCreateThreadOperation,
      FirstPartyPackageID.messengerSendOperation,
      FirstPartyPackageID.messengerReadOperation,
      FirstPartyPackageID.messengerAcknowledgeOperation:
      guard isMessengerUsingObject else {
        throw MikroKhorosError.runtime(
          "object.human_using_operation_denied",
          "the selected object is not an exact Messenger world installation"
        )
      }
      return try performMessenger(request.operationID, payload: request.payload)
    default:
      throw MikroKhorosError.runtime(
        "object.human_using_operation_denied",
        "the selected object is not authorized for this world Using operation"
      )
    }
  }

  func performAction(_ request: ObjectHumanUsingActionRequest) throws -> JSONValue {
    try validateWorld(request.worldID)
    guard request.objectID == callerObjectID else {
      throw MikroKhorosError.runtime(
        "object.human_using_object_mismatch",
        "the Using action targets a different world object"
      )
    }
    return try perform(
      ObjectHumanUsingOperationRequest(
        operationID: request.actionID,
        worldID: request.worldID,
        objectID: request.objectID,
        payload: .object(request.values)
      )
    )
  }

  func renderView(_ request: ObjectHumanUsingViewRequest) throws -> JSONValue {
    try validateWorld(request.worldID)
    guard request.objectID == callerObjectID else {
      throw MikroKhorosError.runtime(
        "object.human_using_object_mismatch",
        "the Using view targets a different world object"
      )
    }
    guard isMessengerUsingObject else {
      throw MikroKhorosError.runtime(
        "object.human_using_view_denied",
        "the selected object is not an exact Messenger world installation"
      )
    }
    return try renderMessengerView(request)
  }

  /// Resolves the dynamic options declared by the selected object's typed
  /// management contract. The client never dispatches on Marketplace names;
  /// it asks this host boundary for options using the package-declared action
  /// and field ids. This keeps object-specific lookup and authorization here,
  /// beside the existing Using operation authority.
  func resolveManagementOptions(
    _ request: ObjectManagementOptionRequest
  ) throws -> [ObjectManagementOption] {
    try validateWorld(request.worldID)
    guard request.objectID == callerObjectID else {
      throw MikroKhorosError.runtime(
        "object.management_options_object_mismatch",
        "dynamic options were requested for a different world object"
      )
    }
    if isMessengerUsingObject {
      let options = try messengerOptions(
        actionID: request.actionID,
        fieldID: request.fieldID,
        enteredValues: request.enteredValues
      )
      let query = request.query.trimmingCharacters(in: .whitespacesAndNewlines)
      return Array(
        options.filter { option in
          query.isEmpty
            || option.value.localizedCaseInsensitiveContains(query)
            || option.label?.localizedCaseInsensitiveContains(query) == true
            || option.summary?.localizedCaseInsensitiveContains(query) == true
        }.prefix(64)
      )
    }
    _ = try marketplaceRootAndMerchant()
    let options: [ObjectManagementOption]
    switch (request.actionID, request.fieldID) {
    case ("stock-add", "source-object"):
      options = try sourceOptions()
    case ("stock-update", "stock-id"):
      options = try stockOptions()
    default:
      // An unrecognized dynamic field is not an authority to enumerate
      // anything. Returning an empty set leaves the typed field editable and
      // lets the runtime perform the final package-defined validation.
      return []
    }
    let query = request.query.trimmingCharacters(in: .whitespacesAndNewlines)
    let filtered = options.filter { option in
      query.isEmpty
        || option.value.localizedCaseInsensitiveContains(query)
        || option.label?.localizedCaseInsensitiveContains(query) == true
        || option.summary?.localizedCaseInsensitiveContains(query) == true
    }
    return Array(filtered.prefix(64))
  }

  private var isMessengerUsingObject: Bool {
    // Messenger is commonly the agent's genesis object inside its Backpack.
    // Human pinning is allowed for that exact concrete object even though the
    // root-oriented World Using projection intentionally excludes lifecycle
    // equipment.  Resolve through the authoritative location index so a
    // copied object or a display-name collision cannot acquire this surface.
    guard let object = try? runtime.exactPinnableWorldUsingObject(callerObjectID),
      object.hash == callerObjectID
    else { return false }
    return object.lineage?.packageID == FirstPartyPackageID.messenger
  }

  private func messengerOptions(
    actionID: String,
    fieldID: String,
    enteredValues: [String: JSONValue]
  ) throws -> [ObjectManagementOption] {
    switch (actionID, fieldID) {
    case ("thread-create", "contact"), ("send", "contact"), ("read", "contact"),
      ("acknowledge", "contact"):
      return try messengerContactOptions()
    case ("send", "thread"), ("read", "thread"):
      guard let contactValue = enteredValues["contact"]?.stringValue else { return [] }
      return try messengerThreadOptions(
        for: MessengerContact.parse(selectionValue: contactValue)
      )
    case ("acknowledge", "message-id"):
      guard let contactValue = enteredValues["contact"]?.stringValue else { return [] }
      return try messengerMessageOptions(
        for: MessengerContact.parse(selectionValue: contactValue)
      )
    default:
      return []
    }
  }

  private func openedMessenger() throws -> MessengerObject {
    guard
      let messenger = try runtime.exactPinnableWorldUsingObject(callerObjectID)
        as? MessengerObject,
      messenger.hash == callerObjectID
    else {
      throw MikroKhorosError.runtime(
        "object.human_using_object_mismatch",
        "the opened object is not the exact registered Messenger"
      )
    }
    return messenger
  }

  private func messengerContactOptions() throws -> [ObjectManagementOption] {
    let agents = try runtime.harness.activeAgents
      .sorted { left, right in
        let comparison = left.name.localizedCaseInsensitiveCompare(right.name)
        return comparison == .orderedSame ? left.hash < right.hash : comparison == .orderedAscending
      }
      .map { agent in
        let contact = MessengerContact.agent(agent.hash)
        return try ObjectManagementOption(
          value: contact.selectionValue,
          label: agent.name,
          summary: "Agent · \(agent.hash.prefix(12))",
          resolvedValues: [
            "contact": .string(contact.selectionValue),
            "contact-kind": .string(contact.kind.rawValue),
            "contact-id": .string(contact.id),
          ]
        )
      }
    let objects = try runtime.pinnableWorldUsingObjects()
      .filter { $0.hash != callerObjectID }
      .sorted { left, right in
        let comparison = left.name.localizedCaseInsensitiveCompare(right.name)
        return comparison == .orderedSame ? left.hash < right.hash : comparison == .orderedAscending
      }
      .map { object in
        let contact = MessengerContact.object(object.hash)
        return try ObjectManagementOption(
          value: contact.selectionValue,
          label: object.name,
          summary: "Object · \(object.hash.prefix(12))",
          resolvedValues: [
            "contact": .string(contact.selectionValue),
            "contact-kind": .string(contact.kind.rawValue),
            "contact-id": .string(contact.id),
          ]
        )
      }
    return Array((agents + objects).prefix(256))
  }

  private func messengerThreadOptions(
    for contact: MessengerContact
  ) throws -> [ObjectManagementOption] {
    let messenger = try runtime.messengerConversationStore(
      using: openedMessenger(),
      contact: contact
    )
    let messages = try mergedMessengerMessages(for: contact)
    return try messenger.threads(for: contact).map { thread in
      let unread = messages.filter {
        $0.threadID == thread.id && !$0.isRead
      }.count
      return try ObjectManagementOption(
        value: thread.id,
        label: thread.title,
        summary: "\(unread) unread",
        resolvedValues: [
          "contact": .string(contact.selectionValue),
          "thread": .string(thread.id),
        ]
      )
    }
  }

  private func messengerMessageOptions(
    for contact: MessengerContact
  ) throws -> [ObjectManagementOption] {
    let threadIDs = Set(
      try runtime.messengerConversationStore(using: openedMessenger(), contact: contact)
        .threads(for: contact).map(\.id)
    )
    let messages: [MessengerMessage]
    switch contact.kind {
    case .agent:
      // Only the durable human-inbox copy can be acknowledged by this human
      // surface. Do not expose outbound human messages whose read bit is the
      // Agent's receipt and can change only through the Agent runtime.
      let agent = try runtime.harness.resolveAgent(contact.id)
      messages = try runtime.harness.humanInbox(for: agent).filter {
        $0.senderAgentID == agent.hash && $0.sender == agent.name
      }
    case .object:
      // Object-addressed human transcripts are recorded as already read and
      // have no recipient inbox to acknowledge.
      messages = []
    }
    return try messages.filter { threadIDs.contains($0.threadID) }
      .suffix(128).map { message in
        try ObjectManagementOption(
          value: message.id,
          label: String(message.body.prefix(96)),
          summary: "\(message.sender) · \(message.threadID)",
          resolvedValues: [
            "contact": .string(contact.selectionValue),
            "message-id": .string(message.id),
          ]
        )
      }
  }

  private func performMessenger(_ operationID: String, payload: JSONValue) throws -> JSONValue {
    let values = try payloadObject(payload)
    switch operationID {
    case FirstPartyPackageID.messengerCreateThreadOperation:
      try requireKeys(values, exactly: ["contact", "title"])
      try requireMutationAuthorization()
      let contact = try MessengerContact.parse(
        selectionValue: requiredString("contact", in: values)
      )
      let title = try requiredText("title", in: values, maximum: 255)
      let thread = try runtime.createMessengerThread(
        using: openedMessenger(),
        contact: contact,
        title: title
      )
      return .object([
        "thread_id": .string(thread.id),
        "contact_id": .string(contact.id),
        "contact_kind": .string(contact.kind.rawValue),
      ])

    case FirstPartyPackageID.messengerSendOperation:
      try requireKeys(values, exactly: ["contact", "thread", "message", "priority"])
      try requireMutationAuthorization()
      let contact = try MessengerContact.parse(
        selectionValue: requiredString("contact", in: values)
      )
      let threadID = try requiredString("thread", in: values)
      let body = try requiredText(
        "message",
        in: values,
        maximum: MessengerObject.maximumMessageCharacters
      )
      let priorityValue = try requiredString("priority", in: values)
      let priority: BroadcastPriority?
      if priorityValue == "none" || priorityValue.isEmpty {
        priority = nil
      } else {
        priority = try BroadcastPriority.parse(priorityValue)
      }
      let message = try runtime.sendHumanMessengerMessage(
        using: openedMessenger(),
        contact: contact,
        threadID: threadID,
        body: body,
        priority: priority
      )
      return .object([
        "message_id": .string(message.id),
        "contact_id": .string(contact.id),
        "contact_kind": .string(contact.kind.rawValue),
        "thread_id": .string(message.threadID),
      ])

    case FirstPartyPackageID.messengerReadOperation:
      try requireKeys(values, exactly: ["contact", "thread"])
      let contact = try MessengerContact.parse(
        selectionValue: requiredString("contact", in: values)
      )
      let threadID = try requiredString("thread", in: values)
      let messenger = try runtime.messengerConversationStore(
        using: openedMessenger(),
        contact: contact
      )
      guard
        messenger.threads.contains(where: {
          $0.id == threadID && $0.contact == contact && $0.id != "#athena"
        })
      else {
        throw MikroKhorosError.runtime(
          "object.human_using_thread_not_found",
          "the selected conversation does not belong to this contact"
        )
      }
      return .object([
        "contact_id": .string(contact.id),
        "contact_kind": .string(contact.kind.rawValue),
        "thread_id": .string(threadID),
        "messages": .array(
          try mergedMessengerMessages(for: contact)
            .filter { $0.threadID == threadID }
            .suffix(128)
            .map { messengerMessageJSON($0, contact: contact) }
        ),
      ])

    case FirstPartyPackageID.messengerAcknowledgeOperation:
      try requireKeys(values, exactly: ["contact", "message-id"])
      try requireMutationAuthorization()
      let contact = try MessengerContact.parse(
        selectionValue: requiredString("contact", in: values)
      )
      let messageID = try requiredString("message-id", in: values)
      let messenger = try runtime.messengerConversationStore(
        using: openedMessenger(),
        contact: contact
      )
      let contactThreadIDs = Set(messenger.threads(for: contact).map(\.id))
      guard
        messenger.messages.contains(where: {
          $0.id == messageID && contactThreadIDs.contains($0.threadID)
        })
      else {
        throw MikroKhorosError.runtime(
          "object.human_using_message_not_found",
          "the selected message does not belong to this contact"
        )
      }
      if contact.kind == .agent {
        // This is the human-side receipt for an Agent -> human delivery. A
        // human-authored message stored in the Agent Messenger is unread
        // until the Agent reads it; acknowledging it merely because a human
        // opened the conversation would fabricate that Agent receipt.
        let agent = try runtime.harness.resolveAgent(contact.id)
        guard
          try runtime.harness.humanInbox(for: agent).contains(where: {
            $0.id == messageID && $0.senderAgentID == agent.hash && $0.sender == agent.name
          })
        else {
          throw MikroKhorosError.runtime(
            "object.human_using_message_not_found",
            "only an incoming Agent message can receive a human read receipt"
          )
        }
      }
      let acknowledged: Bool
      if contact.kind == .agent {
        let result = try runtime.runAuthorizedNativeManagementAction(
          "ack",
          inputs: [messageID],
          on: messenger,
          mutationAuthorization: mutationAuthorization!
        )
        acknowledged = result.objectValue?["acknowledged"]?.boolValue ?? false
      } else {
        acknowledged = try runtime.acknowledgeMessengerMessage(
          messenger,
          messageID: messageID,
          contact: contact
        )
      }
      var output: [String: JSONValue] = ["acknowledged": .bool(acknowledged)]
      output["message_id"] = .string(messageID)
      output["contact_id"] = .string(contact.id)
      output["contact_kind"] = .string(contact.kind.rawValue)
      return .object(output)

    default:
      throw MikroKhorosError.runtime(
        "object.human_using_operation_denied",
        "the selected Messenger operation is not authorized"
      )
    }
  }

  private func renderMessengerView(_ request: ObjectHumanUsingViewRequest) throws -> JSONValue {
    let values = request.enteredValues
    switch request.viewID {
    case FirstPartyPackageID.messengerContactsViewOperation,
      FirstPartyPackageID.messengerAgentsViewOperation:
      return .object([
        "contacts": .array(
          try messengerContactOptions().map { option in
            let contact = try MessengerContact.parse(selectionValue: option.value)
            return .object([
              "id": .string(contact.id),
              "name": option.label.map(JSONValue.string) ?? .null,
              "kind": .string(contact.kind.rawValue),
              "summary": option.summary.map(JSONValue.string) ?? .null,
              // Region selection is a generic Human Using interaction.  A
              // renderer merges these values into the next declared region
              // without knowing that this object is Messenger.
              "resolved_values": .object([
                "contact": .string(option.value),
                "contact-kind": .string(contact.kind.rawValue),
                "contact-id": .string(contact.id),
              ]),
            ])
          }
        )
      ])

    case FirstPartyPackageID.messengerThreadsViewOperation:
      guard let contactValue = values["contact"]?.stringValue else {
        return .object(["threads": .array([])])
      }
      let contact = try MessengerContact.parse(selectionValue: contactValue)
      let messenger = try runtime.messengerConversationStore(
        using: openedMessenger(),
        contact: contact
      )
      let messages = try mergedMessengerMessages(for: contact)
      return .object([
        "contact_id": .string(contact.id),
        "contact_kind": .string(contact.kind.rawValue),
        "threads": .array(
          messenger.threads(for: contact).map { thread in
            let unread = messages.filter {
              $0.threadID == thread.id && !$0.isRead
            }.count
            return .object([
              "id": .string(thread.id),
              "title": .string(thread.title),
              "unread": ManagementValueCodec.encodeInteger(unread),
              "resolved_values": .object([
                "contact": .string(contact.selectionValue),
                "thread": .string(thread.id),
              ]),
            ])
          }
        ),
      ])

    case FirstPartyPackageID.messengerConversationViewOperation:
      guard let contactValue = values["contact"]?.stringValue,
        let threadID = values["thread"]?.stringValue
      else { return .object(["messages": .array([])]) }
      let contact = try MessengerContact.parse(selectionValue: contactValue)
      let messenger = try runtime.messengerConversationStore(
        using: openedMessenger(),
        contact: contact
      )
      guard messenger.threads(for: contact).contains(where: { $0.id == threadID }) else {
        return .object(["messages": .array([])])
      }
      return .object([
        "contact_id": .string(contact.id),
        "contact_kind": .string(contact.kind.rawValue),
        "thread_id": .string(threadID),
        "messages": .array(
          try mergedMessengerMessages(for: contact)
            .filter { $0.threadID == threadID }
            .suffix(128)
            .map { messengerMessageJSON($0, contact: contact) }
        ),
      ])

    case FirstPartyPackageID.messengerInboxViewOperation,
      FirstPartyPackageID.messengerUnreadViewOperation:
      guard let contactValue = values["contact"]?.stringValue else {
        return .object(["messages": .array([])])
      }
      let contact = try MessengerContact.parse(selectionValue: contactValue)
      let unreadOnly = request.viewID == FirstPartyPackageID.messengerUnreadViewOperation
      let messages = try mergedMessengerMessages(for: contact)
        .filter { !unreadOnly || !$0.isRead }
        .map { messengerMessageJSON($0, contact: contact) }
      return .object(["messages": .array(Array(messages.suffix(128)))])

    default:
      throw MikroKhorosError.runtime(
        "object.human_using_view_denied",
        "the selected Messenger view is not authorized"
      )
    }
  }

  private func mergedMessengerMessages(
    for contact: MessengerContact
  ) throws -> [MessengerMessage] {
    let messenger = try runtime.messengerConversationStore(
      using: openedMessenger(),
      contact: contact
    )
    var merged = messenger.messages
    if contact.kind == .agent {
      let agent = try runtime.harness.resolveAgent(contact.id)
      for message in try runtime.harness.humanInbox(for: agent) {
        if let index = merged.firstIndex(where: { $0.id == message.id }) {
          merged[index] = message
        } else {
          merged.append(message)
        }
      }
    }
    return merged
  }

  private func messengerMessageJSON(
    _ message: MessengerMessage,
    contact: MessengerContact
  ) -> JSONValue {
    .object([
      "id": .string(message.id),
      "contact_id": .string(contact.id),
      "contact_kind": .string(contact.kind.rawValue),
      "thread": .string(message.threadID),
      "sender": .string(message.sender),
      "body": .string(message.body),
      "read": .bool(message.isRead),
      "timestamp": .string(ISO8601DateFormatter().string(from: message.timestamp)),
      "priority": message.priority.map { .string($0.rawValue) } ?? .null,
    ])
  }

  private func sourceOptions() throws -> [ObjectManagementOption] {
    let inventory = try requireInventory()
    let worldID = runtime.harness.world.hash
    var options: [ObjectManagementOption] = []

    for source in inventory.generalObjects()
    where !FirstPartyPackageID.isFixedAgentAttachment(source.packageID) {
      let package = try inventory.package(contentHash: source.packageHash)
      options.append(
        try ObjectManagementOption(
          value: source.id,
          label: source.name,
          summary: "General · revision \(source.revision) · \(package.manifest.object.type)"
        )
      )
    }

    let forks = try inventory.worldObjects(worldID: worldID).filter { $0.isFork }
    for fork in forks
    where !FirstPartyPackageID.isFixedAgentAttachment(fork.packageID) {
      let package = try inventory.package(contentHash: fork.packageHash)
      options.append(
        try ObjectManagementOption(
          value: fork.id,
          label: fork.name,
          summary: "World fork · revision \(fork.revision) · \(package.manifest.object.type)"
        )
      )
    }
    return options.sorted { $0.value < $1.value }
  }

  private func stockOptions() throws -> [ObjectManagementOption] {
    let (_, merchant) = try marketplaceRootAndMerchant()
    let inventory = try requireInventory()
    return try runtime.restockRules.values
      .filter { $0.merchantID == merchant.hash }
      .sorted { $0.id < $1.id }
      .map { rule in
        let sourceName =
          (try? inventory.resolve(rule.inventoryObjectID).name) ?? rule.inventoryObjectID
        let price = NSDecimalNumber(decimal: rule.price).stringValue
        return try ObjectManagementOption(
          value: rule.id,
          label: sourceName,
          summary: "\(sourceName) · target \(rule.targetStock) · cap \(rule.totalCap)",
          resolvedValues: [
            "price": .string(price),
            "target-stock": exactIntegerJSON(rule.targetStock),
            "total-cap": exactIntegerJSON(rule.totalCap),
          ]
        )
      }
  }

  private func configureMarketplaceStock(_ payload: JSONValue) throws -> JSONValue {
    try requireMutationAuthorization()
    let values = try payloadObject(payload)
    let action = try requiredString("action", in: values)
    let (_, merchant) = try validateMarketplacePayload(values)
    switch action {
    case "stock-add":
      try requireKeys(
        values,
        exactly: [
          "action", "marketplace_object_id", "merchant_id", "source_object_id",
          "source_scope", "price", "target_stock", "total_cap",
        ]
      )
      let sourceID = try requiredString("source_object_id", in: values)
      let claimedScope = try requiredString("source_scope", in: values)
      let price = try requiredPrice(in: values)
      let target = try requiredInteger("target_stock", in: values)
      let cap = try requiredInteger("total_cap", in: values)
      try validateSource(sourceID, claimedScope: claimedScope)
      let rule = try runtime.createRestockRule(
        inventoryID: sourceID,
        merchantQuery: merchant.hash,
        price: price,
        at: .origin,
        autoAdapt: true,
        targetStock: target,
        totalCap: cap,
        persistInventorySource: false
      )
      return try stockRuleJSON(rule, merchant: merchant)

    case "stock-update":
      try requireKeys(
        values,
        exactly: [
          "action", "marketplace_object_id", "merchant_id", "stock_id", "price",
          "target_stock", "total_cap",
        ]
      )
      let rule = try exactRule(
        try requiredString("stock_id", in: values),
        merchant: merchant
      )
      let updated = try runtime.updateRestockRule(
        rule.id,
        price: try requiredPrice(in: values),
        targetStock: try requiredInteger("target_stock", in: values),
        totalCap: try requiredInteger("total_cap", in: values)
      )
      return try stockRuleJSON(updated, merchant: merchant)

    case "stock-remove":
      try requireKeys(
        values,
        exactly: ["action", "marketplace_object_id", "merchant_id", "stock_id"]
      )
      let rule = try exactRule(
        try requiredString("stock_id", in: values),
        merchant: merchant
      )
      try runtime.deleteRestockRule(rule.id)
      return .object(["removed": .bool(true)])

    default:
      throw MikroKhorosError.runtime(
        "object.human_using_operation_denied",
        "Marketplace does not authorize the requested stock operation"
      )
    }
  }

  private func marketplaceStockStatus(_ payload: JSONValue) throws -> JSONValue {
    let values = try payloadObject(payload)
    try requireKeys(
      values,
      exactly: ["marketplace_object_id", "merchant_id"]
    )
    let (shop, merchant) = try validateMarketplacePayload(values)
    let rules = runtime.restockRules.values
      .filter { $0.merchantID == merchant.hash }
      .sorted { $0.id < $1.id }
    let entries = try rules.map { try stockRuleJSON($0, merchant: merchant) }
    let saleable = rules.reduce(0) { partial, rule in
      partial + saleableCount(rule, merchant: merchant, shop: shop)
    }
    return .object([
      "merchant_id": .string(merchant.hash),
      "shop_id": .string(shop.hash),
      "saleable_count": .number(Double(saleable)),
      "stock": .array(entries),
    ])
  }

  private func stockRuleJSON(
    _ rule: RestockRule,
    merchant: MerchantObject
  ) throws -> JSONValue {
    let shop = try marketplaceRootAndMerchant().shop
    let inventory = try requireInventory()
    let source = try inventory.resolve(rule.inventoryObjectID, includeDeleted: true)
    let saleable = saleableCount(rule, merchant: merchant, shop: shop)
    let exhausted = saleable < rule.targetStock && rule.totalCreated >= rule.totalCap
    let stockIDs = Set(rule.createdObjectIDs)
    let concrete =
      shop.container?.items.compactMap { item -> JSONValue? in
        guard stockIDs.contains(item.object.hash),
          item.object.parentSpace === shop.container,
          item.object.lineage?.restockRuleID == rule.id,
          item.object.lineage?.inventoryObjectID == rule.inventoryObjectID
        else { return nil }
        let state: String
        if MerchantObject.isSaleableItem(item.object, in: shop, merchantID: merchant.hash) {
          state = "available"
        } else if MerchantObject.isReservedItem(item.object, in: shop, merchantID: merchant.hash) {
          state = "reserved"
        } else {
          state = "unavailable"
        }
        return .object([
          "object_id": .string(item.object.hash),
          "name": .string(item.object.name),
          "coordinate": .string(item.coordinate.description),
          "state": .string(state),
        ])
      }.sorted {
        ($0.objectValue?["object_id"]?.stringValue ?? "")
          < ($1.objectValue?["object_id"]?.stringValue ?? "")
      } ?? []
    return .object([
      "rule_id": .string(rule.id),
      "source_object_id": .string(rule.inventoryObjectID),
      "source_name": .string(source.name),
      "price": .number(NSDecimalNumber(decimal: rule.price).doubleValue),
      "target_stock": exactIntegerJSON(rule.targetStock),
      "total_cap": exactIntegerJSON(rule.totalCap),
      "total_created": exactIntegerJSON(rule.totalCreated),
      "saleable_count": exactIntegerJSON(saleable),
      "exhausted": .bool(exhausted),
      "notification_sent": .bool(rule.exhaustionNotified),
      "objects": .array(concrete),
    ])
  }

  private func validateSource(_ id: String, claimedScope: String) throws {
    let source = try requireInventory().resolve(id)
    guard !FirstPartyPackageID.isFixedAgentAttachment(source.packageID) else {
      throw MikroKhorosError.runtime(
        "object.fixed_agent_attachment",
        "the Backpack is a fixed agent attachment and cannot be installed or stocked",
        suggestions: ["use backpack open or backpack close for the carrying agent"]
      )
    }
    switch claimedScope {
    case "general":
      guard source.scope.isGeneral, !source.isFork else {
        throw MikroKhorosError.runtime(
          "object.human_using_source_scope_invalid",
          "the selected stock source is not in Inventory General"
        )
      }
    case "world_bound_fork":
      guard source.isFork,
        source.worldBinding?.worldID == runtime.harness.world.hash
      else {
        throw MikroKhorosError.runtime(
          "object.human_using_source_scope_invalid",
          "the selected stock source is not a fork bound to this world"
        )
      }
    default:
      throw MikroKhorosError.runtime(
        "object.human_using_source_scope_invalid",
        "the stock source scope is invalid"
      )
    }
  }

  private func exactRule(_ id: String, merchant: MerchantObject) throws -> RestockRule {
    guard InventoryIdentity.isValid(id),
      let rule = runtime.restockRules[id],
      rule.merchantID == merchant.hash
    else {
      throw MikroKhorosError.runtime(
        "inventory.restock_rule_not_found",
        "the exact world-local stock entry does not exist for this Merchant"
      )
    }
    return rule
  }

  private func validateMarketplacePayload(
    _ values: [String: JSONValue]
  ) throws -> (shop: MikroObject, merchant: MerchantObject) {
    let marketplaceID = try requiredString("marketplace_object_id", in: values)
    let merchantID = try requiredString("merchant_id", in: values)
    guard marketplaceID == callerObjectID else {
      throw MikroKhorosError.runtime(
        "object.human_using_object_mismatch",
        "the Using operation targets a different world object"
      )
    }
    let resolved = try marketplaceRootAndMerchant()
    guard resolved.merchant.hash == merchantID else {
      throw MikroKhorosError.runtime(
        "object.human_using_object_mismatch",
        "the Using operation targets a different Merchant"
      )
    }
    return resolved
  }

  private func marketplaceRootAndMerchant() throws
    -> (shop: MikroObject, merchant: MerchantObject)
  {
    let shop = try runtime.exactWorldUsingObject(callerObjectID)
    let canonical = try runtime.defaultKhorosFacility(.marketplace)
    guard shop === canonical,
      shop.typeName == "shop.object",
      shop.origin == .package,
      shop.lineage?.packageID == FirstPartyPackageID.marketplace,
      shop.parentSpace === runtime.harness.world.container,
      let space = shop.container,
      let merchant = space.object(at: .origin) as? MerchantObject,
      merchant.origin == .package,
      merchant.parentSpace === space,
      merchant.shopHash == shop.hash,
      let shopLineage = shop.lineage,
      let merchantLineage = merchant.lineage,
      // Owned children are concrete nodes in the same verified
      // materialization graph as their root. They intentionally share the
      // source, artifact, revision, deployment, operation, template and
      // provisioning identities; only the stable definition node differs.
      // Compare the complete derived lineage so the human Using host stays
      // fail-closed while accepting the canonical `merchant` child instead
      // of treating it as if it were another root object.
      merchantLineage
        == ObjectLineage(
          packageID: shopLineage.packageID,
          packageVersion: shopLineage.packageVersion,
          packageHash: shopLineage.packageHash,
          inventoryObjectID: shopLineage.inventoryObjectID,
          inventoryRevision: shopLineage.inventoryRevision,
          deploymentID: shopLineage.deploymentID,
          restockRuleID: shopLineage.restockRuleID,
          worldTemplate: shopLineage.worldTemplate,
          definitionID: shopLineage.definitionID,
          definitionNodeKey: "merchant",
          materializationOperationID: shopLineage.materializationOperationID,
          materializationReason: shopLineage.materializationReason,
          provisioning: shopLineage.provisioning
        ),
      shop.lockInfo
        == ObjectLock(authority: .system, owner: shop.hash, reason: "template_anchor"),
      merchant.lockInfo
        == ObjectLock(authority: .system, owner: merchant.hash, reason: "merchant_anchor")
    else {
      throw MikroKhorosError.runtime(
        "inventory.restock_merchant_invalid",
        "Marketplace Using requires the exact Merchant anchored in this world's Marketplace"
      )
    }
    return (shop, merchant)
  }

  private func saleableCount(
    _ rule: RestockRule,
    merchant: MerchantObject,
    shop: MikroObject
  ) -> Int {
    let stockIDs = Set(rule.createdObjectIDs)
    return shop.container?.items.reduce(into: 0) { count, item in
      guard stockIDs.contains(item.object.hash),
        item.object.lineage?.restockRuleID == rule.id,
        item.object.lineage?.inventoryObjectID == rule.inventoryObjectID,
        MerchantObject.isSaleableItem(item.object, in: shop, merchantID: merchant.hash),
        merchant.prices[item.object.hash] != nil
      else { return }
      count += 1
    } ?? 0
  }

  private func validateWorld(_ worldID: String) throws {
    guard worldID == runtime.harness.world.hash else {
      throw MikroKhorosError.runtime(
        "object.human_using_world_mismatch",
        "the Using operation targets a different world"
      )
    }
  }

  private func requireInventory() throws -> InventoryStore {
    guard let inventory = runtime.inventory else {
      throw MikroKhorosError.runtime(
        "inventory.store_unavailable",
        "this world runtime has no Inventory store"
      )
    }
    return inventory
  }

  private func payloadObject(_ payload: JSONValue) throws -> [String: JSONValue] {
    guard let values = payload.objectValue else {
      throw MikroKhorosError.runtime(
        "object.human_using_payload_invalid",
        "the Using operation payload must be an object"
      )
    }
    return values
  }

  private func requireKeys(
    _ values: [String: JSONValue],
    exactly expected: Set<String>
  ) throws {
    guard Set(values.keys) == expected else {
      throw MikroKhorosError.runtime(
        "object.human_using_payload_invalid",
        "the Using operation payload has missing or unknown fields"
      )
    }
  }

  private func requiredString(
    _ key: String,
    in values: [String: JSONValue]
  ) throws -> String {
    guard let value = values[key]?.stringValue, !value.isEmpty, value.count <= 256 else {
      throw MikroKhorosError.runtime(
        "object.human_using_payload_invalid",
        "the Using operation field '\(key)' must be a non-empty bounded string"
      )
    }
    return value
  }

  private func requiredText(
    _ key: String,
    in values: [String: JSONValue],
    maximum: Int
  ) throws -> String {
    guard let value = values[key]?.stringValue,
      !value.isEmpty,
      value.count <= maximum,
      !value.contains("\0")
    else {
      throw MikroKhorosError.runtime(
        "object.human_using_payload_invalid",
        "the Using operation field '\(key)' must be non-empty text of at most \(maximum) characters"
      )
    }
    return value
  }

  private func requiredInteger(
    _ key: String,
    in values: [String: JSONValue]
  ) throws -> Int {
    let value: Int?
    if let text = values[key]?.stringValue {
      let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
      value = trimmed.isEmpty ? nil : Int(trimmed)
    } else {
      value = values[key]?.intValue
    }
    guard let value, value >= 0 else {
      throw MikroKhorosError.runtime(
        "object.human_using_payload_invalid",
        "the Using operation field '\(key)' must be a non-negative integer"
      )
    }
    return value
  }

  /// JSONValue stores numbers as Double. Keep ordinary small values as JSON
  /// numbers for compatibility, but transport integers which cannot be
  /// represented exactly by Double as decimal strings. The receiving host
  /// accepts both forms and therefore round-trips Int.max and values above
  /// 2^53 without silently changing a cap.
  private func exactIntegerJSON(_ value: Int) -> JSONValue {
    let numeric = Double(value)
    return Int(exactly: numeric) == value ? .number(numeric) : .string(String(value))
  }

  private func requiredPrice(in values: [String: JSONValue]) throws -> Decimal {
    guard let text = values["price"]?.stringValue,
      let price = Decimal(string: text),
      price > 0
    else {
      throw MikroKhorosError.runtime(
        "object.human_using_payload_invalid",
        "the Using operation price is invalid"
      )
    }
    _ = try MerchantObject.creditAmount(for: price)
    return price
  }

  private func requireMutationAuthorization() throws {
    guard mutationAuthorization != nil else {
      throw worldManagementTransactionRequiredError()
    }
  }
}

extension WorldRuntime {
  /// Creates the generic host boundary only for an exact lineaged Human Using
  /// root. This grants no authority to a child/concrete object and keeps every
  /// mutation inside the selected runtime and its outer product transaction.
  public func humanUsingHostService(for object: MikroObject) throws -> ObjectHumanHostService? {
    try humanUsingHostService(for: object, mutationAuthorization: nil)
  }

  /// Internal variant used only by the atomic WorldRuntime management path.
  /// Keeping the authorization parameter out of the public API prevents a
  /// direct SDK caller from manufacturing a mutating host context.
  func humanUsingHostService(
    for object: MikroObject,
    mutationAuthorization: WorldManagementMutationAuthorization?
  ) throws -> ObjectHumanHostService? {
    guard object.lineage != nil,
      (try? exactPinnableWorldUsingObject(object.hash)) === object
    else { return nil }
    let authority = WorldHumanUsingAuthority(
      runtime: self,
      callerObjectID: object.hash,
      mutationAuthorization: mutationAuthorization
    )
    return ObjectHumanHostService(
      listGeneralObjects: { try authority.listGeneralObjects() },
      forkAndInstall: { try authority.forkAndInstall($0) },
      performUsingOperation: { try authority.perform($0) },
      performUsingAction: { try authority.performAction($0) },
      renderUsingView: { try authority.renderView($0) },
      resolveManagementOptions: { try authority.resolveManagementOptions($0) }
    )
  }
}
