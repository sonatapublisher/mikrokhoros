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

private struct ObjectPackageCodingKey: CodingKey {
  let stringValue: String
  let intValue: Int? = nil

  init?(stringValue: String) { self.stringValue = stringValue }
  init?(intValue: Int) { return nil }
}

private func rejectUnknownPackageKeys(
  from decoder: Decoder,
  allowed: Set<String>,
  context: String
) throws {
  let container = try decoder.container(keyedBy: ObjectPackageCodingKey.self)
  let unknown = container.allKeys.map(\.stringValue).filter { !allowed.contains($0) }.sorted()
  guard unknown.isEmpty else {
    throw DecodingError.dataCorrupted(
      .init(
        codingPath: decoder.codingPath,
        debugDescription: "\(context) has unknown field(s): \(unknown.joined(separator: ", "))"
      )
    )
  }
}

private func validatePackageIdentifier(_ value: String, label: String) throws {
  guard !value.isEmpty, value.count <= 128,
    value.allSatisfy({ $0.isLetter || $0.isNumber || "-._".contains($0) })
  else {
    throw MikroKhorosError.objectPackage(
      "\(label) must use 1...128 letters, numbers, dash, dot, or underscore"
    )
  }
}

private func validatePackageLine(_ value: String, label: String, limit: Int = 512) throws {
  guard !value.isEmpty, value.count <= limit, !value.contains(where: { $0.isNewline }) else {
    throw MikroKhorosError.objectPackage("\(label) must be one line of at most \(limit) characters")
  }
}

struct ObjectPackageSemanticVersion: Comparable {
  private enum Identifier: Equatable {
    case numeric(String)
    case text(String)
  }

  private let core: [String]
  private let prerelease: [Identifier]?

  init(_ value: String) throws {
    guard !value.isEmpty, value.count <= 128 else {
      throw MikroKhorosError.objectPackage("object package version is invalid")
    }
    let buildParts = value.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false)
    guard buildParts.count <= 2,
      buildParts.count == 1
        || Self.validIdentifiers(String(buildParts[1]), numericLeadingZero: true)
    else {
      throw MikroKhorosError.objectPackage("object package version is invalid")
    }
    let releaseParts = buildParts[0].split(
      separator: "-",
      maxSplits: 1,
      omittingEmptySubsequences: false
    )
    let numbers = releaseParts[0].split(separator: ".", omittingEmptySubsequences: false)
    guard numbers.count == 3 else {
      throw MikroKhorosError.objectPackage("object package version is invalid")
    }
    var parsedCore: [String] = []
    for number in numbers {
      let text = String(number)
      guard !text.isEmpty, text.allSatisfy({ $0.isASCII && $0.isNumber }),
        text == "0" || !text.hasPrefix("0")
      else {
        throw MikroKhorosError.objectPackage("object package version is invalid")
      }
      parsedCore.append(text)
    }
    core = parsedCore
    if releaseParts.count == 2 {
      let raw = String(releaseParts[1])
      guard Self.validIdentifiers(raw, numericLeadingZero: false) else {
        throw MikroKhorosError.objectPackage("object package version is invalid")
      }
      prerelease = raw.split(separator: ".").map { identifier in
        let value = String(identifier)
        if value.allSatisfy({ $0.isASCII && $0.isNumber }) {
          return .numeric(value)
        }
        return .text(value)
      }
    } else {
      prerelease = nil
    }
  }

  static func < (lhs: Self, rhs: Self) -> Bool {
    if lhs.core != rhs.core {
      for index in 0..<3 where lhs.core[index] != rhs.core[index] {
        return compareNumeric(lhs.core[index], rhs.core[index]) == .orderedAscending
      }
    }
    switch (lhs.prerelease, rhs.prerelease) {
    case (nil, nil): return false
    case (.some, nil): return true
    case (nil, .some): return false
    case (.some(let left), .some(let right)):
      for index in 0..<min(left.count, right.count) {
        if left[index] == right[index] { continue }
        switch (left[index], right[index]) {
        case (.numeric(let lhs), .numeric(let rhs)):
          return compareNumeric(lhs, rhs) == .orderedAscending
        case (.numeric, .text): return true
        case (.text, .numeric): return false
        case (.text(let lhs), .text(let rhs)): return lhs < rhs
        }
      }
      return left.count < right.count
    }
  }

  private static func compareNumeric(_ lhs: String, _ rhs: String) -> ComparisonResult {
    if lhs.count != rhs.count {
      return lhs.count < rhs.count ? .orderedAscending : .orderedDescending
    }
    if lhs == rhs { return .orderedSame }
    return lhs < rhs ? .orderedAscending : .orderedDescending
  }

  private static func validIdentifiers(_ value: String, numericLeadingZero: Bool) -> Bool {
    let identifiers = value.split(separator: ".", omittingEmptySubsequences: false)
    return !identifiers.isEmpty
      && identifiers.allSatisfy { identifier in
        let text = String(identifier)
        guard !text.isEmpty,
          text.allSatisfy({ character in
            character.isASCII && (character.isLetter || character.isNumber || character == "-")
          })
        else { return false }
        return numericLeadingZero || !text.allSatisfy(\.isNumber)
          || text == "0" || !text.hasPrefix("0")
      }
  }
}

public enum ObjectCapability: String, Codable, CaseIterable, Sendable {
  case privateChildren = "private-children"
  case broadcast
  case worldRead = "world-read"
  case worldWrite = "world-write"
  case worldSystem = "world-system"
  case network
  case userMachine = "user-machine"
}

public enum ObjectPackageRuntime: String, Codable, Sendable {
  case declarative
  case nativeSwift = "native-swift"
  case javascript
}

public enum ObjectFunctionAudience: String, Codable, CaseIterable, Sendable {
  case agent
  case object
  case both

  public var acceptsAgent: Bool { self == .agent || self == .both }
  public var acceptsObject: Bool { self == .object || self == .both }
}

public enum PackageInstallBehavior: String, Codable, Sendable {
  case createInventoryObject = "create_inventory_object"
  case registerOnly = "register_only"
}

public enum AdditionalInventoryObjects: String, Codable, Sendable {
  case allow
  case deny
}

public struct PackageInstallationPolicy: Codable, Equatable, Sendable {
  public let onInstall: PackageInstallBehavior
  public let additionalInventoryObjects: AdditionalInventoryObjects

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case onInstall = "on_install"
    case additionalInventoryObjects = "additional_inventory_objects"
  }

  public init(
    onInstall: PackageInstallBehavior = .registerOnly,
    additionalInventoryObjects: AdditionalInventoryObjects = .allow
  ) {
    self.onInstall = onInstall
    self.additionalInventoryObjects = additionalInventoryObjects
  }

  public init(from decoder: Decoder) throws {
    try rejectUnknownPackageKeys(
      from: decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue)),
      context: "installation"
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    onInstall = try container.decode(PackageInstallBehavior.self, forKey: .onInstall)
    additionalInventoryObjects = try container.decode(
      AdditionalInventoryObjects.self,
      forKey: .additionalInventoryObjects
    )
  }
}

public enum ManagementFieldKind: String, Codable, CaseIterable, Sendable {
  case text
  case integer
  case decimal
  case boolean
  case choice
  case url
  case path
  case secret
}

/// Lossless transport helpers for values that cross the host boundary.
///
/// `JSONValue.number` is intentionally backed by `Double` for compatibility
/// with the original package wire format.  A Double cannot represent every
/// Swift integer (or every Decimal) exactly, so clients must use the string
/// representation when a numeric value would be rounded.  Readers accept
/// both representations, which keeps old manifests and hosts compatible while
/// making large caps, counts, and prices safe to round-trip.
public enum ManagementValueCodec {
  public static func encodeInteger(_ value: Int) -> JSONValue {
    let number = Double(value)
    return Int(exactly: number) == value ? .number(number) : .string(String(value))
  }

  public static func decodeInteger(_ value: JSONValue) -> Int? {
    switch value {
    case .number(let number):
      guard number.isFinite else { return nil }
      return Int(exactly: number)
    case .string(let text):
      guard !text.isEmpty, text.count <= 64 else { return nil }
      return Int(text)
    default:
      return nil
    }
  }

  public static func encodeDecimal(_ value: Decimal) -> JSONValue {
    let number = NSDecimalNumber(decimal: value).doubleValue
    guard number.isFinite else {
      return .string(NSDecimalNumber(decimal: value).stringValue)
    }
    // Decimal(string:) is used instead of Decimal(number) because the latter
    // can first round through a binary floating-point representation.
    let roundTrip = Decimal(string: String(number), locale: Locale(identifier: "en_US_POSIX"))
    guard let roundTrip, roundTrip == value else {
      return .string(NSDecimalNumber(decimal: value).stringValue)
    }
    return .number(number)
  }

  public static func decodeDecimal(_ value: JSONValue) -> Decimal? {
    switch value {
    case .number(let number):
      guard number.isFinite else { return nil }
      return Decimal(string: String(number), locale: Locale(identifier: "en_US_POSIX"))
    case .string(let text):
      guard !text.isEmpty, text.count <= 256 else { return nil }
      return Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))
    default:
      return nil
    }
  }
}

/// The human-facing control that renders a management field.
///
/// A field's control is part of the object contract. Hosts must use this
/// value (and never the field label or identifier) when deciding whether to
/// show a one-line editor, a multiline editor, a picker, or an object
/// navigator. The control is intentionally separate from
/// `ManagementFieldKind`: the latter describes the value accepted by the
/// runtime, while this enum describes how a human supplies that value.
public enum ManagementFieldControl: String, Codable, CaseIterable, Sendable {
  case shortText = "short_text"
  case longText = "long_text"
  case integer
  case decimal
  case toggle
  case select
  case autocomplete
  case list
  case navigation
  case objectSelector = "object_selector"
  case secret
}

/// Whether a field contains one value or a bounded repeated collection.
///
/// Repetition is represented independently from the visual control so a
/// host can render a list while the object contract still declares the
/// element's `ManagementFieldKind`.
public enum ManagementFieldValueShape: String, Codable, CaseIterable, Sendable {
  case scalar
  case repeated
}

/// Describes where a host may obtain options for a picker-like management
/// field. Static choices remain available for backwards compatibility; a
/// dynamic source lets an embedding host provide options from its own bounded,
/// trusted object registry. Navigation and object-selector controls use the
/// same source so CLI and Web can share one host resolver for every picker.
public enum ManagementOptionSource: String, Codable, CaseIterable, Sendable {
  case staticChoices = "static"
  case dynamic
}

public struct ManagementCompletion: Codable, Equatable, Sendable {
  public let minimumCharacters: Int
  public let maximumSuggestions: Int
  public let caseSensitive: Bool

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case minimumCharacters = "minimum_characters"
    case maximumSuggestions = "maximum_suggestions"
    case caseSensitive = "case_sensitive"
  }

  public init(
    minimumCharacters: Int = 0,
    maximumSuggestions: Int = 20,
    caseSensitive: Bool = false
  ) throws {
    guard minimumCharacters >= 0, maximumSuggestions > 0 else {
      throw MikroKhorosError.objectPackage(
        "management completion limits must be non-negative and bounded"
      )
    }
    self.minimumCharacters = minimumCharacters
    self.maximumSuggestions = maximumSuggestions
    self.caseSensitive = caseSensitive
  }

  public init(from decoder: Decoder) throws {
    try rejectUnknownPackageKeys(
      from: decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue)),
      context: "management completion"
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      minimumCharacters: container.decodeIfPresent(Int.self, forKey: .minimumCharacters) ?? 0,
      maximumSuggestions: container.decodeIfPresent(Int.self, forKey: .maximumSuggestions) ?? 20,
      caseSensitive: container.decodeIfPresent(Bool.self, forKey: .caseSensitive) ?? false
    )
  }
}

