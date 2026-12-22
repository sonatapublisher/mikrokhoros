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
import MikroKhorosServices
import XCTest

@testable import MikroKhorosCLIKit

#if os(Windows)
  import WinSDK
#endif

final class WebForegroundLifecycleTests: XCTestCase {
  func testFirstTerminationStopsHostAndReturnsConventionalStatus() async throws {
    let host = BlockingWebHost()
    let signals = ManualWebTerminationSignalSource()
    let stopping = LockingCounter()
    let lifecycle = ForegroundWebLifecycle(
      webHost: host,
      signalSource: signals,
      onStopping: { stopping.increment() },
      forceTermination: { _ in XCTFail("a second signal was not expected") }
    )

    let task = Task {
      try await lifecycle.run(WebLaunchRequest(portSelection: .explicit(49_991))) { _ in }
    }
    await signals.waitUntilInstalled()
    signals.send(.interrupt)

    let result = try await task.value
    XCTAssertEqual(result, .terminated(signal: .interrupt))
    XCTAssertEqual(result.exitStatus, 130)
    let stopCount = await host.stopCount()
    XCTAssertEqual(stopCount, 1)
    XCTAssertEqual(stopping.value, 1)
    XCTAssertEqual(signals.restoreCount, 1)
  }

  func testNormalServeCompletionRestoresTerminationSource() async throws {
    let host = ImmediateWebHost()
    let signals = ManualWebTerminationSignalSource()
    let lifecycle = ForegroundWebLifecycle(webHost: host, signalSource: signals)

    let result = try await lifecycle.run(WebLaunchRequest()) { _ in }

    XCTAssertEqual(result, .completed)
    let stopCount = await host.stopCount()
    XCTAssertEqual(stopCount, 0)
    XCTAssertEqual(signals.restoreCount, 1)
  }

  func testSecondSignalUsesInjectedForceTerminationWithoutExitingTestProcess() async throws {
    let host = DelayedStopWebHost()
    let signals = ManualWebTerminationSignalSource()
    let forced = SignalRecorder()
    let lifecycle = ForegroundWebLifecycle(
      webHost: host,
      signalSource: signals,
      forceTermination: { signal in forced.record(signal) }
    )

    let task = Task {
      try await lifecycle.run(WebLaunchRequest()) { _ in }
    }
    await signals.waitUntilInstalled()
    signals.send(.interrupt)
    // Once stop finishes the handler is removed. Deliver the second signal
    // while shutdown is in progress, even on a fast scheduler.
    await host.waitUntilStopStarted()
    signals.send(.terminate)
    host.releaseStop()

    let result = try await task.value
    XCTAssertEqual(result, .terminated(signal: .interrupt))
    XCTAssertEqual(forced.values, [.terminate])
    let stopCount = await host.stopCount()
    XCTAssertEqual(stopCount, 1)
    XCTAssertEqual(signals.restoreCount, 1)
  }

  func testTerminationDuringStartupStopsBeforeLaunchCallback() async throws {
    let host = PreLaunchBlockingWebHost()
    let signals = ManualWebTerminationSignalSource()
    let launchCount = LockingCounter()
    let lifecycle = ForegroundWebLifecycle(
      webHost: host,
      signalSource: signals,
      forceTermination: { _ in XCTFail("a second signal was not expected") }
    )

    let task = Task {
      try await lifecycle.run(WebLaunchRequest()) { _ in launchCount.increment() }
    }
    await signals.waitUntilInstalled()
    signals.send(.terminate)

    let result = try await task.value
    XCTAssertEqual(result, .terminated(signal: .terminate))
    XCTAssertEqual(result.exitStatus, 143)
    XCTAssertEqual(launchCount.value, 0)
    let stopCount = await host.stopCount()
    XCTAssertEqual(stopCount, 1)
    XCTAssertEqual(signals.restoreCount, 1)
  }

