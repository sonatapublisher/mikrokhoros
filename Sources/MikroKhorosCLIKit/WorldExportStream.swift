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

/// Render a validated value after releasing the product read lock. A slow
/// output pipe cannot hold up an experiment. A bounded browser transcript
/// stops the producer at the limit, before assembling the rest of the export.
enum WorldExportStream {
  private struct LimitReached: Error {}

  static func write(
    _ document: WorldDocument, to io: any CommandIO, environment: PresentationEnvironment,
    maximumBytes: Int?
  ) throws -> Bool {
    var remaining = maximumBytes ?? Int.max
    func emit(_ text: String) throws {
      let count = text.utf8.count
      guard count <= remaining else {
        var prefix = text.utf8.prefix(remaining)
        while !prefix.isEmpty && String(bytes: prefix, encoding: .utf8) == nil {
          prefix = prefix.dropLast()
        }
        io.writeStandardOutput(String(decoding: prefix, as: UTF8.self))
        throw LimitReached()
      }
      remaining -= count
      if io === StandardCommandIO.shared {
        try FileHandle.standardOutput.write(contentsOf: Data(text.utf8))
      } else {
        io.writeStandardOutput(text)
      }
    }
    let decoder = JSONDecoder()
    var started = false
    do {
      try document.forEachExportChunk { chunk in
        try Task.checkCancellation()
        switch environment.outputMode {
        case .json:
          var data = chunk.data
          if !chunk.first { data = data.dropFirst() }
          if !chunk.last { data = data.dropLast() }
          let key = chunk.first ? "\"\(chunk.key)\":" : ""
          try emit((started ? "," : "{") + key + String(decoding: data, as: UTF8.self))
        case .yaml:
          let value = try decoder.decode(JSONValue.self, from: chunk.data)
          let block = YAMLValueRenderer.render(.object([chunk.key: value]))
          if chunk.first {
            try emit(block + "\n")
          } else if let separator = block.firstIndex(of: "\n") {
            try emit(String(block[block.index(after: separator)...]) + "\n")
          } else {
            throw MikroKhorosError.command("could not render a world journal array")
          }
        case .human:
          let value = try decoder.decode(JSONValue.self, from: chunk.data)
          try emit(
            HumanResultRenderer.exportField(
              key: chunk.key, value: value, environment: environment,
              showTitle: !started, showKey: chunk.first))
        case .auto:
          preconditionFailure("export presentation must be resolved")
        }
        started = true
      }
      if environment.outputMode == .json { try emit("}\n") }
      return false
    } catch is LimitReached {
      return true
    }
  }
}
