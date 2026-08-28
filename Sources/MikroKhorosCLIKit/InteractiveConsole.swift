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
import MikroKhorosServices
import MikroKhorosTemplates

public enum ConsoleControl: Equatable, Sendable {
  case queue
  case pause
  case resume
  case cancel(Int)
  case clear
  case context
  case help
  case quit
  case forceQuit

  public init(source: String) throws {
    let parts = source.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    guard let command = parts.first else {
      throw MikroKhorosError.command("missing console control")
    }
    switch command {
    case ":queue":
      guard parts.count == 1 else { throw Self.usage(":queue") }
      self = .queue
    case ":pause":
      guard parts.count == 1 else { throw Self.usage(":pause") }
      self = .pause
    case ":resume":
      guard parts.count == 1 else { throw Self.usage(":resume") }
      self = .resume
    case ":cancel":
      guard parts.count == 2, let id = Int(parts[1]), id > 0 else {
        throw Self.usage(":cancel <queue-id>")
      }
      self = .cancel(id)
    case ":clear":
      guard parts.count == 1 else { throw Self.usage(":clear") }
      self = .clear
    case ":context":
      guard parts.count == 1 else { throw Self.usage(":context") }
      self = .context
    case ":help":
      guard parts.count == 1 else { throw Self.usage(":help") }
      self = .help
    case ":quit":
      guard parts.count == 1 else { throw Self.usage(":quit") }
      self = .quit
    case ":quit!":
      guard parts.count == 1 else { throw Self.usage(":quit!") }
      self = .forceQuit
    default:
      throw MikroKhorosError.command("unknown console control '\(command)'")
    }
  }

  private static func usage(_ value: String) -> MikroKhorosError {
    MikroKhorosError.command("usage: \(value)")
  }
}

private struct QueuedConsoleCommand: Sendable {
  let id: Int
  let submission: InteractiveCommandSubmission
  let arguments: [String]
}

public struct ConsoleQueueSnapshot: Equatable, Sendable {
  public let runningID: Int?
  public let pendingIDs: [Int]
  public let paused: Bool
  public let barrierID: Int?
  public let stopping: Bool

  public var isIdle: Bool { runningID == nil && pendingIDs.isEmpty }
}

private final class ConsoleCommandQueue: @unchecked Sendable {
  private let lock = NSLock()
  private let maximumDepth: Int
  private var nextID = 1
  private var pending: [QueuedConsoleCommand] = []
  private var running: QueuedConsoleCommand?
  private var runningTask: Task<Int, Never>?
  private var paused = false
  private var barrierID: Int?
  private var stopping = false
  private var forced = false

  init(maximumDepth: Int) { self.maximumDepth = maximumDepth }

  func enqueue(
    submission: InteractiveCommandSubmission,
    arguments: [String]
  ) -> Int? {
    lock.withConsoleLock {
      guard !stopping, pending.count + (running == nil ? 0 : 1) < maximumDepth else {
        return nil
      }
      let item = QueuedConsoleCommand(id: nextID, submission: submission, arguments: arguments)
      nextID += 1
      pending.append(item)
      return item.id
    }
  }

  func hasCapacity() -> Bool {
    lock.withConsoleLock {
      !stopping && pending.count + (running == nil ? 0 : 1) < maximumDepth
    }
  }

  func takeNext() -> QueuedConsoleCommand? {
    lock.withConsoleLock {
      guard !paused, running == nil, !pending.isEmpty else { return nil }
      let item = pending.removeFirst()
      running = item
      return item
    }
  }

  func attach(task: Task<Int, Never>, to id: Int) {
    lock.withConsoleLock {
      guard running?.id == id else {
        task.cancel()
        return
      }
      runningTask = task
    }
  }

  func finish(id: Int, status: Int) {
    lock.withConsoleLock {
      guard running?.id == id else { return }
      if status != 0, running?.submission.stopsQueueOnError == true {
        paused = true
        barrierID = id
      }
      running = nil
      runningTask = nil
    }
  }

  func pause() { lock.withConsoleLock { paused = true } }

  func resume() {
    lock.withConsoleLock {
      paused = false
      barrierID = nil
    }
  }

  func clear() -> [Int] {
    lock.withConsoleLock {
      let removed = pending.map(\.id)
      pending.removeAll()
      return removed
    }
  }

  func cancel(id: Int) -> String {
    lock.withConsoleLock {
      if let index = pending.firstIndex(where: { $0.id == id }) {
        pending.remove(at: index)
        return "pending"
      }
      if running?.id == id {
        runningTask?.cancel()
        return "running"
      }
      return "not_found"
    }
  }

  func requestGracefulStop() {
    lock.withConsoleLock {
      stopping = true
      paused = false
      barrierID = nil
    }
  }

  func forceStop() {
    lock.withConsoleLock {
      stopping = true
      forced = true
      pending.removeAll()
      runningTask?.cancel()
      paused = false
    }
  }

  func shouldWorkerExit() -> Bool {
    lock.withConsoleLock {
      forced || (stopping && running == nil && pending.isEmpty)
    }
  }

  func snapshot() -> ConsoleQueueSnapshot {
    lock.withConsoleLock {
      ConsoleQueueSnapshot(
        runningID: running?.id,
        pendingIDs: pending.map(\.id),
        paused: paused,
        barrierID: barrierID,
        stopping: stopping
      )
    }
  }
}

struct ConsoleForegroundRequest: Sendable {
  let id: Int
  let prompt: String
  let hidden: Bool
}

final class ConsoleCommandIO: CommandIO, @unchecked Sendable {
  private let condition = NSCondition()
  private var output = ""
  private var nextRequestID = 1
  private var request: ConsoleForegroundRequest?
  private var responseReady = false
  private var response: String?
  private var inputCharacterLimit: Int

  init(maximumInputCharacters: Int) {
    inputCharacterLimit = maximumInputCharacters
  }

  var isInteractive: Bool { true }

  func writeStandardOutput(_ text: String) {
    condition.withConsoleCondition {
      output += text
      condition.broadcast()
    }
  }

  func writeStandardError(_ text: String) { writeStandardOutput(text) }

  func readLine(prompt: String, hidden: Bool) throws -> String? {
    condition.lock()
    defer { condition.unlock() }
    while request != nil { condition.wait() }
    let current = ConsoleForegroundRequest(
      id: nextRequestID,
      prompt: prompt,
      hidden: hidden
    )
    nextRequestID += 1
    request = current
    responseReady = false
    response = nil
    condition.broadcast()
    while !responseReady { condition.wait() }
    let result = response
    request = nil
    response = nil
    responseReady = false
    condition.broadcast()
    return result
  }

  func readStandardInputToEnd() throws -> Data {
    Data((try readLine(prompt: "Input: ", hidden: true) ?? "").utf8)
  }

  func foregroundRequest() -> ConsoleForegroundRequest? {
    condition.withConsoleCondition { request }
  }

  func answer(requestID: Int, value: String?) {
    condition.withConsoleCondition {
      guard request?.id == requestID else { return }
      response = value
      responseReady = true
      condition.broadcast()
    }
  }

  func hasActivity() -> Bool {
    condition.withConsoleCondition { !output.isEmpty || request != nil }
  }

  func drainOutput() -> String {
    condition.withConsoleCondition {
      let result = output
      output.removeAll(keepingCapacity: true)
      return result
    }
  }

  func update(maximumInputCharacters: Int) {
    condition.withConsoleCondition { inputCharacterLimit = maximumInputCharacters }
  }

  func maximumInputCharacters() -> Int {
    condition.withConsoleCondition { inputCharacterLimit }
  }
}

public enum InteractiveConsole {
  private struct ResolvedManagementContext {
    let interface: ObjectManagementInterface
    let humanHost: ObjectHumanHostService?
    let objectID: String
    let worldID: String?
  }

  private struct ManagementFieldPromptResult {
    let values: [String]
    let action: InteractiveFieldAction?
    let resolvedValues: [String: JSONValue]
  }

  @discardableResult
  public static func run(
    initialGlobals: CommandGlobalOptions,
    io _: any CommandIO,
    terminal suppliedTerminal: (any TerminalBackend)? = nil,
    historyURL: URL = ConsoleHistoryStore.defaultURL,
    webHost: (any KhorosWebServing)? = nil,
    currentValueResolver: CommandCurrentValueResolver? = nil
  ) async -> Int {
    let terminal = suppliedTerminal ?? SystemTerminalBackend()
    guard terminal.isInteractive else {
      writeConsoleIssue(
        code: "console.tty_required",
        message: "the interactive console requires terminal input and output",
        terminal: terminal
      )
      return 1
    }
    do {
      try terminal.begin()
      defer { terminal.end() }
      return try await session(
        initialGlobals: initialGlobals,
        terminal: terminal,
        historyURL: historyURL,
        webHost: webHost,
        currentValueResolver: currentValueResolver
      )
    } catch {
      terminal.end()
      writeConsoleIssue(error: error, terminal: terminal)
      return 1
    }
  }

