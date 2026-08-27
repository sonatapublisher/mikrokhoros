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

public enum AIProviderProtocolFailure: Error, Equatable, Sendable {
  case resumeNotFound
  case invalidFrame
  case oversizedFrame
  case invalidSequence
  case providerFailure
  case missingFinalResponse
  case outputTooLarge
}

public struct AIProviderParseResult: Equatable, Sendable {
  public let assistantText: String
  public let sessionID: String?

  public init(assistantText: String, sessionID: String? = nil) {
    self.assistantText = assistantText
    self.sessionID = sessionID
  }
}

/// Incremental, fail-closed parser shared by all shipped and custom local adapters.
public struct AIProviderStreamParser {
  private let wireFormat: AIAdapterWireFormat
  private let eventParser: AIAdapterEventParser
  private let maximumFrameBytes: Int
  private let maximumOutputBytes: Int
  private let expectedTerminalRequestID: Int?
  private let expectedRequestID: String?

  private var lineBuffer = Data()
  private var plainOutput = Data()
  private var assistantParts: [String] = []
  private var sessionID: String?
  private var terminalSeen = false
  private var failure: AIProviderProtocolFailure?
  private var threadSeen = false
  private var turnSeen = false
  private var dshReadySeen = false
  private var dshSessionSeen = false
  private var cursorText = ""

  public init(
    wireFormat: AIAdapterWireFormat,
    eventParser: AIAdapterEventParser,
    maximumFrameBytes: Int = 1 * 1_024 * 1_024,
    maximumOutputBytes: Int,
    expectedTerminalRequestID: Int? = nil,
    expectedRequestID: String? = nil
  ) {
    self.wireFormat = wireFormat
    self.eventParser = eventParser
    self.maximumFrameBytes = maximumFrameBytes
    self.maximumOutputBytes = maximumOutputBytes
    self.expectedTerminalRequestID = expectedTerminalRequestID
    self.expectedRequestID = expectedRequestID
  }

  public mutating func ingest(_ chunk: Data) throws {
    if let failure { throw failure }
    if wireFormat == .plainText {
      guard plainOutput.count <= maximumOutputBytes - chunk.count else {
        throw AIProviderProtocolFailure.outputTooLarge
      }
      plainOutput.append(chunk)
      return
    }
    guard lineBuffer.count <= maximumFrameBytes - chunk.count || chunk.contains(0x0A) else {
      throw AIProviderProtocolFailure.oversizedFrame
    }
    lineBuffer.append(chunk)
    while let newline = lineBuffer.firstIndex(of: 0x0A) {
      var frame = lineBuffer.prefix(upTo: newline)
      lineBuffer.removeSubrange(...newline)
      if frame.last == 0x0D { frame = frame.dropLast() }
      if frame.isEmpty { continue }
      guard frame.count <= maximumFrameBytes else {
        throw AIProviderProtocolFailure.oversizedFrame
      }
      try handleFrame(Data(frame))
    }
    if lineBuffer.count > maximumFrameBytes {
      throw AIProviderProtocolFailure.oversizedFrame
    }
  }

  public mutating func finish(exitCode: Int?) throws -> AIProviderParseResult {
    if let failure { throw failure }
    if wireFormat == .plainText {
      guard exitCode == 0 else { throw AIProviderProtocolFailure.providerFailure }
      guard let text = String(data: plainOutput, encoding: .utf8) else {
        throw AIProviderProtocolFailure.invalidFrame
      }
      let output = text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !output.isEmpty else { throw AIProviderProtocolFailure.missingFinalResponse }
      return AIProviderParseResult(assistantText: output)
    }
    if !lineBuffer.isEmpty {
      var residual = lineBuffer
      if residual.last == 0x0D { residual.removeLast() }
      guard residual.count <= maximumFrameBytes else {
        throw AIProviderProtocolFailure.oversizedFrame
      }
      try handleFrame(residual)
      lineBuffer.removeAll(keepingCapacity: false)
    }
    guard exitCode == 0 else { throw AIProviderProtocolFailure.providerFailure }
    guard terminalSeen else { throw AIProviderProtocolFailure.missingFinalResponse }
    let output = assistantParts.joined(separator: separatorForParts)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !output.isEmpty else { throw AIProviderProtocolFailure.missingFinalResponse }
    guard output.utf8.count <= maximumOutputBytes else {
      throw AIProviderProtocolFailure.outputTooLarge
    }
    if let sessionID {
      guard !sessionID.isEmpty, sessionID.count <= 512,
        !sessionID.contains(where: \Character.isNewline)
      else { throw AIProviderProtocolFailure.invalidFrame }
    }
    return AIProviderParseResult(assistantText: output, sessionID: sessionID)
  }

