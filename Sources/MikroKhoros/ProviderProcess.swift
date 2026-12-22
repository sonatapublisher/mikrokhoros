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
import Subprocess

#if os(Windows)
  @preconcurrency import WinSDK
#endif

public struct ProviderProcessRequest: Sendable {
  public let executablePath: String
  public let arguments: [String]
  public let standardInput: String
  public let workingDirectory: String
  public let environment: [String: String?]
  public let maximumOutputBytes: Int
  public let maximumErrorBytes: Int
  public let inactivityTimeout: Duration?

  public init(
    executablePath: String,
    arguments: [String],
    standardInput: String,
    workingDirectory: String,
    environment: [String: String?] = [:],
    maximumOutputBytes: Int,
    maximumErrorBytes: Int = 64 * 1_024,
    inactivityTimeout: Duration? = .seconds(10 * 60)
  ) {
    self.executablePath = executablePath
    self.arguments = arguments
    self.standardInput = standardInput
    self.workingDirectory = workingDirectory
    self.environment = environment
    self.maximumOutputBytes = maximumOutputBytes
    self.maximumErrorBytes = maximumErrorBytes
    self.inactivityTimeout = inactivityTimeout
  }
}

public struct ProviderProcessResult: Equatable, Sendable {
  public let standardOutput: Data
  public let standardErrorTail: Data
  public let exitCode: Int?
  public let terminationDescription: String

  public init(
    standardOutput: Data,
    standardErrorTail: Data,
    exitCode: Int?,
    terminationDescription: String
  ) {
    self.standardOutput = standardOutput
    self.standardErrorTail = standardErrorTail
    self.exitCode = exitCode
    self.terminationDescription = terminationDescription
  }
}

public protocol ProviderProcessRunning: Sendable {
  func run(_ request: ProviderProcessRequest) async throws -> ProviderProcessResult
}

public struct ProviderDialogueAction: Sendable {
  public let framesToWrite: [Data]
  public let finishInput: Bool

  public init(framesToWrite: [Data] = [], finishInput: Bool = false) {
    self.framesToWrite = framesToWrite
    self.finishInput = finishInput
  }
}

public protocol ProviderProcessDialogue: Sendable {
  func initialFrames() async throws -> [Data]
  func receiveFrame(_ frame: Data) async throws -> ProviderDialogueAction
  func cancellationFrame() async -> Data?
}

public protocol ProviderInteractiveProcessRunning: ProviderProcessRunning {
  func runDialogue(
    _ request: ProviderProcessRequest,
    dialogue: any ProviderProcessDialogue
  ) async throws -> ProviderProcessResult
}

/// Direct argv process runner shared by all local coding-CLI adapters.
/// It never invokes a shell and applies one idempotent process-tree teardown path.
public struct ProviderProcessRunner: ProviderInteractiveProcessRunning, Sendable {
  public init() {}

  public func run(_ request: ProviderProcessRequest) async throws -> ProviderProcessResult {
    try Self.validate(request)
    let platformOptions = Self.platformOptions()

    let environmentUpdates = Dictionary(
      uniqueKeysWithValues: request.environment.map {
        (Environment.Key(rawValue: $0.key)!, $0.value)
      }
    )
    let capture = ProviderProcessCapture(
      maximumOutputBytes: request.maximumOutputBytes,
      maximumErrorBytes: request.maximumErrorBytes
    )

    do {
      let outcome = try await Subprocess.run(
        .path(.init(request.executablePath)),
        arguments: Arguments(request.arguments),
        environment: Environment.inherit.updating(environmentUpdates),
        workingDirectory: .some(.init(request.workingDirectory)),
        platformOptions: platformOptions,
        preferredBufferSize: 16 * 1_024
      ) { execution, inputWriter, outputSequence, errorSequence in
        #if os(Windows)
          let job = try Self.makeKillOnCloseJob(for: execution)
          defer { CloseHandle(job) }
        #endif

        do {
          try await Self.transfer(
            request: request,
            execution: execution,
            inputWriter: inputWriter,
            outputSequence: outputSequence,
            errorSequence: errorSequence,
            capture: capture
          )
        } catch {
          await Self.cancelProcessTree(execution)
          throw error
        }
      }

      let snapshot = await capture.snapshot()
      let exitCode: Int?
      switch outcome.terminationStatus {
      case .exited(let code):
        exitCode = Int(code)
      #if !os(Windows)
        case .signaled:
          exitCode = nil
      #endif
      }
      return ProviderProcessResult(
        standardOutput: snapshot.output,
        standardErrorTail: snapshot.error,
        exitCode: exitCode,
        terminationDescription: outcome.terminationStatus.description
      )
    } catch is CancellationError {
      throw CancellationError()
    } catch let error as MikroKhorosError {
      throw error
    } catch {
      throw MikroKhorosError.runtime(
        "ai.provider_process_failed",
        "the local AI adapter process could not be completed",
        details: ["adapterProcess": "failed"],
        suggestions: ["run `khoros adapters` and inspect the adapter status"]
      )
    }
  }