public struct ManagementField: Codable, Equatable, Sendable {
  public let id: String
  public let label: String
  public let summary: String
  public let kind: ManagementFieldKind
  public let control: ManagementFieldControl
  public let valueShape: ManagementFieldValueShape
  public let required: Bool
  public let deployable: Bool
  public let defaultValue: JSONValue?
  public let choices: [String]
  public let optionSource: ManagementOptionSource
  public let completion: ManagementCompletion?
  public let minimum: Double?
  public let maximum: Double?
  public let minimumCharacters: Int?
  public let maximumCharacters: Int?

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case id, label, summary, kind, control, required, deployable, choices
    case valueShape = "shape"
    case optionSource = "option_source"
    case completion, minimum, maximum
    case defaultValue = "default"
    case minimumCharacters = "minimum_characters"
    case maximumCharacters = "maximum_characters"
  }

  public init(
    id: String,
    label: String,
    summary: String = "",
    kind: ManagementFieldKind,
    control: ManagementFieldControl? = nil,
    valueShape: ManagementFieldValueShape? = nil,
    required: Bool = false,
    deployable: Bool = true,
    defaultValue: JSONValue? = nil,
    choices: [String] = [],
    optionSource: ManagementOptionSource = .staticChoices,
    completion: ManagementCompletion? = nil,
    minimum: Double? = nil,
    maximum: Double? = nil,
    minimumCharacters: Int? = nil,
    maximumCharacters: Int? = nil
  ) throws {
    let resolvedControl = control ?? Self.defaultControl(for: kind)
    let resolvedShape = valueShape ?? (resolvedControl == .list ? .repeated : .scalar)
    try validatePackageIdentifier(id, label: "management field id")
    try validatePackageLine(label, label: "management field label", limit: 128)
    if !summary.isEmpty { try validatePackageLine(summary, label: "management field summary") }
    guard resolvedShape == .repeated || resolvedControl != .list else {
      throw MikroKhorosError.objectPackage("list controls must declare repeated values")
    }
    guard resolvedShape == .scalar || resolvedControl == .list else {
      throw MikroKhorosError.objectPackage("repeated values must use a list control")
    }
    guard kind == .choice || [.select, .autocomplete].contains(resolvedControl) || choices.isEmpty
    else {
      throw MikroKhorosError.objectPackage(
        "only choice, select, or autocomplete fields may declare choices"
      )
    }
    guard kind != .choice || !choices.isEmpty || resolvedControl == .autocomplete else {
      throw MikroKhorosError.objectPackage(
        "choice fields require static choices or an autocomplete source"
      )
    }
    guard kind != .secret || defaultValue == nil else {
      throw MikroKhorosError.objectPackage("secret fields cannot contain package defaults")
    }
    guard
      optionSource == .staticChoices
        || [.select, .autocomplete, .navigation, .objectSelector].contains(resolvedControl)
    else {
      throw MikroKhorosError.objectPackage(
        "dynamic option sources require a select, autocomplete, navigation, or object selector control"
      )
    }
    guard completion == nil || resolvedControl == .autocomplete else {
      throw MikroKhorosError.objectPackage(
        "completion metadata requires an autocomplete control"
      )
    }
    guard Self.isCompatible(resolvedControl, with: kind) else {
      throw MikroKhorosError.objectPackage(
        "management field control does not match its value kind"
      )
    }
    guard choices.allSatisfy({ !$0.isEmpty && $0.count <= 256 && !$0.contains(where: \.isNewline) })
    else {
      throw MikroKhorosError.objectPackage("field choices must be bounded single-line values")
    }
    guard minimum == nil || minimum!.isFinite,
      maximum == nil || maximum!.isFinite,
      minimum == nil || maximum == nil || minimum! <= maximum!,
      minimumCharacters == nil || minimumCharacters! >= 0,
      maximumCharacters == nil || maximumCharacters! >= 0,
      minimumCharacters == nil || maximumCharacters == nil
        || minimumCharacters! <= maximumCharacters!
    else {
      throw MikroKhorosError.objectPackage("management field constraints are invalid")
    }
    guard [.integer, .decimal].contains(kind) || (minimum == nil && maximum == nil) else {
      throw MikroKhorosError.objectPackage("only numeric fields may declare numeric bounds")
    }
    guard
      [.text, .choice, .url, .path, .secret].contains(kind)
        || (minimumCharacters == nil && maximumCharacters == nil)
    else {
      throw MikroKhorosError.objectPackage("only textual fields may declare character bounds")
    }
    self.id = id
    self.label = label
    self.summary = summary
    self.kind = kind
    self.control = resolvedControl
    self.valueShape = resolvedShape
    self.required = required
    self.deployable = deployable
    self.defaultValue = defaultValue
    self.choices = choices
    self.optionSource = optionSource
    self.completion = completion
    self.minimum = minimum
    self.maximum = maximum
    self.minimumCharacters = minimumCharacters
    self.maximumCharacters = maximumCharacters
    if let defaultValue { _ = try validatedManagementValue(defaultValue, for: self) }
  }

  public init(from decoder: Decoder) throws {
    try rejectUnknownPackageKeys(
      from: decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue)),
      context: "management field"
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      id: container.decode(String.self, forKey: .id),
      label: container.decode(String.self, forKey: .label),
      summary: container.decodeIfPresent(String.self, forKey: .summary) ?? "",
      kind: container.decode(ManagementFieldKind.self, forKey: .kind),
      control: container.decodeIfPresent(ManagementFieldControl.self, forKey: .control),
      valueShape: container.decodeIfPresent(
        ManagementFieldValueShape.self,
        forKey: .valueShape
      ),
      required: container.decodeIfPresent(Bool.self, forKey: .required) ?? false,
      deployable: container.decodeIfPresent(Bool.self, forKey: .deployable) ?? true,
      defaultValue: container.decodeIfPresent(JSONValue.self, forKey: .defaultValue),
      choices: container.decodeIfPresent([String].self, forKey: .choices) ?? [],
      optionSource: container.decodeIfPresent(
        ManagementOptionSource.self,
        forKey: .optionSource
      ) ?? .staticChoices,
      completion: container.decodeIfPresent(ManagementCompletion.self, forKey: .completion),
      minimum: container.decodeIfPresent(Double.self, forKey: .minimum),
      maximum: container.decodeIfPresent(Double.self, forKey: .maximum),
      minimumCharacters: container.decodeIfPresent(Int.self, forKey: .minimumCharacters),
      maximumCharacters: container.decodeIfPresent(Int.self, forKey: .maximumCharacters)
    )
  }

  /// The compatibility mapping for old manifests is based only on the value
  /// kind. It does not inspect labels, ids, or free-form text. New manifests
  /// should provide `control` explicitly when they need a non-default human
  /// presentation such as multiline text or an object selector.
  public static func defaultControl(for kind: ManagementFieldKind) -> ManagementFieldControl {
    switch kind {
    case .text, .url, .path: return .shortText
    case .integer: return .integer
    case .decimal: return .decimal
    case .boolean: return .toggle
    case .choice: return .select
    case .secret: return .secret
    }
  }

  private static func isCompatible(
    _ control: ManagementFieldControl,
    with kind: ManagementFieldKind
  ) -> Bool {
    switch control {
    case .shortText: return [.text, .url, .path].contains(kind)
    case .longText: return kind == .text
    case .integer: return kind == .integer
    case .decimal: return kind == .decimal
    case .toggle: return kind == .boolean
    case .select, .autocomplete: return [.choice, .text, .url, .path].contains(kind)
    case .list: return kind != .boolean && kind != .secret
    case .navigation, .objectSelector: return kind == .text
    case .secret: return kind == .secret
    }
  }
}

/// The origin of the value a host displays or submits back to the object.
/// `stored` means a value was explicitly saved in the current scope;
/// `inheritedFromGeneral` is the live value supplied by the General inventory
/// object; `default` is the package declaration's fallback; and `absent` means
/// there is no value to display. `redacted` is reserved for a secret whose
/// origin is intentionally hidden from a human-facing projection.
public enum ManagementFieldValueSource: String, Codable, CaseIterable, Sendable {
  case stored
  case inheritedFromGeneral = "inherited_from_general"
  case `default`
  case absent
  case redacted
}

/// How much of a resolved value may safely be shown to a human host.
public enum ManagementFieldValueExposure: String, Codable, CaseIterable, Sendable {
  case value
  case present
  case absent
  case redacted
}

/// A management field after a host has resolved persisted, inherited, and
/// package-default state.
///
/// This is deliberately a separate type from `ManagementField`. A declaration
/// is immutable object metadata; a resolved field is runtime state. Keeping
/// the two apart prevents Web and CLI forms from accidentally replacing a
/// persisted value with a declaration default when a form is opened again.
/// Secret fields never expose their raw value: their value properties are nil
/// and their exposure is `.redacted` when a value is present.
public struct ResolvedManagementField: Codable, Equatable, Sendable {
  public let declaration: ManagementField
  public let defaultValue: JSONValue?
  public let currentValue: JSONValue?
  public let effectiveValue: JSONValue?
  public let source: ManagementFieldValueSource
  public let canKeepCurrent: Bool
  public let currentExposure: ManagementFieldValueExposure
  public let effectiveExposure: ManagementFieldValueExposure

  public var isSecret: Bool { declaration.kind == .secret }

  public init(
    declaration: ManagementField,
    currentValue: JSONValue? = nil,
    effectiveValue: JSONValue? = nil,
    source: ManagementFieldValueSource? = nil,
    canKeepCurrent: Bool? = nil,
    currentIsPresent: Bool? = nil,
    effectiveIsPresent: Bool? = nil
  ) {
    let secret = declaration.kind == .secret
    let currentPresent = currentIsPresent ?? (currentValue != nil)
    let resolvedEffectiveValue =
      effectiveValue
      ?? (currentPresent ? currentValue : declaration.defaultValue)
    let effectivePresent = effectiveIsPresent ?? (resolvedEffectiveValue != nil)
    let resolvedSource: ManagementFieldValueSource
    if let source {
      resolvedSource = source
    } else if currentPresent {
      resolvedSource = secret ? .redacted : .stored
    } else if effectivePresent && resolvedEffectiveValue != nil {
      resolvedSource = .inheritedFromGeneral
    } else if declaration.defaultValue != nil {
      resolvedSource = .default
    } else {
      resolvedSource = .absent
    }

    self.declaration = declaration
    self.defaultValue = secret ? nil : declaration.defaultValue
    self.currentValue = secret ? nil : currentValue
    self.effectiveValue = secret ? nil : resolvedEffectiveValue
    self.source = resolvedSource
    self.canKeepCurrent = canKeepCurrent ?? currentPresent
    self.currentExposure = Self.exposure(
      isSecret: secret,
      hasValue: currentPresent,
      value: currentValue
    )
    self.effectiveExposure = Self.exposure(
      isSecret: secret,
      hasValue: effectivePresent,
      value: resolvedEffectiveValue
    )
  }

  /// Convenience initializer for a field whose effective value is either the
  /// stored value, an inherited General value, or its package default.
  public init(
    field: ManagementField,
    storedValue: JSONValue? = nil,
    inheritedValue: JSONValue? = nil,
    hasStoredValue: Bool? = nil
  ) {
    let stored = hasStoredValue ?? (storedValue != nil)
    let effective = stored ? storedValue : (inheritedValue ?? field.defaultValue)
    let source: ManagementFieldValueSource =
      stored
      ? (field.kind == .secret ? .redacted : .stored)
      : (inheritedValue != nil
        ? .inheritedFromGeneral : (field.defaultValue != nil ? .default : .absent))
    self.init(
      declaration: field,
      currentValue: storedValue,
      effectiveValue: effective,
      source: source,
      canKeepCurrent: stored,
      currentIsPresent: stored,
      effectiveIsPresent: effective != nil
    )
  }

  private static func exposure(
    isSecret: Bool,
    hasValue: Bool,
    value: JSONValue?
  ) -> ManagementFieldValueExposure {
    guard hasValue, value != nil || isSecret else { return .absent }
    if isSecret { return .redacted }
    return .value
  }
}

extension ManagementField {
  /// Resolves a field without allowing the declaration's default to overwrite
  /// a value saved in the current scope.
  public func resolved(
    storedValue: JSONValue? = nil,
    inheritedValue: JSONValue? = nil,
    hasStoredValue: Bool? = nil
  ) -> ResolvedManagementField {
    ResolvedManagementField(
      field: self,
      storedValue: storedValue,
      inheritedValue: inheritedValue,
      hasStoredValue: hasStoredValue
    )
  }

  /// Label-compatible spelling for callers that already model their state as
  /// `currentValue`.
  public func resolved(
    currentValue: JSONValue?,
    inheritedValue: JSONValue? = nil,
    hasCurrentValue: Bool? = nil
  ) -> ResolvedManagementField {
    resolved(
      storedValue: currentValue,
      inheritedValue: inheritedValue,
      hasStoredValue: hasCurrentValue
    )
  }
}

public enum DeclarativeActionKind: String, Codable, Sendable {
  case `return`
  case get
  case set
  case append
  case increment
  case toggle
  /// Canonical human-facing notification action.
  case notification
  /// Legacy spelling retained so packages and source code written against
  /// the pre-notification SDK continue to decode and compile.
  case report

  public var isNotification: Bool {
    self == .notification || self == .report
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    let raw = try container.decode(String.self)
    switch raw {
    case "notification": self = .notification
    case "report": self = .report
    case "return": self = .return
    case "get": self = .get
    case "set": self = .set
    case "append": self = .append
    case "increment": self = .increment
    case "toggle": self = .toggle
    default:
      throw DecodingError.dataCorruptedError(
        in: container,
        debugDescription: "unknown declarative action kind \(raw)"
      )
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    // Both enum cases have the same runtime meaning. New serialized manifests
    // always use the canonical notification spelling.
    try container.encode(isNotification ? "notification" : rawValue)
  }
}

public struct DeclarativeAction: Codable, Equatable, Sendable {
  public let kind: DeclarativeActionKind
  public let key: String?
  public let argument: Int?
  public let amount: Double?
  public let value: JSONValue?

  /// A retained artifact may still spell a notification as `report`.
  /// Inventory encodes both spellings as `notification`. Compare their
  /// meaning while keeping every operand and the original file hash exact.
  public static func == (lhs: Self, rhs: Self) -> Bool {
    let sameKind =
      lhs.kind == rhs.kind || (lhs.kind.isNotification && rhs.kind.isNotification)
    return sameKind && lhs.key == rhs.key && lhs.argument == rhs.argument
      && lhs.amount == rhs.amount && lhs.value == rhs.value
  }

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case kind, key, argument, amount, value
  }

  public init(
    kind: DeclarativeActionKind,
    key: String? = nil,
    argument: Int? = nil,
    amount: Double? = nil,
    value: JSONValue? = nil
  ) throws {
    if kind != .return {
      guard let key else {
        throw MikroKhorosError.objectPackage("declarative action requires a key")
      }
      try validatePackageIdentifier(key, label: "declarative action key")
    }
    guard argument == nil || argument! >= 0 else {
      throw MikroKhorosError.objectPackage("declarative action argument must be non-negative")
    }
    guard amount == nil || amount!.isFinite else {
      throw MikroKhorosError.objectPackage("declarative action amount must be finite")
    }
    self.kind = kind
    self.key = key
    self.argument = argument
    self.amount = amount
    self.value = value
  }

  public init(from decoder: Decoder) throws {
    try rejectUnknownPackageKeys(
      from: decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue)),
      context: "declarative action"
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      kind: container.decode(DeclarativeActionKind.self, forKey: .kind),
      key: container.decodeIfPresent(String.self, forKey: .key),
      argument: container.decodeIfPresent(Int.self, forKey: .argument),
      amount: container.decodeIfPresent(Double.self, forKey: .amount),
      value: container.decodeIfPresent(JSONValue.self, forKey: .value)
    )
  }
}

