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
import MikroKhorosDomain
import MikroKhorosPersistence
import MikroKhorosWorld
import XCTest

final class WorldReplayPersistenceTests: XCTestCase {
  func testWorldRepositoryRequiresJournalAndSnapshotToMatch() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "mikrokhoros-world-replay-\(UUID().uuidString)",
      isDirectory: true
    )
    defer { try? FileManager.default.removeItem(at: directory) }
    let repository = try WorldEnvelopeRepository(
      url: directory.appendingPathComponent("world.json")
    )
    let worldID = WorldID("world")
    var world = WorldAggregate(id: worldID)
    try world.addWorldSpace(
      WorldSpace(id: SpaceID("world-space"), worldID: worldID),
      operationID: OperationID("create-world-space")
    )
    let envelope = WorldDocumentEnvelope(world: world)

    try repository.save(envelope)
    XCTAssertEqual(try repository.load(), envelope)

    let snapshotOnly = WorldAggregate(
      id: worldID,
      graph: ObjectGraph(
        spaces: [
          SpaceID("world-space"): Space(
            id: SpaceID("world-space"),
            owner: .world(worldID)
          )
        ]
      )
    )
    XCTAssertThrowsError(
      try repository.save(WorldDocumentEnvelope(world: snapshotOnly))
    ) { error in
      XCTAssertEqual(error as? PersistenceError, .corruptedDocument)
    }
  }
}