  public func runDialogue(
    _ request: ProviderProcessRequest,
    dialogue: any ProviderProcessDialogue
  ) async throws -> ProviderProcessResult {
    try Self.validate(request)
    let environmentUpdates = Dictionary(
      uniqueKeysWithValues: request.environment.map {
        (Environment.Key(rawValue: $0.key)!, $0.value)
      }
    )
    let capture = ProviderProcessCapture(
      maximumOutputBytes: request.maximumOutputBytes,
      maximumErrorBytes: request.maximumErrorBytes
    )
    do {
      let outcome = try await Subprocess.run(
        .path(.init(request.executablePath)),
        arguments: Arguments(request.arguments),
        environment: Environment.inherit.updating(environmentUpdates),
        workingDirectory: .some(.init(request.workingDirectory)),
        platformOptions: Self.platformOptions(),
        preferredBufferSize: 16 * 1_024
      ) { execution, inputWriter, outputSequence, errorSequence in
        #if os(Windows)
          let job = try Self.makeKillOnCloseJob(for: execution)
          defer { CloseHandle(job) }
        #endif
        do {
          try await Self.transferDialogue(
            request: request,
            execution: execution,
            inputWriter: inputWriter,
            outputSequence: outputSequence,
            errorSequence: errorSequence,
            capture: capture,
            dialogue: dialogue
          )
        } catch {
          if let cancel = await dialogue.cancellationFrame() {
            _ = try? await inputWriter.write(cancel)
            try? await inputWriter.finish()
          }
          await Self.cancelProcessTree(execution)
          throw error
        }
      }
      let snapshot = await capture.snapshot()
      let exitCode: Int?
      switch outcome.terminationStatus {
      case .exited(let code): exitCode = Int(code)
      #if !os(Windows)
        case .signaled: exitCode = nil
      #endif
      }
      return ProviderProcessResult(
        standardOutput: snapshot.output,
        standardErrorTail: snapshot.error,
        exitCode: exitCode,
        terminationDescription: outcome.terminationStatus.description
      )
    } catch is CancellationError {
      throw CancellationError()
    } catch let error as MikroKhorosError {
      throw error
    } catch {
      throw MikroKhorosError.runtime(
        "ai.provider_process_failed",
        "the interactive local AI adapter process could not be completed",
        suggestions: ["run `khoros adapters` and inspect the adapter status"]
      )
    }
  }

  private static func platformOptions() -> PlatformOptions {
    var options = PlatformOptions()
    #if os(Windows)
      options.createProcessGroup = true
      options.teardownSequence = [
        .gracefulShutDown(allowedDurationToNextStep: .seconds(3))
      ]
    #else
      // A pgroup value of zero asks posix_spawn to make the child the leader of
      // a new group. Cancellation below addresses that whole group.
      options.processGroupID = 0
      options.teardownSequence = [
        .send(signal: .terminate, allowedDurationToNextStep: .seconds(3))
      ]
    #endif
    return options
  }

  private enum TransferEvent: Sendable {
    case inputFinished
    case outputFinished
    case errorFinished
  }