public struct DeclarativeFunctionDefinition: Codable, Equatable, Sendable {
  public let summary: String
  public let parameters: [String]
  public let durabilityCost: Int
  public let requiredCapabilities: Set<ObjectCapability>
  public let audience: ObjectFunctionAudience
  public let action: DeclarativeAction

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case summary, parameters, audience, action
    case durabilityCost = "durability_cost"
    case requiredCapabilities = "required_capabilities"
  }

  public init(
    summary: String = "",
    parameters: [String] = [],
    durabilityCost: Int = 0,
    requiredCapabilities: Set<ObjectCapability> = [],
    audience: ObjectFunctionAudience = .agent,
    action: DeclarativeAction
  ) throws {
    if !summary.isEmpty { try validatePackageLine(summary, label: "function summary") }
    for parameter in parameters {
      try validatePackageIdentifier(parameter, label: "function parameter")
    }
    guard durabilityCost >= 0 else {
      throw MikroKhorosError.objectPackage("function durability cost must be non-negative")
    }
    if let argument = action.argument, argument >= parameters.count {
      throw MikroKhorosError.objectPackage(
        "declarative action argument is outside the parameter list")
    }
    self.summary = summary
    self.parameters = parameters
    self.durabilityCost = durabilityCost
    self.requiredCapabilities = requiredCapabilities
    self.audience = audience
    self.action = action
  }

  public init(from decoder: Decoder) throws {
    try rejectUnknownPackageKeys(
      from: decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue)),
      context: "object function"
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      summary: container.decodeIfPresent(String.self, forKey: .summary) ?? "",
      parameters: container.decodeIfPresent([String].self, forKey: .parameters) ?? [],
      durabilityCost: container.decodeIfPresent(Int.self, forKey: .durabilityCost) ?? 0,
      requiredCapabilities: container.decodeIfPresent(
        Set<ObjectCapability>.self,
        forKey: .requiredCapabilities
      ) ?? [],
      audience: container.decodeIfPresent(ObjectFunctionAudience.self, forKey: .audience)
        ?? .agent,
      action: container.decode(DeclarativeAction.self, forKey: .action)
    )
  }
}

public enum ObjectManagementScope: String, Codable, CaseIterable, Sendable {
  case inventory
  case world
  case both

  public var acceptsInventory: Bool { self == .inventory || self == .both }
  public var acceptsWorld: Bool { self == .world || self == .both }

  /// Human-facing surfaces are derived from the runtime context, not from a
  /// UI tab layout. Inventory exposes Config; a concrete world exposes Using.
  /// A `.both` declaration is available in both contexts.
  public var acceptsConfiguration: Bool { acceptsInventory }
  public var acceptsUsing: Bool { acceptsWorld }

  public var humanSurfaces: Set<ObjectHumanSurface> {
    var surfaces = Set<ObjectHumanSurface>()
    if acceptsConfiguration { surfaces.insert(.configuration) }
    if acceptsUsing { surfaces.insert(.using) }
    return surfaces
  }
}

/// The two human surfaces provided by the object contract. This is a semantic
/// scope; clients are free to render it as navigation, split panes, or any
/// other appropriate layout.
public enum ObjectHumanSurface: String, Codable, CaseIterable, Hashable, Sendable {
  case configuration = "config"
  case using
}

/// Explicitly identifies where a human operation is evaluated. Keeping this
/// context separate from an object id prevents a world Using value from being
/// accidentally written into an Inventory Config record.
public struct ObjectHumanOperationScope: Codable, Equatable, Sendable {
  public let surface: ObjectHumanSurface
  public let worldID: String?

  public init(surface: ObjectHumanSurface, worldID: String? = nil) throws {
    if surface == .using {
      guard let worldID, !worldID.isEmpty else {
        throw MikroKhorosError.runtime(
          "object.human_scope_world_required",
          "a Using operation must identify its world"
        )
      }
      self.worldID = worldID
    } else {
      guard worldID == nil else {
        throw MikroKhorosError.runtime(
          "object.human_scope_world_forbidden",
          "an Inventory Config operation cannot carry a world id"
        )
      }
      self.worldID = nil
    }
    self.surface = surface
  }

  public static let configuration = try! ObjectHumanOperationScope(surface: .configuration)

  public static func using(in worldID: String) throws -> Self {
    try Self(surface: .using, worldID: worldID)
  }
}

/// A source object that is available in Inventory General. It is intentionally
/// a descriptor rather than a concrete world instance: selecting it is the
/// first step of the host-mediated fork/install operation below.
public struct GeneralObjectReference: Codable, Equatable, Sendable {
  public let id: String
  public let displayName: String
  public let type: String
  public let summary: String
  public let revision: Int

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case id, type, summary, revision
    case displayName = "display_name"
  }

  public init(
    id: String,
    displayName: String,
    type: String,
    summary: String = "",
    revision: Int = 1
  ) throws {
    try validatePackageIdentifier(id, label: "General object id")
    try validatePackageLine(displayName, label: "General object display name", limit: 128)
    if !type.isEmpty { try validatePackageIdentifier(type, label: "General object type") }
    if !summary.isEmpty { try validatePackageLine(summary, label: "General object summary") }
    guard revision > 0 else {
      throw MikroKhorosError.objectPackage("General object revision must be positive")
    }
    self.id = id
    self.displayName = displayName
    self.type = type
    self.summary = summary
    self.revision = revision
  }

  public init(from decoder: Decoder) throws {
    try rejectUnknownPackageKeys(
      from: decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue)),
      context: "General object reference"
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      id: container.decode(String.self, forKey: .id),
      displayName: container.decode(String.self, forKey: .displayName),
      type: container.decodeIfPresent(String.self, forKey: .type) ?? "",
      summary: container.decodeIfPresent(String.self, forKey: .summary) ?? "",
      revision: container.decodeIfPresent(Int.self, forKey: .revision) ?? 1
    )
  }
}

/// The one generic operation a human host needs to install a General object
/// into a world. It is not a Merchant operation and does not grant an object
/// authority to mutate Inventory or World state on its own.
public struct ObjectForkAndInstallRequest: Codable, Equatable, Sendable {
  public let generalObjectID: String
  public let worldID: String

  public init(generalObjectID: String, worldID: String) throws {
    try validatePackageIdentifier(generalObjectID, label: "General object id")
    try validatePackageIdentifier(worldID, label: "world id")
    self.generalObjectID = generalObjectID
    self.worldID = worldID
  }
}

public struct ObjectForkAndInstallResult: Codable, Equatable, Sendable {
  public let generalObjectID: String
  public let forkedObjectID: String
  public let installedObjectID: String?
  public let worldID: String
  public let didFork: Bool
  public let didInstall: Bool

  public init(
    generalObjectID: String,
    forkedObjectID: String,
    installedObjectID: String?,
    worldID: String,
    didFork: Bool = true,
    didInstall: Bool = true
  ) throws {
    try validatePackageIdentifier(generalObjectID, label: "General object id")
    try validatePackageIdentifier(forkedObjectID, label: "forked object id")
    if let installedObjectID {
      try validatePackageIdentifier(installedObjectID, label: "installed object id")
    }
    try validatePackageIdentifier(worldID, label: "world id")
    guard didInstall == (installedObjectID != nil) else {
      throw MikroKhorosError.runtime(
        "object.fork_install_result_invalid",
        "an installation result must agree with its installed object id"
      )
    }
    self.generalObjectID = generalObjectID
    self.forkedObjectID = forkedObjectID
    self.installedObjectID = installedObjectID
    self.worldID = worldID
    self.didFork = didFork
    self.didInstall = didInstall
  }
}

/// A bounded host-mediated operation for a human-facing Using surface.
///
/// The SDK deliberately carries only an operation identity, world identity,
/// and opaque JSON payload.  The package declares the operation id and its
/// typed fields; the host decides whether that exact operation is allowed for
/// the selected object and persists it in the active world.  This keeps a
/// package from acquiring a special Inventory/World mutation path merely by
/// being a first-party object.
public struct ObjectHumanUsingOperationRequest: Codable, Equatable, Sendable {
  public let operationID: String
  public let worldID: String
  /// The exact installed world object that authorized this operation.  It is
  /// optional only for wire compatibility with the first Using host contract;
  /// new adapters should always provide it.
  public let objectID: String?
  public let payload: JSONValue

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case operationID = "operation_id"
    case worldID = "world_id"
    case objectID = "object_id"
    case payload
  }

  public init(
    operationID: String,
    worldID: String,
    payload: JSONValue = .null,
    objectID: String? = nil
  ) throws {
    try validatePackageIdentifier(operationID, label: "Using operation id")
    try validatePackageIdentifier(worldID, label: "Using operation world id")
    if let objectID {
      try validatePackageIdentifier(objectID, label: "Using operation object id")
    }
    self.operationID = operationID
    self.worldID = worldID
    self.objectID = objectID
    self.payload = payload
  }

  /// Preferred argument order for new exact-object callers.  The original
  /// `payload`-then-`objectID` initializer remains source compatible with
  /// existing hosts and is intentionally retained as the designated form.
  public init(
    operationID: String,
    worldID: String,
    objectID: String?,
    payload: JSONValue = .null
  ) throws {
    try self.init(
      operationID: operationID,
      worldID: worldID,
      payload: payload,
      objectID: objectID
    )
  }

  public init(from decoder: Decoder) throws {
    try rejectUnknownPackageKeys(
      from: decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue)),
      context: "human Using operation"
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      operationID: container.decode(String.self, forKey: .operationID),
      worldID: container.decode(String.self, forKey: .worldID),
      payload: container.decodeIfPresent(JSONValue.self, forKey: .payload) ?? .null,
      objectID: container.decodeIfPresent(String.self, forKey: .objectID)
    )
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(operationID, forKey: .operationID)
    try container.encode(worldID, forKey: .worldID)
    // Omit the optional identity when it was not present in a legacy request.
    // This keeps old request bytes stable while making new requests exact.
    try container.encodeIfPresent(objectID, forKey: .objectID)
    try container.encode(payload, forKey: .payload)
  }
}

/// An exact, typed action request shared by CLI and Web Human Using hosts.
/// The selected object identity is part of the request rather than inferred
/// from a display name, coordinate, or current selection in a client.
public struct ObjectHumanUsingActionRequest: Codable, Equatable, Sendable {
  public let worldID: String
  public let objectID: String
  public let actionID: String
  public let values: [String: JSONValue]

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case worldID = "world_id"
    case objectID = "object_id"
    case actionID = "action_id"
    case values
  }

  public init(
    worldID: String,
    objectID: String,
    actionID: String,
    values: [String: JSONValue] = [:]
  ) throws {
    try validateManagementOptionIdentifier(worldID, label: "Using action world id")
    try validateManagementOptionIdentifier(objectID, label: "Using action object id")
    try validateManagementOptionIdentifier(actionID, label: "Using action id")
    guard values.count <= 128 else {
      throw MikroKhorosError.runtime(
        "object.human_using_action_invalid",
        "a Using action cannot carry more than 128 values"
      )
    }
    for (key, value) in values {
      try validateManagementOptionIdentifier(key, label: "Using action input field")
      try validateBoundedManagementOptionValue(value)
    }
    try validateEncodedManagementOptionPayload(values)
    self.worldID = worldID
    self.objectID = objectID
    self.actionID = actionID
    self.values = values
  }

  public init(from decoder: Decoder) throws {
    try rejectUnknownPackageKeys(
      from: decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue)),
      context: "human Using action"
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      worldID: container.decode(String.self, forKey: .worldID),
      objectID: container.decode(String.self, forKey: .objectID),
      actionID: container.decode(String.self, forKey: .actionID),
      values: container.decodeIfPresent([String: JSONValue].self, forKey: .values) ?? [:]
    )
  }
}

/// An exact, typed view request shared by CLI and Web Human Using hosts.  The
/// query and entered values are deliberately bounded so a view cannot turn
/// the host into an unbounded search or state-export endpoint.
public struct ObjectHumanUsingViewRequest: Codable, Equatable, Sendable {
  public let worldID: String
  public let objectID: String
  public let viewID: String
  public let query: String
  public let enteredValues: [String: JSONValue]

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case worldID = "world_id"
    case objectID = "object_id"
    case viewID = "view_id"
    case query
    case enteredValues = "entered_values"
  }

  public init(
    worldID: String,
    objectID: String,
    viewID: String,
    query: String = "",
    enteredValues: [String: JSONValue] = [:]
  ) throws {
    try validateManagementOptionIdentifier(worldID, label: "Using view world id")
    try validateManagementOptionIdentifier(objectID, label: "Using view object id")
    try validateManagementOptionIdentifier(viewID, label: "Using view id")
    guard query.count <= 256, !query.contains(where: \.isNewline) else {
      throw MikroKhorosError.runtime(
        "object.human_using_view_invalid",
        "a Using view query must be a bounded single-line value"
      )
    }
    guard enteredValues.count <= 128 else {
      throw MikroKhorosError.runtime(
        "object.human_using_view_invalid",
        "a Using view cannot carry more than 128 entered values"
      )
    }
    for (key, value) in enteredValues {
      try validateManagementOptionIdentifier(key, label: "Using view input field")
      try validateBoundedManagementOptionValue(value)
    }
    try validateEncodedManagementOptionPayload(enteredValues)
    self.worldID = worldID
    self.objectID = objectID
    self.viewID = viewID
    self.query = query
    self.enteredValues = enteredValues
  }

  public init(from decoder: Decoder) throws {
    try rejectUnknownPackageKeys(
      from: decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue)),
      context: "human Using view"
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      worldID: container.decode(String.self, forKey: .worldID),
      objectID: container.decode(String.self, forKey: .objectID),
      viewID: container.decode(String.self, forKey: .viewID),
      query: container.decodeIfPresent(String.self, forKey: .query) ?? "",
      enteredValues: container.decodeIfPresent(
        [String: JSONValue].self,
        forKey: .enteredValues
      ) ?? [:]
    )
  }
}

/// Query sent by a human host when a typed management field declares a
/// dynamic option source.  The package describes the field; the host owns the
/// bounded, authoritative option lookup.  `enteredValues` lets a resolver
/// refine options from values selected earlier in the same form (for example,
/// the selected object determines which stock entries are available).
public struct ObjectManagementOptionRequest: Codable, Equatable, Sendable {
  public let worldID: String
  public let objectID: String
  public let actionID: String
  public let fieldID: String
  public let query: String
  public let enteredValues: [String: JSONValue]

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case worldID = "world_id"
    case objectID = "object_id"
    case actionID = "action_id"
    case fieldID = "field_id"
    case query
    case enteredValues = "entered_values"
  }

  public init(
    worldID: String,
    objectID: String,
    actionID: String,
    fieldID: String,
    query: String = "",
    enteredValues: [String: JSONValue] = [:]
  ) throws {
    try validateManagementOptionIdentifier(worldID, label: "management option world id")
    try validateManagementOptionIdentifier(objectID, label: "management option object id")
    try validateManagementOptionIdentifier(actionID, label: "management option action id")
    try validateManagementOptionIdentifier(fieldID, label: "management option field id")
    guard query.count <= 256, !query.contains(where: \.isNewline) else {
      throw MikroKhorosError.runtime(
        "object.management_options_invalid",
        "a management option query must be a bounded single-line value"
      )
    }
    guard enteredValues.count <= 128 else {
      throw MikroKhorosError.runtime(
        "object.management_options_invalid",
        "management option input context is too large"
      )
    }
    for (key, value) in enteredValues {
      try validateManagementOptionIdentifier(key, label: "management option input field")
      try validateBoundedManagementOptionValue(value)
    }
    try validateEncodedManagementOptionPayload(enteredValues)
    self.worldID = worldID
    self.objectID = objectID
    self.actionID = actionID
    self.fieldID = fieldID
    self.query = query
    self.enteredValues = enteredValues
  }

  public init(from decoder: Decoder) throws {
    try rejectUnknownPackageKeys(
      from: decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue)),
      context: "management option request"
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      worldID: container.decode(String.self, forKey: .worldID),
      objectID: container.decode(String.self, forKey: .objectID),
      actionID: container.decode(String.self, forKey: .actionID),
      fieldID: container.decode(String.self, forKey: .fieldID),
      query: container.decodeIfPresent(String.self, forKey: .query) ?? "",
      enteredValues: container.decodeIfPresent(
        [String: JSONValue].self,
        forKey: .enteredValues
      ) ?? [:]
    )
  }
}

