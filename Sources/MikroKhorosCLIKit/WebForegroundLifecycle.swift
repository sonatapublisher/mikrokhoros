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

import Dispatch
import Foundation
import MikroKhorosServices

#if os(Windows)
  import WinSDK
#elseif canImport(Darwin)
  import Darwin
#else
  import Glibc
#endif

/// A process-level termination request that can be delivered to the
/// foreground web command.  The web server itself does not own these signals;
/// this type keeps process lifetime in the CLI layer.
public enum WebTerminationSignal: Equatable, Sendable {
  case interrupt
  case terminate
  case hangup
  case quit

  /// The conventional status returned when the signal is handled gracefully.
  public var exitStatus: Int {
    switch self {
    case .interrupt: 130
    case .terminate: 143
    case .hangup: 129
    case .quit: 131
    }
  }

  #if !os(Windows)
    fileprivate var posixNumber: Int32 {
      switch self {
      case .interrupt: SIGINT
      case .terminate: SIGTERM
      case .hangup: SIGHUP
      case .quit: SIGQUIT
      }
    }
  #endif
}

/// Failures encountered while taking ownership of process termination
/// signals.  This is deliberately a small, typed error: the CLI can report
/// that foreground ownership could not be established without exposing a
/// platform error string (or relying on a best-effort signal installation).
public enum WebTerminationSignalSourceError: Error, Equatable, Sendable {
  case installationFailed
}

/// An injectable source of process termination events.
///
/// Implementations must arrange that `install` does not leave the process
/// with a permanently ignored signal when `restore` is called.  The callback
/// may be invoked from a dispatch queue or a platform console-control thread,
/// so callers must not assume a particular executor.
public protocol WebTerminationSignalSource: AnyObject, Sendable {
  func install(handler: @escaping @Sendable (WebTerminationSignal) -> Void) throws
  func restore()
}

/// The result of running a foreground local web host.
public enum WebForegroundResult: Equatable, Sendable {
  /// The serving API returned by itself (normally a test host or a startup
  /// failure handled by the caller).
  case completed

  /// The first process termination signal was handled and the web host was
  /// stopped before returning to the command executor.
  case terminated(signal: WebTerminationSignal)

  public var exitStatus: Int {
    switch self {
    case .completed: 0
    case .terminated(let signal): signal.exitStatus
    }
  }
}

/// Owns the foreground lifetime of `khoros web`.
///
/// This coordinator deliberately sits in `MikroKhorosCLIKit` rather than in
/// `KhorosWebServer`: embedded callers can continue to use the transport's
/// `serve`/`stop` boundary without changing process-global signal handlers.
public final class ForegroundWebLifecycle: @unchecked Sendable {
  private let webHost: any KhorosWebServing
  private let signalSource: any WebTerminationSignalSource
  private let onStopping: @Sendable () -> Void
  private let forceTermination: @Sendable (WebTerminationSignal) -> Void
  private let stateLock = NSLock()

  private var isRunning = false
  private var firstSignalReceived = false
  private var receivedSignal: WebTerminationSignal?
  private var stoppingNotified = false
  private var cancellationRequested = false
  private var signalSourceInstalled = false
  private var signalSourceRestored = false
  private var servingTask: Task<WebServeOutcome, Never>?
  private var stopTask: Task<Void, Never>?
  private var eventContinuation: AsyncStream<Event>.Continuation?

  public init(
    webHost: any KhorosWebServing,
    signalSource: any WebTerminationSignalSource = ProcessWebTerminationSignalSource(),
    onStopping: @escaping @Sendable () -> Void = {},
    forceTermination: @escaping @Sendable (WebTerminationSignal) -> Void =
      ProcessWebTerminationSignalSource.forceTermination
  ) {
    self.webHost = webHost
    self.signalSource = signalSource
    self.onStopping = onStopping
    self.forceTermination = forceTermination
  }