  private static func transferDialogue(
    request: ProviderProcessRequest,
    execution: Execution,
    inputWriter: StandardInputWriter,
    outputSequence: AsyncBufferSequence,
    errorSequence: AsyncBufferSequence,
    capture: ProviderProcessCapture,
    dialogue: any ProviderProcessDialogue
  ) async throws {
    let writer = ProviderDialogueWriter(inputWriter)
    for frame in try await dialogue.initialFrames() {
      try await writer.write(frame)
    }
    await capture.markActivity()

    try await withThrowingTaskGroup(of: TransferEvent.self) { group in
      group.addTask {
        var framer = ProviderDialogueFramer(maximumFrameBytes: 1 * 1_024 * 1_024)
        for try await buffer in outputSequence {
          let data = Data(buffer: buffer)
          try await capture.appendOutput(data)
          for frame in try framer.ingest(data) {
            let action = try await dialogue.receiveFrame(frame)
            for reply in action.framesToWrite { try await writer.write(reply) }
            if action.finishInput { try await writer.finish() }
          }
        }
        if let residual = try framer.finish() {
          let action = try await dialogue.receiveFrame(residual)
          for reply in action.framesToWrite { try await writer.write(reply) }
          if action.finishInput { try await writer.finish() }
        }
        return .outputFinished
      }
      group.addTask {
        for try await buffer in errorSequence {
          await capture.appendError(Data(buffer: buffer))
        }
        return .errorFinished
      }
      if let inactivityTimeout = request.inactivityTimeout {
        group.addTask {
          while !Task.isCancelled {
            try await Task.sleep(for: min(inactivityTimeout / 4, .seconds(1)))
            if await capture.hasBeenInactive(for: inactivityTimeout) {
              throw MikroKhorosError.runtime(
                "ai.provider_inactivity_timeout",
                "the interactive local AI adapter stopped producing activity"
              )
            }
          }
          throw CancellationError()
        }
      }
      var completedStreams = 0
      while let event = try await group.next() {
        switch event {
        case .outputFinished, .errorFinished: completedStreams += 1
        case .inputFinished: break
        }
        if completedStreams == 2 {
          group.cancelAll()
          return
        }
      }
    }
  }

  private static func transfer(
    request: ProviderProcessRequest,
    execution: Execution,
    inputWriter: StandardInputWriter,
    outputSequence: AsyncBufferSequence,
    errorSequence: AsyncBufferSequence,
    capture: ProviderProcessCapture
  ) async throws {
    try await withThrowingTaskGroup(of: TransferEvent.self) { group in
      group.addTask {
        _ = try await inputWriter.write(request.standardInput, using: UTF8.self)
        try await inputWriter.finish()
        await capture.markActivity()
        return .inputFinished
      }
      group.addTask {
        for try await buffer in outputSequence {
          try await capture.appendOutput(Data(buffer: buffer))
        }
        return .outputFinished
      }
      group.addTask {
        for try await buffer in errorSequence {
          await capture.appendError(Data(buffer: buffer))
        }
        return .errorFinished
      }
      if let inactivityTimeout = request.inactivityTimeout {
        group.addTask {
          while !Task.isCancelled {
            try await Task.sleep(for: min(inactivityTimeout / 4, .seconds(1)))
            if await capture.hasBeenInactive(for: inactivityTimeout) {
              throw MikroKhorosError.runtime(
                "ai.provider_inactivity_timeout",
                "the local AI adapter stopped producing activity",
                suggestions: ["retry the request or inspect the adapter login state"]
              )
            }
          }
          throw CancellationError()
        }
      }

      var completedStreams = 0
      var inputFinished = false
      while let event = try await group.next() {
        switch event {
        case .inputFinished:
          inputFinished = true
        case .outputFinished, .errorFinished:
          completedStreams += 1
        }
        if inputFinished, completedStreams == 2 {
          group.cancelAll()
          return
        }
      }
    }
  }

  private static func validate(_ request: ProviderProcessRequest) throws {
    let executable = URL(fileURLWithPath: request.executablePath)
    let directory = URL(fileURLWithPath: request.workingDirectory)
    guard executable.path == request.executablePath, directory.path == request.workingDirectory
    else {
      throw MikroKhorosError.profile("provider executable and working directory must be absolute")
    }
    guard request.arguments.count <= 256,
      request.arguments.allSatisfy({ $0.count <= 4_096 && !$0.contains("\0") }),
      request.maximumOutputBytes > 0,
      request.maximumErrorBytes > 0
    else {
      throw MikroKhorosError.profile("provider process request exceeds its safety limits")
    }
  }

  private static func cancelProcessTree(_ execution: Execution) async {
    #if os(Windows)
      await execution.teardown(
        using: [.gracefulShutDown(allowedDurationToNextStep: .seconds(3))]
      )
    #else
      try? execution.send(signal: .terminate, toProcessGroup: true)
      try? await Task.sleep(for: .seconds(3))
      try? execution.send(signal: .kill, toProcessGroup: true)
    #endif
  }

