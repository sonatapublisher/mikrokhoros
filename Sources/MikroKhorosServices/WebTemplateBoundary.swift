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
import MikroKhorosApplication
import MikroKhorosDomain
import MikroKhorosTemplates

/// A wire-safe template selection used by presentation transports.
///
/// Web and CLI adapters should keep IDs as strings until this boundary has
/// validated them.  The Services layer is the first place that turns those
/// strings into domain references, so a transport cannot accidentally create
/// a malformed `WorldTemplateSelection` or bypass the user-template identity
/// checks.
public struct WebTemplateSelectionRequest: Equatable, Sendable {
  public let templateID: String?
  public let version: String?
  public let contentHash: String?

  public init(
    templateID: String?,
    version: String? = nil,
    contentHash: String? = nil
  ) throws {
    try Self.validate(
      templateID: templateID,
      version: version,
      contentHash: contentHash
    )
    self.templateID = templateID
    self.version = version
    self.contentHash = contentHash
  }

  fileprivate var typedSelection: WorldTemplateSelection {
    guard let templateID else { return .empty }
    if templateID == "empty" { return .empty }
    if let version, let contentHash {
      return .user(
        id: TemplateID(templateID),
        version: SemanticVersion(version),
        contentHash: ContentHash(contentHash)
      )
    }
    return .builtIn(id: TemplateID(templateID))
  }

  private static func validate(
    templateID: String?,
    version: String?,
    contentHash: String?
  ) throws {
    guard (version == nil) == (contentHash == nil) else {
      throw WorldTemplateError.invalid(
        "template version and content hash must be supplied together"
      )
    }
    guard let templateID else {
      guard version == nil, contentHash == nil else {
        throw WorldTemplateError.invalid("empty template selection has no identity")
      }
      return
    }
    guard validIdentifier(templateID) else {
      throw WorldTemplateError.invalid("invalid template identifier")
    }
    if templateID == "empty" {
      guard version == nil, contentHash == nil else {
        throw WorldTemplateError.invalid("empty template selection has no identity")
      }
      return
    }
    if let version {
      guard validSemanticVersion(version), let contentHash,
        validContentHash(contentHash)
      else {
        throw WorldTemplateError.invalid("invalid user template identity")
      }
    }
  }

  fileprivate static func validIdentifier(_ value: String) -> Bool {
    !value.isEmpty && value.count <= 256
      && value.unicodeScalars.allSatisfy { scalar in
        scalar.value != 0
          && !CharacterSet.whitespacesAndNewlines.contains(scalar)
          && !CharacterSet.controlCharacters.contains(scalar)
      }
  }

  fileprivate static func validSemanticVersion(_ value: String) -> Bool {
    let pieces = value.split(separator: ".", omittingEmptySubsequences: false)
    guard pieces.count == 3,
      pieces.allSatisfy({ piece in
        !piece.isEmpty
          && piece.allSatisfy { $0.isNumber }
          && (piece.count == 1 || piece.first != "0")
      })
    else { return false }
    return SemanticVersion(value).description == value
  }

  fileprivate static func validContentHash(_ value: String) -> Bool {
    value.count == 64
      && value.unicodeScalars.allSatisfy { scalar in
        ("0"..."9").contains(scalar) || ("a"..."f").contains(scalar)
      }
  }
}

/// A bounded, validated wire request for capturing a World as a user
/// template.  This is intentionally string-shaped at the Web boundary; the
/// typed Application request is constructed only inside Services.
public struct WebUserTemplateCaptureRequest: Equatable, Sendable {
  public let worldID: String
  public let templateID: String
  public let version: String?
  public let displayName: String
  public let summary: String

  public init(
    worldID: String,
    templateID: String,
    version: String? = nil,
    displayName: String,
    summary: String = ""
  ) throws {
    guard InventoryIdentity.isValid(worldID), worldID == worldID.lowercased() else {
      throw WorldTemplateError.invalid("invalid source world identity")
    }
    guard WebTemplateSelectionRequest.validIdentifier(templateID),
      templateID != "empty",
      version.map(WebTemplateSelectionRequest.validSemanticVersion) ?? true,
      Self.validText(displayName, maximum: 128),
      summary.isEmpty || Self.validText(summary, maximum: 512)
    else {
      throw WorldTemplateError.invalid("invalid user template request")
    }
    self.worldID = worldID
    self.templateID = templateID
    self.version = version
    self.displayName = displayName
    self.summary = summary
  }

  fileprivate var typedRequest: CreateUserWorldTemplateRequest {
    CreateUserWorldTemplateRequest(
      worldID: WorldID(worldID),
      templateID: TemplateID(templateID),
      version: SemanticVersion(version ?? "1.0.0"),
      displayName: displayName,
      summary: summary
    )
  }

  private static func validText(_ value: String, maximum: Int) -> Bool {
    !value.isEmpty && value.count <= maximum
      && !value.unicodeScalars.contains { scalar in
        scalar.value == 0 || CharacterSet.controlCharacters.contains(scalar)
      }
      && !value.contains(where: \.isNewline)
  }
}

extension PersistentWorldTemplateProductService {
  /// Presentation-safe overload. The Web module never constructs a domain
  /// `CreateUserWorldTemplateRequest` directly.
  public func preview(
    _ request: WebUserTemplateCaptureRequest
  ) throws -> UserWorldTemplateCreationPreview {
    try preview(request.typedRequest)
  }

  /// Presentation-safe overload. Persistence and transaction behavior remain
  /// owned by the existing product service.
  public func create(
    _ request: WebUserTemplateCaptureRequest
  ) throws -> UserWorldTemplateCreationResult {
    try create(request.typedRequest)
  }
}

extension WorldCreationService {
  /// Presentation-safe overload for explicit Empty, built-in, and user
  /// template selections. Domain IDs are resolved only within Services.
  public func createWorld(
    name: String,
    selection: WebTemplateSelectionRequest
  ) throws -> WorldCreationResult {
    try createWorld(name: name, selection: selection.typedSelection)
  }
}