  /// Starts and owns one foreground serving invocation.
  ///
  /// The termination source is installed before `serve` begins.  A serving
  /// host that returns normally produces `.completed`; a first signal asks
  /// the host to stop, waits for `serve` to finish, and produces
  /// `.terminated`.  No process exit occurs on this path, which makes the
  /// coordinator suitable for unit and integration tests.
  public func run(
    _ request: WebLaunchRequest,
    onLaunch: @escaping @Sendable (URL) -> Void
  ) async throws -> WebForegroundResult {
    try beginRun()
    defer { endRun() }

    let eventStream = makeEventStream()
    return try await withTaskCancellationHandler(
      operation: {
        do {
          try signalSource.install { [weak self] signal in
            self?.receive(signal)
          }
          markSignalSourceInstalled()
        } catch {
          // An implementation may have installed a subset of its handlers
          // before discovering an error.  Always give it the opportunity to
          // restore the process state before surfacing the typed failure.
          signalSource.restore()
          throw error
        }

        defer {
          clearSignalContinuation()
          restoreSignalSourceIfNeeded()
        }

        // Cancellation can race signal installation.  In particular, do not
        // create a serving task after the caller has cancelled: a host that
        // has not reached reserve/bind must never bind after run is already
        // unwinding.
        if Task.isCancelled { requestCancellation() }
        if let signal = terminationSignal() {
          notifyStopping()
          await stopOnce()
          return .terminated(signal: signal)
        }
        guard !isCancellationRequested() else {
          await stopOnce()
          throw CancellationError()
        }

        let serverTask = Task<WebServeOutcome, Never> { [webHost, weak self] in
          let outcome: WebServeOutcome
          do {
            // A signal can arrive after the coordinator's preflight check but
            // before this child task is scheduled.  Keep the cancellation
            // check at the final boundary before entering the service so a
            // cancellation-aware host cannot reserve its listener after the
            // foreground command has already begun shutting down.
            try Task.checkCancellation()
            try await webHost.serve(request, onLaunch: onLaunch)
            outcome = WebServeOutcome(error: nil)
          } catch {
            outcome = WebServeOutcome(error: error)
          }
          self?.publish(.served(outcome))
          return outcome
        }
        setServingTask(serverTask)

        var iterator = eventStream.makeAsyncIterator()
        let event = await iterator.next()

        guard let event else {
          // Cancellation may cancel the racing child tasks before they can
          // report an event.  Stop the host explicitly and preserve the
          // caller's cancellation semantics after cleanup.
          cancelServingTask()
          await stopOnce()
          _ = await serverTask.value
          throw CancellationError()
        }

        // A cancellation-aware host can finish its serve task immediately
        // after the signal callback cancels it.  In that race the `.served`
        // event may be queued ahead of `.signal`; consult the shared signal
        // state before interpreting any event so the first signal cannot be
        // lost and the listener is always stopped.
        if let signal = terminationSignal() {
          notifyStopping()
          cancelServingTask()
          await stopOnce()
          _ = await serverTask.value
          return .terminated(signal: signal)
        }

        if Task.isCancelled {
          cancelServingTask()
          await stopOnce()
          _ = await serverTask.value
          throw CancellationError()
        }

        switch event {
        case .served(let outcome):
          if let error = outcome.error { throw error }
          return .completed

        case .signal(let signal):
          notifyStopping()
          cancelServingTask()
          await stopOnce()
          // `stop()` is intentionally not considered complete until the
          // serving task has observed the closed listener and released all of
          // its resources.
          _ = await serverTask.value
          return .terminated(signal: signal)

        case .streamEnded:
          cancelServingTask()
          await stopOnce()
          _ = await serverTask.value
          throw CancellationError()

        case .cancelled:
          if terminationSignal() != nil { notifyStopping() }
          cancelServingTask()
          await stopOnce()
          _ = await serverTask.value
          throw CancellationError()
        }
      },
      onCancel: { [weak self] in
        // This callback must be synchronous.  Marking cancellation and
        // cancelling the serving task here closes the race in which a signal
        // arrives before the host has reserved its listener; the operation
        // above performs and awaits the actual asynchronous stop.
        self?.requestCancellation()
      }
    )
  }

  private func beginRun() throws {
    stateLock.lock()
    defer { stateLock.unlock() }
    guard !isRunning else { throw WebServingError.alreadyRunning }
    isRunning = true
    firstSignalReceived = false
    receivedSignal = nil
    stoppingNotified = false
    cancellationRequested = false
    signalSourceInstalled = false
    signalSourceRestored = false
    servingTask = nil
    stopTask = nil
  }

  private func endRun() {
    stateLock.lock()
    isRunning = false
    firstSignalReceived = false
    receivedSignal = nil
    stoppingNotified = false
    cancellationRequested = false
    signalSourceInstalled = false
    signalSourceRestored = false
    servingTask = nil
    stopTask = nil
    eventContinuation = nil
    stateLock.unlock()
  }

  private func makeEventStream() -> AsyncStream<Event> {
    AsyncStream { continuation in
      stateLock.lock()
      eventContinuation = continuation
      stateLock.unlock()
    }
  }

  private func clearSignalContinuation() {
    stateLock.lock()
    let continuation = eventContinuation
    eventContinuation = nil
    stateLock.unlock()
    continuation?.finish()
  }