  #if os(Windows)
    private static func makeKillOnCloseJob(for execution: Execution) throws -> HANDLE {
      guard let job = CreateJobObjectW(nil, nil) else {
        throw MikroKhorosError.runtime(
          "ai.provider_process_failed", "could not create a Windows provider job object"
        )
      }
      var information = JOBOBJECT_EXTENDED_LIMIT_INFORMATION()
      information.BasicLimitInformation.LimitFlags = DWORD(JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE)
      let configured = withUnsafePointer(to: &information) { pointer in
        SetInformationJobObject(
          job,
          JobObjectExtendedLimitInformation,
          UnsafeMutableRawPointer(mutating: pointer),
          DWORD(MemoryLayout<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>.size)
        )
      }
      guard configured, AssignProcessToJobObject(job, execution.processIdentifier.processDescriptor)
      else {
        CloseHandle(job)
        throw MikroKhorosError.runtime(
          "ai.provider_process_failed", "could not constrain the Windows provider process tree"
        )
      }
      return job
    }
  #endif
}

private actor ProviderProcessCapture {
  private let maximumOutputBytes: Int
  private let maximumErrorBytes: Int
  private var output = Data()
  private var error = Data()
  private var lastActivity = ContinuousClock.now

  init(maximumOutputBytes: Int, maximumErrorBytes: Int) {
    self.maximumOutputBytes = maximumOutputBytes
    self.maximumErrorBytes = maximumErrorBytes
    output.reserveCapacity(min(maximumOutputBytes, 64 * 1_024))
    error.reserveCapacity(min(maximumErrorBytes, 16 * 1_024))
  }

  func markActivity() {
    lastActivity = .now
  }

  func appendOutput(_ data: Data) throws {
    guard output.count <= maximumOutputBytes - data.count else {
      throw MikroKhorosError.runtime(
        "ai.provider_response_too_large",
        "the local AI adapter response exceeded the configured byte limit"
      )
    }
    output.append(data)
    lastActivity = .now
  }

  func appendError(_ data: Data) {
    if data.count >= maximumErrorBytes {
      error = data.suffix(maximumErrorBytes)
    } else {
      let overflow = max(0, error.count + data.count - maximumErrorBytes)
      if overflow > 0 { error.removeFirst(overflow) }
      error.append(data)
    }
    lastActivity = .now
  }

  func hasBeenInactive(for duration: Duration) -> Bool {
    lastActivity.duration(to: .now) >= duration
  }

  func snapshot() -> (output: Data, error: Data) {
    (output, error)
  }
}

private actor ProviderDialogueWriter {
  private let writer: StandardInputWriter
  private var finished = false

  init(_ writer: StandardInputWriter) {
    self.writer = writer
  }

  func write(_ frame: Data) async throws {
    guard !finished else {
      throw AIProviderProtocolFailure.invalidSequence
    }
    _ = try await writer.write(frame)
    if frame.last != 0x0A { _ = try await writer.write([0x0A]) }
  }

  func finish() async throws {
    guard !finished else { return }
    finished = true
    try await writer.finish()
  }
}

private struct ProviderDialogueFramer {
  let maximumFrameBytes: Int
  private var buffer = Data()

  init(maximumFrameBytes: Int) {
    self.maximumFrameBytes = maximumFrameBytes
  }

  mutating func ingest(_ data: Data) throws -> [Data] {
    buffer.append(data)
    var result: [Data] = []
    while let newline = buffer.firstIndex(of: 0x0A) {
      var frame = Data(buffer.prefix(upTo: newline))
      buffer.removeSubrange(...newline)
      if frame.last == 0x0D { frame.removeLast() }
      if frame.isEmpty { continue }
      guard frame.count <= maximumFrameBytes else {
        throw AIProviderProtocolFailure.oversizedFrame
      }
      result.append(frame)
    }
    guard buffer.count <= maximumFrameBytes else {
      throw AIProviderProtocolFailure.oversizedFrame
    }
    return result
  }

  mutating func finish() throws -> Data? {
    guard !buffer.isEmpty else { return nil }
    if buffer.last == 0x0D { buffer.removeLast() }
    guard buffer.count <= maximumFrameBytes else {
      throw AIProviderProtocolFailure.oversizedFrame
    }
    defer { buffer.removeAll() }
    return buffer
  }
}
