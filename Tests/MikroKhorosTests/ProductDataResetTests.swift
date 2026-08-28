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

@testable import MikroKhoros

final class ProductDataResetTests: XCTestCase {
  private func makeRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("mikrokhoros-reset-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    addTeardownBlock { [root] in
      Self.removeResetArtifacts(at: root)
    }
    return root
  }

  private static func removeResetArtifacts(at root: URL) {
    let manager = FileManager.default
    try? manager.removeItem(at: root)
    let parent = root.deletingLastPathComponent()
    let marker = parent.appendingPathComponent(".\(root.lastPathComponent).reset.json")
    let generation = parent.appendingPathComponent(
      ".\(root.lastPathComponent).reset-generation"
    )
    try? manager.removeItem(at: marker)
    try? manager.removeItem(at: marker.appendingPathExtension("lock"))
    try? manager.removeItem(at: generation)
    try? manager.removeItem(at: generation.appendingPathExtension("lock"))
    if let entries = try? manager.contentsOfDirectory(
      at: parent,
      includingPropertiesForKeys: nil,
      options: []
    ) {
      let prefix = ".\(root.lastPathComponent).reset-"
      for entry in entries where entry.lastPathComponent.hasPrefix(prefix) {
        try? manager.removeItem(at: entry)
      }
    }
  }

  private func assertResetError(
    _ expression: @autoclosure () throws -> Any,
    code: String,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    XCTAssertThrowsError(try expression(), file: file, line: line) { error in
      XCTAssertEqual(
        (error as? MikroKhorosError)?.issue.code,
        code,
        file: file,
        line: line
      )
    }
  }

  func testRejectsFilesystemRootsHomeAndBroadDirectories() throws {
    assertResetError(
      try ProductDataResetService(root: URL(fileURLWithPath: "")),
      code: "product.reset_target_invalid"
    )
    assertResetError(
      try ProductDataResetService(root: URL(fileURLWithPath: "/")),
      code: "product.reset_target_invalid"
    )
    assertResetError(
      try ProductDataResetService(root: FileManager.default.homeDirectoryForCurrentUser),
      code: "product.reset_target_invalid"
    )
    assertResetError(
      try ProductDataResetService(root: URL(fileURLWithPath: "/tmp", isDirectory: true)),
      code: "product.reset_target_invalid"
    )
    assertResetError(
      try ProductDataResetService(root: URL(fileURLWithPath: "/Users", isDirectory: true)),
      code: "product.reset_target_invalid"
    )
  }

  func testFirstConfirmationLocksSecondStepAndExposesCurrentCountdown() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    var current = Date(timeIntervalSince1970: 100)
    let service = try ProductDataResetService(
      root: root,
      now: { current },
      secondConfirmationDelay: 5,
      confirmationLifetime: 20
    )
    let challenge = try service.confirmFirst()

    XCTAssertEqual(challenge.secondsUntilUnlocked(at: current), 5)
    XCTAssertFalse(challenge.isUnlocked(at: current))
    XCTAssertEqual(
      service.confirmationState,
      .waitingForSecondConfirmation(challenge)
    )
    let invalidConfirmationValue = "wrong-confirmation"
    assertResetError(
      try service.confirmSecond(token: invalidConfirmationValue),
      code: "product.reset_confirmation_invalid"
    )
    current = current.addingTimeInterval(4.9)
    assertResetError(
      try service.confirmSecond(token: challenge.token),
      code: "product.reset_confirmation_locked"
    )
    current = current.addingTimeInterval(0.1)
    XCTAssertEqual(challenge.secondsUntilUnlocked(at: current), 0)
    XCTAssertTrue(challenge.isUnlocked(at: current))
  }

  func testExpiredTokenMustStartASecondConfirmation() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    var current = Date(timeIntervalSince1970: 200)
    let service = try ProductDataResetService(
      root: root,
      now: { current },
      secondConfirmationDelay: 5,
      confirmationLifetime: 10
    )
    let challenge = try service.confirmFirst()
    current = current.addingTimeInterval(11)

    assertResetError(
      try service.confirmSecond(token: challenge.token),
      code: "product.reset_confirmation_expired"
    )
    XCTAssertEqual(service.confirmationState, .awaitingFirstConfirmation)
  }

  func testConfirmationStateLazilyPrunesExpiredChallenge() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    var current = Date(timeIntervalSince1970: 250)
    let service = try ProductDataResetService(
      root: root,
      now: { current },
      secondConfirmationDelay: 1,
      confirmationLifetime: 3
    )
    _ = try service.confirmFirst()
    current = current.addingTimeInterval(4)

    XCTAssertEqual(service.confirmationState, .awaitingFirstConfirmation)
  }

  func testSecondConfirmationTokenIsSingleUseUnderConcurrency() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    try Data("data".utf8).write(to: root.appendingPathComponent("state.json"))
    let service = try ProductDataResetService(
      root: root,
      now: { Date(timeIntervalSince1970: 400) },
      secondConfirmationDelay: 0,
      confirmationLifetime: 30
    )
    let challenge = try service.confirmFirst()
    let outcomes = ResetOutcomeBox(count: 2)

    DispatchQueue.concurrentPerform(iterations: 2) { index in
      let outcome: Result<ProductDataResetResult, Error>
      do {
        outcome = .success(try service.confirmSecond(token: challenge.token))
      } catch {
        outcome = .failure(error)
      }
      outcomes.set(outcome, at: index)
    }

    let successes = outcomes.values.compactMap { outcome -> ProductDataResetResult? in
      guard case .success(let result)? = outcome else { return nil }
      return result
    }
    let failures = outcomes.values.compactMap { outcome -> String? in
      guard case .failure(let error)? = outcome else { return nil }
      return (error as? MikroKhorosError)?.issue.code
    }
    XCTAssertEqual(successes.count, 1)
    XCTAssertEqual(failures, ["product.reset_confirmation_required"])
  }

  func testChallengeBecomesStaleWhenAnotherHostChangesRoot() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    try Data("before".utf8).write(to: root.appendingPathComponent("state.json"))
    var current = Date(timeIntervalSince1970: 500)
    let firstHost = try ProductDataResetService(
      root: root,
      now: { current },
      secondConfirmationDelay: 1,
      confirmationLifetime: 30
    )
    let challenge = try firstHost.confirmFirst()
    let secondHost = try ProductDataResetService(
      root: root,
      now: { current },
      secondConfirmationDelay: 0,
      confirmationLifetime: 30
    )
    _ = try secondHost.resetNonInteractive(destructive: true, confirmed: true)
    current = current.addingTimeInterval(1)

    assertResetError(
      try firstHost.confirmSecond(token: challenge.token),
      code: "product.reset_confirmation_stale"
    )
    XCTAssertEqual(firstHost.confirmationState, .awaitingFirstConfirmation)
  }

  func testChallengeBecomesStaleAfterAnotherHostResetsAnEmptyRoot() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    var current = Date(timeIntervalSince1970: 550)
    let firstHost = try ProductDataResetService(
      root: root,
      now: { current },
      secondConfirmationDelay: 0,
      confirmationLifetime: 30
    )
    let challenge = try firstHost.confirmFirst()
    let secondHost = try ProductDataResetService(
      root: root,
      now: { current },
      secondConfirmationDelay: 0,
      confirmationLifetime: 30
    )
    _ = try secondHost.resetNonInteractive(destructive: true, confirmed: true)
    current = current.addingTimeInterval(1)

    assertResetError(
      try firstHost.confirmSecond(token: challenge.token),
      code: "product.reset_confirmation_stale"
    )
  }

  func testResetRemovesAllDataAndReturnsFreshFirstRunState() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let nested = root.appendingPathComponent("worlds", isDirectory: true)
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    try Data("old configuration".utf8)
      .write(to: root.appendingPathComponent("config.json"))
    try Data("old world".utf8)
      .write(to: nested.appendingPathComponent("old.json"))
    try Data("hidden old data".utf8)
      .write(to: root.appendingPathComponent(".old-state"))

    var current = Date(timeIntervalSince1970: 300)
    let service = try ProductDataResetService(root: root, now: { current })
    let preview = try service.preview()
    XCTAssertEqual(preview.dataEntryCount, 3)
    XCTAssertTrue(preview.containsData)
    let challenge = try service.confirmFirst()
    current = current.addingTimeInterval(5)
    let result = try service.confirmSecond(token: challenge.token)

    XCTAssertTrue(result.removedExistingData)
    XCTAssertEqual(result.state.configuration, .defaults)
    XCTAssertTrue(result.state.inventory.objects.isEmpty)
    XCTAssertEqual(result.state.inventory.folders.count, 1)
    XCTAssertTrue(result.state.agents.agents.isEmpty)
    XCTAssertTrue(result.state.worlds.worlds.isEmpty)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil), [])
    let inventory = try InventoryStore(url: root.appendingPathComponent("inventory.json")).document
    XCTAssertTrue(inventory.objects.isEmpty)
    XCTAssertEqual(inventory.folders.count, 1)
    XCTAssertTrue(
      try AgentStore(url: root.appendingPathComponent("agents.json")).document.agents.isEmpty)
    XCTAssertTrue(
      try WorldCatalogStore(url: root.appendingPathComponent("worlds/index.json")).document.worlds
        .isEmpty)
    XCTAssertEqual(
      try ConfigurationStore.load(from: root.appendingPathComponent("config.json")), .defaults)
  }

  func testNoninteractiveResetRequiresBothExplicitSafetyFlagsAndIsIdempotent() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    try Data("data".utf8).write(to: root.appendingPathComponent("state.json"))
    let service = try ProductDataResetService(root: root)

    assertResetError(
      try service.resetNonInteractive(destructive: false, confirmed: true),
      code: "product.reset_confirmation_required"
    )
    assertResetError(
      try service.resetNonInteractive(destructive: true, confirmed: false),
      code: "product.reset_confirmation_required"
    )
    let first = try service.resetNonInteractive(destructive: true, confirmed: true)
    XCTAssertTrue(first.removedExistingData)
    XCTAssertEqual(service.confirmationState, .completed(first))
    try service.recoverPending()
    let second = try service.resetNonInteractive(destructive: true, confirmed: true)
    XCTAssertFalse(second.removedExistingData)
    try service.recoverPending()
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil), [])
  }

  func testCompletedStateIsInvalidatedWhenNewDataAppears() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let service = try ProductDataResetService(root: root)
    let result = try service.resetNonInteractive(destructive: true, confirmed: true)
    XCTAssertEqual(service.confirmationState, .completed(result))

    try Data("new data".utf8).write(to: root.appendingPathComponent("new.json"))

    XCTAssertEqual(service.confirmationState, .awaitingFirstConfirmation)
  }

  func testHeldLockRecoveryRunsBeforeStoreLoading() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let id = InventoryIdentity.make()
    let stage = try makeInterruptedReset(root: root, id: id, state: "staged")
    let lock = try ProductStateLock(root: root)

    try ProductDataResetService.recoverPending(root: root, whileHolding: lock)

    XCTAssertFalse(FileManager.default.fileExists(atPath: stage.path))
    XCTAssertEqual(
      try Data(contentsOf: root.appendingPathComponent("state.json")),
      Data("recovered".utf8)
    )
  }

  func testClosureRecoveryKeepsLockHeldWhileLoadingStores() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let loaded = try ProductDataResetService.withRecoveredPendingReset(root: root) { lock in
      XCTAssertNotNil(lock)
      XCTAssertThrowsError(
        try ProductStateLock(root: root, acquisitionTimeout: 0)
      ) { error in
        XCTAssertEqual(error as? ProductStateLockError, .timedOut)
      }
      return !FileManager.default.fileExists(
        atPath: root.appendingPathComponent("missing-first-run-file.json").path
      )
    }
    XCTAssertTrue(loaded)
  }

  func testStartupRecoveryRestoresPendingTransactionBeforeReadingProductData() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let target = root.appendingPathComponent("config.json")
    try Data("before".utf8).write(to: target)

    // Leave a prepared transaction behind exactly as a crashed writer would:
    // the product document has been changed, but the transaction has not been
    // committed or rolled back yet.
    do {
      let lock = try ProductStateLock(root: root)
      let transaction = try ProductStateTransaction.begin(
        targets: [target],
        root: root
      )
      try Data("after".utf8).write(to: target)
      withExtendedLifetime(transaction) {}
      withExtendedLifetime(lock) {}
    }

    let recovered = try ProductDataResetService.withRecoveredPendingReset(root: root) { _ in
      try Data(contentsOf: target)
    }
    XCTAssertEqual(recovered, Data("before".utf8))
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: root.appendingPathComponent("transactions", isDirectory: true).path
      )
    )
  }

  func testTwoIndependentHostsRacingSecondConfirmationOnlyOneCanReset() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    try Data("before".utf8).write(to: root.appendingPathComponent("state.json"))
    let clock = Date(timeIntervalSince1970: 650)
    let firstHost = try ProductDataResetService(
      root: root,
      now: { clock },
      secondConfirmationDelay: 0,
      confirmationLifetime: 30
    )
    let secondHost = try ProductDataResetService(
      root: root,
      now: { clock },
      secondConfirmationDelay: 0,
      confirmationLifetime: 30
    )
    let firstChallenge = try firstHost.confirmFirst()
    let secondChallenge = try secondHost.confirmFirst()
    let outcomes = ResetOutcomeBox(count: 2)

    DispatchQueue.concurrentPerform(iterations: 2) { index in
      let outcome: Result<ProductDataResetResult, Error>
      do {
        let challenge = index == 0 ? firstChallenge : secondChallenge
        let service = index == 0 ? firstHost : secondHost
        outcome = .success(try service.confirmSecond(token: challenge.token))
      } catch {
        outcome = .failure(error)
      }
      outcomes.set(outcome, at: index)
    }

    let successes = outcomes.values.compactMap { outcome -> ProductDataResetResult? in
      guard case .success(let result)? = outcome else { return nil }
      return result
    }
    let failures = outcomes.values.compactMap { outcome -> String? in
      guard case .failure(let error)? = outcome else { return nil }
      return (error as? MikroKhorosError)?.issue.code
    }
    XCTAssertEqual(successes.count, 1)
    XCTAssertEqual(failures, ["product.reset_confirmation_stale"])
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil), []
    )
  }

  func testResetSurfacesRecoveryRequiredInsteadOfSuppressingRecoveryFailure() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let id = InventoryIdentity.make()
    _ = try makeInterruptedReset(root: root, id: id, state: "staged")
    // A same-named destination prevents rollback from silently overwriting
    // product data. The durable marker remains for an explicit recovery path.
    try Data("destination".utf8).write(to: root.appendingPathComponent("state.json"))
    let service = try ProductDataResetService(root: root)

    assertResetError(
      try service.resetNonInteractive(destructive: true, confirmed: true),
      code: "product.reset_recovery_required"
    )
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: root.deletingLastPathComponent()
          .appendingPathComponent(".\(root.lastPathComponent).reset.json").path
      )
    )
  }

  #if !os(Windows)
    func testRejectsSymlinkedResetSupportPath() throws {
      let root = try makeRoot()
      defer { try? FileManager.default.removeItem(at: root) }
      let marker = root.deletingLastPathComponent()
        .appendingPathComponent(".\(root.lastPathComponent).reset.json")
      let outside = root.deletingLastPathComponent()
        .appendingPathComponent("reset-outside-\(UUID().uuidString)")
      defer { try? FileManager.default.removeItem(at: outside) }
      try Data("outside".utf8).write(to: outside)
      try FileManager.default.createSymbolicLink(at: marker, withDestinationURL: outside)
      let service = try ProductDataResetService(root: root)

      assertResetError(
        try service.resetNonInteractive(destructive: true, confirmed: true),
        code: "product.reset_recovery_required"
      )
      XCTAssertEqual(try Data(contentsOf: outside), Data("outside".utf8))
    }
  #endif

  private func makeInterruptedReset(
    root: URL,
    id: String,
    state: String
  ) throws -> URL {
    let parent = root.deletingLastPathComponent()
    let stage = parent.appendingPathComponent(
      ".\(root.lastPathComponent).reset-\(id)",
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
    try Data("recovered".utf8).write(to: stage.appendingPathComponent("state.json"))
    let marker = parent.appendingPathComponent(
      ".\(root.lastPathComponent).reset.json"
    )
    let markerObject: [String: Any] = [
      "id": id,
      "rootPath": root.path,
      "stagePath": stage.path,
      "state": state,
      "createdAt": "2026-01-01T00:00:00Z",
    ]
    let markerData = try JSONSerialization.data(withJSONObject: markerObject)
    try markerData.write(to: marker)
    return stage
  }
}

private final class ResetOutcomeBox: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [Result<ProductDataResetResult, Error>?]

  init(count: Int) {
    storage = Array(repeating: nil, count: count)
  }

  func set(_ outcome: Result<ProductDataResetResult, Error>, at index: Int) {
    lock.lock()
    storage[index] = outcome
    lock.unlock()
  }

  var values: [Result<ProductDataResetResult, Error>?] {
    lock.lock()
    defer { lock.unlock() }
    return storage
  }
}
