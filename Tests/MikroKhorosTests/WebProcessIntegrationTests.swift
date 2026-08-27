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

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

#if !os(Windows)
  import NIOCore
  import NIOPosix
#endif

#if os(Windows)
  import WinSDK
#elseif canImport(Darwin)
  import Darwin
#else
  import Glibc
#endif

/// Black-box coverage for the executable-owned foreground web lifecycle.
///
/// This test deliberately launches the built `khoros` executable instead of
/// using an in-process server. That catches regressions in signal ownership,
/// resource cleanup, and the exact-port restart path that service-level tests
/// cannot observe. The product home is always isolated under the system temp
/// directory, so no user data is read or changed.
final class WebProcessIntegrationTests: XCTestCase {
  #if os(Windows)
    func testRealProcessLifecycleIsCoveredByWindowsCIHarness() throws {
      throw XCTSkip(
        "Windows console-control delivery requires the native CI harness; "
          + "see the 'Exercise Windows console-control Web lifecycle' workflow step"
      )
    }
  #else
    func testRealProcessGracefulSignalsAllowTenImmediateExactPortRestarts() async throws {
      let binary = try Self.locateKhorosBinary()
      let productHome = FileManager.default.temporaryDirectory
        .appendingPathComponent("mikrokhoros-web-process-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(
        at: productHome,
        withIntermediateDirectories: true
      )
      defer { try? FileManager.default.removeItem(at: productHome) }

      let environment = Self.testEnvironment(productHome: productHome)
      let initializer = try ChildProcess(
        executableURL: binary,
        arguments: ["init"],
        environment: environment
      )
      defer {
        if initializer.process.isRunning { initializer.terminate(force: true) }
      }
      try initializer.start()
      let initCompleted = await initializer.waitUntilExit(timeout: .seconds(10))
      guard initCompleted else {
        XCTFail("khoros init did not finish within the test deadline")
        return
      }
      XCTAssertEqual(initializer.terminationReason, .exit)
      XCTAssertEqual(initializer.terminationStatus, 0, initializer.outputSummary)

      let port = 47_567
      let firstRun = try RunningWebProcess(
        binary: binary,
        port: port,
        usesDefaultPort: true,
        productHome: productHome
      )
      try firstRun.start()
      // Readiness is a separate phase from process ownership.  If startup
      // fails (including an occupied stable port), make sure the child cannot
      // survive the early return and retain the listener for a later test.
      defer {
        if firstRun.process.isRunning { firstRun.terminate(force: true) }
      }
      let firstReadiness = await firstRun.waitForEndpoint(timeout: .seconds(10))
      if firstReadiness.isPortUnavailable {
        if firstRun.process.isRunning { firstRun.terminate(force: true) }
        _ = await firstRun.waitUntilExit(timeout: .seconds(2))
        throw XCTSkip("stable port 47567 is already owned by another local process")
      }
      guard firstReadiness.isReady else {
        XCTFail("khoros web failed to start: \(firstRun.outputSummary)")
        return
      }

      let endpoint = try XCTUnwrap(firstRun.endpointURL)
      XCTAssertEqual(endpoint.host, "127.0.0.1")
      XCTAssertEqual(endpoint.port, port)
      XCTAssertNil(endpoint.fragment)
      XCTAssertTrue(firstRun.stdoutText.contains("web: ready"), firstRun.outputSummary)
      XCTAssertFalse(firstRun.stdoutText.contains("#token="), firstRun.outputSummary)

      let liveHTTPClient = try await Self.exerciseHTTP(
        endpointURL: endpoint,
        expectedPort: port
      )
      defer { liveHTTPClient.invalidateAndCancel() }

      let signalSent = kill(firstRun.process.processIdentifier, SIGINT) == 0
      XCTAssertTrue(signalSent, "could not send SIGINT to khoros web")
      let stopped = await firstRun.waitUntilExit(timeout: .seconds(3))
      guard stopped else {
        firstRun.terminate(force: true)
        _ = await firstRun.waitUntilExit(timeout: .seconds(2))
        XCTFail("khoros web did not stop after SIGINT: \(firstRun.outputSummary)")
        return
      }
      XCTAssertEqual(firstRun.terminationReason, .exit, firstRun.outputSummary)
      XCTAssertEqual(firstRun.terminationStatus, 130, firstRun.outputSummary)

      // Keep the same product home and exact port for nine more launches. Each
      // cycle carries the same direct projection traffic so a
      // successful restart also proves that the freshly bound listener is
      // serving direct API requests. The explicit-port test below covers
      // the no-request shutdown path; one cycle uses SIGTERM so both graceful
      // foreground signals release the same port.
      for cycle in 2...10 {
        let nextRun = try RunningWebProcess(
          binary: binary,
          port: port,
          usesDefaultPort: true,
          productHome: productHome
        )
        try nextRun.start()
        let readiness = await nextRun.waitForEndpoint(timeout: .seconds(10))
        XCTAssertTrue(readiness.isReady, "cycle \(cycle): \(nextRun.outputSummary)")
        XCTAssertEqual(nextRun.endpointURL?.port, port)
        XCTAssertTrue(nextRun.process.isRunning)

        let cycleClient = try await Self.exerciseHTTP(
          endpointURL: try XCTUnwrap(nextRun.endpointURL),
          expectedPort: port
        )
        cycleClient.invalidateAndCancel()

        let signal = cycle == 5 ? SIGTERM : SIGINT
        let expectedStatus: Int32 = cycle == 5 ? 143 : 130
        if nextRun.process.isRunning {
          XCTAssertEqual(kill(nextRun.process.processIdentifier, signal), 0)
        }
        let cycleStopped = await nextRun.waitUntilExit(timeout: .seconds(3))
        guard cycleStopped else {
          if nextRun.process.isRunning { nextRun.terminate(force: true) }
          _ = await nextRun.waitUntilExit(timeout: .seconds(2))
          XCTFail("cycle \(cycle) did not stop cleanly")
          return
        }
        XCTAssertEqual(
          nextRun.terminationStatus,
          expectedStatus,
          "cycle \(cycle): \(nextRun.outputSummary)"
        )
      }
    }

