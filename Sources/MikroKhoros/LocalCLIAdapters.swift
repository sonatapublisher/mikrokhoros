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

public enum AIAdapterWireFormat: String, Codable, CaseIterable, Sendable {
  case claudeJSONL = "claude-jsonl"
  case jsonEventStream = "json-event-stream"
  case copilotJSONL = "copilot-jsonl"
  case qoderJSONL = "qoder-jsonl"
  case acpJSONRPC = "acp-json-rpc"
  case piRPC = "pi-rpc"
  case dshProfileJSONL = "dsh-profile-jsonl"
  case plainText = "plain-text"
}

public enum AIAdapterEventParser: String, Codable, CaseIterable, Sendable {
  case claude
  case codex
  case opencode
  case cursor
  case copilot
  case qoder
  case acp
  case pi
  case dsh
  case plain
}

public enum AIPromptDelivery: String, Codable, Sendable {
  case standardInput = "stdin"
  case promptFile = "prompt-file"
  case boundedArguments = "bounded-argv"
  case protocolMessages = "protocol-messages"
}

public enum AISessionStrategy: String, Codable, Sendable {
  case stateless
  case generatedCLI = "generated-cli"
  case capturedCLI = "captured-cli"
  case acpLoad = "acp-load"
  case profileStdio = "profile-stdio"

  var continuationKind: AIProviderSessionKind? {
    switch self {
    case .stateless: nil
    case .generatedCLI: .generatedCLI
    case .capturedCLI: .capturedCLI
    case .acpLoad: .acpLoad
    case .profileStdio: .profileStdio
    }
  }
}

public enum AIProbeParser: String, Codable, CaseIterable, Sendable {
  case plainVersion = "plain-version"
  case claudeAuthStatus = "claude-auth-status"
  case codexLoginStatus = "codex-login-status"
  case cursorAuthStatus = "cursor-auth-status"
  case codexModelsJSON = "codex-models-json"
  case codebuddyHelpModels = "codebuddy-help-models"
  case cursorModels = "cursor-models"
  case opencodeModels = "opencode-models"
  case dshModels = "dsh-models"
  case grokModels = "grok-models"
  case lines = "lines"
}

public struct AIProbeDefinition: Codable, Equatable, Sendable {
  public let arguments: [String]
  public let fallbackArguments: [String]?
  public let timeoutMilliseconds: Int
  public let parser: AIProbeParser

  public init(
    arguments: [String],
    fallbackArguments: [String]? = nil,
    timeoutMilliseconds: Int = 5_000,
    parser: AIProbeParser
  ) {
    self.arguments = arguments
    self.fallbackArguments = fallbackArguments
    self.timeoutMilliseconds = min(max(timeoutMilliseconds, 1), 60_000)
    self.parser = parser
  }
}

public struct LocalCLIAdapterDefinition: Equatable, Sendable {
  public let metadata: AIAdapterDefinition
  public let baseAdapterID: String
  public let executable: String
  public let fallbackExecutables: [String]
  public let executableEnvironmentVariable: String?
  public let prefixArguments: [String]
  public let versionProbe: AIProbeDefinition
  public let helpProbe: AIProbeDefinition?
  public let authProbe: AIProbeDefinition?
  public let modelProbe: AIProbeDefinition?
  public let fallbackModels: [AIModelOption]
  public let defaultModel: String
  public let reasoningOptions: [String]
  public let serviceTierOptions: [String]
  public let promptDelivery: AIPromptDelivery
  public let wireFormat: AIAdapterWireFormat
  public let eventParser: AIAdapterEventParser
  public let sessionStrategy: AISessionStrategy
  public let environmentReferences: [String: String]
  public let inactivityTimeoutSeconds: Int
  public let maximumPromptArgumentBytes: Int?
  public let autoApprovesPermissions: Bool

  public init(
    metadata: AIAdapterDefinition,
    baseAdapterID: String? = nil,
    executable: String,
    fallbackExecutables: [String] = [],
    executableEnvironmentVariable: String? = nil,
    prefixArguments: [String] = [],
    versionProbe: AIProbeDefinition = .init(
      arguments: ["--version"], parser: .plainVersion
    ),
    helpProbe: AIProbeDefinition? = .init(arguments: ["--help"], parser: .plainVersion),
    authProbe: AIProbeDefinition? = nil,
    modelProbe: AIProbeDefinition? = nil,
    fallbackModels: [AIModelOption] = [.init(id: "default", label: "Default")],
    defaultModel: String = "default",
    reasoningOptions: [String] = [],
    serviceTierOptions: [String] = [],
    promptDelivery: AIPromptDelivery = .standardInput,
    wireFormat: AIAdapterWireFormat,
    eventParser: AIAdapterEventParser,
    sessionStrategy: AISessionStrategy = .stateless,
    environmentReferences: [String: String] = [:],
    inactivityTimeoutSeconds: Int = 10 * 60,
    maximumPromptArgumentBytes: Int? = nil,
    autoApprovesPermissions: Bool = true
  ) {
    self.metadata = metadata
    self.baseAdapterID = baseAdapterID ?? metadata.id
    self.executable = executable
    self.fallbackExecutables = fallbackExecutables
    self.executableEnvironmentVariable = executableEnvironmentVariable
    self.prefixArguments = prefixArguments
    self.versionProbe = versionProbe
    self.helpProbe = helpProbe
    self.authProbe = authProbe
    self.modelProbe = modelProbe
    self.fallbackModels = Self.withDefault(fallbackModels)
    self.defaultModel = defaultModel
    self.reasoningOptions = reasoningOptions
    self.serviceTierOptions = serviceTierOptions
    self.promptDelivery = promptDelivery
    self.wireFormat = wireFormat
    self.eventParser = eventParser
    self.sessionStrategy = sessionStrategy
    self.environmentReferences = environmentReferences
    self.inactivityTimeoutSeconds = min(max(inactivityTimeoutSeconds, 1), 24 * 60 * 60)
    self.maximumPromptArgumentBytes = maximumPromptArgumentBytes
    self.autoApprovesPermissions = autoApprovesPermissions
  }

