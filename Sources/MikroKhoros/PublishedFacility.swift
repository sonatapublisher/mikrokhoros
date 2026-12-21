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

/// The four facility packages in the two published 0.1.0 alphas kept their 1.0.0
/// version when the management schema changed. Preserve their exact identities.
/// The artifact digest covers the original pretty-printed bytes. The contract
/// digest covers sorted, compact JSON after decoding, including fields that
/// the decoder supplies for old Objective Board actions.
package enum PublishedFacility {
  private struct Digests {
    let artifact: String
    let contract: String
  }

  private static let alpha: [String: Digests] = [
    FirstPartyPackageID.objectiveBoard: Digests(
      artifact: "25460168f5703a938f62cf5fc4b20cc19c469001c143f28575cbb1416d95b627",
      contract: "c2059127c06e33a23e9e9de04e51856f757d02e999c64e8882eeeb02de509cbf"
    ),
    FirstPartyPackageID.athena: Digests(
      artifact: "76de010202e52182c08b36abab28991343cd5e64615b020f9e94303eec78cb7a",
      contract: "0458634d71d38c7bd53a4bb57caba9588dfb777cfd848cc132f001a77e00f509"
    ),
    FirstPartyPackageID.library: Digests(
      artifact: "ac479d0d40cb8de6ae364c9a8bcb35727e595ec5fb47031866b7bf0807c0ea2a",
      contract: "8c233c37228f98940243a7b7f2df172279af13e95852b6df51a3b7a6fbac6937"
    ),
    FirstPartyPackageID.warehouse: Digests(
      artifact: "c30f76ffa1e242a666d9fbb503ae8a007e1a97ddabdbdcbc854c141578677def",
      contract: "3b19075c33752fa1ba8e953abc5562c917e2c91e895c2172d200d8ce48270180"
    ),
  ]

  package static func matches(id: String, version: String, hash: String) -> Bool {
    version == "1.0.0" && alpha[id]?.artifact == hash
  }

  static func matches(manifest: ObjectPackageManifest, contract: Data) -> Bool {
    guard manifest.version == "1.0.0", let digests = alpha[manifest.id] else { return false }
    return digests.contract == SHA256Digest.hex(contract)
  }

  /// Reject either half of a mismatched pair. In particular, an otherwise
  /// equivalent re-encoding cannot stand in for an archived alpha artifact.
  static func validateBinding(_ manifest: ObjectPackageManifest, hash: String) throws {
    guard manifest.version == "1.0.0", let digests = alpha[manifest.id] else { return }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let isPublishedContract = try matches(manifest: manifest, contract: encoder.encode(manifest))
    guard isPublishedContract == (digests.artifact == hash) else {
      throw MikroKhorosError.runtime(
        "object_package.content_corrupt",
        "the published facility contract and retained content hash do not match",
        details: ["package": manifest.id]
      )
    }
  }
}