  private var separatorForParts: String {
    switch eventParser {
    case .codex, .claude, .qoder: "\n"
    default: ""
    }
  }

  private mutating func handleFrame(_ data: Data) throws {
    guard let value = try? JSONSerialization.jsonObject(with: data),
      let object = value as? [String: Any]
    else {
      throw AIProviderProtocolFailure.invalidFrame
    }
    switch eventParser {
    case .codex: try handleCodex(object)
    case .opencode: try handleOpenCode(object)
    case .cursor: try handleCursor(object)
    case .claude: try handleClaude(object)
    case .copilot: try handleCopilot(object)
    case .qoder: try handleQoder(object)
    case .acp: try handleACP(object)
    case .pi: try handlePi(object)
    case .dsh: try handleDSH(object)
    case .plain: throw AIProviderProtocolFailure.invalidFrame
    }
  }

  private mutating func handleCodex(_ object: [String: Any]) throws {
    guard let type = object["type"] as? String else {
      throw AIProviderProtocolFailure.invalidFrame
    }
    switch type {
    case "thread.started":
      guard !threadSeen, let id = object["thread_id"] as? String, !id.isEmpty else {
        throw AIProviderProtocolFailure.invalidSequence
      }
      threadSeen = true
      sessionID = id
    case "turn.started":
      guard threadSeen, !turnSeen, !terminalSeen else {
        throw AIProviderProtocolFailure.invalidSequence
      }
      turnSeen = true
    case "item.started", "item.updated":
      guard turnSeen, !terminalSeen else { throw AIProviderProtocolFailure.invalidSequence }
    case "item.completed":
      guard turnSeen, !terminalSeen, let item = object["item"] as? [String: Any],
        let itemType = item["type"] as? String
      else { throw AIProviderProtocolFailure.invalidSequence }
      if itemType == "agent_message" {
        guard let text = item["text"] as? String, !text.isEmpty else {
          throw AIProviderProtocolFailure.invalidFrame
        }
        try appendAssistant(text)
      }
    // command_execution, reasoning, error-item, MCP and status items are
    // deliberately excluded from final world-action text.
    case "turn.completed":
      guard turnSeen, !terminalSeen else { throw AIProviderProtocolFailure.invalidSequence }
      terminalSeen = true
    case "error", "turn.failed":
      let message = providerErrorText(object)
      failure = isResumeNotFound(message) ? .resumeNotFound : .providerFailure
      throw failure!
    default:
      throw AIProviderProtocolFailure.invalidFrame
    }
  }

  private mutating func handleOpenCode(_ object: [String: Any]) throws {
    guard let type = object["type"] as? String else {
      throw AIProviderProtocolFailure.invalidFrame
    }
    if let foundSession = object["sessionID"] as? String, !foundSession.isEmpty {
      if let sessionID, sessionID != foundSession {
        throw AIProviderProtocolFailure.invalidSequence
      }
      sessionID = foundSession
    }
    switch type {
    case "step_start":
      guard !terminalSeen else { throw AIProviderProtocolFailure.invalidSequence }
      turnSeen = true
    case "text":
      guard turnSeen, !terminalSeen, let part = object["part"] as? [String: Any],
        let text = part["text"] as? String
      else { throw AIProviderProtocolFailure.invalidSequence }
      try appendAssistant(text)
    case "tool_use":
      guard turnSeen, !terminalSeen else { throw AIProviderProtocolFailure.invalidSequence }
    case "step_finish":
      guard turnSeen, !terminalSeen else { throw AIProviderProtocolFailure.invalidSequence }
      terminalSeen = true
    case "error":
      let message = providerErrorText(object)
      failure = isResumeNotFound(message) ? .resumeNotFound : .providerFailure
      throw failure!
    default:
      throw AIProviderProtocolFailure.invalidFrame
    }
  }

