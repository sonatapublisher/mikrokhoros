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
@testable import MikroKhorosCLIKit

final class ProductDataResetCLITests: XCTestCase {
  func testDataResetIsAnExplicitImmediateCommand() throws {
    let definition = CommandCatalog.definition(for: .dataReset)

    XCTAssertEqual(definition.path, ["data", "reset"])
    XCTAssertTrue(definition.mayRequestForegroundInput)
    XCTAssertEqual(
      definition.fields.map(\.id),
      ["delete-data", "confirm-delete-data"]
    )
    XCTAssertEqual(CommandExecutor.route(for: .dataReset), .dataReset)
    XCTAssertTrue(CommandCatalog.renderHelp(path: ["data", "reset"]).contains("--delete-data"))
  }

  func testNoninteractiveResetRequiresConfirmationFlagAndLeavesDataUntouched() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let marker = root.appendingPathComponent("state.json")
    try Data("keep me".utf8).write(to: marker)
    let layout = ProductLayout(canonicalRoot: root)

    let missingConfirmation = await CommandExecutor.executeTranscript(
      arguments: ["data", "reset", "--delete-data"],
      layout: layout,
      maximumOutputBytes: 32_768
    )

    XCTAssertEqual(missingConfirmation.exitStatus, 1)
    XCTAssertTrue(
      (missingConfirmation.standardOutput + missingConfirmation.standardError)
        .contains("--confirm-delete-data")
    )
    XCTAssertEqual(try Data(contentsOf: marker), Data("keep me".utf8))
  }

  func testNoninteractiveResetRecreatesCanonicalFirstRunSources() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let nested = root.appendingPathComponent("worlds", isDirectory: true)
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    try Data("old".utf8).write(to: root.appendingPathComponent("config.json"))
    try Data("old world".utf8).write(to: nested.appendingPathComponent("world.json"))
    let layout = ProductLayout(canonicalRoot: root)

    let transcript = await CommandExecutor.executeTranscript(
      arguments: [
        "data", "reset", "--delete-data", "--confirm-delete-data",
      ],
      layout: layout,
      maximumOutputBytes: 32_768
    )

    XCTAssertEqual(transcript.exitStatus, 0, transcript.standardError)
    XCTAssertTrue(transcript.standardOutput.contains("reset"), transcript.standardOutput)
    XCTAssertTrue(
      transcript.standardOutput.contains(root.path),
      transcript.standardOutput
    )
    XCTAssertTrue(transcript.standardOutput.contains("first_run_empty"))
    let inventory = try InventoryStore(
      url: layout.inventoryURL,
      packageDirectory: layout.packagesDirectoryURL,
      runtimeRegistry: .installedCLI()
    )
    XCTAssertEqual(inventory.generalObjects().count, FirstPartyPackageID.all.count)
    XCTAssertEqual(
      Set(inventory.generalObjects().map(\.packageID)),
      Set(FirstPartyPackageID.all)
    )

    // A subsequent command in the same process sees an operational first-run
    // catalog (with no World yet), not an exited or stale in-memory product.
    let status = await CommandExecutor.executeTranscript(
      arguments: ["status"],
      layout: layout,
      maximumOutputBytes: 32_768
    )
    XCTAssertEqual(status.exitStatus, 0, status.standardError)
    XCTAssertTrue(status.standardOutput.contains("not_initialized"), status.standardOutput)
  }

  func testInteractiveFirstConfirmationCanCancelWithoutWaitingOrMutating() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let marker = root.appendingPathComponent("state.json")
    try Data("keep me".utf8).write(to: marker)
    let io = ScriptedCommandIO(isInteractive: true, answers: ["n"])

    let status = await MikroKhorosPathContext.$canonicalRootOverride.withValue(root) {
      await CommandExecutor.execute(
        arguments: ["data", "reset", "--delete-data"],
        io: io
      )
    }

    XCTAssertEqual(status, 1)
    XCTAssertEqual(try Data(contentsOf: marker), Data("keep me".utf8))
    XCTAssertTrue(io.output.contains("root:"), io.output)
    XCTAssertTrue(io.output.contains(root.path), io.output)
    XCTAssertTrue(io.output.contains("entries: 1"))
    XCTAssertTrue((io.output + io.error).contains("command.cancelled"))
  }

  private func makeRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("mikrokhoros-cli-reset-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    return root
  }
}

private final class ScriptedCommandIO: CommandIO, @unchecked Sendable {
  private let lock = NSLock()
  let isInteractive: Bool
  private var answers: [String?]
  private(set) var output = ""
  private(set) var error = ""

  init(isInteractive: Bool, answers: [String?]) {
    self.isInteractive = isInteractive
    self.answers = answers
  }

  func writeStandardOutput(_ text: String) {
    lock.lock()
    output += text
    lock.unlock()
  }

  func writeStandardError(_ text: String) {
    lock.lock()
    error += text
    lock.unlock()
  }

  func readLine(prompt: String, hidden _: Bool) throws -> String? {
    writeStandardOutput(prompt)
    lock.lock()
    defer { lock.unlock() }
    guard !answers.isEmpty else { return nil }
    return answers.removeFirst()
  }

  func readStandardInputToEnd() throws -> Data { Data() }
}
