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

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

public enum AITransportKind: String, Codable, CaseIterable, Sendable {
  case openAIResponses = "openai-responses"
  case openAICompatible = "openai-compatible"
  case azureOpenAI = "azure-openai"
  case anthropic
  case gemini
  case localCLI = "local-cli"
  /// Decode-only compatibility marker for profiles written before direct CLI execution.
  /// There is intentionally no execution path for this transport.
  case roleSeparatedBridge = "role-separated-bridge"
}

public struct AIProfile: Codable, Equatable, Sendable {
  public let id: String
  public let name: String
  public let adapterID: String
  public let transport: AITransportKind
  public let model: String
  public let endpoint: String?
  public let credentialEnvironmentVariable: String?
  public let temperature: Double?
  public let maximumOutputTokens: Int?
  public let reasoningEffort: String?
  public let serviceTier: String?
  public let workingDirectory: String?

  private enum CodingKeys: String, CodingKey {
    case id, name, adapterID, transport, model, endpoint
    case credentialEnvironmentVariable, temperature, maximumOutputTokens, reasoningEffort
    case serviceTier, workingDirectory
  }

  public init(
    id: String = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
    name: String,
    adapterID: String,
    transport: AITransportKind,
    model: String,
    endpoint: String? = nil,
    credentialEnvironmentVariable: String? = nil,
    temperature: Double? = nil,
    maximumOutputTokens: Int? = nil,
    reasoningEffort: String? = nil,
    serviceTier: String? = nil,
    workingDirectory: String? = nil
  ) throws {
    guard !id.isEmpty, id.count <= 128, !id.contains(where: { $0.isWhitespace }) else {
      throw MikroKhorosError.profile("profile id must be one token of at most 128 characters")
    }
    guard !name.isEmpty, name.count <= 128, !name.contains(where: { $0.isNewline }) else {
      throw MikroKhorosError.profile("profile name must be one line of at most 128 characters")
    }
    guard !adapterID.isEmpty, adapterID.count <= 128,
      !adapterID.contains(where: { $0.isWhitespace })
    else {
      throw MikroKhorosError.profile("adapter id must be one token of at most 128 characters")
    }
    guard !model.isEmpty, model.count <= 256, !model.contains(where: { $0.isNewline }) else {
      throw MikroKhorosError.profile("model must be one line of at most 256 characters")
    }
    if transport == .localCLI, endpoint != nil {
      throw MikroKhorosError.profile("local CLI profiles do not accept a provider endpoint")
    }
    let resolvedEndpoint = endpoint ?? AIAdapterCatalog.definition(id: adapterID)?.defaultEndpoint
    if let resolvedEndpoint {
      _ = try Self.validatedEndpointURL(
        resolvedEndpoint,
        sendsCredential: credentialEnvironmentVariable != nil
      )
    }
    if let credentialEnvironmentVariable {
      guard !credentialEnvironmentVariable.isEmpty,
        credentialEnvironmentVariable.count <= 128,
        credentialEnvironmentVariable.first.map({ $0.isLetter || $0 == "_" }) == true,
        credentialEnvironmentVariable.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" })
      else {
        throw MikroKhorosError.profile(
          "credential environment variable must contain only letters, numbers, or underscore"
        )
      }
    }
    if let temperature, !(0...2).contains(temperature) {
      throw MikroKhorosError.profile("temperature must be between 0 and 2")
    }
    if let maximumOutputTokens, !(1...1_000_000).contains(maximumOutputTokens) {
      throw MikroKhorosError.profile("maximum output tokens must be between 1 and 1000000")
    }
    if let reasoningEffort,
      !["default", "off", "none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra"]
        .contains(reasoningEffort)
    {
      throw MikroKhorosError.profile("reasoning effort is not a supported value")
    }
    if let serviceTier {
      guard !serviceTier.isEmpty, serviceTier.count <= 128,
        !serviceTier.contains(where: { $0.isNewline })
      else {
        throw MikroKhorosError.profile("service tier must be one line of at most 128 characters")
      }
    }
    if let workingDirectory {
      guard !workingDirectory.isEmpty, workingDirectory.count <= 4_096,
        !workingDirectory.contains(where: { $0.isNewline }),
        Self.isAbsoluteFilePath(workingDirectory)
      else {
        throw MikroKhorosError.profile(
          "working directory must be an absolute path of at most 4096 characters"
        )
      }
    }
    self.id = id
    self.name = name
    self.adapterID = adapterID
    self.transport = transport
    self.model = model
    self.endpoint = endpoint
    self.credentialEnvironmentVariable = credentialEnvironmentVariable
    self.temperature = temperature
    self.maximumOutputTokens = maximumOutputTokens
    self.reasoningEffort = reasoningEffort
    self.serviceTier = serviceTier
    self.workingDirectory = workingDirectory
  }

