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

/// One entry for the usual single-action turn. A batch allocates a secondary
/// index only when it actually has more than one envelope. Positions always
/// refer to the ordered operation array, never to copies of the effects.
struct WorldOperationIndex {
  private struct Entry {
    let action: UInt64
    let position: Int
    var others: [UInt64: Int]?
  }

  private var entries: [String: Entry] = [:]

  init() {}

  init(_ operations: [WorldOperationEnvelope]) throws {
    entries.reserveCapacity(operations.count)
    for (position, envelope) in operations.enumerated() {
      guard insert(envelope, at: position) else {
        throw MikroKhorosError.persistence("the world contains duplicate operation envelopes")
      }
    }
  }

  mutating func insert(_ envelope: WorldOperationEnvelope, at position: Int) -> Bool {
    let id = envelope.operationID
    let action = envelope.actionIndex
    if let first = entries[id]?.action {
      guard first != action, entries[id]?.others?[action] == nil else { return false }
      if entries[id]?.others == nil { entries[id]?.others = [:] }
      entries[id]?.others?[action] = position
    } else {
      entries[id] = Entry(action: action, position: position)
    }
    return true
  }

  func position(id: String, action: UInt64) -> Int? {
    guard let entry = entries[id] else { return nil }
    return action == entry.action ? entry.position : entry.others?[action]
  }

  func positions(id: String) -> [Int] {
    guard let entry = entries[id] else { return [] }
    guard let others = entry.others else { return [entry.position] }
    return [entry.position] + others.values
  }
}

/// The visible activity window is derived. Eviction must never drop journal
/// records or shift 10,000 retained values for each subsequent turn.
struct WorldActivityWindow {
  private static let capacity = 10_000
  private var records: [ActivityRecord] = []
  private var oldest = 0

  mutating func append(_ additions: [ActivityRecord]) {
    for item in additions {
      if records.count < Self.capacity {
        records.append(item)
      } else {
        records[oldest] = item
        oldest += 1
        if oldest == Self.capacity { oldest = 0 }
      }
    }
  }

  var ordered: [ActivityRecord] {
    guard oldest > 0 else { return records }
    return Array(records[oldest...] + records[..<oldest])
  }
}
