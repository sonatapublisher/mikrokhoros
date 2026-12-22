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

enum CustomAIAdapterLoader {
  private static let maximumFileBytes = 256 * 1_024
  private static let maximumAdapters = 64
  private static let maximumArguments = 64
  private static let maximumArgumentCharacters = 4_096
  private static let maximumModels = 256
  private static let maximumEnvironmentMappings = 64

  static func load(
    from url: URL,
    shipped: [LocalCLIAdapterDefinition],
    environment: [String: String],
    fileManager: FileManager
  ) -> AIAdapterRegistry {
    guard fileManager.fileExists(atPath: url.path) else {
      return AIAdapterRegistry(localDefinitions: shipped)
    }
    do {
      let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
      guard values.isRegularFile == true, let size = values.fileSize, size <= maximumFileBytes
      else {
        throw CustomAdapterError.invalid(
          "custom adapter file must be a regular file of at most 256 KiB")
      }
      let data = try Data(contentsOf: url, options: .mappedIfSafe)
      guard data.count <= maximumFileBytes else {
        throw CustomAdapterError.invalid("custom adapter file exceeds 256 KiB")
      }
      let root = try JSONSerialization.jsonObject(with: data)
      try validateUnknownFields(root)
      let document = try JSONDecoder().decode(CustomAdapterDocument.self, from: data)
      let custom = try buildDefinitions(document, shipped: shipped, environment: environment)
      return AIAdapterRegistry(localDefinitions: shipped + custom)
    } catch {
      return AIAdapterRegistry(
        localDefinitions: shipped,
        customConfigurationDiagnostic:
          "adapters.local.json was rejected atomically: \(safeReason(error))"
      )
    }
  }

