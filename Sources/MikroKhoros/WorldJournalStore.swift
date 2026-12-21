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

/// Only the head participates as a mutable product transaction target.
/// Every sealed page is written and synchronized before publishing the head.
/// A failed write can discard its new pages while the head is still locked.
enum WorldJournalStore {
  private typealias Files = WorldJournalFiles

  static func open(
    _ data: Data, at url: URL, maximumBytes: Int, decoder: JSONDecoder
  ) throws -> WorldDocument {
    try Files.validateChecksum(data)
    let head = try decoder.decode(Files.Head.self, from: data)
    let index = head.index
    guard Files.isManaged(url, id: index.worldID), index.worldID == head.tail.worldID,
      !index.pages.isEmpty, index.pages.count <= WorldJournal.maximumPages,
      index.eventCount > 0, index.eventCount <= WorldJournal.maximumEvents,
      (0...index.eventCount).contains(index.operationCount),
      head.tail.residentEvents.count < WorldJournal.pageEventLimit,
      head.tail.credit?.chain.isEmpty != false
    else { throw WorldJournal.invalid }
    let directory = try Files.directory(for: url, create: false)
    var journal = WorldJournal(url: url.standardizedFileURL, headDigest: SHA256Digest.hex(data))
    var events: [WorldEvent] = []
    var operations: [WorldOperationEnvelope] = []
    for digest in index.pages {
      let remaining = WorldJournal.maximumPageBytesTotal - journal.pageBytes
      let bytes = try Files.page(
        in: directory, digest: digest, maximumBytes: min(remaining, maximumBytes))
      let page = try decoder.decode(WorldJournalPage.self, from: bytes)
      guard page.worldID == index.worldID else { throw WorldJournal.invalid }
      try journal.append(
        page: page, digest: digest, bytes: bytes.count, events: &events, operations: &operations)
      journal.pageStamps.append(try Files.PageStamp(directory: directory, digest: digest))
    }
    var result = head.tail
    events.append(contentsOf: result.residentEvents)
    operations.append(contentsOf: result.residentOperations)
    result.residentEvents = events
    result.residentOperations = operations
    result.journal = journal
    guard result.eventCount == index.eventCount, result.operationCount == index.operationCount,
      events.count <= WorldJournal.maximumResidentEvents
    else { throw WorldJournal.invalid }
    if let credit = result.credit {
      result.credit = credit.replacingJournalChain(operations.flatMap(\.signedCreditRecords))
    }
    try validateIndexes(result)
    return result
  }

  /// Check the two secondary indexes before deduplicating them. A caller
  /// cannot turn inconsistent input into an apparently valid world by saving it.
  private static func validateIndexes(_ document: WorldDocument) throws {
    var operations = document.residentOperations.makeIterator()
    var signed = (document.credit?.chain ?? []).makeIterator()
    for event in document.residentEvents {
      guard case .operationEnvelope(let envelope) = event else { continue }
      guard operations.next() == envelope else { throw WorldJournal.invalid }
      for record in envelope.signedCreditRecords {
        guard signed.next() == record else { throw WorldJournal.invalid }
      }
    }
    guard operations.next() == nil, signed.next() == nil else { throw WorldJournal.invalid }
  }

  private static func checkCapacity(
    _ name: String, _ count: Int, maximum: Int
  ) throws {
    guard count > maximum else { return }
    throw MikroKhorosError.runtime(
      "world.journal_limit", "world journal capacity reached for \(name)",
      details: ["limit": name, "maximum": String(maximum), "requested": String(count)],
      suggestions: [
        "check world status and keep the last committed input position",
        "export the existing world and start a new world for a separate run",
      ])
  }