    func testReleaseProcessSupportsExplicitAndAvailablePortModes() async throws {
      let binary = try Self.locateKhorosBinary()
      let productHome = FileManager.default.temporaryDirectory
        .appendingPathComponent(
          "mikrokhoros-web-port-modes-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(
        at: productHome,
        withIntermediateDirectories: true
      )
      defer { try? FileManager.default.removeItem(at: productHome) }

      let environment = Self.testEnvironment(productHome: productHome)
      let initializer = try ChildProcess(
        executableURL: binary,
        arguments: ["init"],
        environment: environment
      )
      try initializer.start()
      defer {
        if initializer.process.isRunning { initializer.terminate(force: true) }
      }
      let initCompleted = await initializer.waitUntilExit(timeout: .seconds(10))
      guard initCompleted else {
        XCTFail("khoros init did not finish within the test deadline")
        return
      }
      XCTAssertEqual(initializer.terminationStatus, 0, initializer.outputSummary)

      // Keep this port outside the stable default.  If another local process
      // owns it, the test remains non-destructive and reports a skip.
      let explicitPort = 49_568
      let explicit = try RunningWebProcess(
        binary: binary,
        port: explicitPort,
        productHome: productHome
      )
      try explicit.start()
      defer {
        if explicit.process.isRunning { explicit.terminate(force: true) }
      }
      let explicitReadiness = await explicit.waitForEndpoint(timeout: .seconds(10))
      if explicitReadiness.isPortUnavailable {
        throw XCTSkip("explicit smoke port \(explicitPort) is already owned")
      }
      guard explicitReadiness.isReady else {
        XCTFail("explicit web process failed to start: \(explicit.outputSummary)")
        return
      }
      XCTAssertEqual(explicit.endpointURL?.port, explicitPort)
      XCTAssertEqual(kill(explicit.process.processIdentifier, SIGINT), 0)
      let explicitStopped = await explicit.waitUntilExit(timeout: .seconds(3))
      XCTAssertTrue(explicitStopped)
      XCTAssertEqual(explicit.terminationStatus, 130, explicit.outputSummary)

      let available = try RunningWebProcess(
        binary: binary,
        port: 0,
        usesAvailablePort: true,
        productHome: productHome
      )
      try available.start()
      defer {
        if available.process.isRunning { available.terminate(force: true) }
      }
      let availableReadiness = await available.waitForEndpoint(timeout: .seconds(10))
      guard availableReadiness.isReady else {
        XCTFail("available-port web process failed to start: \(available.outputSummary)")
        return
      }
      let endpoint = try XCTUnwrap(available.endpointURL)
      let assignedPort = try XCTUnwrap(endpoint.port)
      XCTAssertGreaterThan(assignedPort, 0)
      let client = try await Self.exerciseHTTP(endpointURL: endpoint, expectedPort: assignedPort)
      client.invalidateAndCancel()
      XCTAssertEqual(kill(available.process.processIdentifier, SIGTERM), 0)
      let availableStopped = await available.waitUntilExit(timeout: .seconds(3))
      XCTAssertTrue(availableStopped)
      XCTAssertEqual(available.terminationStatus, 143, available.outputSummary)
    }