  private static func buildDefinitions(
    _ document: CustomAdapterDocument,
    shipped: [LocalCLIAdapterDefinition],
    environment: [String: String]
  ) throws -> [LocalCLIAdapterDefinition] {
    guard document.schemaVersion == 1 else {
      throw CustomAdapterError.invalid("schemaVersion must be 1")
    }
    guard document.adapters.count <= maximumAdapters else {
      throw CustomAdapterError.invalid("at most 64 custom adapters are allowed")
    }
    let shippedByID = Dictionary(uniqueKeysWithValues: shipped.map { ($0.metadata.id, $0) })
    var seen = Set(shippedByID.keys)
    var result: [LocalCLIAdapterDefinition] = []

    for custom in document.adapters {
      try validateToken(custom.id, label: "custom adapter id", maximum: 128)
      guard seen.insert(custom.id).inserted else {
        throw CustomAdapterError.invalid(
          "custom adapter ids must be unique and cannot shadow shipped ids")
      }
      guard let base = shippedByID[custom.baseAdapter] else {
        throw CustomAdapterError.invalid("baseAdapter must name a shipped local adapter")
      }
      try validateText(custom.name, label: "custom adapter name", maximum: 128)
      try validateExecutable(custom.executable)
      try validateArguments(custom.fallbackExecutables, label: "fallbackExecutables")
      try validateArguments(custom.prefixArguments, label: "prefixArguments")
      try validateArguments(custom.versionArguments, label: "versionArguments")
      try validateArguments(custom.helpArguments, label: "helpArguments")
      guard custom.models.count <= maximumModels else {
        throw CustomAdapterError.invalid("a custom adapter can declare at most 256 models")
      }
      guard custom.environment.count <= maximumEnvironmentMappings else {
        throw CustomAdapterError.invalid(
          "a custom adapter can map at most 64 environment variables")
      }
      try validateEnvironment(custom.environment)

      let models = try custom.models.map { model -> AIModelOption in
        try validateText(model.id, label: "model id", maximum: 256)
        if let label = model.label { try validateText(label, label: "model label", maximum: 256) }
        try validateOptionList(model.reasoningOptions, label: "model reasoning options")
        try validateOptionList(model.serviceTierOptions, label: "model service tier options")
        return AIModelOption(
          id: model.id,
          label: model.label,
          reasoningOptions: model.reasoningOptions,
          serviceTierOptions: model.serviceTierOptions
        )
      }
      guard Set(models.map(\.id)).count == models.count else {
        throw CustomAdapterError.invalid("model ids must be unique within a custom adapter")
      }
      let defaultModel = custom.defaultModel ?? base.defaultModel
      if !models.isEmpty, !models.contains(where: { $0.id == defaultModel }) {
        throw CustomAdapterError.invalid("defaultModel must exist in the custom model list")
      }

      let wire = custom.wireFormat ?? base.wireFormat
      let parser = custom.eventParser ?? base.eventParser
      guard parserIsCompatible(parser, with: wire) else {
        throw CustomAdapterError.invalid("wireFormat and eventParser are incompatible")
      }
      if base.sessionStrategy != .stateless,
        wire != base.wireFormat || parser != base.eventParser
      {
        throw CustomAdapterError.invalid(
          "a session-capable base adapter cannot change wire format or event parser"
        )
      }

      let authProbe = try custom.authProbe.map(validateProbe)
      let modelProbe = try custom.modelProbe.map(validateProbe)
      let executable = custom.executable ?? base.executable
      let fallbackExecutables = custom.fallbackExecutables ?? base.fallbackExecutables
      let fallbackModels = models.isEmpty ? base.fallbackModels : models
      let metadata = AIAdapterDefinition(
        id: custom.id,
        name: custom.name,
        category: .localCLI,
        transport: .localCLI,
        binaries: [executable] + fallbackExecutables,
        supportsTemperature: base.metadata.supportsTemperature,
        supportsMaximumOutputTokens: base.metadata.supportsMaximumOutputTokens,
        supportsReasoning: base.metadata.supportsReasoning,
        supportsServiceTier: base.metadata.supportsServiceTier
      )
      result.append(
        LocalCLIAdapterDefinition(
          metadata: metadata,
          baseAdapterID: base.metadata.id,
          executable: executable,
          fallbackExecutables: fallbackExecutables,
          executableEnvironmentVariable: base.executableEnvironmentVariable,
          prefixArguments: custom.prefixArguments ?? [],
          versionProbe: AIProbeDefinition(
            arguments: custom.versionArguments ?? base.versionProbe.arguments,
            timeoutMilliseconds: base.versionProbe.timeoutMilliseconds,
            parser: .plainVersion
          ),
          helpProbe: (custom.helpArguments ?? base.helpProbe?.arguments).map {
            AIProbeDefinition(arguments: $0, parser: .plainVersion)
          },
          authProbe: authProbe ?? base.authProbe,
          modelProbe: modelProbe ?? base.modelProbe,
          fallbackModels: fallbackModels,
          defaultModel: defaultModel,
          reasoningOptions: base.reasoningOptions,
          serviceTierOptions: base.serviceTierOptions,
          promptDelivery: base.promptDelivery,
          wireFormat: wire,
          eventParser: parser,
          sessionStrategy: base.sessionStrategy,
          environmentReferences: custom.environment,
          inactivityTimeoutSeconds: base.inactivityTimeoutSeconds,
          maximumPromptArgumentBytes: base.maximumPromptArgumentBytes,
          autoApprovesPermissions: base.autoApprovesPermissions
        )
      )
    }
    return result
  }

  private static func validateProbe(_ probe: CustomProbe) throws -> AIProbeDefinition {
    try validateArguments(probe.arguments, label: "probe arguments")
    guard (1...60_000).contains(probe.timeoutMilliseconds) else {
      throw CustomAdapterError.invalid("probe timeout must be between 1 and 60000 milliseconds")
    }
    return AIProbeDefinition(
      arguments: probe.arguments,
      timeoutMilliseconds: probe.timeoutMilliseconds,
      parser: probe.parser
    )
  }