  private static func isAbsoluteFilePath(_ value: String) -> Bool {
    #if os(Windows)
      let normalized = value.replacingOccurrences(of: "/", with: "\\")
      if normalized.hasPrefix("\\\\") { return true }
      guard normalized.count >= 3 else { return false }
      let characters = Array(normalized)
      return characters[0].isLetter && characters[1] == ":" && characters[2] == "\\"
    #else
      return value.hasPrefix("/")
    #endif
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    do {
      try self.init(
        id: container.decode(String.self, forKey: .id),
        name: container.decode(String.self, forKey: .name),
        adapterID: container.decode(String.self, forKey: .adapterID),
        transport: container.decode(AITransportKind.self, forKey: .transport),
        model: container.decode(String.self, forKey: .model),
        endpoint: container.decodeIfPresent(String.self, forKey: .endpoint),
        credentialEnvironmentVariable: container.decodeIfPresent(
          String.self, forKey: .credentialEnvironmentVariable
        ),
        temperature: container.decodeIfPresent(Double.self, forKey: .temperature),
        maximumOutputTokens: container.decodeIfPresent(Int.self, forKey: .maximumOutputTokens),
        reasoningEffort: container.decodeIfPresent(String.self, forKey: .reasoningEffort),
        serviceTier: container.decodeIfPresent(String.self, forKey: .serviceTier),
        workingDirectory: container.decodeIfPresent(String.self, forKey: .workingDirectory)
      )
    } catch {
      throw DecodingError.dataCorrupted(
        .init(codingPath: decoder.codingPath, debugDescription: "invalid AI profile")
      )
    }
  }

  fileprivate static func validatedEndpointURL(
    _ endpoint: String,
    sendsCredential: Bool
  ) throws -> URL {
    guard endpoint.count <= 2_048, let url = URL(string: endpoint),
      let scheme = url.scheme?.lowercased(),
      ["http", "https"].contains(scheme),
      let host = url.host, !host.isEmpty,
      url.user == nil, url.password == nil, url.fragment == nil
    else {
      throw MikroKhorosError.profile(
        "endpoint must be an HTTP(S) URL without user info or fragment")
    }
    if scheme == "http", !isLoopbackHost(host) {
      throw MikroKhorosError.profile("unencrypted provider endpoints are limited to loopback")
    }
    if scheme == "http", sendsCredential {
      throw MikroKhorosError.profile("credentials cannot be sent to an unencrypted endpoint")
    }
    return url
  }

  private static func isLoopbackHost(_ host: String) -> Bool {
    ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host.lowercased())
  }

  func validateAdapterOptions(in registry: AIAdapterRegistry = .loadDefault()) throws {
    guard let definition = registry.definition(id: adapterID) else {
      throw MikroKhorosError.profile("AI profile references an unknown adapter")
    }
    if transport == .roleSeparatedBridge, definition.category == .localCLI { return }
    guard definition.transport == transport else {
      throw MikroKhorosError.profile("AI profile transport does not match its adapter")
    }
    if definition.category == .localCLI {
      guard endpoint == nil, credentialEnvironmentVariable == nil,
        temperature == nil, maximumOutputTokens == nil
      else {
        throw MikroKhorosError.profile(
          "local CLI profiles use their own login and do not accept HTTP provider options"
        )
      }
      if let local = registry.localDefinition(id: adapterID) {
        if let reasoningEffort, !local.reasoningOptions.contains(reasoningEffort) {
          throw MikroKhorosError.profile("reasoning effort is not supported by this adapter")
        }
        if let serviceTier, !local.serviceTierOptions.contains(serviceTier) {
          throw MikroKhorosError.profile("service tier is not supported by this adapter")
        }
      }
      return
    }
    guard workingDirectory == nil else {
      throw MikroKhorosError.profile("working directory is supported only by local CLI adapters")
    }
    guard temperature == nil || definition.supportsTemperature else {
      throw MikroKhorosError.profile("temperature is not supported by this adapter")
    }
    guard maximumOutputTokens == nil || definition.supportsMaximumOutputTokens else {
      throw MikroKhorosError.profile("maximum output tokens are not supported by this adapter")
    }
    guard reasoningEffort == nil || definition.supportsReasoning else {
      throw MikroKhorosError.profile("reasoning effort is not supported by this adapter")
    }
    guard serviceTier == nil || definition.supportsServiceTier else {
      throw MikroKhorosError.profile("service tier is not supported by this adapter")
    }
    guard endpoint != nil || definition.defaultEndpoint != nil else {
      throw MikroKhorosError.profile("this AI profile requires an endpoint")
    }
  }
}