  private static func withDefault(_ models: [AIModelOption]) -> [AIModelOption] {
    if models.contains(where: { $0.id == "default" }) { return models }
    return [.init(id: "default", label: "Default")] + models
  }
}

extension LocalCLIAdapterDefinition {
  public static let shipped: [LocalCLIAdapterDefinition] = {
    let defaultModel = AIModelOption(id: "default", label: "Default")
    let codexReasoning = [
      "default", "none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra",
    ]
    let codexModels: [AIModelOption] = [
      defaultModel,
      .init(
        id: "gpt-5.6-luna", reasoningOptions: codexReasoning,
        serviceTierOptions: ["default", "priority"]
      ),
      .init(id: "gpt-5.6-sol", reasoningOptions: codexReasoning),
      .init(id: "gpt-5.6-terra", reasoningOptions: codexReasoning),
      .init(id: "gpt-5.5", reasoningOptions: codexReasoning),
      .init(id: "gpt-5.4", reasoningOptions: codexReasoning),
      .init(id: "gpt-5.3-codex", reasoningOptions: codexReasoning),
    ]

    func metadata(
      _ id: String,
      _ name: String,
      _ binaries: [String],
      reasoning: Bool = false,
      serviceTier: Bool = false
    ) -> AIAdapterDefinition {
      AIAdapterDefinition(
        id: id,
        name: name,
        category: .localCLI,
        transport: .localCLI,
        binaries: binaries,
        supportsReasoning: reasoning,
        supportsServiceTier: serviceTier
      )
    }

    func definition(
      _ id: String,
      _ name: String,
      executable: String,
      fallbacks: [String] = [],
      wire: AIAdapterWireFormat,
      parser: AIAdapterEventParser,
      session: AISessionStrategy = .stateless,
      prompt: AIPromptDelivery = .standardInput,
      models: [AIModelOption] = [defaultModel],
      reasoning: [String] = [],
      serviceTiers: [String] = [],
      modelProbe: AIProbeDefinition? = nil,
      authProbe: AIProbeDefinition? = nil,
      helpArguments: [String] = ["--help"],
      inactivity: Int = 10 * 60,
      maximumPromptArgumentBytes: Int? = nil
    ) -> LocalCLIAdapterDefinition {
      let binaries = [executable] + fallbacks
      return LocalCLIAdapterDefinition(
        metadata: metadata(
          id, name, binaries, reasoning: !reasoning.isEmpty, serviceTier: !serviceTiers.isEmpty
        ),
        executable: executable,
        fallbackExecutables: fallbacks,
        executableEnvironmentVariable:
          "MIKROKHOROS_\(id.uppercased().replacingOccurrences(of: "-", with: "_"))_EXECUTABLE",
        helpProbe: .init(arguments: helpArguments, parser: .plainVersion),
        authProbe: authProbe,
        modelProbe: modelProbe,
        fallbackModels: models,
        reasoningOptions: reasoning,
        serviceTierOptions: serviceTiers,
        promptDelivery: prompt,
        wireFormat: wire,
        eventParser: parser,
        sessionStrategy: session,
        inactivityTimeoutSeconds: inactivity,
        maximumPromptArgumentBytes: maximumPromptArgumentBytes
      )
    }

    let result: [LocalCLIAdapterDefinition] = [
      definition(
        "claude", "Claude Code", executable: "claude", fallbacks: ["openclaude"],
        wire: .claudeJSONL, parser: .claude, session: .generatedCLI,
        authProbe: .init(arguments: ["auth", "status"], parser: .claudeAuthStatus),
        helpArguments: ["-p", "--help"]
      ),
      definition("amp", "Amp", executable: "amp", wire: .claudeJSONL, parser: .claude),
      definition(
        "codebuddy", "CodeBuddy", executable: "codebuddy", fallbacks: ["cbc"],
        wire: .claudeJSONL, parser: .claude, session: .generatedCLI,
        reasoning: ["default", "none", "minimal", "low", "medium", "high", "xhigh", "max"],
        modelProbe: .init(
          arguments: ["--help"], timeoutMilliseconds: 10_000, parser: .codebuddyHelpModels
        ),
        helpArguments: ["-p", "--help"]
      ),
      definition(
        "codex", "Codex", executable: "codex", wire: .jsonEventStream, parser: .codex,
        session: .capturedCLI, models: codexModels, reasoning: codexReasoning,
        serviceTiers: ["default", "priority", "standard", "flex"],
        modelProbe: .init(
          arguments: ["debug", "models", "--bundled"],
          fallbackArguments: ["debug", "models"], parser: .codexModelsJSON
        ),
        authProbe: .init(arguments: ["login", "status"], parser: .codexLoginStatus)
      ),
      definition(
        "cursor-agent", "Cursor Agent", executable: "cursor-agent",
        wire: .jsonEventStream, parser: .cursor,
        modelProbe: .init(arguments: ["models"], parser: .cursorModels),
        authProbe: .init(arguments: ["status"], parser: .cursorAuthStatus)
      ),
      definition(
        "opencode", "OpenCode", executable: "opencode-cli", fallbacks: ["opencode"],
        wire: .jsonEventStream, parser: .opencode, session: .capturedCLI,
        models: [defaultModel, .init(id: "openai/gpt-5.6-luna")],
        reasoning: ["default", "minimal", "low", "medium", "high", "xhigh", "max"],
        modelProbe: .init(
          arguments: ["models", "--verbose"], timeoutMilliseconds: 15_000,
          parser: .opencodeModels
        )
      ),
      definition(
        "mimo", "Mimo", executable: "mimo", wire: .jsonEventStream, parser: .opencode
      ),
      definition(
        "byok-opencode", "BYOK OpenCode", executable: "opencode-cli",
        fallbacks: ["opencode"], wire: .jsonEventStream, parser: .opencode
      ),
      definition(
        "copilot", "GitHub Copilot CLI", executable: "copilot",
        fallbacks: ["github-copilot"],
        wire: .copilotJSONL, parser: .copilot, inactivity: 30 * 60
      ),
      definition(
        "qoder", "Qoder", executable: "qodercli", wire: .qoderJSONL, parser: .qoder,
        models: [
          defaultModel, .init(id: "lite"), .init(id: "efficient"), .init(id: "auto"),
          .init(id: "performance"), .init(id: "ultimate"),
        ]
      ),
      definition(
        "amr", "Vela / AMR", executable: "vela", wire: .acpJSONRPC, parser: .acp,
        session: .acpLoad, prompt: .protocolMessages
      ),
      definition(
        "devin", "Devin", executable: "devin", wire: .acpJSONRPC, parser: .acp,
        prompt: .protocolMessages),
      definition(
        "hermes", "Hermes", executable: "hermes", wire: .acpJSONRPC, parser: .acp,
        prompt: .protocolMessages),
      definition(
        "kimi", "Kimi", executable: "kimi", wire: .acpJSONRPC, parser: .acp,
        prompt: .protocolMessages),
      definition(
        "kiro", "Kiro", executable: "kiro-cli", fallbacks: ["kiro"], wire: .acpJSONRPC,
        parser: .acp, prompt: .protocolMessages),
      definition(
        "kilo", "Kilo", executable: "kilo", wire: .acpJSONRPC, parser: .acp,
        prompt: .protocolMessages),
      definition(
        "reasonix", "Reasonix", executable: "reasonix", fallbacks: ["dsnix"], wire: .acpJSONRPC,
        parser: .acp, prompt: .protocolMessages),
      definition(
        "trae-cli", "Trae CLI", executable: "traecli", wire: .acpJSONRPC, parser: .acp,
        prompt: .protocolMessages),
      definition(
        "vibe", "Mistral Vibe", executable: "vibe-acp", wire: .acpJSONRPC, parser: .acp,
        prompt: .protocolMessages),
      definition(
        "pi", "Pi Agent", executable: "pi", wire: .piRPC, parser: .pi,
        prompt: .protocolMessages,
        reasoning: ["default", "off", "minimal", "low", "medium", "high", "xhigh"]
      ),
      definition(
        "deepseek-harness", "DeepSeek Harness", executable: "dsh",
        wire: .dshProfileJSONL, parser: .dsh, session: .profileStdio,
        prompt: .protocolMessages,
        modelProbe: .init(
          arguments: ["--profile", "open-design", "--models"],
          timeoutMilliseconds: 10_000, parser: .dshModels
        )
      ),
      definition(
        "aider", "Aider", executable: "aider", wire: .plainText, parser: .plain,
        prompt: .boundedArguments, maximumPromptArgumentBytes: 30_000),
      definition(
        "antigravity", "Antigravity", executable: "agy", wire: .plainText, parser: .plain,
        prompt: .boundedArguments, maximumPromptArgumentBytes: 30_000),
      definition(
        "atomcode", "AtomCode", executable: "atomcode", wire: .plainText, parser: .plain,
        prompt: .promptFile),
      definition(
        "deepseek", "DeepSeek CLI", executable: "deepseek", fallbacks: ["codewhale"],
        wire: .plainText, parser: .plain, prompt: .boundedArguments,
        maximumPromptArgumentBytes: 30_000),
      definition(
        "grok-build", "Grok Build", executable: "grok", wire: .plainText, parser: .plain,
        prompt: .promptFile,
        reasoning: ["low", "medium", "high", "xhigh", "max"],
        modelProbe: .init(
          arguments: ["models"], timeoutMilliseconds: 10_000, parser: .grokModels
        ),
        helpArguments: ["-p", "--help"]
      ),
      definition("qwen", "Qwen", executable: "qwen", wire: .plainText, parser: .plain),
    ]
    precondition(result.count == 27, "the shipped local-CLI registry must contain 27 adapters")
    precondition(
      Set(result.map(\.metadata.id)).count == result.count, "duplicate shipped adapter id")
    return result
  }()
}