    func testRealProcessClassifiesMikroKhorosAndOtherPortCollisions() async throws {
      let binary = try Self.locateKhorosBinary()
      let productHome = FileManager.default.temporaryDirectory
        .appendingPathComponent(
          "mikrokhoros-web-collision-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(
        at: productHome,
        withIntermediateDirectories: true
      )
      defer { try? FileManager.default.removeItem(at: productHome) }

      let environment = Self.testEnvironment(productHome: productHome)
      let initializer = try ChildProcess(
        executableURL: binary,
        arguments: ["init"],
        environment: environment
      )
      try initializer.start()
      defer {
        if initializer.process.isRunning { initializer.terminate(force: true) }
      }
      guard await initializer.waitUntilExit(timeout: .seconds(10)) else {
        XCTFail("khoros init did not finish within the test deadline")
        return
      }
      XCTAssertEqual(initializer.terminationStatus, 0, initializer.outputSummary)

      let firstPort = 49_569
      let first = try RunningWebProcess(
        binary: binary,
        port: firstPort,
        productHome: productHome
      )
      try first.start()
      defer {
        if first.process.isRunning { first.terminate(force: true) }
      }
      let firstReadiness = await first.waitForEndpoint(timeout: .seconds(10))
      if firstReadiness.isPortUnavailable {
        if first.process.isRunning { first.terminate(force: true) }
        _ = await first.waitUntilExit(timeout: .seconds(2))
        throw XCTSkip("collision smoke port \(firstPort) is already owned")
      }
      guard firstReadiness.isReady else {
        XCTFail("first collision process failed to start: \(first.outputSummary)")
        return
      }

      let second = try RunningWebProcess(
        binary: binary,
        port: firstPort,
        productHome: productHome
      )
      try second.start()
      defer {
        if second.process.isRunning { second.terminate(force: true) }
      }
      let secondReadiness = await second.waitForEndpoint(timeout: .seconds(10))
      XCTAssertTrue(secondReadiness.isPortUnavailable, second.outputSummary)
      _ = await second.waitUntilExit(timeout: .seconds(2))
      XCTAssertFalse(second.process.isRunning)
      XCTAssertTrue(second.outputSummary.contains("web.port_unavailable"), second.outputSummary)

      XCTAssertEqual(kill(first.process.processIdentifier, SIGINT), 0)
      let firstStopped = await first.waitUntilExit(timeout: .seconds(3))
      XCTAssertTrue(firstStopped, first.outputSummary)
      XCTAssertEqual(first.terminationStatus, 130, first.outputSummary)

      let otherListener = try await OtherPortListener()
      defer { Task { await otherListener.close() } }
      let other = try RunningWebProcess(
        binary: binary,
        port: otherListener.port,
        productHome: productHome
      )
      try other.start()
      defer {
        if other.process.isRunning { other.terminate(force: true) }
      }
      let otherReadiness = await other.waitForEndpoint(timeout: .seconds(10))
      XCTAssertTrue(otherReadiness.isPortUnavailable, other.outputSummary)
      _ = await other.waitUntilExit(timeout: .seconds(2))
      XCTAssertFalse(other.process.isRunning)
      XCTAssertTrue(other.outputSummary.contains("web.port_unavailable"), other.outputSummary)
    }