  private static func session(
    initialGlobals: CommandGlobalOptions,
    terminal: any TerminalBackend,
    historyURL: URL,
    webHost: (any KhorosWebServing)?,
    currentValueResolver: CommandCurrentValueResolver?
  ) async throws -> Int {
    var globals = initialGlobals
    var applicationSession = try makeApplicationSession(for: globals)
    var configuration = try applicationSession.configuration()
    // The configuration loader performs reset/transaction recovery under the
    // product lock. History is product data too, so open it only after a
    // second lock-scoped recovery boundary rather than allowing an interrupted
    // reset/transaction to be observed by the console.
    let history = try ProductDataResetService.withRecoveredPendingReset(
      root: MikroKhorosPaths.root
    ) { _ in
      try ConsoleHistoryStore(url: historyURL, configuration: configuration)
    }
    (terminal as? SystemTerminalBackend)?.setEscapeTimeout(
      milliseconds: configuration.console.escapeTimeoutMilliseconds
    )
    let queue = ConsoleCommandQueue(maximumDepth: configuration.console.maximumQueueDepth)
    let commandIO = ConsoleCommandIO(
      maximumInputCharacters: configuration.console.maximumInputCharacters
    )
    let presentation = PresentationEnvironment.resolve(
      globals: globals,
      configuration: configuration,
      isInteractive: true
    )
    let editor = LineEditor(
      terminal: terminal,
      unicodeEnabled: presentation.unicodeEnabled && terminal.capabilities.supportsUnicode
    )
    terminal.writeScrollback(
      consoleHeader(
        globals: globals,
        configuration: configuration,
        terminal: terminal,
        applicationSession: applicationSession
      )
    )

    let worker = Task {
      await runQueue(queue, io: commandIO, webHost: webHost)
    }

    var shouldQuit = false
    var pendingInterruptArmed = false
    while !shouldQuit {
      configuration = try loadConfiguration(for: globals, applicationSession: applicationSession)
      (terminal as? SystemTerminalBackend)?.setEscapeTimeout(
        milliseconds: configuration.console.escapeTimeoutMilliseconds
      )
      commandIO.update(
        maximumInputCharacters: configuration.console.maximumInputCharacters
      )
      let commandHistory = history.allEntries().reversed().map(\.commandPath)
      let result = try readLine(
        editor: editor,
        terminal: terminal,
        commandIO: commandIO,
        prompt: editor.prompt("khoros"),
        maximumCharacters: configuration.console.maximumInputCharacters,
        history: Array(commandHistory),
        showSuggestionsWhenEmpty: false,
        suggestions: { source in
          let isBarrier = source.hasPrefix("&")
          let lookup =
            isBarrier
            ? source.dropFirst().trimmingCharacters(in: .whitespaces)
            : source
          let prefix = isBarrier ? "& " : ""
          let catalog = CommandCatalog.completions(
            for: lookup,
            limit: configuration.console.maximumSuggestions
          ).map {
            LineEditorSuggestion(value: prefix + $0.command, summary: $0.summary)
          }
          let recalled = commandHistory.filter {
            lookup.isEmpty || $0.localizedCaseInsensitiveContains(lookup)
          }.map { LineEditorSuggestion(value: prefix + $0, summary: "history") }
          var seen = Set<String>()
          return (catalog + recalled).filter { seen.insert($0.value).inserted }
            .prefix(configuration.console.maximumSuggestions).map { $0 }
        }
      )
      switch result {
      case .cancelled:
        pendingInterruptArmed = false
      case .interrupted(let draft):
        let snapshot = queue.snapshot()
        if !draft.isEmpty {
          pendingInterruptArmed = false
        } else if let id = snapshot.runningID {
          terminal.write("cancel: \(id) (\(queue.cancel(id: id)))\n")
          pendingInterruptArmed = false
        } else if snapshot.isIdle {
          queue.requestGracefulStop()
          shouldQuit = true
        } else if snapshot.paused {
          if pendingInterruptArmed {
            _ = queue.clear()
            queue.forceStop()
            shouldQuit = true
          } else {
            terminal.write(
              "queue: \(snapshot.pendingIDs.count) pending; press Ctrl-C again to clear and exit\n"
            )
            pendingInterruptArmed = true
          }
        } else {
          terminal.write(render(snapshot: snapshot))
          pendingInterruptArmed = false
        }
      case .endOfInput:
        pendingInterruptArmed = false
        let snapshot = queue.snapshot()
        if snapshot.isIdle {
          queue.requestGracefulStop()
          shouldQuit = true
        } else {
          terminal.write(render(snapshot: snapshot))
        }
      case .suspended:
        preconditionFailure("readLine resolves suspension internally")
      case .submitted(let raw):
        pendingInterruptArmed = false
        let source = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { continue }
        if source.hasPrefix(":") {
          do {
            let previousConfigurationPath = globals.configurationPath
            let control = try ConsoleControl(source: source)
            shouldQuit = try handle(
              control: control,
              globals: &globals,
              queue: queue,
              commandIO: commandIO,
              editor: editor,
              terminal: terminal,
              configuration: configuration
            )
            if !shouldQuit, previousConfigurationPath != globals.configurationPath {
              applicationSession = try makeApplicationSession(for: globals)
              configuration = try applicationSession.configuration()
            }
          } catch {
            writeConsoleIssue(error: error, terminal: terminal)
          }
          continue
        }
        let barrier = source.hasPrefix("&")
        let commandPath =
          barrier
          ? source.dropFirst().trimmingCharacters(in: .whitespaces)
          : source
        guard !commandPath.isEmpty else {
          writeConsoleIssue(
            code: "console.command_required",
            message: "& must prefix a command path",
            terminal: terminal
          )
          continue
        }
        let tokens: [String]
        do {
          tokens = try CommandLineTokenizer.tokenize(commandPath)
        } catch {
          writeConsoleIssue(error: error, terminal: terminal)
          continue
        }
        let matchingDefinition = CommandCatalog.canonical.compactMap {
          definition -> (path: [String], definition: CommandDefinition)? in
          definition.allPaths.filter { tokens.starts(with: $0) }
            .max(by: { $0.count < $1.count }).map { ($0, definition) }
        }.max(by: { $0.path.count < $1.path.count })
        let submission: InteractiveCommandSubmission
        let arguments: [String]
        if let match = matchingDefinition, tokens.count == match.path.count {
          let definition = match.definition
          guard
            let built = try await build(
              definition: definition,
              barrier: barrier,
              globals: globals,
              configuration: configuration,
              history: history,
              editor: editor,
              terminal: terminal,
              commandIO: commandIO,
              currentValueResolver: currentValueResolver,
              applicationSession: applicationSession
            )
          else {
            continue
          }
          submission = built
          arguments = try CommandParser.arguments(for: submission)
          try history.append(submission, definition: definition)
        } else {
          let directArguments = globals.arguments + tokens
          if let parsed = try? CommandParser.parse(directArguments) {
            submission = InteractiveCommandSubmission(
              commandPath: parsed.definition.command,
              values: parsed.fieldValues,
              explicitFieldIDs: Set(parsed.fieldValues.keys),
              globals: globals,
              stopsQueueOnError: barrier
            )
            try history.append(submission, definition: parsed.definition)
          } else {
            submission = InteractiveCommandSubmission(
              commandPath: tokens.joined(separator: " "),
              values: [:],
              globals: globals,
              stopsQueueOnError: barrier
            )
          }
          arguments = directArguments
        }
        var queuedID = queue.enqueue(submission: submission, arguments: arguments)
        if queuedID == nil {
          terminal.write("queue is full; the completed form is retained until space is available\n")
        }
        while queuedID == nil, !shouldQuit {
          let capacityInput = try readLine(
            editor: editor,
            terminal: terminal,
            commandIO: commandIO,
            prompt: editor.prompt("queue full"),
            maximumCharacters: configuration.console.maximumInputCharacters,
            history: [],
            suggestions: { source in
              [":queue", ":resume", ":cancel", ":clear", ":quit", ":quit!"]
                .filter { source.isEmpty || $0.hasPrefix(source) }
                .map { LineEditorSuggestion(value: $0, summary: "console control") }
            },
            returnWhen: queue.hasCapacity
          )
          switch capacityInput {
          case .submitted(let rawControl):
            let controlSource = rawControl.trimmingCharacters(in: .whitespacesAndNewlines)
            if !controlSource.isEmpty {
              guard controlSource.hasPrefix(":") else {
                writeConsoleIssue(
                  code: "console.queue_full",
                  message: "the completed form is retained; enter a console control",
                  terminal: terminal
                )
                continue
              }
              do {
                shouldQuit = try handle(
                  control: ConsoleControl(source: controlSource),
                  globals: &globals,
                  queue: queue,
                  commandIO: commandIO,
                  editor: editor,
                  terminal: terminal,
                  configuration: configuration
                )
              } catch {
                writeConsoleIssue(error: error, terminal: terminal)
              }
            }
          case .cancelled, .interrupted:
            terminal.write("queue: completed form retained\n")
          case .endOfInput:
            terminal.write(render(snapshot: queue.snapshot()))
          case .suspended:
            preconditionFailure("readLine resolves suspension internally")
          }
          if !shouldQuit {
            queuedID = queue.enqueue(submission: submission, arguments: arguments)
          }
        }
        guard !shouldQuit else { continue }
        terminal.write("queued: \(queuedID.map(String.init) ?? "accepted")\n")
      }
    }

    while !queue.shouldWorkerExit() {
      try service(commandIO: commandIO, editor: editor, terminal: terminal)
      try await Task.sleep(for: .milliseconds(25))
    }
    _ = await worker.value
    try service(commandIO: commandIO, editor: editor, terminal: terminal)
    terminal.write("console: closed\n")
    return 0
  }