public struct AIAdapterRegistry: Sendable {
  public let localDefinitions: [LocalCLIAdapterDefinition]
  public let customConfigurationDiagnostic: String?

  public var definitions: [AIAdapterDefinition] {
    AIAdapterCatalog.definitions + localDefinitions.map(\.metadata)
  }

  public init(
    localDefinitions: [LocalCLIAdapterDefinition] = LocalCLIAdapterDefinition.shipped,
    customConfigurationDiagnostic: String? = nil
  ) {
    precondition(
      Set(localDefinitions.map(\.metadata.id)).count == localDefinitions.count,
      "duplicate AI adapter id in runtime registry"
    )
    self.localDefinitions = localDefinitions
    self.customConfigurationDiagnostic = customConfigurationDiagnostic.map {
      String($0.prefix(512)).replacingOccurrences(of: "\n", with: " ")
    }
  }

  public static func loadDefault(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    fileManager: FileManager = .default
  ) -> AIAdapterRegistry {
    let root: URL
    if let configured = environment["MIKROKHOROS_HOME"], !configured.isEmpty {
      root = URL(fileURLWithPath: configured, isDirectory: true)
    } else {
      root = fileManager.homeDirectoryForCurrentUser
        .appendingPathComponent(".mikrokhoros", isDirectory: true)
    }
    return CustomAIAdapterLoader.load(
      from: root.appendingPathComponent("adapters.local.json"),
      shipped: LocalCLIAdapterDefinition.shipped,
      environment: environment,
      fileManager: fileManager
    )
  }