public enum AIAdapterCategory: String, Codable, Sendable {
  case provider
  case localServer = "local-server"
  case localCLI = "local-cli"
}

public struct AIModelOption: Codable, Equatable, Sendable {
  public let id: String
  public let label: String
  public let reasoningOptions: [String]
  public let serviceTierOptions: [String]

  public init(
    id: String,
    label: String? = nil,
    reasoningOptions: [String] = [],
    serviceTierOptions: [String] = []
  ) {
    self.id = id
    self.label = label ?? id
    self.reasoningOptions = reasoningOptions
    self.serviceTierOptions = serviceTierOptions
  }
}

public struct AIAdapterDefinition: Codable, Equatable, Sendable {
  public let id: String
  public let name: String
  public let category: AIAdapterCategory
  public let transport: AITransportKind
  public let binaries: [String]
  public let defaultEndpoint: String?
  public let defaultCredentialEnvironmentVariable: String?
  public let supportsTemperature: Bool
  public let supportsMaximumOutputTokens: Bool
  public let supportsReasoning: Bool
  public let supportsServiceTier: Bool

  public init(
    id: String,
    name: String,
    category: AIAdapterCategory,
    transport: AITransportKind,
    binaries: [String] = [],
    defaultEndpoint: String? = nil,
    defaultCredentialEnvironmentVariable: String? = nil,
    supportsTemperature: Bool = false,
    supportsMaximumOutputTokens: Bool = false,
    supportsReasoning: Bool = false,
    supportsServiceTier: Bool = false
  ) {
    self.id = id
    self.name = name
    self.category = category
    self.transport = transport
    self.binaries = binaries
    self.defaultEndpoint = defaultEndpoint
    self.defaultCredentialEnvironmentVariable = defaultCredentialEnvironmentVariable
    self.supportsTemperature = supportsTemperature
    self.supportsMaximumOutputTokens = supportsMaximumOutputTokens
    self.supportsReasoning = supportsReasoning
    self.supportsServiceTier = supportsServiceTier
  }
}

public enum AIAdapterStatus: String, Codable, Equatable, Sendable {
  case notInstalled = "not-installed"
  case installed
  case ready
  case authRequired = "auth-required"
  case incompatible
  case probeFailed = "probe-failed"
}

public enum AIAuthStatus: String, Codable, Equatable, Sendable {
  case notApplicable = "not-applicable"
  case unknown
  case authenticated
  case required
  case failed
}

public enum AIModelSource: String, Codable, Equatable, Sendable {
  case none
  case fallback
  case dynamic
}

public struct AIAdapterAvailability: Equatable, Sendable {
  public let definition: AIAdapterDefinition
  public let status: AIAdapterStatus
  public let resolvedExecutable: String?
  public let version: String?
  public let authStatus: AIAuthStatus
  public let modelSource: AIModelSource
  public let models: [AIModelOption]
  public let diagnostics: [String]

  public init(
    definition: AIAdapterDefinition,
    status: AIAdapterStatus,
    resolvedExecutable: String? = nil,
    version: String? = nil,
    authStatus: AIAuthStatus = .notApplicable,
    modelSource: AIModelSource = .none,
    models: [AIModelOption] = [],
    diagnostics: [String] = []
  ) {
    self.definition = definition
    self.status = status
    self.resolvedExecutable = resolvedExecutable
    self.version = version
    self.authStatus = authStatus
    self.modelSource = modelSource
    self.models = models
    self.diagnostics = diagnostics
  }

  /// Compatibility spelling retained for callers that only need the safe basename/path result.
  public var detectedExecutable: String? { resolvedExecutable }

