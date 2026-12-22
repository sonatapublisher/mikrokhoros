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
import MikroKhorosServices
import XCTest

@testable import MikroKhoros

final class ProductRecoveryDecisionTests: XCTestCase {
  private func fixture(
    _ exercise: (URL, [URL], URL) throws -> Void
  ) throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(
      "product-recovery-\(UUID().uuidString)", isDirectory: true)
    defer { try? files.removeItem(at: root) }
    let lock = try ProductStateLock(root: root)
    defer { withExtendedLifetime(lock) {} }
    let targets = ["one", "two"].map { root.appendingPathComponent($0) }
    for url in targets { try Data("initial".utf8).write(to: url) }
    try exercise(root, targets, root.appendingPathComponent("transactions"))
  }

  func testInterruptedTransactionRestoresAllTargetsAndRemovesNewFiles() throws {
    try fixture { root, targets, _ in
      let created = root.appendingPathComponent("new")
      _ = try ProductStateTransaction.begin(targets: targets + [created], root: root)
      for url in targets + [created] { try Data("partial".utf8).write(to: url) }
      try ProductStateTransaction.recoverPending(root: root)
      XCTAssertEqual(
        try targets.map { try Data(contentsOf: $0) },
        [Data](repeating: Data("initial".utf8), count: 2))
      XCTAssertFalse(FileManager.default.fileExists(atPath: created.path))
      try ProductStateTransaction.recoverPending(root: root)
    }
  }

  func testInterruptedCommittedTransactionValidatesBeforeRetiringMarker() throws {
    try fixture { root, targets, directory in
      _ = try ProductStateTransaction.begin(targets: targets, root: root)
      let file = try XCTUnwrap(
        FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
          .first
      ).appendingPathComponent("manifest.json")
      var manifest = try XCTUnwrap(
        JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
      var entries = try XCTUnwrap(manifest["entries"] as? [[String: Any]])
      let staged = Data("committed".utf8)
      for index in entries.indices { entries[index]["stagedHash"] = SHA256Digest.hex(staged) }
      manifest["state"] = "committed"
      manifest["entries"] = entries
      try staged.write(to: targets[0])
      try JSONSerialization.data(withJSONObject: manifest).write(to: file, options: .atomic)
      XCTAssertThrowsError(try ProductStateTransaction.recoverPending(root: root))
      XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
      XCTAssertEqual(try Data(contentsOf: targets[0]), staged)
      try staged.write(to: targets[1])
      try ProductStateTransaction.recoverPending(root: root)
      XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
      XCTAssertEqual(try targets.map { try Data(contentsOf: $0) }, [staged, staged])
    }
  }

  #if os(macOS)
    func testFailureToRemoveBackupsCannotUndoCommittedFilesOrBlockNextWrite() throws {
      try fixture { root, targets, directory in
        let files = FileManager.default
        var backup: URL?
        defer {
          if let backup { try? files.setAttributes([.immutable: false], ofItemAtPath: backup.path) }
        }
        let boundary = LegacyProductTransactionBoundary(root: root, targets: targets)
        let staged = Data("committed".utf8)
        try boundary.runLegacy {
          for target in targets { try staged.write(to: target) }
          let folder = try XCTUnwrap(
            files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
          let url = folder.appendingPathComponent("prior-0.bin")
          backup = url
          try files.setAttributes([.immutable: true], ofItemAtPath: url.path)
        }
        XCTAssertEqual(try targets.map { try Data(contentsOf: $0) }, [staged, staged])
        try ProductStateTransaction.recoverPending(root: root)
        try boundary.runLegacy { try Data("later".utf8).write(to: targets[0]) }
        try files.setAttributes([.immutable: false], ofItemAtPath: try XCTUnwrap(backup).path)
        try ProductStateTransaction.recoverPending(root: root)
        XCTAssertEqual(try Data(contentsOf: targets[0]), Data("later".utf8))
        XCTAssertEqual(try Data(contentsOf: targets[1]), staged)
        XCTAssertFalse(files.fileExists(atPath: directory.path))
      }
    }
  #endif
}
