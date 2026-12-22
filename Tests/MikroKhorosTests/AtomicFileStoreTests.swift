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
import XCTest

@testable import MikroKhoros

final class AtomicFileStoreTests: XCTestCase {
  func testJournalPageFitsNearTheWindowsPathLimitAndPublishesOwner() throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent(
      UUID().uuidString, isDirectory: true)
    defer { try? manager.removeItem(at: root) }
    // Target 240 UTF-16 code units including the 64-digit page name.
    // The lock and its owner fit too, but a second copy of the digest cannot.
    let padding = String(repeating: "p", count: max(1, 169 - root.path.utf16.count))
    let directory = root.appendingPathComponent(padding, isDirectory: true)
    let file = directory.appendingPathComponent(String(repeating: "a", count: 64) + ".json")
    let lock = file.appendingPathExtension("lock")
    let owner = lock.appendingPathComponent("owner")
    let old = Data("first".utf8)
    let new = Data("second".utf8)
    try AtomicFileStore.write(old, to: file, lockURL: lock)
    try AtomicFileStore.withWriter(to: file, lockURL: lock) { publish in
      XCTAssertEqual(
        try Data(contentsOf: owner),
        Data(String(ProcessInfo.processInfo.processIdentifier).utf8)
      )
      XCTAssertEqual(try Data(contentsOf: file), old)
      try publish(new)
    }
    XCTAssertEqual(try Data(contentsOf: file), new)
    XCTAssertEqual(
      try manager.contentsOfDirectory(atPath: directory.path), [file.lastPathComponent])
  }

  func testAbortedPublicationKeepsOldFileAndReleasesWriterLock() throws {
    enum Stop: Error { case beforePublish }
    let manager = FileManager.default
    let directory = manager.temporaryDirectory.appendingPathComponent(
      UUID().uuidString, isDirectory: true)
    defer { try? manager.removeItem(at: directory) }
    #if os(Windows)
      let name = "history.json"
    #else
      // The actual component and the sidecar must fit even near NAME_MAX.
      let name = String(repeating: "b", count: 228) + ".json"
    #endif
    let file = directory.appendingPathComponent(name)
    let lock = file.appendingPathExtension("lock")
    let contents = Data("persisted".utf8)
    try AtomicFileStore.write(contents, to: file, lockURL: lock)
    var reachedWriter = false
    XCTAssertThrowsError(
      try AtomicFileStore.withWriter(to: file, lockURL: lock) { _ -> Void in
        reachedWriter = true
        XCTAssertTrue(manager.fileExists(atPath: lock.appendingPathComponent("owner").path))
        throw Stop.beforePublish
      }
    ) { error in
      XCTAssertEqual(
        error as? MikroKhorosError, .persistence("could not atomically write persistent state")
      )
    }
    XCTAssertTrue(reachedWriter)
    XCTAssertEqual(try Data(contentsOf: file), contents)
    XCTAssertEqual(try manager.contentsOfDirectory(atPath: directory.path), [name])
    try AtomicFileStore.write(Data(), to: file, lockURL: lock)
    XCTAssertTrue(try Data(contentsOf: file).isEmpty)
  }
}