  public var isDetected: Bool {
    definition.category != .localCLI || resolvedExecutable != nil
  }
}

public enum AIAdapterCatalog {
  public static let definitions: [AIAdapterDefinition] = {
    let providers: [AIAdapterDefinition] = [
      .init(
        id: "openai", name: "OpenAI", category: .provider,
        transport: .openAIResponses,
        defaultEndpoint: "https://api.openai.com/v1/responses",
        defaultCredentialEnvironmentVariable: "OPENAI_API_KEY",
        supportsTemperature: true,
        supportsMaximumOutputTokens: true,
        supportsReasoning: true
      ),
      .init(
        id: "anthropic", name: "Anthropic", category: .provider,
        transport: .anthropic,
        defaultEndpoint: "https://api.anthropic.com/v1/messages",
        defaultCredentialEnvironmentVariable: "ANTHROPIC_API_KEY",
        supportsTemperature: true,
        supportsMaximumOutputTokens: true
      ),
      .init(
        id: "azure-openai", name: "Azure OpenAI", category: .provider,
        transport: .azureOpenAI,
        defaultCredentialEnvironmentVariable: "AZURE_OPENAI_API_KEY",
        supportsTemperature: true,
        supportsMaximumOutputTokens: true
      ),
      .init(
        id: "google-gemini", name: "Google Gemini", category: .provider,
        transport: .gemini,
        defaultCredentialEnvironmentVariable: "GEMINI_API_KEY",
        supportsTemperature: true,
        supportsMaximumOutputTokens: true
      ),
      .init(
        id: "openai-compatible", name: "OpenAI-compatible endpoint",
        category: .provider, transport: .openAICompatible,
        supportsTemperature: true, supportsMaximumOutputTokens: true
      ),
      .init(
        id: "ollama", name: "Ollama", category: .localServer,
        transport: .openAICompatible,
        defaultEndpoint: "http://127.0.0.1:11434/v1/chat/completions",
        supportsTemperature: true,
        supportsMaximumOutputTokens: true
      ),
      .init(
        id: "lm-studio", name: "LM Studio", category: .localServer,
        transport: .openAICompatible,
        defaultEndpoint: "http://127.0.0.1:1234/v1/chat/completions",
        supportsTemperature: true,
        supportsMaximumOutputTokens: true
      ),
      .init(
        id: "vllm", name: "vLLM", category: .localServer, transport: .openAICompatible,
        supportsTemperature: true, supportsMaximumOutputTokens: true
      ),
      .init(
        id: "atlas-cloud", name: "Atlas Cloud", category: .provider,
        transport: .openAICompatible,
        supportsTemperature: true,
        supportsMaximumOutputTokens: true
      ),
    ]

    precondition(Set(providers.map(\.id)).count == providers.count, "duplicate HTTP adapter id")
    return providers
  }()

  public static func definition(id: String) -> AIAdapterDefinition? {
    definitions.first { $0.id == id }
  }

}

public enum AIMessageRole: String, Codable, Sendable {
  case user
  case assistant
}

public struct AIConversationMessage: Codable, Equatable, Sendable {
  public let role: AIMessageRole
  public let content: String

  public init(role: AIMessageRole, content: String) {
    self.role = role
    self.content = content
  }
}

public enum AIProviderSessionKind: String, Codable, Equatable, Sendable {
  case generatedCLI = "generated-cli"
  case capturedCLI = "captured-cli"
  case acpLoad = "acp-load"
  case profileStdio = "profile-stdio"
}

public struct AIProviderContinuation: Codable, Equatable, Sendable {
  public let profileID: String
  public let adapterID: String
  public let sessionKind: AIProviderSessionKind
  public let sessionID: String

  private enum CodingKeys: String, CodingKey {
    case profileID, adapterID, sessionKind, sessionID
  }

