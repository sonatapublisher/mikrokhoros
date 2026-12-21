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

import MikroKhoros

/// Git substitutes the archive commit at export time. A checkout or a copy
/// without that stamp has no authenticated revision to report.
struct KhorosVersion: Encodable {
  let product = "mikrokhoros"
  let version = "0.1.0-beta.1"
  let schemas = [
    "world": WorldDocument.currentSchemaVersion,
    "inventory": InventoryDocument.currentSchemaVersion,
    "agents": AgentStoreDocument.currentSchemaVersion,
    "journal": 1,
  ]
  let revision: String

  init() {
    let stamp = "$Format:%H$"
    revision =
      stamp.utf8.count == 40
        && stamp.utf8.allSatisfy {
          (48...57).contains($0) || (97...102).contains($0)
        } ? stamp : "unrecorded"
  }
}
