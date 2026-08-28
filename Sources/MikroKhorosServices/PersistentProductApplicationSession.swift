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
import MikroKhorosTemplates

/// The application-session boundary for long-lived local hosts.
///
/// `ProductReadContext` remains deliberately read-only with respect to the
/// product catalog: opening it must not seed built-ins or rewrite Inventory.
/// A session is the explicit application entry point that may perform the
/// one-time first-run bootstrap. It acquires the canonical product lock for
/// recovery and bootstrap, releases that lock before the caller starts a
/// long-lived console, and then opens short authoritative read contexts for
/// individual reads. This keeps a console's command worker able to acquire
/// the product lock for mutations while every form/completion read still
/// observes one coherent, recovered product snapshot.
public final class PersistentProductApplicationSession: @unchecked Sendable {
  public let layout: ProductLayout

  private let acquisitionTimeout: TimeInterval
  private let retryInterval: TimeInterval

  /// Opens a session, recovers pending product work, and runs the persistent
  /// built-in bootstrap exactly once for this session.
  ///
  /// The lock is intentionally held only around recovery/bootstrap. Keeping a
  /// product lock for the lifetime of an interactive console would deadlock
  /// its queued mutations and would make the session an accidental global
  /// write barrier.
  public init(
    layout: ProductLayout,
    acquisitionTimeout: TimeInterval = 30,
    retryInterval: TimeInterval = 0.05
  ) throws {
    self.layout = layout
    self.acquisitionTimeout =
      acquisitionTimeout.isFinite
      ? min(max(acquisitionTimeout, 0), 30)
      : 30
    self.retryInterval =
      retryInterval.isFinite
      ? min(max(retryInterval, 0.005), 0.25)
      : 0.05

    let lock = try ProductStateLock(
      root: layout.canonicalRoot,
      acquisitionTimeout: self.acquisitionTimeout,
      retryInterval: self.retryInterval
    )
    defer { withExtendedLifetime(lock) {} }
    try lock.validate(protecting: layout.canonicalRoot)

    // PersistentProductBootstrapService owns the same recovery-before-load
    // order as other application entry points and reuses this exact lock.
    _ = try PersistentProductBootstrapService(layout: layout).bootstrap(
      whileHolding: lock
    )
  }

  /// Performs an authoritative read against the canonical product tree.
  ///
  /// The supplied context owns a read lock for the duration of `body`, and
  /// releases it before this method returns. The context is not retained, so
  /// returned values are snapshots rather than a hidden mutable store shared
  /// with a later command.
  @discardableResult
  public func withAuthoritativeRead<Value>(
    _ body: (ProductReadContext) throws -> Value
  ) throws -> Value {
    let context = try ProductReadContext(
      layout: layout,
      acquisitionTimeout: acquisitionTimeout,
      retryInterval: retryInterval
    )
    return try body(context)
  }

  /// Reads the current configuration under the session's authoritative read
  /// boundary.
  public func configuration() throws -> RuntimeConfiguration {
    try withAuthoritativeRead { try $0.configuration() }
  }

  /// Reads the current Inventory store under the session's authoritative read
  /// boundary. The returned store is a snapshot and must not be retained as a
  /// write authority after the read closure has finished.
  public func inventoryStore() throws -> InventoryStore {
    try withAuthoritativeRead { try $0.inventoryStore() }
  }

  /// Reads the current agent store under the session's authoritative read
  /// boundary.
  public func agentStore() throws -> AgentStore {
    try withAuthoritativeRead { try $0.agentStore() }
  }

  /// Reads the current World catalog under the session's authoritative read
  /// boundary.
  public func catalog() throws -> WorldCatalogStore {
    try withAuthoritativeRead { try $0.catalog() }
  }

  /// Reads one exact World runtime from a recovered snapshot.
  public func worldRuntime(worldID: String) throws -> WorldRuntime {
    try withAuthoritativeRead { try $0.worldRuntime(worldID: worldID) }
  }
}