  private mutating func handleCursor(_ object: [String: Any]) throws {
    guard let type = object["type"] as? String else {
      throw AIProviderProtocolFailure.invalidFrame
    }
    switch type {
    case "system":
      guard !terminalSeen else { throw AIProviderProtocolFailure.invalidSequence }
    case "assistant":
      guard !terminalSeen, let message = object["message"] else {
        throw AIProviderProtocolFailure.invalidSequence
      }
      let text = extractAssistantContent(message)
      guard !text.isEmpty else { throw AIProviderProtocolFailure.invalidFrame }
      if object["timestamp_ms"] is NSNumber {
        cursorText += text
        try appendAssistant(text)
      } else if text.hasPrefix(cursorText) {
        let suffix = String(text.dropFirst(cursorText.count))
        cursorText = text
        if !suffix.isEmpty { try appendAssistant(suffix) }
      }
    case "result":
      guard !terminalSeen else { throw AIProviderProtocolFailure.invalidSequence }
      terminalSeen = true
    case "error":
      failure = .providerFailure
      throw failure!
    default:
      throw AIProviderProtocolFailure.invalidFrame
    }
  }

  private mutating func handleClaude(_ object: [String: Any]) throws {
    guard let type = object["type"] as? String else {
      throw AIProviderProtocolFailure.invalidFrame
    }
    switch type {
    case "system", "stream_event", "user":
      guard !terminalSeen else { throw AIProviderProtocolFailure.invalidSequence }
    case "assistant":
      guard !terminalSeen else { throw AIProviderProtocolFailure.invalidSequence }
      if let message = object["message"] as? [String: Any],
        let content = message["content"] as? [Any]
      {
        for blockValue in content {
          guard let block = blockValue as? [String: Any], block["type"] as? String == "text",
            let text = block["text"] as? String
          else { continue }
          try appendAssistant(text)
        }
      }
    case "result":
      guard !terminalSeen else { throw AIProviderProtocolFailure.invalidSequence }
      if object["is_error"] as? Bool == true {
        let message = providerErrorText(object)
        failure = isResumeNotFound(message) ? .resumeNotFound : .providerFailure
        throw failure!
      }
      if let result = object["result"] as? String, !result.isEmpty {
        assistantParts = []
        try appendAssistant(result)
      }
      terminalSeen = true
    default:
      throw AIProviderProtocolFailure.invalidFrame
    }
  }

  private mutating func handleQoder(_ object: [String: Any]) throws {
    guard let type = object["type"] as? String else {
      throw AIProviderProtocolFailure.invalidFrame
    }
    switch type {
    case "system", "stream_event", "user": break
    case "assistant":
      if let message = object["message"] as? [String: Any] {
        let text = message["content"].map { extractAssistantContent($0) } ?? ""
        if !text.isEmpty { try appendAssistant(text) }
      }
    case "result":
      if object["is_error"] as? Bool == true {
        throw AIProviderProtocolFailure.providerFailure
      }
      terminalSeen = true
    default:
      throw AIProviderProtocolFailure.invalidFrame
    }
  }

  private mutating func handleCopilot(_ object: [String: Any]) throws {
    guard let type = object["type"] as? String else {
      throw AIProviderProtocolFailure.invalidFrame
    }
    let data = object["data"] as? [String: Any] ?? [:]
    switch type {
    case "session.tools_updated", "assistant.turn_start", "assistant.reasoning_delta",
      "tool.execution_start", "tool.execution_complete", "user.message":
      guard !terminalSeen else { throw AIProviderProtocolFailure.invalidSequence }
    case "assistant.message_delta":
      guard !terminalSeen, let text = data["deltaContent"] as? String else {
        throw AIProviderProtocolFailure.invalidSequence
      }
      try appendAssistant(text)
    case "result":
      guard !terminalSeen else { throw AIProviderProtocolFailure.invalidSequence }
      let success = object["success"] as? Bool == true
      let exit = (object["exitCode"] as? NSNumber)?.intValue
      guard success || exit == 0 else { throw AIProviderProtocolFailure.providerFailure }
      terminalSeen = true
    default:
      // Ephemeral session and turn-boundary events are status-only.
      if !(object["ephemeral"] as? Bool == true) {
        throw AIProviderProtocolFailure.invalidFrame
      }
    }
  }