    private static func exerciseHTTP(
      endpointURL: URL,
      expectedPort: Int
    ) async throws -> URLSession {
      guard endpointURL.scheme == "http",
        endpointURL.host == "127.0.0.1",
        endpointURL.fragment == nil,
        endpointURL.query == nil,
        endpointURL.path == "/"
      else {
        throw IntegrationError.invalidEndpointURL
      }
      let baseURL = endpointURL
      XCTAssertEqual(baseURL.port, expectedPort)

      let configuration = URLSessionConfiguration.ephemeral
      // Settings is the largest projection snapshot and can legitimately
      // spend up to the server's two-second product-lock deadline. Leave
      // enough headroom for a cold release process and the loopback scheduler
      // while keeping every request bounded.
      configuration.timeoutIntervalForRequest = 10
      configuration.timeoutIntervalForResource = 20
      configuration.httpMaximumConnectionsPerHost = 1
      configuration.httpShouldUsePipelining = false
      let client = URLSession(configuration: configuration)

      var rootRequest = URLRequest(url: baseURL)
      rootRequest.httpMethod = "GET"
      rootRequest.setValue("127.0.0.1:\(expectedPort)", forHTTPHeaderField: "Host")
      rootRequest.setValue("keep-alive", forHTTPHeaderField: "Connection")
      let (rootData, rootResponse) = try await client.data(for: rootRequest)
      let rootHTTP = try XCTUnwrap(rootResponse as? HTTPURLResponse)
      XCTAssertEqual(rootHTTP.statusCode, 200)
      XCTAssertFalse(rootData.isEmpty)

      // These are the canonical human projections. Package storage is an
      // Inventory implementation detail; its former endpoint remains an
      // explicit 404 tombstone and must not be treated as a live projection.
      for projection in ["world", "agents", "inventory", "templates", "settings"] {
        var projectionRequest = URLRequest(
          url: baseURL.appendingPathComponent("api/v1/\(projection)")
        )
        projectionRequest.httpMethod = "GET"
        projectionRequest.setValue("127.0.0.1:\(expectedPort)", forHTTPHeaderField: "Host")
        projectionRequest.setValue("keep-alive", forHTTPHeaderField: "Connection")
        let (projectionData, projectionResponse) = try await client.data(for: projectionRequest)
        let projectionHTTP = try XCTUnwrap(projectionResponse as? HTTPURLResponse)
        XCTAssertEqual(
          projectionHTTP.statusCode,
          200,
          "\(projection): \(String(data: projectionData, encoding: .utf8) ?? "<non-UTF8 response>")"
        )
      }

      var packagesRequest = URLRequest(
        url: baseURL.appendingPathComponent("api/v1/packages")
      )
      packagesRequest.httpMethod = "GET"
      packagesRequest.setValue("127.0.0.1:\(expectedPort)", forHTTPHeaderField: "Host")
      packagesRequest.setValue("keep-alive", forHTTPHeaderField: "Connection")
      let (packagesData, packagesResponse) = try await client.data(for: packagesRequest)
      let packagesHTTP = try XCTUnwrap(packagesResponse as? HTTPURLResponse)
      XCTAssertEqual(packagesHTTP.statusCode, 404)
      XCTAssertEqual(
        packagesData,
        Data(#"{"error":"request_rejected"}"#.utf8),
        "the retired packages projection must remain an explicit tombstone"
      )
      return client
    }

    private static func testEnvironment(productHome: URL) -> [String: String] {
      var environment = ProcessInfo.processInfo.environment
      environment["MIKROKHOROS_HOME"] = productHome.path
      return environment
    }

    private static func locateKhorosBinary() throws -> URL {
      var candidates: [URL] = []
      let environment = ProcessInfo.processInfo.environment
      for key in ["MIKROKHOROS_TEST_BINARY", "KHOROS_BIN"] {
        if let value = environment[key], !value.isEmpty {
          candidates.append(URL(fileURLWithPath: value))
        }
      }

      let sourceDirectory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
      var repository = sourceDirectory
      for _ in 0..<3 { repository.deleteLastPathComponent() }
      candidates.append(contentsOf: [
        repository.appendingPathComponent(".build/out/Products/Release/khoros"),
        repository.appendingPathComponent(".build/release/khoros"),
      ])

      // SwiftPM places the test bundle and executable beside one another in
      // the same Products/{Debug,Release} directory, including custom
      // --scratch-path builds. Only accept a sibling in a release directory;
      // silently running a Debug executable would invalidate this test's
      // release-artifact guarantee.
      var directory = URL(fileURLWithPath: CommandLine.arguments[0])
        .deletingLastPathComponent()
      for _ in 0..<8 {
        if directory.pathComponents.contains(where: {
          $0.caseInsensitiveCompare("release") == .orderedSame
        }) {
          candidates.append(directory.appendingPathComponent("khoros"))
        }
        directory.deleteLastPathComponent()
      }

      var seen = Set<String>()
      for candidate in candidates {
        let standardized = candidate.standardizedFileURL
        guard seen.insert(standardized.path).inserted else { continue }
        if standardized.pathComponents.contains(where: {
          $0.caseInsensitiveCompare("debug") == .orderedSame
        }) {
          continue
        }
        guard FileManager.default.isExecutableFile(atPath: standardized.path) else { continue }
        return standardized
      }
      throw XCTSkip(
        "khoros executable not found; set MIKROKHOROS_TEST_BINARY to run process integration"
      )
    }
  #endif
}

private enum IntegrationError: Error {
  case invalidEndpointURL
  case listenerPortUnavailable
}

#if !os(Windows)
  private class ChildProcess: @unchecked Sendable {
    let process: Process
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()
    private let stdoutBuffer = LockedData()
    private let stderrBuffer = LockedData()

