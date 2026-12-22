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

/// The logical document is a single ordered sequence. A mounted journal owns
/// only the immutable page list and its compact turns. All other records stay
/// directly addressable by the world, inventory and credit validators.
struct WorldJournal: Sendable {
  static let pageEventLimit = 1_024
  static let maximumResidentEvents = 1_000_000
  static let maximumEvents = 4_000_000
  static let maximumPages = 16_384
  static let maximumPageBytesTotal = 512 * 1_024 * 1_024

  static var invalid: MikroKhorosError {
    .persistence("the world journal is incomplete or inconsistent")
  }

  static var tooLarge: MikroKhorosError {
    .persistence("world exceeds the configured byte limit")
  }

  let url: URL
  var headDigest: String?
  var needsReseal = false
  var pages: [String] = []
  var pageStamps: [WorldJournalFiles.PageStamp] = []
  var pageBytes = 0
  var largestPage = 0
  var runs: [WorldTurnRun] = []
  var packedEventCount = 0
  var packedOperationCount = 0
  var sealedResidentEventCount = 0
  var sealedResidentOperationCount = 0

  mutating func append(
    page: WorldJournalPage, digest: String, bytes: Int,
    events: inout [WorldEvent], operations: inout [WorldOperationEnvelope]
  ) throws {
    guard pages.count < Self.maximumPages,
      bytes <= Self.maximumPageBytesTotal - pageBytes,
      page.ordinal == pages.count, page.previous == pages.last,
      page.version == 1, !page.events.isEmpty || !page.runs.isEmpty,
      page.events.count <= Self.pageEventLimit, page.runs.count <= Self.pageEventLimit,
      page.events.count <= Self.maximumResidentEvents - events.count
    else { throw Self.invalid }

    var logicalCount = page.events.count
    var last = -1
    for var run in page.runs {
      guard run.before > last, run.before <= page.events.count else { throw Self.invalid }
      last = run.before
      let count = try run.validate()
      logicalCount += count
      guard logicalCount <= Self.pageEventLimit else { throw Self.invalid }
      run.before += events.count
      runs.append(run)
      packedEventCount += count
      packedOperationCount += run.ids.count
    }
    guard events.count + page.events.count + packedEventCount <= Self.maximumEvents else {
      throw Self.invalid
    }
    for event in page.events {
      guard case .operationEnvelope(let envelope) = event else { continue }
      operations.append(envelope)
    }
    events.append(contentsOf: page.events)
    sealedResidentEventCount = events.count
    sealedResidentOperationCount = operations.count
    pageBytes += bytes
    largestPage = max(largestPage, bytes)
    pages.append(digest)
  }
}

/// Iterate across different physical layouts without materializing a second
/// copy of the journal. The cursor keeps at most one deferred envelope.
private struct WorldEventCursor: IteratorProtocol {
  let document: WorldDocument
  var pending: WorldOperationEnvelope?
  var offset = 0
  var runIndex = 0
  var turn = 0

  mutating func next() -> WorldEvent? {
    if let pending {
      self.pending = nil
      return .operationEnvelope(pending)
    }
    if let journal = document.journal, runIndex < journal.runs.count,
      journal.runs[runIndex].before == offset
    {
      let run = journal.runs[runIndex]
      let index = turn
      turn += 1
      if turn == run.ids.count {
        runIndex += 1
        turn = 0
      }
      let pattern = run.patterns[run.choices[index]]
      let id = run.ids[index]
      let envelope = pattern.envelope(
        id: id, time: run.timestamp(at: index), worldID: document.worldID)
      if let action = pattern.action(id: id, invocation: run.invocation(at: index)) {
        pending = envelope
        return action
      }
      return .operationEnvelope(envelope)
    }
    guard offset < document.residentEvents.count else { return nil }
    defer { offset += 1 }
    return document.residentEvents[offset]
  }
}