  private func receive(_ signal: WebTerminationSignal) {
    stateLock.lock()
    if firstSignalReceived {
      stateLock.unlock()

      // A second signal is the explicit force-exit path.  Restore the
      // platform default before invoking it so a POSIX `raise` cannot be
      // swallowed by our temporary handler.
      restoreSignalSourceIfNeeded()
      forceTermination(signal)
      return
    }
    firstSignalReceived = true
    receivedSignal = signal
    cancellationRequested = true
    let servingTask = self.servingTask
    let continuation = eventContinuation
    stateLock.unlock()
    // Cancellation is intentionally requested before yielding the event.  A
    // signal callback can run on another queue while serve is still in its
    // startup path, and the task must observe cancellation before reserve.
    servingTask?.cancel()
    continuation?.yield(.signal(signal))
  }

  private func requestCancellation() {
    stateLock.lock()
    cancellationRequested = true
    let servingTask = self.servingTask
    let continuation = eventContinuation
    stateLock.unlock()
    servingTask?.cancel()
    continuation?.yield(.cancelled)
  }

  private func isCancellationRequested() -> Bool {
    stateLock.withLock { cancellationRequested }
  }

  private func markSignalSourceInstalled() {
    stateLock.withLock {
      signalSourceInstalled = true
      signalSourceRestored = false
    }
  }

  private func restoreSignalSourceIfNeeded() {
    let shouldRestore = stateLock.withLock { () -> Bool in
      guard signalSourceInstalled, !signalSourceRestored else { return false }
      signalSourceRestored = true
      return true
    }
    if shouldRestore { signalSource.restore() }
  }

  private func terminationSignal() -> WebTerminationSignal? {
    stateLock.withLock { receivedSignal }
  }

  private func notifyStopping() {
    let shouldNotify = stateLock.withLock { () -> Bool in
      guard !stoppingNotified else { return false }
      stoppingNotified = true
      return true
    }
    if shouldNotify { onStopping() }
  }

  private func setServingTask(_ task: Task<WebServeOutcome, Never>) {
    let shouldCancel = stateLock.withLock { () -> Bool in
      servingTask = task
      return cancellationRequested
    }
    if shouldCancel { task.cancel() }
  }

  private func cancelServingTask() {
    let task = stateLock.withLock { () -> Task<WebServeOutcome, Never>? in
      cancellationRequested = true
      return servingTask
    }
    task?.cancel()
  }

  private func publish(_ event: Event) {
    stateLock.lock()
    let continuation = eventContinuation
    stateLock.unlock()
    continuation?.yield(event)
  }

  private func stopOnce() async {
    let task = stateLock.withLock { () -> Task<Void, Never> in
      if let stopTask { return stopTask }
      let stopTask = Task { [webHost] in await webHost.stop() }
      self.stopTask = stopTask
      return stopTask
    }
    await task.value
  }

  private enum Event: Sendable {
    case served(WebServeOutcome)
    case signal(WebTerminationSignal)
    case streamEnded
    case cancelled
  }

}

private struct WebServeOutcome: @unchecked Sendable {
  let error: (any Error)?
}