/// One host-supplied option for a dynamic select, autocomplete, navigation, or
/// object-selector field.
/// `resolvedValues` contains optional sibling-field values revealed by this
/// selection. It is data, not an instruction: the client may use it only to
/// hydrate the same bounded management form.
public struct ObjectManagementOption: Codable, Equatable, Sendable {
  public let value: String
  public let label: String?
  public let summary: String?
  public let resolvedValues: [String: JSONValue]

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case value, label, summary
    case resolvedValues = "resolved_values"
  }

  public init(
    value: String,
    label: String? = nil,
    summary: String? = nil,
    resolvedValues: [String: JSONValue] = [:]
  ) throws {
    guard !value.isEmpty, value.count <= 256, !value.contains(where: \.isNewline) else {
      throw MikroKhorosError.runtime(
        "object.management_options_invalid",
        "a management option value must be a bounded single-line value"
      )
    }
    for (label, text) in [("label", label), ("summary", summary)] {
      guard text == nil || (text!.count <= 512 && !text!.contains(where: \.isNewline)) else {
        throw MikroKhorosError.runtime(
          "object.management_options_invalid",
          "a management option \(label) must be a bounded single-line value"
        )
      }
    }
    guard resolvedValues.count <= 64 else {
      throw MikroKhorosError.runtime(
        "object.management_options_invalid",
        "management option hydration data is too large"
      )
    }
    for (key, value) in resolvedValues {
      try validateManagementOptionIdentifier(key, label: "management option resolved field")
      try validateBoundedManagementOptionValue(value)
    }
    try validateEncodedManagementOptionPayload(resolvedValues)
    self.value = value
    self.label = label
    self.summary = summary
    self.resolvedValues = resolvedValues
  }

  public init(from decoder: Decoder) throws {
    try rejectUnknownPackageKeys(
      from: decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue)),
      context: "management option"
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      value: container.decode(String.self, forKey: .value),
      label: container.decodeIfPresent(String.self, forKey: .label),
      summary: container.decodeIfPresent(String.self, forKey: .summary),
      resolvedValues: container.decodeIfPresent(
        [String: JSONValue].self,
        forKey: .resolvedValues
      ) ?? [:]
    )
  }
}

public typealias ObjectHumanOptionQuery = ObjectManagementOptionRequest
public typealias ObjectHumanOption = ObjectManagementOption

private func validateManagementOptionIdentifier(_ value: String, label: String) throws {
  do {
    try validatePackageIdentifier(value, label: label)
  } catch {
    throw MikroKhorosError.runtime(
      "object.management_options_invalid",
      "(label) must be a bounded identifier"
    )
  }
}

private func validateBoundedManagementOptionValue(
  _ value: JSONValue,
  depth: Int = 0,
  budget: inout Int
) throws {
  guard depth <= 4 else {
    throw MikroKhorosError.runtime(
      "object.management_options_invalid",
      "management option data is nested too deeply"
    )
  }
  switch value {
  case .string(let text):
    guard text.count <= 4_096 else {
      throw MikroKhorosError.runtime(
        "object.management_options_invalid",
        "management option text is too large"
      )
    }
    budget -= text.utf8.count
  case .number(let number):
    guard number.isFinite else {
      throw MikroKhorosError.runtime(
        "object.management_options_invalid",
        "management option numbers must be finite"
      )
    }
    budget -= MemoryLayout<Double>.size
  case .bool:
    budget -= 1
  case .null:
    budget -= 1
  case .array(let values):
    guard values.count <= 64 else {
      throw MikroKhorosError.runtime(
        "object.management_options_invalid",
        "management option arrays are too large"
      )
    }
    for value in values {
      try validateBoundedManagementOptionValue(value, depth: depth + 1, budget: &budget)
    }
  case .object(let values):
    guard values.count <= 64 else {
      throw MikroKhorosError.runtime(
        "object.management_options_invalid",
        "management option objects are too large"
      )
    }
    for (key, value) in values {
      try validateManagementOptionIdentifier(key, label: "management option nested field")
      budget -= key.utf8.count
      try validateBoundedManagementOptionValue(value, depth: depth + 1, budget: &budget)
    }
  }
  guard budget >= 0 else {
    throw MikroKhorosError.runtime(
      "object.management_options_invalid",
      "management option data is too large"
    )
  }
}

private func validateBoundedManagementOptionValue(_ value: JSONValue) throws {
  var budget = 16_384
  try validateBoundedManagementOptionValue(value, budget: &budget)
}

private func validateEncodedManagementOptionPayload(
  _ values: [String: JSONValue]
) throws {
  guard try JSONEncoder().encode(values).count <= 16_384 else {
    throw MikroKhorosError.runtime(
      "object.management_options_invalid",
      "management option data is too large"
    )
  }
}

/// Renders one bounded, exact-object Human Using view.
///
/// Concrete objects do not become frontend components. Runtime adapters
/// conform at this host boundary while the package manifest remains the
/// declarative source of truth shared by CLI and Web.
public protocol ObjectHumanViewProviding: Sendable {
  func renderUsingView(_ request: ObjectHumanUsingViewRequest) throws -> JSONValue
}

/// Performs one bounded, exact-object Human Using action.
public protocol ObjectHumanActionPerforming: Sendable {
  func performUsingAction(_ request: ObjectHumanUsingActionRequest) throws -> JSONValue
}

/// Resolves bounded options for a declarative management field.
public protocol ObjectManagementOptionsResolving: Sendable {
  func resolveManagementOptions(
    _ request: ObjectManagementOptionRequest
  ) throws -> [ObjectManagementOption]
}

/// The generic runtime-provider surface consumed by Human Using clients.
/// Authority and persistence remain host-owned; a provider never receives a
/// mutable InventoryStore or WorldRuntime through this interface.
public protocol ObjectHumanUsingProvider:
  ObjectHumanViewProviding,
  ObjectHumanActionPerforming,
  ObjectManagementOptionsResolving,
  Sendable
{}

/// Host authority for human object navigation. CLI and Web use the same
/// service contract; the host supplies the actual Inventory/World persistence
/// closures. Implementations should show their informational “continue to
/// fork/install” line before invoking the single atomic operation.
public struct ObjectHumanHostService: ObjectHumanUsingProvider, Sendable {
  private let listOperation: @Sendable () throws -> [GeneralObjectReference]
  private let forkAndInstallOperation:
    @Sendable (
      ObjectForkAndInstallRequest
    ) throws -> ObjectForkAndInstallResult
  private let usingOperation:
    (
      @Sendable (
        ObjectHumanUsingOperationRequest
      ) throws -> JSONValue
    )?
  private let usingActionOperation:
    (
      @Sendable (
        ObjectHumanUsingActionRequest
      ) throws -> JSONValue
    )?
  private let usingViewOperation:
    (
      @Sendable (
        ObjectHumanUsingViewRequest
      ) throws -> JSONValue
    )?
  private let optionResolver:
    (
      @Sendable (
        ObjectManagementOptionRequest
      ) throws -> [ObjectManagementOption]
    )?

  public init(
    listGeneralObjects: @escaping @Sendable () throws -> [GeneralObjectReference],
    forkAndInstall:
      @escaping @Sendable (
        ObjectForkAndInstallRequest
      ) throws -> ObjectForkAndInstallResult,
    performUsingOperation: (
      @Sendable (
        ObjectHumanUsingOperationRequest
      ) throws -> JSONValue
    )? = nil,
    performUsingAction: (
      @Sendable (
        ObjectHumanUsingActionRequest
      ) throws -> JSONValue
    )? = nil,
    renderUsingView: (
      @Sendable (
        ObjectHumanUsingViewRequest
      ) throws -> JSONValue
    )? = nil,
    resolveManagementOptions: (
      @Sendable (
        ObjectManagementOptionRequest
      ) throws -> [ObjectManagementOption]
    )? = nil
  ) {
    self.listOperation = listGeneralObjects
    self.forkAndInstallOperation = forkAndInstall
    self.usingOperation = performUsingOperation
    self.usingActionOperation = performUsingAction
    self.usingViewOperation = renderUsingView
    self.optionResolver = resolveManagementOptions
  }

  public func listGeneralObjects() throws -> [GeneralObjectReference] {
    try listOperation()
  }

  public func forkAndInstall(
    _ request: ObjectForkAndInstallRequest
  ) throws -> ObjectForkAndInstallResult {
    try forkAndInstallOperation(request)
  }

  public func forkAndInstall(
    generalObjectID: String,
    intoWorldID worldID: String
  ) throws -> ObjectForkAndInstallResult {
    try forkAndInstall(
      ObjectForkAndInstallRequest(generalObjectID: generalObjectID, worldID: worldID)
    )
  }

  /// Performs one host-authorized Using operation in a concrete world.
  ///
  /// A source package receives no InventoryStore or WorldRuntime reference.
  /// Hosts that do not expose Using mutations leave this optional operation
  /// unbound; callers then receive a stable error instead of silently
  /// mutating only an in-memory object.
  public func performUsingOperation(
    _ request: ObjectHumanUsingOperationRequest
  ) throws -> JSONValue {
    guard let usingOperation else {
      throw MikroKhorosError.runtime(
        "object.human_using_unavailable",
        "the current host does not expose a world Using operation",
        suggestions: ["open this object from a host that supports world Using"]
      )
    }
    return try usingOperation(request)
  }

  /// Performs one exact object action.  The typed action route is preferred;
  /// the legacy operation route remains a compatibility fallback so existing
  /// hosts do not need to implement two dispatch surfaces at once.
  public func performUsingAction(
    _ request: ObjectHumanUsingActionRequest
  ) throws -> JSONValue {
    if let usingActionOperation {
      return try usingActionOperation(request)
    }
    return try performUsingOperation(
      ObjectHumanUsingOperationRequest(
        operationID: request.actionID,
        worldID: request.worldID,
        payload: .object(request.values),
        objectID: request.objectID
      )
    )
  }

  /// Renders one exact object view.  View requests carry their own query and
  /// sibling values so a client cannot accidentally render a different
  /// selected object because a host reused a stale UI selection.
  public func renderUsingView(
    _ request: ObjectHumanUsingViewRequest
  ) throws -> JSONValue {
    if let usingViewOperation {
      return try usingViewOperation(request)
    }
    return try performUsingOperation(
      ObjectHumanUsingOperationRequest(
        operationID: request.viewID,
        worldID: request.worldID,
        payload: .object([
          "query": .string(request.query),
          "entered_values": .object(request.enteredValues),
        ]),
        objectID: request.objectID
      )
    )
  }

  /// Resolves bounded dynamic options for one typed management field. Hosts
  /// without a resolver keep the field editable as a free-form value; callers
  /// can use `try?` and fall back to static choices without weakening runtime
  /// validation.
  public func resolveManagementOptions(
    _ request: ObjectManagementOptionRequest
  ) throws -> [ObjectManagementOption] {
    guard let optionResolver else {
      throw MikroKhorosError.runtime(
        "object.management_options_unavailable",
        "the current host does not expose dynamic management options"
      )
    }
    // Keep every embedding bounded even when a host resolver is backed by a
    // larger registry. The object contract remains authoritative for the
    // option shape; the host boundary only limits the response size.
    return Array(try optionResolver(request).prefix(64))
  }

  public func managementOptions(
    for request: ObjectManagementOptionRequest
  ) throws -> [ObjectManagementOption] {
    try resolveManagementOptions(request)
  }

  public func performUsingOperation(
    operationID: String,
    worldID: String,
    payload: JSONValue = .null,
    objectID: String? = nil
  ) throws -> JSONValue {
    try performUsingOperation(
      ObjectHumanUsingOperationRequest(
        operationID: operationID,
        worldID: worldID,
        payload: payload,
        objectID: objectID
      )
    )
  }

  public func performUsingOperation(
    operationID: String,
    worldID: String,
    objectID: String?,
    payload: JSONValue = .null
  ) throws -> JSONValue {
    try performUsingOperation(
      ObjectHumanUsingOperationRequest(
        operationID: operationID,
        worldID: worldID,
        objectID: objectID,
        payload: payload
      )
    )
  }
}

// Short aliases keep the host contract discoverable without forcing callers
// to depend on one particular naming style.
public typealias GeneralObjectDescriptor = GeneralObjectReference
public typealias ObjectForkInstallRequest = ObjectForkAndInstallRequest
public typealias ObjectForkInstallResult = ObjectForkAndInstallResult
public typealias HumanObjectHostService = ObjectHumanHostService