  func testStartupFailureRestoresTerminationSourceWithoutCallingStop() async {
    let host = FailingWebHost()
    let signals = ManualWebTerminationSignalSource()
    let lifecycle = ForegroundWebLifecycle(webHost: host, signalSource: signals)

    do {
      _ = try await lifecycle.run(WebLaunchRequest()) { _ in }
      XCTFail("expected the serving failure")
    } catch let error as WebServingError {
      XCTAssertEqual(error, .bindFailed)
    } catch {
      XCTFail("unexpected error: \(error)")
    }

    let stopCount = await host.stopCount()
    XCTAssertEqual(stopCount, 0)
    XCTAssertEqual(signals.restoreCount, 1)
  }

  func testCallerCancellationStopsHostAndRestoresTerminationSource() async {
    let host = BlockingWebHost()
    let signals = ManualWebTerminationSignalSource()
    let lifecycle = ForegroundWebLifecycle(webHost: host, signalSource: signals)
    let task = Task {
      try await lifecycle.run(WebLaunchRequest()) { _ in }
    }

    await signals.waitUntilInstalled()
    task.cancel()

    do {
      _ = try await task.value
      XCTFail("expected cancellation")
    } catch is CancellationError {
      // Expected after the owned host has completed shutdown.
    } catch {
      XCTFail("unexpected error: \(error)")
    }
    let stopCount = await host.stopCount()
    XCTAssertEqual(stopCount, 1)
    XCTAssertEqual(signals.restoreCount, 1)
  }

  func testHangupAndQuitUseTheirConventionalStatuses() async throws {
    for (signal, expectedStatus) in [
      (WebTerminationSignal.hangup, 129),
      (.quit, 131),
    ] {
      let host = BlockingWebHost()
      let signals = ManualWebTerminationSignalSource()
      let lifecycle = ForegroundWebLifecycle(
        webHost: host,
        signalSource: signals,
        forceTermination: { _ in XCTFail("a second signal was not expected") }
      )
      let task = Task {
        try await lifecycle.run(WebLaunchRequest()) { _ in }
      }
      await signals.waitUntilInstalled()
      signals.send(signal)

      let result = try await task.value
      XCTAssertEqual(result, .terminated(signal: signal))
      XCTAssertEqual(result.exitStatus, expectedStatus)
      let stopCount = await host.stopCount()
      XCTAssertEqual(stopCount, 1)
      XCTAssertEqual(signals.restoreCount, 1)
    }
  }

  func testSignalReceivedDuringInstallationPreventsServingTaskFromStarting() async throws {
    let host = CountingWebHost()
    let signals = ManualWebTerminationSignalSource()
    let stopping = LockingCounter()
    let lifecycle = ForegroundWebLifecycle(
      webHost: host,
      signalSource: signals,
      onStopping: { stopping.increment() },
      forceTermination: { _ in XCTFail("a second signal was not expected") }
    )
    signals.sendOnInstall = .interrupt

    let result = try await lifecycle.run(WebLaunchRequest()) { _ in
      XCTFail("launch callback must not be delivered after an early signal")
    }

    XCTAssertEqual(result, .terminated(signal: .interrupt))
    let serveCount = await host.serveCount()
    let stopCount = await host.stopCount()
    XCTAssertEqual(serveCount, 0)
    XCTAssertEqual(stopCount, 1)
    XCTAssertEqual(stopping.value, 1)
    XCTAssertEqual(signals.restoreCount, 1)
  }

  func testDelayedStopIsAwaitedAfterCallerCancellation() async throws {
    let host = DelayedStopWebHost()
    let signals = ManualWebTerminationSignalSource()
    let lifecycle = ForegroundWebLifecycle(webHost: host, signalSource: signals)
    let finished = LockingCounter()
    let task = Task {
      defer { finished.increment() }
      _ = try await lifecycle.run(WebLaunchRequest()) { _ in }
    }

    await signals.waitUntilInstalled()
    task.cancel()
    await host.waitUntilStopStarted()

    // Cancellation is not reported until the one shared stop operation has
    // completed.  This protects callers that immediately relaunch the exact
    // same fixed port after awaiting the lifecycle task.
    try await Task.sleep(for: .milliseconds(25))
    XCTAssertEqual(finished.value, 0)
    let stopCount = await host.stopCount()
    XCTAssertEqual(stopCount, 1)

    host.releaseStop()
    do {
      _ = try await task.value
      XCTFail("expected cancellation")
    } catch is CancellationError {
      // Expected after the delayed stop completes.
    }
    XCTAssertEqual(signals.restoreCount, 1)
  }