/// The process-global signal implementation used by the executable's
/// foreground web command.  It is intentionally separate from the terminal
/// raw-mode backend used by the interactive console.
public final class ProcessWebTerminationSignalSource: WebTerminationSignalSource,
  @unchecked Sendable
{
  private let lock = NSLock()
  private var handler: (@Sendable (WebTerminationSignal) -> Void)?

  #if os(Windows)
    private static let registry = ConsoleControlRegistry()
    private static let registrationAPI = ConsoleControlRegistrationAPI()
    // SetConsoleCtrlHandler registers a process-global callback.  The lock
    // must therefore be process-global too: two source instances must not
    // both observe an empty per-instance `installed` flag and register the
    // same callback twice.
    private static let registrationLock = NSLock()
    private var installed = false

    private static let consoleHandler: PHANDLER_ROUTINE = { controlType in
      let signal: WebTerminationSignal
      switch controlType {
      case DWORD(CTRL_C_EVENT), DWORD(CTRL_BREAK_EVENT):
        signal = .interrupt
      case DWORD(CTRL_CLOSE_EVENT), DWORD(CTRL_LOGOFF_EVENT), DWORD(CTRL_SHUTDOWN_EVENT):
        signal = .terminate
      default:
        return false
      }
      registry.lock.lock()
      let source = registry.source
      registry.lock.unlock()
      // Returning false is important when ownership has already been
      // removed (or was never installed): Windows must continue dispatching
      // the control event instead of allowing a stale global callback to
      // swallow Ctrl-C.
      return WindowsBool(source?.deliver(signal) ?? false)
    }

    public init() {}

    public func install(handler: @escaping @Sendable (WebTerminationSignal) -> Void) throws {
      Self.registrationLock.lock()
      defer { Self.registrationLock.unlock() }
      guard restoreLocked() else {
        // A failed removal means the previous callback is still registered.
        // Do not overwrite its ownership or register a duplicate callback.
        throw WebTerminationSignalSourceError.installationFailed
      }

      Self.registry.lock.lock()
      let existingOwner = Self.registry.source
      Self.registry.lock.unlock()
      guard existingOwner == nil || existingOwner === self else {
        // Another source still owns the process-global callback.  Its
        // removal may have failed, so retaining that ownership is safer than
        // replacing it or adding a duplicate registration.
        throw WebTerminationSignalSourceError.installationFailed
      }

      lock.lock()
      self.handler = handler
      lock.unlock()

      Self.registry.lock.lock()
      Self.registry.source = self
      Self.registry.lock.unlock()
      let registrationSucceeded = Self.setConsoleCtrlHandler(add: true)
      lock.lock()
      installed = registrationSucceeded
      lock.unlock()
      if !registrationSucceeded {
        Self.registry.lock.lock()
        if Self.registry.source === self { Self.registry.source = nil }
        Self.registry.lock.unlock()
        lock.lock()
        self.handler = nil
        lock.unlock()
        throw WebTerminationSignalSourceError.installationFailed
      }
    }

    public func restore() {
      Self.registrationLock.lock()
      defer { Self.registrationLock.unlock() }
      restoreLocked()
    }

    @discardableResult
    private func restoreLocked() -> Bool {
      lock.lock()
      let wasInstalled = installed
      lock.unlock()
      guard wasInstalled else {
        lock.lock()
        handler = nil
        lock.unlock()
        Self.registry.lock.lock()
        if Self.registry.source === self { Self.registry.source = nil }
        Self.registry.lock.unlock()
        return true
      }

      // Keep all ownership state intact until the operating system confirms
      // removal.  In particular, never clear `installed` before this call:
      // doing so would allow a subsequent install to register a duplicate
      // process-global callback while the original one is still active.
      guard Self.setConsoleCtrlHandler(add: false) else {
        // The OS still owns the callback, so retain `installed` and the
        // registry owner to prevent a duplicate registration.  The previous
        // lifecycle callback is no longer safe to invoke after teardown,
        // however; returning false from `consoleHandler` lets Windows apply
        // its normal Ctrl-C/Ctrl-Break dispatch instead of swallowing it.
        lock.lock()
        handler = nil
        lock.unlock()
        return false
      }

      lock.lock()
      installed = false
      handler = nil
      lock.unlock()
      Self.registry.lock.lock()
      if Self.registry.source === self { Self.registry.source = nil }
      Self.registry.lock.unlock()
      return true
    }

    public static func forceTermination(_ signal: WebTerminationSignal) {
      // The handler has already been removed by the coordinator.  Exiting
      // here is equivalent to the default console-control action and is only
      // reached for a second signal; tests inject a non-exiting closure.
      exit(Int32(signal.exitStatus))
    }

    private func deliver(_ signal: WebTerminationSignal) -> Bool {
      lock.lock()
      let handler = self.handler
      lock.unlock()
      guard let handler else { return false }
      handler(signal)
      return true
    }

    /// Exercises the exact Windows callback result without generating a
    /// process-wide console event.  Kept internal so production callers
    /// cannot use it as a signal API.  It is available in release test builds
    /// as well as debug builds so the Windows lifecycle contract cannot drift
    /// between the two configurations.
    internal static func consoleControlResultForTesting(_ controlType: DWORD) -> Bool {
      consoleHandler(controlType).boolValue
    }

    /// Installs a synchronous registration seam for lifecycle tests.  The
    /// seam is internal and only controls whether the add/remove operation is
    /// reported as successful; production builds always use the real Windows
    /// API because no override is installed.
    internal static func setConsoleControlRegistrationOverrideForTesting(
      _ override: (@Sendable (Bool) -> Bool)?
    ) {
      registrationAPI.setOverride(override)
    }

    private final class ConsoleControlRegistry: @unchecked Sendable {
      let lock = NSLock()
      // Keep an active owner alive until SetConsoleCtrlHandler confirms
      // removal.  A weak reference could disappear after a failed removal,
      // leaving the OS callback registered with no owner and allowing a new
      // source to add a duplicate callback.
      var source: ProcessWebTerminationSignalSource?
    }

    private final class ConsoleControlRegistrationAPI: @unchecked Sendable {
      private let lock = NSLock()
      private var override: (@Sendable (Bool) -> Bool)?

      func setOverride(_ override: (@Sendable (Bool) -> Bool)?) {
        lock.withLock { self.override = override }
      }

      func overrideValue() -> (@Sendable (Bool) -> Bool)? {
        lock.withLock { override }
      }
    }

    private static func setConsoleCtrlHandler(add: Bool) -> Bool {
      if let override = registrationAPI.overrideValue() {
        return override(add)
      }
      return SetConsoleCtrlHandler(Self.consoleHandler, add)
    }
  #else
    private typealias POSIXSignalHandler = @convention(c) (Int32) -> Void
    private var signalSources: [DispatchSourceSignal] = []
    private var previousHandlers: [(Int32, POSIXSignalHandler?)] = []

    private static let definitions: [(Int32, WebTerminationSignal)] = [
      (SIGINT, .interrupt),
      (SIGTERM, .terminate),
      (SIGHUP, .hangup),
      (SIGQUIT, .quit),
    ]

    public init() {}

    public func install(handler: @escaping @Sendable (WebTerminationSignal) -> Void) throws {
      restore()
      lock.lock()
      self.handler = handler
      do {
        for (number, signal) in Self.definitions {
          let previous = try DarwinOrGlibc.installIgnoringSignal(number)
          previousHandlers.append((number, previous))
          let source = DispatchSource.makeSignalSource(
            signal: number,
            queue: DispatchQueue.global(qos: .userInitiated)
          )
          source.setEventHandler { [weak self] in
            self?.deliver(signal)
          }
          source.resume()
          signalSources.append(source)
        }
      } catch {
        lock.unlock()
        restore()
        throw error
      }
      lock.unlock()
    }

    public func restore() {
      lock.lock()
      let sources = signalSources
      signalSources.removeAll()
      let previous = previousHandlers
      previousHandlers.removeAll()
      handler = nil
      lock.unlock()

      for source in sources { source.cancel() }
      for (number, previousHandler) in previous {
        _ = DarwinOrGlibc.signal(number, previousHandler)
      }
    }

    public static func forceTermination(_ signal: WebTerminationSignal) {
      // The coordinator restores its dispatch sources first.  Explicitly set
      // the target signal to the platform default before raising it so a
      // caller's previous custom handler cannot swallow the force-exit path.
      _ = DarwinOrGlibc.signal(signal.posixNumber, SIG_DFL)
      _ = DarwinOrGlibc.raise(signal.posixNumber)
    }

    private func deliver(_ signal: WebTerminationSignal) {
      lock.lock()
      let handler = self.handler
      lock.unlock()
      handler?(signal)
    }
  #endif
}