  private static func runQueue(
    _ queue: ConsoleCommandQueue,
    io: ConsoleCommandIO,
    webHost: (any KhorosWebServing)?
  ) async {
    while !queue.shouldWorkerExit() {
      guard let item = queue.takeNext() else {
        try? await Task.sleep(for: .milliseconds(25))
        continue
      }
      let clock = ContinuousClock()
      let started = clock.now
      let barrier = item.submission.stopsQueueOnError ? "& " : ""
      io.writeStandardOutput("#\(item.id)  \(barrier)\(item.submission.commandPath)  running\n")
      let task = Task {
        await CommandExecutor.execute(arguments: item.arguments, io: io, webHost: webHost)
      }
      queue.attach(task: task, to: item.id)
      let status = await task.value
      queue.finish(id: item.id, status: status)
      let duration = clock.now - started
      let milliseconds =
        duration.components.seconds * 1_000
        + duration.components.attoseconds / 1_000_000_000_000_000
      let label = status == 0 ? "success" : "error"
      io.writeStandardOutput(
        "#\(item.id)  \(barrier)\(item.submission.commandPath)  \(label)  \(milliseconds) ms\n"
      )
    }
  }

  private static func consoleHeader(
    globals: CommandGlobalOptions,
    configuration: RuntimeConfiguration,
    terminal: any TerminalBackend,
    applicationSession: PersistentProductApplicationSession
  ) -> String {
    let record: WorldCatalogRecord?
    record = try? applicationSession.withAuthoritativeRead { context in
      try context.catalog().selected(globals.worldID)
    }
    let presentation = PresentationEnvironment.resolve(
      globals: globals,
      configuration: configuration,
      isInteractive: true
    )
    let unicode = presentation.unicodeEnabled && terminal.capabilities.supportsUnicode
    let accent: (String) -> String = { value in
      presentation.colorEnabled && terminal.capabilities.supportsColor
        ? "\u{1B}[1;36m\(value)\u{1B}[0m" : value
    }
    let dim: (String) -> String = { value in
      presentation.colorEnabled && terminal.capabilities.supportsColor
        ? "\u{1B}[2m\(value)\u{1B}[0m" : value
    }
    let world =
      record.map {
        "\($0.name) \(unicode ? "·" : "-") \(String($0.id.prefix(8)))"
      } ?? "not initialized"
    let next = record == nil ? "khoros init" : "agent show agent"
    return """
      \(accent("mikrokhoros"))  \(dim("interactive console"))
      \(dim("product"))    \(TerminalText.escapedUntrusted(MikroKhorosPaths.root.path))
      \(dim("world"))      \(TerminalText.escapedUntrusted(world))
      \(dim("next"))       \(accent(next))
      \(dim("Type a command, press Tab to browse, or :help for controls."))

      """
  }

