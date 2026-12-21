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

package enum ProductAgentCatalog {
  /// The ordinary startup path writes only a changed agent catalog.
  package static func synchronize(
    _ agents: AgentStore, runtime: WorldRuntime, layout: ProductLayout,
    whileHolding lock: ProductStateLock
  ) throws {
    guard let next = try reconcile(agents, runtime: runtime) else { return }
    try ProductApplicationTransactionCoordinator(layout: layout).runLoaded(
      .agentConfiguration(worldID: nil), whileHolding: lock, agents: agents
    ) {
      try agents.restoreDocument(next)
    }
  }

  /// Initialization already enrolled agents.json. Stage only in memory and
  /// let the enclosing template transaction persist the complete result.
  package static func stageForInitialization(_ agents: AgentStore, runtime: WorldRuntime) throws {
    guard let next = try reconcile(agents, runtime: runtime) else { return }
    try agents.restoreDocument(next, persist: false)
  }

  private static func reconcile(
    _ agents: AgentStore,
    runtime: WorldRuntime
  ) throws -> AgentStoreDocument? {
    let original = agents.document
    var nextDocument = original
    let now = Date()
    for snapshot in runtime.document.agents {
      guard let agent = runtime.harness.findAgent(snapshot.id) else {
        throw MikroKhorosError.persistence(
          "the world contains an agent snapshot that was not reconstructed"
        )
      }
      let nextRecord: UserAgentRecord
      if let index = nextDocument.agents.firstIndex(where: { $0.id == snapshot.id }) {
        var record = nextDocument.agents[index]
        if let assignment = record.worldAssignment {
          guard assignment.worldID == runtime.harness.world.hash else {
            throw MikroKhorosError.persistence(
              "an agent identity is assigned to conflicting worlds")
          }
        } else {
          record.worldAssignment = try AgentWorldAssignment(
            worldID: runtime.harness.world.hash,
            assignedAt: now
          )
          record.updatedAt = now
        }
        nextDocument.agents[index] = record
        nextRecord = record
      } else {
        let assignment = try AgentWorldAssignment(
          worldID: runtime.harness.world.hash,
          assignedAt: now
        )
        nextRecord = try UserAgentRecord(
          id: snapshot.id,
          name: snapshot.name,
          maximumActionsPerResponse: snapshot.maximumActionsPerResponse,
          genesis: snapshot.genesis,
          profile: agent.aiProfile ?? snapshot.initialProfile,
          worldAssignment: assignment,
          createdAt: now,
          updatedAt: now
        )
        nextDocument.agents.append(nextRecord)
      }
      let source = nextRecord
      try runtime.synchronizeAgent(source)
    }
    return nextDocument == original ? nil : nextDocument
  }
}
