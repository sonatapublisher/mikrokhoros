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
import MikroKhoros
import MikroKhorosServices
import XCTest

@testable import MikroKhorosCLIKit

final class CommandLifetimeTests: XCTestCase {
  private func layout() -> ProductLayout {
    ProductLayout(
      canonicalRoot: FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("command-lifetime-\(UUID().uuidString)", isDirectory: true))
  }

  private func runCLI(_ arguments: [String], in layout: ProductLayout) async
    -> CommandExecutionTranscript
  {
    await CommandExecutor.executeTranscript(
      arguments: arguments, layout: layout, maximumOutputBytes: 65_536)
  }

  func testListingsNeverCreateAuthorityOrSeedAnEmptyProduct() async throws {
    let layout = layout()
    defer { try? FileManager.default.removeItem(at: layout.canonicalRoot) }
    for arguments in [
      ["inventory", "list"], ["agent", "list"], ["world", "list"], ["world", "template", "list"],
      ["status"],
    ] {
      let result = await runCLI(arguments, in: layout)
      XCTAssertEqual(result.exitStatus, 0, result.standardError)
      let files = try FileManager.default.subpathsOfDirectory(atPath: layout.canonicalRoot.path)
      XCTAssertTrue(files.isEmpty, "\(arguments): \(files)")
    }
    let initialized = await runCLI(["init"], in: layout)
    XCTAssertEqual(initialized.exitStatus, 0, initialized.standardError)
    let first = try snapshots(layout)
    XCTAssertNotNil(first["inventory.json"])
    for arguments in [
      ["world", "list"], ["inventory", "list", "--all"], ["agent", "list"], ["status"],
    ] {
      let result = await runCLI(arguments, in: layout)
      XCTAssertEqual(result.exitStatus, 0, result.standardError)
      XCTAssertEqual(try snapshots(layout), first, "\(arguments) wrote product data")
    }
  }

  private func snapshots(_ layout: ProductLayout) throws -> [String: Data] {
    let root = layout.canonicalRoot
    var snapshots: [String: Data] = [:]
    for path in try FileManager.default.subpathsOfDirectory(atPath: root.path) {
      let url = root.appendingPathComponent(path)
      if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
        snapshots[path] = try Data(contentsOf: url)
      }
    }
    return snapshots
  }

  func testShellCommitsEveryLineBeforeWaitingAndReloadsAnInterleavedChange() async throws {
    let layout = layout()
    defer { try? FileManager.default.removeItem(at: layout.canonicalRoot) }
    let result = await runCLI(["init"], in: layout)
    XCTAssertEqual(result.exitStatus, 0, result.standardError)
    let world = try XCTUnwrap(WorldCatalogStore(url: layout.catalogURL).currentWorld)
    let url = try layout.worldURL(for: world.id)
    let before = try WorldStore.load(from: url)
    var counts: [Int] = []
    let io = ShellIO { line in
      let lock = try ProductStateLock(root: layout.canonicalRoot, acquisitionTimeout: 0.15)
      defer { withExtendedLifetime(lock) {} }
      try ProductStateTransaction.recoverPending(root: layout.canonicalRoot)
      var document = try WorldStore.load(from: url)
      counts.append(document.operations.count - before.operations.count)
      if line == 1 {
        let catalog = try WorldCatalogStore(url: layout.catalogURL)
        _ = try catalog.rename(world.id, name: "Changed between turns")
        document.worldName = "Changed between turns"
        try WorldStore.save(document, to: url)
        try catalog.save()
      }
      return ["move east", "move north", ":quit"][line]
    }
    let status = await MikroKhorosPathContext.$canonicalRootOverride.withValue(layout.canonicalRoot)
    {
      await CommandExecutor.execute(arguments: ["shell", "agent"], io: io)
    }
    XCTAssertEqual(status, 0, io.error)
    XCTAssertEqual(counts, [0, 1, 2])
    let final = try WorldStore.load(from: url)
    XCTAssertEqual(final.worldName, "Changed between turns")
    XCTAssertEqual(final.operations.count, before.operations.count + 2)
    let reopened = try ProductReadContext(layout: layout).worldRuntime(worldID: world.id)
    let agent = try reopened.harness.resolveAgent("agent")
    XCTAssertEqual(agent.coordinate.x, 1)
    XCTAssertEqual(abs(agent.coordinate.y), 1)
  }
}

private final class ShellIO: CommandIO, @unchecked Sendable {
  let isInteractive = true
  private let next: (Int) throws -> String?
  private var line = 0
  var error = ""

  init(next: @escaping (Int) throws -> String?) { self.next = next }

  func readLine(prompt: String, hidden: Bool) throws -> String? {
    defer { line += 1 }
    return try next(line)
  }
  func writeStandardOutput(_ text: String) {}
  func writeStandardError(_ text: String) { error += text }
  func readStandardInputToEnd() throws -> Data { Data() }
}
