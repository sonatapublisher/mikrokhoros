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

/// The filename commits to the exact bytes. A page also commits to its
/// position and predecessor so valid pages cannot be permuted or spliced
/// from a different world. The operation index is derived from the events.
struct WorldJournalPage: Decodable {
  let version: Int
  let worldID: String
  let ordinal: Int
  let previous: String?
  let events: [WorldEvent]
  let runs: [WorldTurnRun]

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case version, worldID, ordinal, previous, events, runs
  }

  init(from decoder: Decoder) throws {
    try rejectUnknownWorldFields(
      decoder, allowed: Set(CodingKeys.allCases.map(\.rawValue)), context: "world journal page")
    let fields = try decoder.container(keyedBy: CodingKeys.self)
    version = try fields.decode(Int.self, forKey: .version)
    worldID = try fields.decode(String.self, forKey: .worldID)
    ordinal = try fields.decode(Int.self, forKey: .ordinal)
    previous = try fields.decodeIfPresent(String.self, forKey: .previous)
    try validateCurrentMaterializationEvidence(
      fields.decode(JSONValue.self, forKey: .events), context: "world.events")
    events = try fields.decode([WorldEvent].self, forKey: .events)
    runs = try fields.decode([WorldTurnRun].self, forKey: .runs)
  }

  init(
    _ slice: ArraySlice<WorldEvent>, worldID: String, journal: WorldJournal,
    indexedOperations: Set<String>
  ) {
    version = 1
    self.worldID = worldID
    ordinal = journal.pages.count
    previous = journal.pages.last
    var remaining = slice
    var retained: [WorldEvent] = []
    var runs: [WorldTurnRun] = []
    var table: [WorldTurnPattern: Int] = [:]
    while let event = remaining.first {
      if let (pattern, envelope, invocation) = WorldTurnPattern.match(remaining, worldID: worldID),
        !indexedOperations.contains(envelope.operationID)
      {
        if runs.last?.before != retained.count {
          runs.append(WorldTurnRun(before: retained.count))
          table.removeAll(keepingCapacity: true)
        }
        runs[runs.count - 1].append(pattern, envelope, invocation: invocation, lookup: &table)
        remaining = remaining.dropFirst(pattern.command == nil ? 1 : 2)
      } else {
        retained.append(event)
        remaining = remaining.dropFirst()
      }
    }
    events = retained
    self.runs = runs
  }

  func encoded(maximumBytes: Int) throws -> Data {
    var json = try BoundedWorldJSON(maximumBytes: maximumBytes)
    try json.key("events")
    try json.array(events)
    try json.key("ordinal")
    try json.value(ordinal)
    if let previous {
      try json.key("previous")
      try json.value(previous)
    }
    try json.key("runs")
    try json.array(runs)
    try json.key("version")
    try json.value(version)
    try json.key("worldID")
    try json.value(worldID)
    return try json.finish()
  }
}
