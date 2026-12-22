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

/// Reads the small, allowlisted browser shell served by khoros web.
///
/// The web shell is ordinary static input to the localhost server. It is not
/// a binary contract and is intentionally read for every request, so a local
/// developer can edit the checked-out Resources directory while the server is
/// running and refresh the browser. An explicit asset root wins, followed by
/// the source Resources directory in debug builds, and finally the adjacent
/// SwiftPM resource bundle used by installed releases.
public final class WebAssetStore: @unchecked Sendable {
  public struct Asset: Sendable {
    public let data: Data
    public let contentType: String

    public init(data: Data, contentType: String) {
      self.data = data
      self.contentType = contentType
    }
  }

  private struct Resource {
    let relativePaths: [String]
    let contentType: String

    init(relativePath: String, contentType: String) {
      relativePaths = [relativePath]
      self.contentType = contentType
    }

    init(relativePaths: [String], contentType: String) {
      self.relativePaths = relativePaths
      self.contentType = contentType
    }
  }

  private static let maximumAssetBytes = 2 * 1_024 * 1_024
  private static let shellFiles = ["index.html", "styles.css", "app.js", "catalog.js"]
  private static let resourceBundleName = "MikroKhoros_MikroKhorosWeb"

  private static let phosphorIcons: [String: String] = [
    "archive": "ph-archive",
    "arrow-elbow-down-left": "ph-arrow-elbow-down-left",
    "arrow-left": "ph-arrow-left",
    "arrow-square-out": "ph-arrow-square-out",
    "bell": "ph-bell",
    "caret-down": "ph-caret-down",
    "check": "ph-check",
    "circle-notch": "ph-circle-notch",
    "crosshair": "ph-crosshair",
    "cube": "ph-cube",
    "dots-three": "ph-dots-three",
    "eye": "ph-eye",
    "file-text": "ph-file-text",
    "gear-six": "ph-gear-six",
    "globe": "ph-globe",
    "info": "ph-info",
    "magnifying-glass": "ph-magnifying-glass",
    "magnifying-glass-minus": "ph-magnifying-glass-minus",
    "magnifying-glass-plus": "ph-magnifying-glass-plus",
    "package": "ph-package",
    "plus": "ph-plus",
    "push-pin": "ph-push-pin",
    "shield": "ph-shield",
    "sidebar-simple": "ph-sidebar-simple",
    "user-plus": "ph-user-plus",
    "x": "ph-x",
  ]

  private static let identityShapes: [String: String] = [
    "heart": "identity-heart-fill",
    "hexagon": "identity-hexagon-fill",
    "pentagon": "identity-pentagon-fill",
    "seal": "identity-seal-fill",
    "shield": "identity-shield-fill",
    "square": "identity-square-fill",
    "star": "identity-star-fill",
    "triangle": "identity-triangle-fill",
  ]

  private let explicitRoot: URL?
  private let debugRoot: URL?
  private let bundle: Bundle?

  /// Creates a store using the normal source-selection order.
  ///
  /// assetRoot is primarily useful for embedding hosts and tests. When it
  /// is omitted, MIKROKHOROS_WEB_ASSET_ROOT is used if present. The value is
  /// only a local filesystem input; browser requests never select a root.
  public init(
    assetRoot: URL? = nil,
    debugAssetRoot: URL? = nil,
    bundle: Bundle? = nil
  ) {
    explicitRoot = assetRoot ?? Self.environmentAssetRoot()
    debugRoot = debugAssetRoot ?? Self.defaultDebugAssetRoot()
    self.bundle = bundle ?? Self.adjacentResourceBundle()
  }

  /// Creates a store backed only by a known resource bundle. This is useful
  /// for tests and for hosts that provide their own adjacent bundle.
  public init(bundle: Bundle) {
    explicitRoot = nil
    debugRoot = nil
    self.bundle = bundle
  }

  /// Whether all files required to start the browser shell can be read.
  /// No hash, version, or API-binary comparison is involved.
  public var isAvailable: Bool {
    guard let root = selectedRoot() else { return false }
    return Self.shellFiles.allSatisfy { Self.read(relativePath: $0, from: root) != nil }
  }

  public func asset(for path: String) -> Asset? {
    guard let resource = Self.resource(for: path), let root = selectedRoot(),
      let data = resource.relativePaths.lazy.compactMap({
        Self.read(relativePath: $0, from: root)
      }).first
    else { return nil }
    return Asset(data: data, contentType: resource.contentType)
  }

  private func selectedRoot() -> URL? {
    if let explicitRoot { return explicitRoot.standardizedFileURL }
    #if DEBUG
      if let debugRoot { return debugRoot.standardizedFileURL }
    #endif
    return bundle?.resourceURL?.standardizedFileURL
  }