// Darwin and Glibc expose the same C calls but Swift imports them from
// different modules.  Keeping the spelling behind one tiny facade prevents
// platform-specific implementation details from leaking into the lifecycle.
#if os(Windows)
  private enum DarwinOrGlibc {}
#elseif canImport(Darwin)
  private enum DarwinOrGlibc {
    static func installIgnoringSignal(_ number: Int32) throws
      -> (@convention(c) (Int32) -> Void)?
    {
      Darwin.errno = 0
      let previous = Darwin.signal(number, SIG_IGN)
      guard Darwin.errno == 0 else {
        throw WebTerminationSignalSourceError.installationFailed
      }
      return previous
    }

    static func signal(
      _ number: Int32,
      _ handler: (@convention(c) (Int32) -> Void)?
    ) -> (@convention(c) (Int32) -> Void)? {
      Darwin.signal(number, handler)
    }

    static func raise(_ number: Int32) -> Int32 { Darwin.raise(number) }
  }
#else
  private enum DarwinOrGlibc {
    static func installIgnoringSignal(_ number: Int32) throws
      -> (@convention(c) (Int32) -> Void)?
    {
      Glibc.errno = 0
      let previous = Glibc.signal(number, SIG_IGN)
      guard Glibc.errno == 0 else {
        throw WebTerminationSignalSourceError.installationFailed
      }
      return previous
    }

    static func signal(
      _ number: Int32,
      _ handler: (@convention(c) (Int32) -> Void)?
    ) -> (@convention(c) (Int32) -> Void)? {
      Glibc.signal(number, handler)
    }

    static func raise(_ number: Int32) -> Int32 { Glibc.raise(number) }
  }
#endif