  public func definition(id: String) -> AIAdapterDefinition? {
    definitions.first { $0.id == id }
  }

  public func localDefinition(id: String) -> LocalCLIAdapterDefinition? {
    localDefinitions.first { $0.metadata.id == id }
  }

  public func diagnose(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    processRunner: any ProviderProcessRunning = ProviderProcessRunner(),
    fileManager: FileManager = .default
  ) async -> [AIAdapterAvailability] {
    let safeFileManager = SendableFileManager(fileManager)
    var results: [AIAdapterAvailability] =
      definitions
      .filter { $0.category != .localCLI }
      .map { AIAdapterAvailability(definition: $0, status: .ready) }

    for start in stride(from: 0, to: localDefinitions.count, by: 8) {
      let end = min(start + 8, localDefinitions.count)
      let batch = Array(localDefinitions[start..<end])
      let batchResults = await withTaskGroup(
        of: (Int, AIAdapterAvailability).self,
        returning: [AIAdapterAvailability].self
      ) { group in
        for (offset, definition) in batch.enumerated() {
          group.addTask {
            let result = await diagnoseLocalAdapter(
              definition,
              environment: environment,
              processRunner: processRunner,
              fileManager: safeFileManager.value
            )
            return (offset, result)
          }
        }
        var ordered = [AIAdapterAvailability?](repeating: nil, count: batch.count)
        for await (offset, result) in group { ordered[offset] = result }
        return ordered.compactMap { $0 }
      }
      results.append(contentsOf: batchResults)
    }
    return results
  }

  public func diagnose(
    adapterID: String,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    processRunner: any ProviderProcessRunning = ProviderProcessRunner(),
    fileManager: FileManager = .default
  ) async -> AIAdapterAvailability? {
    guard let definition = definition(id: adapterID) else { return nil }
    guard definition.category == .localCLI,
      let local = localDefinition(id: adapterID)
    else {
      return AIAdapterAvailability(definition: definition, status: .ready)
    }
    return await diagnoseLocalAdapter(
      local,
      environment: environment,
      processRunner: processRunner,
      fileManager: fileManager
    )
  }
}

private struct SendableFileManager: @unchecked Sendable {
  let value: FileManager

  init(_ value: FileManager) {
    self.value = value
  }
}

public enum AIExecutableResolver {
  public static func resolve(
    definition: LocalCLIAdapterDefinition,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    fileManager: FileManager = .default
  ) -> String? {
    let path = environment["PATH"] ?? ""
    let override = definition.executableEnvironmentVariable.flatMap { environment[$0] }

    if let override, !override.isEmpty,
      let resolved = resolveConfigured(
        override, path: path, environment: environment, fileManager: fileManager
      )
    {
      return resolved
    }
    if definition.baseAdapterID != definition.metadata.id,
      let resolved = resolveConfigured(
        definition.executable, path: path, environment: environment, fileManager: fileManager
      )
    {
      return resolved
    }

    let common = commonToolDirectories(environment: environment, fileManager: fileManager)
    if let resolved = search(
      names: [definition.executable], directories: pathDirectories(path),
      environment: environment, fileManager: fileManager
    ) {
      return resolved
    }
    if let resolved = search(
      names: [definition.executable], directories: common,
      environment: environment, fileManager: fileManager
    ) {
      return resolved
    }
    if let resolved = search(
      names: definition.fallbackExecutables,
      directories: pathDirectories(path) + common,
      environment: environment,
      fileManager: fileManager
    ) {
      return resolved
    }

    if definition.baseAdapterID == "codex" || definition.metadata.id == "codex" {
      let bundleCandidates = [
        "/Applications/Codex.app/Contents/Resources/codex",
        "/Applications/Codex.app/Contents/MacOS/codex",
        fileManager.homeDirectoryForCurrentUser.path
          + "/Applications/Codex.app/Contents/Resources/codex",
      ]
      for candidate in bundleCandidates where isExecutable(candidate, fileManager: fileManager) {
        return canonical(candidate)
      }
    }
    return nil
  }

  private static func resolveConfigured(
    _ value: String,
    path: String,
    environment: [String: String],
    fileManager: FileManager
  ) -> String? {
    if value.contains("/") || value.contains("\\") {
      let candidate = URL(fileURLWithPath: value).standardizedFileURL.path
      guard isExecutable(candidate, fileManager: fileManager) else { return nil }
      return canonical(candidate)
    }
    return search(
      names: [value],
      directories: pathDirectories(path)
        + commonToolDirectories(environment: environment, fileManager: fileManager),
      environment: environment,
      fileManager: fileManager
    )
  }