  private static func build(
    definition: CommandDefinition,
    barrier: Bool,
    globals: CommandGlobalOptions,
    configuration: RuntimeConfiguration,
    history: ConsoleHistoryStore,
    editor: LineEditor,
    terminal: any TerminalBackend,
    commandIO: ConsoleCommandIO,
    currentValueResolver: CommandCurrentValueResolver?,
    applicationSession: PersistentProductApplicationSession
  ) async throws -> InteractiveCommandSubmission? {
    var capturedGlobals = globals
    let resolvedWorldID = try selectedWorldID(
      globals: globals,
      configuration: configuration,
      applicationSession: applicationSession
    )
    if definition.requiresSelectedWorld, capturedGlobals.worldID == nil {
      let worldField = InteractiveGlobalField.world
      let result = try readLine(
        editor: editor,
        terminal: terminal,
        commandIO: commandIO,
        prompt: editor.prompt(worldField.interactiveAliases.name),
        help: worldField.interactiveAliases.help,
        maximumCharacters: configuration.console.maximumInputCharacters,
        history: [],
        suggestions: { source in
          guard let resolvedWorldID,
            source.isEmpty || resolvedWorldID.localizedCaseInsensitiveContains(source)
          else { return [] }
          return [.init(value: resolvedWorldID, summary: "current world")]
        }
      )
      switch result {
      case .cancelled, .interrupted, .endOfInput:
        return nil
      case .suspended:
        preconditionFailure("readLine resolves suspension internally")
      case .submitted(let source):
        capturedGlobals.worldID = source.isEmpty ? resolvedWorldID : source
      }
    }
    let worldID = try selectedWorldID(
      globals: capturedGlobals,
      configuration: configuration,
      applicationSession: applicationSession
    )
    let context = CommandResolutionContext(
      configuration: configuration,
      globals: capturedGlobals,
      worldID: worldID
    )
    var values: [String: [String]] = [:]
    var explicit = Set<String>()
    var fieldActions: [String: InteractiveFieldAction] = [:]
    let adapterRegistry = AIAdapterRegistry.loadDefault()
    var profileAvailability: AIAdapterAvailability?
    var expandedInventoryConfiguration = false
    for (fieldIndex, field) in definition.fields.enumerated() {
      // The scope-move and exact-object-delete confirmation switches are
      // deliberately non-interactive escape hatches for scripts. The guided
      // console owns each confirmation choreography itself, so exposing these
      // booleans as ordinary form fields would create a misleading third
      // prompt and could make the user think the five-second second step had
      // been skipped.
      if [CommandKind.inventoryMove, .inventoryCopiesDelete].contains(definition.kind),
        field.id == "confirm-first" || field.id == "confirm-second"
      {
        continue
      }
      if expandedInventoryConfiguration, definition.kind == .inventoryConfigure,
        field.id == "unset"
      {
        continue
      }
      let selectedAdapter = values["adapter"]?.first.flatMap(adapterRegistry.definition(id:))
      if definition.kind == .agentProfileSet, let selectedAdapter {
        let applies: Bool
        switch field.id {
        case "endpoint": applies = selectedAdapter.category != .localCLI
        case "credential-env": applies = selectedAdapter.category == .provider
        case "temperature": applies = selectedAdapter.supportsTemperature
        case "max-output-tokens": applies = selectedAdapter.supportsMaximumOutputTokens
        case "reasoning": applies = selectedAdapter.supportsReasoning
        case "service-tier": applies = selectedAdapter.supportsServiceTier
        case "working-directory": applies = selectedAdapter.category == .localCLI
        default: applies = true
        }
        if !applies { continue }
        if selectedAdapter.category == .localCLI, profileAvailability == nil,
          field.id != "adapter"
        {
          profileAvailability = await adapterRegistry.diagnose(adapterID: selectedAdapter.id)
        }
      }
      let managementContext = try managementInterface(
        for: definition.kind,
        values: values,
        globals: capturedGlobals,
        configuration: configuration,
        applicationSession: applicationSession
      )
      let management = managementContext?.interface
      if definition.kind == .inventoryConfigure,
        field.id == "set",
        let inventoryID = values["inventory-id"]?.first,
        let managementContext
      {
        let packageFields = try inventoryConfigurationFields(
          inventoryID: inventoryID,
          configuration: configuration,
          applicationSession: applicationSession
        )
        if !packageFields.isEmpty {
          expandedInventoryConfiguration = true
          for managementField in packageFields {
            let current = try inventoryConfigurationCurrentValue(
              inventoryID: inventoryID,
              field: managementField,
              configuration: configuration,
              applicationSession: applicationSession
            )
            guard
              let result = try promptManagementField(
                managementField,
                actionID: "config",
                currentValue: current,
                host: managementContext.humanHost,
                worldID: managementContext.worldID,
                objectID: managementContext.objectID,
                enteredValues: [:],
                editor: editor,
                terminal: terminal,
                commandIO: commandIO,
                history: history,
                configuration: configuration,
              )
            else {
              return nil
            }
            if !result.values.isEmpty {
              values["set", default: []].append(
                "\(managementField.id)=\(result.values.joined(separator: ","))"
              )
              explicit.insert("set")
            }
            if result.action == .useFromGeneral {
              values["unset", default: []].append(managementField.id)
              explicit.insert("unset")
              fieldActions[managementField.id] = .useFromGeneral
            } else if result.action == .keepCurrent {
              fieldActions[managementField.id] = .keepCurrent
            }
          }
          // The typed object contract owns all configuration fields. Do not
          // subsequently ask for the legacy raw --unset field as a second,
          // conflicting form.
          continue
        }
      }
      if field.id == "input",
        let actionID = values["action"]?.first,
        let action = management?.actions.first(where: {
          $0.id == actionID
            && (definition.kind == .inventoryActionRun
              ? $0.scope.acceptsInventory
              : $0.scope.acceptsWorld)
        }),
        let managementContext
      {
        var assignments: [String] = []
        var enteredValues: [String: JSONValue] = [:]
        var actionFields = action.inputFields
        // ManagementAction keeps `inputFields` canonical, but this fallback
        // makes old decoded manifests behave exactly as before when they only
        // contain the compatibility dictionaries.
        if actionFields.isEmpty {
          actionFields = action.parameters.compactMap { parameter in
            try? ManagementField(
              id: parameter,
              label: parameter,
              kind: action.inputTypes[parameter] ?? .text,
              defaultValue: action.inputDefaults[parameter],
              choices: action.inputChoices[parameter]
                ?? ((action.inputTypes[parameter] ?? .text) == .boolean
                  ? ["false", "true"] : [])
            )
          }
        }
        for managementField in actionFields {
          guard
            let result = try promptManagementField(
              managementField,
              actionID: action.id,
              currentValue: managementCurrentValue(
                enteredValues[managementField.id],
                field: managementField
              ),
              host: managementContext.humanHost,
              worldID: managementContext.worldID,
              objectID: managementContext.objectID,
              enteredValues: enteredValues,
              editor: editor,
              terminal: terminal,
              commandIO: commandIO,
              history: history,
              configuration: configuration,
            )
          else {
            return nil
          }
          for (key, value) in result.resolvedValues { enteredValues[key] = value }
          if !result.values.isEmpty {
            let serialized =
              result.values.count == 1
              ? result.values[0]
              : "[\(result.values.map { "\($0)" }.joined(separator: ","))]"
            assignments.append("\(managementField.id)=\(serialized)")
            enteredValues[managementField.id] =
              result.values.count == 1
              ? .string(result.values[0])
              : .array(result.values.map(JSONValue.string))
            explicit.insert(field.id)
          } else if result.action == .keepCurrent {
            // Action execution still requires one string per declared
            // parameter. A current value supplied by a host is safe to pass
            // through here; the semantic action is retained separately for
            // clients that inspect the submission.
            fieldActions[managementField.id] = .keepCurrent
            if let current = enteredValues[managementField.id] {
              assignments.append("\(managementField.id)=\(managementInputText(current))")
            }
            explicit.insert(field.id)
          }
        }
        if !assignments.isEmpty { values[field.id] = assignments }
        continue
      }
      let currentValue = try await
        (currentValueResolver ?? Self.currentValueResolver(for: applicationSession))(
          definition,
          field,
          values,
          context
        )
      // `default-khoros` is a guided-form default, not a parser default.
      // Keeping it here means the historical one-shot command
      // `world create` (with no --template) remains an Empty world while an
      // interactive user gets the product's normal template as the first
      // choice. The explicit `empty` choice below is the opt-out.
      let isWorldCreateTemplate =
        definition.kind == .worldCreate && field.id == "template"
      let resolvedDefault =
        isWorldCreateTemplate
        ? "default-khoros"
        : field.defaultValue?.resolve(in: context)
      var available = CompletionResolver.values(
        for: field.completion,
        globals: capturedGlobals,
        configuration: configuration,
        applicationSession: applicationSession
      )
      if isWorldCreateTemplate {
        // Interactive creation defaults to the standard host template, while
        // Empty remains an explicit opt-out. Keep user templates between the
        // default and Empty so the selector reads like the product's actual
        // choices rather than exposing the catalog's storage order.
        let nonSpecial = available.filter {
          $0.caseInsensitiveCompare("default-khoros") != .orderedSame
            && $0.caseInsensitiveCompare("empty") != .orderedSame
        }
        available = ["default-khoros"] + nonSpecial + ["empty"]
      }
      if definition.kind == .inventoryDeploy, field.id == "to" {
        // The root World is a valid destination but is intentionally omitted
        // from ordinary world-object completion (the world itself is not a
        // child object). Keep it in this destination palette so typing a
        // prefix such as `wo` still offers the default target.
        available = ["world"] + available
      }
      if definition.kind == .agentProfileSet,
        let adapterID = values["adapter"]?.first,
        let local = adapterRegistry.localDefinition(id: adapterID)
      {
        switch field.id {
        case "model":
          available = (profileAvailability?.models ?? local.fallbackModels).map(\.id)
        case "reasoning":
          let model = values["model"]?.first ?? "default"
          let modelOptions =
            (profileAvailability?.models ?? local.fallbackModels)
            .first(where: { $0.id == model })?.reasoningOptions ?? []
          available = modelOptions.isEmpty ? local.reasoningOptions : modelOptions
        case "service-tier":
          let model = values["model"]?.first ?? "default"
          let modelOptions =
            (profileAvailability?.models ?? local.fallbackModels)
            .first(where: { $0.id == model })?.serviceTierOptions ?? []
          available = modelOptions.isEmpty ? local.serviceTierOptions : modelOptions
        default:
          break
        }
      }
      if definition.kind == .inventoryMove, field.id == "to" {
        // Scope destinations are not ordinary world destinations: General is
        // a first-class human scope, while every World is offered by both its
        // friendly name and exact identity so the accepted value is never
        // hidden behind a label.
        available = CompletionResolver.values(
          for: .inventoryScope,
          globals: capturedGlobals,
          configuration: configuration,
          applicationSession: applicationSession
        )
      }
      if field.id == "action" {
        available +=
          management?.actions.filter {
            definition.kind == .inventoryActionRun
              ? $0.scope.acceptsInventory : $0.scope.acceptsWorld
          }.map(\.id) ?? []
      } else if field.id == "view" {
        available +=
          management?.views.filter {
            definition.kind == .inventoryViewShow
              ? $0.scope.acceptsInventory : $0.scope.acceptsWorld
          }.map(\.id) ?? []
      }
      // A persisted value is not a default. It is offered as an explicit
      // action and is also the safe fallback for an untouched optional field.
      // This distinction prevents a fresh declaration default from replacing
      // the value the user actually stored.
      let effectiveDefault: String? =
        currentValue?.isPresent == true
        ? nil
        : (resolvedDefault
          ?? (field.cardinality == .required && Set(available).count == 1 ? available.first : nil))
      let interactiveAliases = field.interactiveAliases
      let keepCurrentSuggestion: LineEditorSuggestion? =
        currentValue?.isPresent == true
        ? .keepCurrent(currentValue?.promptValue, secret: currentValue?.isSecret == true)
        : nil
      let useFromGeneralSuggestion: LineEditorSuggestion? =
        currentValue?.hasGeneralValue == true
        ? .useFromGeneral(
          currentValue?.generalValue,
          secret: currentValue?.generalValueIsSecret == true
        )
        : nil
      var collected: [String] = []
      var finishedRepeatedField = false
      repeat {
        let prompt = editor.prompt(
          fieldPromptLabel(
            index: fieldIndex,
            count: definition.fields.count,
            field: field,
            currentValue: currentValue?.promptValue
          )
        )
        let safeHistory = history.values(commandPath: definition.command, fieldID: field.id)
        let result = try readLine(
          editor: editor,
          terminal: terminal,
          commandIO: commandIO,
          prompt: prompt,
          help: field.interactiveHelp,
          maximumCharacters: configuration.console.maximumInputCharacters,
          history: safeHistory.map(interactiveAliases.displayValue),
          suggestions: { source in
            let completionValues =
              field.completion == .filesystemPath
              ? CompletionResolver.values(
                for: field.completion,
                globals: capturedGlobals,
                configuration: configuration,
                source: source,
                applicationSession: applicationSession
              )
              : available
            let matches: (String) -> Bool = { candidate in
              source.isEmpty
                || candidate.localizedCaseInsensitiveContains(source)
                || interactiveAliases.displayValue(for: candidate)
                  .localizedCaseInsensitiveContains(source)
            }
            var suggestions: [LineEditorSuggestion] = []
            // Actions intentionally precede literal choices. In the normal
            // empty-field state this makes Down + Enter select "Keep current
            // value (X)" without making the user know the stored value.
            if let keepCurrentSuggestion,
              source.isEmpty
                || keepCurrentSuggestion.presentationValue
                  .localizedCaseInsensitiveContains(source)
            {
              suggestions.append(keepCurrentSuggestion)
            }
            if let useFromGeneralSuggestion,
              source.isEmpty
                || useFromGeneralSuggestion.presentationValue
                  .localizedCaseInsensitiveContains(source)
            {
              suggestions.append(useFromGeneralSuggestion)
            }
            var candidates = completionValues.filter(matches)
            candidates += safeHistory.filter(matches)
            if source.isEmpty, let effectiveDefault, !candidates.contains(effectiveDefault) {
              candidates.insert(effectiveDefault, at: 0)
            }
            var seen = Set<String>()
            suggestions += candidates.filter { seen.insert($0).inserted }.map {
              let displayValue = interactiveAliases.displayValue(for: $0)
              let provenance: String? =
                if $0 == effectiveDefault {
                  resolvedDefault == nil ? "only available · default" : "default"
                } else if safeHistory.contains($0) {
                  "history"
                } else {
                  nil
                }
              return .init(
                acceptedValue: $0,
                displayLabel: displayValue,
                summary: provenance
              )
            }
            return
              suggestions
              .prefix(configuration.console.maximumSuggestions).map { $0 }
          }
        )
        switch result {
        case .cancelled, .interrupted, .endOfInput:
          return nil
        case .suspended:
          preconditionFailure("readLine resolves suspension internally")
        case .submitted(let source):
          if let selection = LineEditorSuggestionAction(rawValue: source) {
            explicit.insert(field.id)
            switch selection {
            case .keepCurrent:
              fieldActions[field.id] = .keepCurrent
              if let value = currentValue?.value, !currentValue!.isSecret {
                collected.append(value)
              }
            case .useFromGeneral:
              fieldActions[field.id] = .useFromGeneral
              if let value = currentValue?.generalValue,
                !currentValue!.generalValueIsSecret
              {
                collected.append(value)
              }
            }
          } else if source.isEmpty {
            if collected.isEmpty {
              if let currentValue, currentValue.isPresent {
                if let value = currentValue.value, !currentValue.isSecret {
                  collected.append(value)
                } else {
                  fieldActions[field.id] = .keepCurrent
                  explicit.insert(field.id)
                }
              } else if let effectiveDefault {
                collected.append(effectiveDefault)
              }
            }
            finishedRepeatedField = true
          } else {
            collected.append(interactiveAliases.canonicalValue(for: source) ?? source)
            explicit.insert(field.id)
          }
        }
        if field.cardinality != .repeated || finishedRepeatedField {
          break
        }
      } while true
      if !collected.isEmpty { values[field.id] = collected }
    }
    return InteractiveCommandSubmission(
      commandPath: definition.command,
      values: values,
      explicitFieldIDs: explicit,
      fieldActions: fieldActions,
      globals: capturedGlobals,
      stopsQueueOnError: barrier
    )
  }

  static func fieldPromptLabel(
    index: Int,
    count: Int,
    field: CommandField,
    currentValue: String? = nil
  ) -> String {
    let cardinality = field.cardinality == .repeated ? "repeatable" : field.cardinality.rawValue
    let current = currentValue.map { " · current: \(TerminalText.escapedUntrusted($0))" } ?? ""
    return "\(index + 1)/\(count) \(field.label) [\(cardinality)]\(current)"
  }

