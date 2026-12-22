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

/// Product transactions back up the mutable head. Immutable pages are shared
/// by the old and new versions, so reclamation must follow the decision,
/// including on crash recovery. Never enumerate arbitrary manifest paths.
enum WorldJournalRecovery {
  private typealias Files = WorldJournalFiles

  private struct IndexOnly: Decodable {
    let index: Files.Index
  }

  static func verify(_ bytes: Data, at url: URL) throws {
    guard Files.isHead(bytes) else { return }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    _ = try WorldJournalStore.open(
      bytes, at: url, maximumBytes: WorldJournal.maximumPageBytesTotal, decoder: decoder)
  }

  /// Cleanup is deliberately conservative. If the committed list cannot be
  /// established we keep everything. A foreign file, symlink, corrupt page
  /// or unrecognized format is never removed by the collector.
  static func collect(
    worldIDs: [String], targetPaths: Set<String>, root: URL, committedBackups: [String: URL]
  ) {
    let worlds = root.appendingPathComponent("worlds", isDirectory: true)
    for id in worldIDs where WorldTurnRun.validID(id) {
      let url = worlds.appendingPathComponent("\(id).json")
      guard targetPaths.contains(url.standardizedFileURL.path) else { continue }
      try? collect(url: url, worldID: id, prior: committedBackups[url.standardizedFileURL.path])
    }
  }

  static func collect(
    url: URL, worldID: String, candidates: [String]? = nil, prior: URL? = nil
  ) throws {
    let manager = FileManager.default
    let directory = try Files.directory(for: url, create: false)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    var keep = Set<String>()
    var eligible = candidates
    if manager.fileExists(atPath: url.path) {
      let bytes = try Files.read(url, maximumBytes: WorldJournal.maximumPageBytesTotal)
      if Files.isHead(bytes) {
        try Files.validateChecksum(bytes)
        let index = try decoder.decode(IndexOnly.self, from: bytes).index
        guard index.worldID == worldID, !index.pages.isEmpty,
          index.pages.count <= WorldJournal.maximumPages, index.pages.allSatisfy(Files.validDigest)
        else { return }
        // Committed appends retain the complete old prefix. Compare the
        // two bounded manifests instead of listing an ever larger directory
        // on every batch. A rewrite can retire only files in the old index.
        // A prepared rollback can leave pages that never reached a head, so
        // it still inspects the directory, as does whole-world deletion.
        if let prior {
          let old = try Files.read(prior, maximumBytes: WorldJournal.maximumPageBytesTotal)
          guard Files.isHead(old) else { return }
          try Files.validateChecksum(old)
          let previous = try decoder.decode(IndexOnly.self, from: old).index
          guard previous.worldID == worldID, previous.pages.count <= WorldJournal.maximumPages,
            previous.pages.allSatisfy(Files.validDigest),
            !index.pages.starts(with: previous.pages)
          else { return }
          eligible = previous.pages.map { "\($0).json" }
        }
        keep = Set(index.pages)
      } else {
        // A pre-journal head restored by rollback owns no immutable files.
        guard try decoder.decode(WorldDocument.self, from: bytes).worldID == worldID else { return }
      }
    }
    let names = try eligible ?? manager.contentsOfDirectory(atPath: directory.path)
    for name in names where name.hasSuffix(".json") {
      let digest = String(name.dropLast(5))
      guard !keep.contains(digest), Files.validDigest(digest),
        let data = try? Files.page(
          in: directory, digest: digest, maximumBytes: WorldJournal.maximumPageBytesTotal),
        let owner = try? decoder.decode(WorldJournalPage.self, from: data),
        owner.version == 1, owner.worldID == worldID
      else { continue }
      try manager.removeItem(at: directory.appendingPathComponent(name))
    }
    if keep.isEmpty, try manager.contentsOfDirectory(atPath: directory.path).isEmpty {
      try manager.removeItem(at: directory)
    }
  }
}