  private mutating func handleACP(_ object: [String: Any]) throws {
    if let method = object["method"] as? String {
      switch method {
      case "session/update":
        guard let params = object["params"] as? [String: Any],
          let update = params["update"] as? [String: Any],
          let kind = update["sessionUpdate"] as? String
        else { throw AIProviderProtocolFailure.invalidFrame }
        if kind == "agent_message_chunk" {
          let text = extractText(update)
          if !text.isEmpty { try appendCumulativeOrDelta(text) }
        } else if kind == "agent_thought_chunk" || kind.hasPrefix("tool_")
          || ["turn_start", "turn_end", "plan", "available_commands_update"]
            .contains(kind)
        {
          return
        } else {
          throw AIProviderProtocolFailure.invalidFrame
        }
      case "session/request_permission":
        // The dialogue engine handles and auto-approves this request. It is not text.
        guard object["id"] != nil else { throw AIProviderProtocolFailure.invalidFrame }
      default:
        throw AIProviderProtocolFailure.invalidFrame
      }
      return
    }
    guard object["jsonrpc"] as? String == "2.0", object["error"] == nil,
      let id = (object["id"] as? NSNumber)?.intValue,
      object["result"] is [String: Any]
    else {
      throw AIProviderProtocolFailure.providerFailure
    }
    if let expectedTerminalRequestID, id == expectedTerminalRequestID {
      terminalSeen = true
    }
  }

  private mutating func handlePi(_ object: [String: Any]) throws {
    guard let type = object["type"] as? String else {
      throw AIProviderProtocolFailure.invalidFrame
    }
    switch type {
    case "agent_start", "turn_start", "message_end", "tool_execution_start",
      "tool_execution_end", "compaction_start", "auto_retry_start":
      guard !terminalSeen else { throw AIProviderProtocolFailure.invalidSequence }
    case "message_update":
      guard !terminalSeen,
        let event = object["assistantMessageEvent"] as? [String: Any],
        let eventType = event["type"] as? String
      else { throw AIProviderProtocolFailure.invalidFrame }
      if eventType == "text_delta", let text = event["delta"] as? String {
        try appendAssistant(text)
      } else if eventType == "error" {
        throw AIProviderProtocolFailure.providerFailure
      }
    case "turn_end":
      if let message = object["message"] as? [String: Any],
        message["stopReason"] as? String == "error"
      {
        throw AIProviderProtocolFailure.providerFailure
      }
    case "agent_end": terminalSeen = true
    case "extension_error": throw AIProviderProtocolFailure.providerFailure
    case "auto_retry_end":
      if object["success"] as? Bool == false { throw AIProviderProtocolFailure.providerFailure }
    default: throw AIProviderProtocolFailure.invalidFrame
    }
  }