  private static func treasuryAuthority(for configuration: RuntimeConfiguration) throws
    -> TreasuryAuthorityState
  {
    let treasuryAuthorityStore = try TreasuryAuthorityStore(
      maximumBytes: configuration.runtime.maximumWorldBytes
    )
    do {
      return try treasuryAuthorityStore.load()
    } catch {
      guard (error as? MikroKhorosError)?.issue.code == "treasury.authority_not_found" else {
        throw error
      }
      let agents = try AgentStore(maximumBytes: configuration.runtime.maximumAgentStoreBytes)
      let worlds = try WorldCatalogStore(maximumBytes: configuration.runtime.maximumWorldBytes)
      return try treasuryAuthorityStore.bootstrap(
        confirmNoExistingEconomy: agents.allAgents().isEmpty && worlds.document.worlds.isEmpty
      )
    }
  }

  private static func managementInterface(
    for kind: CommandKind,
    values: [String: [String]],
    globals: CommandGlobalOptions,
    configuration: RuntimeConfiguration,
    applicationSession: PersistentProductApplicationSession
  ) throws -> ResolvedManagementContext? {
    let inventoryKinds: Set<CommandKind> = [
      .inventoryConfigure, .inventoryActionRun, .inventoryViewShow,
    ]
    let worldKinds: Set<CommandKind> = [.worldObjectActionRun, .worldObjectViewShow]
    guard inventoryKinds.contains(kind) || worldKinds.contains(kind) else { return nil }
    if inventoryKinds.contains(kind) {
      guard let id = values["inventory-id"]?.first else { return nil }
      return try applicationSession.withAuthoritativeRead { context in
        let inventory = try context.inventoryStore()
        let record = try inventory.resolve(id)
        return ResolvedManagementContext(
          interface: try inventory.package(contentHash: record.packageHash).manifest.management,
          humanHost: nil,
          objectID: record.id,
          worldID: nil
        )
      }
    }
    guard let id = values["world-object-id"]?.first else { return nil }
    return try applicationSession.withAuthoritativeRead { context in
      let record = try context.catalog().selected(globals.worldID)
      let runtime = try context.worldRuntime(worldID: record.id)
      _ = try runtime.exactWorldObject(id)
      // TODO(runtime-management-provider): prefer a native runtime provider API when exposed.
      // Expected shape: runtime.managementProvider(for: id)? or runtime.managementDescriptor(for: id)?
      // Expected contract:
      // - accepts world object IDs without package/type dispatch
      // - exposes actions and views via scope-aware typed declarations
      // Current fallback keeps behavior for package-provided management interfaces.
      let interface = try runtime.worldManagementInterface(for: id)
      guard case .object(let root) = interface,
        let objectValue = root["object"],
        case .object(let contract) = objectValue
      else {
        return nil
      }
      let data = try JSONEncoder().encode(contract)
      let object = try runtime.exactWorldObject(id)
      return ResolvedManagementContext(
        interface: try JSONDecoder().decode(ObjectManagementInterface.self, from: data),
        humanHost: try runtime.humanUsingHostService(for: object),
        objectID: object.hash,
        worldID: record.id
      )
    }
  }

  private static func managementInputText(_ value: JSONValue) -> String {
    switch value {
    case .string(let text): return text
    case .number(let number):
      return number.rounded() == number ? String(Int(number)) : String(number)
    case .bool(let value): return value ? "true" : "false"
    case .null: return ""
    case .array, .object: return value.description
    }
  }

  private static func inventoryConfigurationFields(
    inventoryID: String,
    configuration: RuntimeConfiguration,
    applicationSession: PersistentProductApplicationSession
  ) throws -> [ManagementField] {
    try applicationSession.withAuthoritativeRead { context in
      let inventory = try context.inventoryStore()
      let record = try inventory.resolve(inventoryID)
      return try inventory.package(contentHash: record.packageHash).manifest.management.fields
    }
  }

  /// Resolves Inventory configuration state for the guided form. Secret
  /// values are represented only by presence/origin; the credential store
  /// handle and its contents never become a prompt value, suggestion, or
  /// command argument.
  static func inventoryConfigurationCurrentValue(
    inventoryID: String,
    field: ManagementField,
    configuration: RuntimeConfiguration,
    applicationSession: PersistentProductApplicationSession? = nil
  ) throws -> CommandFieldCurrentValue? {
    if let applicationSession {
      return try applicationSession.withAuthoritativeRead { context in
        try inventoryConfigurationCurrentValue(
          inventoryID: inventoryID,
          field: field,
          configuration: configuration,
          inventory: try context.inventoryStore()
        )
      }
    }
    let inventory = try InventoryStore(
      limits: configuration.runtime,
      runtimeRegistry: .installedCLI()
    )
    return try inventoryConfigurationCurrentValue(
      inventoryID: inventoryID,
      field: field,
      configuration: configuration,
      inventory: inventory
    )
  }

  private static func inventoryConfigurationCurrentValue(
    inventoryID: String,
    field: ManagementField,
    configuration: RuntimeConfiguration,
    inventory: InventoryStore
  ) throws -> CommandFieldCurrentValue? {
    let record = try inventory.resolve(inventoryID)
    let effectiveCredentials = inventory.effectiveCredentialHandles(of: record)
    let localSecretPresent =
      record.credentialHandles[field.id].map {
        inventory.credentialStore.contains(handle: $0)
      } ?? false
    let effectiveSecretPresent =
      effectiveCredentials[field.id].map {
        inventory.credentialStore.contains(handle: $0)
      } ?? false
    let effective = inventory.effectiveConfiguration(of: record)
    let isInherited = record.isFork && record.configurationOverrides[field.id] == nil

    var generalValue: String?
    var generalSecret = false
    if let provenance = record.forkProvenance,
      let parent = try? inventory.resolve(provenance.parentInventoryObjectID)
    {
      let parentConfiguration = inventory.effectiveConfiguration(of: parent)
      if let value = parentConfiguration[field.id], field.kind != .secret {
        generalValue = managementInputText(value)
      }
      generalSecret =
        field.kind == .secret
        && (inventory.effectiveCredentialHandles(of: parent)[field.id].map {
          inventory.credentialStore.contains(handle: $0)
        } ?? false)
    }

    if field.kind == .secret {
      let source: CommandFieldValueSource
      let isPresent: Bool
      if localSecretPresent {
        source = .redacted
        isPresent = true
      } else if effectiveSecretPresent {
        // The effective handle came through the fork's explicit inherited
        // mode. It is still a secret, but the source is useful to the CLI for
        // distinguishing “already using General” from a local override.
        source = .inheritedFromGeneral
        isPresent = true
      } else {
        // `.cleared` and legacy-isolated absence intentionally have no
        // current value. A General secret, when present, remains available as
        // the separate Use from General action below.
        source = .absent
        isPresent = false
      }
      guard isPresent || generalSecret else { return nil }
      return CommandFieldCurrentValue(
        source: source,
        isSecret: isPresent,
        generalValue: generalValue,
        generalValueIsSecret: generalSecret,
        // Preserve the effective origin for the interactive prompt. The
        // initializer intentionally redacts any accidental value argument.
        // An absent source is retained when only Use from General is valid.
      )
    }
    guard let value = effective[field.id] else { return nil }
    return CommandFieldCurrentValue(
      value: managementInputText(value),
      source: isInherited ? .inheritedFromGeneral : .stored,
      generalValue: isInherited ? nil : generalValue,
      generalValueIsSecret: isInherited ? false : generalSecret
    )
  }

  private static func managementCurrentValue(
    _ value: JSONValue?,
    field: ManagementField
  ) -> CommandFieldCurrentValue? {
    guard let value else { return nil }
    return CommandFieldCurrentValue(
      value: managementInputText(value),
      source: field.kind == .secret ? .redacted : .stored,
      isSecret: field.kind == .secret
    )
  }

