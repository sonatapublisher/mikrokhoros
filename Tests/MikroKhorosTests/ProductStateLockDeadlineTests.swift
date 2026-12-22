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
import Testing

@testable import MikroKhoros

@Suite(.serialized)
struct ProductStateLockDeadlineTests {
  @Test
  func deadlineAwareLockReportsBusyStateWithoutTheHumanCommandWait() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "mikrokhoros-product-lock-\(UUID().uuidString)",
      isDirectory: true
    )
    defer { try? FileManager.default.removeItem(at: root) }

    let retainedLock = try ProductStateLock(root: root)
    _ = retainedLock
    let startedAt = ProcessInfo.processInfo.systemUptime

    #expect(throws: ProductStateLockError.timedOut) {
      _ = try ProductStateLock(
        root: root,
        acquisitionTimeout: 0.05,
        retryInterval: 0.01
      )
    }

    #expect(ProcessInfo.processInfo.systemUptime - startedAt < 0.5)
  }

  @Test
  func deadlineAwareLockStillAcquiresAnAvailableProductRoot() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "mikrokhoros-product-lock-\(UUID().uuidString)",
      isDirectory: true
    )
    defer { try? FileManager.default.removeItem(at: root) }

    let lock = try ProductStateLock(
      root: root,
      acquisitionTimeout: 0,
      retryInterval: 0.01
    )
    _ = lock

    #expect(
      FileManager.default.fileExists(
        atPath: root.appendingPathComponent("command.lock").path
      )
    )
  }
}
