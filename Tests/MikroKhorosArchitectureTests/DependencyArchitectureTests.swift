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

final class DependencyArchitectureTests: XCTestCase {
  func testModularSourceImportsFollowTheDeclaredDependencyGraph() throws {
    let repositoryRoot = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()

    let allowedImports: [String: Set<String>] = [
      "MikroKhorosDomain": ["Foundation"],
      "MikroKhorosObjectSDK": ["MikroKhorosDomain"],
      "MikroKhorosArtifacts": [
        "Foundation", "Crypto", "MikroKhorosDomain", "MikroKhorosObjectSDK",
      ],
      "MikroKhorosInventory": ["MikroKhorosDomain", "MikroKhorosObjectSDK"],
      "MikroKhorosWorld": ["MikroKhorosDomain", "MikroKhorosObjectSDK"],
      "MikroKhorosTemplates": [
        "Foundation", "MikroKhorosDomain", "MikroKhorosObjectSDK",
      ],
      "MikroKhorosApplication": [
        "MikroKhorosArtifacts", "MikroKhorosDomain", "MikroKhorosInventory",
        "MikroKhorosObjectSDK", "MikroKhorosTemplates", "MikroKhorosWorld",
      ],
      "MikroKhorosPersistence": [
        "Foundation", "MikroKhorosArtifacts", "MikroKhorosDomain",
        "MikroKhorosInventory", "MikroKhorosTemplates", "MikroKhorosWorld",
      ],
      "MikroKhorosPresentation": [
        "MikroKhorosApplication", "MikroKhorosDomain", "MikroKhorosObjectSDK",
      ],
    ]

    for (target, allowed) in allowedImports.sorted(by: { $0.key < $1.key }) {
      let directory = repositoryRoot.appendingPathComponent("Sources/\(target)")
      let files = try FileManager.default.contentsOfDirectory(
        at: directory,
        includingPropertiesForKeys: nil
      ).filter { $0.pathExtension == "swift" }

      for file in files.sorted(by: { $0.path < $1.path }) {
        let source = try String(contentsOf: file, encoding: .utf8)
        let imports = source.split(whereSeparator: \.isNewline).compactMap { line -> String? in
          let text = line.trimmingCharacters(in: .whitespaces)
          guard text.hasPrefix("import ") else { return nil }
          return String(text.dropFirst("import ".count).split(separator: " ")[0])
        }
        let forbidden = Set(imports).subtracting(allowed)
        XCTAssertTrue(
          forbidden.isEmpty,
          "\(target)/\(file.lastPathComponent) imports forbidden modules: "
            + forbidden.sorted().joined(separator: ", ")
        )
      }
    }
  }
}