  private static func search(
    names: [String],
    directories: [String],
    environment: [String: String],
    fileManager: FileManager
  ) -> String? {
    guard !names.isEmpty else { return nil }
    #if os(Windows)
      let extensions = (environment["PATHEXT"] ?? ".COM;.EXE;.BAT;.CMD")
        .split(separator: ";").map(String.init)
      let suffixes = [""] + extensions
    #else
      let suffixes = [""]
    #endif
    for directory in directories where !directory.isEmpty {
      for name in names where !name.isEmpty {
        for suffix in suffixes {
          #if os(Windows)
            let hasKnownExtension = extensions.contains {
              name.lowercased().hasSuffix($0.lowercased())
            }
            let filename = hasKnownExtension ? name : name + suffix
          #else
            let filename = name
          #endif
          let candidate = URL(fileURLWithPath: directory, isDirectory: true)
            .appendingPathComponent(filename).standardizedFileURL.path
          if isExecutable(candidate, fileManager: fileManager) { return canonical(candidate) }
        }
      }
    }
    return nil
  }

  private static func pathDirectories(_ path: String) -> [String] {
    #if os(Windows)
      return path.split(separator: ";", omittingEmptySubsequences: true).map(String.init)
    #else
      return path.split(separator: ":", omittingEmptySubsequences: true).map(String.init)
    #endif
  }

  private static func commonToolDirectories(
    environment: [String: String],
    fileManager: FileManager
  ) -> [String] {
    let user = fileManager.homeDirectoryForCurrentUser.path
    var directories = [
      user + "/.local/bin",
      user + "/bin",
      user + "/.cargo/bin",
      user + "/.bun/bin",
      user + "/.npm-global/bin",
      "/opt/homebrew/bin",
      "/usr/local/bin",
      "/usr/bin",
    ]
    #if os(Windows)
      for key in ["LOCALAPPDATA", "APPDATA", "ProgramFiles"] {
        if let value = environment[key], !value.isEmpty {
          directories.append(value)
          directories.append(URL(fileURLWithPath: value).appendingPathComponent("npm").path)
        }
      }
    #endif
    var seen = Set<String>()
    return directories.filter { seen.insert($0).inserted }
  }

  private static func isExecutable(_ path: String, fileManager: FileManager) -> Bool {
    #if os(Windows)
      var isDirectory: ObjCBool = false
      return fileManager.fileExists(atPath: path, isDirectory: &isDirectory)
        && !isDirectory.boolValue
    #else
      return fileManager.isExecutableFile(atPath: path)
    #endif
  }

  private static func canonical(_ path: String) -> String {
    // Keep the selected PATH/app-bundle identity stable across probes and
    // execution. Do not silently replace a user-facing shim such as
    // /opt/homebrew/bin/codex with its versioned package-store target.
    URL(fileURLWithPath: path).standardizedFileURL.path
  }
}

private func diagnoseLocalAdapter(
  _ definition: LocalCLIAdapterDefinition,
  environment: [String: String],
  processRunner: any ProviderProcessRunning,
  fileManager: FileManager
) async -> AIAdapterAvailability {
  guard
    let executable = AIExecutableResolver.resolve(
      definition: definition, environment: environment, fileManager: fileManager
    )
  else {
    return AIAdapterAvailability(definition: definition.metadata, status: .notInstalled)
  }

  let directory = fileManager.temporaryDirectory.appendingPathComponent(
    "mikrokhoros-provider-probe-\(UUID().uuidString)", isDirectory: true
  )
  do {
    try fileManager.createDirectory(at: directory, withIntermediateDirectories: false)
    #if !os(Windows)
      try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    #endif
  } catch {
    return AIAdapterAvailability(
      definition: definition.metadata,
      status: .probeFailed,
      resolvedExecutable: executable,
      authStatus: .unknown,
      modelSource: .fallback,
      models: definition.fallbackModels,
      diagnostics: ["could not create the neutral probe directory"]
    )
  }
  defer { try? fileManager.removeItem(at: directory) }

  let versionResult = await runProbe(
    definition.versionProbe,
    executable: executable,
    workingDirectory: directory.path,
    environment: [:],
    processRunner: processRunner
  )
  guard case .success(let versionProcess) = versionResult else {
    return AIAdapterAvailability(
      definition: definition.metadata,
      status: .probeFailed,
      resolvedExecutable: executable,
      authStatus: .unknown,
      modelSource: .fallback,
      models: definition.fallbackModels,
      diagnostics: ["version probe failed"]
    )
  }
  guard versionProcess.exitCode == 0 else {
    return AIAdapterAvailability(
      definition: definition.metadata,
      status: .incompatible,
      resolvedExecutable: executable,
      authStatus: .unknown,
      modelSource: .fallback,
      models: definition.fallbackModels,
      diagnostics: ["version probe returned a nonzero exit status"]
    )
  }
  let version = safeProbeLine(
    versionProcess.standardOutput, fallback: versionProcess.standardErrorTail)

  async let helpResult = runOptionalProbe(
    definition.helpProbe,
    executable: executable,
    workingDirectory: directory.path,
    processRunner: processRunner
  )
  async let authResult = runAuthProbe(
    definition.authProbe,
    executable: executable,
    workingDirectory: directory.path,
    processRunner: processRunner
  )
  async let modelResult = runModelProbe(
    definition.modelProbe,
    executable: executable,
    workingDirectory: directory.path,
    processRunner: processRunner
  )
  let (help, auth, model) = await (helpResult, authResult, modelResult)

  if case .failure = help {
    return AIAdapterAvailability(
      definition: definition.metadata,
      status: .incompatible,
      resolvedExecutable: executable,
      version: version,
      authStatus: .unknown,
      modelSource: .fallback,
      models: definition.fallbackModels,
      diagnostics: ["help/capability probe was incompatible"]
    )
  }

  let authStatus: AIAuthStatus
  var status: AIAdapterStatus = .ready
  var diagnostics: [String] = []
  switch auth {
  case .notConfigured:
    authStatus = .unknown
  case .success(let output):
    authStatus = classifyAuth(output, parser: definition.authProbe?.parser)
    if authStatus == .required { status = .authRequired }
    if authStatus == .failed { status = .probeFailed }
  case .failure:
    authStatus = .failed
    status = .probeFailed
    diagnostics.append("authentication probe failed")
  }

  let models: [AIModelOption]
  let modelSource: AIModelSource
  switch model {
  case .notConfigured:
    models = definition.fallbackModels
    modelSource = .fallback
  case .success(let output):
    if let parsed = parseModels(output, parser: definition.modelProbe?.parser), !parsed.isEmpty {
      models = ensureDefault(parsed)
      modelSource = .dynamic
    } else {
      models = definition.fallbackModels
      modelSource = .fallback
      diagnostics.append("model probe returned no usable model metadata")
    }
  case .failure:
    models = definition.fallbackModels
    modelSource = .fallback
    diagnostics.append("model probe failed; using fallback models")
  }

  let missingEnvironmentReferences = definition.environmentReferences.values
    .filter { environment[$0]?.isEmpty != false }
  if !missingEnvironmentReferences.isEmpty {
    diagnostics.append("one or more custom environment references are not set")
  }
  return AIAdapterAvailability(
    definition: definition.metadata,
    status: status,
    resolvedExecutable: executable,
    version: version,
    authStatus: authStatus,
    modelSource: modelSource,
    models: models,
    diagnostics: Array(diagnostics.prefix(8))
  )
}