extension WorldDocument {
  package var receiptCounts: (external: Int, nested: Int) {
    // Receipt-bearing events are never dictionary encoded.
    var external = 0
    var nested = 0
    for event in residentEvents {
      switch event {
      case .externalEffectReceipt: external += 1
      case .nestedInvocationReceipt: nested += 1
      default: continue
      }
    }
    return (external, nested)
  }

  /// A product writer never edits a page in place. A changed file between
  /// two lock acquisitions invalidates a warm writer. Cold loads always
  /// verify each page digest, regardless of its file metadata.
  package func checkJournalFiles() throws {
    guard let journal, !journal.pages.isEmpty else { return }
    let directory = try WorldJournalFiles.directory(for: journal.url, create: false)
    guard journal.pageStamps.count == journal.pages.count else { throw WorldJournal.invalid }
    let prefix = directory.path + "/"
    for (digest, stamp) in zip(journal.pages, journal.pageStamps) {
      guard try WorldJournalFiles.PageStamp(path: prefix + digest + ".json") == stamp else {
        throw WorldJournal.invalid
      }
    }
  }

  /// Drives portable export without building the two expanded arrays.
  func forEachJournalEvent(_ consume: (WorldEvent) throws -> Void) rethrows {
    var cursor = WorldEventCursor(document: self)
    while let event = cursor.next() { try consume(event) }
  }

  func hasSameHistory(as other: Self) -> Bool {
    // The common case compares an unchanged copy-on-write snapshot taken
    // before a transaction, including idempotent initialization of a world.
    if journal?.runs == other.journal?.runs {
      return residentEvents == other.residentEvents
        && residentOperations == other.residentOperations
    }
    var lhs = WorldEventCursor(document: self)
    var rhs = WorldEventCursor(document: other)
    while let event = lhs.next() {
      guard event == rhs.next() else { return false }
    }
    // A mounted index is derived from the events just compared. A plain
    // document can expose an independently edited operation array.
    return rhs.next() == nil && indexFollowsEvents && other.indexFollowsEvents
  }

  private var indexFollowsEvents: Bool {
    if let journal, !journal.runs.isEmpty { return true }
    var operations = residentOperations.makeIterator()
    for event in residentEvents {
      if case .operationEnvelope(let envelope) = event, envelope != operations.next() {
        return false
      }
    }
    return operations.next() == nil
  }

  func expandedEvents() -> [WorldEvent] {
    guard let journal, !journal.runs.isEmpty else { return residentEvents }
    var result: [WorldEvent] = []
    result.reserveCapacity(eventCount)
    forEachJournalEvent { result.append($0) }
    return result
  }

  func expandedOperations() -> [WorldOperationEnvelope] {
    guard let journal, !journal.runs.isEmpty else { return residentOperations }
    var result: [WorldOperationEnvelope] = []
    result.reserveCapacity(operationCount)
    forEachJournalEvent { event in
      if case .operationEnvelope(let operation) = event { result.append(operation) }
    }
    return result
  }

  mutating func detachJournal() {
    guard let origin = journal else { return }
    if let digest = origin.headDigest { detachedHead = (origin.url, digest) }
    let operations = expandedOperations()
    residentEvents = expandedEvents()
    residentOperations = operations
    journal = nil
  }

  /// Report retention is one of the few edits to an older event. If a
  /// previous page was affected, stream a replacement chain on the next save.
  /// The old head and every old page remain available for rollback.
  mutating func pruneReports(keeping ids: Set<String>) {
    var removed: [Int] = []
    for (index, event) in residentEvents.enumerated() {
      if case .objectReportDelivered(let report) = event, !ids.contains(report.id) {
        removed.append(index)
      }
    }
    guard let first = removed.first else { return }
    if first < (journal?.sealedResidentEventCount ?? 0) {
      var offset = 0
      for i in journal!.runs.indices {
        let before = journal!.runs[i].before
        while offset < removed.count && removed[offset] < before { offset += 1 }
        journal!.runs[i].before -= offset
      }
      journal!.needsReseal = true
    }
    residentEvents.removeAll { event in
      guard case .objectReportDelivered(let report) = event else { return false }
      return !ids.contains(report.id)
    }
  }
}
