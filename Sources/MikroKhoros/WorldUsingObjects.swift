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
    // Agent genesis equipment is ordinary object state, but it is not an
    // independently installed World Using root. Keep those exact identities
    // out of this root projection while leaving them available through the
    // location-index-backed pin/inspection surface below.
    let agentEquipmentIDs = Set(
      document.agents.flatMap { record in
        [
          record.genesis.backpack,
          record.genesis.wallet,
          record.genesis.eye,
          record.genesis.scratchpad,
          record.genesis.messenger,
          record.genesis.calculator,
        ]
      }
    )
    return harness.objects.filter { object in
      guard object !== harness.world, let lineage = object.lineage else { return false }
      guard !agentEquipmentIDs.contains(object.hash) else { return false }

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

  /// Returns the exact world installations that a human may pin. Pinning is
  /// a reference to an existing concrete root, not a new materialization;
  /// therefore an installed object remains eligible when its current custody
  /// is a backpack, holding slot, or another user-visible container.
  public func pinnableWorldUsingObjects(
    inventoryID: String? = nil,
    deploymentID: String? = nil
  ) -> [MikroObject] {
    // Do not derive this from `worldUsingObjects`.  That projection is
    // deliberately root-oriented: it hides package-owned children and
    // world-local merchandise so they do not look like separate app
    // installations. A pin is different. It is an exact reference to one
    // concrete object, so it must survive ordinary custody transitions and
    // include objects below an agent attachment or a holding slot (for
    // example an attached Backpack, a held Eye, or a nested Messenger).
    //
    // ObjectLocationIndex is the authority for this distinction. If the
    // graph cannot be indexed, fail closed instead of falling back to a
    // partial registry that could make an unlocated object pinnable.
    guard let index = pinnableObjectLocationIndex() else { return [] }

    return index.records.compactMap { record in
      guard let object = harness.findObject(record.objectHash), object !== harness.world else {
        return nil
      }
      guard inventoryID == nil || object.lineage?.inventoryObjectID == inventoryID,
        deploymentID == nil || object.lineage?.deploymentID == deploymentID
      else { return nil }
      return object
    }.sorted { left, right in
      let leftName = left.name.localizedCaseInsensitiveCompare(right.name)
      return leftName == .orderedSame ? left.hash < right.hash : leftName == .orderedAscending
    }
  }

  /// Proves that the object reference still points to the authoritative
  /// registered instance. A copied object with the same name or lineage is not
  /// pinnable, even if it happens to be passed by a caller.
  public func isPinnableWorldUsingObject(_ object: MikroObject) -> Bool {
    guard harness.findObject(object.hash) === object else { return false }
    return pinnableObjectLocationIndex()?.location(for: object) != nil
  }

  public func exactPinnableWorldUsingObject(_ query: String) throws -> MikroObject {
    let object = try HumanSelectorResolver.resolve(
      query,
      among: pinnableWorldUsingObjects(),
      id: \.hash,
      name: { $0.name },
      kind: "pinnable object installed in the selected world",
      listCommand: "khoros world object list"
    ).value
    try (object as? LiveWorldObject)?.prepareForInteraction(harness: harness)
    return object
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

  private func pinnableObjectLocationIndex() -> ObjectLocationIndex? {
    let (maximumDepth, overflow) = harness.limits.maximumObjectInvocationDepth
      .multipliedReportingOverflow(by: 64)
    guard !overflow else { return nil }
    return try? ObjectLocationIndex(
      world: harness.world,
      registeredObjects: harness.objects,
      agents: harness.agents,
      maxDepth: maximumDepth
    )
  }
}