  public init(
    profileID: String,
    adapterID: String,
    sessionKind: AIProviderSessionKind,
    sessionID: String
  ) throws {
    guard !profileID.isEmpty, profileID.count <= 128,
      !profileID.contains(where: { $0.isWhitespace }),
      !adapterID.isEmpty, adapterID.count <= 128,
      !adapterID.contains(where: { $0.isWhitespace })
    else {
      throw MikroKhorosError.profile("provider continuation identity is invalid")
    }
    guard !sessionID.isEmpty, sessionID.count <= 512,
      !sessionID.contains(where: { $0.isNewline })
    else {
      throw MikroKhorosError.profile(
        "provider continuation session id must be one line of at most 512 characters"
      )
    }
    self.profileID = profileID
    self.adapterID = adapterID
    self.sessionKind = sessionKind
    self.sessionID = sessionID
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    do {
      try self.init(
        profileID: container.decode(String.self, forKey: .profileID),
        adapterID: container.decode(String.self, forKey: .adapterID),
        sessionKind: container.decode(AIProviderSessionKind.self, forKey: .sessionKind),
        sessionID: container.decode(String.self, forKey: .sessionID)
      )
    } catch {
      throw DecodingError.dataCorrupted(
        .init(codingPath: decoder.codingPath, debugDescription: "invalid provider continuation")
      )
    }
  }
}

public struct AICompletionInvocation: Equatable, Sendable {
  public let profile: AIProfile
  public let request: AgentModelRequest
  public let history: [AIConversationMessage]
  public let continuation: AIProviderContinuation?
  public let workingDirectory: String

  public init(
    profile: AIProfile,
    request: AgentModelRequest,
    history: [AIConversationMessage],
    continuation: AIProviderContinuation?,
    workingDirectory: String
  ) {
    self.profile = profile
    self.request = request
    self.history = history
    self.continuation = continuation
    self.workingDirectory = workingDirectory
  }
}

public struct AICompletionResult: Equatable, Sendable {
  public let assistantText: String
  public let continuation: AIProviderContinuation?

  public init(assistantText: String, continuation: AIProviderContinuation? = nil) {
    self.assistantText = assistantText
    self.continuation = continuation
  }
}

public protocol AICompleting: Sendable {
  func complete(_ invocation: AICompletionInvocation) async throws -> AICompletionResult
}

public struct AICompletionClient: AICompleting, Sendable {
  public let limits: RuntimeLimits
  private let registry: AIAdapterRegistry
  private let processRunner: any ProviderProcessRunning

  public init(
    limits: RuntimeLimits = .defaults,
    registry: AIAdapterRegistry = .loadDefault(),
    processRunner: any ProviderProcessRunning = ProviderProcessRunner()
  ) {
    self.limits = limits
    self.registry = registry
    self.processRunner = processRunner
  }

  public func complete(_ invocation: AICompletionInvocation) async throws -> AICompletionResult {
    let profile = invocation.profile
    let request = invocation.request
    let history = invocation.history
    try PromptSafety.validateModelContext(request: request, history: history, limits: limits)
    let output: String
    switch profile.transport {
    case .openAIResponses:
      output = try await completeOpenAIResponses(
        profile: profile, request: request, history: history
      )
    case .openAICompatible, .azureOpenAI:
      output = try await completeOpenAI(profile: profile, request: request, history: history)
    case .anthropic:
      output = try await completeAnthropic(profile: profile, request: request, history: history)
    case .gemini:
      output = try await completeGemini(profile: profile, request: request, history: history)
    case .localCLI:
      return try await LocalCLIProviderEngine(
        registry: registry,
        processRunner: processRunner,
        limits: limits
      ).complete(invocation)
    case .roleSeparatedBridge:
      throw MikroKhorosError.runtime(
        "ai.profile_bridge_removed",
        "this legacy coding-agent bridge profile cannot run",
        suggestions: [
          "clear the profile and configure the direct local CLI adapter again"
        ]
      )
    }
    return AICompletionResult(assistantText: output)
  }

  public func complete(
    profile: AIProfile,
    request: AgentModelRequest,
    history: [AIConversationMessage] = []
  ) async throws -> String {
    let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
      .resolvingSymlinksInPath().standardizedFileURL.path
    return try await complete(
      AICompletionInvocation(
        profile: profile,
        request: request,
        history: history,
        continuation: nil,
        workingDirectory: directory
      )
    ).assistantText
  }

