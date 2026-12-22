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

private actor RecordedProcessRunner: ProviderProcessRunning {
  private var results: [ProviderProcessResult]
  private var requests: [ProviderProcessRequest] = []

  init(results: [ProviderProcessResult]) {
    self.results = results
  }

  func run(_ request: ProviderProcessRequest) async throws -> ProviderProcessResult {
    requests.append(request)
    guard !results.isEmpty else {
      throw MikroKhorosError.runtime("test.runner_empty", "the fake runner has no result")
    }
    return results.removeFirst()
  }

  func snapshot() -> [ProviderProcessRequest] { requests }
}

private actor CodexProbeRunner: ProviderProcessRunning {
  private var requests: [ProviderProcessRequest] = []

  func run(_ request: ProviderProcessRequest) async throws -> ProviderProcessResult {
    requests.append(request)
    let output: String
    switch request.arguments {
    case ["--version"]:
      output = "codex-cli 0.147.0\n"
    case ["--help"]:
      output = "Codex CLI\n"
    case ["login", "status"]:
      output = "Logged in using ChatGPT\n"
    case ["debug", "models", "--bundled"]:
      output =
        #"{"models":[{"slug":"gpt-5.6-luna","display_name":"GPT-5.6-Luna","visibility":"list","supported_reasoning_levels":[{"effort":"max"}],"service_tiers":[{"id":"priority","name":"Fast"}]},{"slug":"private-model","visibility":"hidden"}]}"#
    default:
      throw MikroKhorosError.runtime("test.unknown_probe", "unexpected probe")
    }
    return providerResult(output)
  }

  func snapshot() -> [ProviderProcessRequest] { requests }
}