  private mutating func handleDSH(_ object: [String: Any]) throws {
    guard (object["v"] as? NSNumber)?.intValue == 1,
      let type = object["type"] as? String
    else { throw AIProviderProtocolFailure.invalidFrame }
    if let expectedRequestID, let found = object["request_id"] as? String,
      found != expectedRequestID
    {
      throw AIProviderProtocolFailure.invalidSequence
    }
    switch type {
    case "ready":
      guard !dshReadySeen, object["runtime"] as? String == "open-design" else {
        throw AIProviderProtocolFailure.invalidSequence
      }
      dshReadySeen = true
    case "session":
      guard dshReadySeen, !dshSessionSeen, let id = object["session_id"] as? String else {
        throw AIProviderProtocolFailure.invalidSequence
      }
      dshSessionSeen = true
      sessionID = id
    case "text":
      guard dshSessionSeen, let text = object["content"] as? String else {
        throw AIProviderProtocolFailure.invalidSequence
      }
      try appendAssistant(text)
    case "thinking", "tool_call", "tool_result", "usage":
      guard dshSessionSeen else { throw AIProviderProtocolFailure.invalidSequence }
    case "result":
      guard dshSessionSeen, !terminalSeen,
        let status = object["status"] as? String,
        let id = object["session_id"] as? String, id == sessionID
      else { throw AIProviderProtocolFailure.invalidSequence }
      if object["resume_rejected"] as? Bool == true {
        throw AIProviderProtocolFailure.resumeNotFound
      }
      guard status == "completed" else { throw AIProviderProtocolFailure.providerFailure }
      if let output = object["output"] as? String, !output.isEmpty {
        assistantParts = []
        try appendAssistant(output)
      }
      terminalSeen = true
    case "protocol_error": throw AIProviderProtocolFailure.providerFailure
    default: throw AIProviderProtocolFailure.invalidFrame
    }
  }

  private mutating func appendCumulativeOrDelta(_ text: String) throws {
    let accumulated = assistantParts.joined()
    if text.hasPrefix(accumulated) {
      try appendAssistant(String(text.dropFirst(accumulated.count)))
    } else {
      try appendAssistant(text)
    }
  }

  private mutating func appendAssistant(_ text: String) throws {
    guard !text.isEmpty else { return }
    let currentBytes = assistantParts.reduce(0) { $0 + $1.utf8.count }
    guard currentBytes <= maximumOutputBytes - text.utf8.count else {
      throw AIProviderProtocolFailure.outputTooLarge
    }
    assistantParts.append(text)
  }
}

private func providerErrorText(_ object: [String: Any]) -> String {
  for key in ["message", "error", "result", "errors"] {
    guard let value = object[key] else { continue }
    let text = extractText(value)
    if !text.isEmpty { return text }
  }
  return "provider failure"
}

private func isResumeNotFound(_ message: String) -> Bool {
  let normalized = message.lowercased()
  let missing =
    normalized.contains("not found") || normalized.contains("does not exist")
    || normalized.contains("no saved") || normalized.contains("unknown session")
  let session =
    normalized.contains("session") || normalized.contains("thread")
    || normalized.contains("conversation") || normalized.contains("rollout")
  return missing && session
}

private func extractText(_ value: Any, depth: Int = 0) -> String {
  guard depth <= 4 else { return "" }
  if let string = value as? String { return string }
  if let array = value as? [Any] {
    return array.map { extractText($0, depth: depth + 1) }.joined()
  }
  guard let object = value as? [String: Any] else { return "" }
  for key in [
    "text", "delta", "content", "message", "output", "answer", "value", "body", "parts", "choices",
  ] {
    guard let nested = object[key] else { continue }
    let text = extractText(nested, depth: depth + 1)
    if !text.isEmpty { return text }
  }
  return ""
}

/// Reads assistant prose while refusing to traverse tool/thought/result
/// blocks whose payload may itself contain action-looking strings.
private func extractAssistantContent(_ value: Any, depth: Int = 0) -> String {
  guard depth <= 4 else { return "" }
  if let string = value as? String { return string }
  if let array = value as? [Any] {
    return array.compactMap { candidate -> String? in
      if let block = candidate as? [String: Any], let type = block["type"] as? String {
        guard ["text", "output_text", "assistant_text"].contains(type) else { return nil }
        return block["text"].map { extractAssistantContent($0, depth: depth + 1) }
      }
      return extractAssistantContent(candidate, depth: depth + 1)
    }.joined()
  }
  guard let object = value as? [String: Any] else { return "" }
  if let type = object["type"] as? String,
    !["text", "output_text", "assistant_text", "message", "assistant"].contains(type)
  {
    return ""
  }
  for key in ["text", "content", "message", "parts"] {
    guard let nested = object[key] else { continue }
    let text = extractAssistantContent(nested, depth: depth + 1)
    if !text.isEmpty { return text }
  }
  return ""
}