  private func completeOpenAIResponses(
    profile: AIProfile,
    request: AgentModelRequest,
    history: [AIConversationMessage]
  ) async throws -> String {
    let input =
      history.map {
        ResponsesInputMessage(role: $0.role.rawValue, content: $0.content)
      } + [ResponsesInputMessage(role: "user", content: request.input)]
    let body = ResponsesRequest(
      model: profile.model,
      instructions: request.system,
      input: input,
      reasoning: profile.reasoningEffort.map(ResponsesReasoning.init(effort:)),
      temperature: profile.temperature,
      maxOutputTokens: profile.maximumOutputTokens
    )
    var headers: [String: String] = [:]
    if let key = try credential(for: profile) {
      headers["Authorization"] = "Bearer \(key)"
    }
    let response: ResponsesResponse = try await perform(
      url: endpoint(for: profile),
      headers: headers,
      body: body,
      response: ResponsesResponse.self
    )
    let output = response.output
      .flatMap { $0.content ?? [] }
      .filter { $0.type == "output_text" }
      .compactMap(\.text)
      .joined(separator: "\n")
    guard !output.isEmpty else {
      throw MikroKhorosError.profile("AI provider returned no action text")
    }
    return output
  }

  private func credential(for profile: AIProfile) throws -> String? {
    guard let variable = profile.credentialEnvironmentVariable else { return nil }
    guard let value = ProcessInfo.processInfo.environment[variable], !value.isEmpty else {
      throw MikroKhorosError.profile(
        "credential environment variable is not set for this profile"
      )
    }
    return value
  }

  private func endpoint(for profile: AIProfile) throws -> URL {
    let fallback = AIAdapterCatalog.definition(id: profile.adapterID)?.defaultEndpoint
    guard let raw = profile.endpoint ?? fallback else {
      throw MikroKhorosError.profile("this AI profile requires an endpoint")
    }
    return try AIProfile.validatedEndpointURL(
      raw,
      sendsCredential: profile.credentialEnvironmentVariable != nil
    )
  }

  private func perform<Response: Decodable>(
    url: URL,
    headers: [String: String],
    body: some Encodable,
    response: Response.Type
  ) async throws -> Response {
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.timeoutInterval = 120
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
    request.httpBody = try JSONEncoder().encode(body)
    let (data, rawResponse) = try await URLSession.shared.data(for: request)
    guard data.count <= limits.maximumProviderResponseBytes else {
      throw MikroKhorosError.profile("AI provider response exceeded the byte limit")
    }
    guard let http = rawResponse as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
      let status = (rawResponse as? HTTPURLResponse)?.statusCode ?? 0
      throw MikroKhorosError.profile("AI provider returned HTTP \(status)")
    }
    do {
      return try JSONDecoder().decode(Response.self, from: data)
    } catch {
      throw MikroKhorosError.profile("AI provider returned an invalid response")
    }
  }

  private func completeOpenAI(
    profile: AIProfile,
    request: AgentModelRequest,
    history: [AIConversationMessage]
  ) async throws -> String {
    let messages =
      [OpenAIMessage(role: "system", content: request.system)]
      + history.map { OpenAIMessage(role: $0.role.rawValue, content: $0.content) }
      + [OpenAIMessage(role: "user", content: request.input)]
    let body = OpenAIRequest(
      model: profile.model,
      messages: messages,
      temperature: profile.temperature,
      maxTokens: profile.maximumOutputTokens
    )
    var headers: [String: String] = [:]
    if let key = try credential(for: profile) {
      if profile.transport == .azureOpenAI {
        headers["api-key"] = key
      } else {
        headers["Authorization"] = "Bearer \(key)"
      }
    }
    let response: OpenAIResponse = try await perform(
      url: endpoint(for: profile), headers: headers, body: body, response: OpenAIResponse.self
    )
    guard let output = response.choices.first?.message.content, !output.isEmpty else {
      throw MikroKhorosError.profile("AI provider returned no action text")
    }
    return output
  }

  private func completeAnthropic(
    profile: AIProfile,
    request: AgentModelRequest,
    history: [AIConversationMessage]
  ) async throws -> String {
    let messages =
      history.map { AnthropicMessage(role: $0.role.rawValue, content: $0.content) }
      + [AnthropicMessage(role: "user", content: request.input)]
    let body = AnthropicRequest(
      model: profile.model,
      system: request.system,
      messages: messages,
      maxTokens: profile.maximumOutputTokens ?? 4_096,
      temperature: profile.temperature
    )
    let response: AnthropicResponse = try await perform(
      url: endpoint(for: profile),
      headers: [
        "x-api-key": try credential(for: profile) ?? "",
        "anthropic-version": "2023-06-01",
      ],
      body: body,
      response: AnthropicResponse.self
    )
    let output = response.content.filter { $0.type == "text" }.map(\.text)
      .joined(separator: "\n")
    guard !output.isEmpty else {
      throw MikroKhorosError.profile("AI provider returned no action text")
    }
    return output
  }

  private func completeGemini(
    profile: AIProfile,
    request: AgentModelRequest,
    history: [AIConversationMessage]
  ) async throws -> String {
    let base = profile.endpoint ?? "https://generativelanguage.googleapis.com/v1beta/models"
    let encodedModel =
      profile.model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
      ?? profile.model
    guard let components = URLComponents(string: "\(base)/\(encodedModel):generateContent") else {
      throw MikroKhorosError.profile("Gemini endpoint is invalid")
    }
    guard let url = components.url else {
      throw MikroKhorosError.profile("Gemini endpoint is invalid")
    }
    let key = try credential(for: profile)
    _ = try AIProfile.validatedEndpointURL(
      url.absoluteString,
      sendsCredential: key != nil
    )
    let contents =
      history.map {
        GeminiContent(
          role: $0.role == .assistant ? "model" : "user",
          parts: [GeminiPart(text: $0.content)]
        )
      } + [GeminiContent(role: "user", parts: [GeminiPart(text: request.input)])]
    let body = GeminiRequest(
      systemInstruction: GeminiContent(role: nil, parts: [GeminiPart(text: request.system)]),
      contents: contents,
      generationConfig: GeminiGenerationConfig(
        temperature: profile.temperature,
        maxOutputTokens: profile.maximumOutputTokens
      )
    )
    let response: GeminiResponse = try await perform(
      url: url,
      headers: key.map { ["x-goog-api-key": $0] } ?? [:],
      body: body,
      response: GeminiResponse.self
    )
    let output =
      response.candidates.first?.content.parts.map(\.text)
      .joined(separator: "\n") ?? ""
    guard !output.isEmpty else {
      throw MikroKhorosError.profile("AI provider returned no action text")
    }
    return output
  }

}