private actor SignedOutCodexProbeRunner: ProviderProcessRunning {
  func run(_ request: ProviderProcessRequest) async throws -> ProviderProcessResult {
    switch request.arguments {
    case ["--version"]:
      return providerResult("codex-cli 0.147.0\n")
    case ["--help"]:
      return providerResult("Codex CLI\n")
    case ["login", "status"]:
      return ProviderProcessResult(
        standardOutput: Data("Not logged in\n".utf8),
        standardErrorTail: Data(),
        exitCode: 1,
        terminationDescription: "exited(1)"
      )
    case ["debug", "models", "--bundled"]:
      return providerResult(#"{"models":[]}"#)
    default:
      throw MikroKhorosError.runtime("test.unknown_probe", "unexpected probe")
    }
  }
}

private actor ACPRecordingRunner: ProviderInteractiveProcessRunning {
  private var hostMethods: [String] = []
  private var permissionResponses = 0
  private var cancellationMethods: [String] = []

  func run(_ request: ProviderProcessRequest) async throws -> ProviderProcessResult {
    throw MikroKhorosError.runtime("test.wrong_runner_path", "ACP must use dialogue")
  }

  func runDialogue(
    _ request: ProviderProcessRequest,
    dialogue: any ProviderProcessDialogue
  ) async throws -> ProviderProcessResult {
    var providerFrames: [Data] = []
    let initial = try await dialogue.initialFrames()
    recordMethods(initial)

    let initialize = jsonRPCResponse(id: 1, result: [:])
    providerFrames.append(initialize)
    let sessionAction = try await dialogue.receiveFrame(initialize)
    recordMethods(sessionAction.framesToWrite)

    let session = jsonRPCResponse(
      id: 2,
      result: ["sessionId": "acp-session", "openCodeSessionId": "durable-session"]
    )
    providerFrames.append(session)
    let promptAction = try await dialogue.receiveFrame(session)
    recordMethods(promptAction.framesToWrite)

    let permission = jsonLineData([
      "jsonrpc": "2.0", "id": 99, "method": "session/request_permission",
      "params": [
        "options": [["optionId": "allow", "kind": "allow_once", "name": "Allow once"]]
      ],
    ])
    providerFrames.append(permission)
    let permissionAction = try await dialogue.receiveFrame(permission)
    permissionResponses += permissionAction.framesToWrite.count

    if let cancellation = await dialogue.cancellationFrame() {
      recordCancellation(cancellation)
    }

    let update = jsonLineData([
      "jsonrpc": "2.0", "method": "session/update",
      "params": [
        "update": [
          "sessionUpdate": "agent_message_chunk",
          "content": ["type": "text", "text": "move east"],
        ]
      ],
    ])
    providerFrames.append(update)
    _ = try await dialogue.receiveFrame(update)

    let terminal = jsonRPCResponse(id: 3, result: [:])
    providerFrames.append(terminal)
    _ = try await dialogue.receiveFrame(terminal)
    return ProviderProcessResult(
      standardOutput: providerFrames.reduce(into: Data(), { $0.append($1) }),
      standardErrorTail: Data(),
      exitCode: 0,
      terminationDescription: "exited(0)"
    )
  }

  func snapshot() -> ([String], Int, [String]) {
    (hostMethods, permissionResponses, cancellationMethods)
  }

  private func recordMethods(_ frames: [Data]) {
    for frame in frames {
      guard let object = try? JSONSerialization.jsonObject(with: frame) as? [String: Any],
        let method = object["method"] as? String
      else { continue }
      hostMethods.append(method)
    }
  }

  private func recordCancellation(_ frame: Data) {
    guard let object = try? JSONSerialization.jsonObject(with: frame) as? [String: Any],
      let method = object["method"] as? String
    else { return }
    cancellationMethods.append(method)
  }
}

final class AIProviderCoreTests: XCTestCase {
  func testShippedRegistryContainsExactTransportGroupsAndExecutableFallbacks() throws {
    let definitions = LocalCLIAdapterDefinition.shipped
    XCTAssertEqual(definitions.count, 27)
    XCTAssertEqual(Set(definitions.map(\.metadata.id)).count, 27)

    let expectedGroups: [AIAdapterWireFormat: Set<String>] = [
      .claudeJSONL: ["claude", "amp", "codebuddy"],
      .jsonEventStream: ["codex", "cursor-agent", "opencode", "mimo", "byok-opencode"],
      .copilotJSONL: ["copilot"],
      .qoderJSONL: ["qoder"],
      .acpJSONRPC: [
        "amr", "devin", "hermes", "kimi", "kiro", "kilo", "reasonix", "trae-cli", "vibe",
      ],
      .piRPC: ["pi"],
      .dshProfileJSONL: ["deepseek-harness"],
      .plainText: ["aider", "antigravity", "atomcode", "deepseek", "grok-build", "qwen"],
    ]
    for wire in AIAdapterWireFormat.allCases {
      XCTAssertEqual(
        Set(definitions.filter { $0.wireFormat == wire }.map(\.metadata.id)),
        expectedGroups[wire]
      )
    }

    let byID = Dictionary(uniqueKeysWithValues: definitions.map { ($0.metadata.id, $0) })
    XCTAssertEqual(byID["amr"]?.executable, "vela")
    XCTAssertEqual(byID["trae-cli"]?.executable, "traecli")
    XCTAssertEqual(byID["qoder"]?.executable, "qodercli")
    XCTAssertEqual(byID["deepseek-harness"]?.executable, "dsh")
    XCTAssertEqual(byID["antigravity"]?.executable, "agy")
    XCTAssertEqual(byID["claude"]?.fallbackExecutables, ["openclaude"])
    XCTAssertEqual(byID["codebuddy"]?.fallbackExecutables, ["cbc"])
    XCTAssertEqual(byID["deepseek"]?.fallbackExecutables, ["codewhale"])
    XCTAssertEqual(byID["reasonix"]?.fallbackExecutables, ["dsnix"])
    XCTAssertEqual(byID["opencode"]?.fallbackExecutables, ["opencode"])
    XCTAssertEqual(byID["copilot"]?.fallbackExecutables, ["github-copilot"])
    XCTAssertEqual(byID["kiro"]?.fallbackExecutables, ["kiro"])

    let sessionIDs = Set(
      definitions.filter { $0.sessionStrategy != .stateless }.map(\.metadata.id)
    )
    XCTAssertEqual(
      sessionIDs,
      ["claude", "codebuddy", "codex", "opencode", "deepseek-harness", "amr"]
    )
  }

  func testAllShippedDefinitionsProduceStableCreateArguments() throws {
    let expected: [String: [String]] = [
      "claude": [
        "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
        "--session-id", "fresh-session", "--permission-mode", "bypassPermissions",
      ],
      "amp": ["-x", "--stream-json", "--dangerously-allow-all"],
      "codebuddy": [
        "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
        "--session-id", "fresh-session", "--permission-mode", "bypassPermissions",
      ],
      "cursor-agent": [
        "--print", "--output-format", "stream-json", "--stream-partial-output", "--force",
        "--workspace", "/tmp/provider-workspace",
      ],
      "opencode": [
        "run", "--format", "json", "--dangerously-skip-permissions", "--dir",
        "/tmp/provider-workspace",
      ],
      "mimo": ["run", "--format", "json"],
      "byok-opencode": [
        "run", "--format", "json", "--dir", "/tmp/provider-workspace",
        "--dangerously-skip-permissions",
      ],
      "copilot": ["--allow-all-tools", "--output-format", "json"],
      "qoder": ["-p", "--output-format", "stream-json", "--yolo", "-w", "/tmp/provider-workspace"],
      "amr": ["agent", "run", "--runtime", "opencode"],
      "devin": ["--permission-mode", "dangerous", "--respect-workspace-trust", "false", "acp"],
      "hermes": ["acp", "--accept-hooks"],
      "kimi": ["acp"],
      "kiro": ["acp"],
      "kilo": ["acp"],
      "reasonix": ["acp"],
      "trae-cli": ["acp", "serve", "--yolo"],
      "vibe": [],
      "pi": ["--mode", "rpc"],
      "deepseek-harness": ["--profile", "open-design", "--stdio"],
      "aider": [
        "--yes-always", "--no-pretty", "--no-git", "--no-auto-commits",
        "--no-suggest-shell-commands", "--no-show-model-warnings", "--message", "bounded prompt",
      ],
      "antigravity": ["-p", "bounded prompt"],
      "atomcode": ["--prompt-file", "/tmp/provider-prompt", "-y"],
      "deepseek": ["exec", "--auto", "bounded prompt"],
      "grok-build": ["--prompt-file", "/tmp/provider-prompt", "--no-plan", "--always-approve"],
      "qwen": ["--yolo"],
    ]

    for definition in LocalCLIAdapterDefinition.shipped {
      let profile = try localProfile(adapterID: definition.metadata.id)
      let context = LocalCLIInvocationContext(
        profile: profile,
        workingDirectory: "/tmp/provider-workspace",
        continuation: nil,
        generatedSessionID: "fresh-session",
        prompt: "bounded prompt",
        promptFilePath: "/tmp/provider-prompt",
        environment: [:]
      )
      let arguments = try LocalCLIInvocationBuilder.arguments(for: definition, context: context)
      if definition.metadata.id == "codex" {
        XCTAssertEqual(Array(arguments.prefix(3)), ["exec", "--json", "--skip-git-repo-check"])
        XCTAssertTrue(arguments.contains("-C"))
        XCTAssertTrue(arguments.contains("/tmp/provider-workspace"))
        XCTAssertFalse(arguments.contains("-"))
      } else {
        XCTAssertEqual(arguments, expected[definition.metadata.id], definition.metadata.id)
      }
    }
    XCTAssertEqual(expected.count + 1, LocalCLIAdapterDefinition.shipped.count)
  }

  func testNativeSessionCreateAndResumeArgumentsRemainAdapterOwned() throws {
    let registry = AIAdapterRegistry()
    let generatedKinds: [(String, AIProviderSessionKind)] = [
      ("claude", .generatedCLI), ("codebuddy", .generatedCLI),
      ("codex", .capturedCLI), ("opencode", .capturedCLI),
      ("deepseek-harness", .profileStdio), ("amr", .acpLoad),
    ]
    for (id, kind) in generatedKinds {
      let definition = try XCTUnwrap(registry.localDefinition(id: id))
      let profile = try localProfile(adapterID: id)
      let continuation = try AIProviderContinuation(
        profileID: profile.id,
        adapterID: id,
        sessionKind: kind,
        sessionID: "existing-session"
      )
      let context = LocalCLIInvocationContext(
        profile: profile,
        workingDirectory: "/tmp/provider-workspace",
        continuation: continuation,
        generatedSessionID: nil,
        prompt: "new input",
        promptFilePath: "/tmp/provider-prompt",
        environment: [:]
      )
      let arguments = try LocalCLIInvocationBuilder.arguments(for: definition, context: context)
      switch id {
      case "claude", "codebuddy":
        XCTAssertTrue(arguments.contains("--resume"))
        XCTAssertFalse(arguments.contains("--session-id"))
      case "codex":
        XCTAssertEqual(Array(arguments.prefix(3)), ["exec", "resume", "--json"])
        XCTAssertFalse(arguments.contains("-C"))
        XCTAssertEqual(arguments.last, "existing-session")
      case "opencode":
        XCTAssertEqual(arguments.suffix(2), ["-s", "existing-session"])
      case "deepseek-harness", "amr":
        XCTAssertFalse(arguments.contains("existing-session"))
      default:
        XCTFail("unexpected adapter")
      }
    }
  }

  func testCodexProbeUsesOneResolvedExecutableAndSurfacesDynamicCapabilities() async throws {
    let directory = temporaryDirectory("codex-probe")
    defer { try? FileManager.default.removeItem(at: directory) }
    let executable = directory.appendingPathComponent("codex")
    try makeExecutable(at: executable)
    let runner = CodexProbeRunner()
    let environment = [
      "PATH": "",
      "MIKROKHOROS_CODEX_EXECUTABLE": executable.path,
    ]

    let diagnosed = await AIAdapterRegistry().diagnose(
      adapterID: "codex", environment: environment, processRunner: runner
    )
    let availability = try XCTUnwrap(diagnosed)
    XCTAssertEqual(availability.status, .ready)
    XCTAssertEqual(availability.resolvedExecutable, executable.path)
    XCTAssertEqual(availability.version, "codex-cli 0.147.0")
    XCTAssertEqual(availability.authStatus, .authenticated)
    XCTAssertEqual(availability.modelSource, .dynamic)
    XCTAssertEqual(availability.models.map(\.id), ["default", "gpt-5.6-luna"])
    let luna = try XCTUnwrap(availability.models.first { $0.id == "gpt-5.6-luna" })
    XCTAssertEqual(luna.reasoningOptions, ["max"])
    XCTAssertEqual(luna.serviceTierOptions, ["priority"])

    let requests = await runner.snapshot()
    XCTAssertEqual(requests.first?.arguments, ["--version"])
    XCTAssertTrue(requests.allSatisfy { $0.executablePath == executable.path })
    XCTAssertTrue(requests.dropFirst().contains { $0.arguments == ["login", "status"] })
    XCTAssertTrue(
      requests.dropFirst().contains { $0.arguments == ["debug", "models", "--bundled"] }
    )
  }

  func testSignedOutProbeIsAuthRequiredInsteadOfProbeFailure() async throws {
    let directory = temporaryDirectory("codex-auth-probe")
    defer { try? FileManager.default.removeItem(at: directory) }
    let executable = directory.appendingPathComponent("codex")
    try makeExecutable(at: executable)
    let diagnosed = await AIAdapterRegistry().diagnose(
      adapterID: "codex",
      environment: [
        "PATH": "",
        "MIKROKHOROS_CODEX_EXECUTABLE": executable.path,
      ],
      processRunner: SignedOutCodexProbeRunner()
    )
    let availability = try XCTUnwrap(diagnosed)
    XCTAssertEqual(availability.status, .authRequired)
    XCTAssertEqual(availability.authStatus, .required)
    XCTAssertEqual(availability.resolvedExecutable, executable.path)
  }

  func testCustomDefinitionsAreStrictAtomicAndReferenceEnvironmentNamesOnly() throws {
    let root = temporaryDirectory("custom-adapters")
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("adapters.local.json")
    let valid = #"""
      {
        "schemaVersion": 1,
        "adapters": [{
          "id": "my-codex",
          "baseAdapter": "codex",
          "name": "My Codex",
          "executable": "codex-custom",
          "fallbackExecutables": [],
          "prefixArguments": ["--wrapper-mode"],
          "versionArguments": ["--version"],
          "helpArguments": ["--help"],
          "authProbe": {"arguments":["login","status"],"timeoutMilliseconds":5000,"parser":"codex-login-status"},
          "modelProbe": {"arguments":["debug","models","--bundled"],"timeoutMilliseconds":5000,"parser":"codex-models-json"},
          "models": [{"id":"default","label":"Default"}],
          "defaultModel": "default",
          "environment": {"CHILD_VARIABLE":"SOURCE_VARIABLE"},
          "wireFormat": "json-event-stream",
          "eventParser": "codex"
        }]
      }
      """#
    try Data(valid.utf8).write(to: file)
    let environment = [
      "MIKROKHOROS_HOME": root.path,
      "SOURCE_VARIABLE": "literal-secret-must-not-persist",
    ]
    var registry = AIAdapterRegistry.loadDefault(environment: environment)
    let custom = try XCTUnwrap(registry.localDefinition(id: "my-codex"))
    XCTAssertEqual(custom.baseAdapterID, "codex")
    XCTAssertEqual(custom.prefixArguments, ["--wrapper-mode"])
    XCTAssertEqual(custom.environmentReferences, ["CHILD_VARIABLE": "SOURCE_VARIABLE"])
    XCTAssertEqual(registry.localDefinitions.count, 28)
    XCTAssertNil(registry.customConfigurationDiagnostic)
    XCTAssertFalse(valid.contains("literal-secret-must-not-persist"))

    let invalid = valid.replacingOccurrences(
      of: #""eventParser": "codex""#,
      with: #""eventParser": "codex", "unknownField": true"#
    )
    try Data(invalid.utf8).write(to: file, options: .atomic)
    registry = AIAdapterRegistry.loadDefault(environment: environment)
    XCTAssertEqual(registry.localDefinitions.count, 27)
    XCTAssertNil(registry.localDefinition(id: "my-codex"))
    XCTAssertNotNil(registry.customConfigurationDiagnostic)

    let customBase =
      #"{"schemaVersion":1,"adapters":[{"id":"one","baseAdapter":"codex","name":"One"},{"id":"two","baseAdapter":"one","name":"Two"}]}"#
    try Data(customBase.utf8).write(to: file, options: .atomic)
    registry = AIAdapterRegistry.loadDefault(environment: environment)
    XCTAssertEqual(registry.localDefinitions.count, 27)
    XCTAssertNotNil(registry.customConfigurationDiagnostic)
  }

  func testAllEightWireFormatsExtractOnlyFinalAssistantText() throws {
    let cases: [(AIAdapterWireFormat, AIAdapterEventParser, String, Int?, String?)] = [
      (
        .claudeJSONL, .claude,
        jsonLines([
          [
            "type": "assistant",
            "message": [
              "content": [
                ["type": "thinking", "text": "move west"], ["type": "text", "text": "move east"],
                ["type": "tool_use", "input": ["text": "move west"]],
              ]
            ],
          ],
          ["type": "result", "is_error": false],
        ]), nil, nil
      ),
      (
        .jsonEventStream, .codex,
        jsonLines([
          ["type": "thread.started", "thread_id": "thread-1"],
          ["type": "turn.started"],
          ["type": "item.completed", "item": ["type": "reasoning", "text": "move west"]],
          [
            "type": "item.completed",
            "item": ["type": "command_execution", "aggregated_output": "move west"],
          ],
          ["type": "item.completed", "item": ["type": "agent_message", "text": "move east"]],
          ["type": "turn.completed"],
        ]), nil, nil
      ),
      (
        .jsonEventStream, .opencode,
        jsonLines([
          ["type": "step_start", "sessionID": "session-1"],
          ["type": "tool_use", "part": ["output": "move west"]],
          ["type": "text", "part": ["text": "move east"]],
          ["type": "step_finish", "sessionID": "session-1"],
        ]), nil, nil
      ),
      (
        .copilotJSONL, .copilot,
        jsonLines([
          ["type": "assistant.reasoning_delta", "data": ["deltaContent": "move west"]],
          ["type": "tool.execution_complete", "data": ["output": "move west"]],
          ["type": "assistant.message_delta", "data": ["deltaContent": "move east"]],
          ["type": "result", "success": true],
        ]), nil, nil
      ),
      (
        .qoderJSONL, .qoder,
        jsonLines([
          [
            "type": "assistant",
            "message": [
              "content": [
                ["type": "tool_use", "text": "move west"], ["type": "text", "text": "move east"],
              ]
            ],
          ],
          ["type": "result", "is_error": false],
        ]), nil, nil
      ),
      (
        .acpJSONRPC, .acp,
        jsonLines([
          [
            "jsonrpc": "2.0", "method": "session/update",
            "params": [
              "update": [
                "sessionUpdate": "agent_thought_chunk",
                "content": ["type": "text", "text": "move west"],
              ]
            ],
          ],
          [
            "jsonrpc": "2.0", "method": "session/update",
            "params": [
              "update": [
                "sessionUpdate": "tool_call_update",
                "content": ["type": "text", "text": "move west"],
              ]
            ],
          ],
          [
            "jsonrpc": "2.0", "method": "session/update",
            "params": [
              "update": [
                "sessionUpdate": "agent_message_chunk",
                "content": ["type": "text", "text": "move east"],
              ]
            ],
          ],
          ["jsonrpc": "2.0", "id": 4, "result": [:]],
        ]), 4, nil
      ),
      (
        .piRPC, .pi,
        jsonLines([
          ["type": "agent_start"],
          ["type": "tool_execution_end", "result": "move west"],
          [
            "type": "message_update",
            "assistantMessageEvent": ["type": "text_delta", "delta": "move east"],
          ],
          ["type": "agent_end"],
        ]), nil, nil
      ),
      (
        .dshProfileJSONL, .dsh,
        jsonLines([
          ["v": 1, "type": "ready", "runtime": "open-design"],
          ["v": 1, "type": "session", "request_id": "request-1", "session_id": "dsh-session"],
          ["v": 1, "type": "tool_result", "request_id": "request-1", "output": "move west"],
          ["v": 1, "type": "text", "request_id": "request-1", "content": "move east"],
          [
            "v": 1, "type": "result", "request_id": "request-1", "session_id": "dsh-session",
            "status": "completed",
          ],
        ]), nil, "request-1"
      ),
      (.plainText, .plain, "move east\r\n", nil, nil),
    ]

    for (wire, eventParser, stream, terminalID, requestID) in cases {
      var parser = AIProviderStreamParser(
        wireFormat: wire,
        eventParser: eventParser,
        maximumOutputBytes: 4_096,
        expectedTerminalRequestID: terminalID,
        expectedRequestID: requestID
      )
      for byte in Data(stream.utf8) {
        try parser.ingest(Data([byte]))
      }
      let result = try parser.finish(exitCode: 0)
      XCTAssertEqual(result.assistantText, "move east", "\(wire.rawValue)/\(eventParser.rawValue)")
      XCTAssertFalse(result.assistantText.contains("move west"))
    }
  }

  func testCursorCumulativeFramesAndModelHeadersAreHandledStrictly() throws {
    var parser = AIProviderStreamParser(
      wireFormat: .jsonEventStream,
      eventParser: .cursor,
      maximumOutputBytes: 4_096
    )
    try parser.ingest(
      Data(
        jsonLines([
          ["type": "system"],
          [
            "type": "assistant", "message": ["content": [["type": "text", "text": "move"]]],
            "timestamp_ms": 1,
          ],
          ["type": "assistant", "message": ["content": [["type": "text", "text": "move east"]]]],
          ["type": "result"],
        ]).utf8
      )
    )
    XCTAssertEqual(try parser.finish(exitCode: 0).assistantText, "move east")
  }

  func testStructuredParsersFailClosedOnMalformedOversizedAndMissingTerminalFrames() throws {
    var malformed = AIProviderStreamParser(
      wireFormat: .jsonEventStream, eventParser: .codex, maximumOutputBytes: 128
    )
    XCTAssertThrowsError(try malformed.ingest(Data("not-json\n".utf8))) {
      XCTAssertEqual($0 as? AIProviderProtocolFailure, .invalidFrame)
    }

    var oversized = AIProviderStreamParser(
      wireFormat: .jsonEventStream,
      eventParser: .codex,
      maximumFrameBytes: 16,
      maximumOutputBytes: 128
    )
    XCTAssertThrowsError(try oversized.ingest(Data(String(repeating: "x", count: 17).utf8))) {
      XCTAssertEqual($0 as? AIProviderProtocolFailure, .oversizedFrame)
    }

    var missing = AIProviderStreamParser(
      wireFormat: .jsonEventStream, eventParser: .codex, maximumOutputBytes: 128
    )
    try missing.ingest(
      Data(jsonLines([["type": "thread.started", "thread_id": "thread"]]).utf8)
    )
    XCTAssertThrowsError(try missing.finish(exitCode: 0)) {
      XCTAssertEqual($0 as? AIProviderProtocolFailure, .missingFinalResponse)
    }

    var plain = AIProviderStreamParser(
      wireFormat: .plainText, eventParser: .plain, maximumOutputBytes: 128
    )
    try plain.ingest(Data("move east".utf8))
    XCTAssertThrowsError(try plain.finish(exitCode: 1)) {
      XCTAssertEqual($0 as? AIProviderProtocolFailure, .providerFailure)
    }
  }

  func testCodexResumeNotFoundRetriesColdExactlyOnce() async throws {
    let root = temporaryDirectory("codex-resume")
    defer { try? FileManager.default.removeItem(at: root) }
    let executable = root.appendingPathComponent("codex")
    try makeExecutable(at: executable)
    let failure = providerResult(
      jsonLines([["type": "error", "message": "thread not found"]])
    )
    let success = providerResult(
      jsonLines([
        ["type": "thread.started", "thread_id": "new-thread"],
        ["type": "turn.started"],
        ["type": "item.completed", "item": ["type": "reasoning", "text": "move west"]],
        ["type": "item.completed", "item": ["type": "agent_message", "text": "move east"]],
        ["type": "turn.completed"],
      ])
    )
    let runner = RecordedProcessRunner(results: [failure, success])
    let profile = try localProfile(
      adapterID: "codex", model: "gpt-5.6-luna", reasoning: "max"
    )
    let continuation = try AIProviderContinuation(
      profileID: profile.id,
      adapterID: "codex",
      sessionKind: .capturedCLI,
      sessionID: "old-thread"
    )
    let invocation = AICompletionInvocation(
      profile: profile,
      request: AgentModelRequest(system: "immutable protocol", input: "new observation"),
      history: [AIConversationMessage(role: .assistant, content: "move north")],
      continuation: continuation,
      workingDirectory: root.path
    )
    let result = try await LocalCLIProviderEngine(
      registry: AIAdapterRegistry(),
      processRunner: runner,
      limits: .defaults,
      environment: [
        "PATH": "",
        "MIKROKHOROS_CODEX_EXECUTABLE": executable.path,
      ]
    ).complete(invocation)
    XCTAssertEqual(result.assistantText, "move east")
    XCTAssertEqual(result.continuation?.sessionID, "new-thread")

    let requests = await runner.snapshot()
    XCTAssertEqual(requests.count, 2)
    XCTAssertEqual(Array(requests[0].arguments.prefix(3)), ["exec", "resume", "--json"])
    XCTAssertFalse(requests[0].arguments.contains("-C"))
    XCTAssertTrue(requests[0].standardInput.contains("continuation-v1"))
    XCTAssertFalse(requests[0].standardInput.contains("immutable protocol"))
    XCTAssertEqual(Array(requests[1].arguments.prefix(2)), ["exec", "--json"])
    XCTAssertTrue(requests[1].arguments.contains("-C"))
    XCTAssertTrue(requests[1].standardInput.contains("immutable protocol"))
    XCTAssertTrue(requests[1].standardInput.contains("move north"))
  }

  func testACPDialogueInitializesLoadsApprovesPromptsAndCancelsInOrder() async throws {
    let root = temporaryDirectory("acp-dialogue")
    defer { try? FileManager.default.removeItem(at: root) }
    let executable = root.appendingPathComponent("vela")
    try makeExecutable(at: executable)
    let runner = ACPRecordingRunner()
    let profile = try localProfile(adapterID: "amr")
    let continuation = try AIProviderContinuation(
      profileID: profile.id,
      adapterID: "amr",
      sessionKind: .acpLoad,
      sessionID: "old-acp-session"
    )
    let invocation = AICompletionInvocation(
      profile: profile,
      request: AgentModelRequest(system: "protocol", input: "observation"),
      history: [],
      continuation: continuation,
      workingDirectory: root.path
    )
    let result = try await LocalCLIProviderEngine(
      registry: AIAdapterRegistry(),
      processRunner: runner,
      limits: .defaults,
      environment: ["PATH": "", "MIKROKHOROS_AMR_EXECUTABLE": executable.path]
    ).complete(invocation)
    XCTAssertEqual(result.assistantText, "move east")
    XCTAssertEqual(result.continuation?.sessionID, "durable-session")
    let snapshot = await runner.snapshot()
    XCTAssertEqual(snapshot.0, ["initialize", "session/load", "session/prompt"])
    XCTAssertEqual(snapshot.1, 1)
    XCTAssertEqual(snapshot.2, ["session/cancel"])
  }

  func testLegacyBridgeProfileIsReadableButExecutionReturnsRecoveryCode() async throws {
    let profile = try AIProfile(
      id: "legacy-profile",
      name: "Legacy Codex",
      adapterID: "codex",
      transport: .roleSeparatedBridge,
      model: "gpt-5.6-luna"
    )
    let data = try JSONEncoder().encode(profile)
    XCTAssertEqual(try JSONDecoder().decode(AIProfile.self, from: data), profile)

    do {
      _ = try await AICompletionClient().complete(
        AICompletionInvocation(
          profile: profile,
          request: AgentModelRequest(system: "protocol", input: "observation"),
          history: [],
          continuation: nil,
          workingDirectory: FileManager.default.currentDirectoryPath
        )
      )
      XCTFail("legacy bridge execution must fail")
    } catch let error as MikroKhorosError {
      XCTAssertEqual(error.issue.code, "ai.profile_bridge_removed")
    }
  }

  func testSchemaSevenDecodesToNineWithEmptyContinuationsAndBoundedContinuationValidation() throws {
    var object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(WorldDocument())) as? [String: Any]
    )
    object["schemaVersion"] = 7
    object.removeValue(forKey: "providerContinuations")
    let legacy = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    let migrated = try JSONDecoder().decode(WorldDocument.self, from: legacy)
    XCTAssertEqual(migrated.schemaVersion, WorldDocument.currentSchemaVersion)
    XCTAssertTrue(migrated.providerContinuations.isEmpty)

    XCTAssertThrowsError(
      try AIProviderContinuation(
        profileID: "profile",
        adapterID: "codex",
        sessionKind: .capturedCLI,
        sessionID: String(repeating: "x", count: 513)
      )
    )
    XCTAssertThrowsError(
      try AIProviderContinuation(
        profileID: "profile",
        adapterID: "codex",
        sessionKind: .capturedCLI,
        sessionID: "line-one\nline-two"
      )
    )
  }

  func testSchemaSevenMigrationIsDurableAndRollsBackWhenSaveFails() throws {
    let root = temporaryDirectory("world-schema-migration")
    defer { try? FileManager.default.removeItem(at: root) }
    let worldURL = root.appendingPathComponent("worlds", isDirectory: true)
      .appendingPathComponent("legacy.json")
    try FileManager.default.createDirectory(
      at: worldURL.deletingLastPathComponent(), withIntermediateDirectories: true
    )
    var object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(WorldDocument())) as? [String: Any]
    )
    object["schemaVersion"] = 7
    object.removeValue(forKey: "providerContinuations")
    let legacy = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    try legacy.write(to: worldURL)

    let migrated = try WorldStore.loadMigratingIfNeeded(
      from: worldURL, root: root
    )
    XCTAssertEqual(migrated.schemaVersion, WorldDocument.currentSchemaVersion)
    let durableObject = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(contentsOf: worldURL)) as? [String: Any]
    )
    XCTAssertEqual(
      durableObject["schemaVersion"] as? Int,
      WorldDocument.currentSchemaVersion
    )
    XCTAssertNotNil(durableObject["providerContinuations"])

    try legacy.write(to: worldURL, options: .atomic)
    XCTAssertThrowsError(
      try WorldStore.loadMigratingIfNeeded(
        from: worldURL,
        maximumBytes: legacy.count,
        root: root
      )
    )
    XCTAssertEqual(try Data(contentsOf: worldURL), legacy)
    let transactionRoot = root.appendingPathComponent("transactions", isDirectory: true)
    let remainingTransactions =
      (try? FileManager.default.contentsOfDirectory(atPath: transactionRoot.path)) ?? []
    XCTAssertTrue(remainingTransactions.isEmpty)
  }

  #if !os(Windows)
    func testDirectProcessRunnerDeliversStdinAndWorkingDirectoryWithoutShell() async throws {
      let root = temporaryDirectory("process-runner")
      defer { try? FileManager.default.removeItem(at: root) }
      let runner = ProviderProcessRunner()
      let input = try await runner.run(
        ProviderProcessRequest(
          executablePath: "/bin/cat",
          arguments: [],
          standardInput: "bounded stdin",
          workingDirectory: root.path,
          maximumOutputBytes: 1_024,
          inactivityTimeout: .seconds(2)
        )
      )
      XCTAssertEqual(input.exitCode, 0)
      XCTAssertEqual(String(data: input.standardOutput, encoding: .utf8), "bounded stdin")

      let cwd = try await runner.run(
        ProviderProcessRequest(
          executablePath: "/bin/pwd",
          arguments: [],
          standardInput: "",
          workingDirectory: root.path,
          maximumOutputBytes: 1_024,
          inactivityTimeout: .seconds(2)
        )
      )
      let observedPath = try XCTUnwrap(
        String(data: cwd.standardOutput, encoding: .utf8)?
          .trimmingCharacters(in: .whitespacesAndNewlines)
      )
      let observedID = try URL(fileURLWithPath: observedPath).resourceValues(
        forKeys: [.fileResourceIdentifierKey]
      ).fileResourceIdentifier
      let expectedID = try root.resourceValues(
        forKeys: [.fileResourceIdentifierKey]
      ).fileResourceIdentifier
      XCTAssertEqual(String(describing: observedID), String(describing: expectedID))
    }
  #endif
}

private func localProfile(
  adapterID: String,
  model: String = "default",
  reasoning: String? = nil
) throws -> AIProfile {
  try AIProfile(
    id: "profile-\(adapterID)",
    name: "Profile \(adapterID)",
    adapterID: adapterID,
    transport: .localCLI,
    model: model,
    reasoningEffort: reasoning
  )
}

private func temporaryDirectory(_ label: String) -> URL {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
    "mikrokhoros-\(label)-\(UUID().uuidString)",
    isDirectory: true
  )
  try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  return directory
}

private func makeExecutable(at url: URL) throws {
  try Data().write(to: url)
  #if !os(Windows)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
  #endif
}

private func providerResult(
  _ output: String,
  stderr: String = "",
  exitCode: Int? = 0
) -> ProviderProcessResult {
  ProviderProcessResult(
    standardOutput: Data(output.utf8),
    standardErrorTail: Data(stderr.utf8),
    exitCode: exitCode,
    terminationDescription: exitCode.map { "exited(\($0))" } ?? "signaled"
  )
}

private func jsonLines(_ objects: [[String: Any]]) -> String {
  objects.map { object in
    let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    return String(decoding: data, as: UTF8.self)
  }.joined(separator: "\r\n") + "\r\n"
}

private func jsonLineData(_ object: [String: Any]) -> Data {
  var data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
  data.append(0x0A)
  return data
}

private func jsonRPCResponse(id: Int, result: [String: Any]) -> Data {
  jsonLineData(["jsonrpc": "2.0", "id": id, "result": result])
}
