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

import Crypto
import Foundation

/// The executable-owned result of checking the browser assets shipped beside
/// `khoros`.  The values are intentionally path-free so `doctor` and startup
/// errors can report installation health without disclosing filesystem layout.
public enum WebAssetContractStatus: String, Equatable, Sendable {
  case compatible
  case missing
  case incomplete
  case mismatch
}

public struct WebAssetContractReport: Equatable, Sendable {
  public let status: WebAssetContractStatus
  public let contractVersion: Int?

  public init(status: WebAssetContractStatus, contractVersion: Int?) {
    self.status = status
    self.contractVersion = contractVersion
  }
}

/// Validates the immutable SwiftPM Web resource bundle before a listener is
/// advertised as ready. The contract covers every resource used to render the
/// browser shell, including its fonts and icons, so a partial bundle cannot be
/// reported as compatible.
public enum WebAssetContract {
  public static let currentContractVersion = 1

  private static let resourceBundleName = "MikroKhoros_MikroKhorosWeb"
  private static let schemaVersion = 1
  private static let manifestMaximumBytes = 64 * 1_024
  private static let assetMaximumBytes = 2 * 1_024 * 1_024
  static let requiredAssets = [
    "app.js",
    "google-sans-flex-latin-ext.woff2",
    "google-sans-flex-latin.woff2",
    "google-sans-flex-vietnamese.woff2",
    "identity-heart-fill.svg",
    "identity-hexagon-fill.svg",
    "identity-pentagon-fill.svg",
    "identity-seal-fill.svg",
    "identity-shield-fill.svg",
    "identity-square-fill.svg",
    "identity-star-fill.svg",
    "identity-triangle-fill.svg",
    "index.html",
    "ph-archive.svg",
    "ph-arrow-elbow-down-left.svg",
    "ph-arrow-left.svg",
    "ph-arrow-square-out.svg",
    "ph-bell.svg",
    "ph-caret-down.svg",
    "ph-check.svg",
    "ph-circle-notch.svg",
    "ph-crosshair.svg",
    "ph-cube.svg",
    "ph-dots-three.svg",
    "ph-eye.svg",
    "ph-file-text.svg",
    "ph-gear-six.svg",
    "ph-globe.svg",
    "ph-info.svg",
    "ph-magnifying-glass-minus.svg",
    "ph-magnifying-glass-plus.svg",
    "ph-magnifying-glass.svg",
    "ph-package.svg",
    "ph-plus.svg",
    "ph-push-pin.svg",
    "ph-shield.svg",
    "ph-sidebar-simple.svg",
    "ph-user-plus.svg",
    "ph-x.svg",
    "styles.css",
  ]

  public static func report() -> WebAssetContractReport {
    guard let bundle = resourceBundle() else {
      return WebAssetContractReport(status: .missing, contractVersion: nil)
    }
    return report(bundle: bundle)
  }

  public static func report(bundle: Bundle) -> WebAssetContractReport {
    report { filename in
      guard let url = resourceURL(named: filename, in: bundle) else { return nil }
      let maximumBytes =
        filename == "web-contract.json"
        ? manifestMaximumBytes
        : assetMaximumBytes
      return boundedData(at: url, maximumBytes: maximumBytes)
    }
  }

  /// Locates the adjacent SwiftPM bundle without touching `Bundle.module`.
  /// SwiftPM's generated accessor terminates the process when a bundle is
  /// absent, which would prevent startup and `doctor` from returning the typed
  /// installation diagnostic this contract exists to provide.
  static func resourceBundle(candidateDirectories: [URL]? = nil) -> Bundle? {
    let candidates: [URL]
    if let candidateDirectories {
      candidates = candidateDirectories
    } else {
      var discovered: [URL] = []
      #if DEBUG
        if let override = ProcessInfo.processInfo.environment["PACKAGE_RESOURCE_BUNDLE_PATH"]
          ?? ProcessInfo.processInfo.environment["PACKAGE_RESOURCE_BUNDLE_URL"]
        {
          discovered.append(URL(fileURLWithPath: override, isDirectory: true))
        }
      #endif
      if let resourceURL = Bundle.main.resourceURL { discovered.append(resourceURL) }
      if let resourceURL = Bundle(for: WebAssetBundleFinder.self).resourceURL {
        discovered.append(resourceURL)
      }
      discovered.append(Bundle.main.bundleURL)
      candidates = discovered
    }

    var visited = Set<String>()
    for directory in candidates {
      let bundleURL = directory.appendingPathComponent(
        resourceBundleName + ".bundle",
        isDirectory: true
      )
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
    return nil
  }

  static func report(
    resourceData: (String) -> Data?
  ) -> WebAssetContractReport {
    guard let manifestData = resourceData("web-contract.json"),
      manifestData.count <= manifestMaximumBytes
    else {
      return WebAssetContractReport(status: .missing, contractVersion: nil)
    }
    guard let manifest = try? JSONDecoder().decode(Manifest.self, from: manifestData) else {
      return WebAssetContractReport(status: .incomplete, contractVersion: nil)
    }
    let reportedVersion = manifest.contractVersion
    guard manifest.schemaVersion == schemaVersion,
      manifest.contractVersion == currentContractVersion,
      Set(manifest.assets.keys) == Set(requiredAssets),
      manifest.assets.values.allSatisfy(validDigest)
    else {
      return WebAssetContractReport(status: .mismatch, contractVersion: reportedVersion)
    }

    for assetName in requiredAssets {
      guard let data = resourceData(assetName),
        data.count <= assetMaximumBytes,
        let expectedDigest = manifest.assets[assetName]
      else {
        return WebAssetContractReport(status: .incomplete, contractVersion: reportedVersion)
      }
      guard digest(data) == expectedDigest else {
        return WebAssetContractReport(status: .mismatch, contractVersion: reportedVersion)
      }
    }

    return WebAssetContractReport(status: .compatible, contractVersion: reportedVersion)
  }

  private static func resourceURL(named filename: String, in bundle: Bundle) -> URL? {
    let source = filename as NSString
    let name = source.deletingPathExtension
    let pathExtension = source.pathExtension
    return bundle.url(
      forResource: name,
      withExtension: pathExtension.isEmpty ? nil : pathExtension,
      subdirectory: nil
    )
      ?? bundle.url(
        forResource: name,
        withExtension: pathExtension.isEmpty ? nil : pathExtension,
        subdirectory: "Resources"
      )
  }

  private static func boundedData(at url: URL, maximumBytes: Int) -> Data? {
    guard
      let values = try? url.resourceValues(
        forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]
      ),
      values.isRegularFile == true,
      values.isSymbolicLink != true,
      let size = values.fileSize,
      size >= 0,
      size <= maximumBytes
    else { return nil }
    return try? Data(contentsOf: url, options: [.mappedIfSafe])
  }

  private static func validDigest(_ value: String) -> Bool {
    value.count == 64
      && value == value.lowercased()
      && value.unicodeScalars.allSatisfy { scalar in
        (0x30...0x39).contains(scalar.value)
          || (0x61...0x66).contains(scalar.value)
      }
  }

  private static func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  private struct Manifest: Decodable {
    let schemaVersion: Int
    let contractVersion: Int
    let assets: [String: String]

    private enum CodingKeys: String, CodingKey {
      case schemaVersion = "schema_version"
      case contractVersion = "contract_version"
      case assets
    }
  }
}

private final class WebAssetBundleFinder {}