  /// Run under the destination writer lock, including after a caller
  /// replaces a segmented history with an ordinary single-file document.
  private static func checkBase(
    _ document: WorldDocument, at url: URL, maximumBytes: Int
  ) throws {
    let expected: String
    if let origin = document.journal, origin.url == url.standardizedFileURL,
      let digest = origin.headDigest
    {
      try document.checkJournalFiles()
      expected = digest
    } else if let origin = document.detachedHead, origin.url == url.standardizedFileURL {
      expected = origin.digest
    } else {
      return
    }
    let committed = try Files.read(url, maximumBytes: maximumBytes)
    guard SHA256Digest.hex(committed) == expected else {
      throw MikroKhorosError.persistence("the world changed since its journal was loaded")
    }
  }

  static func persist(
    _ document: WorldDocument, to url: URL, maximumBytes: Int
  ) throws -> WorldDocument {
    guard maximumBytes >= 2 else { throw WorldJournal.tooLarge }
    let managed = Files.isManaged(url, id: document.worldID)
    if !managed || (document.journal == nil && document.eventCount < WorldJournal.pageEventLimit) {
      do {
        let bytes = try document.encodedForStorage(maximumBytes: maximumBytes)
        try AtomicFileStore.withWriter(to: url, lockURL: url.appendingPathExtension("lock")) {
          publish in
          try checkBase(document, at: url, maximumBytes: maximumBytes)
          try publish(bytes)
        }
        var saved = document
        if saved.detachedHead?.url == url.standardizedFileURL { saved.detachedHead = nil }
        return saved
      } catch let error as MikroKhorosError
        where error == WorldJournal.tooLarge && managed && document.eventCount >= 64
      {
        // A smaller configured budget can require sealing a page early.
      }
    }
    try checkCapacity("events", document.eventCount, maximum: WorldJournal.maximumEvents)
    try validateIndexes(document)
    return try AtomicFileStore.withWriter(to: url, lockURL: url.appendingPathExtension("lock")) {
      publish in
      try publishJournal(document, to: url, maximumBytes: maximumBytes, publish: publish)
    }
  }

  private static func publishJournal(
    _ document: WorldDocument, to url: URL, maximumBytes: Int,
    publish: (Data) throws -> Void
  ) throws -> WorldDocument {
    let origin = document.journal
    try checkBase(document, at: url, maximumBytes: maximumBytes)
    let directory = try Files.directory(for: url, create: true)
    // A partially rejected response can have just one successful command
    // and additional indexed errors, even on the other side of a page cut.
    var indexedOperations = Set(
      document.residentOperations.lazy.filter { $0.actionIndex != 0 }.map(\.operationID))
    // A rejected command may still have drained notifications. Its empty
    // action event and error envelope must remain linked on replay.
    for event in document.residentEvents {
      if case .actions(let id, _, let commands, _, _, _, _) = event, commands.isEmpty {
        indexedOperations.insert(id)
      }
    }
    var writer = Writer(
      worldID: document.worldID, maximumBytes: maximumBytes, directory: directory,
      indexedOperations: indexedOperations, journal: WorldJournal(url: url.standardizedFileURL))
    var published = false
    defer {
      if !published, !writer.created.isEmpty {
        try? WorldJournalRecovery.collect(
          url: url, worldID: document.worldID, candidates: writer.created)
      }
    }
    if let origin, origin.url == url.standardizedFileURL, !origin.pages.isEmpty,
      !origin.needsReseal, origin.largestPage <= maximumBytes
    {
      writer.journal = origin
      writer.events = Array(document.residentEvents.prefix(origin.sealedResidentEventCount))
      writer.operations = Array(
        document.residentOperations.prefix(origin.sealedResidentOperationCount))
      for event in document.residentEvents.dropFirst(origin.sealedResidentEventCount) {
        try writer.push(event)
      }
    } else {
      try document.forEachJournalEvent { try writer.push($0) }
    }
    if writer.journal.pages.isEmpty || writer.pending.count >= WorldJournal.pageEventLimit / 4 {
      try writer.flush()
    }

    var tail = document
    tail.journal = nil
    tail.credit = document.credit?.replacingJournalChain([])
    tail.residentEvents = writer.pending
    tail.residentOperations = writer.pendingOperations
    let bytes: Data
    do {
      bytes = try writer.head(document, tail: tail)
    } catch let error as MikroKhorosError
      where error == WorldJournal.tooLarge && !writer.pending.isEmpty
    {
      try writer.flush()
      tail.residentEvents = []
      tail.residentOperations = []
      bytes = try writer.head(document, tail: tail)
    }
    writer.events.append(contentsOf: tail.residentEvents)
    writer.operations.append(contentsOf: tail.residentOperations)
    var mounted = document
    mounted.residentEvents = writer.events
    mounted.residentOperations = writer.operations
    writer.journal.headDigest = SHA256Digest.hex(bytes)
    mounted.journal = writer.journal
    mounted.detachedHead = nil
    try checkCapacity(
      "residentEvents", mounted.residentEvents.count, maximum: WorldJournal.maximumResidentEvents)
    guard mounted.eventCount == document.eventCount,
      mounted.operationCount == document.operationCount
    else { throw WorldJournal.invalid }
    try publish(bytes)
    published = true
    return mounted
  }