  func testSignalInstallationFailureIsTypedAndDoesNotStartHost() async {
    let host = CountingWebHost()
    let signals = FailingWebTerminationSignalSource()
    let lifecycle = ForegroundWebLifecycle(webHost: host, signalSource: signals)

    do {
      _ = try await lifecycle.run(WebLaunchRequest()) { _ in }
      XCTFail("expected signal installation failure")
    } catch let error as WebTerminationSignalSourceError {
      XCTAssertEqual(error, .installationFailed)
    } catch {
      XCTFail("unexpected error: \(error)")
    }
    let serveCount = await host.serveCount()
    let stopCount = await host.stopCount()
    XCTAssertEqual(serveCount, 0)
    XCTAssertEqual(stopCount, 0)
    XCTAssertEqual(signals.restoreCount, 1)
  }

  #if os(Windows)
    func testWindowsCallbackDoesNotSwallowControlWhenRegistryIsEmpty() {
      XCTAssertFalse(
        ProcessWebTerminationSignalSource.consoleControlResultForTesting(DWORD(CTRL_C_EVENT))
      )
      XCTAssertFalse(
        ProcessWebTerminationSignalSource.consoleControlResultForTesting(DWORD(0xFFFF))
      )
    }

    func testWindowsControlEventsMapToOwnedTerminationSignals() throws {
      let source = ProcessWebTerminationSignalSource()
      let recorder = SignalRecorder()
      do {
        try source.install { signal in recorder.record(signal) }
      } catch {
        throw XCTSkip("the Windows test process has no console-control registration")
      }
      defer { source.restore() }

      for controlType in [
        DWORD(CTRL_C_EVENT),
        DWORD(CTRL_BREAK_EVENT),
        DWORD(CTRL_CLOSE_EVENT),
        DWORD(CTRL_LOGOFF_EVENT),
        DWORD(CTRL_SHUTDOWN_EVENT),
      ] {
        XCTAssertTrue(
          ProcessWebTerminationSignalSource.consoleControlResultForTesting(controlType)
        )
      }
      XCTAssertEqual(
        recorder.values,
        [.interrupt, .interrupt, .terminate, .terminate, .terminate]
      )
    }

    func testWindowsSignalRegistrationCanBeRestoredAndReinstalled() throws {
      let source = ProcessWebTerminationSignalSource()
      do {
        try source.install { _ in }
      } catch {
        throw XCTSkip("the Windows test process has no console-control registration")
      }
      source.restore()
      // A successful removal must release ownership completely, allowing a
      // later foreground invocation to register exactly one callback again.
      do {
        try source.install { _ in }
      } catch {
        throw XCTSkip("SetConsoleCtrlHandler removal was unavailable in this runner")
      }
      source.restore()
    }

    func testWindowsSignalRegistrationRejectsASecondOwner() throws {
      let first = ProcessWebTerminationSignalSource()
      do {
        try first.install { _ in }
      } catch {
        throw XCTSkip("the Windows test process has no console-control registration")
      }
      defer { first.restore() }

      let second = ProcessWebTerminationSignalSource()
      XCTAssertThrowsError(try second.install { _ in }) { error in
        XCTAssertEqual(error as? WebTerminationSignalSourceError, .installationFailed)
      }
    }