private enum OptionalProbeResult: Sendable {
  case notConfigured
  case success(ProviderProcessResult)
  case failure
}

private func runOptionalProbe(
  _ probe: AIProbeDefinition?,
  executable: String,
  workingDirectory: String,
  processRunner: any ProviderProcessRunning
) async -> OptionalProbeResult {
  guard let probe else { return .notConfigured }
  switch await runProbe(
    probe,
    executable: executable,
    workingDirectory: workingDirectory,
    environment: [:],
    processRunner: processRunner
  ) {
  case .success(let result) where result.exitCode == 0: return .success(result)
  default: return .failure
  }
}

/// Authentication commands commonly use a nonzero exit status to mean
/// "installed but signed out". Preserve their bounded output for the auth
/// classifier instead of collapsing that state into an undifferentiated
/// probe failure.
private func runAuthProbe(
  _ probe: AIProbeDefinition?,
  executable: String,
  workingDirectory: String,
  processRunner: any ProviderProcessRunning
) async -> OptionalProbeResult {
  guard let probe else { return .notConfigured }
  switch await runProbe(
    probe,
    executable: executable,
    workingDirectory: workingDirectory,
    environment: [:],
    processRunner: processRunner
  ) {
  case .success(let result): return .success(result)
  case .failure: return .failure
  }
}

private func runModelProbe(
  _ probe: AIProbeDefinition?,
  executable: String,
  workingDirectory: String,
  processRunner: any ProviderProcessRunning
) async -> OptionalProbeResult {
  guard let probe else { return .notConfigured }
  let first = await runOptionalProbe(
    probe, executable: executable, workingDirectory: workingDirectory,
    processRunner: processRunner
  )
  if case .success = first { return first }
  guard let fallbackArguments = probe.fallbackArguments else { return first }
  let fallback = AIProbeDefinition(
    arguments: fallbackArguments,
    timeoutMilliseconds: probe.timeoutMilliseconds,
    parser: probe.parser
  )
  return await runOptionalProbe(
    fallback, executable: executable, workingDirectory: workingDirectory,
    processRunner: processRunner
  )
}

private func runProbe(
  _ probe: AIProbeDefinition,
  executable: String,
  workingDirectory: String,
  environment: [String: String?],
  processRunner: any ProviderProcessRunning
) async -> Result<ProviderProcessResult, Error> {
  do {
    return .success(
      try await withThrowingTaskGroup(of: ProviderProcessResult.self) { group in
        group.addTask {
          try await processRunner.run(
            ProviderProcessRequest(
              executablePath: executable,
              arguments: probe.arguments,
              standardInput: "",
              workingDirectory: workingDirectory,
              environment: environment,
              maximumOutputBytes: 1 * 1_024 * 1_024,
              inactivityTimeout: .milliseconds(probe.timeoutMilliseconds)
            )
          )
        }
        group.addTask {
          try await Task.sleep(for: .milliseconds(probe.timeoutMilliseconds))
          throw MikroKhorosError.runtime(
            "ai.adapter_probe_timeout", "the local AI adapter probe timed out"
          )
        }
        defer { group.cancelAll() }
        guard let result = try await group.next() else {
          throw MikroKhorosError.runtime(
            "ai.adapter_probe_failed", "the local AI adapter probe produced no result"
          )
        }
        return result
      }
    )
  } catch {
    return .failure(error)
  }
}