private struct ResponsesInputMessage: Encodable {
  let role: String
  let content: String
}
private struct ResponsesReasoning: Encodable { let effort: String }
private struct ResponsesRequest: Encodable {
  let model: String
  let instructions: String
  let input: [ResponsesInputMessage]
  let reasoning: ResponsesReasoning?
  let temperature: Double?
  let maxOutputTokens: Int?
  let store = false

  enum CodingKeys: String, CodingKey {
    case model, instructions, input, reasoning, temperature, store
    case maxOutputTokens = "max_output_tokens"
  }
}
private struct ResponsesResponse: Decodable {
  struct Output: Decodable {
    struct Content: Decodable {
      let type: String
      let text: String?
    }
    let content: [Content]?
  }
  let output: [Output]
}

private struct OpenAIMessage: Codable {
  let role: String
  let content: String
}
private struct OpenAIRequest: Encodable {
  let model: String
  let messages: [OpenAIMessage]
  let temperature: Double?
  let maxTokens: Int?

  enum CodingKeys: String, CodingKey {
    case model, messages, temperature
    case maxTokens = "max_tokens"
  }
}
private struct OpenAIResponse: Decodable {
  struct Choice: Decodable { let message: OpenAIMessage }
  let choices: [Choice]
}

private struct AnthropicMessage: Codable {
  let role: String
  let content: String
}
private struct AnthropicRequest: Encodable {
  let model: String
  let system: String
  let messages: [AnthropicMessage]
  let maxTokens: Int
  let temperature: Double?

  enum CodingKeys: String, CodingKey {
    case model, system, messages, temperature
    case maxTokens = "max_tokens"
  }
}
private struct AnthropicResponse: Decodable {
  struct Block: Decodable {
    let type: String
    let text: String
  }
  let content: [Block]
}

private struct GeminiPart: Codable { let text: String }
private struct GeminiContent: Codable {
  let role: String?
  let parts: [GeminiPart]
}
private struct GeminiGenerationConfig: Codable {
  let temperature: Double?
  let maxOutputTokens: Int?
}
private struct GeminiRequest: Encodable {
  let systemInstruction: GeminiContent
  let contents: [GeminiContent]
  let generationConfig: GeminiGenerationConfig
}
private struct GeminiResponse: Decodable {
  struct Candidate: Decodable { let content: GeminiContent }
  let candidates: [Candidate]
}