    func testWindowsFailedRemovalKeepsOwnershipButStopsDispatch() throws {
      let first = ProcessWebTerminationSignalSource()
      let second = ProcessWebTerminationSignalSource()
      let removalAllowed = LockingCounter()
      ProcessWebTerminationSignalSource.setConsoleControlRegistrationOverrideForTesting {
        adding in adding || removalAllowed.value > 0
      }
      defer {
        removalAllowed.increment()
        first.restore()
        second.restore()
        ProcessWebTerminationSignalSource.setConsoleControlRegistrationOverrideForTesting(nil)
      }

      try first.install { _ in XCTFail("failed removal must clear the old callback") }
      first.restore()
      XCTAssertFalse(
        ProcessWebTerminationSignalSource.consoleControlResultForTesting(DWORD(CTRL_C_EVENT))
      )
      XCTAssertThrowsError(try second.install { _ in }) { error in
        XCTAssertEqual(error as? WebTerminationSignalSourceError, .installationFailed)
      }

      // Once the operating-system removal succeeds, ownership is released and
      // another foreground source can register normally.
      removalAllowed.increment()
      first.restore()
      XCTAssertFalse(
        ProcessWebTerminationSignalSource.consoleControlResultForTesting(DWORD(CTRL_BREAK_EVENT))
      )
      XCTAssertNoThrow(try second.install { _ in })
      second.restore()
    }
  #endif
}

private final class ManualWebTerminationSignalSource: WebTerminationSignalSource,
  @unchecked Sendable
{
  private let lock = NSLock()
  private var handler: (@Sendable (WebTerminationSignal) -> Void)?
  private var installedContinuation: CheckedContinuation<Void, Never>?
  var sendOnInstall: WebTerminationSignal?
  private(set) var restoreCount = 0

  func install(handler: @escaping @Sendable (WebTerminationSignal) -> Void) throws {
    var signal: WebTerminationSignal?
    lock.withLock {
      self.handler = handler
      installedContinuation?.resume()
      installedContinuation = nil
      signal = sendOnInstall
      sendOnInstall = nil
    }
    if let signal { handler(signal) }
  }

  func restore() {
    lock.withLock {
      handler = nil
      restoreCount += 1
    }
  }

  func waitUntilInstalled() async {
    await withCheckedContinuation { continuation in
      lock.withLock {
        if handler != nil {
          continuation.resume()
        } else {
          installedContinuation = continuation
        }
      }
    }
  }

  func send(_ signal: WebTerminationSignal) {
    let callback = lock.withLock { handler }
    callback?(signal)
  }
}

private final class FailingWebTerminationSignalSource: WebTerminationSignalSource,
  @unchecked Sendable
{
  private(set) var restoreCount = 0

  func install(handler _: @escaping @Sendable (WebTerminationSignal) -> Void) throws {
    throw WebTerminationSignalSourceError.installationFailed
  }

  func restore() { restoreCount += 1 }
}

private final class BlockingWebHost: KhorosWebServing, @unchecked Sendable {
  private let lock = NSLock()
  private var stopContinuation: CheckedContinuation<Void, Never>?
  private var stopped = false
  private var stops = 0

  func serve(
    _: WebLaunchRequest,
    onLaunch: @escaping @Sendable (URL) -> Void
  ) async throws {
    onLaunch(URL(string: "http://127.0.0.1:49991/")!)
    await withCheckedContinuation { continuation in
      lock.withLock {
        if stopped {
          continuation.resume()
        } else {
          stopContinuation = continuation
        }
      }
    }
  }

  func stop() async {
    lock.withLock {
      stops += 1
      stopped = true
      stopContinuation?.resume()
      stopContinuation = nil
    }
  }

  func stopCount() async -> Int { lock.withLock { stops } }
}

private final class ImmediateWebHost: KhorosWebServing, @unchecked Sendable {
  private let lock = NSLock()
  private var stops = 0

  func serve(
    _: WebLaunchRequest,
    onLaunch: @escaping @Sendable (URL) -> Void
  ) async throws {
    onLaunch(URL(string: "http://127.0.0.1:49992/")!)
  }

  func stop() async { lock.withLock { stops += 1 } }
  func stopCount() async -> Int { lock.withLock { stops } }
}