  private struct Writer {
    let worldID: String
    let maximumBytes: Int
    let directory: URL
    let indexedOperations: Set<String>
    var journal: WorldJournal
    var events: [WorldEvent] = []
    var operations: [WorldOperationEnvelope] = []
    var created: [String] = []
    var pending: [WorldEvent] = []

    var pendingOperations: [WorldOperationEnvelope] {
      pending.compactMap {
        guard case .operationEnvelope(let envelope) = $0 else { return nil }
        return envelope
      }
    }

    mutating func push(_ event: WorldEvent) throws {
      // Keep a normal command and its single envelope in the same page.
      if pending.count == WorldJournal.pageEventLimit - 1, case .actions = event {
        try flush()
      }
      pending.append(event)
      if pending.count == WorldJournal.pageEventLimit { try flush() }
    }

    mutating func flush() throws {
      guard !pending.isEmpty else { return }
      try seal(pending[...])
      pending.removeAll(keepingCapacity: true)
    }

    mutating func seal(_ slice: ArraySlice<WorldEvent>) throws {
      let page = WorldJournalPage(
        slice, worldID: worldID, journal: journal, indexedOperations: indexedOperations)
      let bytes: Data
      do {
        bytes = try page.encoded(maximumBytes: maximumBytes)
      } catch let error as MikroKhorosError where error == WorldJournal.tooLarge && slice.count > 1
      {
        var cut = slice.startIndex + slice.count / 2
        if cut > slice.startIndex + 1, case .actions = slice[cut - 1] { cut -= 1 }
        try seal(slice[..<cut])
        try seal(slice[cut...])
        return
      }
      try checkCapacity("pages", journal.pages.count + 1, maximum: WorldJournal.maximumPages)
      try checkCapacity(
        "pageBytes", journal.pageBytes + bytes.count, maximum: WorldJournal.maximumPageBytesTotal)
      try checkCapacity(
        "residentEvents", events.count + page.events.count,
        maximum: WorldJournal.maximumResidentEvents)
      let digest = SHA256Digest.hex(bytes)
      try journal.append(
        page: page, digest: digest, bytes: bytes.count, events: &events, operations: &operations)
      if try Files.writePage(bytes, digest: digest, in: directory) {
        created.append("\(digest).json")
      }
      journal.pageStamps.append(try Files.PageStamp(directory: directory, digest: digest))
    }

    func head(_ document: WorldDocument, tail: WorldDocument) throws -> Data {
      let index = Files.Index(
        worldID: worldID, pages: journal.pages, eventCount: document.eventCount,
        operationCount: document.operationCount)
      return try Files.head(index: index, tail: tail, maximumBytes: maximumBytes)
    }
  }
}

extension CreditServiceSnapshot {
  fileprivate func replacingJournalChain(_ records: [SignedCreditRecord]) -> CreditServiceSnapshot {
    CreditServiceSnapshot(
      schemaVersion: schemaVersion, worldID: worldID, authority: authority, chain: records)
  }
}