private func safeProbeLine(_ primary: Data, fallback: Data) -> String? {
  for data in [primary, fallback] {
    guard let text = String(data: data, encoding: .utf8) else { continue }
    if let line = text.split(whereSeparator: \Character.isNewline).first {
      let safe = String(line.prefix(256)).trimmingCharacters(in: .whitespacesAndNewlines)
      if !safe.isEmpty { return safe }
    }
  }
  return nil
}

private func classifyAuth(
  _ result: ProviderProcessResult,
  parser: AIProbeParser?
) -> AIAuthStatus {
  let data = result.standardOutput + result.standardErrorTail
  guard let text = String(data: data, encoding: .utf8)?.lowercased() else { return .failed }
  let compact = text.filter { !$0.isWhitespace }
  let missing =
    text.contains("not logged")
    || text.contains("not authenticated")
    || text.contains("authentication required")
    || text.contains("login required")
    || text.contains("unauthenticated")
    || compact.contains(#""authenticated":false"#)
    || compact.contains(#""loggedin":false"#)
    || compact.contains(#""logged_in":false"#)
  if missing { return .required }

  guard result.exitCode == 0 else { return .failed }
  switch parser {
  case .codexLoginStatus:
    return text.contains("logged in") ? .authenticated : .failed
  case .claudeAuthStatus:
    if compact.contains(#""authenticated":true"#)
      || compact.contains(#""loggedin":true"#)
      || compact.contains(#""logged_in":true"#)
    {
      return .authenticated
    }
    // Claude versions have emitted both structured JSON and human-readable
    // status text. A successful probe with no failure signature is healthy.
    return .authenticated
  case .cursorAuthStatus:
    return .authenticated
  default:
    return .authenticated
  }
}

private func ensureDefault(_ models: [AIModelOption]) -> [AIModelOption] {
  var seen = Set<String>()
  let unique = models.filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
  if unique.contains(where: { $0.id == "default" }) { return unique }
  return [.init(id: "default", label: "Default")] + unique
}

private func parseModels(
  _ result: ProviderProcessResult,
  parser: AIProbeParser?
) -> [AIModelOption]? {
  guard result.exitCode == 0 else { return nil }
  switch parser {
  case .codexModelsJSON:
    struct Model: Decodable {
      struct Reasoning: Decodable { let effort: String }
      struct ServiceTier: Decodable { let id: String }
      let slug: String
      let displayName: String?
      let visibility: String?
      let supportedReasoningLevels: [Reasoning]?
      let serviceTiers: [ServiceTier]?
      let additionalSpeedTiers: [String]?

      enum CodingKeys: String, CodingKey {
        case slug, visibility
        case displayName = "display_name"
        case supportedReasoningLevels = "supported_reasoning_levels"
        case serviceTiers = "service_tiers"
        case additionalSpeedTiers = "additional_speed_tiers"
      }
    }
    struct Catalog: Decodable {
      let models: [Model]
    }
    let decoder = JSONDecoder()
    let decoded =
      (try? decoder.decode(Catalog.self, from: result.standardOutput))?.models
      ?? (try? decoder.decode([Model].self, from: result.standardOutput))
    guard let decoded else {
      return nil
    }
    return decoded.filter {
      let visibility = $0.visibility?.lowercased()
      return visibility != "hide" && visibility != "hidden"
    }.prefix(256).map {
      var serviceTiers = $0.serviceTiers?.map(\.id) ?? []
      if serviceTiers.isEmpty, $0.additionalSpeedTiers?.contains("fast") == true {
        serviceTiers = ["priority"]
      }
      return AIModelOption(
        id: $0.slug,
        label: $0.displayName ?? $0.slug,
        reasoningOptions: $0.supportedReasoningLevels?.map(\.effort) ?? [],
        serviceTierOptions: serviceTiers
      )
    }
  case .cursorModels:
    return parseCursorModels(result.standardOutput)
  case .codebuddyHelpModels:
    return parseCodebuddyModels(result.standardOutput)
  case .opencodeModels:
    return parseOpenCodeModels(result.standardOutput)
  case .dshModels:
    return parseDSHModels(result.standardOutput)
  case .grokModels:
    return parseGrokModels(result.standardOutput)
  case .lines:
    return parseModelLines(result.standardOutput)
  default:
    return nil
  }
}

private func parseCursorModels(_ data: Data) -> [AIModelOption]? {
  guard let text = String(data: data, encoding: .utf8) else { return nil }
  var seen = Set<String>()
  var models: [AIModelOption] = []
  let expression = try? NSRegularExpression(
    pattern: #"^([A-Za-z0-9][A-Za-z0-9._/:@-]*)(?:\s+-\s+(.+))?$"#
  )
  for rawLine in text.split(whereSeparator: \Character.isNewline) {
    let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !line.isEmpty, !line.hasPrefix("#"),
      !["available models", "models"].contains(line.lowercased()),
      !line.lowercased().contains("no models available"),
      let expression
    else { continue }
    let range = NSRange(line.startIndex..<line.endIndex, in: line)
    guard let match = expression.firstMatch(in: line, range: range),
      let idRange = Range(match.range(at: 1), in: line)
    else { continue }
    let id = String(line[idRange])
    guard seen.insert(id).inserted else { continue }
    let label =
      Range(match.range(at: 2), in: line).map {
        String(line[$0]).trimmingCharacters(in: .whitespacesAndNewlines)
      } ?? id
    models.append(.init(id: id, label: label))
  }
  return models.isEmpty ? nil : models
}

private func parseCodebuddyModels(_ data: Data) -> [AIModelOption]? {
  guard let text = String(data: data, encoding: .utf8),
    let expression = try? NSRegularExpression(
      pattern: #"--model <model>[\s\S]*?Currently supported:\s*\(([^)]*)\)"#,
      options: [.caseInsensitive]
    ),
    let match = expression.firstMatch(
      in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)
    ),
    let modelsRange = Range(match.range(at: 1), in: text)
  else { return nil }
  var seen = Set<String>()
  let models = text[modelsRange].split(separator: ",").compactMap { value -> AIModelOption? in
    let id = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !id.isEmpty, id != "default", seen.insert(id).inserted else { return nil }
    return AIModelOption(id: id)
  }
  return models.isEmpty ? nil : models
}

private func parseOpenCodeModels(_ data: Data) -> [AIModelOption]? {
  guard let text = String(data: data, encoding: .utf8) else { return nil }
  let lines = text.components(separatedBy: .newlines)
  let modelPattern = try? NSRegularExpression(
    pattern: #"^[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9][A-Za-z0-9._/:@-]*$"#
  )
  var seen = Set<String>()
  var models: [AIModelOption] = []
  var index = 0
  while index < lines.count {
    let id = lines[index].trimmingCharacters(in: .whitespacesAndNewlines)
    let range = NSRange(id.startIndex..<id.endIndex, in: id)
    guard let modelPattern, modelPattern.firstMatch(in: id, range: range) != nil,
      seen.insert(id).inserted
    else {
      index += 1
      continue
    }
    var variants: [String] = []
    if index + 1 < lines.count,
      lines[index + 1].trimmingCharacters(in: .whitespaces).hasPrefix("{")
    {
      var json = ""
      var end = index + 1
      while end < lines.count {
        json += lines[end] + "\n"
        if let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
          let values = object["variants"] as? [String: Any]
        {
          variants = values.keys.sorted()
          index = end
          break
        }
        end += 1
      }
    }
    models.append(.init(id: id, reasoningOptions: variants))
    index += 1
  }
  return models.isEmpty ? nil : models
}

private func parseDSHModels(_ data: Data) -> [AIModelOption]? {
  guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
    (object["v"] as? NSNumber)?.intValue == 1,
    object["type"] as? String == "models",
    object["runtime"] as? String == "open-design",
    let entries = object["models"] as? [[String: Any]]
  else { return nil }
  var seen = Set<String>()
  var models: [AIModelOption] = []
  for entry in entries.prefix(256) {
    guard let provider = entry["provider"] as? String, !provider.isEmpty,
      let model = entry["id"] as? String, !model.isEmpty,
      let providerName = entry["provider_name"] as? String, !providerName.isEmpty,
      let name = entry["name"] as? String, !name.isEmpty
    else { return nil }
    let id = "\(provider)/\(model)"
    guard seen.insert(id).inserted else { continue }
    let reasoning = (entry["reasoning_options"] as? [[String: Any]] ?? []).compactMap {
      $0["id"] as? String
    }
    models.append(
      .init(id: id, label: "\(name) · \(providerName)", reasoningOptions: reasoning)
    )
  }
  return models.isEmpty ? nil : models
}

private func parseGrokModels(_ data: Data) -> [AIModelOption]? {
  guard let text = String(data: data, encoding: .utf8),
    let expression = try? NSRegularExpression(
      pattern: #"^\*?\s*-?\s*(grok-[a-z0-9][a-z0-9._-]*)(?:\s+\(default\))?\s*$"#,
      options: [.caseInsensitive]
    )
  else { return nil }
  var seen = Set<String>()
  var models: [AIModelOption] = []
  for rawLine in text.split(whereSeparator: \Character.isNewline) {
    let line = String(rawLine)
    let range = NSRange(line.startIndex..<line.endIndex, in: line)
    guard let match = expression.firstMatch(in: line, range: range),
      let idRange = Range(match.range(at: 1), in: line)
    else { continue }
    let id = String(line[idRange])
    guard seen.insert(id).inserted else { continue }
    models.append(.init(id: id))
  }
  return models.isEmpty ? nil : models
}

private func parseModelLines(_ data: Data) -> [AIModelOption]? {
  guard let text = String(data: data, encoding: .utf8) else { return nil }
  var seen = Set<String>()
  var models: [AIModelOption] = []
  for rawLine in text.split(whereSeparator: \Character.isNewline) {
    let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !line.isEmpty, !line.lowercased().contains("no models available") else { continue }
    let candidate: String
    if line.hasPrefix("{") || line.hasPrefix("[") {
      continue
    } else if let separator = line.firstIndex(where: { $0.isWhitespace || $0 == "\t" }) {
      candidate = String(line[..<separator])
    } else {
      candidate = line
    }
    let cleaned = candidate.trimmingCharacters(in: CharacterSet(charactersIn: "-*•:,"))
    guard cleaned.count <= 256,
      cleaned.range(of: #"^[A-Za-z0-9][A-Za-z0-9._:/+@-]*$"#, options: .regularExpression) != nil,
      seen.insert(cleaned).inserted
    else { continue }
    models.append(.init(id: cleaned))
    if models.count == 256 { break }
  }
  return models.isEmpty ? nil : models
}