  private static func promptManagementField(
    _ field: ManagementField,
    actionID: String,
    currentValue: CommandFieldCurrentValue?,
    host: ObjectHumanHostService?,
    worldID: String?,
    objectID: String,
    enteredValues: [String: JSONValue],
    editor: LineEditor,
    terminal: any TerminalBackend,
    commandIO: ConsoleCommandIO,
    history: ConsoleHistoryStore,
    configuration: RuntimeConfiguration
  ) throws -> ManagementFieldPromptResult? {
    // Secrets have a separate Inventory secret command for setting/clearing,
    // but the Config form still needs to let a user preserve a local secret or
    // resume General inheritance. Render those as semantic choices only: no
    // secret text, handle, or history value is ever accepted here.
    if field.kind == .secret {
      let current = currentValue
      guard current?.isPresent == true || current?.hasGeneralValue == true else {
        return ManagementFieldPromptResult(
          values: [],
          action: nil,
          resolvedValues: [:]
        )
      }
      var safeSuggestions: [LineEditorSuggestion] = []
      if current?.isPresent == true {
        safeSuggestions.append(.keepCurrent(nil, secret: true))
      }
      if current?.hasGeneralValue == true {
        safeSuggestions.append(.useFromGeneral(nil, secret: true))
      }
      let currentLabel =
        current?.promptValue.map {
          " · current: \(TerminalText.escapedUntrusted($0))"
        } ?? ""
      let result = try readLine(
        editor: editor,
        terminal: terminal,
        commandIO: commandIO,
        prompt: editor.prompt("\(field.label) [secret]\(currentLabel)"),
        help: "Choose Keep current value or Use from General. Secret contents are never shown.",
        maximumCharacters: configuration.console.maximumInputCharacters,
        history: [],
        suggestions: { source in
          safeSuggestions.filter {
            source.isEmpty
              || $0.displayValue.localizedCaseInsensitiveContains(source)
          }
        }
      )
      let action: InteractiveFieldAction?
      switch result {
      case .cancelled, .interrupted, .endOfInput:
        return nil
      case .suspended:
        preconditionFailure("readLine resolves suspension internally")
      case .submitted(let submitted):
        if let selection = LineEditorSuggestionAction(rawValue: submitted) {
          action = selection == .keepCurrent ? .keepCurrent : .useFromGeneral
        } else if submitted.isEmpty {
          if current?.isPresent == true {
            action = .keepCurrent
          } else if current?.hasGeneralValue == true {
            action = .useFromGeneral
          } else {
            action = nil
          }
        } else {
          throw MikroKhorosError.command(
            "secret fields accept only Keep current value or Use from General"
          )
        }
      }
      return ManagementFieldPromptResult(
        values: [],
        action: action,
        resolvedValues: [:]
      )
    }

    let current = currentValue
    let defaultValue = field.defaultValue.map(managementInputText)
    let maximumCharacters = min(
      configuration.console.maximumInputCharacters,
      field.maximumCharacters ?? configuration.console.maximumInputCharacters
    )
    let completionLimit = min(
      configuration.console.maximumSuggestions,
      field.completion?.maximumSuggestions ?? configuration.console.maximumSuggestions
    )
    let caseSensitive = field.completion?.caseSensitive ?? false

    func matches(_ candidate: String, _ source: String) -> Bool {
      guard !source.isEmpty else { return true }
      if caseSensitive { return candidate.contains(source) }
      return candidate.localizedCaseInsensitiveContains(source)
    }

    func dynamicOptions(_ source: String) -> [ObjectManagementOption] {
      guard field.optionSource == .dynamic,
        field.completion.map({ source.count >= $0.minimumCharacters }) ?? true,
        let host,
        let worldID,
        let request = try? ObjectManagementOptionRequest(
          worldID: worldID,
          objectID: objectID,
          actionID: actionID,
          fieldID: field.id,
          query: source,
          enteredValues: enteredValues
        )
      else { return [] }
      return (try? host.resolveManagementOptions(request)) ?? []
    }

    func suggestions(for source: String) -> [LineEditorSuggestion] {
      var result: [LineEditorSuggestion] = []
      if let current, current.isPresent,
        matches("Keep current value", source)
          || current.promptValue.map({ matches($0, source) }) == true
      {
        result.append(
          .keepCurrent(current.promptValue, secret: current.isSecret)
        )
      }
      if let current, current.hasGeneralValue,
        matches("Use from General", source)
          || current.generalValue.map({ matches($0, source) }) == true
      {
        result.append(
          .useFromGeneral(
            current.generalValue,
            secret: current.generalValueIsSecret
          )
        )
      }

      var options = field.choices.compactMap {
        try? ObjectManagementOption(
          value: $0,
          label: $0,
          summary: "choice",
          resolvedValues: [:]
        )
      }
      if field.kind == .boolean && options.isEmpty {
        options = ["false", "true"].compactMap {
          try? ObjectManagementOption(value: $0, label: $0, summary: "boolean")
        }
      }
      options += dynamicOptions(source)
      if options.isEmpty, field.control == .select || field.control == .autocomplete {
        // Dynamic fields without a host resolver remain free-form. Static
        // fields with no options do not gain guessed values here.
        options = []
      }
      var seen = Set<String>()
      for option in options
      where matches(option.value, source)
        || option.label.map({ matches($0, source) }) == true
        || option.summary.map({ matches($0, source) }) == true
      {
        guard seen.insert(option.value).inserted else { continue }
        result.append(
          LineEditorSuggestion(
            acceptedValue: option.value,
            displayLabel: option.label,
            summary: option.summary
          )
        )
      }
      if current?.isPresent != true, let defaultValue,
        matches(defaultValue, source), seen.insert(defaultValue).inserted
      {
        result.append(
          LineEditorSuggestion(
            acceptedValue: defaultValue,
            displayLabel: defaultValue,
            summary: "default"
          )
        )
      }
      return Array(result.prefix(completionLimit))
    }

    var collected: [String] = []
    var selectedAction: InteractiveFieldAction?
    var selectedResolvedValues: [String: JSONValue] = [:]
    var finished = false
    repeat {
      let currentLabel =
        current?.promptValue.map {
          " · current: \(TerminalText.escapedUntrusted($0))"
        } ?? ""
      let repeatedLabel =
        field.valueShape == .repeated && !collected.isEmpty
        ? " · add another (blank to finish)"
        : ""
      let prompt = editor.prompt(
        "\(field.label) [\(field.control.rawValue) · \(field.kind.rawValue)]\(currentLabel)\(repeatedLabel)"
      )
      let result = try readLine(
        editor: editor,
        terminal: terminal,
        commandIO: commandIO,
        prompt: prompt,
        help: field.summary.isEmpty ? nil : field.summary,
        maximumCharacters: max(1, maximumCharacters),
        history: history.values(
          commandPath: "\(actionID) \(objectID)",
          fieldID: field.id
        ),
        suggestions: suggestions
      )
      switch result {
      case .cancelled, .interrupted, .endOfInput:
        return nil
      case .suspended:
        preconditionFailure("readLine resolves suspension internally")
      case .submitted(let submitted):
        if let action = LineEditorSuggestionAction(rawValue: submitted) {
          selectedAction = action == .keepCurrent ? .keepCurrent : .useFromGeneral
          finished = true
        } else if submitted.isEmpty {
          if collected.isEmpty {
            if current?.isPresent == true {
              selectedAction = .keepCurrent
            } else if let defaultValue {
              collected.append(defaultValue)
            }
          }
          finished = true
        } else {
          collected.append(submitted)
          if let option = dynamicOptions(submitted).first(where: { $0.value == submitted }) {
            selectedResolvedValues = option.resolvedValues
          }
          if field.valueShape != .repeated { finished = true }
        }
      }
    } while !finished

    return ManagementFieldPromptResult(
      values: collected,
      action: selectedAction,
      resolvedValues: selectedResolvedValues
    )
  }

  private static func readLine(
    editor: LineEditor,
    terminal: any TerminalBackend,
    commandIO: ConsoleCommandIO,
    prompt: String,
    help: String? = nil,
    maximumCharacters: Int,
    history: [String],
    showSuggestionsWhenEmpty: Bool = true,
    suggestions: @escaping (String) -> [LineEditorSuggestion],
    returnWhen: @escaping () -> Bool = { false }
  ) throws -> LineEditorResult {
    var state = LineEditorState()
    while true {
      let result = try editor.readLine(
        prompt: prompt,
        initialState: state,
        help: help,
        maximumCharacters: maximumCharacters,
        history: history,
        suggestions: suggestions,
        showSuggestionsWhenEmpty: showSuggestionsWhenEmpty,
        onTick: commandIO.hasActivity
      )
      guard case .suspended(let saved) = result else { return result }
      state = saved
      try service(commandIO: commandIO, editor: editor, terminal: terminal)
      if state.text.isEmpty, returnWhen() { return .submitted("") }
    }
  }

  private static func service(
    commandIO: ConsoleCommandIO,
    editor: LineEditor,
    terminal: any TerminalBackend
  ) throws {
    let output = commandIO.drainOutput()
    if !output.isEmpty { terminal.write(output) }
    guard let request = commandIO.foregroundRequest() else { return }
    let result = try editor.readLine(
      prompt: request.prompt,
      hidden: request.hidden,
      maximumCharacters: commandIO.maximumInputCharacters()
    )
    switch result {
    case .submitted(let value): commandIO.answer(requestID: request.id, value: value)
    case .cancelled, .interrupted, .endOfInput:
      commandIO.answer(requestID: request.id, value: nil)
    case .suspended: preconditionFailure("foreground prompts cannot suspend")
    }
  }

  private static func handle(
    control: ConsoleControl,
    globals: inout CommandGlobalOptions,
    queue: ConsoleCommandQueue,
    commandIO: ConsoleCommandIO,
    editor: LineEditor,
    terminal: any TerminalBackend,
    configuration: RuntimeConfiguration
  ) throws -> Bool {
    switch control {
    case .queue:
      terminal.write(render(snapshot: queue.snapshot()))
    case .pause:
      queue.pause()
      terminal.write("queue: paused\n")
    case .resume:
      queue.resume()
      terminal.write("queue: running\n")
    case .cancel(let id):
      terminal.write("cancel: \(id) (\(queue.cancel(id: id)))\n")
    case .clear:
      terminal.write("cleared: \(queue.clear().map(String.init).joined(separator: ","))\n")
    case .context:
      let config = try contextValue(
        .configuration,
        current: globals.configurationPath,
        editor: editor,
        terminal: terminal,
        commandIO: commandIO,
        maximumCharacters: configuration.console.maximumInputCharacters
      )
      let world = try contextValue(
        .world,
        current: globals.worldID,
        editor: editor,
        terminal: terminal,
        commandIO: commandIO,
        maximumCharacters: configuration.console.maximumInputCharacters
      )
      let output = try contextValue(
        .output,
        current: globals.outputMode?.rawValue,
        editor: editor,
        terminal: terminal,
        commandIO: commandIO,
        maximumCharacters: configuration.console.maximumInputCharacters
      )
      let color = try contextValue(
        .color,
        current: globals.colorMode?.rawValue,
        editor: editor,
        terminal: terminal,
        commandIO: commandIO,
        maximumCharacters: configuration.console.maximumInputCharacters
      )
      let outputMode = try output.map {
        guard let mode = OutputMode(rawValue: $0) else {
          throw MikroKhorosError.command("output format must be auto, human, yaml, or json")
        }
        return mode
      }
      let colorMode = try color.map {
        guard let mode = ColorMode(rawValue: $0) else {
          throw MikroKhorosError.command("color behavior must be auto, always, or never")
        }
        return mode
      }
      globals = CommandGlobalOptions(
        configurationPath: config,
        worldID: world,
        outputMode: outputMode,
        colorMode: colorMode
      )
      terminal.write(render(globals: globals))
    case .help:
      terminal.write(ConsoleHelp.render() + "\n")
    case .quit:
      queue.requestGracefulStop()
      terminal.write("console: draining queue\n")
      return true
    case .forceQuit:
      queue.forceStop()
      terminal.write("console: cancelling queued work\n")
      return true
    }
    return false
  }

