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
import MikroKhorosWeb
import XCTest

@testable import MikroKhorosCLIKit

final class WebProfileIsolationTests: XCTestCase {
  func testWebEditsKeepHostOnlySettingsOnTheSameAdapterWithoutRevealingThem() async throws {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("web-profile-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let layout = ProductLayout(canonicalRoot: root)
    for arguments in [
      ["agent", "create", "Remote"],
      ["agent", "create", "Local"],
      [
        "agent", "profile", "set", "Remote", "--adapter", "openai", "--model", "mock-a",
        "--endpoint", "https://test.example.invalid/v1", "--credential-env", "LAB_TEST_UNSET_KEY",
      ],
      ["agent", "profile", "set", "Local", "--adapter", "codex", "--working-directory", root.path],
    ] {
      let result = await CommandExecutor.executeTranscript(
        arguments: arguments, layout: layout, maximumOutputBytes: 16_384)
      XCTAssertEqual(result.exitStatus, 0, result.standardError)
    }
    func read(_ name: String) throws -> UserAgentRecord {
      try AgentStore(
        url: layout.agentURL, maximumBytes: RuntimeLimits.defaults.maximumAgentStoreBytes
      ).resolve(name)
    }
    let remote = try read("Remote")
    let local = try read("Local")
    let gateway = CLIWebCapabilityGateway()
    let session = String(repeating: "f", count: 64)
    let context = WebCapabilityContext(
      layout: layout, sessionID: session,
      hostState: WebHostState(lifecycle: .running, address: "127.0.0.1", port: 43_126)
    )
    func update(_ record: UserAgentRecord, _ adapter: String, overrides: [String: [String]] = [:])
      async throws
    {
      let fields = ["agent-id": [record.id], "adapter": [adapter], "model": ["mock-updated"]]
        .merging(overrides) { _, replacement in replacement }
      let result = try await gateway.execute(
        WebCapabilityRequest(
          capabilityID: "agentProfileSet", fields: fields, sessionID: session, interaction: .form
        ), in: context)
      XCTAssertTrue(result.accepted, result.standardError)
      for hidden in [root.path, "LAB_TEST_UNSET_KEY"] {
        XCTAssertFalse(result.standardOutput.contains(hidden))
        XCTAssertFalse(result.standardError.contains(hidden))
      }
    }

    try await update(remote, "openai")
    try await update(local, "codex")
    XCTAssertEqual(try read("Remote").profile?.model, "mock-updated")
    XCTAssertEqual(try read("Remote").profile?.credentialEnvironmentVariable, "LAB_TEST_UNSET_KEY")
    XCTAssertEqual(try read("Local").profile?.workingDirectory, local.profile?.workingDirectory)
    XCTAssertNotNil(try read("Local").profile?.workingDirectory)
    for blocked in ["credential-env", "working-directory"] {
      do {
        try await update(remote, "openai", overrides: [blocked: ["forbidden"]])
        XCTFail("Web accepted a host-only field")
      } catch is WebCapabilityError {
        XCTAssertEqual(
          try read("Remote").profile?.credentialEnvironmentVariable, "LAB_TEST_UNSET_KEY")
      }
    }
    try await update(
      remote, "openai", overrides: ["endpoint": ["https://changed.example.invalid/v1"]])
    XCTAssertNotEqual(
      try read("Remote").profile?.credentialEnvironmentVariable, "LAB_TEST_UNSET_KEY")
    try await update(local, "openai")
    XCTAssertNil(try read("Local").profile?.workingDirectory)
  }
}