private final class CountingWebHost: KhorosWebServing, @unchecked Sendable {
  private let lock = NSLock()
  private var serves = 0
  private var stops = 0

  func serve(
    _: WebLaunchRequest,
    onLaunch _: @escaping @Sendable (URL) -> Void
  ) async throws {
    lock.withLock { serves += 1 }
  }

  func stop() async { lock.withLock { stops += 1 } }
  func serveCount() async -> Int { lock.withLock { serves } }
  func stopCount() async -> Int { lock.withLock { stops } }
}

private final class DelayedStopWebHost: KhorosWebServing, @unchecked Sendable {
  private let lock = NSLock()
  private var serveContinuation: CheckedContinuation<Void, Never>?
  private var stopStartedWaiter: CheckedContinuation<Void, Never>?
  private var releaseContinuation: CheckedContinuation<Void, Never>?
  private var stopStarted = false
  private var stops = 0

  func serve(
    _: WebLaunchRequest,
    onLaunch: @escaping @Sendable (URL) -> Void
  ) async throws {
    onLaunch(URL(string: "http://127.0.0.1:49994/")!)
    await withCheckedContinuation { continuation in
      lock.withLock {
        if stopStarted {
          continuation.resume()
        } else {
          // The lifecycle cancels the serving task before invoking stop.  A
          // cancellation-aware host exits promptly once stop begins.
          serveContinuation = continuation
        }
      }
    }
  }

  func stop() async {
    await withCheckedContinuation { continuation in
      lock.withLock {
        stops += 1
        stopStarted = true
        serveContinuation?.resume()
        serveContinuation = nil
        stopStartedWaiter?.resume()
        stopStartedWaiter = nil
        releaseContinuation = continuation
      }
    }
  }

  func waitUntilStopStarted() async {
    await withCheckedContinuation { continuation in
      lock.withLock {
        if stopStarted {
          continuation.resume()
        } else {
          stopStartedWaiter = continuation
        }
      }
    }
  }

  func releaseStop() {
    lock.withLock {
      releaseContinuation?.resume()
      releaseContinuation = nil
    }
  }

  func stopCount() async -> Int { lock.withLock { stops } }
}

private final class PreLaunchBlockingWebHost: KhorosWebServing, @unchecked Sendable {
  private let lock = NSLock()
  private var stopContinuation: CheckedContinuation<Void, Never>?
  private var stopped = false
  private var stops = 0

  func serve(
    _: WebLaunchRequest,
    onLaunch: @escaping @Sendable (URL) -> Void
  ) async throws {
    await withCheckedContinuation { continuation in
      lock.withLock {
        if stopped {
          continuation.resume()
        } else {
          stopContinuation = continuation
        }
      }
    }
    guard !lock.withLock({ stopped }) else { return }
    onLaunch(URL(string: "http://127.0.0.1:49993/")!)
  }

  func stop() async {
    lock.withLock {
      stops += 1
      stopped = true
      stopContinuation?.resume()
      stopContinuation = nil
    }
  }

  func stopCount() async -> Int { lock.withLock { stops } }
}

private final class FailingWebHost: KhorosWebServing, @unchecked Sendable {
  private let lock = NSLock()
  private var stops = 0

  func serve(
    _: WebLaunchRequest,
    onLaunch _: @escaping @Sendable (URL) -> Void
  ) async throws {
    throw WebServingError.bindFailed
  }

  func stop() async { lock.withLock { stops += 1 } }
  func stopCount() async -> Int { lock.withLock { stops } }
}

private final class LockingCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0

  var value: Int { lock.withLock { count } }
  func increment() { lock.withLock { count += 1 } }
}

private final class SignalRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var signals: [WebTerminationSignal] = []

  var value: WebTerminationSignal? { lock.withLock { signals.last } }
  var values: [WebTerminationSignal] { lock.withLock { signals } }
  func record(_ signal: WebTerminationSignal) { lock.withLock { signals.append(signal) } }
}