public struct ManagementAction: Codable, Equatable, Sendable {
  public let id: String
  public let summary: String
  public let parameters: [String]
  /// Canonical field declarations for the action's inputs. The older
  /// `inputTypes`, `inputDefaults`, and `inputChoices` dictionaries remain
  /// available as a wire/API compatibility view, but hosts should render from
  /// this single typed list so control semantics cannot drift between CLI and
  /// Web.
  public let inputFields: [ManagementField]
  public let inputTypes: [String: ManagementFieldKind]
  public let inputDefaults: [String: JSONValue]
  public let inputChoices: [String: [String]]
  public let mutating: Bool
  public let requiredCapabilities: Set<ObjectCapability>
  public let scope: ObjectManagementScope
  public let action: DeclarativeAction
  public let result: [String: ManagementFieldKind]
  /// Optional stable host operation identity.  When present, a host must
  /// route the exact action through this id rather than inferring behavior
  /// from a label or client-specific command name.
  public let usingOperationID: String?

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case id, summary, parameters
    case inputFields = "input_fields"
    case mutating, scope, action, result
    case inputTypes = "input_types"
    case inputDefaults = "input_defaults"
    case inputChoices = "input_choices"
    case requiredCapabilities = "required_capabilities"
    case usingOperationID = "using_operation_id"
  }

  public init(
    id: String,
    summary: String = "",
    parameters: [String] = [],
    inputFields: [ManagementField] = [],
    inputTypes: [String: ManagementFieldKind] = [:],
    inputDefaults: [String: JSONValue] = [:],
    inputChoices: [String: [String]] = [:],
    mutating: Bool = false,
    requiredCapabilities: Set<ObjectCapability> = [],
    scope: ObjectManagementScope = .inventory,
    action: DeclarativeAction,
    result: [String: ManagementFieldKind] = [:],
    usingOperationID: String? = nil
  ) throws {
    try validatePackageIdentifier(id, label: "management action id")
    if !summary.isEmpty { try validatePackageLine(summary, label: "management action summary") }
    for parameter in parameters {
      try validatePackageIdentifier(parameter, label: "management action parameter")
    }
    let resolvedParameters = parameters.isEmpty ? inputFields.map(\.id) : parameters
    guard Set(resolvedParameters).count == resolvedParameters.count else {
      throw MikroKhorosError.objectPackage("management action parameters must be unique")
    }
    if let argument = action.argument, argument >= resolvedParameters.count {
      throw MikroKhorosError.objectPackage(
        "management action argument is outside the parameter list")
    }
    let parameterSet = Set(resolvedParameters)
    guard Set(inputTypes.keys).isSubset(of: parameterSet),
      Set(inputDefaults.keys).isSubset(of: parameterSet),
      Set(inputChoices.keys).isSubset(of: parameterSet),
      Set(inputFields.map(\.id)).isSubset(of: parameterSet)
    else {
      throw MikroKhorosError.objectPackage(
        "management input metadata references unknown parameters")
    }
    guard !inputTypes.values.contains(.secret), !result.values.contains(.secret) else {
      throw MikroKhorosError.objectPackage(
        "management action inputs and results cannot contain secret values"
      )
    }
    if let usingOperationID {
      try validatePackageIdentifier(usingOperationID, label: "management Using operation id")
    }
    let explicitFieldsByID = Dictionary(uniqueKeysWithValues: inputFields.map { ($0.id, $0) })
    var resolvedFields: [ManagementField] = []
    for parameter in resolvedParameters {
      if let field = explicitFieldsByID[parameter] {
        if let declaredKind = inputTypes[parameter], declaredKind != field.kind {
          throw MikroKhorosError.objectPackage(
            "management input kind disagrees with its field declaration"
          )
        }
        if let declaredDefault = inputDefaults[parameter], declaredDefault != field.defaultValue {
          throw MikroKhorosError.objectPackage(
            "management input default disagrees with its field declaration"
          )
        }
        if let declaredChoices = inputChoices[parameter], declaredChoices != field.choices {
          throw MikroKhorosError.objectPackage(
            "management input choices disagree with its field declaration"
          )
        }
        resolvedFields.append(field)
      } else {
        resolvedFields.append(
          try ManagementField(
            id: parameter,
            label: parameter,
            kind: inputTypes[parameter] ?? .text,
            defaultValue: inputDefaults[parameter],
            choices: inputChoices[parameter] ?? []
          )
        )
      }
    }
    self.id = id
    self.summary = summary
    self.parameters = resolvedParameters
    self.inputFields = resolvedFields
    self.inputTypes = Dictionary(
      uniqueKeysWithValues: resolvedFields.map { ($0.id, $0.kind) }
    )
    self.inputDefaults = Dictionary(
      uniqueKeysWithValues: resolvedFields.compactMap { field in
        field.defaultValue.map { (field.id, $0) }
      }
    )
    self.inputChoices = Dictionary(
      uniqueKeysWithValues: resolvedFields.compactMap { field in
        field.choices.isEmpty ? nil : (field.id, field.choices)
      }
    )
    self.mutating = mutating
    self.requiredCapabilities = requiredCapabilities
    self.scope = scope
    self.action = action
    self.result = result
    self.usingOperationID = usingOperationID
  }

  public init(from decoder: Decoder) throws {
    try rejectUnknownPackageKeys(
      from: decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue)),
      context: "management action"
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      id: container.decode(String.self, forKey: .id),
      summary: container.decodeIfPresent(String.self, forKey: .summary) ?? "",
      parameters: container.decodeIfPresent([String].self, forKey: .parameters) ?? [],
      inputFields: container.decodeIfPresent([ManagementField].self, forKey: .inputFields) ?? [],
      inputTypes: container.decodeIfPresent(
        [String: ManagementFieldKind].self,
        forKey: .inputTypes
      ) ?? [:],
      inputDefaults: container.decodeIfPresent(
        [String: JSONValue].self,
        forKey: .inputDefaults
      ) ?? [:],
      inputChoices: container.decodeIfPresent(
        [String: [String]].self,
        forKey: .inputChoices
      ) ?? [:],
      mutating: container.decodeIfPresent(Bool.self, forKey: .mutating) ?? false,
      requiredCapabilities: container.decodeIfPresent(
        Set<ObjectCapability>.self,
        forKey: .requiredCapabilities
      ) ?? [],
      scope: container.decodeIfPresent(ObjectManagementScope.self, forKey: .scope) ?? .inventory,
      action: container.decode(DeclarativeAction.self, forKey: .action),
      result: container.decodeIfPresent(
        [String: ManagementFieldKind].self,
        forKey: .result
      ) ?? [:],
      usingOperationID: container.decodeIfPresent(
        String.self,
        forKey: .usingOperationID
      )
    )
  }

  /// Resolves every input from persisted values and (optionally) an inherited
  /// General value. The returned order is the action's declared parameter
  /// order, which is the same order a guided CLI should ask and a Web form
  /// should display.
  public func resolvedInputFields(
    storedValues: [String: JSONValue] = [:],
    inheritedValues: [String: JSONValue] = [:]
  ) -> [ResolvedManagementField] {
    inputFields.map { field in
      field.resolved(
        storedValue: storedValues[field.id],
        inheritedValue: inheritedValues[field.id],
        hasStoredValue: storedValues[field.id] != nil
      )
    }
  }

}

/// Semantic regions let one object describe a rich human surface once.  A
/// client may render these as columns, a split view, or a guided console; the
/// object never needs to know whether it is being rendered by CLI or Web.
public enum ManagementRegionRole: String, Codable, CaseIterable, Sendable {
  case context
  case navigation
  case collection
  case detail
  case composer
}

public struct ManagementRegion: Codable, Equatable, Sendable {
  public let id: String
  public let role: ManagementRegionRole
  public let viewID: String?
  public let actionID: String?

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case id, role
    case viewID = "view_id"
    case actionID = "action_id"
  }

  public init(
    id: String,
    role: ManagementRegionRole,
    viewID: String? = nil,
    actionID: String? = nil
  ) {
    self.id = id
    self.role = role
    self.viewID = viewID
    self.actionID = actionID
  }

  public init(from decoder: Decoder) throws {
    try rejectUnknownPackageKeys(
      from: decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue)),
      context: "management presentation region"
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let id = try container.decode(String.self, forKey: .id)
    try validatePackageIdentifier(id, label: "management presentation region id")
    let viewID = try container.decodeIfPresent(String.self, forKey: .viewID)
    if let viewID {
      try validatePackageIdentifier(viewID, label: "management presentation view id")
    }
    let actionID = try container.decodeIfPresent(String.self, forKey: .actionID)
    if let actionID {
      try validatePackageIdentifier(actionID, label: "management presentation action id")
    }
    self.init(
      id: id,
      role: try container.decode(ManagementRegionRole.self, forKey: .role),
      viewID: viewID,
      actionID: actionID
    )
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(id, forKey: .id)
    try container.encode(role, forKey: .role)
    try container.encodeIfPresent(viewID, forKey: .viewID)
    try container.encodeIfPresent(actionID, forKey: .actionID)
  }
}

public struct ManagementPresentation: Codable, Equatable, Sendable {
  public let regions: [ManagementRegion]

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case regions
  }

  public init(regions: [ManagementRegion] = []) throws {
    guard regions.count <= 8 else {
      throw MikroKhorosError.objectPackage(
        "management presentation cannot declare more than eight regions"
      )
    }
    guard Set(regions.map(\.id)).count == regions.count else {
      throw MikroKhorosError.objectPackage("management presentation region ids must be unique")
    }
    guard Set(regions.map(\.role)).count == regions.count else {
      throw MikroKhorosError.objectPackage(
        "management presentation may declare each region role only once"
      )
    }
    for region in regions {
      try validatePackageIdentifier(region.id, label: "management presentation region id")
      guard region.viewID != nil || region.actionID != nil else {
        throw MikroKhorosError.objectPackage(
          "each management presentation region must bind a view or action"
        )
      }
      if let viewID = region.viewID {
        try validatePackageIdentifier(viewID, label: "management presentation view id")
      }
      if let actionID = region.actionID {
        try validatePackageIdentifier(actionID, label: "management presentation action id")
      }
    }
    self.regions = regions
  }

  public init(from decoder: Decoder) throws {
    try rejectUnknownPackageKeys(
      from: decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue)),
      context: "management presentation"
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(regions: container.decode([ManagementRegion].self, forKey: .regions))
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(regions, forKey: .regions)
  }
}

/// A structured result schema for views such as an agent list, thread list,
/// or conversation transcript.  It is optional so old flat result contracts
/// and their encoded bytes remain untouched.
public indirect enum ManagementValueSchema: Codable, Equatable, Sendable {
  case scalar(ManagementFieldKind)
  case object([String: ManagementValueSchema])
  case array(ManagementValueSchema)

  private enum CodingKeys: String, CodingKey {
    case type, kind, fields, element
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    switch try container.decode(String.self, forKey: .type) {
    case "scalar":
      self = .scalar(try container.decode(ManagementFieldKind.self, forKey: .kind))
    case "object":
      let fields = try container.decode([String: ManagementValueSchema].self, forKey: .fields)
      guard fields.keys.allSatisfy({ !$0.isEmpty && $0.count <= 128 }) else {
        throw MikroKhorosError.objectPackage("management result schema field ids are invalid")
      }
      self = .object(fields)
    case "array":
      self = .array(try container.decode(ManagementValueSchema.self, forKey: .element))
    default:
      throw MikroKhorosError.objectPackage("unknown management result schema type")
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .scalar(let kind):
      try container.encode("scalar", forKey: .type)
      try container.encode(kind, forKey: .kind)
    case .object(let fields):
      try container.encode("object", forKey: .type)
      try container.encode(fields, forKey: .fields)
    case .array(let element):
      try container.encode("array", forKey: .type)
      try container.encode(element, forKey: .element)
    }
  }

  public var containsSecret: Bool {
    switch self {
    case .scalar(let kind): return kind == .secret
    case .object(let fields): return fields.values.contains(where: \.containsSecret)
    case .array(let element): return element.containsSecret
    }
  }
}

public struct ManagementView: Codable, Equatable, Sendable {
  public let id: String
  public let summary: String
  public let source: String
  public let scope: ObjectManagementScope
  public let result: [String: ManagementFieldKind]
  public let resultSchema: ManagementValueSchema?

  public var worldObjectScope: Bool { scope.acceptsWorld }

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case id, summary, source, scope, result
    case worldObjectScope = "world_object_scope"
    case resultSchema = "result_schema"
  }

  public init(
    id: String,
    summary: String = "",
    source: String = "summary",
    worldObjectScope: Bool = false,
    scope: ObjectManagementScope? = nil,
    result: [String: ManagementFieldKind] = [:],
    resultSchema: ManagementValueSchema? = nil
  ) throws {
    try validatePackageIdentifier(id, label: "management view id")
    if !summary.isEmpty { try validatePackageLine(summary, label: "management view summary") }
    guard ["summary", "configuration", "state"].contains(source) else {
      throw MikroKhorosError.objectPackage(
        "management view source must be summary, configuration, or state")
    }
    guard !result.values.contains(.secret) else {
      throw MikroKhorosError.objectPackage("management view results cannot contain secret values")
    }
    guard resultSchema?.containsSecret != true else {
      throw MikroKhorosError.objectPackage(
        "management view result schemas cannot contain secret values"
      )
    }
    self.id = id
    self.summary = summary
    self.source = source
    self.scope = scope ?? (worldObjectScope ? .both : .inventory)
    self.result = result
    self.resultSchema = resultSchema
  }

  public init(from decoder: Decoder) throws {
    try rejectUnknownPackageKeys(
      from: decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue)),
      context: "management view"
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      id: container.decode(String.self, forKey: .id),
      summary: container.decodeIfPresent(String.self, forKey: .summary) ?? "",
      source: container.decodeIfPresent(String.self, forKey: .source) ?? "summary",
      worldObjectScope: container.decodeIfPresent(
        Bool.self,
        forKey: .worldObjectScope
      ) ?? false,
      scope: container.decodeIfPresent(ObjectManagementScope.self, forKey: .scope),
      result: container.decodeIfPresent(
        [String: ManagementFieldKind].self,
        forKey: .result
      ) ?? [:],
      resultSchema: container.decodeIfPresent(
        ManagementValueSchema.self,
        forKey: .resultSchema
      )
    )
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(id, forKey: .id)
    try container.encode(summary, forKey: .summary)
    try container.encode(source, forKey: .source)
    try container.encode(scope, forKey: .scope)
    try container.encode(result, forKey: .result)
    try container.encodeIfPresent(resultSchema, forKey: .resultSchema)
  }
}

