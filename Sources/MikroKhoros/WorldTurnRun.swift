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

/// A lossless encoding of single commands with no signed effects or
/// acknowledgements and at most one invocation ID. Extra entropy, receipts,
/// structural events and richer envelopes use the regular WorldEvent codec.
/// A pattern is shared within one page. It carries the original command, not
/// a replacement outcome or an independently writable agent position.
struct WorldTurnPattern: Equatable, Hashable, Sendable, Codable {
  let agent: String
  let command: String?
  let failure: String?
  let drained: Bool

  /// Swift String equality treats canonically equivalent Unicode as equal.
  /// A shared pattern must preserve the exact command bytes, including the
  /// spelling of arguments that an object can persist as private state.
  static func == (lhs: Self, rhs: Self) -> Bool {
    guard lhs.agent == rhs.agent, lhs.failure == rhs.failure, lhs.drained == rhs.drained else {
      return false
    }
    switch (lhs.command, rhs.command) {
    case (nil, nil): return true
    case (.some(let a), .some(let b)): return a.utf8.elementsEqual(b.utf8)
    default: return false
    }
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(agent)
    hasher.combine(failure)
    hasher.combine(drained)
    if let command { hasher.combine(Data(command.utf8)) }
  }

  private static let primitives: Set<String> = [
    "move", "holding", "inspect", "pickup", "drop", "backpack", "container", "object",
  ]

  var operation: String {
    guard let command else { return "action" }
    return String(command.prefix { !$0.isWhitespace }).lowercased()
  }

  var valid: Bool {
    guard InventoryIdentity.isValid(agent) else { return false }
    if let command {
      return failure == nil && command.utf8.count <= 4_096
        && Self.primitives.contains(operation) && !command.contains(where: \.isNewline)
        && !command.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    }
    guard !drained, let failure else { return false }
    return !failure.isEmpty && failure.utf8.count <= 128
      && failure.utf8.allSatisfy {
        (97...122).contains($0) || (48...57).contains($0) || $0 == 46 || $0 == 95
      }
  }

  func action(id: String, invocation: String?) -> WorldEvent? {
    guard let command else { return nil }
    return .actions(
      operationID: id, agentID: agent, commands: [command], actionIndexes: [0],
      drainedBroadcasts: drained, generatedIDs: invocation.map { [id, $0] } ?? [id],
      generatedDates: [])
  }

  func activity(id: String, time: Date) -> ActivityRecord {
    ActivityRecord(
      id: "\(id)-activity-1", timestamp: time, agentID: agent, operation: operation,
      success: command != nil, code: failure)
  }

  func envelope(id: String, time: Date, worldID: String) -> WorldOperationEnvelope {
    WorldOperationEnvelope(
      operationID: id, worldID: worldID, actor: CreditActor.agent.rawValue, timestamp: time,
      activity: [activity(id: id, time: time)])
  }

  /// Compare the expansion with the complete original before dropping a
  /// single field. New event or envelope fields must opt in to compression.
  static func match(
    _ events: ArraySlice<WorldEvent>, worldID: String
  ) -> (pattern: Self, envelope: WorldOperationEnvelope, invocation: String?)? {
    guard let event = events.first else { return nil }
    let pattern: Self
    let envelope: WorldOperationEnvelope
    var invocation: String?
    switch event {
    case .actions(let id, let agent, let commands, _, let drained, let tape, _):
      guard commands.count == 1, events.count > 1,
        case .operationEnvelope(let next) = events[events.startIndex + 1],
        next.operationID == id
      else { return nil }
      pattern = Self(agent: agent, command: commands[0], failure: nil, drained: drained)
      if pattern.operation == "object" {
        guard tape.count == 2, WorldTurnRun.validID(tape[1]), tape[1] != id else { return nil }
        invocation = tape[1]
      }
      guard pattern.action(id: id, invocation: invocation) == event else { return nil }
      envelope = next
    case .operationEnvelope(let failed):
      guard failed.activity.count == 1, let item = failed.activity.first,
        !item.success, let code = item.code, let agent = item.agentID
      else { return nil }
      pattern = Self(agent: agent, command: nil, failure: code, drained: false)
      envelope = failed
    default:
      return nil
    }
    guard pattern.valid, WorldTurnRun.validID(envelope.operationID),
      WorldTurnRun.validTime(envelope.timestamp),
      pattern.envelope(id: envelope.operationID, time: envelope.timestamp, worldID: worldID)
        == envelope
    else { return nil }
    return (pattern, envelope, invocation)
  }
}

/// A run starts just before the corresponding resident event. Parallel
/// columns retain a distinct identity, time and pattern for every turn.
/// Dates on disk have the same second precision as schema 9 ISO 8601 dates.
struct WorldTurnRun: Equatable, Sendable, Codable {
  var before: Int
  var patterns: [WorldTurnPattern] = []
  var choices: [Int] = []
  var ids: [String] = []
  // Omit this column entirely in pages of ordinary primitive commands.
  var invocations: [String?] = []
  // Preserve the exact live value when a save mounts a new page. Only
  // the disk representation adopts the schema-9 whole-second precision.
  var seconds: [Date] = []