  private static func contextValue(
    _ field: InteractiveGlobalField,
    current: String?,
    editor: LineEditor,
    terminal: any TerminalBackend,
    commandIO: ConsoleCommandIO,
    maximumCharacters: Int
  ) throws -> String? {
    let aliases = field.interactiveAliases
    let currentCanonical = current ?? "default"
    let currentDisplay = aliases.displayValue(for: currentCanonical)
    let result = try readLine(
      editor: editor,
      terminal: terminal,
      commandIO: commandIO,
      prompt: editor.prompt("\(aliases.name) [\(currentDisplay)]"),
      help: aliases.help,
      maximumCharacters: maximumCharacters,
      history: [],
      suggestions: { source in
        var suggestions: [LineEditorSuggestion] = []
        let keepCurrent = LineEditorSuggestion.keepCurrent(
          current == nil ? nil : currentDisplay,
          secret: false
        )
        if source.isEmpty
          || keepCurrent.displayValue.localizedCaseInsensitiveContains(source)
        {
          suggestions.append(keepCurrent)
        }
        suggestions += field.canonicalChoices.compactMap { canonical in
          let display = aliases.displayValue(for: canonical)
          guard
            source.isEmpty
              || canonical.localizedCaseInsensitiveContains(source)
              || display.localizedCaseInsensitiveContains(source)
          else { return nil }
          return LineEditorSuggestion(
            acceptedValue: canonical,
            displayLabel: display,
            summary: display == canonical ? nil : canonical
          )
        }
        return suggestions
      }
    )
    guard case .submitted(let value) = result else { return current }
    if value == LineEditorSuggestionAction.keepCurrent.rawValue { return current }
    if value.isEmpty { return current }
    let canonical = aliases.canonicalValue(for: value) ?? value
    return canonical == "default" ? nil : canonical
  }

  private static func loadConfiguration(
    for globals: CommandGlobalOptions,
    applicationSession: PersistentProductApplicationSession? = nil
  ) throws -> RuntimeConfiguration {
    if let applicationSession {
      return try applicationSession.configuration()
    }
    let url =
      globals.configurationPath.map(URL.init(fileURLWithPath:))
      ?? ConfigurationStore.defaultURL
    return try ProductDataResetService.withRecoveredPendingReset(
      root: MikroKhorosPaths.root
    ) { _ in
      try ConfigurationStore.load(from: url)
    }
  }

  private static func makeApplicationSession(
    for globals: CommandGlobalOptions
  ) throws -> PersistentProductApplicationSession {
    try PersistentProductApplicationSession(
      layout: ProductLayout(
        canonicalRoot: MikroKhorosPaths.root,
        configurationURL: globals.configurationPath.map { URL(fileURLWithPath: $0) }
      )
    )
  }

  /// Resolves values that are already persisted when the built-in guided
  /// forms open. The resolver is deliberately host-side and injectable so
  /// object SDK providers can add their own world/inventory values without
  /// changing the line editor. Failure to resolve a selector must not prevent
  /// the user from entering a new value and receiving normal validation.
  private static let defaultCurrentValueResolver: CommandCurrentValueResolver = {
    definition,
    field,
    enteredValues,
    context
    in
    try resolveDefaultCurrentValue(
      definition: definition,
      field: field,
      enteredValues: enteredValues,
      context: context
    )
  }

  private static func currentValueResolver(
    for applicationSession: PersistentProductApplicationSession
  ) -> CommandCurrentValueResolver {
    { definition, field, enteredValues, context in
      try resolveDefaultCurrentValue(
        definition: definition,
        field: field,
        enteredValues: enteredValues,
        context: context,
        applicationSession: applicationSession
      )
    }
  }

  /// Internal for focused CLI tests and for the command runner's integration
  /// layer. Selector misses return nil so a new value can still be entered.
  static func resolveDefaultCurrentValue(
    definition: CommandDefinition,
    field: CommandField,
    enteredValues: [String: [String]],
    context: CommandResolutionContext,
    applicationSession: PersistentProductApplicationSession? = nil
  ) throws -> CommandFieldCurrentValue? {
    guard definition.kind == .agentConfigure || definition.kind == .agentProfileSet,
      let query = enteredValues["agent-id"]?.first,
      !query.isEmpty,
      let record = try? resolveAgentRecord(
        query: query,
        configuration: context.configuration,
        applicationSession: applicationSession
      )
    else {
      return nil
    }

    if definition.kind == .agentConfigure, field.id == "max-actions" {
      return CommandFieldCurrentValue(
        value: String(record.maximumActionsPerResponse),
        source: .stored
      )
    }

    guard definition.kind == .agentProfileSet, let profile = record.profile else {
      return nil
    }
    let value: String?
    switch field.id {
    case "adapter": value = profile.adapterID
    case "model": value = profile.model
    case "name": value = profile.name
    case "working-directory": value = profile.workingDirectory
    case "endpoint": value = profile.endpoint
    case "credential-env": value = profile.credentialEnvironmentVariable
    case "temperature": value = profile.temperature.map { String($0) }
    case "max-output-tokens": value = profile.maximumOutputTokens.map { String($0) }
    case "reasoning": value = profile.reasoningEffort
    case "service-tier": value = profile.serviceTier
    default: return nil
    }
    guard let value else { return nil }
    return CommandFieldCurrentValue(value: value, source: .stored)
  }

  private static func resolveAgentRecord(
    query: String,
    configuration: RuntimeConfiguration,
    applicationSession: PersistentProductApplicationSession?
  ) throws -> UserAgentRecord {
    if let applicationSession {
      return try applicationSession.withAuthoritativeRead { context in
        try context.agentStore().resolve(query)
      }
    }
    let agents = try AgentStore(
      // Use the active runtime limit rather than silently switching to the
      // package default when a user supplied --config file is in use.
      maximumBytes: configuration.runtime.maximumAgentStoreBytes
    )
    return try agents.resolve(query)
  }

  private static func selectedWorldID(
    globals: CommandGlobalOptions,
    configuration: RuntimeConfiguration,
    applicationSession: PersistentProductApplicationSession? = nil
  ) throws -> String? {
    if let applicationSession {
      return try applicationSession.withAuthoritativeRead { context in
        let catalog = try context.catalog()
        guard !catalog.document.worlds.isEmpty else { return nil }
        return try catalog.selected(globals.worldID).id
      }
    }
    return try ProductDataResetService.withRecoveredPendingReset(
      root: MikroKhorosPaths.root
    ) { _ -> String? in
      let catalog = try WorldCatalogStore(maximumBytes: configuration.runtime.maximumWorldBytes)
      guard !catalog.document.worlds.isEmpty else { return nil }
      return try catalog.selected(globals.worldID).id
    }
  }

  private static func render(snapshot: ConsoleQueueSnapshot) -> String {
    let pending = snapshot.pendingIDs.map { "#\($0)" }.joined(separator: ", ")
    return "Queue  \(snapshot.paused ? "paused" : "active")\n"
      + "  running  \(snapshot.runningID.map { "#\($0)" } ?? "none")\n"
      + "  pending  \(pending.isEmpty ? "none" : pending)\n"
      + "  barrier  \(snapshot.barrierID.map { "#\($0)" } ?? "none")\n"
  }

  private static func render(globals: CommandGlobalOptions) -> String {
    "context:\n"
      + "  config: \(yaml(globals.configurationPath ?? ConfigurationStore.defaultURL.path))\n"
      + "  product_root: \(yaml(MikroKhorosPaths.root.path))\n"
      + "  world: \(globals.worldID.map(yaml) ?? "null")\n"
  }

  private static func yaml(_ value: String) -> String {
    "\""
      + value.replacingOccurrences(of: "\\", with: "\\\\")
      .replacingOccurrences(of: "\"", with: "\\\"")
      .replacingOccurrences(of: "\n", with: "\\n")
      + "\""
  }

  private static func writeConsoleIssue(
    error: Error,
    terminal: any TerminalBackend
  ) {
    if let error = error as? MikroKhorosError {
      writeConsoleIssue(
        code: error.issue.code,
        message: error.issue.message,
        terminal: terminal
      )
    } else {
      writeConsoleIssue(
        code: "console.failed", message: "console operation failed", terminal: terminal)
    }
  }

  private static func writeConsoleIssue(
    code: String,
    message: String,
    terminal: any TerminalBackend
  ) {
    let boundedCode = String(code.prefix(128))
    let boundedMessage = String(message.prefix(1_024))
    terminal.write(
      "error:\n  code: \(yaml(boundedCode))\n  message: \(yaml(boundedMessage))\n  details: {}\n"
    )
  }
}

