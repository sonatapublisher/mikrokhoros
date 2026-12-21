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

/// One complete scalar/object field or an independently encoded slice of an
/// array. Concatenating array interiors produces the portable schema-9
/// document, including the complete ordered operation index.
package struct WorldExportChunk {
  package let key: String
  package let data: Data
  package let first: Bool
  package let last: Bool
}

extension WorldDocument {
  package func forEachExportChunk(_ write: (WorldExportChunk) throws -> Void) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601

    func array<T: Encodable>(_ key: String, count: Int, select: (WorldEvent) -> T?) throws {
      var sent = 0
      var items: [T] = []
      func flush() throws {
        try write(
          WorldExportChunk(
            key: key, data: encoder.encode(items), first: sent == 0,
            last: sent + items.count == count))
        sent += items.count
        items.removeAll(keepingCapacity: true)
      }
      try forEachJournalEvent { event in
        guard let item = select(event) else { return }
        items.append(item)
        if items.count == 64 { try flush() }
      }
      if !items.isEmpty || count == 0 { try flush() }
      guard sent == count else { throw WorldJournal.invalid }
    }

    try encodeFields(expandJournal: false) { key, value in
      switch key {
      case .events:
        try array(key.rawValue, count: eventCount) { $0 }
      case .operations:
        try array(key.rawValue, count: operationCount) { event -> WorldOperationEnvelope? in
          guard case .operationEnvelope(let envelope) = event else { return nil }
          return envelope
        }
      default:
        try write(
          WorldExportChunk(key: key.rawValue, data: encoder.encode(value), first: true, last: true))
      }
    }
  }
}