public struct ObjectNotificationDefinition: Codable, Equatable, Sendable {
  public let type: String
  public let summary: String
  public let maximumTitleCharacters: Int
  public let maximumBodyCharacters: Int
  public let maximumPayloadBytes: Int?
  public let payload: [String: ManagementFieldKind]

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case type, summary, payload
    case maximumTitleCharacters = "maximum_title_characters"
    case maximumBodyCharacters = "maximum_body_characters"
    case maximumPayloadBytes = "maximum_payload_bytes"
  }

  public init(
    type: String,
    summary: String = "",
    maximumTitleCharacters: Int = 256,
    maximumBodyCharacters: Int = 4_096,
    maximumPayloadBytes: Int? = nil,
    payload: [String: ManagementFieldKind] = [:]
  ) throws {
    try validatePackageIdentifier(type, label: "notification type")
    if !summary.isEmpty { try validatePackageLine(summary, label: "notification summary") }
    guard maximumTitleCharacters > 0, maximumBodyCharacters > 0,
      maximumPayloadBytes == nil || maximumPayloadBytes! > 0
    else { throw MikroKhorosError.objectPackage("notification limits must be positive") }
    guard !payload.values.contains(.secret) else {
      throw MikroKhorosError.objectPackage("notification payloads cannot contain secret values")
    }
    self.type = type
    self.summary = summary
    self.maximumTitleCharacters = maximumTitleCharacters
    self.maximumBodyCharacters = maximumBodyCharacters
    self.maximumPayloadBytes = maximumPayloadBytes
    self.payload = payload
  }

  public init(from decoder: Decoder) throws {
    try rejectUnknownPackageKeys(
      from: decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue)),
      context: "notification definition"
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      type: container.decode(String.self, forKey: .type),
      summary: container.decodeIfPresent(String.self, forKey: .summary) ?? "",
      maximumTitleCharacters: container.decodeIfPresent(
        Int.self,
        forKey: .maximumTitleCharacters
      ) ?? 256,
      maximumBodyCharacters: container.decodeIfPresent(
        Int.self,
        forKey: .maximumBodyCharacters
      ) ?? 4_096,
      maximumPayloadBytes: container.decodeIfPresent(
        Int.self,
        forKey: .maximumPayloadBytes
      ),
      payload: container.decodeIfPresent(
        [String: ManagementFieldKind].self,
        forKey: .payload
      ) ?? [:]
    )
  }
}

/// Compatibility name for packages and hosts that still use the old human
/// report terminology. The canonical SDK name and encoded interface key are
/// now `ObjectNotificationDefinition` / `notifications`.
public typealias ObjectReportDefinition = ObjectNotificationDefinition

public struct ObjectManagementInterface: Codable, Equatable, Sendable {
  public let fields: [ManagementField]
  public let actions: [ManagementAction]
  public let views: [ManagementView]
  public let notifications: [ObjectNotificationDefinition]
  public let presentation: ManagementPresentation?

  /// Keeps an exact legacy Marketplace manifest byte-compatible when it is
  /// decoded and written back. Newly-created/current interfaces use the
  /// canonical `notifications` key.
  private let legacyReportsEncoding: Bool

  /// Compatibility accessor. New hosts should read `notifications`.
  public var reports: [ObjectNotificationDefinition] { notifications }

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case fields, actions, views, notifications, reports, presentation
  }

  public init(
    fields: [ManagementField] = [],
    actions: [ManagementAction] = [],
    views: [ManagementView] = [],
    notifications: [ObjectNotificationDefinition] = [],
    reports: [ObjectNotificationDefinition] = [],
    legacyReportsEncoding: Bool = false,
    presentation: ManagementPresentation? = nil
  ) throws {
    guard Set(fields.map(\.id)).count == fields.count else {
      throw MikroKhorosError.objectPackage("management field ids must be unique")
    }
    guard Set(actions.map(\.id)).count == actions.count else {
      throw MikroKhorosError.objectPackage("management action ids must be unique")
    }
    guard Set(views.map(\.id)).count == views.count else {
      throw MikroKhorosError.objectPackage("management view ids must be unique")
    }
    let resolvedNotifications = notifications + reports
    guard Set(resolvedNotifications.map(\.type)).count == resolvedNotifications.count else {
      throw MikroKhorosError.objectPackage("notification types must be unique")
    }
    if let presentation {
      let actionIDs = Set(actions.map(\.id))
      let viewIDs = Set(views.map(\.id))
      for region in presentation.regions {
        if let viewID = region.viewID, !viewIDs.contains(viewID) {
          throw MikroKhorosError.objectPackage(
            "management presentation references an unknown view"
          )
        }
        if let actionID = region.actionID, !actionIDs.contains(actionID) {
          throw MikroKhorosError.objectPackage(
            "management presentation references an unknown action"
          )
        }
      }
    }
    self.fields = fields
    self.actions = actions
    self.views = views
    self.notifications = resolvedNotifications
    self.presentation = presentation
    self.legacyReportsEncoding = legacyReportsEncoding
  }

  public static let empty = try! ObjectManagementInterface()

  public init(from decoder: Decoder) throws {
    try rejectUnknownPackageKeys(
      from: decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue)),
      context: "management interface"
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let hasCanonicalNotifications = container.contains(.notifications)
    let hasLegacyReports = container.contains(.reports)
    guard !(hasCanonicalNotifications && hasLegacyReports) else {
      throw MikroKhorosError.objectPackage(
        "management interface cannot contain both notifications and reports"
      )
    }
    try self.init(
      fields: container.decodeIfPresent([ManagementField].self, forKey: .fields) ?? [],
      actions: container.decodeIfPresent([ManagementAction].self, forKey: .actions) ?? [],
      views: container.decodeIfPresent([ManagementView].self, forKey: .views) ?? [],
      notifications: container.decodeIfPresent(
        [ObjectNotificationDefinition].self,
        forKey: .notifications
      ) ?? [],
      reports: hasCanonicalNotifications
        ? []
        : (try container.decodeIfPresent(
          [ObjectNotificationDefinition].self,
          forKey: .reports
        ) ?? []),
      legacyReportsEncoding: hasLegacyReports,
      presentation: container.decodeIfPresent(
        ManagementPresentation.self,
        forKey: .presentation
      )
    )
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(fields, forKey: .fields)
    try container.encode(actions, forKey: .actions)
    try container.encode(views, forKey: .views)
    // Current packages use the canonical key. The exact trusted legacy
    // Marketplace manifest opts into `reports` so its pinned bytes remain
    // reproducible; decoded legacy interfaces retain that choice.
    try container.encode(
      notifications,
      forKey: legacyReportsEncoding ? .reports : .notifications
    )
    // Omit the optional presentation for old interfaces.  In particular, the
    // exact retained Marketplace 1.0 manifest must not acquire a new key.
    try container.encodeIfPresent(presentation, forKey: .presentation)
  }
}

public struct DeclarativeObjectDefinition: Codable, Equatable, Sendable {
  public let type: String
  public let name: String
  public let summary: String
  public let publicData: [String: JSONValue]
  public let state: [String: JSONValue]
  public let durability: Int?
  public let container: Bool
  public let invocationAccess: InvocationAccess
  public let functions: [String: DeclarativeFunctionDefinition]

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case type, name, summary, state, durability, container, functions
    case publicData = "public"
    case invocationAccess = "invocation_access"
  }

  public init(
    type: String,
    name: String,
    summary: String = "",
    publicData: [String: JSONValue] = [:],
    state: [String: JSONValue] = [:],
    durability: Int? = nil,
    container: Bool = false,
    invocationAccess: InvocationAccess = .held,
    functions: [String: DeclarativeFunctionDefinition] = [:]
  ) throws {
    guard type.hasSuffix(".object"), !type.contains(where: { $0.isWhitespace }), type.count <= 128
    else { throw MikroKhorosError.objectPackage("object type must be one token ending in .object") }
    try validatePackageLine(name, label: "object name", limit: 128)
    if !summary.isEmpty { try validatePackageLine(summary, label: "object summary") }
    guard durability == nil || durability! >= 0 else {
      throw MikroKhorosError.objectPackage("object durability must be non-negative")
    }
    for (id, function) in functions {
      try validatePackageIdentifier(id, label: "object function id")
      guard function.durabilityCost == 0 || durability != nil else {
        throw MikroKhorosError.objectPackage(
          "durability-consuming functions require object durability")
      }
    }
    self.type = type
    self.name = name
    self.summary = summary
    self.publicData = publicData
    self.state = state
    self.durability = durability
    self.container = container
    self.invocationAccess = invocationAccess
    self.functions = functions
  }

  public init(from decoder: Decoder) throws {
    try rejectUnknownPackageKeys(
      from: decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue)),
      context: "object definition"
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      type: container.decode(String.self, forKey: .type),
      name: container.decode(String.self, forKey: .name),
      summary: container.decodeIfPresent(String.self, forKey: .summary) ?? "",
      publicData: container.decodeIfPresent([String: JSONValue].self, forKey: .publicData) ?? [:],
      state: container.decodeIfPresent([String: JSONValue].self, forKey: .state) ?? [:],
      durability: container.decodeIfPresent(Int.self, forKey: .durability),
      container: container.decodeIfPresent(Bool.self, forKey: .container) ?? false,
      invocationAccess: container.decodeIfPresent(
        InvocationAccess.self,
        forKey: .invocationAccess
      ) ?? .held,
      functions: container.decodeIfPresent(
        [String: DeclarativeFunctionDefinition].self,
        forKey: .functions
      ) ?? [:]
    )
  }
}

/// One package-owned object placed inside the root object or another owned object.
/// The graph is flat in the manifest so it can be validated before any runtime
/// object is created.
public struct DeclarativeOwnedObjectDefinition: Codable, Equatable, Sendable {
  public let id: String
  public let parent: String
  public let coordinate: Coordinate
  public let object: DeclarativeObjectDefinition

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case id, parent, coordinate, object
  }

  public init(
    id: String,
    parent: String = "root",
    coordinate: Coordinate = .origin,
    object: DeclarativeObjectDefinition
  ) throws {
    try validatePackageIdentifier(id, label: "owned object id")
    guard id != "root" else {
      throw MikroKhorosError.objectPackage("owned object id root is reserved")
    }
    try validatePackageIdentifier(parent, label: "owned object parent")
    self.id = id
    self.parent = parent
    self.coordinate = coordinate
    self.object = object
  }

  public init(from decoder: Decoder) throws {
    try rejectUnknownPackageKeys(
      from: decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue)),
      context: "owned object"
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      id: container.decode(String.self, forKey: .id),
      parent: container.decodeIfPresent(String.self, forKey: .parent) ?? "root",
      coordinate: container.decodeIfPresent(Coordinate.self, forKey: .coordinate) ?? .origin,
      object: container.decode(DeclarativeObjectDefinition.self, forKey: .object)
    )
  }
}

public struct ObjectPackageManifest: Codable, Equatable, Sendable {
  public static let currentSchemaVersion = 2

  public let schema: Int
  public let id: String
  public let version: String
  public let displayName: String
  public let runtime: ObjectPackageRuntime
  public let requestedCapabilities: Set<ObjectCapability>
  public let installation: PackageInstallationPolicy
  public let object: DeclarativeObjectDefinition
  public let ownedObjects: [DeclarativeOwnedObjectDefinition]
  public let management: ObjectManagementInterface

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case schema, id, version, runtime, installation, object, management
    case displayName = "display_name"
    case requestedCapabilities = "requested_capabilities"
    case ownedObjects = "owned_objects"
  }

  public init(
    schema: Int = currentSchemaVersion,
    id: String,
    version: String,
    displayName: String,
    runtime: ObjectPackageRuntime = .declarative,
    requestedCapabilities: Set<ObjectCapability> = [],
    installation: PackageInstallationPolicy = PackageInstallationPolicy(),
    object: DeclarativeObjectDefinition,
    ownedObjects: [DeclarativeOwnedObjectDefinition] = [],
    management: ObjectManagementInterface = .empty
  ) throws {
    guard schema == 1 || schema == Self.currentSchemaVersion else {
      throw MikroKhorosError.objectPackage("unsupported object package schema")
    }
    try validatePackageIdentifier(id, label: "object package id")
    try Self.validateSemanticVersion(version)
    try validatePackageLine(displayName, label: "object package display name", limit: 128)
    let definitions = [object] + ownedObjects.map(\.object)
    guard
      definitions.flatMap({ $0.functions.values }).allSatisfy({
        $0.requiredCapabilities.isSubset(of: requestedCapabilities)
      })
    else {
      throw MikroKhorosError.objectPackage("object function requires an unrequested capability")
    }
    guard
      management.actions.allSatisfy({
        $0.requiredCapabilities.isSubset(of: requestedCapabilities)
      })
    else {
      throw MikroKhorosError.objectPackage("management action requires an unrequested capability")
    }
    try Self.validateOwnedObjects(root: object, ownedObjects: ownedObjects)
    let notificationTypes = Set(management.notifications.map(\.type))
    guard
      definitions.flatMap({ $0.functions.values }).allSatisfy({ function in
        !function.action.kind.isNotification
          || function.action.key.map(notificationTypes.contains) == true
      })
    else {
      throw MikroKhorosError.objectPackage("object function emits an undeclared notification type")
    }
    guard management.actions.allSatisfy({ !$0.action.kind.isNotification }) else {
      throw MikroKhorosError.objectPackage(
        "management actions cannot emit world-object notifications"
      )
    }
    self.schema = Self.currentSchemaVersion
    self.id = id
    self.version = version
    self.displayName = displayName
    self.runtime = runtime
    self.requestedCapabilities = requestedCapabilities
    self.installation = installation
    self.object = object
    self.ownedObjects = ownedObjects
    self.management = management
  }

  public init(from decoder: Decoder) throws {
    try rejectUnknownPackageKeys(
      from: decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue)),
      context: "object package"
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      schema: container.decode(Int.self, forKey: .schema),
      id: container.decode(String.self, forKey: .id),
      version: container.decode(String.self, forKey: .version),
      displayName: container.decode(String.self, forKey: .displayName),
      runtime: container.decode(ObjectPackageRuntime.self, forKey: .runtime),
      requestedCapabilities: container.decodeIfPresent(
        Set<ObjectCapability>.self,
        forKey: .requestedCapabilities
      ) ?? [],
      installation: container.decode(PackageInstallationPolicy.self, forKey: .installation),
      object: container.decode(DeclarativeObjectDefinition.self, forKey: .object),
      ownedObjects: container.decodeIfPresent(
        [DeclarativeOwnedObjectDefinition].self,
        forKey: .ownedObjects
      ) ?? [],
      management: container.decodeIfPresent(
        ObjectManagementInterface.self,
        forKey: .management
      ) ?? .empty
    )
  }

  public func validateRuntimeAvailability() throws {
    guard runtime == .declarative else {
      throw MikroKhorosError.runtime(
        "object_package.runtime_unavailable",
        "this object package runtime is not available in the installed CLI",
        details: ["runtime": runtime.rawValue],
        suggestions: ["install a declarative package or use a host that registers this runtime"]
      )
    }
  }

  private static func validateSemanticVersion(_ value: String) throws {
    _ = try ObjectPackageSemanticVersion(value)
  }

  private static func validateOwnedObjects(
    root: DeclarativeObjectDefinition,
    ownedObjects: [DeclarativeOwnedObjectDefinition]
  ) throws {
    let grouped = Dictionary(grouping: ownedObjects, by: \.id)
    guard grouped.values.allSatisfy({ $0.count == 1 }) else {
      throw MikroKhorosError.objectPackage("owned object ids must be unique")
    }
    let byID = grouped.mapValues { $0[0] }
    for owned in ownedObjects {
      guard owned.parent == "root" || byID[owned.parent] != nil else {
        throw MikroKhorosError.objectPackage("owned object references an unknown parent")
      }
      let parentDefinition = owned.parent == "root" ? root : byID[owned.parent]!.object
      guard parentDefinition.container else {
        throw MikroKhorosError.objectPackage("owned object parent must have container capability")
      }
    }
    let occupied = Dictionary(grouping: ownedObjects) { "\($0.parent)@\($0.coordinate)" }
    guard occupied.values.allSatisfy({ $0.count == 1 }) else {
      throw MikroKhorosError.objectPackage("owned objects cannot share a parent coordinate")
    }
    for owned in ownedObjects {
      var seen = Set([owned.id])
      var parent = owned.parent
      while parent != "root" {
        guard !seen.contains(parent), let next = byID[parent] else {
          throw MikroKhorosError.objectPackage("owned object graph contains a cycle")
        }
        seen.insert(parent)
        parent = next.parent
      }
    }
  }
}