  static func validID(_ id: String) -> Bool {
    id.utf8.count == 32
      && id.utf8.allSatisfy {
        (48...57).contains($0) || (97...102).contains($0)
      }
  }

  static func validTime(_ date: Date) -> Bool {
    (0..<253_402_300_800).contains(date.timeIntervalSince1970)
  }

  mutating func append(
    _ pattern: WorldTurnPattern, _ envelope: WorldOperationEnvelope, invocation: String?,
    lookup: inout [WorldTurnPattern: Int]
  ) {
    let code: Int
    if let existing = lookup[pattern] {
      code = existing
    } else {
      code = patterns.count
      patterns.append(pattern)
      lookup[pattern] = code
    }
    choices.append(code)
    if invocation != nil && invocations.isEmpty {
      invocations = Array(repeating: nil, count: ids.count)
    }
    if invocation != nil || !invocations.isEmpty { invocations.append(invocation) }
    ids.append(envelope.operationID)
    seconds.append(envelope.timestamp)
  }

  func validate() throws -> Int {
    guard !ids.isEmpty, ids.count <= WorldJournal.pageEventLimit, patterns.count <= ids.count,
      invocations.isEmpty || invocations.count == ids.count,
      ids.count == seconds.count, seconds.count == choices.count, patterns.allSatisfy(\.valid),
      ids.allSatisfy(Self.validID), seconds.allSatisfy(Self.validTime)
    else { throw WorldJournal.invalid }
    var count = 0
    var next = 0
    for (index, code) in choices.enumerated() {
      guard patterns.indices.contains(code), code <= next else { throw WorldJournal.invalid }
      if code == next { next += 1 }
      let invocation = invocation(at: index)
      if patterns[code].operation == "object" {
        guard let invocation, Self.validID(invocation), invocation != ids[index] else {
          throw WorldJournal.invalid
        }
      } else if invocation != nil {
        throw WorldJournal.invalid
      }
      count += patterns[code].command == nil ? 1 : 2
    }
    guard next == patterns.count else { throw WorldJournal.invalid }
    return count
  }

  /// Both columns draw fresh identities from the same runtime source.
  /// Reserve them together, including across immutable page boundaries.
  func reserveIdentities(in seen: inout Set<String>) throws {
    for id in ids {
      guard seen.insert(id).inserted else {
        throw MikroKhorosError.persistence("the world contains duplicate sealed operations")
      }
    }
    for case let id? in invocations {
      guard seen.insert(id).inserted else {
        throw MikroKhorosError.persistence("the world repeats a sealed invocation identity")
      }
    }
  }

  func invocation(at index: Int) -> String? {
    invocations.isEmpty ? nil : invocations[index]
  }

  func timestamp(at index: Int) -> Date {
    seconds[index]
  }

}

extension WorldTurnPattern {
  init(from decoder: Decoder) throws {
    try rejectUnknownWorldFields(
      decoder, allowed: ["agent", "command", "failure", "drained"], context: "turn pattern")
    let fields = try decoder.container(keyedBy: CodingKeys.self)
    agent = try fields.decode(String.self, forKey: .agent)
    command = try fields.decodeIfPresent(String.self, forKey: .command)
    failure = try fields.decodeIfPresent(String.self, forKey: .failure)
    drained = try fields.decode(Bool.self, forKey: .drained)
  }
}

extension WorldTurnRun {
  private enum CodingKeys: CodingKey { case before, patterns, choices, ids, invocations, seconds }

  init(from decoder: Decoder) throws {
    try rejectUnknownWorldFields(
      decoder, allowed: ["before", "patterns", "choices", "ids", "invocations", "seconds"],
      context: "turn run")
    let fields = try decoder.container(keyedBy: CodingKeys.self)
    before = try fields.decode(Int.self, forKey: .before)
    patterns = try fields.decode([WorldTurnPattern].self, forKey: .patterns)
    choices = try fields.decode([Int].self, forKey: .choices)
    ids = try fields.decode([String].self, forKey: .ids)
    invocations = try fields.decodeIfPresent([String?].self, forKey: .invocations) ?? []
    let values = try fields.decode([Int64].self, forKey: .seconds)
    guard values.count <= WorldJournal.pageEventLimit else { throw WorldJournal.invalid }
    seconds = values.map { Date(timeIntervalSince1970: TimeInterval($0)) }
  }

  func encode(to encoder: Encoder) throws {
    var fields = encoder.container(keyedBy: CodingKeys.self)
    try fields.encode(before, forKey: .before)
    try fields.encode(patterns, forKey: .patterns)
    try fields.encode(choices, forKey: .choices)
    try fields.encode(ids, forKey: .ids)
    if !invocations.isEmpty { try fields.encode(invocations, forKey: .invocations) }
    try fields.encode(seconds.map { Int64($0.timeIntervalSince1970) }, forKey: .seconds)
  }
}
