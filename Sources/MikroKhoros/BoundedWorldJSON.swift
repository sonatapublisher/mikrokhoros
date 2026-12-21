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

/// One bounded JSON object per file. A portable single-file copy can stream
/// the logical history through this writer without expanding both arrays.
struct BoundedWorldJSON {
  private var bytes = Data()
  private let encoder: JSONEncoder
  private let maximumBytes: Int

  init(maximumBytes: Int) throws {
    guard maximumBytes >= 2 else { throw Self.tooLarge }
    self.maximumBytes = maximumBytes
    encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    bytes.append(0x7B)  // {
  }

  private static var tooLarge: MikroKhorosError {
    .persistence("world exceeds the configured byte limit")
  }

  private mutating func append(_ part: Data) throws {
    guard part.count <= maximumBytes - bytes.count else { throw Self.tooLarge }
    bytes.append(part)
  }

  private mutating func separator(_ byte: UInt8) throws {
    guard bytes.count < maximumBytes else { throw Self.tooLarge }
    bytes.append(byte)
  }

  mutating func key(_ name: String) throws {
    if bytes.count > 1 { try separator(0x2C) }
    try append(encoder.encode(name))
    try separator(0x3A)
  }

  mutating func value<T: Encodable>(_ value: T) throws {
    try append(encoder.encode(value))
  }

  mutating func array<T: Encodable>(_ items: [T]) throws {
    // Even a one-byte JSON value needs a comma or a closing bracket.
    guard items.count <= (maximumBytes - bytes.count) / 2 else { throw Self.tooLarge }
    try separator(0x5B)
    for start in stride(from: 0, to: items.count, by: 32) {
      if start != 0 { try separator(0x2C) }
      let chunk = try encoder.encode(Array(items[start...].prefix(32)))
      guard chunk.first == 0x5B, chunk.last == 0x5D else {
        throw MikroKhorosError.persistence("invalid encoded world array")
      }
      try append(chunk.dropFirst().dropLast())
    }
    try separator(0x5D)
  }

  mutating func chunk(_ part: WorldExportChunk) throws {
    if part.first { try key(part.key) } else { try separator(0x2C) }
    var data = part.data
    if !part.first { data = data.dropFirst() }
    if !part.last { data = data.dropLast() }
    try append(data)
  }

  mutating func finish() throws -> Data {
    try separator(0x7D)
    return bytes
  }
}