  private static func validateUnknownFields(_ root: Any) throws {
    guard let object = root as? [String: Any] else {
      throw CustomAdapterError.invalid("custom adapter document must be a JSON object")
    }
    try requireKeys(
      object, allowed: ["schemaVersion", "adapters"], required: ["schemaVersion", "adapters"])
    guard let adapters = object["adapters"] as? [Any] else {
      throw CustomAdapterError.invalid("adapters must be an array")
    }
    let adapterKeys: Set<String> = [
      "id", "baseAdapter", "name", "executable", "fallbackExecutables",
      "prefixArguments", "versionArguments", "helpArguments", "authProbe", "modelProbe",
      "models", "defaultModel", "environment", "wireFormat", "eventParser",
    ]
    let probeKeys: Set<String> = ["arguments", "timeoutMilliseconds", "parser"]
    let modelKeys: Set<String> = [
      "id", "label", "reasoningOptions", "serviceTierOptions",
    ]
    for value in adapters {
      guard let adapter = value as? [String: Any] else {
        throw CustomAdapterError.invalid("every adapters entry must be an object")
      }
      try requireKeys(
        adapter,
        allowed: adapterKeys,
        required: ["id", "baseAdapter", "name"]
      )
      for key in ["authProbe", "modelProbe"] {
        if let value = adapter[key] {
          guard let probe = value as? [String: Any] else {
            throw CustomAdapterError.invalid("\(key) must be an object")
          }
          try requireKeys(
            probe, allowed: probeKeys,
            required: ["arguments", "timeoutMilliseconds", "parser"]
          )
        }
      }
      if let models = adapter["models"] {
        guard let models = models as? [Any] else {
          throw CustomAdapterError.invalid("models must be an array")
        }
        for modelValue in models {
          guard let model = modelValue as? [String: Any] else {
            throw CustomAdapterError.invalid("every model entry must be an object")
          }
          try requireKeys(model, allowed: modelKeys, required: ["id"])
        }
      }
    }
  }

  private static func requireKeys(
    _ object: [String: Any],
    allowed: Set<String>,
    required: Set<String>
  ) throws {
    guard Set(object.keys).isSubset(of: allowed), required.isSubset(of: Set(object.keys)) else {
      throw CustomAdapterError.invalid("custom adapter JSON contains unknown or missing fields")
    }
  }

  private static func validateArguments(_ arguments: [String]?, label: String) throws {
    guard let arguments else { return }
    guard arguments.count <= maximumArguments,
      arguments.allSatisfy({
        $0.count <= maximumArgumentCharacters && !$0.contains("\0")
          && !$0.contains(where: \Character.isNewline)
      })
    else {
      throw CustomAdapterError.invalid("\(label) exceeds the argument limits")
    }
  }

  private static func validateEnvironment(_ mappings: [String: String]) throws {
    for (target, source) in mappings {
      guard validEnvironmentName(target), validEnvironmentName(source) else {
        throw CustomAdapterError.invalid("environment mappings must contain variable names only")
      }
    }
  }

