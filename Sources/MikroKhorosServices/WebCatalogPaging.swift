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

/// Offsets apply within one filtered, deterministically ordered catalog.
/// A focus opens the window containing an exact identity, even after inserts.
/// A detail offset is scoped to that identity, never to its neighbors.
public struct WebCatalogRequest: Equatable, Sendable {
  public let offset: Int
  public let limit: Int?
  public let focus: String?
  public let partOffset: Int
  public let query: String

  public init(
    offset: Int = 0, limit: Int? = nil, focus: String? = nil,
    partOffset: Int = 0, query: String = ""
  ) {
    self.offset = max(0, offset)
    self.limit = limit.map { max(1, $0) }
    self.focus = focus
    self.partOffset = max(0, partOffset)
    self.query = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(128))
  }

  func matches(_ fields: @autoclosure () -> [String]) -> Bool {
    query.isEmpty
      || fields().joined(separator: " ").range(of: query, options: .caseInsensitive) != nil
  }

  func window(total: Int, maximum: Int, selectedIndex: Int?) -> WebCatalogPage {
    let size = min(limit ?? maximum, maximum)
    let start = selectedIndex.map { $0 / size * size } ?? offset
    return WebCatalogPage(total: total, offset: start, limit: size)
  }

  func parts(total: Int, maximum: Int, selected: Bool) -> WebCatalogPage {
    WebCatalogPage(total: total, offset: selected ? partOffset : 0, limit: maximum)
  }
}

/// Total counts all matches before slicing. Totals on the containing snapshot
/// continue to describe the entire catalog, including items outside a search.
public struct WebCatalogPage: Codable, Equatable, Sendable {
  public let offset: Int
  public let limit: Int
  public let total: Int
  public let previousOffset: Int?
  public let nextOffset: Int?

  package init(total: Int, offset: Int, limit: Int) {
    let total = max(0, total)
    let limit = max(1, limit)
    let start = offset < total ? max(0, offset) : max(0, total - 1) / limit * limit
    self.offset = start
    self.limit = limit
    self.total = total
    previousOffset = start > 0 ? max(0, start - limit) : nil
    nextOffset = total - start > limit ? start + limit : nil
  }

  package func slice<T>(_ values: [T]) -> ArraySlice<T> {
    values.dropFirst(offset).prefix(limit)
  }
}
