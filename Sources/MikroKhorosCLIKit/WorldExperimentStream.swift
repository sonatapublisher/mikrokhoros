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
import MikroKhorosServices

/// Available only to a local, non-terminal standard input. No product path
/// or host filename is ever parsed from a line of the experiment.
struct WorldExperimentStream {
  let batchSize: Int
  let expectedOperations: Int?

  init?(_ fields: [String: [String]]) throws {
    guard let raw = fields["batch-size"]?.first else {
      if fields["expect-operations"] != nil {
        throw MikroKhorosError.command("--expect-operations requires --batch-size")
      }
      return nil
    }
    guard fields["action"] == nil, let size = Int(raw),
      (1...WorldExperiment.maximumBatchSize).contains(size)
    else {
      throw MikroKhorosError.command(
        "--batch-size requires 1...\(WorldExperiment.maximumBatchSize) and cannot accompany --action"
      )
    }
    batchSize = size
    if let raw = fields["expect-operations"]?.first {
      guard let count = Int(raw), count >= 0 else {
        throw MikroKhorosError.command("--expect-operations requires a nonnegative integer")
      }
      expectedOperations = count
    } else {
      expectedOperations = nil
    }
  }

  func requirePipe() throws {
    guard CommandRuntimeIO.active === StandardCommandIO.shared,
      !StandardCommandIO.shared.inputIsTerminal
    else {
      throw MikroKhorosError.command(
        "--batch-size requires piped or redirected local standard input")
    }
  }

  func run(_ experiment: WorldExperiment) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    try consume(read: StandardCommandIO.shared.readInputChunk) { group in
      let committed = try experiment.submit(group)
      var line = try encoder.encode(committed)
      line.append(0x0A)
      try FileHandle.standardOutput.write(contentsOf: line)
    }
  }

  /// Bound bytes before decoding UTF-8. Delimiters and multibyte characters
  /// may straddle any two reads. A framing error cannot publish a partial
  /// group. An ordinary EOF commits a final shorter group.
  func consume(read: () throws -> Data?, commit: ([String]) throws -> Void) throws {
    var pending = Data()
    var group: [String] = []
    var groupBytes = 0
    var lineNumber = 1
    func invalidLine() -> MikroKhorosError {
      .command("invalid or oversized UTF-8 experiment input at line \(lineNumber)")
    }
    func append(_ chunk: Data) throws {
      guard chunk.count <= WorldExperiment.maximumLineBytes + 1 - pending.count else {
        throw invalidLine()
      }
      pending.append(chunk)
    }
    func accept() throws {
      if pending.last == 0x0D { pending.removeLast() }
      guard !pending.isEmpty, pending.count <= WorldExperiment.maximumLineBytes,
        pending.count <= WorldExperiment.maximumBatchBytes - groupBytes,
        let line = String(data: pending, encoding: .utf8),
        !line.allSatisfy(\.isWhitespace), !line.contains(where: \.isNewline)
      else { throw invalidLine() }
      groupBytes += pending.count
      group.append(line)
      pending.removeAll(keepingCapacity: true)
      if group.count == batchSize {
        try commit(group)
        group.removeAll(keepingCapacity: true)
        groupBytes = 0
      }
      lineNumber += 1
    }
    while let data = try read(), !data.isEmpty {
      try Task.checkCancellation()
      var start = data.startIndex
      while let end = data[start...].firstIndex(of: 0x0A) {
        try append(data[start..<end])
        try accept()
        start = end + 1
      }
      try append(data[start...])
    }
    if !pending.isEmpty { try accept() }
    if !group.isEmpty { try commit(group) }
  }
}