  private static func validEnvironmentName(_ value: String) -> Bool {
    value.range(of: #"^[A-Za-z_][A-Za-z0-9_]{0,127}$"#, options: .regularExpression) != nil
  }

  private static func validateExecutable(_ value: String?) throws {
    guard let value else { return }
    try validateText(value, label: "custom executable", maximum: 4_096)
    guard !value.contains("\0") else {
      throw CustomAdapterError.invalid("custom executable is invalid")
    }
  }

  private static func validateToken(_ value: String, label: String, maximum: Int) throws {
    guard !value.isEmpty, value.count <= maximum,
      value.allSatisfy({ !$0.isWhitespace && !$0.isNewline })
    else {
      throw CustomAdapterError.invalid("\(label) must be one bounded token")
    }
  }

  private static func validateText(_ value: String, label: String, maximum: Int) throws {
    guard !value.isEmpty, value.count <= maximum, !value.contains(where: \Character.isNewline)
    else {
      throw CustomAdapterError.invalid("\(label) must be one bounded line")
    }
  }

  private static func validateOptionList(_ values: [String], label: String) throws {
    guard values.count <= 64 else {
      throw CustomAdapterError.invalid("\(label) contains too many values")
    }
    for value in values { try validateText(value, label: label, maximum: 128) }
  }

  private static func parserIsCompatible(
    _ parser: AIAdapterEventParser,
    with wire: AIAdapterWireFormat
  ) -> Bool {
    switch wire {
    case .claudeJSONL: parser == .claude
    case .jsonEventStream: [.codex, .opencode, .cursor].contains(parser)
    case .copilotJSONL: parser == .copilot
    case .qoderJSONL: parser == .qoder
    case .acpJSONRPC: parser == .acp
    case .piRPC: parser == .pi
    case .dshProfileJSONL: parser == .dsh
    case .plainText: parser == .plain
    }
  }

  private static func safeReason(_ error: Error) -> String {
    if case CustomAdapterError.invalid(let reason) = error {
      return String(reason.prefix(384)).replacingOccurrences(of: "\n", with: " ")
    }
    return "the document is malformed or violates schema v1"
  }
}

private enum CustomAdapterError: Error {
  case invalid(String)
}

private struct CustomAdapterDocument: Decodable {
  let schemaVersion: Int
  let adapters: [CustomAdapter]
}

private struct CustomAdapter: Decodable {
  let id: String
  let baseAdapter: String
  let name: String
  let executable: String?
  let fallbackExecutables: [String]?
  let prefixArguments: [String]?
  let versionArguments: [String]?
  let helpArguments: [String]?
  let authProbe: CustomProbe?
  let modelProbe: CustomProbe?
  let models: [CustomModel]
  let defaultModel: String?
  let environment: [String: String]
  let wireFormat: AIAdapterWireFormat?
  let eventParser: AIAdapterEventParser?

  private enum CodingKeys: String, CodingKey {
    case id, baseAdapter, name, executable, fallbackExecutables, prefixArguments
    case versionArguments, helpArguments, authProbe, modelProbe, models, defaultModel
    case environment, wireFormat, eventParser
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(String.self, forKey: .id)
    baseAdapter = try container.decode(String.self, forKey: .baseAdapter)
    name = try container.decode(String.self, forKey: .name)
    executable = try container.decodeIfPresent(String.self, forKey: .executable)
    fallbackExecutables = try container.decodeIfPresent([String].self, forKey: .fallbackExecutables)
    prefixArguments = try container.decodeIfPresent([String].self, forKey: .prefixArguments)
    versionArguments = try container.decodeIfPresent([String].self, forKey: .versionArguments)
    helpArguments = try container.decodeIfPresent([String].self, forKey: .helpArguments)
    authProbe = try container.decodeIfPresent(CustomProbe.self, forKey: .authProbe)
    modelProbe = try container.decodeIfPresent(CustomProbe.self, forKey: .modelProbe)
    models = try container.decodeIfPresent([CustomModel].self, forKey: .models) ?? []
    defaultModel = try container.decodeIfPresent(String.self, forKey: .defaultModel)
    environment = try container.decodeIfPresent([String: String].self, forKey: .environment) ?? [:]
    wireFormat = try container.decodeIfPresent(AIAdapterWireFormat.self, forKey: .wireFormat)
    eventParser = try container.decodeIfPresent(AIAdapterEventParser.self, forKey: .eventParser)
  }
}

private struct CustomProbe: Decodable {
  let arguments: [String]
  let timeoutMilliseconds: Int
  let parser: AIProbeParser
}

private struct CustomModel: Decodable {
  let id: String
  let label: String?
  let reasoningOptions: [String]
  let serviceTierOptions: [String]

  private enum CodingKeys: String, CodingKey {
    case id, label, reasoningOptions, serviceTierOptions
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(String.self, forKey: .id)
    label = try container.decodeIfPresent(String.self, forKey: .label)
    reasoningOptions = try container.decodeIfPresent([String].self, forKey: .reasoningOptions) ?? []
    serviceTierOptions =
      try container.decodeIfPresent([String].self, forKey: .serviceTierOptions) ?? []
  }
}