    init(
      executableURL: URL,
      arguments: [String],
      environment: [String: String]
    ) throws {
      process = Process()
      process.executableURL = executableURL
      process.arguments = arguments
      process.environment = environment
      process.standardOutput = stdoutPipe
      process.standardError = stderrPipe

      stdoutPipe.fileHandleForReading.readabilityHandler = { [stdoutBuffer] handle in
        let data = handle.availableData
        if !data.isEmpty { stdoutBuffer.append(data) }
      }
      stderrPipe.fileHandleForReading.readabilityHandler = { [stderrBuffer] handle in
        let data = handle.availableData
        if !data.isEmpty { stderrBuffer.append(data) }
      }
    }

    func start() throws { try process.run() }

    var stdoutText: String { stdoutBuffer.text }
    var stderrText: String { stderrBuffer.text }
    var outputSummary: String {
      [stdoutText, stderrText].filter { !$0.isEmpty }.joined(separator: "\n")
    }
    var terminationReason: Process.TerminationReason { process.terminationReason }
    var terminationStatus: Int32 { process.terminationStatus }

    func waitUntilExit(timeout: Duration) async -> Bool {
      let deadline = ContinuousClock.now + timeout
      while process.isRunning, ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(25))
      }
      if !process.isRunning { finishReading() }
      return !process.isRunning
    }

    func terminate(force: Bool) {
      guard process.isRunning else { return }
      if force {
        _ = kill(process.processIdentifier, SIGKILL)
      } else {
        process.terminate()
      }
    }

    deinit { finishReading() }

    fileprivate func finishReading() {
      stdoutPipe.fileHandleForReading.readabilityHandler = nil
      stderrPipe.fileHandleForReading.readabilityHandler = nil
      stdoutBuffer.append(stdoutPipe.fileHandleForReading.readDataToEndOfFile())
      stderrBuffer.append(stderrPipe.fileHandleForReading.readDataToEndOfFile())
    }
  }

  private final class RunningWebProcess: ChildProcess, @unchecked Sendable {
    private(set) var port: Int
    private let expectedPort: Int?
    private(set) var endpointURL: URL?

    init(
      binary: URL,
      port: Int,
      usesDefaultPort: Bool = false,
      usesAvailablePort: Bool = false,
      productHome: URL
    ) throws {
      self.port = port
      expectedPort = usesAvailablePort ? nil : port
      let arguments: [String]
      if usesAvailablePort {
        arguments = ["web", "--available-port"]
      } else if usesDefaultPort {
        arguments = ["web"]
      } else {
        arguments = ["web", "--port", String(port)]
      }
      try super.init(
        executableURL: binary,
        arguments: arguments,
        environment: Self.environment(productHome: productHome)
      )
    }

    func waitForEndpoint(timeout: Duration) async -> Readiness {
      let deadline = ContinuousClock.now + timeout
      while process.isRunning, ContinuousClock.now < deadline {
        let output = stdoutText
        if output.contains("#token=") {
          return .failed
        }
        if let url = Self.endpointURL(in: output),
          let assignedPort = url.port,
          expectedPort == nil || assignedPort == expectedPort
        {
          endpointURL = url
          port = assignedPort
          return .ready
        }
        if output.contains("web.port_unavailable") || stderrText.contains("web.port_unavailable") {
          return .portUnavailable
        }
        if !process.isRunning {
          finishReading()
          if stderrText.contains("web.port_unavailable") || output.contains("web.port_unavailable")
          {
            return .portUnavailable
          }
          return .failed
        }
        try? await Task.sleep(for: .milliseconds(25))
      }
      guard process.isRunning else {
        finishReading()
        return stderrText.contains("web.port_unavailable")
          || stdoutText.contains("web.port_unavailable")
          ? .portUnavailable
          : .failed
      }
      return .failed
    }

    private static func environment(productHome: URL) -> [String: String] {
      var environment = ProcessInfo.processInfo.environment
      environment["MIKROKHOROS_HOME"] = productHome.path
      return environment
    }

    private static func endpointURL(in output: String) -> URL? {
      for line in output.split(whereSeparator: \.isNewline) {
        for field in line.split(whereSeparator: \.isWhitespace) {
          guard let url = URL(string: String(field)),
            url.scheme == "http",
            url.host == "127.0.0.1",
            url.fragment == nil,
            url.query == nil,
            url.path == "/"
          else {
            continue
          }
          return url
        }
      }
      return nil
    }

    enum Readiness {
      case ready
      case portUnavailable
      case failed

      var isReady: Bool {
        if case .ready = self { return true }
        return false
      }

      var isPortUnavailable: Bool {
        if case .portUnavailable = self { return true }
        return false
      }
    }
  }

  private final class LockedData: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ newData: Data) {
      guard !newData.isEmpty else { return }
      lock.withLock { data.append(newData) }
    }

    var text: String {
      lock.withLock { String(data: data, encoding: .utf8) ?? "" }
    }
  }

  /// Owns a real unrelated loopback listener for the process-level collision
  /// test. It responds to the server's HEAD probe, which makes the collision
  /// classification deterministic without requiring another executable or a
  /// platform-specific helper process.
  private actor OtherPortListener {
    private let channel: Channel
    private let group: MultiThreadedEventLoopGroup
    let port: Int

    init() async throws {
      let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
      do {
        let channel = try await ServerBootstrap(group: group)
          .serverChannelOption(.backlog, value: 8)
          .childChannelInitializer { channel in
            channel.pipeline.addHandler(OtherPortListenerHandler())
          }
          .bind(host: "127.0.0.1", port: 0)
          .get()
        guard let port = channel.localAddress?.port else {
          try? await channel.close()
          try? await group.shutdownGracefully()
          throw IntegrationError.listenerPortUnavailable
        }
        self.channel = channel
        self.group = group
        self.port = port
      } catch {
        try? await group.shutdownGracefully()
        throw error
      }
    }

    func close() async {
      try? await channel.close()
      try? await group.shutdownGracefully()
    }
  }

  private final class OtherPortListenerHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
      var request = unwrapInboundIn(data)
      _ = request.readString(length: request.readableBytes)
      var response = context.channel.allocator.buffer(capacity: 128)
      response.writeString(
        "HTTP/1.1 200 OK\r\nContent-Length: 0\r\n"
          + "X-Mikrokhoros-Listener: unrelated\r\nConnection: close\r\n\r\n"
      )
      context.writeAndFlush(wrapOutboundOut(response), promise: nil)
    }
  }
#endif
