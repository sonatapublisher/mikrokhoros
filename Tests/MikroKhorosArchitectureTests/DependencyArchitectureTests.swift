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

    let graph = try JSONDecoder().decode(
      Graph.self,
      from: Data(contentsOf: repositoryRoot.appendingPathComponent("docs/module-dependencies.json"))
    )
    let directories = try ["Sources", "Tests"].flatMap { root in
      try FileManager.default.contentsOfDirectory(
        at: repositoryRoot.appendingPathComponent(root),
        includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
      ).filter {
        try $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
          && $0.lastPathComponent != "WebBrowser"
      }
    }
    XCTAssertEqual(Set(directories.map(\.lastPathComponent)), Set(graph.targets.keys))
    for directory in directories.sorted(by: { $0.path < $1.path }) {
      let target = directory.lastPathComponent
      let direct = Set(try XCTUnwrap(graph.targets[target]))
      let system = Set(graph.platformImports[target, default: []])
      let enumerator = try XCTUnwrap(
        FileManager.default.enumerator(
          at: directory, includingPropertiesForKeys: [.isRegularFileKey],
          options: [.skipsHiddenFiles],
          errorHandler: { url, error in
            XCTFail("Cannot enumerate \(url.path): \(error)")
            return false
          }))
      var observed = Set<String>()
      var fileCount = 0
      for case let file as URL in enumerator where file.pathExtension == "swift" {
        let imports = try importedModules(String(contentsOf: file, encoding: .utf8))
        let forbidden = imports.subtracting(direct.union(system))
        XCTAssertTrue(
          forbidden.isEmpty,
          "\(file.path) imports undeclared modules: \(forbidden.sorted().joined(separator: ", "))"
        )
        observed.formUnion(imports)
        fileCount += 1
      }
      XCTAssertGreaterThan(fileCount, 0, target)
      XCTAssertEqual(observed.subtracting(system), direct, "Check unused dependencies on \(target)")
    }
  }

  private struct Graph: Decodable {
    let targets: [String: [String]]
    let platformImports: [String: [String]]
  }

  private func importedModules(_ source: String) throws -> Set<String> {
    // Also scan both arms of conditional compilation. A module used only on
    // Windows or Linux is still an architectural dependency of the target.
    // Ignore comments and literal snippets, including multiline fixture
    // source, before looking for imports at declaration boundaries.
    let ignored = #"(?s:/\*.*?\*/)|//[^\r\n]*|(?s:"{3}.*?"{3})|"(?:\\.|[^"\\\r\n])*""#
    let code = source.replacingOccurrences(of: ignored, with: " ", options: .regularExpression)
    let pattern =
      #"(?m)(?:^|;)[\t ]*(?:@\w+(?:\([^\r\n)]*\))?\s+)*(?:(?:private|fileprivate|internal|package|public)\s+)?import\s+"#
      + #"(?:(?:typealias|struct|class|enum|protocol|let|var|func|operator)\s+)?(\w+)"#
    let expression = try NSRegularExpression(pattern: pattern)
    let matches = expression.matches(in: code, range: NSRange(code.startIndex..., in: code))
    return Set(
      matches.compactMap { match in
        Range(match.range(at: 1), in: code).map { String(code[$0]) }
      })
  }

  func testImportsIncludeAccessModifiersAttributesAndQualifiedSymbols() throws {
    let source = """
        @preconcurrency import WinSDK
      @_exported import struct Alpha.Widget
      public import Beta
      @testable import Gamma
      #if os(Linux)
        import Glibc
      #endif
      import Foundation; import func Delta.read
      // import Ignored
      /*
      import CommentedOut
      */
      let example = "code; import InsideString"
      """
    XCTAssertEqual(
      try importedModules(source),
      ["WinSDK", "Alpha", "Beta", "Gamma", "Glibc", "Foundation", "Delta"])
  }
}
