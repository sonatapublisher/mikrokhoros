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

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

/// A v1 head is a small checksum-covered JSON file. The exact bytes following
/// the checksum are hashed, never a platform-specific JSON re-encoding.
/// Ordinary schema 7, 8 and 9 files have no such prefix and use their original
/// decoders. Only a runtime-issued world filename may address a side directory.
enum WorldJournalFiles {
  private static let prefix = Data(#"{"journalVersion":1,"schemaVersion":9,"checksum":""#.utf8)

  /// Check all previously verified files under a reacquired writer lock.
  /// POSIX lstat preserves nanosecond precision and avoids materializing a
  /// Foundation attributes dictionary for every immutable page.
  struct PageStamp: Equatable, Sendable {
    #if canImport(Darwin) || canImport(Glibc)
      let device: UInt64
      let number: UInt64
      let size: Int64
      let modified: Int64
      let modifiedNanos: Int64
      let changed: Int64
      let changedNanos: Int64

      init(path: String) throws {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG)
        else { throw WorldJournal.invalid }
        device = UInt64(truncatingIfNeeded: info.st_dev)
        number = UInt64(info.st_ino)
        size = Int64(info.st_size)
        #if canImport(Darwin)
          let modification = info.st_mtimespec
          let change = info.st_ctimespec
        #else
          let modification = info.st_mtim
          let change = info.st_ctim
        #endif
        modified = Int64(modification.tv_sec)
        modifiedNanos = Int64(modification.tv_nsec)
        changed = Int64(change.tv_sec)
        changedNanos = Int64(change.tv_nsec)
      }
    #else
      let modified: Date
      let number: UInt64?
      let size: Int

      init(path: String) throws {
        let info = try FileManager.default.attributesOfItem(atPath: path)
        guard info[.type] as? FileAttributeType == .typeRegular,
          let date = info[.modificationDate] as? Date,
          let bytes = (info[.size] as? NSNumber)?.intValue
        else { throw WorldJournal.invalid }
        modified = date
        number = (info[.systemFileNumber] as? NSNumber)?.uint64Value
        size = bytes
      }
    #endif

    init(directory: URL, digest: String) throws {
      try self.init(path: directory.appendingPathComponent("\(digest).json").path)
    }
  }

  struct Index: Codable {
    let worldID: String
    let pages: [String]
    let eventCount: Int
    let operationCount: Int
  }

  struct Head: Decodable {
    let index: Index
    let tail: WorldDocument

    private enum CodingKeys: CodingKey { case index, tail }
    private enum SchemaKey: CodingKey { case schemaVersion }

    init(from decoder: Decoder) throws {
      try rejectUnknownWorldFields(
        decoder, allowed: ["journalVersion", "schemaVersion", "checksum", "index", "tail"],
        context: "world journal head")
      let fields = try decoder.container(keyedBy: CodingKeys.self)
      try rejectUnknownWorldFields(
        fields.superDecoder(forKey: .index),
        allowed: ["worldID", "pages", "eventCount", "operationCount"], context: "journal index")
      index = try fields.decode(Index.self, forKey: .index)
      let meta = try fields.nestedContainer(keyedBy: SchemaKey.self, forKey: .tail)
      guard try meta.decode(Int.self, forKey: .schemaVersion) == WorldDocument.currentSchemaVersion
      else { throw WorldJournal.invalid }
      tail = try fields.decode(WorldDocument.self, forKey: .tail)
    }
  }

  static func isHead(_ data: Data) -> Bool { data.starts(with: prefix) }

  static func isManaged(_ url: URL, id: String) -> Bool {
    WorldTurnRun.validID(id) && url.lastPathComponent == "\(id).json"
  }

  static func validDigest(_ name: String) -> Bool {
    name.utf8.count == 64
      && name.utf8.allSatisfy {
        (48...57).contains($0) || (97...102).contains($0)
      }
  }

  static func head(
    index: Index, tail: WorldDocument, maximumBytes: Int
  ) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    var body = Data(#"","index":"#.utf8)
    body.append(try encoder.encode(index))
    body.append(contentsOf: #","tail":"#.utf8)
    let overhead = prefix.count + 64 + body.count + 1
    guard maximumBytes > overhead else { throw WorldJournal.tooLarge }
    body.append(try tail.encodedForStorage(maximumBytes: maximumBytes - overhead))
    body.append(0x7D)
    var result = prefix
    result.append(contentsOf: SHA256Digest.hex(body).utf8)
    result.append(body)
    return result
  }

  static func validateChecksum(_ data: Data) throws {
    let start = prefix.count
    let end = start + 64
    guard isHead(data), data.count > end,
      data[start..<end].elementsEqual(SHA256Digest.hex(data.dropFirst(end)).utf8)
    else { throw WorldJournal.invalid }
  }

  static func directory(for url: URL, create: Bool) throws -> URL {
    let manager = FileManager.default
    let directory = url.deletingPathExtension().appendingPathExtension("journal")
    let parent = try manager.attributesOfItem(atPath: url.deletingLastPathComponent().path)
    guard parent[.type] as? FileAttributeType == .typeDirectory else { throw WorldJournal.invalid }
    if create && !manager.fileExists(atPath: directory.path) {
      #if os(Windows)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
      #else
        try manager.createDirectory(
          at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      #endif
    }
    let info = try manager.attributesOfItem(atPath: directory.path)
    guard info[.type] as? FileAttributeType == .typeDirectory else { throw WorldJournal.invalid }
    return directory
  }

  static func read(_ url: URL, maximumBytes: Int) throws -> Data {
    let info = try FileManager.default.attributesOfItem(atPath: url.path)
    guard info[.type] as? FileAttributeType == .typeRegular,
      let size = (info[.size] as? NSNumber)?.intValue, size >= 0
    else { throw WorldJournal.invalid }
    guard size <= maximumBytes else { throw WorldJournal.tooLarge }
    // Read into Swift-owned storage. Foundation may retain the temporary
    // buffers returned by FileHandle until the end of a long CLI invocation.
    // Never let a file that grew after the stat bypass its byte budget.
    guard let input = InputStream(url: url) else { throw WorldJournal.invalid }
    input.open()
    defer { input.close() }
    var bytes = Data(count: size)
    if size > 0 {
      try bytes.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
        guard let start = buffer.bindMemory(to: UInt8.self).baseAddress else {
          throw WorldJournal.invalid
        }
        var position = 0
        while position < size {
          let count = input.read(start + position, maxLength: min(1_048_576, size - position))
          guard count > 0 else { throw WorldJournal.invalid }
          position += count
        }
      }
    }
    var extra: UInt8 = 0
    guard input.read(&extra, maxLength: 1) == 0 else { throw WorldJournal.invalid }
    return bytes
  }

  static func page(
    in directory: URL, digest: String, maximumBytes: Int
  ) throws -> Data {
    guard validDigest(digest) else { throw WorldJournal.invalid }
    let file = directory.appendingPathComponent("\(digest).json")
    let data = try read(file, maximumBytes: maximumBytes)
    guard SHA256Digest.hex(data) == digest else { throw WorldJournal.invalid }
    return data
  }

  /// True only when this writer installed a new file.
  static func writePage(_ data: Data, digest: String, in directory: URL) throws -> Bool {
    let file = directory.appendingPathComponent("\(digest).json")
    if FileManager.default.fileExists(atPath: file.path) {
      guard try read(file, maximumBytes: data.count) == data else { throw WorldJournal.invalid }
      return false
    }
    try AtomicFileStore.write(data, to: file, lockURL: file.appendingPathExtension("lock"))
    return true
  }
}