  private static func resource(for path: String) -> Resource? {
    switch path {
    case "/":
      return Resource(relativePath: "index.html", contentType: "text/html; charset=utf-8")
    case "/styles.css":
      return Resource(relativePath: "styles.css", contentType: "text/css; charset=utf-8")
    case "/app.js":
      return Resource(relativePath: "app.js", contentType: "text/javascript; charset=utf-8")
    case "/brand.svg":
      return Resource(relativePath: "brand.svg", contentType: "image/svg+xml")
    case "/catalog.js":
      return Resource(relativePath: "catalog.js", contentType: "text/javascript; charset=utf-8")
    case "/fonts/google-sans-flex.woff2", "/fonts/google-sans-flex-latin.woff2":
      return Resource(
        relativePaths: [
          "fonts/google-sans-flex-latin.woff2",
          "google-sans-flex-latin.woff2",
        ],
        contentType: "font/woff2"
      )
    case "/fonts/google-sans-flex-latin-ext.woff2":
      return Resource(
        relativePaths: [
          "fonts/google-sans-flex-latin-ext.woff2",
          "google-sans-flex-latin-ext.woff2",
        ],
        contentType: "font/woff2"
      )
    case "/fonts/google-sans-flex-vietnamese.woff2":
      return Resource(
        relativePaths: [
          "fonts/google-sans-flex-vietnamese.woff2",
          "google-sans-flex-vietnamese.woff2",
        ],
        contentType: "font/woff2"
      )
    default:
      let phosphorPrefix = "/icons/phosphor/"
      let identityPrefix = "/identity-shapes/"
      if path.hasPrefix(phosphorPrefix), path.hasSuffix(".svg") {
        let name = String(path.dropFirst(phosphorPrefix.count).dropLast(4))
        guard let resourceName = phosphorIcons[name] else { return nil }
        return Resource(
          relativePaths: [
            "icons/phosphor/\(resourceName).svg",
            "\(resourceName).svg",
          ],
          contentType: "image/svg+xml"
        )
      }
      if path.hasPrefix(identityPrefix), path.hasSuffix(".svg") {
        let name = String(path.dropFirst(identityPrefix.count).dropLast(4))
        guard let resourceName = identityShapes[name] else { return nil }
        return Resource(
          relativePaths: [
            "identity-shapes/\(resourceName).svg",
            "\(resourceName).svg",
          ],
          contentType: "image/svg+xml"
        )
      }
      return nil
    }
  }

  /// Reads one allowlisted path while checking every path component. The
  /// checks deliberately reject symlink roots, directories, and files before
  /// reading, and the byte limit is checked both before and after the read.
  private static func read(relativePath: String, from root: URL) -> Data? {
    let components = relativePath.split(separator: "/", omittingEmptySubsequences: true)
    guard !components.isEmpty,
      components.allSatisfy({ component in
        component != "." && component != ".." && !component.contains("\\")
      })
    else { return nil }

    let rootURL = root.standardizedFileURL
    guard
      let rootValues = try? rootURL.resourceValues(
        forKeys: [.isDirectoryKey, .isSymbolicLinkKey]
      ), rootValues.isDirectory == true, rootValues.isSymbolicLink != true
    else { return nil }

    var current = rootURL
    for (index, component) in components.enumerated() {
      current.appendPathComponent(String(component), isDirectory: index < components.count - 1)
      guard
        let values = try? current.resourceValues(
          forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        ), values.isSymbolicLink != true
      else { return nil }

      if index == components.count - 1 {
        guard values.isRegularFile == true,
          let size = values.fileSize,
          size >= 0,
          size <= maximumAssetBytes
        else { return nil }
      } else {
        guard values.isDirectory == true else { return nil }
      }
    }

    guard let data = try? Data(contentsOf: current, options: [.mappedIfSafe]),
      data.count <= maximumAssetBytes
    else { return nil }
    return data
  }

  private static func environmentAssetRoot() -> URL? {
    guard let value = ProcessInfo.processInfo.environment["MIKROKHOROS_WEB_ASSET_ROOT"],
      !value.isEmpty,
      value.utf8.count <= 4 * 1_024
    else { return nil }
    return URL(fileURLWithPath: value, isDirectory: true)
  }

  private static func defaultDebugAssetRoot() -> URL? {
    #if DEBUG
      let sourceRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("Resources", isDirectory: true)
      let workingTreeRoot = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent("Sources/MikroKhorosWeb/Resources", isDirectory: true)
      for candidate in [sourceRoot, workingTreeRoot] {
        guard
          let values = try? candidate.resourceValues(
            forKeys: [.isDirectoryKey, .isSymbolicLinkKey]
          ), values.isDirectory == true, values.isSymbolicLink != true
        else { continue }
        return candidate
      }
    #endif
    return nil
  }

  /// Finds the adjacent SwiftPM bundle without using the fatal Bundle.module
  /// accessor. This lets doctor and a normal Web startup report one simple
  /// unavailable state if an installed resource bundle is absent.
  private static func adjacentResourceBundle() -> Bundle? {
    var candidates: [URL] = []
    if let resourceURL = Bundle.main.resourceURL { candidates.append(resourceURL) }
    if let resourceURL = Bundle(for: WebAssetBundleFinder.self).resourceURL {
      candidates.append(resourceURL)
    }
    candidates.append(Bundle.main.bundleURL)

    // SwiftPM on Linux produces a sibling .resources directory. Installed
    // builds use the existing .bundle name recorded by the installer.
    #if os(Linux) || os(Windows)
      let suffixes = [".bundle", ".resources"]
    #else
      let suffixes = [".bundle"]
    #endif
    var visited = Set<String>()
    for candidate in candidates {
      let standardized = candidate.standardizedFileURL
      if standardized.pathExtension == "bundle",
        visited.insert(standardized.path).inserted,
        let bundle = Bundle(url: standardized),
        bundle.resourceURL != nil
      {
        return bundle
      }

      for suffix in suffixes {
        let bundleURL = standardized.appendingPathComponent(
          resourceBundleName + suffix, isDirectory: true)
        guard visited.insert(bundleURL.standardizedFileURL.path).inserted,
          let values = try? bundleURL.resourceValues(
            forKeys: [.isDirectoryKey, .isSymbolicLinkKey]
          ),
          values.isDirectory == true,
          values.isSymbolicLink != true,
          let bundle = Bundle(url: bundleURL)
        else { continue }
        return bundle
      }
    }
    return nil
  }
}

private final class WebAssetBundleFinder {}