enum CompletionResolver {
  static func values(
    for completion: CommandCompletion,
    globals: CommandGlobalOptions,
    configuration: RuntimeConfiguration,
    source: String = "",
    applicationSession: PersistentProductApplicationSession? = nil
  ) -> [String] {
    switch completion {
    case .none: return []
    case .choices(let values): return values
    case .configurationKey: return ConfigurationKey.all.map(\.path).sorted()
    case .adapterID: return AIAdapterRegistry.loadDefault().definitions.map(\.id).sorted()
    case .filesystemPath:
      return filesystemValues(
        source: source,
        limit: configuration.console.maximumSuggestions
      )
    case .agentID:
      let agents: [UserAgentRecord]
      if let applicationSession {
        agents = (try? applicationSession.agentStore().allAgents()) ?? []
      } else {
        agents =
          (try? AgentStore(
            maximumBytes: configuration.runtime.maximumAgentStoreBytes
          ).allAgents()) ?? []
      }
      return humanValues(agents, id: \.id, name: { $0.name })
    case .inventoryID:
      let objects =
        inventory(
          configuration,
          applicationSession: applicationSession
        )?.allInventoryObjects() ?? []
      return humanValues(objects, id: \.id, name: { $0.name })
    case .inventoryFolderID:
      guard
        let inventory = inventory(
          configuration,
          applicationSession: applicationSession
        )
      else { return [] }
      return inventory.allInventoryFolders().flatMap { folder in
        [folder.id, inventory.folderPath(for: folder.id)]
      }.sorted()
    case .packageID:
      return inventory(
        configuration,
        applicationSession: applicationSession
      )?.installedPackages.map { $0.manifest.id }.sorted() ?? []
    case .worldObjectID:
      guard
        let harness = try? runtime(
          globals: globals,
          configuration: configuration,
          applicationSession: applicationSession
        )?.harness
      else {
        return []
      }
      return humanValues(
        harness.objects.filter { $0 !== harness.world },
        id: \.hash,
        name: { $0.name }
      )
    case .merchantID:
      guard
        let runtime = try? runtime(
          globals: globals,
          configuration: configuration,
          applicationSession: applicationSession
        )
      else {
        return []
      }
      let merchants = runtime.harness.objects.filter { $0 is MerchantObject }
      return humanValues(merchants, id: \.hash, name: { $0.name })
    case .reportID:
      guard
        let runtime = try? runtime(
          globals: globals,
          configuration: configuration,
          applicationSession: applicationSession
        )
      else {
        return []
      }
      let notifications = WorldNotificationProjection.orderedSnapshots(from: runtime)
      return notifications.map {
        HumanSelectorResolver.uniquePrefix(for: $0, among: notifications, id: \.id)
      }.sorted()
    case .restockRuleID:
      let rules =
        (try? runtime(
          globals: globals,
          configuration: configuration,
          applicationSession: applicationSession
        )).map {
          Array($0.restockRules.values)
        } ?? []
      return rules.map {
        HumanSelectorResolver.uniquePrefix(for: $0, among: rules, id: \.id)
      }.sorted()
    case .inventoryScope:
      guard
        let catalog = try? catalog(
          configuration: configuration,
          applicationSession: applicationSession
        )
      else { return ["general"] }
      let destinations = catalog.allWorlds().flatMap { [$0.name, $0.id] }
      return Array(Set(["general"] + destinations)).sorted {
        if $0.caseInsensitiveCompare("general") == .orderedSame {
          return $1.caseInsensitiveCompare("general") != .orderedSame
        }
        if $1.caseInsensitiveCompare("general") == .orderedSame { return false }
        return $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
      }
    case .worldID:
      guard
        let catalog = try? catalog(
          configuration: configuration,
          applicationSession: applicationSession
        )
      else { return [] }
      return humanValues(catalog.allWorlds(), id: \.id, name: { $0.name })

    case .worldTemplateID:
      let layout =
        applicationSession?.layout
        ?? ProductLayout(
          canonicalRoot: MikroKhorosPaths.root,
          configurationURL: globals.configurationPath.map { URL(fileURLWithPath: $0) }
        )

      if let choices = try? PersistentWorldTemplateProductService(layout: layout).choices(
        includeEmpty: true
      ) {
        return choices.map(templateSelectionToken)
      }
      // Keep completion useful while a first-run product is being recovered;
      // the runner still performs authoritative resolution before mutation.
      return ["empty", "default-khoros"]
    }
  }

  /// A user template's id alone is not a durable identity when a later
  /// version is published. Completion therefore carries the exact current
  /// version and content hash in its accepted value. Built-ins retain their
  /// short human spelling and Empty is an explicit creation choice.
  private static func templateSelectionToken(_ choice: WorldTemplateChoice) -> String {
    switch choice.selection {
    case .empty:
      return "empty"
    case .builtIn(let id):
      return id.rawValue
    case .user(let id, let version, let contentHash):
      guard let version, let contentHash else { return id.rawValue }
      return "\(id.rawValue)@\(version)#\(contentHash)"
    }
  }

  private static func humanValues<Value>(
    _ values: [Value],
    id: (Value) -> String,
    name: (Value) -> String
  ) -> [String] {
    values.map { value in
      let candidate = name(value)
      let uniqueName =
        values.filter {
          name($0).caseInsensitiveCompare(candidate) == .orderedSame
        }.count == 1
      return uniqueName
        ? candidate
        : HumanSelectorResolver.uniquePrefix(for: value, among: values, id: id)
    }.sorted()
  }

  private static func inventory(
    _ configuration: RuntimeConfiguration,
    applicationSession: PersistentProductApplicationSession? = nil
  ) -> InventoryStore? {
    if let applicationSession {
      return try? applicationSession.inventoryStore()
    }
    return try? InventoryStore(limits: configuration.runtime, runtimeRegistry: .installedCLI())
  }

  private static func catalog(
    configuration: RuntimeConfiguration,
    applicationSession: PersistentProductApplicationSession? = nil
  ) throws -> WorldCatalogStore {
    if let applicationSession {
      return try applicationSession.catalog()
    }
    return try WorldCatalogStore(maximumBytes: configuration.runtime.maximumWorldBytes)
  }

  private static func treasuryAuthority(for configuration: RuntimeConfiguration) throws
    -> TreasuryAuthorityState
  {
    let treasuryAuthorityStore = try TreasuryAuthorityStore(
      maximumBytes: configuration.runtime.maximumWorldBytes
    )
    do {
      return try treasuryAuthorityStore.load()
    } catch {
      guard (error as? MikroKhorosError)?.issue.code == "treasury.authority_not_found" else {
        throw error
      }
      let agents = try AgentStore(maximumBytes: configuration.runtime.maximumAgentStoreBytes)
      let worlds = try WorldCatalogStore(maximumBytes: configuration.runtime.maximumWorldBytes)
      return try treasuryAuthorityStore.bootstrap(
        confirmNoExistingEconomy: agents.allAgents().isEmpty && worlds.document.worlds.isEmpty
      )
    }
  }

  private static func runtime(
    globals: CommandGlobalOptions,
    configuration: RuntimeConfiguration,
    applicationSession: PersistentProductApplicationSession? = nil
  ) throws -> WorldRuntime? {
    if let applicationSession {
      return try applicationSession.withAuthoritativeRead { context in
        let catalog = try context.catalog()
        let record = try catalog.selected(globals.worldID)
        return try context.worldRuntime(worldID: record.id)
      }
    }
    guard
      let inventory = inventory(configuration),
      let catalog = try? WorldCatalogStore(maximumBytes: configuration.runtime.maximumWorldBytes),
      let record = try? catalog.selected(globals.worldID),
      let url = try? WorldStore.url(for: record.id),
      let document = try? WorldStore.loadMigratingIfNeeded(
        from: url,
        maximumBytes: configuration.runtime.maximumWorldBytes
      )
    else {
      return nil
    }
    let treasuryAuthority = try Self.treasuryAuthority(for: configuration)
    return try? WorldRuntime(
      document: document,
      configuration: configuration,
      inventory: inventory,
      treasuryAuthority: treasuryAuthority
    )
  }

  private static func filesystemValues(source: String, limit: Int) -> [String] {
    // The process directory is not application state and is not inspected until
    // the human has explicitly begun entering a filesystem value.
    guard !source.isEmpty else { return [] }
    let expanded = NSString(string: source).expandingTildeInPath
    let current = URL(
      fileURLWithPath: FileManager.default.currentDirectoryPath,
      isDirectory: true
    )
    let enteredURL = URL(fileURLWithPath: expanded, relativeTo: current).standardizedFileURL
    let directory: URL
    let prefix: String
    if source.hasSuffix("/") || source.hasSuffix("\\") {
      directory = enteredURL
      prefix = ""
    } else {
      directory = enteredURL.deletingLastPathComponent()
      prefix = enteredURL.lastPathComponent
    }
    let base: String
    if source.hasSuffix("/") || source.hasSuffix("\\") {
      base = source
    } else if let slash = source.lastIndex(where: { $0 == "/" || $0 == "\\" }) {
      base = String(source[...slash])
    } else {
      base = ""
    }
    return
      ((try? FileManager.default.contentsOfDirectory(
        at: directory,
        includingPropertiesForKeys: nil,
        options: [.skipsHiddenFiles]
      )) ?? []).filter { candidate in
        prefix.isEmpty || candidate.lastPathComponent.localizedCaseInsensitiveContains(prefix)
      }.prefix(limit).map { candidate in
        base + candidate.lastPathComponent + (candidate.hasDirectoryPath ? "/" : "")
      }.sorted()
  }
}

extension NSLock {
  fileprivate func withConsoleLock<Result>(_ body: () -> Result) -> Result {
    lock()
    defer { unlock() }
    return body()
  }
}

extension NSCondition {
  fileprivate func withConsoleCondition<Result>(_ body: () -> Result) -> Result {
    lock()
    defer { unlock() }
    return body()
  }
}
