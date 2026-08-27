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

extension WorldRuntime {
  /// Returns the installed object roots whose Human Using surface belongs to
  /// this world.
  ///
  /// A deployment can materialize an entire concrete object graph. Its owned
  /// children, agent lifecycle attachments, and merchant stock are useful to
  /// the runtime, but they are not additional Human-facing installations.
  /// Keeping this projection separate from ``Harness/objects`` prevents a
  /// package-owned child such as a catalog or merchant from appearing as if it
  /// had been installed independently.
  public func worldUsingObjects(
    inventoryID: String? = nil,
    deploymentID: String? = nil
  ) -> [MikroObject] {
    harness.objects.filter { object in
      guard object !== harness.world, let lineage = object.lineage else { return false }

      // Restock deployments are concrete merchandise managed by the
      // merchant's world-local Using state, not independently installed apps.
      guard lineage.restockRuleID == nil else { return false }

      guard inventoryID == nil || lineage.inventoryObjectID == inventoryID,
        deploymentID == nil || lineage.deploymentID == deploymentID
      else { return false }

      // Every package-owned child captures the same deployment lineage as its
      // root. A root can itself be moved into another installed container, so
      // compare deployment identity rather than requiring the World as parent.
      let parentDeploymentID = object.parentSpace?.owner.lineage?.deploymentID
      return parentDeploymentID != lineage.deploymentID
    }.sorted { left, right in
      let leftName = left.name.localizedCaseInsensitiveCompare(right.name)
      return leftName == .orderedSame ? left.hash < right.hash : leftName == .orderedAscending
    }
  }

  /// Resolves only Human-facing world installations. Low-level administrative
  /// and Agent paths continue to use ``exactWorldObject(_:)`` for concrete
  /// instances.
  public func exactWorldUsingObject(_ query: String) throws -> MikroObject {
    let object = try HumanSelectorResolver.resolve(
      query,
      among: worldUsingObjects(),
      id: \.hash,
      name: { $0.name },
      kind: "object installed in the selected world",
      listCommand: "khoros world object list"
    ).value
    try (object as? LiveWorldObject)?.prepareForInteraction(harness: harness)
    return object
  }
}