public struct WorldTemplateComponentLineage: Codable, Equatable, Sendable {
  public let templateID: String
  public let templateVersion: String
  public let applicationID: String
  public let componentKey: String

  public init(
    templateID: String,
    templateVersion: String,
    applicationID: String,
    componentKey: String
  ) {
    self.templateID = templateID
    self.templateVersion = templateVersion
    self.applicationID = applicationID
    self.componentKey = componentKey
  }
}

/// Why a concrete object was materialized.  The associated values keep the
/// authority-bearing identity with the reason instead of asking a client to
/// infer it from a display label or a package id.
public enum MaterializationReason: Equatable, Sendable {
  case deployment
  case humanInstall
  case explicitDuplicate
  case agentProvisioning(agentID: String, role: String)
  case template(templateID: String, nodeID: String)
  case restock(ruleID: String)
  case objectOperation(parentObjectID: String, actionID: String)
  case legacyMigration
}

extension MaterializationReason: Codable {
  private enum CodingKeys: String, CodingKey {
    case kind
    case agentID = "agent_id"
    case role
    case templateID = "template_id"
    case nodeID = "node_id"
    case ruleID = "rule_id"
    case parentObjectID = "parent_object_id"
    case actionID = "action_id"
  }

  private enum Kind: String, Codable {
    case deployment
    case humanInstall = "human_install"
    case explicitDuplicate = "explicit_duplicate"
    case agentProvisioning = "agent_provisioning"
    case template
    case restock
    case objectOperation = "object_operation"
    case legacyMigration = "legacy_migration"
  }

  public init(from decoder: Decoder) throws {
    // A single string is accepted as a compact forward-compatible form for
    // reasons without associated identity. New encoders always use the
    // keyed form below so associated values cannot be lost.
    if let single = try? decoder.singleValueContainer(),
      let raw = try? single.decode(String.self),
      let kind = Kind(rawValue: raw)
    {
      switch kind {
      case .deployment: self = .deployment
      case .humanInstall: self = .humanInstall
      case .explicitDuplicate: self = .explicitDuplicate
      case .legacyMigration: self = .legacyMigration
      case .agentProvisioning, .template, .restock, .objectOperation:
        throw DecodingError.dataCorrupted(
          .init(
            codingPath: decoder.codingPath,
            debugDescription: "materialization reason needs identity fields"
          )
        )
      }
      return
    }
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let kind = try container.decode(Kind.self, forKey: .kind)
    switch kind {
    case .deployment: self = .deployment
    case .humanInstall: self = .humanInstall
    case .explicitDuplicate: self = .explicitDuplicate
    case .legacyMigration: self = .legacyMigration
    case .agentProvisioning:
      self = .agentProvisioning(
        agentID: try container.decode(String.self, forKey: .agentID),
        role: try container.decode(String.self, forKey: .role)
      )
    case .template:
      self = .template(
        templateID: try container.decode(String.self, forKey: .templateID),
        nodeID: try container.decode(String.self, forKey: .nodeID)
      )
    case .restock:
      self = .restock(ruleID: try container.decode(String.self, forKey: .ruleID))
    case .objectOperation:
      self = .objectOperation(
        parentObjectID: try container.decode(String.self, forKey: .parentObjectID),
        actionID: try container.decode(String.self, forKey: .actionID)
      )
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .deployment:
      try container.encode(Kind.deployment, forKey: .kind)
    case .humanInstall:
      try container.encode(Kind.humanInstall, forKey: .kind)
    case .explicitDuplicate:
      try container.encode(Kind.explicitDuplicate, forKey: .kind)
    case .agentProvisioning(let agentID, let role):
      try container.encode(Kind.agentProvisioning, forKey: .kind)
      try container.encode(agentID, forKey: .agentID)
      try container.encode(role, forKey: .role)
    case .template(let templateID, let nodeID):
      try container.encode(Kind.template, forKey: .kind)
      try container.encode(templateID, forKey: .templateID)
      try container.encode(nodeID, forKey: .nodeID)
    case .restock(let ruleID):
      try container.encode(Kind.restock, forKey: .kind)
      try container.encode(ruleID, forKey: .ruleID)
    case .objectOperation(let parentObjectID, let actionID):
      try container.encode(Kind.objectOperation, forKey: .kind)
      try container.encode(parentObjectID, forKey: .parentObjectID)
      try container.encode(actionID, forKey: .actionID)
    case .legacyMigration:
      try container.encode(Kind.legacyMigration, forKey: .kind)
    }
  }
}

/// Stable identity of a node inside a package definition graph.  `root` is
/// the compatibility default for lineages written before owned-node identity
/// was persisted.
public struct ObjectDefinitionNodeIdentity: Codable, Equatable, Sendable {
  public let definitionID: String
  public let nodeKey: String

  public init(definitionID: String, nodeKey: String = "root") {
    self.definitionID = definitionID
    self.nodeKey = nodeKey.isEmpty ? "root" : nodeKey
  }
}

/// Typed provenance for how an object source was made available.  This is
/// descriptive lineage data; authority still comes from the host's validated
/// Inventory/World records and exact object id.
public enum ObjectProvisioningScope: String, Codable, CaseIterable, Sendable {
  case inventoryGeneral = "inventory_general"
  case worldFork = "world_fork"
  case worldDirect = "world_direct"
  case template
  case agentGenesis = "agent_genesis"
  case restockRule = "restock_rule"
  case humanInstall = "human_install"
}

public struct ObjectProvisioningMetadata: Codable, Equatable, Sendable {
  public let scope: ObjectProvisioningScope
  public let sourceObjectID: String?
  public let sourceWorldID: String?
  public let operationID: String?

  public init(
    scope: ObjectProvisioningScope,
    sourceObjectID: String? = nil,
    sourceWorldID: String? = nil,
    operationID: String? = nil
  ) {
    self.scope = scope
    self.sourceObjectID = sourceObjectID
    self.sourceWorldID = sourceWorldID
    self.operationID = operationID
  }
}

public typealias ObjectDefinitionNode = ObjectDefinitionNodeIdentity
public typealias ObjectProvisioningInfo = ObjectProvisioningMetadata

public struct ObjectLineage: Codable, Equatable, Sendable {
  public let packageID: String
  public let packageVersion: String
  public let packageHash: String
  public let inventoryObjectID: String
  public let inventoryRevision: Int
  public let deploymentID: String
  public let restockRuleID: String?
  public let worldTemplate: WorldTemplateComponentLineage?
  public let definitionID: String
  public let definitionNodeKey: String
  public let materializationOperationID: String
  public let materializationReason: MaterializationReason
  public let provisioning: ObjectProvisioningMetadata?

  public var definitionNode: ObjectDefinitionNodeIdentity {
    ObjectDefinitionNodeIdentity(definitionID: definitionID, nodeKey: definitionNodeKey)
  }

  public init(
    packageID: String,
    packageVersion: String,
    packageHash: String,
    inventoryObjectID: String,
    inventoryRevision: Int,
    deploymentID: String,
    restockRuleID: String? = nil,
    worldTemplate: WorldTemplateComponentLineage? = nil,
    definitionID: String? = nil,
    definitionNodeKey: String = "root",
    materializationOperationID: String? = nil,
    materializationReason: MaterializationReason? = nil,
    provisioning: ObjectProvisioningMetadata? = nil
  ) {
    self.packageID = packageID
    self.packageVersion = packageVersion
    self.packageHash = packageHash
    self.inventoryObjectID = inventoryObjectID
    self.inventoryRevision = inventoryRevision
    self.deploymentID = deploymentID
    self.restockRuleID = restockRuleID
    self.worldTemplate = worldTemplate
    self.definitionID = definitionID ?? packageID
    self.definitionNodeKey = definitionNodeKey.isEmpty ? "root" : definitionNodeKey
    self.materializationOperationID = materializationOperationID ?? deploymentID
    if let materializationReason {
      self.materializationReason = materializationReason
    } else if let worldTemplate {
      self.materializationReason = .template(
        templateID: worldTemplate.templateID,
        nodeID: worldTemplate.componentKey
      )
    } else if let restockRuleID {
      self.materializationReason = .restock(ruleID: restockRuleID)
    } else {
      self.materializationReason = .deployment
    }
    self.provisioning = provisioning
  }

  private enum CodingKeys: String, CodingKey {
    case packageID
    case packageVersion
    case packageHash
    case inventoryObjectID
    case inventoryRevision
    case deploymentID
    case restockRuleID
    case worldTemplate
    case definitionID
    case definitionNodeKey
    case materializationOperationID
    case materializationReason
    case provisioning
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      packageID: container.decode(String.self, forKey: .packageID),
      packageVersion: container.decode(String.self, forKey: .packageVersion),
      packageHash: container.decode(String.self, forKey: .packageHash),
      inventoryObjectID: container.decode(String.self, forKey: .inventoryObjectID),
      inventoryRevision: container.decode(Int.self, forKey: .inventoryRevision),
      deploymentID: container.decode(String.self, forKey: .deploymentID),
      restockRuleID: container.decodeIfPresent(String.self, forKey: .restockRuleID),
      worldTemplate: container.decodeIfPresent(
        WorldTemplateComponentLineage.self,
        forKey: .worldTemplate
      ),
      definitionID: container.decodeIfPresent(String.self, forKey: .definitionID),
      definitionNodeKey: container.decodeIfPresent(
        String.self,
        forKey: .definitionNodeKey
      ) ?? "root",
      materializationOperationID: container.decodeIfPresent(
        String.self,
        forKey: .materializationOperationID
      ),
      materializationReason: container.decodeIfPresent(
        MaterializationReason.self,
        forKey: .materializationReason
      ),
      provisioning: container.decodeIfPresent(
        ObjectProvisioningMetadata.self,
        forKey: .provisioning
      )
    )
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(packageID, forKey: .packageID)
    try container.encode(packageVersion, forKey: .packageVersion)
    try container.encode(packageHash, forKey: .packageHash)
    try container.encode(inventoryObjectID, forKey: .inventoryObjectID)
    try container.encode(inventoryRevision, forKey: .inventoryRevision)
    try container.encode(deploymentID, forKey: .deploymentID)
    try container.encodeIfPresent(restockRuleID, forKey: .restockRuleID)
    try container.encodeIfPresent(worldTemplate, forKey: .worldTemplate)
    try container.encode(definitionID, forKey: .definitionID)
    try container.encode(definitionNodeKey, forKey: .definitionNodeKey)
    try container.encode(materializationOperationID, forKey: .materializationOperationID)
    try container.encode(materializationReason, forKey: .materializationReason)
    try container.encodeIfPresent(provisioning, forKey: .provisioning)
  }
}

public struct ObjectInvocationIdentity: Equatable, Sendable {
  public let rootInvocationID: String
  public let currentInvocationID: String
  public let targetObjectID: String
  public let callingObjectID: String?
  public let originalAgentID: String
  public let worldID: String
  public let callDepth: Int
  public let lineage: ObjectLineage?

  public var invocationID: String { currentInvocationID }
  public var objectID: String { targetObjectID }
  public var agentID: String { originalAgentID }

  public init(
    invocationID: String = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
    objectID: String,
    agentID: String,
    worldID: String,
    lineage: ObjectLineage? = nil
  ) {
    self.rootInvocationID = invocationID
    self.currentInvocationID = invocationID
    self.targetObjectID = objectID
    self.callingObjectID = nil
    self.originalAgentID = agentID
    self.worldID = worldID
    self.callDepth = 0
    self.lineage = lineage
  }

  public init(
    rootInvocationID: String,
    currentInvocationID: String,
    targetObjectID: String,
    callingObjectID: String?,
    originalAgentID: String,
    worldID: String,
    callDepth: Int,
    lineage: ObjectLineage?
  ) {
    self.rootInvocationID = rootInvocationID
    self.currentInvocationID = currentInvocationID
    self.targetObjectID = targetObjectID
    self.callingObjectID = callingObjectID
    self.originalAgentID = originalAgentID
    self.worldID = worldID
    self.callDepth = callDepth
    self.lineage = lineage
  }
}

public struct ObjectRelativeInspection: Equatable, Sendable {
  public let objectID: String
  public let type: String
  public let name: String
  public let coordinate: Coordinate
  public let functions: [String]

  public init(
    objectID: String,
    type: String,
    name: String,
    coordinate: Coordinate,
    functions: [String]
  ) {
    self.objectID = objectID
    self.type = type
    self.name = name
    self.coordinate = coordinate
    self.functions = functions
  }
}

public struct ObjectCapabilityBroker: Sendable {
  public let granted: Set<ObjectCapability>

  public init(granted: Set<ObjectCapability>) { self.granted = granted }

  public func require(_ capability: ObjectCapability) throws {
    guard granted.contains(capability) else {
      throw MikroKhorosError.runtime(
        "object.capability_denied",
        "the concrete object does not have the required capability",
        details: ["capability": capability.rawValue]
      )
    }
  }
}

public struct AgentObjectContext: Sendable {
  public let identity: ObjectInvocationIdentity
  public let capabilities: ObjectCapabilityBroker
  public let state: ObjectBoundedStateService?
  public let worldRead: ObjectWorldReadService?
  public let worldWrite: ObjectWorldWriteService?
  public let worldSystem: ObjectWorldSystemService?
  public let network: ObjectNetworkClient?
  public let userFolders: ObjectUserFolderService?
  public let notifications: (any ObjectNotificationEmitter)?

  /// Compatibility accessor for pre-notification object implementations.
  public var reports: (any ObjectNotificationEmitter)? { notifications }

  public init(
    identity: ObjectInvocationIdentity,
    capabilities: ObjectCapabilityBroker,
    state: ObjectBoundedStateService? = nil,
    worldRead: ObjectWorldReadService? = nil,
    worldWrite: ObjectWorldWriteService? = nil,
    worldSystem: ObjectWorldSystemService? = nil,
    network: ObjectNetworkClient? = nil,
    userFolders: ObjectUserFolderService? = nil,
    notifications: (any ObjectNotificationEmitter)? = nil,
    reports: (any ObjectNotificationEmitter)? = nil
  ) {
    self.identity = identity
    self.capabilities = capabilities
    self.state = state
    self.worldRead = worldRead
    self.worldWrite = worldWrite
    self.worldSystem = worldSystem
    self.network = network
    self.userFolders = userFolders
    self.notifications = notifications ?? reports
  }
}

public struct UserObjectContext: Sendable {
  public let inventoryObjectID: String
  public let packageID: String
  public let packageVersion: String
  public let inventoryRevision: Int
  public let capabilities: ObjectCapabilityBroker
  public let state: ObjectBoundedStateService?
  public let worldRead: ObjectWorldReadService?
  public let worldWrite: ObjectWorldWriteService?
  public let worldSystem: ObjectWorldSystemService?
  public let network: ObjectNetworkClient?
  public let userFolders: ObjectUserFolderService?
  public let humanHost: ObjectHumanHostService?

  public init(
    inventoryObjectID: String,
    packageID: String,
    packageVersion: String,
    inventoryRevision: Int,
    capabilities: ObjectCapabilityBroker,
    state: ObjectBoundedStateService? = nil,
    worldRead: ObjectWorldReadService? = nil,
    worldWrite: ObjectWorldWriteService? = nil,
    worldSystem: ObjectWorldSystemService? = nil,
    network: ObjectNetworkClient? = nil,
    userFolders: ObjectUserFolderService? = nil,
    humanHost: ObjectHumanHostService? = nil
  ) {
    self.inventoryObjectID = inventoryObjectID
    self.packageID = packageID
    self.packageVersion = packageVersion
    self.inventoryRevision = inventoryRevision
    self.capabilities = capabilities
    self.state = state
    self.worldRead = worldRead
    self.worldWrite = worldWrite
    self.worldSystem = worldSystem
    self.network = network
    self.userFolders = userFolders
    self.humanHost = humanHost
  }
}

public struct ObjectDeploymentContext: Sendable {
  public let worldID: String
  public let lineage: ObjectLineage
  public let capabilities: ObjectCapabilityBroker
  public let state: ObjectBoundedStateService?
  public let worldRead: ObjectWorldReadService?
  public let worldWrite: ObjectWorldWriteService?
  public let worldSystem: ObjectWorldSystemService?
  public let network: ObjectNetworkClient?
  public let userFolders: ObjectUserFolderService?
  public let notifications: (any ObjectNotificationEmitter)?

  /// Compatibility accessor for pre-notification object implementations.
  public var reports: (any ObjectNotificationEmitter)? { notifications }

  public init(
    worldID: String,
    lineage: ObjectLineage,
    capabilities: ObjectCapabilityBroker,
    state: ObjectBoundedStateService? = nil,
    worldRead: ObjectWorldReadService? = nil,
    worldWrite: ObjectWorldWriteService? = nil,
    worldSystem: ObjectWorldSystemService? = nil,
    network: ObjectNetworkClient? = nil,
    userFolders: ObjectUserFolderService? = nil,
    notifications: (any ObjectNotificationEmitter)? = nil,
    reports: (any ObjectNotificationEmitter)? = nil
  ) {
    self.worldID = worldID
    self.lineage = lineage
    self.capabilities = capabilities
    self.state = state
    self.worldRead = worldRead
    self.worldWrite = worldWrite
    self.worldSystem = worldSystem
    self.network = network
    self.userFolders = userFolders
    self.notifications = notifications ?? reports
  }
}

public protocol ObjectNotificationEmitter: Sendable {
  func emit(type: String, title: String, body: String, payload: JSONValue) throws
}

/// Compatibility name for the old human-report emitter. The wire/runtime
/// primitive is now a notification, but existing object runtimes can keep
/// conforming without source changes.
public typealias ObjectReportEmitter = ObjectNotificationEmitter

public struct ObjectBoundedStateService: Sendable {
  private let readOperation: @Sendable (String) throws -> JSONValue
  private let writeOperation: @Sendable (String, JSONValue) throws -> Void

  public init(
    read: @escaping @Sendable (String) throws -> JSONValue,
    write: @escaping @Sendable (String, JSONValue) throws -> Void
  ) {
    self.readOperation = read
    self.writeOperation = write
  }

  public func read(_ key: String) throws -> JSONValue { try readOperation(key) }

  public func write(_ key: String, value: JSONValue) throws {
    try writeOperation(key, value)
  }
}

/// Capability gates are held by the service itself, so every protected operation
/// is checked at the point where authority is exercised.
public struct ObjectWorldReadService: Sendable {
  private let capabilities: ObjectCapabilityBroker
  private let operation: @Sendable (String) throws -> JSONValue
  private let relativeInspection: (@Sendable (Coordinate) throws -> ObjectRelativeInspection)?

  public init(
    capabilities: ObjectCapabilityBroker,
    operation: @escaping @Sendable (String) throws -> JSONValue,
    inspect: (@Sendable (Coordinate) throws -> ObjectRelativeInspection)? = nil
  ) {
    self.capabilities = capabilities
    self.operation = operation
    self.relativeInspection = inspect
  }

  public func read(_ query: String) throws -> JSONValue {
    try capabilities.require(.worldRead)
    return try operation(query)
  }

  public func inspect(at delta: Coordinate) throws -> ObjectRelativeInspection {
    try capabilities.require(.worldRead)
    guard let relativeInspection else {
      throw MikroKhorosError.runtime(
        "object.world_service_unavailable",
        "relative world inspection is unavailable in this runtime context"
      )
    }
    return try relativeInspection(delta)
  }
}

public struct ObjectWorldWriteService: Sendable {
  private let capabilities: ObjectCapabilityBroker
  private let operation: @Sendable (String, JSONValue) throws -> JSONValue
  private let relativeInvocation: (@Sendable (Coordinate, String, [String]) throws -> String)?

  public init(
    capabilities: ObjectCapabilityBroker,
    operation: @escaping @Sendable (String, JSONValue) throws -> JSONValue,
    invoke: (@Sendable (Coordinate, String, [String]) throws -> String)? = nil
  ) {
    self.capabilities = capabilities
    self.operation = operation
    self.relativeInvocation = invoke
  }

  public func write(_ operationID: String, input: JSONValue) throws -> JSONValue {
    try capabilities.require(.worldWrite)
    return try operation(operationID, input)
  }

  public func invoke(
    at delta: Coordinate,
    function: String,
    arguments: [String]
  ) throws -> String {
    try capabilities.require(.worldWrite)
    guard let relativeInvocation else {
      throw MikroKhorosError.runtime(
        "object.world_service_unavailable",
        "relative object invocation is unavailable in this runtime context"
      )
    }
    return try relativeInvocation(delta, function, arguments)
  }
}

public struct ObjectWorldSystemService: Sendable {
  private let capabilities: ObjectCapabilityBroker
  private let operation: @Sendable (String, JSONValue) throws -> JSONValue

  public init(
    capabilities: ObjectCapabilityBroker,
    operation: @escaping @Sendable (String, JSONValue) throws -> JSONValue
  ) {
    self.capabilities = capabilities
    self.operation = operation
  }

  public func perform(_ operationID: String, input: JSONValue) throws -> JSONValue {
    try capabilities.require(.worldSystem)
    return try operation(operationID, input)
  }
}

public struct ObjectNetworkClient: Sendable {
  private let capabilities: ObjectCapabilityBroker
  private let request: @Sendable (URLRequest) async throws -> (Data, URLResponse)

  public init(
    capabilities: ObjectCapabilityBroker,
    request: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)
  ) {
    self.capabilities = capabilities
    self.request = request
  }

  public func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
    try capabilities.require(.network)
    return try await self.request(request)
  }
}

public struct ObjectUserFolderEntry: Equatable, Sendable {
  public enum Kind: String, Sendable { case directory, file, symbolicLink, unsupported }

  public let name: String
  public let kind: Kind

  public init(name: String, kind: Kind) {
    self.name = name
    self.kind = kind
  }
}

/// A capability-mediated view of folder bindings owned by one exact concrete
/// object. Callers supply only an opaque binding identity and a relative path.
public struct ObjectUserFolderService: @unchecked Sendable {
  private let capabilities: ObjectCapabilityBroker
  private let listOperation: (String, String) throws -> [ObjectUserFolderEntry]
  private let readOperation: (String, String, Range<Int>?) throws -> Data
  private let writeOperation: (String, String, Data) throws -> Void
  private let appendOperation: (String, String, Data) throws -> Void
  private let clearOperation: (String, String) throws -> Void

  public init(
    capabilities: ObjectCapabilityBroker,
    list: @escaping (String, String) throws -> [ObjectUserFolderEntry],
    read: @escaping (String, String, Range<Int>?) throws -> Data,
    write: @escaping (String, String, Data) throws -> Void,
    append: @escaping (String, String, Data) throws -> Void,
    clear: @escaping (String, String) throws -> Void
  ) {
    self.capabilities = capabilities
    self.listOperation = list
    self.readOperation = read
    self.writeOperation = write
    self.appendOperation = append
    self.clearOperation = clear
  }

  public func list(bindingID: String, relativePath: String) throws -> [ObjectUserFolderEntry] {
    try capabilities.require(.userMachine)
    return try listOperation(bindingID, relativePath)
  }

  public func read(
    bindingID: String,
    relativePath: String,
    range: Range<Int>? = nil
  ) throws -> Data {
    try capabilities.require(.userMachine)
    return try readOperation(bindingID, relativePath, range)
  }

  public func write(bindingID: String, relativePath: String, data: Data) throws {
    try capabilities.require(.userMachine)
    try writeOperation(bindingID, relativePath, data)
  }

  public func append(bindingID: String, relativePath: String, data: Data) throws {
    try capabilities.require(.userMachine)
    try appendOperation(bindingID, relativePath, data)
  }

  public func clear(bindingID: String, relativePath: String) throws {
    try capabilities.require(.userMachine)
    try clearOperation(bindingID, relativePath)
  }
}

public protocol ObjectUserFolderServiceProviding: AnyObject {
  func makeObjectUserFolderService() -> ObjectUserFolderService
}

func validatedManagementValue(_ value: JSONValue, for field: ManagementField) throws -> JSONValue {
  if field.valueShape == .repeated {
    guard case .array(let values) = value else {
      throw MikroKhorosError.runtime(
        "inventory.configuration_invalid",
        "a repeated management field requires an array value",
        details: ["field": field.id]
      )
    }
    for item in values {
      try validateManagementScalar(item, for: field)
    }
    return value
  }
  try validateManagementScalar(value, for: field)
  return value
}

private func validateManagementScalar(_ value: JSONValue, for field: ManagementField) throws {
  let valid: Bool
  switch field.kind {
  case .text, .url, .path, .secret:
    valid = value.stringValue != nil
  case .integer:
    valid = ManagementValueCodec.decodeInteger(value) != nil
  case .decimal:
    valid = ManagementValueCodec.decodeDecimal(value) != nil
  case .boolean:
    valid = value.boolValue != nil
  case .choice:
    valid =
      value.stringValue.map { field.choices.contains($0) || field.optionSource == .dynamic }
      ?? false
  }
  if [.select, .autocomplete].contains(field.control),
    field.optionSource == .staticChoices,
    !field.choices.isEmpty,
    field.kind != .choice
  {
    guard field.choices.contains(value.stringValue ?? "") else {
      throw MikroKhorosError.runtime(
        "inventory.configuration_invalid",
        "the value is not one of the declared management choices",
        details: ["field": field.id]
      )
    }
  }
  guard valid else {
    throw MikroKhorosError.runtime(
      "inventory.configuration_invalid",
      "the value does not match the management field type",
      details: ["field": field.id, "type": field.kind.rawValue]
    )
  }
  if let decimal = ManagementValueCodec.decodeDecimal(value) {
    let number = NSDecimalNumber(decimal: decimal).doubleValue
    guard number.isFinite,
      field.minimum.map({ number >= $0 }) != false,
      field.maximum.map({ number <= $0 }) != false
    else {
      throw MikroKhorosError.runtime(
        "inventory.configuration_invalid",
        "the numeric value is outside the management field bounds",
        details: ["field": field.id]
      )
    }
  }
  if let text = value.stringValue {
    guard field.minimumCharacters.map({ text.count >= $0 }) != false,
      field.maximumCharacters.map({ text.count <= $0 }) != false
    else {
      throw MikroKhorosError.runtime(
        "inventory.configuration_invalid",
        "the text value is outside the management field character bounds",
        details: ["field": field.id]
      )
    }
  }
}
