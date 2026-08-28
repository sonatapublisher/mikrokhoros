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
import MikroKhorosApplication
import MikroKhorosDomain
import MikroKhorosServices
import MikroKhorosTemplates

#if os(Windows)
  import WinSDK
#elseif canImport(Darwin)
  import Darwin
#else
  import Glibc
#endif

private struct Arguments {
  private(set) var values: [String]

  init(_ values: [String]) { self.values = values }

  var isEmpty: Bool { values.isEmpty }

  mutating func pop() -> String? {
    guard !values.isEmpty else { return nil }
    return values.removeFirst()
  }

  mutating func require(_ label: String) throws -> String {
    guard let value = pop() else { throw MikroKhorosError.command("missing \(label)") }
    return value
  }

  mutating func value(for option: String) throws -> String? {
    guard let index = values.firstIndex(of: option) else { return nil }
    guard index + 1 < values.count else {
      throw MikroKhorosError.command("\(option) requires a value")
    }
    values.remove(at: index)
    return values.remove(at: index)
  }

  mutating func flag(_ option: String) -> Bool {
    guard let index = values.firstIndex(of: option) else { return false }
    values.remove(at: index)
    return true
  }

  mutating func repeatedValues(for option: String) throws -> [String] {
    var result: [String] = []
    while let value = try value(for: option) { result.append(value) }
    return result
  }

  mutating func takeRemaining() -> [String] {
    let result = values
    values.removeAll()
    return result
  }

  func requireEmpty() throws {
    guard values.isEmpty else {
      throw MikroKhorosError.command("unknown argument '\(values[0])'")
    }
  }
}

private enum CLI {
  /// Human-facing output uses the canonical Messenger label.  The native
  /// runtime still keeps decoding and persisted legacy `messager.object`
  /// values intact, so this translation must stay at the presentation
  /// boundary and never be applied to a stored object or manifest.
  static func humanObjectType(_ typeName: String) -> String {
    typeName == "messager.object" ? "messenger.object" : typeName
  }

  /// Translate the canonical human filter back to the native runtime alias.
  /// This keeps `world object list --type messenger.object` useful while the
  /// persisted/runtime type remains the legacy value during compatibility.
  static func runtimeObjectType(_ typeName: String) -> String {
    typeName == "messenger.object" ? "messager.object" : typeName
  }

  /// Apply the same narrow legacy-label translation to administrative and
  /// management JSON projections.  Only an exact object `type` value is
  /// changed; arbitrary strings and persisted/runtime payloads are untouched.
  static func humanObjectProjection(_ value: JSONValue) -> JSONValue {
    switch value {
    case .array(let values):
      return .array(values.map(humanObjectProjection))
    case .object(let values):
      var projected: [String: JSONValue] = [:]
      for (key, value) in values {
        let nested = humanObjectProjection(value)
        if key == "type", case .string(let typeName) = nested {
          projected[key] = .string(humanObjectType(typeName))
        } else {
          projected[key] = nested
        }
      }
      return .object(projected)
    case .string, .number, .bool, .null:
      return value
    }
  }

  static func coordinate(_ source: String) throws -> MikroKhoros.Coordinate {
    let parts = source.split(separator: ",", omittingEmptySubsequences: false)
    guard parts.count == 2, let x = Int(parts[0]), let y = Int(parts[1]) else {
      throw MikroKhorosError.command("coordinate must use x,y integer syntax")
    }
    return MikroKhoros.Coordinate(x: x, y: y)
  }

  static func decimal(_ source: String, label: String) throws -> Decimal {
    guard
      let value = Decimal(
        string: source,
        locale: Locale(identifier: "en_US_POSIX")
      ), value >= 0
    else {
      throw MikroKhorosError.command("\(label) must be a non-negative number")
    }
    return value
  }

  static func integer(_ source: String, label: String) throws -> Int {
    guard let value = Int(source), value > 0 else {
      throw MikroKhorosError.command("\(label) must be a positive integer")
    }
    return value
  }

  static func scalar(_ value: String) -> String {
    let escaped =
      value
      .replacingOccurrences(of: "\\", with: "\\\\")
      .replacingOccurrences(of: "\"", with: "\\\"")
      .replacingOccurrences(of: "\n", with: "\\n")
      .replacingOccurrences(of: "\r", with: "\\r")
    return "\"\(escaped)\""
  }

  static func agentSummary(_ agent: Agent, harness: Harness) -> String {
    let profile: String
    if let value = agent.aiProfile {
      profile = "\(value.adapterID)/\(value.model)"
    } else {
      profile = "none"
    }
    let walletID = agent.wallet.hash
    let walletBalance = CLI.scalar(formatWalletBalance(walletID: walletID, harness: harness))
    let walletMode = CLI.scalar(formatWalletMode(walletID: walletID, harness: harness))
    let walletDebt = CLI.scalar(formatWalletDebt(walletID: walletID, harness: harness))
    let holdings = Self.holdingsSummary(for: agent)
    let localCLIConsent =
      agent.aiProfile?.transport == .localCLI
      ? scalar(
        "selected local CLI may use its existing login, configuration, tool permissions, and network policy"
      )
      : "null"
    return """
      agent:
        id: \(scalar(agent.hash))
        name: \(scalar(agent.name))
        world_id: \(scalar(harness.world.hash))
        in_world: \(agent.isInWorld)
        position: \(agent.isInWorld ? scalar(harness.agentPath(agent)) : "null")
        holding_1: \(holdings.slot1)
        holding_2: \(holdings.slot2)
        holding_3: \(holdings.slot3)
        holding_4: \(holdings.slot4)
        primary_holding: \(holdings.primary)
        wallet_id: \(scalar(walletID))
        wallet_balance: \(walletBalance)
        wallet_mode: \(walletMode)
        wallet_debt: \(walletDebt)
        ai_profile: \(scalar(profile))
        ai_profile_consent: \(localCLIConsent)
        pending_notifications: \(agent.pendingBroadcasts.count)
        maximum_actions: \(agent.maximumActionsPerResponse)
        effective_maximum_actions: \(min(
          agent.maximumActionsPerResponse,
          harness.limits.maximumActionsPerResponse
        ))
      """
  }

  static func userAgentSummary(
    _ record: UserAgentRecord,
    activeAgent: Agent? = nil,
    harness: Harness? = nil
  ) -> String {
    if let activeAgent, let harness {
      return agentSummary(activeAgent, harness: harness)
    }
    let profile = record.profile.map { "\($0.adapterID)/\($0.model)" } ?? "none"
    let localCLIConsent =
      record.profile?.transport == .localCLI
      ? scalar(
        "selected local CLI may use its existing login, configuration, tool permissions, and network policy"
      )
      : "null"
    return """
      agent:
        id: \(scalar(record.id))
        name: \(scalar(record.name))
        world_id: \(record.worldAssignment.map { scalar($0.worldID) } ?? "null")
        in_world: false
        position: null
        holding_1: null
        holding_2: null
        holding_3: null
        holding_4: null
        primary_holding: null
        wallet_id: null
        wallet_balance: null
        wallet_mode: null
        wallet_debt: null
        ai_profile: \(scalar(profile))
        ai_profile_consent: \(localCLIConsent)
        pending_notifications: 0
        maximum_actions: \(record.maximumActionsPerResponse)
      """
  }

  private static func holdingsSummary(for agent: Agent) -> (
    slot1: String, slot2: String, slot3: String, slot4: String, primary: String
  ) {
    let slots = Array(
      [HoldingNumber.one, .two, .three, .four].map { index in
        agent.holdings[index].map {
          scalar("\(humanObjectType($0.typeName))#\($0.hash)")
        } ?? "null"
      })
    return (
      slot1: slots[0],
      slot2: slots[1],
      slot3: slots[2],
      slot4: slots[3],
      primary: scalar(String(agent.primaryHoldingNumber.rawValue))
    )
  }

  private static func formatWalletBalance(walletID: String, harness: Harness) -> String {
    guard let service = harness.creditService else { return "unavailable" }
    do {
      return scalar(try service.balance(for: walletID).decimalText)
    } catch {
      return "unavailable"
    }
  }

  private static func formatWalletMode(walletID: String, harness: Harness) -> String {
    guard let service = harness.creditService else { return "unavailable" }
    do {
      return scalar(try service.mode(for: walletID).rawValue)
    } catch {
      return "unavailable"
    }
  }

  private static func formatWalletDebt(walletID: String, harness: Harness) -> String {
    guard let service = harness.creditService else { return "unavailable" }
    do {
      let balance = try service.balance(for: walletID)
      let debt: String
      if balance.minorUnits >= 0 {
        debt = "0.00"
      } else {
        debt = try CreditBalance(minorUnits: -balance.minorUnits).decimalText
      }
      return scalar(debt)
    } catch {
      return "unavailable"
    }
  }

  static func prompt(_ label: String, default defaultValue: String? = nil) -> String {
    let suffix = defaultValue.map { " [\($0)]" } ?? ""
    let value = (try? CommandRuntimeIO.readLine(prompt: "\(label)\(suffix): ")) ?? ""
    return value.isEmpty ? (defaultValue ?? "") : value
  }

  static func boolean(_ source: String, label: String) throws -> Bool {
    switch source.lowercased() {
    case "true", "yes", "1": return true
    case "false", "no", "0": return false
    default: throw MikroKhorosError.command("\(label) must be true or false")
    }
  }
}

private enum JSONOutput {
  static func render<Value: Encodable>(_ value: Value) throws -> String {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let data = try encoder.encode(value)
    guard let text = String(data: data, encoding: .utf8) else {
      throw MikroKhorosError.command("could not encode administrative output")
    }
    return text
  }
}

private struct CommandReportedFailure: Error {}

public enum KhorosCommandRunner {
  public static func main(webHost: (any KhorosWebServing)? = nil) async {
    let result = await CommandExecutor.execute(
      arguments: Array(CommandLine.arguments.dropFirst()),
      webHost: webHost
    )
    // A command may temporarily own process-global terminal signal sources.
    // The executor has already completed all deferred restoration at this
    // boundary, so terminate explicitly for both success and failure instead
    // of leaving process lifetime to the cooperative-concurrency runtime.
    exit(Int32(result))
  }

  @discardableResult
  public static func execute(
    arguments rawArguments: [String],
    io: any CommandIO = StandardCommandIO.shared,
    webHost: (any KhorosWebServing)? = nil
  ) async -> Int {
    await CommandExecutor.execute(arguments: rawArguments, io: io, webHost: webHost)
  }
}

extension CommandExecutor {
  static func executeResolved(
    arguments rawArguments: [String],
    io: any CommandIO,
    webHost: (any KhorosWebServing)?
  ) async -> Int {
    await CommandRuntimeIO.$current.withValue(io) {
      do {
        let (globals, consoleArguments) = try CommandParser.splitGlobals(rawArguments)
        if consoleArguments == ["console"] {
          guard io.isInteractive else {
            throw MikroKhorosError.runtime(
              "console.tty_required",
              "the interactive console requires terminal input and output"
            )
          }
          return await InteractiveConsole.run(initialGlobals: globals, io: io, webHost: webHost)
        }
        if rawArguments.isEmpty {
          if io.isInteractive {
            return await InteractiveConsole.run(initialGlobals: globals, io: io, webHost: webHost)
          }
          print(CommandCatalog.renderHelp())
          return 0
        }

        if let last = consoleArguments.last, last == "--help" || last == "-h" {
          print(CommandCatalog.renderHelp(path: Array(consoleArguments.dropLast())))
          return 0
        }
        let parsed = try CommandParser.parse(rawArguments)
        if parsed.kind == .help {
          let topics = parsed.fieldValues["topic"] ?? []
          let includeAll = parsed.fieldValues["all"]?.last == "true"
          print(CommandCatalog.renderHelp(path: topics, includeAll: includeAll))
          return 0
        }
        var arguments = Arguments(parsed.commandArguments)
        _ = arguments.pop()
        let worldQuery = parsed.globals.worldID
        let configurationPath = parsed.globals.configurationPath
        let configurationURL =
          configurationPath.map { URL(fileURLWithPath: $0) }
          ?? ConfigurationStore.defaultURL
        // Product data reset is deliberately handled before configuration,
        // agent, inventory, or world stores are opened.  The reset service
        // owns the product lock and recoverable deletion boundary; loading a
        // store first could leave an in-memory handle pointing at data that
        // has just been removed.
        if parsed.kind == .dataReset {
          try await dataResetCommand(&arguments)
          return 0
        }
        let webResourceDiagnostic =
          (webHost as? any WebResourceDiagnosing)?.webResourceDiagnostic()
          ?? .unavailable
        if parsed.kind == .web {
          // The interactive console already owns terminal input and its
          // command queue.  A foreground web host has a separate process
          // signal owner and must not be started from that queue; doing so
          // would leave two independent lifecycles competing for one
          // terminal.  Direct `khoros web` invocations still use the normal
          // StandardCommandIO path and remain valid.
          if io is ConsoleCommandIO {
            throw MikroKhorosError.runtime(
              "web.interactive_rejected",
              "run `khoros web` as its own terminal command; the interactive console cannot own a foreground web host"
            )
          }
          let explicitPort = try arguments.value(for: "--port")
          let useAvailablePort = arguments.flag("--available-port")
          try arguments.requireEmpty()
          guard parsed.globals.outputMode == nil, parsed.globals.colorMode == nil else {
            throw MikroKhorosError.command("--output and --color are not supported by web")
          }
          guard explicitPort == nil || !useAvailablePort else {
            throw MikroKhorosError.command(
              "choose either --port or --available-port, not both"
            )
          }
          let portSelection: WebPortSelection
          if let explicitPort {
            guard let port = Int(explicitPort), (1...65_535).contains(port) else {
              throw MikroKhorosError.command("--port must be an integer from 1 through 65535")
            }
            portSelection = .explicit(port)
          } else if useAvailablePort {
            portSelection = .available
          } else {
            portSelection = .stable
          }
          guard let webHost else {
            throw MikroKhorosError.runtime(
              "web.host_unavailable",
              "the local web host is unavailable"
            )
          }
          let request = WebLaunchRequest(
            canonicalRoot: MikroKhorosPaths.root,
            configurationURL: configurationPath.map { URL(fileURLWithPath: $0) },
            worldSelector: worldQuery,
            portSelection: portSelection
          )
          do {
            let lifecycle = ForegroundWebLifecycle(
              webHost: webHost,
              onStopping: {
                io.writeStandardOutput("web: stopping…\n")
              }
            )
            let result = try await lifecycle.run(request) { endpointURL in
              print(endpointURL.absoluteString)
              if let port = endpointURL.port {
                print("web: ready on http://127.0.0.1:\(port)/")
              }
              print(
                "web: open the endpoint above; local-only, other software on this machine can connect; stop with Ctrl-C"
              )
            }
            return result.exitStatus
          } catch WebTerminationSignalSourceError.installationFailed {
            throw MikroKhorosError.runtime(
              "web.signal_install_failed",
              "the foreground web command could not install its termination handler",
              suggestions: ["run `khoros web` again from a terminal with signal support"]
            )
          } catch let error as WebServingError {
            throw webServingFailure(error)
          }
        }
        if CommandExecutor.route(for: parsed.kind) == .adapters {
          try arguments.requireEmpty()
          await printAdapters()
          return 0
        }
        switch CommandExecutor.route(for: parsed.kind) {
        case .configuration:
          let stateLock = try ProductStateLock()
          try ProductDataResetService.recoverPending(
            root: MikroKhorosPaths.root,
            whileHolding: stateLock
          )
          try ProductStateTransaction.recoverPending()
          try WebProductStateFingerprint.validateExpected(
            layout: ProductLayout(
              canonicalRoot: MikroKhorosPaths.root,
              configurationURL: configurationURL
            )
          )
          try configurationCommand(
            &arguments,
            url: configurationURL,
            productLock: stateLock,
            layout: ProductLayout(
              canonicalRoot: MikroKhorosPaths.root,
              configurationURL: configurationURL
            )
          )
          withExtendedLifetime(stateLock) {}
          return 0
        case .dataReset:
          // The data-reset command returns before this runtime-loading block.
          preconditionFailure("data reset returns before runtime loading")
        case .runtime:
          break
        case .help, .web, .adapters:
          preconditionFailure("immediate commands return before runtime loading")
        }

        let followsNotifications = parsed.kind == .inventoryReportsFollow
        // Keep the startup lock mutable: scope moves acquire their own
        // product transaction lock after the preview/confirmation flow.
        // Retaining a second strong reference here would make the service
        // wait for this runner-owned lock until its 30-second timeout.
        var acquiredStateLock: ProductStateLock? = try ProductStateLock()
        try ProductDataResetService.recoverPending(
          root: MikroKhorosPaths.root,
          whileHolding: acquiredStateLock!
        )
        var stateLock: ProductStateLock? = acquiredStateLock
        try ProductStateTransaction.recoverPending()
        try WebProductStateFingerprint.validateExpected(
          layout: ProductLayout(
            canonicalRoot: MikroKhorosPaths.root,
            configurationURL: configurationURL
          )
        )
        // Bootstrap is an explicit product mutation owned by the
        // application/service boundary.  Do it before opening the command's
        // Inventory snapshot so a fresh or reset product always exposes the
        // complete canonical General source catalog.  The service reuses the
        // lock already held by this runner and protects Inventory plus every
        // retained built-in artifact with one recoverable transaction.
        try PersistentProductBootstrapService(
          layout: ProductLayout(
            canonicalRoot: MikroKhorosPaths.root,
            configurationURL: configurationURL
          )
        ).bootstrap(whileHolding: acquiredStateLock!)
        let configuration = try ConfigurationStore.load(from: configurationURL)
        let agents = try AgentStore(
          maximumBytes: configuration.runtime.maximumAgentStoreBytes
        )
        let inventory = try InventoryStore(
          limits: configuration.runtime,
          runtimeRegistry: .installedCLI()
        )
        let worlds = try WorldCatalogStore(
          maximumBytes: configuration.runtime.maximumWorldBytes
        )
        let treasuryAuthority = try resolveTreasuryAuthority(
          configuration: configuration,
          agents: agents,
          worlds: worlds
        )
        if parsed.kind == .worldTemplateList || parsed.kind == .worldTemplateShow {
          let layout = ProductLayout(
            canonicalRoot: MikroKhorosPaths.root,
            configurationURL: configurationURL
          )
          // The persistent template service owns its own read lock. Release
          // the startup lock before entering it so catalog reads cannot
          // self-deadlock on the runner's already-loaded state.
          stateLock = nil
          acquiredStateLock = nil
          try worldTemplateCatalogCommand(&arguments, layout: layout)
          return 0
        }
        if [.worldList, .worldUse, .worldRename, .worldDelete]
          .contains(parsed.kind)
        {
          try worldCatalogCommand(
            &arguments,
            kind: parsed.kind,
            worlds: worlds,
            agents: agents,
            inventory: inventory,
            configuration: configuration,
            treasuryAuthority: treasuryAuthority,
            productLock: stateLock,
            layout: ProductLayout(
              canonicalRoot: MikroKhorosPaths.root,
              configurationURL: configurationURL
            )
          )
          withExtendedLifetime(stateLock) {}
          return 0
        }
        if parsed.kind == .worldCreate {
          let layout = ProductLayout(
            canonicalRoot: MikroKhorosPaths.root,
            configurationURL: configurationURL
          )
          // WorldCreationService is the application boundary for both Empty
          // and templated worlds. It acquires the canonical product lock and
          // reloads authoritative stores itself, including user templates.
          // Do not call it while retaining this runner-owned startup lock.
          stateLock = nil
          acquiredStateLock = nil
          try worldCreateCommand(
            &arguments,
            worldQuery: worldQuery,
            layout: layout,
            worlds: worlds,
            configuration: configuration,
            inventory: inventory,
            treasuryAuthority: treasuryAuthority
          )
          withExtendedLifetime(stateLock) {}
          return 0
        }
        if parsed.kind == .initialize {
          try initializeDefaultKhoros(
            &arguments,
            worldQuery: worldQuery,
            configurationURL: configurationURL,
            worlds: worlds,
            configuration: configuration,
            agents: agents,
            inventory: inventory,
            treasuryAuthority: treasuryAuthority
          )
          withExtendedLifetime(stateLock) {}
          return 0
        }
        if worlds.currentWorld == nil, worldQuery == nil, parsed.kind == .status {
          try arguments.requireEmpty()
          print("configuration: \(CLI.scalar(configurationURL.path))")
          print("product_root: \(CLI.scalar(MikroKhorosPaths.root.path))")
          print("world_catalog: \(CLI.scalar(worlds.url.path))")
          print("world: null")
          print(
            "state: \(worlds.document.worlds.isEmpty ? "not_initialized" : "selection_required")"
          )
          print("worlds: \(worlds.document.worlds.count)")
          print("agents: \(agents.allAgents().count)")
          print("inventory_objects: \(inventory.allInventoryObjects().count)")
          withExtendedLifetime(stateLock) {}
          return 0
        }
        if worlds.currentWorld == nil, worldQuery == nil, parsed.kind == .doctor {
          try arguments.requireEmpty()
          try doctorWithoutSelectedWorld(
            agents: agents,
            inventory: inventory,
            configuration: configuration,
            configurationURL: configurationURL,
            worlds: worlds,
            treasuryAuthority: treasuryAuthority,
            webResources: webResourceDiagnostic
          )
          withExtendedLifetime(stateLock) {}
          return 0
        }
        let commandWorldQuery = parsed.fieldValues["world"]?.last ?? worldQuery
        let assignedWorldID = try assignedWorldID(for: parsed, agents: agents)
        if let assignedWorldID, let commandWorldQuery {
          let requested = try worlds.resolve(commandWorldQuery)
          guard requested.id == assignedWorldID else {
            throw MikroKhorosError.runtime(
              "agent.world_mismatch",
              "the agent is assigned to a different world",
              details: [
                "assigned_world": assignedWorldID,
                "requested_world": requested.id,
              ],
              suggestions: ["remove --world or select the assigned world"]
            )
          }
        }
        let selectedWorld: WorldCatalogRecord?
        if let assignedWorldID {
          selectedWorld = try worlds.resolve(assignedWorldID)
        } else if commandRequiresWorld(parsed.kind) || commandWorldQuery != nil
          || worlds.currentWorld != nil
        {
          selectedWorld = try worlds.selected(commandWorldQuery)
        } else {
          selectedWorld = nil
        }
        let worldURL = try selectedWorld.map { try WorldStore.url(for: $0.id) }
        let worldDocument =
          try worldURL.map {
            try WorldStore.loadMigratingIfNeeded(
              from: $0,
              maximumBytes: configuration.runtime.maximumWorldBytes
            )
          } ?? WorldDocument()
        try rejectLegacyWorldSchema(
          document: worldDocument,
          operation: "loading selected world"
        )
        let runtime = try WorldRuntime(
          document: worldDocument,
          configuration: configuration,
          inventory: inventory,
          treasuryAuthority: treasuryAuthority
        )
        let concreteWorldURL =
          worldURL
          ?? WorldStore.directoryURL
          .appendingPathComponent("unselected.json", isDirectory: false)
        if !followsNotifications && parsed.kind != .doctor {
          try synchronizeAgentCatalog(
            agents,
            runtime: runtime
          )
        }
        let usesWorldCellMutationService =
          (parsed.kind == .inventoryDeploy
            && isWorldRootInstall(parsed, runtime: runtime))
          || (parsed.kind == .inventoryCopiesDelete
            && isExactWorldCellDelete(parsed))
        if followsNotifications || parsed.kind == .inventoryMove || usesWorldCellMutationService
          || parsed.kind == .worldTemplateCreate
        {
          // Inventory scope moves acquire the product lock themselves at the
          // durable commit boundary. World-cell mutations use the same
          // service-owned lock. Release the runner's load lock before
          // entering those commands so a confirmation or transaction cannot
          // deadlock while waiting for its own product lock. Container-target
          // deployment and broad copy deletion retain the runner lock and use
          // their legacy compatibility paths below.
          stateLock = nil
          acquiredStateLock = nil
        }
        switch parsed.kind {
        case .initialize:
          preconditionFailure("init returns before ordinary runtime dispatch")
        case .status:
          try arguments.requireEmpty()
          print("configuration: \(CLI.scalar(configurationURL.path))")
          print("product_root: \(CLI.scalar(MikroKhorosPaths.root.path))")
          print("world_catalog: \(CLI.scalar(worlds.url.path))")
          print("world_file: \(CLI.scalar(concreteWorldURL.path))")
          print("world: \(CLI.scalar(runtime.harness.world.hash))")
          print("world_name: \(CLI.scalar(runtime.document.worldName))")
          print("template_applications: \(runtime.document.templateApplications.count)")
          print(
            "healthy_templates: \(runtime.document.templateApplications.filter { application in application.components.count == WorldTemplateDefinition.defaultKhoros.components.count && application.components.allSatisfy { runtime.harness.findObject($0.rootObjectID) != nil } }.count)"
          )
          print("agents: \(agents.allAgents().count)")
          print("world_agents: \(runtime.harness.agents.count)")
          print("active_agents: \(runtime.harness.activeAgents.count)")
          print("inventory_objects: \(inventory.allInventoryObjects().count)")
          print("events: \(runtime.document.events.count)")
        case .doctor:
          try arguments.requireEmpty()
          try doctor(
            runtime: runtime,
            agents: agents,
            inventory: inventory,
            configurationURL: configurationURL,
            worldURL: concreteWorldURL,
            worlds: worlds,
            treasuryAuthority: treasuryAuthority,
            webResources: webResourceDiagnostic
          )
        case .agentCreate, .agentList, .agentShow, .agentConfigure, .agentAdd, .agentRemove,
          .agentProfileSet, .agentProfileClear, .agentRetry:
          try await agentCommand(
            &arguments,
            runtime: runtime,
            agents: agents,
            inventory: inventory,
            worldURL: concreteWorldURL,
            worldQuery: worldQuery,
            productLock: stateLock,
            layout: ProductLayout(
              canonicalRoot: MikroKhorosPaths.root,
              configurationURL: configurationURL
            )
          )
        case .agentShell:
          try shellCommand(
            &arguments,
            runtime: runtime,
            inventory: inventory,
            worldURL: concreteWorldURL,
            productLock: stateLock,
            layout: ProductLayout(
              canonicalRoot: MikroKhorosPaths.root,
              configurationURL: configurationURL
            ),
            presentation: PresentationEnvironment.resolve(
              globals: parsed.globals,
              configuration: configuration,
              isInteractive: CommandRuntimeIO.active.isInteractive
            )
          )
        case .libraryFetch, .libraryList:
          try await libraryCommand(
            &arguments,
            runtime: runtime,
            worldURL: concreteWorldURL,
            productLock: stateLock,
            layout: ProductLayout(
              canonicalRoot: MikroKhorosPaths.root,
              configurationURL: configurationURL
            )
          )
        case .inventoryInstall, .inventoryPackageList, .inventoryPackageShow,
          .inventoryPackageAvailable, .inventoryPackageRemove, .inventoryCreate,
          .inventoryFolderCreate, .inventoryFolderList, .inventoryFolderShow,
          .inventoryFolderRename, .inventoryFolderMove, .inventoryFolderDelete,
          .inventoryMove, .inventoryFork, .inventoryList, .inventoryShow,
          .inventoryInterface, .inventoryConfigure, .inventoryDelete, .inventorySecretSet,
          .inventorySecretClear, .inventoryCapabilityList, .inventoryCapabilityGrant,
          .inventoryCapabilityRevoke, .inventoryActionList, .inventoryActionRun,
          .inventoryViewList, .inventoryViewShow, .inventoryDeploy, .inventoryCopiesList,
          .inventoryCopiesShow, .inventoryCopiesDelete, .inventoryListenEnable,
          .inventoryListenDisable, .inventoryListenList, .inventoryReportsList,
          .inventoryReportsShow, .inventoryReportsFollow, .inventoryRestockCreate,
          .inventoryRestockList, .inventoryRestockShow, .inventoryRestockSet,
          .inventoryRestockRun, .inventoryRestockDelete:
          try await inventoryCommand(
            &arguments,
            inventory: inventory,
            runtime: runtime,
            worldURL: concreteWorldURL,
            worldFilter: worldQuery,
            worlds: worlds,
            treasuryAuthority: treasuryAuthority,
            productLock: stateLock,
            layout: ProductLayout(
              canonicalRoot: MikroKhorosPaths.root,
              configurationURL: configurationURL
            )
          )
        case .worldTemplateCreate:
          try worldTemplateCreateCommand(
            &arguments,
            runtime: runtime,
            layout: ProductLayout(
              canonicalRoot: MikroKhorosPaths.root,
              configurationURL: configurationURL
            )
          )
        case .worldTemplateStatus, .worldTemplateApply:
          try worldTemplateCommand(
            &arguments,
            inventory: inventory,
            runtime: runtime,
            worldQuery: worldQuery,
            productLock: stateLock,
            layout: ProductLayout(
              canonicalRoot: MikroKhorosPaths.root,
              configurationURL: configurationURL
            )
          )
        case .worldShow, .worldInspect, .worldExport:
          try worldCommand(&arguments, runtime: runtime)
        case .worldObjectList, .worldObjectShow, .worldObjectInterface,
          .worldObjectActionList, .worldObjectActionRun, .worldObjectViewList,
          .worldObjectViewShow, .worldObjectMove:
          guard let stateLock else {
            throw MikroKhorosError.runtime(
              "persistence.lock_not_held",
              "the world-object command no longer holds the product lock"
            )
          }
          try worldObjectCommand(
            &arguments,
            inventory: inventory,
            runtime: runtime,
            productLock: stateLock,
            layout: ProductLayout(
              canonicalRoot: MikroKhorosPaths.root,
              configurationURL: configurationURL
            )
          )
        case .worldList, .worldUse, .worldCreate, .worldRename, .worldDelete,
          .worldTemplateList, .worldTemplateShow:
          preconditionFailure("world setup command returns before ordinary runtime dispatch")
        case .help, .adapters, .configShow, .configPath, .configKeys, .configGet,
          .configSet, .configReset, .configValidate, .dataReset:
          preconditionFailure("command was handled before runtime loading")
        case .web:
          preconditionFailure("web returns before runtime loading")
        }
        withExtendedLifetime(stateLock) {}
        return 0
      } catch {
        if error is CommandReportedFailure {
          return 1
        } else if error is CancellationError {
          writeError(
            MikroKhorosError.runtime(
              "command.cancelled",
              "the running command was cancelled"
            )
          )
        } else {
          writeError(error)
        }
        return 1
      }
    }
  }

  private static func webServingFailure(_ error: WebServingError) -> MikroKhorosError {
    switch error {
    case .alreadyRunning:
      return .runtime(
        "web.host_already_running",
        "this mikrokhoros web host is already running",
        suggestions: ["use the endpoint printed by the running host"]
      )
    case .invalidPort:
      return .runtime(
        "web.port_invalid",
        "the selected web port is invalid",
        suggestions: [
          "use `khoros web --port <1-65535>`",
          "use `khoros web --available-port` to let the operating system choose",
        ]
      )
    case .missingWebResources:
      return .runtime(
        "web.resources_missing",
        "the local Web host could not find its HTML, CSS, or JavaScript files",
        suggestions: [
          "when developing from source, run `khoros web` from the repository root",
          "for an installed command, install the complete mikrokhoros resource bundle",
          "run `khoros doctor` to check Web file availability",
        ]
      )
    case .portUnavailable(let port, let listener):
      let message: String
      let suggestions: [String]
      switch listener {
      case .mikroKhoros:
        message =
          "port \(port) is already used by a local service that identifies as mikrokhoros Web"
        suggestions = [
          "return to the terminal that started the existing host and use its endpoint",
          "use `khoros web --available-port` to start a separate host",
          "use `khoros web --port <another-port>` to choose another stable address",
        ]
      case .other:
        message = "port \(port) is unavailable, usually because another local service is using it"
        suggestions = [
          "use `khoros web --available-port` to let the operating system choose",
          "use `khoros web --port <another-port>` to choose another stable address",
        ]
      }
      return .runtime(
        "web.port_unavailable",
        message,
        details: [
          "address": "127.0.0.1",
          "listener": listener.rawValue,
          "port": String(port),
        ],
        suggestions: suggestions
      )
    case .portReleasing(let port):
      return .runtime(
        "web.port_releasing",
        "port \(port) is still being released by a recently stopped local service",
        details: [
          "address": "127.0.0.1",
          "port": String(port),
        ],
        suggestions: [
          "wait briefly and retry the same command",
          "use `khoros web --available-port` to let the operating system choose",
        ]
      )
    case .bindFailed:
      return .runtime(
        "web.bind_failed",
        "the local web host could not bind its loopback listener",
        suggestions: [
          "use `khoros web --available-port`",
          "check local networking and try again",
        ]
      )
    }
  }

  private static func resolveTreasuryAuthority(
    configuration: RuntimeConfiguration,
    agents: AgentStore,
    worlds: WorldCatalogStore
  ) throws -> TreasuryAuthorityState {
    let treasuryAuthorityStore = try TreasuryAuthorityStore(
      maximumBytes: configuration.runtime.maximumWorldBytes
    )
    do {
      return try treasuryAuthorityStore.load()
    } catch {
      guard (error as? MikroKhorosError)?.issue.code == "treasury.authority_not_found" else {
        throw error
      }
      return try treasuryAuthorityStore.bootstrap(
        confirmNoExistingEconomy: agents.allAgents().isEmpty && worlds.document.worlds.isEmpty
      )
    }
  }

  /// Handles the destructive product reset before any product document is
  /// loaded.  The service is shared with Web Settings; this adapter only
  /// supplies the CLI presentation and confirmation choreography.
  private static func dataResetCommand(_ arguments: inout Arguments) async throws {
    let operation = try arguments.require("data operation")
    guard operation == "reset" else {
      throw MikroKhorosError.command("unknown data operation '\(operation)'")
    }
    let destructive = arguments.flag("--delete-data")
    let confirmed = arguments.flag("--confirm-delete-data")
    try arguments.requireEmpty()
    guard destructive else {
      throw MikroKhorosError.runtime(
        "product.reset_confirmation_required",
        "data reset requires the explicit --delete-data flag",
        suggestions: [
          "run `khoros data reset --delete-data`"
        ]
      )
    }
    if !isInteractiveInput, !confirmed {
      throw MikroKhorosError.runtime(
        "product.reset_confirmation_required",
        "non-interactive data reset requires the explicit --confirm-delete-data flag",
        suggestions: [
          "run `khoros data reset --delete-data --confirm-delete-data`"
        ]
      )
    }

    let service = try ProductDataResetService(root: MikroKhorosPaths.root)
    try service.recoverPending()
    guard isInteractiveInput else {
      let result = try service.resetNonInteractive(
        destructive: destructive,
        confirmed: confirmed
      )
      try PersistentProductBootstrapService(
        layout: ProductLayout(canonicalRoot: MikroKhorosPaths.root)
      ).bootstrap()
      printDataResetResult(result)
      return
    }

    let preview = try service.preview()
    print("data_reset:")
    print("  root: \(CLI.scalar(preview.root.path))")
    print("  entries: \(preview.dataEntryCount)")
    print("  warning: all mikrokhoros data in this exact root will be deleted")
    guard try askDataResetConfirmation("Delete this data") else {
      service.cancelConfirmation()
      throw MikroKhorosError.runtime("command.cancelled", "operation cancelled")
    }

    let challenge = try service.confirmFirst()
    let seconds = challenge.secondsUntilUnlocked(at: Date())
    print("  second_confirmation: locked")
    print("  unlock_in: \(seconds) seconds")
    while true {
      let remaining = challenge.secondsUntilUnlocked(at: Date())
      guard remaining > 0 else { break }
      // The service's challenge is time based.  Sleeping in short bounded
      // intervals keeps the loop correct even when the clock advances by a
      // fraction of a second or the token lifetime is close to expiring.
      try await Task.sleep(for: .seconds(min(remaining, 1)))
    }
    print("  second_confirmation: unlocked")
    guard try askDataResetConfirmation("Delete permanently now") else {
      service.cancelConfirmation()
      throw MikroKhorosError.runtime("command.cancelled", "operation cancelled")
    }

    let result = try service.confirmSecond(token: challenge.token)
    try PersistentProductBootstrapService(
      layout: ProductLayout(canonicalRoot: MikroKhorosPaths.root)
    ).bootstrap()
    printDataResetResult(result, removedEntryCount: preview.dataEntryCount)
  }

  private static func askDataResetConfirmation(_ question: String) throws -> Bool {
    guard isInteractiveInput else { return false }
    guard let answer = try CommandRuntimeIO.readLine(prompt: "\(question) [y/N]: ") else {
      return false
    }
    switch answer.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "y", "yes": return true
    default: return false
    }
  }

  private static func printDataResetResult(
    _ result: ProductDataResetResult,
    removedEntryCount: Int? = nil
  ) {
    print("status: reset")
    // A reset result is a human-readable status line, not a YAML scalar.  Do
    // not call CLI.scalar here: the presentation layer keeps the path's `/`
    // characters unescaped for callers that need to use the exact root.
    print("product_root: \(result.root.path)")
    if let removedEntryCount {
      print("removed_entries: \(removedEntryCount)")
    }
    print("state: first_run_empty")
    print("removed_existing_data: \(result.removedExistingData)")
  }

  private static func rejectLegacyWorldSchema(document: WorldDocument, operation: String) throws {
    guard document.schemaVersion == WorldDocument.currentSchemaVersion else {
      throw MikroKhorosError.runtime(
        "world.legacy_world_schema",
        "unsupported world schema found \(document.schemaVersion); required \(WorldDocument.currentSchemaVersion)",
        details: [
          "operation": operation,
          "world_id": document.worldID,
        ]
      )
    }
  }

  private static func configurationCommand(
    _ arguments: inout Arguments,
    url: URL,
    productLock: ProductStateLock,
    layout: ProductLayout
  ) throws {
    let operation = arguments.pop() ?? "show"
    switch operation {
    case "show":
      try arguments.requireEmpty()
      printConfiguration(try ConfigurationStore.load(from: url), url: url)
    case "path", "file":
      try arguments.requireEmpty()
      print(url.path)
    case "keys":
      try arguments.requireEmpty()
      print("keys:")
      for key in ConfigurationKey.all {
        print("  - \(CLI.scalar(key.path))")
      }
    case "get":
      let key = try ConfigurationKey(argument: arguments.require("configuration key"))
      try arguments.requireEmpty()
      let configuration = try ConfigurationStore.load(from: url)
      print("key: \(CLI.scalar(key.path))")
      print("value: \(key.value(in: configuration))")
    case "set":
      let key = try ConfigurationKey(argument: arguments.require("configuration key"))
      let value = try arguments.require("configuration value")
      try arguments.requireEmpty()
      let changed = try key.setting(value, in: ConfigurationStore.load(from: url))
      try runApplicationMutation(
        .configuration,
        productLock: productLock,
        layout: layout
      ) {
        try ConfigurationStore.save(changed, to: url)
      }
      print("updated: \(CLI.scalar(key.path))")
      print("value: \(key.value(in: changed))")
      print("applies: next_invocation")
    case "reset":
      let key = try arguments.pop().map(ConfigurationKey.init(argument:))
      try arguments.requireEmpty()
      let changed: RuntimeConfiguration
      if let key {
        changed = try key.resetting(in: ConfigurationStore.load(from: url))
      } else {
        changed = .defaults
      }
      try runApplicationMutation(
        .configuration,
        productLock: productLock,
        layout: layout
      ) {
        try ConfigurationStore.save(changed, to: url)
      }
      if let key {
        print("reset: \(CLI.scalar(key.path))")
        print("value: \(key.value(in: changed))")
      } else {
        print("reset: all")
      }
      print("applies: next_invocation")
    case "validate":
      try arguments.requireEmpty()
      let configuration = try ConfigurationStore.load(from: url)
      try configuration.validate()
      print("status: ok")
      print("configuration: \(CLI.scalar(url.path))")
      print("source: \(FileManager.default.fileExists(atPath: url.path) ? "file" : "defaults")")
    default:
      throw MikroKhorosError.command("unknown config operation '\(operation)'")
    }
  }

  private static func printConfiguration(
    _ configuration: RuntimeConfiguration,
    url: URL
  ) {
    print("configuration:")
    print("  path: \(CLI.scalar(url.path))")
    print(
      "  source: \(FileManager.default.fileExists(atPath: url.path) ? "file" : "defaults")"
    )
    print("  version: \(configuration.version)")
    print("  agents:")
    print(
      "    maximumActionsPerResponse: \(configuration.agents.maximumActionsPerResponse)"
    )
    print("  runtime:")
    for key in RuntimeLimitKey.allCases {
      print("    \(key.rawValue): \(configuration.runtime.value(for: key))")
    }
    print("  console:")
    for key in ConsoleConfigurationKey.allCases {
      print("    \(key.rawValue): \(configuration.console.value(for: key))")
    }
    print("  presentation:")
    for key in PresentationConfigurationKey.allCases {
      print("    \(key.rawValue): \(CLI.scalar(configuration.presentation.value(for: key)))")
    }
  }

  private static func doctor(
    runtime: WorldRuntime,
    agents: AgentStore,
    inventory: InventoryStore,
    configurationURL: URL,
    worldURL: URL,
    worlds: WorldCatalogStore,
    treasuryAuthority: TreasuryAuthorityState,
    webResources: WebResourceDiagnostic
  ) throws {
    try runtime.configuration.validate()
    try agents.validateStorage()
    try inventory.validateStorage()
    var warnings = try validateWorldCatalog(
      worlds: worlds,
      agents: agents,
      inventory: inventory,
      configuration: runtime.configuration,
      treasuryAuthority: treasuryAuthority
    )
    try runtime.validateInventoryArtifacts()
    let templateWarnings = try runtime.validateWorldTemplates()
    let configurationExists = FileManager.default.fileExists(atPath: configurationURL.path)
    let worldExists = FileManager.default.fileExists(atPath: worldURL.path)
    if !configurationExists {
      warnings.append("configuration file is absent; built-in defaults are effective")
    }
    guard worldExists else {
      throw MikroKhorosError.persistence("the selected world file is absent")
    }
    warnings.append(contentsOf: templateWarnings)
    let catalogRecords = Dictionary(
      uniqueKeysWithValues: agents.allAgents().map { ($0.id, $0) }
    )
    var missingCatalogRecords = 0
    for snapshot in runtime.document.agents {
      guard let source = catalogRecords[snapshot.id] else {
        missingCatalogRecords += 1
        continue
      }
      guard source.name == snapshot.name, source.genesis == snapshot.genesis,
        source.worldAssignment?.worldID == runtime.harness.world.hash
      else {
        throw MikroKhorosError.persistence(
          "the agent catalog conflicts with the selected world"
        )
      }
    }
    if missingCatalogRecords > 0 {
      warnings.append(
        "\(missingCatalogRecords) world agent(s) await user-catalog migration"
      )
    }
    let worldAgentIDs = Set(runtime.document.agents.map(\.id))
    if catalogRecords.values.contains(where: {
      $0.worldAssignment?.worldID == runtime.harness.world.hash
        && !worldAgentIDs.contains($0.id)
    }) {
      warnings.append("an agent assignment has no concrete snapshot in this world")
    }
    let catalogWorldIDs = Set(worlds.document.worlds.map(\.id))
    let unavailableBindings = inventory.allInventoryObjects(includeDeleted: true).filter {
      $0.worldBinding.map { !catalogWorldIDs.contains($0.worldID) } ?? false
    }.count
    if unavailableBindings > 0 {
      warnings.append(
        "\(unavailableBindings) world-bound Inventory source(s) reference deleted worlds")
    }
    let externalEffectReceiptCount = runtime.document.events.filter { event in
      if case .externalEffectReceipt = event { return true }
      return false
    }.count
    let nestedInvocationReceiptCount = runtime.document.events.filter { event in
      if case .nestedInvocationReceipt = event { return true }
      return false
    }.count
    print("status: ok")
    print("product_root: \(CLI.scalar(MikroKhorosPaths.root.path))")
    print("configuration:")
    print("  path: \(CLI.scalar(configurationURL.path))")
    print("  source: \(configurationExists ? "file" : "defaults")")
    print("world_catalog:")
    print("  path: \(CLI.scalar(worlds.url.path))")
    print("  worlds: \(worlds.document.worlds.count)")
    print("  current_world: \(worlds.document.currentWorldID.map(CLI.scalar) ?? "null")")
    print("world:")
    print("  file: \(CLI.scalar(worldURL.path))")
    print("  world_id: \(CLI.scalar(runtime.harness.world.hash))")
    print("  world_name: \(CLI.scalar(runtime.document.worldName))")
    print("  template_applications: \(runtime.document.templateApplications.count)")
    print("  agents: \(runtime.document.agents.count)")
    print("  events: \(runtime.document.events.count)")
    print(
      "  adapter_backed_objects: \(runtime.harness.objects.filter { $0 is RuntimeAdapterObject }.count)"
    )
    print("  external_effect_receipts: \(externalEffectReceiptCount)")
    print("  nested_invocation_receipts: \(nestedInvocationReceiptCount)")
    print("  listeners: \(runtime.listeners.count)")
    print(
      "  notifications: \(WorldNotificationProjection.orderedSnapshots(from: runtime).count)"
    )
    print("  merchant_stock_entries: \(runtime.restockRules.count)")
    print("inventory:")
    print("  path: \(CLI.scalar(inventory.url.path))")
    print("  objects: \(inventory.allInventoryObjects(includeDeleted: true).count)")
    print(
      "  world_bound_sources: \(inventory.allInventoryObjects(includeDeleted: true).filter { $0.worldBinding != nil }.count)"
    )
    print("agent_catalog:")
    print("  path: \(CLI.scalar(agents.url.path))")
    print("  agents: \(agents.allAgents().count)")
    printWebResourceDiagnostic(webResources)
    if warnings.isEmpty {
      print("warnings: []")
    } else {
      print("warnings:")
      for warning in warnings { print("  - \(CLI.scalar(warning))") }
    }
  }

  private static func doctorWithoutSelectedWorld(
    agents: AgentStore,
    inventory: InventoryStore,
    configuration: RuntimeConfiguration,
    configurationURL: URL,
    worlds: WorldCatalogStore,
    treasuryAuthority: TreasuryAuthorityState,
    webResources: WebResourceDiagnostic
  ) throws {
    try configuration.validate()
    try agents.validateStorage()
    try inventory.validateStorage()
    var warnings = try validateWorldCatalog(
      worlds: worlds,
      agents: agents,
      inventory: inventory,
      configuration: configuration,
      treasuryAuthority: treasuryAuthority
    )
    if !FileManager.default.fileExists(atPath: configurationURL.path) {
      warnings.append("configuration file is absent; built-in defaults are effective")
    }
    if worlds.document.worlds.isEmpty {
      warnings.append("no world exists; run `khoros init` or `khoros world create`")
    } else {
      warnings.append("no current world is selected; run `khoros world use <world>`")
    }
    print("status: ok")
    print("product_root: \(CLI.scalar(MikroKhorosPaths.root.path))")
    print("configuration:")
    print("  path: \(CLI.scalar(configurationURL.path))")
    print(
      "  source: \(FileManager.default.fileExists(atPath: configurationURL.path) ? "file" : "defaults")"
    )
    print("world_catalog:")
    print("  path: \(CLI.scalar(worlds.url.path))")
    print("  worlds: \(worlds.document.worlds.count)")
    print("  current_world: null")
    print("agent_catalog:")
    print("  path: \(CLI.scalar(agents.url.path))")
    print("  agents: \(agents.allAgents().count)")
    print("inventory:")
    print("  path: \(CLI.scalar(inventory.url.path))")
    print("  objects: \(inventory.allInventoryObjects(includeDeleted: true).count)")
    printWebResourceDiagnostic(webResources)
    if warnings.isEmpty {
      print("warnings: []")
    } else {
      print("warnings:")
      for warning in warnings { print("  - \(CLI.scalar(warning))") }
    }
  }

  private static func printWebResourceDiagnostic(_ diagnostic: WebResourceDiagnostic) {
    print("web:")
    print("  resources: \(diagnostic.availability.rawValue)")
  }

  /// Validates every managed world and all global references without relying on
  /// the human current-world selection.
  private static func validateWorldCatalog(
    worlds: WorldCatalogStore,
    agents: AgentStore,
    inventory: InventoryStore,
    configuration: RuntimeConfiguration,
    treasuryAuthority: TreasuryAuthorityState
  ) throws -> [String] {
    try worlds.validateStorage()
    let catalogWorldIDs = Set(worlds.document.worlds.map(\.id))
    guard
      agents.allAgents().allSatisfy({ record in
        record.worldAssignment.map { catalogWorldIDs.contains($0.worldID) } ?? true
      })
    else {
      throw MikroKhorosError.persistence("an agent assignment references an unknown world")
    }
    let concreteReferenceWorldIDs = Set(
      inventory.document.worldReferences.keys.filter(InventoryIdentity.isValid)
    )
    guard concreteReferenceWorldIDs.isSubset(of: catalogWorldIDs) else {
      throw MikroKhorosError.persistence("Inventory retention references an unknown world")
    }

    let agentRecords = Dictionary(uniqueKeysWithValues: agents.allAgents().map { ($0.id, $0) })
    var warnings: [String] = []
    for record in worlds.allWorlds() {
      let worldURL = try WorldStore.url(for: record.id)
      let document = try WorldStore.loadMigratingIfNeeded(
        from: worldURL,
        maximumBytes: configuration.runtime.maximumWorldBytes
      )
      guard document.worldID == record.id, document.worldName == record.name else {
        throw MikroKhorosError.persistence(
          "world catalog metadata conflicts with its world document"
        )
      }
      let runtime = try WorldRuntime(
        document: document,
        configuration: configuration,
        inventory: inventory,
        treasuryAuthority: treasuryAuthority
      )
      try runtime.validateInventoryArtifacts()
      for warning in try runtime.validateWorldTemplates() {
        warnings.append("\(record.name) (\(record.id.prefix(8))): \(warning)")
      }
      for snapshot in document.agents {
        guard let source = agentRecords[snapshot.id] else {
          warnings.append(
            "\(record.name) has an agent snapshot awaiting user-catalog migration"
          )
          continue
        }
        guard source.worldAssignment?.worldID == record.id else {
          throw MikroKhorosError.persistence(
            "an agent catalog record conflicts with its concrete world snapshot"
          )
        }
      }
    }

    let manager = FileManager.default
    if manager.fileExists(atPath: WorldStore.directoryURL.path) {
      let expectedNames = Set(worlds.document.worlds.map { "\($0.id).json" })
        .union(["index.json"])
      let actualNames = try manager.contentsOfDirectory(atPath: WorldStore.directoryURL.path)
        .filter { $0.hasSuffix(".json") }
      let orphaned = actualNames.filter { !expectedNames.contains($0) }.sorted()
      if !orphaned.isEmpty {
        warnings.append("orphaned world files: \(orphaned.joined(separator: ", "))")
      }
    }
    return warnings
  }

  private static func worldTemplateCatalogCommand(
    _ arguments: inout Arguments,
    layout: ProductLayout
  ) throws {
    guard arguments.pop() == "template" else {
      throw MikroKhorosError.command("missing world template operation")
    }
    let operation = try arguments.require("world template operation")
    let templateService = PersistentWorldTemplateProductService(layout: layout)
    let choices = try templateService.choices(includeEmpty: false)
    let legacyCatalog = WorldTemplateCatalog.installedCLI()
    switch operation {
    case "list":
      try arguments.requireEmpty()
      print("templates:")
      for choice in choices {
        print("  - id: \(CLI.scalar(choice.id.rawValue))")
        print("    version: \(CLI.scalar(choice.version.description))")
        print("    name: \(CLI.scalar(choice.displayName))")
        print("    origin: \(CLI.scalar(choice.origin.rawValue))")
        print("    default: \(choice.isDefault)")
        print("    content_hash: \(choice.contentHash.map { CLI.scalar($0.rawValue) } ?? "null")")
        if choice.origin == .builtIn,
          let definition = try? legacyCatalog.resolve(choice.id.rawValue)
        {
          print("    components: \(definition.components.count)")
        } else if choice.origin == .user,
          case .user(let selectionID, let version, let contentHash) = choice.selection,
          let version,
          let contentHash,
          let resolved = try? templateService.resolve(
            .user(id: selectionID, version: version, contentHash: contentHash)
          ),
          case .user(let definition) = resolved
        {
          print("    sources: \(definition.sources.count)")
          print("    nodes: \(definition.nodes.count)")
        }
      }
    case "show":
      let rawSelection = try arguments.require("template id")
      try arguments.requireEmpty()
      let selection = try resolveTemplateSelection(rawSelection, layout: layout)
      switch try templateService.resolve(selection) {
      case .empty:
        print("template:")
        print("  id: \"empty\"")
        print("  origin: \"built-in\"")
        print("  version: \"1.0.0\"")
        print("  components: 0")
      case .builtIn(let descriptor):
        if let definition = try? legacyCatalog.resolve(descriptor.id.rawValue) {
          printWorldTemplateDefinition(definition)
        } else {
          print("template:")
          print("  id: \(CLI.scalar(descriptor.id.rawValue))")
          print("  version: \(CLI.scalar(descriptor.version.description))")
          print("  name: \(CLI.scalar(descriptor.displayName))")
          print("  summary: \(CLI.scalar(descriptor.summary))")
          print("  origin: \"built-in\"")
          let contentHash = descriptor.contentHash.map { CLI.scalar($0.rawValue) } ?? "null"
          print("  content_hash: \(contentHash)")
        }
      case .user(let definition):
        printUserWorldTemplateDefinition(definition)
      }
    default:
      throw MikroKhorosError.command("unknown world template operation '\(operation)'")
    }
  }

  /// Resolves the exact human selector emitted by template completion. A
  /// user template token includes `id@version#contentHash`; accepting a bare
  /// user ID is still convenient, but it is immediately resolved to the
  /// current version and hash before any world mutation is attempted.
  private static func resolveTemplateSelection(
    _ rawValue: String,
    layout: ProductLayout
  ) throws -> MikroKhorosTemplates.WorldTemplateSelection {
    let raw = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !raw.isEmpty else {
      throw MikroKhorosError.command("template selection cannot be empty")
    }
    if raw.caseInsensitiveCompare("empty") == .orderedSame {
      return .empty
    }

    let service = PersistentWorldTemplateProductService(layout: layout)
    let choices = try service.choices(includeEmpty: true)
    if let exact = choices.first(where: {
      $0.id.rawValue == raw || $0.displayName.caseInsensitiveCompare(raw) == .orderedSame
    }) {
      return exact.selection
    }

    guard let hashSeparator = raw.lastIndex(of: "#"),
      hashSeparator < raw.endIndex,
      let versionSeparator = raw[..<hashSeparator].lastIndex(of: "@"),
      versionSeparator > raw.startIndex
    else {
      throw MikroKhorosError.runtime(
        "world_template.not_found",
        "the selected world template does not exist",
        details: ["template": raw],
        suggestions: ["run `world template list` to see available templates"]
      )
    }
    let id = String(raw[..<versionSeparator])
    let versionStart = raw.index(after: versionSeparator)
    let version = String(raw[versionStart..<hashSeparator])
    let hashStart = raw.index(after: hashSeparator)
    let contentHash = String(raw[hashStart...])
    guard !id.isEmpty, !version.isEmpty, !contentHash.isEmpty else {
      throw MikroKhorosError.command("user template selection must be id@version#content-hash")
    }
    let selection = MikroKhorosTemplates.WorldTemplateSelection.user(
      id: MikroKhorosDomain.TemplateID(id),
      version: MikroKhorosDomain.SemanticVersion(version),
      contentHash: MikroKhorosDomain.ContentHash(contentHash)
    )
    _ = try service.resolve(selection)
    return selection
  }

  private static func printUserWorldTemplateDefinition(
    _ definition: UserWorldTemplateDefinition
  ) {
    print("template:")
    print("  id: \(CLI.scalar(definition.id.rawValue))")
    print("  version: \(CLI.scalar(definition.version.description))")
    print("  name: \(CLI.scalar(definition.displayName))")
    print("  summary: \(CLI.scalar(definition.summary))")
    print("  origin: \"user\"")
    print("  content_hash: \(CLI.scalar(definition.contentHash.rawValue))")
    print(
      "  captured_from_world: \(definition.capturedFromWorldID.map { CLI.scalar($0.rawValue) } ?? "null")"
    )
    print("  sources: \(definition.sources.count)")
    print("  nodes: \(definition.nodes.count)")
  }

  private static func printUserTemplateCapturePreview(
    _ preview: UserWorldTemplateCreationPreview
  ) {
    let capture = preview.capture
    print("template_preview:")
    print("  id: \(CLI.scalar(preview.request.templateID.rawValue))")
    print("  version: \(CLI.scalar(preview.request.version.description))")
    print("  name: \(CLI.scalar(preview.request.displayName))")
    print("  world_id: \(CLI.scalar(capture.worldID.rawValue))")
    print("  world_name: \(CLI.scalar(capture.worldName))")
    print("  world_fingerprint: \(CLI.scalar(capture.worldFingerprint))")
    print("  included_object_count: \(capture.includedObjectCount)")
    print("  included_source_count: \(capture.includedSourceCount)")
    print("  excluded_object_count: \(capture.exclusions.count)")
    if capture.exclusions.isEmpty {
      print("  exclusions: []")
    } else {
      print("  exclusions:")
      for exclusion in capture.exclusions {
        print("    - object_id: \(CLI.scalar(exclusion.objectID.rawValue))")
        print("      reason: \(CLI.scalar(exclusion.reason.rawValue))")
        print(
          "      ancestor_object_id: \(exclusion.ancestorObjectID.map { CLI.scalar($0.rawValue) } ?? "null")"
        )
      }
    }
    if capture.issues.isEmpty {
      print("  issues: []")
    } else {
      print("  issues:")
      for issue in capture.issues {
        print("    - code: \(CLI.scalar(issue.code))")
        print("      message: \(CLI.scalar(issue.message))")
        print(
          "      object_id: \(issue.objectID.map { CLI.scalar($0.rawValue) } ?? "null")"
        )
      }
    }
    print("  can_create: \(capture.canCreate)")
  }

  private static func worldTemplateCreateCommand(
    _ arguments: inout Arguments,
    runtime: WorldRuntime,
    layout: ProductLayout
  ) throws {
    guard arguments.pop() == "template" else {
      throw MikroKhorosError.command("missing world template operation")
    }
    guard try arguments.require("world template operation") == "create" else {
      throw MikroKhorosError.command("unknown world template operation")
    }
    let templateID = try arguments.require("template id")
    guard let displayName = try arguments.value(for: "--name") else {
      throw MikroKhorosError.command("--name is required when creating a template")
    }
    let summary = try arguments.value(for: "--summary") ?? ""
    let yes = arguments.flag("--yes")
    try arguments.requireEmpty()

    let request = CreateUserWorldTemplateRequest(
      worldID: MikroKhorosDomain.WorldID(runtime.harness.world.hash),
      templateID: MikroKhorosDomain.TemplateID(templateID),
      displayName: displayName,
      summary: summary
    )
    let service = PersistentWorldTemplateProductService(layout: layout)
    let preview = try service.preview(request)
    printUserTemplateCapturePreview(preview)
    guard preview.capture.canCreate else {
      throw MikroKhorosError.runtime(
        "world_template.capture_invalid",
        "the selected World cannot be captured as a template",
        details: ["issue_count": String(preview.capture.issues.count)],
        suggestions: ["remove the listed unmaterializable objects and try again"]
      )
    }
    try requireConfirmation(
      yes: yes,
      question: "Create immutable template \(CLI.scalar(displayName)) from this World?"
    )
    let result = try service.create(request)
    print("template:")
    print("  status: created")
    print("  id: \(CLI.scalar(result.record.id.rawValue))")
    print("  version: \(CLI.scalar(result.record.version.description))")
    print("  name: \(CLI.scalar(result.record.displayName))")
    print("  content_hash: \(CLI.scalar(result.record.contentHash.rawValue))")
    print("  immutable: true")
  }

  private static func worldCatalogCommand(
    _ arguments: inout Arguments,
    kind: CommandKind,
    worlds: WorldCatalogStore,
    agents: AgentStore,
    inventory: InventoryStore,
    configuration: RuntimeConfiguration,
    treasuryAuthority: TreasuryAuthorityState,
    productLock: ProductStateLock?,
    layout: ProductLayout
  ) throws {
    let expectedOperation: String
    switch kind {
    case .worldList: expectedOperation = "list"
    case .worldUse: expectedOperation = "use"
    case .worldRename: expectedOperation = "rename"
    case .worldDelete: expectedOperation = "delete"
    default: preconditionFailure("worldCatalogCommand received a non-catalog command")
    }
    guard arguments.pop() == expectedOperation else {
      throw MikroKhorosError.command("missing world \(expectedOperation) operation")
    }
    switch kind {
    case .worldList:
      _ = arguments.flag("--all")
      try arguments.requireEmpty()
      let records = worlds.allWorlds()
      print("product_root: \(CLI.scalar(MikroKhorosPaths.root.path))")
      print("current_world: \(worlds.document.currentWorldID.map(CLI.scalar) ?? "null")")
      if records.isEmpty {
        print("worlds: []")
      } else {
        print("worlds:")
        for record in records {
          let url = try WorldStore.url(for: record.id)
          let document = try WorldStore.loadMigratingIfNeeded(
            from: url,
            maximumBytes: configuration.runtime.maximumWorldBytes
          )
          try rejectLegacyWorldSchema(
            document: document,
            operation: "world list validation"
          )
          let runtime = try WorldRuntime(
            document: document,
            configuration: configuration,
            inventory: inventory,
            treasuryAuthority: treasuryAuthority
          )
          let templateHealth: String
          if document.templateApplications.isEmpty {
            templateHealth = "bare"
          } else {
            templateHealth =
              try runtime.validateWorldTemplates().isEmpty
              ? "healthy" : "degraded"
          }
          print("  - id: \(CLI.scalar(record.id))")
          print("    name: \(CLI.scalar(record.name))")
          print("    current: \(worlds.document.currentWorldID == record.id)")
          print("    agents: \(document.agents.count)")
          print("    template_applications: \(document.templateApplications.count)")
          print("    template_health: \(templateHealth)")
          print("    file: \(CLI.scalar(url.path))")
        }
      }
    case .worldUse:
      let query = try arguments.require("world")
      try arguments.requireEmpty()
      let record = try runApplicationMutation(
        .worldSelection,
        productLock: productLock,
        layout: layout,
        worlds: worlds
      ) {
        let record = try worlds.use(query)
        try worlds.save()
        return record
      }
      print("world:")
      print("  id: \(CLI.scalar(record.id))")
      print("  name: \(CLI.scalar(record.name))")
      print("  current: true")
    case .worldRename:
      let query = try arguments.require("world")
      let name = try arguments.require("world name")
      try arguments.requireEmpty()
      let record = try worlds.resolve(query)
      let worldURL = try WorldStore.url(for: record.id)
      var document = try WorldStore.loadMigratingIfNeeded(
        from: worldURL,
        maximumBytes: configuration.runtime.maximumWorldBytes
      )
      _ = try runApplicationMutation(
        .crossStoreWorld(
          worldID: record.id,
          includesCatalog: true,
          includesAgents: false,
          includesInventory: false
        ),
        productLock: productLock,
        layout: layout,
        worlds: worlds
      ) {
        document.worldName = name
        _ = try worlds.rename(record.id, name: name)
        try WorldStore.save(
          document,
          to: worldURL,
          maximumBytes: configuration.runtime.maximumWorldBytes
        )
        try worlds.save()
        return ()
      }
      print("world:")
      print("  id: \(CLI.scalar(record.id))")
      print("  name: \(CLI.scalar(name))")
      print("  status: renamed")
    case .worldDelete:
      let record = try worlds.resolve(arguments.require("world"))
      let yes = arguments.flag("--yes")
      try arguments.requireEmpty()
      try requireConfirmation(yes: yes, question: "Delete world '\(record.name)'?")
      let worldURL = try WorldStore.url(for: record.id)
      let clearedAgents = try runApplicationMutation(
        .crossStoreWorld(
          worldID: record.id,
          includesCatalog: true,
          includesAgents: true,
          includesInventory: true
        ),
        productLock: productLock,
        layout: layout,
        inventory: inventory,
        agents: agents,
        worlds: worlds
      ) {
        let clearedAgents = agents.clearAssignments(toWorld: record.id)
        inventory.removeWorldReferences(for: record.id)
        _ = try worlds.remove(record.id)
        try agents.save()
        // Credential versions remain intact until the cross-store deletion is
        // committed, so rollback can restore every referenced artifact.
        try inventory.save(garbageCollectCredentials: false)
        try worlds.save()
        if FileManager.default.fileExists(atPath: worldURL.path) {
          try FileManager.default.removeItem(at: worldURL)
        }
        return clearedAgents.count
      }
      inventory.garbageCollectUnreferencedCredentials()
      print("world:")
      print("  id: \(CLI.scalar(record.id))")
      print("  name: \(CLI.scalar(record.name))")
      print("  status: deleted")
      print("  cleared_agent_assignments: \(clearedAgents)")
      print("  recoverable: false")
      print("current_world: \(worlds.document.currentWorldID.map(CLI.scalar) ?? "null")")
    default:
      preconditionFailure("worldCatalogCommand received a non-catalog command")
    }
  }

  private static func worldCreateCommand(
    _ arguments: inout Arguments,
    worldQuery: String?,
    layout: ProductLayout,
    worlds: WorldCatalogStore,
    configuration: RuntimeConfiguration,
    inventory: InventoryStore,
    treasuryAuthority: TreasuryAuthorityState
  ) throws {
    guard arguments.pop() == "create" else {
      throw MikroKhorosError.command("missing world create operation")
    }
    guard worldQuery == nil else {
      throw MikroKhorosError.runtime(
        "world_template.world_required",
        "world creation issues its own world identity and does not accept --world",
        suggestions: ["remove --world from the command"]
      )
    }
    let suppliedName = try arguments.value(for: "--name")
    // The guided console presents default-khoros first, but the one-shot
    // command deliberately keeps omission as Empty for script
    // compatibility. An explicit Empty choice is equivalent and remains
    // visible in the interactive form.
    let suppliedTemplate = try arguments.value(for: "--template")
    let yes = arguments.flag("--yes")
    try arguments.requireEmpty()
    let selection: MikroKhorosTemplates.WorldTemplateSelection
    if let suppliedTemplate {
      selection = try resolveTemplateSelection(suppliedTemplate, layout: layout)
    } else {
      selection = .empty
    }
    let name: String
    if let suppliedName {
      name = suppliedName
    } else {
      switch selection {
      case .empty:
        name = "world"
      case .builtIn(let id), .user(let id, _, _):
        name = id.rawValue
      }
    }
    if case .empty = selection {
      // Keep compiler-visible use of the legacy setup arguments while the
      // actual mutation stays in WorldCreationService below. They are loaded
      // by the runner for the surrounding command boundary and intentionally
      // not handed to a direct store mutation here.
      _ = worlds
      _ = configuration
      _ = inventory
      _ = treasuryAuthority
    } else {
      try requireConfirmation(
        yes: yes,
        question: "Create World \(CLI.scalar(name)) from the selected template?"
      )
    }

    let created = try WorldCreationService(layout: layout).createWorld(
      name: name,
      selection: selection
    )
    let worldURL = try layout.worldURL(for: created.id)
    print("world:")
    print("  id: \(CLI.scalar(created.id))")
    print("  name: \(CLI.scalar(created.name))")
    print("  file: \(CLI.scalar(worldURL.path))")
    switch selection {
    case .empty:
      print("  template: null")
    case .builtIn(let id):
      print("  template: \(CLI.scalar(id.rawValue))")
    case .user(let id, let version, let contentHash):
      print("  template: \(CLI.scalar(id.rawValue))")
      print("  template_version: \(version.map { CLI.scalar($0.description) } ?? "null")")
      print("  template_content_hash: \(contentHash.map { CLI.scalar($0.rawValue) } ?? "null")")
    }
    print("  status: created")
    print("  current: true")
  }

  private static func worldTemplateCommand(
    _ arguments: inout Arguments,
    inventory: InventoryStore,
    runtime: WorldRuntime,
    worldQuery: String?,
    productLock: ProductStateLock?,
    layout: ProductLayout
  ) throws {
    guard arguments.pop() == "template" else {
      throw MikroKhorosError.command("missing world template operation")
    }
    let operation = try arguments.require("world template operation")
    _ = worldQuery
    let service = WorldTemplateService()
    switch operation {
    case "status":
      let templateID = arguments.pop() ?? "default-khoros"
      try arguments.requireEmpty()
      let plan = try service.preflight(
        templateID: templateID,
        inventory: inventory,
        runtime: runtime
      )
      printWorldTemplatePlan(plan, dryRun: false)
    case "apply":
      let templateID = try arguments.require("template id")
      let autoAdapt = arguments.flag("--auto-adapt")
      let dryRun = arguments.flag("--dry-run")
      let yes = arguments.flag("--yes")
      try arguments.requireEmpty()
      let plan = try service.preflight(
        templateID: templateID,
        inventory: inventory,
        runtime: runtime,
        autoAdapt: autoAdapt
      )
      if dryRun {
        printWorldTemplatePlan(plan, dryRun: true)
        return
      }
      try confirmTemplateInventory(plan, yes: yes)
      let result = try runApplicationMutation(
        .crossStoreWorld(
          worldID: runtime.harness.world.hash,
          includesCatalog: false,
          includesAgents: false,
          includesInventory: true
        ),
        productLock: productLock,
        layout: layout,
        inventory: inventory
      ) {
        let result = try service.apply(
          plan,
          inventory: inventory,
          runtime: runtime,
          autoAdapt: autoAdapt
        )
        if !result.runtime.deployedObjectIDs.isEmpty {
          try saveWorld(runtime)
        }
        return result
      }
      printTemplateApplication(
        result,
        runtime: runtime,
        worldStatus: "existing"
      )
    default:
      throw MikroKhorosError.command("unknown world template operation '\(operation)'")
    }
  }

  private static func initializeDefaultKhoros(
    _ arguments: inout Arguments,
    worldQuery: String?,
    configurationURL: URL,
    worlds: WorldCatalogStore,
    configuration: RuntimeConfiguration,
    agents: AgentStore,
    inventory: InventoryStore,
    treasuryAuthority: TreasuryAuthorityState
  ) throws {
    try arguments.requireEmpty()
    let selected = try worldQuery.map(worlds.resolve) ?? worlds.currentWorld
    if selected == nil, worldQuery != nil {
      throw MikroKhorosError.runtime(
        "world.not_initialized",
        "--world cannot select a world before one exists",
        suggestions: ["run `khoros init` without --world"]
      )
    }
    let worldExisted = selected != nil
    let initialDocument =
      try selected.map {
        try WorldStore.loadMigratingIfNeeded(
          from: WorldStore.url(for: $0.id),
          maximumBytes: configuration.runtime.maximumWorldBytes
        )
      } ?? WorldDocument(worldName: "default-khoros")
    let worldURL = try WorldStore.url(for: initialDocument.worldID)
    let priorInventory = inventory.document
    let priorAgents = agents.document
    let priorCatalog = worlds.document
    let configurationExisted = FileManager.default.fileExists(atPath: configurationURL.path)
    let transaction = try ProductStateTransaction.begin(
      targets: [configurationURL, inventory.url, agents.url, worlds.url, worldURL],
      affectedWorldIDs: [initialDocument.worldID]
    )
    let service = WorldTemplateService()
    let prepared: (runtime: WorldRuntime, plan: WorldTemplatePlan, prior: WorldDocument)
    do {
      let document = initialDocument
      let originalDocument = document
      try rejectLegacyWorldSchema(document: document, operation: "initialize default world")
      let runtime = try WorldRuntime(
        document: document,
        configuration: configuration,
        inventory: inventory,
        treasuryAuthority: treasuryAuthority
      )
      if worldExisted {
        try synchronizeAgentCatalog(agents, runtime: runtime)
      }
      prepared = (
        runtime,
        try service.preflight(
          templateID: "default-khoros",
          inventory: inventory,
          runtime: runtime
        ),
        originalDocument
      )
    } catch let error {
      try rollbackInitialization(
        after: error,
        transaction: transaction,
        inventory: inventory,
        priorInventory: priorInventory,
        agents: agents,
        priorAgents: priorAgents,
        worlds: worlds,
        priorCatalog: priorCatalog
      )
    }
    let runtime = prepared.runtime
    let plan = prepared.plan
    if !plan.collisions.isEmpty {
      let error = MikroKhorosError.runtime(
        "world_template.placement_conflict",
        "default-khoros cannot be initialized because a landmark position is occupied",
        details: [
          "positions": plan.collisions.map { $0.definition.coordinate.description }
            .joined(separator: ",")
        ],
        suggestions: [
          "move the occupants, then run `khoros init` again",
          "use explicit `world template apply default-khoros --auto-adapt` if adaptation is intended",
        ]
      )
      try rollbackInitialization(
        after: error,
        transaction: transaction,
        inventory: inventory,
        priorInventory: priorInventory,
        agents: agents,
        priorAgents: priorAgents,
        worlds: worlds,
        priorCatalog: priorCatalog
      )
    }
    let createsAgent = runtime.document.agents.isEmpty
    if createsAgent, runtime.harness.world.container?.object(at: .origin) != nil {
      let error = MikroKhorosError.runtime(
        "placement.occupied",
        "the default agent origin is occupied",
        details: ["position": MikroKhoros.Coordinate.origin.description],
        suggestions: [
          "move the occupant, then run `khoros init` again",
          "create and add an agent explicitly at another coordinate",
        ]
      )
      try rollbackInitialization(
        after: error,
        transaction: transaction,
        inventory: inventory,
        priorInventory: priorInventory,
        agents: agents,
        priorAgents: priorAgents,
        worlds: worlds,
        priorCatalog: priorCatalog
      )
    }

    let priorWorld = prepared.prior
    do {
      // `init` is an explicit product mutation, so it is also the point where an
      // older in-memory configuration migration becomes durable.
      try ConfigurationStore.save(configuration, to: configurationURL)
      let templateResult = try service.apply(plan, inventory: inventory, runtime: runtime)
      var createdAgent: Agent?
      if createsAgent {
        let source = try agents.create(
          name: "agent",
          maximumActionsPerResponse: configuration.agents.maximumActionsPerResponse
        )
        let agent = try runtime.registerAgent(source)
        _ = try runtime.addAgent(agent, at: .origin)
        _ = try agents.assign(
          source.id,
          toWorld: runtime.harness.world.hash
        )
        createdAgent = agent
      }
      if runtime.document != priorWorld || !worldExisted {
        try saveWorld(runtime)
      }
      if !worldExisted {
        _ = try worlds.register(document: runtime.document)
        try worlds.save()
      }
      if agents.document != priorAgents { try agents.save() }
      // Resolve every output row before committing. Fresh default-khoros
      // applications materialize from General -> World duplicates, whereas
      // trusted legacy applications may still use canonical template-source
      // records. The applied plan already carries the exact source identity
      // for both paths; looking up only the retired template-source shape
      // after commit could report failure after durable state had succeeded.
      let canonicalSources = try templateResult.plan.components.map { component in
        guard let sourceID = component.inventoryObjectID,
          let source = inventory.allInventoryObjects().first(where: { $0.id == sourceID })
        else {
          throw MikroKhorosError.runtime(
            "world_template.source_missing",
            "a canonical source disappeared before initialization commit"
          )
        }
        return (
          component: component.definition.key,
          source: source,
          status: templateResult.createdInventoryObjectIDs.contains(source.id)
            ? "created" : "existing"
        )
      }
      try transaction.commit()
      print("initialization:")
      print("  configuration: \(configurationExisted ? "existing" : "created")")
      print(
        "  inventory: \(templateResult.createdInventoryObjectIDs.isEmpty ? "existing" : "created")")
      print("  world: \(worldExisted ? "existing" : "created")")
      print(
        "  template: \(templateResult.runtime.deployedObjectIDs.isEmpty ? "existing" : (templateResult.runtime.repaired ? "repaired" : "created"))"
      )
      print("  agent: \(createdAgent == nil ? "skipped" : "created")")
      print("product_root: \(CLI.scalar(MikroKhorosPaths.root.path))")
      print("world_file: \(CLI.scalar(worldURL.path))")
      print("world:")
      print("  id: \(CLI.scalar(runtime.harness.world.hash))")
      print("  name: \(CLI.scalar(runtime.document.worldName))")
      print("inventory:")
      print("  object_sources:")
      for component in templateResult.plan.definition.components {
        let status =
          templateResult.installedPackages.contains(component.packageSource)
          ? "created" : "existing"
        print("    - component: \(CLI.scalar(component.key))")
        print("      name: \(CLI.scalar(component.inventoryName))")
        print("      status: \(status)")
      }
      print("  canonical_sources:")
      for canonical in canonicalSources {
        print("    - component: \(CLI.scalar(canonical.component))")
        print("      inventory_object_id: \(CLI.scalar(canonical.source.id))")
        print("      revision: \(canonical.source.revision)")
        print("      status: \(canonical.status)")
      }
      print("components:")
      for component in templateResult.runtime.application.components {
        let deployed = templateResult.runtime.deployedObjectIDs.contains(component.rootObjectID)
        let status =
          deployed
          ? (templateResult.runtime.repaired ? "repaired" : "created") : "existing"
        print("  - key: \(CLI.scalar(component.componentKey))")
        print("    object_id: \(CLI.scalar(component.rootObjectID))")
        print("    position: \(CLI.scalar(component.actualCoordinate.description))")
        print("    status: \(status)")
      }
      if let createdAgent {
        print("agent:")
        print("  status: created")
        print("  id: \(CLI.scalar(createdAgent.hash))")
        print("  position: \(CLI.scalar(MikroKhoros.Coordinate.origin.description))")
        print("  holding_1_eye_id: \(CLI.scalar(createdAgent.holdings[.one]!.hash))")
        print("  profile: null")
      } else {
        print("agent:")
        print("  status: skipped")
      }
    } catch let error {
      try rollbackInitialization(
        after: error,
        transaction: transaction,
        inventory: inventory,
        priorInventory: priorInventory,
        agents: agents,
        priorAgents: priorAgents,
        worlds: worlds,
        priorCatalog: priorCatalog
      )
    }
  }

  /// Restore every in-memory repository and then let the durable transaction
  /// restore the exact files it backed up.  Initialization has several
  /// preflight exits as well as an apply/commit path; all of them must preserve
  /// the original failure only when recovery actually succeeded.  A failed
  /// restore is a separate product-state failure and cannot be hidden behind
  /// the user-facing placement/configuration error.
  private static func rollbackInitialization(
    after operationError: Error,
    transaction: ProductStateTransaction,
    inventory: InventoryStore,
    priorInventory: InventoryDocument,
    agents: AgentStore,
    priorAgents: AgentStoreDocument,
    worlds: WorldCatalogStore,
    priorCatalog: WorldCatalogDocument
  ) throws -> Never {
    var recoveryErrors: [String] = []
    do {
      try inventory.restoreDocument(priorInventory, persist: false)
    } catch {
      recoveryErrors.append("inventory: \(error)")
    }
    do {
      try agents.restoreDocument(priorAgents, persist: false)
    } catch {
      recoveryErrors.append("agents: \(error)")
    }
    do {
      try worlds.restoreDocument(priorCatalog, persist: false)
    } catch {
      recoveryErrors.append("world catalog: \(error)")
    }
    do {
      try transaction.rollback()
    } catch {
      recoveryErrors.append("transaction: \(error)")
    }
    guard recoveryErrors.isEmpty else {
      throw MikroKhorosError.runtime(
        "product.transaction_recovery_required",
        "initialization failed and the product state could not be fully restored",
        details: [
          "operation_error": String(describing: operationError),
          "recovery_error": recoveryErrors.joined(separator: "; "),
        ],
        suggestions: [
          "run `khoros doctor` after restoring access to the affected product files"
        ]
      )
    }
    throw operationError
  }

  private static func confirmTemplateInventory(
    _ plan: WorldTemplatePlan,
    yes: Bool
  ) throws {
    guard plan.confirmationRequired, !yes else { return }
    guard isInteractiveInput else {
      throw MikroKhorosError.runtime(
        "world_template.confirmation_required",
        "template setup requires approval for the listed Inventory additions",
        suggestions: ["repeat the command with --yes"]
      )
    }
    print("\(plan.definition.id) requires these Inventory additions:")
    if !plan.packagesToInstall.isEmpty || !plan.packagesToReactivate.isEmpty {
      print("")
      print("  Object sources:")
      for source in plan.packagesToInstall + plan.packagesToReactivate {
        let component = plan.definition.components.first { $0.packageSource == source }
        let label = component.map(\.inventoryName) ?? "required object source"
        print("    - \(label)")
      }
    }
    if !plan.sourcesToCreate.isEmpty {
      print("")
      print("  Canonical sources:")
      for source in plan.sourcesToCreate { print("    - \(source)") }
    }
    guard
      try CommandRuntimeIO.readLine(
        prompt: "\nAdd these items to Inventory and continue? [y/N]: "
      )?.lowercased() == "y"
    else {
      throw MikroKhorosError.runtime("command.cancelled", "operation cancelled")
    }
  }

  private static func printWorldTemplateDefinition(_ definition: WorldTemplateDefinition) {
    print("template:")
    print("  id: \(CLI.scalar(definition.id))")
    print("  version: \(CLI.scalar(definition.version))")
    print("  name: \(CLI.scalar(definition.displayName))")
    print("  summary: \(CLI.scalar(definition.summary))")
    print("  components:")
    for component in definition.components {
      print("    - key: \(CLI.scalar(component.key))")
      print("      object_source: \(CLI.scalar(component.inventoryName))")
      print("      position: \(CLI.scalar(component.coordinate.description))")
      print(
        "      children: [\(component.ownedObjectKeys.map(CLI.scalar).joined(separator: ", "))]")
      print("      pickup_lock: \(component.pickupLockReason.map(CLI.scalar) ?? "null")")
    }
  }

  private static func printWorldTemplatePlan(_ plan: WorldTemplatePlan, dryRun: Bool) {
    print("template_plan:")
    print("  dry_run: \(dryRun)")
    print("  template: \(CLI.scalar(plan.definition.id))")
    print("  version: \(CLI.scalar(plan.definition.version))")
    print("  world_id: \(CLI.scalar(plan.worldID))")
    print("  confirmation_required: \(plan.confirmationRequired)")
    let sourcesToInstall = plan.packagesToInstall.compactMap { source in
      plan.definition.components.first { $0.packageSource == source }?.inventoryName
    }
    let sourcesToReactivate = plan.packagesToReactivate.compactMap { source in
      plan.definition.components.first { $0.packageSource == source }?.inventoryName
    }
    print(
      "  object_sources_to_install: [\(sourcesToInstall.map(CLI.scalar).joined(separator: ", "))]")
    print(
      "  object_sources_to_reactivate: [\(sourcesToReactivate.map(CLI.scalar).joined(separator: ", "))]"
    )
    print(
      "  canonical_sources_to_create: [\(plan.sourcesToCreate.map(CLI.scalar).joined(separator: ", "))]"
    )
    print("  components:")
    for component in plan.components {
      print("    - key: \(CLI.scalar(component.definition.key))")
      print("      status: \(component.requiresDeployment ? "missing" : "present")")
      print("      inventory_object_id: \(component.inventoryObjectID.map(CLI.scalar) ?? "null")")
      print("      object_id: \(component.existingObjectID.map(CLI.scalar) ?? "null")")
      print("      requested: \(CLI.scalar(component.definition.coordinate.description))")
      print("      actual: \(CLI.scalar(component.actualCoordinate.description))")
      print("      collision: \(component.collisionObjectID.map(CLI.scalar) ?? "null")")
    }
  }

  private static func printTemplateApplication(
    _ result: WorldTemplateApplyResult,
    runtime: WorldRuntime,
    worldStatus: String
  ) {
    print("world:")
    print("  id: \(CLI.scalar(runtime.harness.world.hash))")
    print("  name: \(CLI.scalar(runtime.document.worldName))")
    print(
      "  file: \(CLI.scalar((try? WorldStore.url(for: runtime.harness.world.hash).path) ?? ""))")
    print("  status: \(worldStatus)")
    print("template:")
    print("  id: \(CLI.scalar(result.runtime.application.templateID))")
    print("  version: \(CLI.scalar(result.runtime.application.templateVersion))")
    print("  application_id: \(CLI.scalar(result.runtime.application.id))")
    print(
      "  status: \(result.runtime.deployedObjectIDs.isEmpty ? "existing" : (result.runtime.repaired ? "repaired" : "applied"))"
    )
    print("components:")
    for component in result.runtime.application.components {
      print("  - key: \(CLI.scalar(component.componentKey))")
      print("    inventory_object_id: \(CLI.scalar(component.inventoryObjectID))")
      print("    deployment_id: \(CLI.scalar(component.deploymentID))")
      print("    object_id: \(CLI.scalar(component.rootObjectID))")
      print("    requested: \(CLI.scalar(component.requestedCoordinate.description))")
      print("    actual: \(CLI.scalar(component.actualCoordinate.description))")
    }
  }

  private static func printAdapters() async {
    let registry = AIAdapterRegistry.loadDefault()
    print("adapters:")
    for availability in await registry.diagnose() {
      let item = availability.definition
      print("  - id: \(CLI.scalar(item.id))")
      print("    name: \(CLI.scalar(item.name))")
      print("    category: \(item.category.rawValue)")
      print("    transport: \(item.transport.rawValue)")
      print("    status: \(availability.status.rawValue)")
      if let executable = availability.resolvedExecutable {
        print("    executable: \(CLI.scalar(executable))")
      }
      print("    version: \(availability.version.map(CLI.scalar) ?? "null")")
      print("    auth: \(availability.authStatus.rawValue)")
      print("    model_source: \(availability.modelSource.rawValue)")
      print("    models: \(CLI.scalar(availability.models.map(\.id).joined(separator: ",")))")
      let reasoning = Set(
        availability.models.flatMap(\.reasoningOptions)
          + (registry.localDefinition(id: item.id)?.reasoningOptions ?? [])
      ).sorted()
      let serviceTiers = Set(
        availability.models.flatMap(\.serviceTierOptions)
          + (registry.localDefinition(id: item.id)?.serviceTierOptions ?? [])
      ).sorted()
      print("    reasoning: \(CLI.scalar(reasoning.joined(separator: ",")))")
      print("    service_tiers: \(CLI.scalar(serviceTiers.joined(separator: ",")))")
      if !availability.diagnostics.isEmpty {
        print("    diagnostics: \(CLI.scalar(availability.diagnostics.joined(separator: "; ")))")
      }
    }
    if let diagnostic = registry.customConfigurationDiagnostic {
      print("custom_configuration: \(CLI.scalar(diagnostic))")
    }
  }

  private static func agentCommand(
    _ arguments: inout Arguments,
    runtime: WorldRuntime,
    agents: AgentStore,
    inventory: InventoryStore,
    worldURL: URL,
    worldQuery: String?,
    productLock: ProductStateLock?,
    layout: ProductLayout
  ) async throws {
    let operation = try arguments.require("agent operation")
    switch operation {
    case "create":
      let name = try arguments.require("agent name")
      let maximum = try arguments.value(for: "--max-actions").map {
        try CLI.integer($0, label: "maximum actions")
      }
      try arguments.requireEmpty()
      let source = try runApplicationMutation(
        .agentCreation,
        productLock: productLock,
        layout: layout,
        agents: agents
      ) {
        let source = try agents.create(
          name: name,
          maximumActionsPerResponse:
            maximum ?? runtime.configuration.agents.maximumActionsPerResponse
        )
        try agents.save()
        return source
      }
      print(CLI.userAgentSummary(source))
    case "list":
      try arguments.requireEmpty()
      let records = agents.allAgents()
      if records.isEmpty {
        print("agents: []")
        return
      }
      print("agents:")
      for source in records {
        let active = runtime.harness.findAgent(source.id)
        print("  - id: \(CLI.scalar(source.id))")
        print("    name: \(CLI.scalar(source.name))")
        print(
          "    world_id: \(source.worldAssignment.map { CLI.scalar($0.worldID) } ?? "null")"
        )
        print("    active_in_selected_world: \(active?.isInWorld == true)")
        print("    profile: \(source.profile.map { CLI.scalar($0.adapterID) } ?? "null")")
      }
    case "show":
      let source = try agents.resolve(arguments.require("agent id"))
      try arguments.requireEmpty()
      print(
        CLI.userAgentSummary(
          source,
          activeAgent: runtime.harness.findAgent(source.id),
          harness: runtime.harness
        )
      )
    case "configure":
      let query = try arguments.require("agent id")
      guard let value = try arguments.value(for: "--max-actions") else {
        throw MikroKhorosError.command("agent configure requires --max-actions")
      }
      let maximum = try CLI.integer(value, label: "maximum actions")
      try arguments.requireEmpty()
      let resolved = try agents.resolve(query)
      let source = try runApplicationMutation(
        .agentConfiguration(worldID: resolved.worldAssignment?.worldID),
        productLock: productLock,
        layout: layout,
        inventory: inventory,
        agents: agents
      ) {
        let source = try agents.setMaximumActions(maximum, for: query)
        if let agent = runtime.harness.findAgent(source.id) {
          try runtime.setMaximumActionsPerResponse(maximum, for: agent)
          try saveWorld(runtime)
        }
        try agents.save()
        return source
      }
      print(
        CLI.userAgentSummary(
          source,
          activeAgent: runtime.harness.findAgent(source.id),
          harness: runtime.harness
        )
      )
    case "add":
      let targetWorld = try requireWorldTarget(worldQuery, runtime: runtime)
      let source = try agents.resolve(arguments.require("agent id"))
      let coordinate = try arguments.value(for: "--at").map(CLI.coordinate) ?? .origin
      let autoAdapt = arguments.flag("--auto-adapt")
      try arguments.requireEmpty()
      if let assignment = source.worldAssignment, assignment.worldID != targetWorld {
        throw MikroKhorosError.runtime(
          "agent.world_conflict",
          "the agent is already assigned to another world",
          details: [
            "assigned_world": assignment.worldID,
            "requested_world": targetWorld,
          ],
          suggestions: ["select the assigned world or create another agent"]
        )
      }
      guard let productLock else {
        throw MikroKhorosError.runtime(
          "persistence.lock_not_held",
          "agent placement requires the product lock"
        )
      }
      let result = try WorldAgentPresenceService(layout: layout).addAgent(
        worldID: targetWorld,
        agentID: source.id,
        coordinate: coordinate,
        autoAdapt: autoAdapt,
        runtime: runtime,
        agents: agents,
        inventory: inventory,
        worldURL: worldURL,
        whileHolding: productLock
      )
      print("world: \(CLI.scalar(result.worldID))")
      print("agent: \(CLI.scalar(result.agentID))")
      print(
        "requested: \(CLI.scalar(MikroKhoros.Coordinate(x: result.requested.x, y: result.requested.y).description))"
      )
      print(
        "actual: \(CLI.scalar(MikroKhoros.Coordinate(x: result.actual.x, y: result.actual.y).description))"
      )
      print("adapted: \(result.adapted)")
      try await handleReadyAgents(
        runtime: runtime,
        inventory: inventory,
        worldURL: worldURL,
        productLock: productLock,
        layout: layout
      )
    case "remove":
      let targetWorld = try requireWorldTarget(worldQuery, runtime: runtime)
      let source = try agents.resolve(arguments.require("agent id"))
      try arguments.requireEmpty()
      guard source.worldAssignment?.worldID == targetWorld else {
        throw MikroKhorosError.runtime(
          "agent.world_mismatch",
          "the agent is not assigned to the requested world",
          details: ["requested_world": targetWorld]
        )
      }
      let agent = try runtime.harness.resolveAgent(source.id)
      try runApplicationMutation(
        .agentRemoval(worldID: targetWorld),
        productLock: productLock,
        layout: layout,
        inventory: inventory,
        agents: agents
      ) {
        try runtime.removeAgent(agent)
        try saveWorld(runtime)
      }
      print("world: \(CLI.scalar(targetWorld))")
      print("removed_from_world: \(CLI.scalar(agent.hash))")
      try await handleReadyAgents(
        runtime: runtime,
        inventory: inventory,
        worldURL: worldURL,
        productLock: productLock,
        layout: layout
      )
    case "profile":
      try await profileCommand(
        &arguments,
        runtime: runtime,
        agents: agents,
        inventory: inventory,
        worldURL: worldURL,
        productLock: productLock,
        layout: layout
      )
    case "retry":
      let agent = try runtime.harness.resolveAgent(arguments.require("agent id"))
      try arguments.requireEmpty()
      let outcome = try await runApplicationMutation(
        .worldRuntime(worldID: runtime.harness.world.hash),
        productLock: productLock,
        layout: layout,
        inventory: inventory
      ) {
        try await persistPendingRequest(runtime: runtime, agent: agent)
      }
      if let requestError = outcome.failure { throw requestError }
      if let turn = outcome.turn {
        print(turn.text)
      } else {
        print("events: []")
        print("status: no_unread_notification")
      }
    default:
      throw MikroKhorosError.command("unknown agent operation '\(operation)'")
    }
  }

  private static func profileCommand(
    _ arguments: inout Arguments,
    runtime: WorldRuntime,
    agents: AgentStore,
    inventory: InventoryStore,
    worldURL: URL,
    productLock: ProductStateLock?,
    layout: ProductLayout
  ) async throws {
    let operation = try arguments.require("profile operation")
    let source = try agents.resolve(arguments.require("agent id"))
    let agent = runtime.harness.findAgent(source.id)
    if let assignment = source.worldAssignment, agent == nil {
      throw MikroKhorosError.runtime(
        "agent.world_mismatch",
        "the assigned agent is not present in its world",
        details: ["assigned_world": assignment.worldID],
        suggestions: ["run `khoros world show \(assignment.worldID)` to inspect that world"]
      )
    }
    switch operation {
    case "set":
      guard let adapterID = try arguments.value(for: "--adapter") else {
        throw MikroKhorosError.command("profile set requires --adapter")
      }
      let registry = AIAdapterRegistry.loadDefault()
      guard let definition = registry.definition(id: adapterID) else {
        throw MikroKhorosError.profile("unknown AI adapter id")
      }
      let model = try arguments.value(for: "--model") ?? "default"
      let name = try arguments.value(for: "--name") ?? "\(definition.name) profile"
      let suppliedEndpoint = try arguments.value(for: "--endpoint")
      let suppliedCredential = try arguments.value(for: "--credential-env")
      let temperature = try arguments.value(for: "--temperature").map {
        guard let value = Double($0) else {
          throw MikroKhorosError.command("temperature must be a number")
        }
        return value
      }
      let maximum = try arguments.value(for: "--max-output-tokens").map {
        try CLI.integer($0, label: "maximum output tokens")
      }
      let reasoning = try arguments.value(for: "--reasoning")
      let serviceTier = try arguments.value(for: "--service-tier")
      let requestedWorkingDirectory = try arguments.value(for: "--working-directory")
      try arguments.requireEmpty()

      if definition.category == .localCLI {
        guard suppliedEndpoint == nil, suppliedCredential == nil,
          temperature == nil, maximum == nil
        else {
          throw MikroKhorosError.profile(
            "local CLI adapters do not accept endpoint, credential, temperature, or output-token options"
          )
        }
      } else {
        guard requestedWorkingDirectory == nil else {
          throw MikroKhorosError.profile(
            "working directory is supported only by local CLI adapters"
          )
        }
        guard serviceTier == nil || definition.supportsServiceTier else {
          throw MikroKhorosError.profile("service tier is not supported by this adapter")
        }
        guard temperature == nil || definition.supportsTemperature else {
          throw MikroKhorosError.profile("temperature is not supported by this adapter")
        }
        guard maximum == nil || definition.supportsMaximumOutputTokens else {
          throw MikroKhorosError.profile(
            "maximum output tokens are not supported by this adapter"
          )
        }
        guard reasoning == nil || definition.supportsReasoning else {
          throw MikroKhorosError.profile("reasoning effort is not supported by this adapter")
        }
      }
      let workingDirectory: String?
      if let requestedWorkingDirectory {
        #if os(Windows)
          let normalized = requestedWorkingDirectory.replacingOccurrences(of: "/", with: "\\")
          let characters = Array(normalized)
          let isAbsolute =
            normalized.hasPrefix("\\\\")
            || (characters.count >= 3 && characters[0].isLetter
              && characters[1] == ":" && characters[2] == "\\")
        #else
          let isAbsolute = requestedWorkingDirectory.hasPrefix("/")
        #endif
        guard isAbsolute else {
          throw MikroKhorosError.profile(
            "working directory must be an existing absolute directory"
          )
        }
        let candidate = URL(fileURLWithPath: requestedWorkingDirectory, isDirectory: true)
          .resolvingSymlinksInPath().standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory),
          isDirectory.boolValue
        else {
          throw MikroKhorosError.profile(
            "working directory must be an existing absolute directory"
          )
        }
        workingDirectory = candidate.path
      } else {
        workingDirectory = nil
      }
      let profile = try AIProfile(
        name: name,
        adapterID: adapterID,
        transport: definition.transport,
        model: model,
        endpoint: suppliedEndpoint ?? definition.defaultEndpoint,
        credentialEnvironmentVariable:
          suppliedCredential ?? definition.defaultCredentialEnvironmentVariable,
        temperature: temperature,
        maximumOutputTokens: maximum,
        reasoningEffort: reasoning,
        serviceTier: serviceTier,
        workingDirectory: workingDirectory
      )
      _ = try runApplicationMutation(
        .agentProfile(worldID: source.worldAssignment?.worldID),
        productLock: productLock,
        layout: layout,
        inventory: inventory,
        agents: agents
      ) {
        let updated = try agents.setProfile(profile, for: source.id)
        if let agent {
          try runtime.attachProfile(profile, to: agent)
          try saveWorld(runtime)
        }
        try agents.save()
        return updated
      }
      print("profile: \(CLI.scalar(profile.id))")
      print("adapter: \(CLI.scalar(profile.adapterID))")
      print("latest_unread_queued: \(agent.map { !$0.pendingBroadcasts.isEmpty } ?? false)")
      if let agent, agent.isInWorld, !agent.pendingBroadcasts.isEmpty {
        let outcome = try await runApplicationMutation(
          .worldRuntime(worldID: runtime.harness.world.hash),
          productLock: productLock,
          layout: layout,
          inventory: inventory,
          operation: { try await persistPendingRequest(runtime: runtime, agent: agent) }
        )
        if let requestError = outcome.failure { throw requestError }
        if let turn = outcome.turn { print(turn.text) }
      }
    case "clear":
      try arguments.requireEmpty()
      _ = try runApplicationMutation(
        .agentProfile(worldID: source.worldAssignment?.worldID),
        productLock: productLock,
        layout: layout,
        inventory: inventory,
        agents: agents
      ) {
        let updated = try agents.setProfile(nil, for: source.id)
        if let agent {
          try runtime.detachProfile(from: agent)
          try saveWorld(runtime)
        }
        try agents.save()
        return updated
      }
      print("profile: null")
    default:
      throw MikroKhorosError.command("profile operation must be set or clear")
    }
  }

  private static func shellCommand(
    _ arguments: inout Arguments,
    runtime: WorldRuntime,
    inventory: InventoryStore,
    worldURL: URL,
    productLock: ProductStateLock?,
    layout: ProductLayout,
    presentation: PresentationEnvironment
  ) throws {
    let agent = try runtime.harness.resolveAgent(arguments.require("agent id"))
    var actions: [String] = []
    while let action = try arguments.value(for: "--action") { actions.append(action) }
    try arguments.requireEmpty()
    var reportedFailure = false
    try runApplicationMutation(
      .worldRuntime(worldID: runtime.harness.world.hash),
      productLock: productLock,
      layout: layout,
      inventory: inventory
    ) {
      if !actions.isEmpty {
        let turn = try runtime.run(actions.joined(separator: "\n"), for: agent)
        try saveWorld(runtime)
        print(turn.text)
        reportedFailure = turn.status == .error
        return
      }
      if CommandRuntimeIO.active === StandardCommandIO.shared {
        try InteractiveAgentShell.run(
          agent: agent,
          runtime: runtime,
          worldURL: worldURL,
          color: presentation.colorEnabled
        )
        return
      }
      print("Enter raw in-world actions. Use :quit to close the human shell.")
      while let action = try CommandRuntimeIO.readLine() {
        if action == ":quit" || action == ":exit" { break }
        let turn = try runtime.run(action, for: agent)
        try saveWorld(runtime)
        print(turn.text)
      }
    }
    if reportedFailure { throw CommandReportedFailure() }
  }

  private static func libraryCommand(
    _ arguments: inout Arguments,
    runtime: WorldRuntime,
    worldURL: URL,
    productLock: ProductStateLock?,
    layout: ProductLayout
  ) async throws {
    let operation = try arguments.require("library operation")
    switch operation {
    case "fetch":
      let source = try arguments.require("document URL")
      let requestedTitle = try arguments.value(for: "--title")
      try arguments.requireEmpty()
      let fetched = try await LibraryDocumentFetcher.fetch(
        source,
        maximumBytes: runtime.configuration.runtime.maximumProviderResponseBytes
      )
      let document = try runApplicationMutation(
        .library(worldID: runtime.harness.world.hash),
        productLock: productLock,
        layout: layout,
        inventory: runtime.inventory
      ) {
        let document = try runtime.addLibraryDocument(
          title: requestedTitle ?? fetched.title,
          sourceURL: fetched.sourceURL,
          content: fetched.content
        )
        try saveWorld(runtime)
        return document
      }
      print("document:")
      print("  id: \(CLI.scalar(document.hash))")
      print("  title: \(CLI.scalar(document.title))")
      print("  source: \(CLI.scalar(document.sourceURL))")
      print("  characters: \(document.content.count)")
      print("  position: \(CLI.scalar(document.coordinate?.description ?? "unknown"))")
      try await handleReadyAgents(
        runtime: runtime,
        inventory: runtime.inventory,
        worldURL: worldURL,
        productLock: productLock,
        layout: layout
      )
    case "list":
      try arguments.requireEmpty()
      if runtime.libraryDocuments.isEmpty {
        print("documents: []")
      } else {
        print("documents:")
        for document in runtime.libraryDocuments {
          print("  - id: \(CLI.scalar(document.hash))")
          print("    title: \(CLI.scalar(document.title))")
          print("    source: \(CLI.scalar(document.sourceURL))")
          print("    characters: \(document.content.count)")
        }
      }
    default:
      throw MikroKhorosError.command("library operation must be fetch or list")
    }
  }

  private static func inventoryCommand(
    _ arguments: inout Arguments,
    inventory: InventoryStore,
    runtime: WorldRuntime,
    worldURL: URL,
    worldFilter: String?,
    worlds: WorldCatalogStore,
    treasuryAuthority: TreasuryAuthorityState,
    productLock: ProductStateLock?,
    layout: ProductLayout
  ) async throws {
    let operation = try arguments.require("inventory operation")
    switch operation {
    case "install":
      let source = try arguments.require("object source")
      try arguments.requireEmpty()
      guard let productLock else {
        throw MikroKhorosError.runtime(
          "persistence.lock_not_held",
          "Inventory source installation requires the product lock"
        )
      }
      let result = try await InventoryInstallApplicationService(
        layout: ProductLayout(canonicalRoot: MikroKhorosPaths.root)
      ).install(
        InventorySourceInstallationRequest(
          source: source,
          acquisitionPolicy: ObjectPackageAcquisitionContext.policy
        ),
        inventory: inventory,
        whileHolding: productLock
      )
      print("object:")
      print("  source: \(CLI.scalar(source))")
      print("  status: added")
      print(
        "  inventory_object_id: \(result.inventoryObject.map { CLI.scalar($0.id) } ?? "null")"
      )
    case "package":
      try inventoryPackageCommand(&arguments, inventory: inventory)
    case "folder":
      try inventoryFolderCommand(&arguments, inventory: inventory)
    case "create":
      let packageID = try arguments.require("package id")
      let version = try arguments.value(for: "--version")
      let name = try arguments.value(for: "--name")
      try arguments.requireEmpty()
      let object = try inventory.create(packageID: packageID, version: version, name: name)
      try printInventoryObject(object, inventory: inventory)
    case "move":
      try await inventoryScopeMoveCommand(
        &arguments,
        inventory: inventory,
        runtime: runtime,
        worlds: worlds
      )
    case "duplicate", "fork":
      let object = try inventory.resolve(arguments.require("Inventory object id"))
      let name = try arguments.value(for: "--name")
      try arguments.requireEmpty()
      guard worldFilter != nil else {
        throw MikroKhorosError.runtime(
          "inventory.fork_world_required",
          "duplicating an Inventory source requires an explicit --world id",
          details: ["selected_world": runtime.harness.world.hash],
          suggestions: ["repeat the command with --world \(runtime.harness.world.hash)"]
        )
      }
      let fork = try runApplicationMutation(
        .inventoryDuplicate,
        productLock: productLock,
        layout: layout,
        inventory: inventory
      ) {
        try inventory.fork(
          id: object.id,
          worldID: runtime.harness.world.hash,
          name: name
        )
      }
      try printInventoryObject(fork, inventory: inventory)
    case "list":
      let includeDeleted = arguments.flag("--all")
      try arguments.requireEmpty()
      let objects = inventory.humanInventoryObjects(includeDeleted: includeDeleted).filter {
        object in
        worldFilter == nil || object.worldBinding?.worldID == runtime.harness.world.hash
      }
      if objects.isEmpty {
        print("inventory_objects: []")
      } else {
        print("inventory_objects:")
        for object in objects {
          let readiness = try inventory.readiness(of: object)
          print("  - id: \(CLI.scalar(object.id))")
          print("    name: \(CLI.scalar(object.name))")
          print("    revision: \(object.revision)")
          print("    world: \(object.worldBinding.map { CLI.scalar($0.worldID) } ?? "null")")
          print("    ready: \(readiness.ready)")
          print("    deleted: \(object.deleted)")
        }
      }
    case "show":
      let object = try inventory.resolve(
        arguments.require("Inventory object id"),
        includeDeleted: true
      )
      try arguments.requireEmpty()
      try printInventoryObject(object, inventory: inventory)
    case "interface":
      let object = try inventory.resolve(arguments.require("Inventory object id"))
      try arguments.requireEmpty()
      print(
        try JSONOutput.render(
          CLI.humanObjectProjection(runtime.managementInterface(for: object.id))
        )
      )
    case "configure":
      try inventoryConfigureCommand(
        &arguments,
        inventory: inventory,
        runtime: runtime,
        productLock: productLock,
        layout: layout
      )
    case "secret":
      try inventorySecretCommand(
        &arguments,
        inventory: inventory,
        runtime: runtime,
        productLock: productLock,
        layout: layout
      )
    case "capability":
      try inventoryCapabilityCommand(
        &arguments,
        inventory: inventory,
        runtime: runtime,
        productLock: productLock,
        layout: layout
      )
    case "delete":
      let object = try inventory.resolve(arguments.require("Inventory object id"))
      let yes = arguments.flag("--yes")
      try arguments.requireEmpty()
      guard
        !runtime.restockRules.values.contains(where: {
          $0.inventoryObjectID == object.id
        })
      else {
        throw MikroKhorosError.runtime(
          "inventory.object_has_restock_rules",
          "restock rules in the selected world still reference this Inventory object",
          suggestions: ["delete the dependent restock rules first"]
        )
      }
      try requireConfirmation(
        yes: yes,
        question: "Delete Inventory object \(object.id)?"
      )
      let deleted = try runApplicationMutation(
        .inventoryDelete(existingCredentialHandles: existingCredentialHandles(in: layout)),
        productLock: productLock,
        layout: layout,
        inventory: inventory
      ) {
        try inventory.delete(id: object.id)
      }
      print("deleted_inventory_object: \(CLI.scalar(deleted.id))")
      print("world_copies_changed: false")
    case "action":
      try inventoryActionCommand(
        &arguments,
        inventory: inventory,
        productLock: productLock,
        layout: layout
      )
    case "view":
      try inventoryViewCommand(
        &arguments,
        inventory: inventory,
        runtime: runtime
      )
    case "deploy":
      let source = try inventory.resolve(arguments.require("Inventory object id"))
      let coordinate = try arguments.value(for: "--at").map(CLI.coordinate) ?? .origin
      let destinationQuery = try arguments.value(for: "--to") ?? "world"
      let autoAdapt = arguments.flag("--auto-adapt")
      try arguments.requireEmpty()

      // A root-World install is the same Add-object use case as an empty-cell
      // click.  Route it through the application boundary so General source
      // auto-duplicate, exact World-source reuse, Inventory persistence, and
      // World persistence are one transaction.  The runner deliberately
      // releases its startup lock before entering this service (see the
      // dispatch gate above); otherwise the service would wait on itself.
      if isWorldRootDestination(destinationQuery, runtime: runtime) {
        let service = try WorldCellMutationService(
          inventory: inventory,
          root: MikroKhorosPaths.root,
          configuration: runtime.configuration,
          transactionBoundary: ProductApplicationTransactionCoordinator(
            layout: layout
          )
        )
        let deployment = try service.add(
          sourceID: source.id,
          worldID: runtime.harness.world.hash,
          at: coordinate,
          autoAdapt: autoAdapt
        )
        let installedSource = try inventory.resolve(
          deployment.snapshot.lineage.inventoryObjectID
        )
        printDeployment(
          deployment,
          source: installedSource,
          worldID: runtime.harness.world.hash
        )
        break
      }

      // Container/local-space placement remains a compatibility path.  It
      // still uses the runner's lock and transaction; it is intentionally not
      // represented as a World-cell Add operation.
      let deployment = try runApplicationMutation(
        .crossStoreWorld(
          worldID: runtime.harness.world.hash,
          includesCatalog: false,
          includesAgents: false,
          includesInventory: true
        ),
        productLock: productLock,
        layout: layout,
        inventory: inventory
      ) {
        let deployment = try runtime.deployInventoryObject(
          source.id,
          to: destinationQuery,
          at: coordinate,
          autoAdapt: autoAdapt
        )
        // A General selection can create a World-specific source as part of
        // this operation. Persist Inventory and World under one recoverable
        // transaction so neither side can survive alone after a failure.
        try inventory.save(garbageCollectCredentials: false)
        try saveWorld(runtime)
        return deployment
      }
      let installedSource = try inventory.resolve(
        deployment.snapshot.lineage.inventoryObjectID
      )
      printDeployment(
        deployment,
        source: installedSource,
        worldID: runtime.harness.world.hash
      )
    case "copies":
      try inventoryCopiesCommand(
        &arguments,
        inventory: inventory,
        runtime: runtime,
        worldURL: worldURL,
        productLock: productLock,
        layout: layout
      )
    case "listen":
      try inventoryListenCommand(
        &arguments,
        inventory: inventory,
        runtime: runtime,
        worldURL: worldURL,
        productLock: productLock,
        layout: layout
      )
    case "reports":
      try await worldNotificationsCommand(
        &arguments,
        inventory: inventory,
        runtime: runtime,
        worldURL: worldURL,
        treasuryAuthority: treasuryAuthority
      )
    case "notifications":
      // The executor removes the first command token before dispatch, and
      // `inventoryCommand` has already consumed the canonical `notifications`
      // route token here.  The remaining arguments are the operation and its
      // fields.  `inventory reports ...` remains a parser compatibility alias
      // and enters the `reports` case above.
      try await worldNotificationsCommand(
        &arguments,
        inventory: inventory,
        runtime: runtime,
        worldURL: worldURL,
        treasuryAuthority: treasuryAuthority
      )
    case "restock":
      try inventoryRestockCommand(
        &arguments,
        inventory: inventory,
        runtime: runtime,
        worldURL: worldURL,
        productLock: productLock,
        layout: layout
      )
    default:
      throw MikroKhorosError.command("unknown inventory operation '\(operation)'")
    }
  }

  /// Runs the product-level Inventory scope move. The command deliberately
  /// delegates all durable mutation to ``InventoryScopeMoveService`` so the
  /// Inventory document and every affected World document share one
  /// transaction and one replayable cleanup path.
  private static func inventoryScopeMoveCommand(
    _ arguments: inout Arguments,
    inventory: InventoryStore,
    runtime: WorldRuntime,
    worlds: WorldCatalogStore
  ) async throws {
    let objectID = try arguments.require("Inventory object id")
    guard let destinationQuery = try arguments.value(for: "--to") else {
      throw MikroKhorosError.command(
        "inventory move requires --to general|<world>"
      )
    }
    let confirmFirst = arguments.flag("--confirm-first")
    let confirmSecond = arguments.flag("--confirm-second")
    try arguments.requireEmpty()

    let destination = try resolveInventoryMoveScope(
      destinationQuery,
      worlds: worlds
    )
    let service = try InventoryScopeMoveService(
      inventory: inventory,
      root: MikroKhorosPaths.root,
      configuration: runtime.configuration,
      transactionBoundary: ProductApplicationTransactionCoordinator(
        layout: ProductLayout(canonicalRoot: MikroKhorosPaths.root)
      )
    )
    let preview = try service.preview(id: objectID, to: destination)
    printInventoryScopeMovePreview(preview, worlds: worlds)

    guard preview.plan.from != preview.plan.to else {
      // The service still validates the source and destination, but no
      // confirmation or mutation is needed when the requested scope is the
      // current one.
      print("status: unchanged")
      return
    }

    if !preview.requiresConfirmation {
      let result = try service.move(id: objectID, to: destination)
      printInventoryScopeMoveResult(result, destination: destination, worlds: worlds)
      return
    }

    guard isInteractiveInput || (confirmFirst && confirmSecond) else {
      throw MikroKhorosError.runtime(
        "inventory.move_confirmation_required",
        "non-interactive scope moves that remove dependent World duplicates require both --confirm-first and --confirm-second",
        details: [
          "required_flags": "--confirm-first --confirm-second",
          "dependent_duplicates": String(preview.dependentForkIDs.count),
          "affected_worlds": String(preview.affectedWorldIDs.count),
          "concrete_world_objects": String(preview.concreteObjectIDs.count),
        ],
        suggestions: [
          "repeat with --confirm-first --confirm-second; the service still enforces the five-second delay"
        ]
      )
    }

    let challenge = try service.beginMove(id: objectID, to: destination)
    do {
      if isInteractiveInput {
        guard
          try askInventoryMoveConfirmation(
            "Remove \(challenge.preview.dependentForkIDs.count) dependent World duplicate(s) and continue"
          )
        else {
          service.cancelConfirmation(token: challenge.token)
          throw MikroKhorosError.runtime(
            "command.cancelled",
            "Inventory scope move cancelled"
          )
        }
      }

      _ = try service.confirmFirst(token: challenge.token)
      print("first_confirmation: accepted")
      print(
        "second_confirmation: locked (about \(challenge.secondsUntilUnlocked(at: Date())) seconds)"
      )
      try await waitForInventoryMoveUnlock(challenge)
      print("second_confirmation: unlocked")

      if isInteractiveInput {
        guard
          try askInventoryMoveConfirmation(
            "Confirm permanently removing the dependent World duplicates"
          )
        else {
          service.cancelConfirmation(token: challenge.token)
          throw MikroKhorosError.runtime(
            "command.cancelled",
            "Inventory scope move cancelled"
          )
        }
      }

      let result = try service.confirmSecond(token: challenge.token)
      printInventoryScopeMoveResult(result, destination: destination, worlds: worlds)
    } catch {
      // confirmSecond consumes the challenge when it starts the commit; the
      // cancellation call is harmless in that case and closes the challenge
      // for every earlier failure path.
      service.cancelConfirmation(token: challenge.token)
      throw error
    }
  }

  private static func resolveInventoryMoveScope(
    _ query: String,
    worlds: WorldCatalogStore
  ) throws -> InventoryObjectScope {
    if query.caseInsensitiveCompare("general") == .orderedSame {
      return .general
    }
    return .world(try worlds.resolve(query).id)
  }

  private static func inventoryScopeLabel(
    _ scope: InventoryObjectScope,
    worlds: WorldCatalogStore
  ) -> String {
    switch scope {
    case .general:
      return "General"
    case .world(let worldID):
      guard let world = worlds.document.worlds.first(where: { $0.id == worldID }) else {
        return worldID
      }
      return "\(world.name) (\(world.id))"
    }
  }

  private static func printInventoryScopeMovePreview(
    _ preview: InventoryScopeMovePreview,
    worlds: WorldCatalogStore
  ) {
    print("inventory_move_preview:")
    print("  object_id: \(CLI.scalar(preview.plan.objectID))")
    print("  from: \(CLI.scalar(inventoryScopeLabel(preview.plan.from, worlds: worlds)))")
    print("  to: \(CLI.scalar(inventoryScopeLabel(preview.plan.to, worlds: worlds)))")
    print("  dependent_duplicates: \(preview.dependentForkIDs.count)")
    print("  affected_worlds: \(preview.affectedWorldIDs.count)")
    print("  concrete_world_objects: \(preview.concreteObjectIDs.count)")
    print("  requires_two_confirmations: \(preview.requiresConfirmation)")
    if !preview.dependentForkIDs.isEmpty {
      print("  duplicate_ids:")
      for id in preview.dependentForkIDs {
        print("    - \(CLI.scalar(id))")
      }
    }
    if !preview.affectedWorldIDs.isEmpty {
      print("  affected_world_ids:")
      for id in preview.affectedWorldIDs {
        print("    - \(CLI.scalar(id))")
      }
    }
  }

  private static func printInventoryScopeMoveResult(
    _ result: InventoryScopeMoveResult,
    destination: InventoryObjectScope,
    worlds: WorldCatalogStore
  ) {
    print("inventory_move:")
    print("  object_id: \(CLI.scalar(result.movedObject.id))")
    print("  destination: \(CLI.scalar(inventoryScopeLabel(destination, worlds: worlds)))")
    print("  status: moved")
    print("  deleted_duplicates: \(result.deletedForkIDs.count)")
    print("  cleaned_worlds: \(result.cleanedWorldIDs.count)")
  }

  private static func askInventoryMoveConfirmation(_ question: String) throws -> Bool {
    guard isInteractiveInput else { return false }
    guard let answer = try CommandRuntimeIO.readLine(prompt: "\(question) [y/N]: ") else {
      return false
    }
    switch answer.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "y", "yes": return true
    default: return false
    }
  }

  private static func waitForInventoryMoveUnlock(
    _ challenge: InventoryScopeMoveChallenge
  ) async throws {
    while true {
      let remaining = challenge.unlocksAt.timeIntervalSince(Date())
      guard remaining > 0 else { return }
      let milliseconds = min(1_000, max(1, Int(ceil(remaining * 1_000))))
      try await Task.sleep(for: .milliseconds(milliseconds))
    }
  }

  private static func inventoryPackageCommand(
    _ arguments: inout Arguments,
    inventory: InventoryStore
  ) throws {
    switch try arguments.require("package operation") {
    case "available":
      try arguments.requireEmpty()
      print("packages:")
      for package in FirstPartyPackageCatalog.available {
        print("  - id: \(CLI.scalar(package.id))")
        print("    version: \(CLI.scalar(package.version))")
        print("    runtime: \(package.runtime.rawValue)")
        print(
          "    source: \(CLI.scalar("builtin:\(package.id.replacingOccurrences(of: "org.mikrokhoros.", with: ""))"))"
        )
      }
    case "list":
      try arguments.requireEmpty()
      if inventory.installedPackages.isEmpty {
        print("packages: []")
      } else {
        print("packages:")
        for package in inventory.installedPackages {
          print("  - id: \(CLI.scalar(package.manifest.id))")
          print("    version: \(CLI.scalar(package.manifest.version))")
          print("    runtime: \(package.manifest.runtime.rawValue)")
          print("    available: true")
        }
      }
    case "show":
      let id = try arguments.require("package id")
      let version = try arguments.value(for: "--version")
      try arguments.requireEmpty()
      print(try JSONOutput.render(inventory.package(id: id, version: version).manifest))
    case "remove":
      let id = try arguments.require("package id")
      let version = try arguments.value(for: "--version")
      let yes = arguments.flag("--yes")
      try arguments.requireEmpty()
      try requireConfirmation(
        yes: yes,
        question: "Remove package \(id)\(version.map { "@\($0)" } ?? "") from the catalog?"
      )
      try inventory.removePackage(id: id, version: version)
      print("removed_package: \(CLI.scalar(id))")
      print("version: \(version.map(CLI.scalar) ?? "selected")")
      print("existing_objects_changed: false")
    default:
      throw MikroKhorosError.command("package operation must be available, list, show, or remove")
    }
  }

  private static func inventoryFolderCommand(
    _ arguments: inout Arguments,
    inventory: InventoryStore
  ) throws {
    switch try arguments.require("folder operation") {
    case "create":
      let folder = try inventory.createFolder(path: arguments.require("folder path"))
      try arguments.requireEmpty()
      printInventoryFolder(folder, inventory: inventory)
    case "list":
      let query = arguments.values.first.map { $0.hasPrefix("--") ? nil : $0 } ?? nil
      if query != nil { _ = arguments.pop() }
      let folder = try inventory.resolveFolder(query ?? "/")
      let recursive = arguments.flag("--recursive")
      try arguments.requireEmpty()
      print("folder: \(CLI.scalar(inventory.folderPath(for: folder.id)))")
      let folders = inventory.childFolders(of: folder.id, recursive: recursive)
      let objects = inventory.inventoryObjects(inFolder: folder.id, recursive: recursive)
      if folders.isEmpty {
        print("folders: []")
      } else {
        print("folders:")
        for child in folders {
          print("  - id: \(CLI.scalar(child.id))")
          print("    path: \(CLI.scalar(inventory.folderPath(for: child.id)))")
        }
      }
      if objects.isEmpty {
        print("inventory_objects: []")
      } else {
        print("inventory_objects:")
        for object in objects {
          print("  - id: \(CLI.scalar(object.id))")
          print("    name: \(CLI.scalar(object.name))")
        }
      }
    case "show":
      let folder = try inventory.resolveFolder(arguments.require("folder"))
      try arguments.requireEmpty()
      printInventoryFolder(folder, inventory: inventory)
    case "rename":
      let folder = try arguments.require("folder")
      let name = try arguments.require("folder name")
      try arguments.requireEmpty()
      printInventoryFolder(try inventory.renameFolder(folder, to: name), inventory: inventory)
    case "move":
      let folder = try arguments.require("folder")
      guard let parent = try arguments.value(for: "--to") else {
        throw MikroKhorosError.command("inventory folder move requires --to")
      }
      try arguments.requireEmpty()
      printInventoryFolder(try inventory.moveFolder(folder, to: parent), inventory: inventory)
    case "delete":
      let folder = try inventory.resolveFolder(arguments.require("folder"))
      let yes = arguments.flag("--yes")
      try arguments.requireEmpty()
      try requireConfirmation(yes: yes, question: "Delete Inventory folder \(folder.id)?")
      _ = try inventory.deleteFolder(folder.id)
      print("deleted_folder: \(CLI.scalar(folder.id))")
    default:
      throw MikroKhorosError.command(
        "folder operation must be create, list, show, rename, move, or delete")
    }
  }

  private static func printInventoryFolder(
    _ folder: InventoryFolderRecord,
    inventory: InventoryStore
  ) {
    print("folder:")
    print("  id: \(CLI.scalar(folder.id))")
    print("  path: \(CLI.scalar(inventory.folderPath(for: folder.id)))")
    print("  parent_id: \(folder.parentID.map(CLI.scalar) ?? "null")")
    print("  child_folders: \(inventory.childFolders(of: folder.id).count)")
    print("  inventory_objects: \(inventory.inventoryObjects(inFolder: folder.id).count)")
    print("  created_at: \(CLI.scalar(ISO8601DateFormatter().string(from: folder.createdAt)))")
    print("  updated_at: \(CLI.scalar(ISO8601DateFormatter().string(from: folder.updatedAt)))")
  }

  private static func inventoryConfigureCommand(
    _ arguments: inout Arguments,
    inventory: InventoryStore,
    runtime: WorldRuntime,
    productLock: ProductStateLock?,
    layout: ProductLayout
  ) throws {
    let object = try inventory.resolve(arguments.require("Inventory object id"))
    let assignments = try arguments.repeatedValues(for: "--set")
    let unsets = Set(try arguments.repeatedValues(for: "--unset"))
    try arguments.requireEmpty()
    if assignments.isEmpty, unsets.isEmpty {
      // The guided form can legitimately keep every persisted value. Treat
      // that submission as a read-only confirmation of the current object
      // instead of turning the first autocomplete choice into an error.
      try printInventoryObject(object, inventory: inventory)
      return
    }
    let package = try inventory.package(contentHash: object.packageHash)
    var values: [String: JSONValue] = [:]
    for assignment in assignments {
      let (fieldID, raw) = try splitAssignment(assignment)
      guard let field = package.manifest.management.fields.first(where: { $0.id == fieldID }) else {
        throw MikroKhorosError.runtime(
          "inventory.field_unknown",
          "the configuration field is not declared by this package",
          details: ["field": fieldID]
        )
      }
      values[fieldID] = try managementValue(raw, field: field)
    }
    let updated = try runApplicationMutation(
      .inventoryConfiguration,
      productLock: productLock,
      layout: layout,
      inventory: inventory
    ) {
      try inventory.configure(id: object.id, setting: values, unsetting: unsets)
    }
    try printInventoryObject(updated, inventory: inventory)
  }

  private static func inventorySecretCommand(
    _ arguments: inout Arguments,
    inventory: InventoryStore,
    runtime: WorldRuntime,
    productLock: ProductStateLock?,
    layout: ProductLayout
  ) throws {
    let operation = try arguments.require("secret operation")
    let object = try inventory.resolve(arguments.require("Inventory object id"))
    let field = try arguments.require("secret field")
    switch operation {
    case "set":
      let fromStdin = arguments.flag("--stdin")
      let environmentName = try arguments.value(for: "--from-env")
      guard !(fromStdin && environmentName != nil) else {
        throw MikroKhorosError.command("choose --stdin or --from-env, not both")
      }
      try arguments.requireEmpty()
      let data: Data
      if fromStdin {
        data = trimmedSecretData(try CommandRuntimeIO.active.readStandardInputToEnd())
      } else if let environmentName {
        guard let value = ProcessInfo.processInfo.environment[environmentName] else {
          throw MikroKhorosError.runtime(
            "inventory.secret_environment_missing",
            "the selected environment variable is not set",
            details: ["environment_variable": environmentName]
          )
        }
        data = Data(value.utf8)
      } else {
        data = Data(try readHiddenSecret(prompt: "Secret: ").utf8)
      }
      let updated = try runApplicationMutation(
        .inventorySecret(existingCredentialHandles: existingCredentialHandles(in: layout)),
        productLock: productLock,
        layout: layout,
        inventory: inventory
      ) {
        try inventory.setSecret(id: object.id, fieldID: field, value: data)
      }
      print("inventory_object_id: \(CLI.scalar(updated.id))")
      print("field: \(CLI.scalar(field))")
      print("present: true")
      print("revision: \(updated.revision)")
    case "clear":
      try arguments.requireEmpty()
      let updated = try runApplicationMutation(
        .inventorySecret(existingCredentialHandles: existingCredentialHandles(in: layout)),
        productLock: productLock,
        layout: layout,
        inventory: inventory
      ) {
        try inventory.clearSecret(id: object.id, fieldID: field)
      }
      print("inventory_object_id: \(CLI.scalar(updated.id))")
      print("field: \(CLI.scalar(field))")
      print("present: false")
      print("revision: \(updated.revision)")
    default:
      throw MikroKhorosError.command("secret operation must be set or clear")
    }
  }

  private static func inventoryCapabilityCommand(
    _ arguments: inout Arguments,
    inventory: InventoryStore,
    runtime: WorldRuntime,
    productLock: ProductStateLock?,
    layout: ProductLayout
  ) throws {
    let operation = try arguments.require("capability operation")
    let object = try inventory.resolve(arguments.require("Inventory object id"))
    switch operation {
    case "list":
      try arguments.requireEmpty()
      printCapabilities(object)
    case "grant", "revoke":
      let raw = arguments.takeRemaining()
      guard !raw.isEmpty else {
        throw MikroKhorosError.command("at least one capability is required")
      }
      let capabilities = try Set(
        raw.map { value in
          guard let capability = ObjectCapability(rawValue: value) else {
            throw MikroKhorosError.command("unknown object capability '\(value)'")
          }
          return capability
        })
      let updated = try runApplicationMutation(
        .inventoryCapability,
        productLock: productLock,
        layout: layout,
        inventory: inventory
      ) {
        operation == "grant"
          ? try inventory.grant(id: object.id, capabilities: capabilities)
          : try inventory.revoke(id: object.id, capabilities: capabilities)
      }
      printCapabilities(updated)
      print("revision: \(updated.revision)")
    default:
      throw MikroKhorosError.command("capability operation must be list, grant, or revoke")
    }
  }

  private static func inventoryActionCommand(
    _ arguments: inout Arguments,
    inventory: InventoryStore,
    productLock: ProductStateLock?,
    layout: ProductLayout
  ) throws {
    let operation = try arguments.require("action operation")
    let object = try inventory.resolve(arguments.require("Inventory object id"))
    let package = try inventory.package(contentHash: object.packageHash)
    switch operation {
    case "list":
      try arguments.requireEmpty()
      let actions = package.manifest.management.actions.filter { $0.scope.acceptsInventory }
      if actions.isEmpty {
        print("actions: []")
      } else {
        print("actions:")
        for action in actions {
          print("  - id: \(CLI.scalar(action.id))")
          print("    summary: \(CLI.scalar(action.summary))")
          print("    inputs:")
          for parameter in action.parameters {
            print("      - id: \(CLI.scalar(parameter))")
            print("        type: \((action.inputTypes[parameter] ?? .text).rawValue)")
            let defaultValue =
              action.inputDefaults[parameter].map(managementInputText).map(CLI.scalar) ?? "null"
            print("        default: \(defaultValue)")
            let choices = action.inputChoices[parameter] ?? []
            print("        choices: \(CLI.scalar(choices.joined(separator: ",")))")
          }
          print("    mutating: \(action.mutating)")
        }
      }
    case "run":
      let actionID = try arguments.require("action id")
      let assignments = try arguments.repeatedValues(for: "--input")
      try arguments.requireEmpty()
      guard
        let action = package.manifest.management.actions.first(where: {
          $0.id == actionID && $0.scope.acceptsInventory
        })
      else {
        throw MikroKhorosError.runtime(
          "inventory.action_unknown",
          "the package does not declare this management action",
          details: ["action": actionID]
        )
      }
      let submitted = try resolveManagementInputs(assignments, action: action)
      let invoke = {
        try inventory.runAction(
          id: object.id,
          actionID: actionID,
          inputs: action.parameters.map { submitted[$0]! }
        )
      }
      let result =
        if action.mutating {
          try runApplicationMutation(
            .inventoryAction,
            productLock: productLock,
            layout: layout,
            inventory: inventory,
            operation: invoke
          )
        } else {
          try invoke()
        }
      print("inventory_object_id: \(CLI.scalar(result.0.id))")
      print("action: \(CLI.scalar(actionID))")
      print("revision: \(result.0.revision)")
      print("result: \(try inlineJSON(CLI.humanObjectProjection(result.1)))")
    default:
      throw MikroKhorosError.command("action operation must be list or run")
    }
  }

  private static func inventoryViewCommand(
    _ arguments: inout Arguments,
    inventory: InventoryStore,
    runtime: WorldRuntime
  ) throws {
    let operation = try arguments.require("view operation")
    let object = try inventory.resolve(arguments.require("Inventory object id"))
    let package = try inventory.package(contentHash: object.packageHash)
    switch operation {
    case "list":
      try arguments.requireEmpty()
      let views = package.manifest.management.views.filter { $0.scope.acceptsInventory }
      if views.isEmpty {
        print("views: []")
      } else {
        print("views:")
        for view in views {
          print("  - id: \(CLI.scalar(view.id))")
          print("    summary: \(CLI.scalar(view.summary))")
          print("    source: \(view.source)")
          print("    world_object_scope: \(view.worldObjectScope)")
        }
      }
    case "show":
      let viewID = try arguments.require("view id")
      let selected = try arguments.value(for: "--object").map(runtime.harness.resolveObject)
      try arguments.requireEmpty()
      print(
        try JSONOutput.render(
          CLI.humanObjectProjection(
            inventory.renderView(id: object.id, viewID: viewID, worldObject: selected)
          )
        )
      )
    default:
      throw MikroKhorosError.command("view operation must be list or show")
    }
  }

  private static func inventoryCopiesCommand(
    _ arguments: inout Arguments,
    inventory: InventoryStore,
    runtime: WorldRuntime,
    worldURL: URL,
    productLock: ProductStateLock?,
    layout: ProductLayout
  ) throws {
    let operation = try arguments.require("copies operation")
    switch operation {
    case "list":
      let source = try inventory.resolve(arguments.require("Inventory object id"))
      let deploymentID = try arguments.value(for: "--deployment").map {
        try runtime.resolveDeploymentID($0, inventoryID: source.id)
      }
      let listened = arguments.flag("--listened")
      try arguments.requireEmpty()
      let objects = runtime.copies(
        inventoryID: source.id,
        deploymentID: deploymentID,
        listenedOnly: listened
      )
      let locations = try objectLocationIndex(for: runtime)
      if objects.isEmpty {
        print("copies: []")
      } else {
        print("copies:")
        for object in objects {
          print("  - object_id: \(CLI.scalar(object.hash))")
          print("    deployment_id: \(CLI.scalar(object.lineage!.deploymentID))")
          print("    type: \(CLI.scalar(CLI.humanObjectType(object.typeName)))")
          print("    source_revision: \(object.lineage!.inventoryRevision)")
          print("    listened: \(runtime.listeners.contains(object.hash))")
          print("    location: \(CLI.scalar(try objectLocation(object, index: locations)))")
        }
      }
    case "show":
      let query = try arguments.require("world object id")
      try arguments.requireEmpty()
      let object = try runtime.harness.resolveObject(query)
      guard object.lineage != nil else {
        throw MikroKhorosError.runtime(
          "inventory.copy_not_found",
          "the selected object is not an Inventory-backed world copy"
        )
      }
      var snapshot = CLI.humanObjectProjection(
        try runtime.harness.administrativeSnapshot(for: object.hash)
      )
      if case .object(var values) = snapshot {
        values["listener_enabled"] = .bool(runtime.listeners.contains(object.hash))
        let notificationCount = WorldNotificationProjection.orderedSnapshots(from: runtime)
          .filter { $0.objectID == object.hash }
          .count
        values["notification_count"] = .number(Double(notificationCount))
        if let lineage = object.lineage,
          let source = inventory.allInventoryObjects(includeDeleted: true).first(where: {
            $0.id == lineage.inventoryObjectID
          })
        {
          values["inventory_source"] = inventorySourceValue(source)
        }
        snapshot = .object(values)
      }
      print(try JSONOutput.render(snapshot))
    case "delete":
      let source = try inventory.resolve(arguments.require("Inventory object id"))
      let objectIDs = Set(try arguments.repeatedValues(for: "--object"))
      let deploymentIDs = Set(
        try arguments.repeatedValues(for: "--deployment").map {
          try runtime.resolveDeploymentID($0, inventoryID: source.id)
        }
      )
      let all = arguments.flag("--all")
      let recursive = arguments.flag("--recursive")
      let dryRun = arguments.flag("--dry-run")
      let yes = arguments.flag("--yes")
      let confirmFirst = arguments.flag("--confirm-first")
      let confirmSecond = arguments.flag("--confirm-second")
      try arguments.requireEmpty()
      let selectedFamilies =
        (objectIDs.isEmpty ? 0 : 1) + (deploymentIDs.isEmpty ? 0 : 1)
        + (all ? 1 : 0)
      guard selectedFamilies == 1 else {
        throw MikroKhorosError.command(
          "choose exactly one deletion scope: --object, --deployment, or --all"
        )
      }

      // One exact object in the selected World is the cell-delete use case.
      // It has a stricter authority boundary than the historical broad copy
      // scopes: resolve the selector once, verify its source lineage, then
      // let WorldCellMutationService recompute the exact impact under the
      // product lock.  Deployment/all scopes remain below for compatibility.
      if objectIDs.count == 1, deploymentIDs.isEmpty, !all {
        let objectQuery = objectIDs.first!
        let object = try runtime.harness.resolveObject(objectQuery)
        guard object.lineage?.inventoryObjectID == source.id else {
          throw MikroKhorosError.runtime(
            "inventory.copy_scope_mismatch",
            "the selected World object does not descend from this Inventory source",
            details: ["object": object.hash, "inventory_object": source.id]
          )
        }
        return try inventoryCellDeleteCommand(
          inventory: inventory,
          runtime: runtime,
          object: object,
          dryRun: dryRun,
          yes: yes,
          confirmFirst: confirmFirst,
          confirmSecond: confirmSecond
        )
      }
      guard !confirmFirst && !confirmSecond else {
        throw MikroKhorosError.command(
          "--confirm-first and --confirm-second are supported only for one exact --object cell deletion"
        )
      }
      let scope: WorldCopyDeleteScope =
        all
        ? .all
        : (!objectIDs.isEmpty ? .objects(objectIDs) : .deployments(deploymentIDs))
      let preview = try runtime.previewCopyDeletion(
        inventoryID: source.id,
        scope: scope,
        recursive: recursive
      )
      printDeletionPreview(preview)
      guard !dryRun else {
        print("status: dry_run")
        return
      }
      try requireConfirmation(
        yes: yes,
        question: "Delete \(preview.affectedObjectIDs.count) concrete world object(s)?"
      )
      try runApplicationMutation(
        .worldRuntime(worldID: runtime.harness.world.hash),
        productLock: productLock,
        layout: layout,
        inventory: inventory
      ) {
        _ = try runtime.deleteCopies(
          inventoryID: source.id,
          scope: scope,
          recursive: recursive
        )
        try saveWorld(runtime)
      }
      print("status: deleted")
    default:
      throw MikroKhorosError.command("copies operation must be list, show, or delete")
    }
  }

  /// Routes one exact World object through the cell mutation application
  /// service.  Broad deployment/all copy scopes stay on the compatibility
  /// path above, but a cell selection must not silently fall back to a source
  /// deletion or a one-click recursive mutation.
  private static func inventoryCellDeleteCommand(
    inventory: InventoryStore,
    runtime: WorldRuntime,
    object: MikroObject,
    dryRun: Bool,
    yes: Bool,
    confirmFirst: Bool,
    confirmSecond: Bool
  ) throws {
    let service = try WorldCellMutationService(
      inventory: inventory,
      root: MikroKhorosPaths.root,
      configuration: runtime.configuration,
      transactionBoundary: ProductApplicationTransactionCoordinator(
        layout: ProductLayout(canonicalRoot: MikroKhorosPaths.root)
      )
    )
    let preview = try service.previewDelete(
      worldID: runtime.harness.world.hash,
      objectID: object.hash
    )
    printWorldCellDeletionPreview(preview)
    guard !dryRun else {
      print("status: dry_run")
      return
    }

    if !preview.requiresTwoStepConfirmation {
      try requireConfirmation(
        yes: yes,
        question: "Delete exact World object \(object.hash)?"
      )
      _ = try service.delete(
        worldID: runtime.harness.world.hash,
        objectID: object.hash
      )
      print("status: deleted")
      return
    }

    guard isInteractiveInput || (confirmFirst && confirmSecond) else {
      throw MikroKhorosError.runtime(
        "world.cell_delete_confirmation_required",
        "deleting this exact World object affects a subtree or live custody binding",
        details: [
          "required_flags": "--confirm-first --confirm-second",
          "affected_objects": String(preview.affectedObjectIDs.count),
          "custody_objects": String(preview.custodyObjectIDs.count),
          "agent_bindings": String(preview.agentBindingIDs.count),
        ],
        suggestions: [
          "repeat with --confirm-first --confirm-second; the service still enforces the five-second delay"
        ]
      )
    }

    let challenge = try service.beginDelete(
      worldID: runtime.harness.world.hash,
      objectID: object.hash
    )
    do {
      if isInteractiveInput {
        guard
          try askWorldCellDeleteConfirmation(
            "Delete \(challenge.preview.affectedObjectIDs.count) exact World object(s) and all selected contents"
          )
        else {
          service.cancelConfirmation(token: challenge.token)
          throw MikroKhorosError.runtime(
            "command.cancelled",
            "World object deletion cancelled"
          )
        }
      }

      _ = try service.confirmFirst(token: challenge.token)
      print("first_confirmation: accepted")
      print(
        "second_confirmation: locked (about \(challenge.secondsUntilUnlocked(at: Date())) seconds)"
      )
      try awaitWorldCellDeleteUnlock(challenge)
      print("second_confirmation: unlocked")

      if isInteractiveInput {
        guard
          try askWorldCellDeleteConfirmation(
            "Confirm permanently deleting the exact World object set"
          )
        else {
          service.cancelConfirmation(token: challenge.token)
          throw MikroKhorosError.runtime(
            "command.cancelled",
            "World object deletion cancelled"
          )
        }
      }

      _ = try service.confirmSecond(token: challenge.token)
      print("status: deleted")
    } catch {
      // A challenge is single-use once the second step starts; cancelling is
      // harmless there and closes all earlier error/cancel paths.
      service.cancelConfirmation(token: challenge.token)
      throw error
    }
  }

  private static func printWorldCellDeletionPreview(
    _ preview: WorldCellDeletionPreview
  ) {
    print("world_cell_deletion_preview:")
    print("  world_id: \(CLI.scalar(preview.worldID))")
    print("  object_id: \(CLI.scalar(preview.objectID))")
    print("  inventory_source_id: \(CLI.scalar(preview.inventoryObjectID))")
    print("  requires_two_confirmations: \(preview.requiresTwoStepConfirmation)")
    print("  affected_objects: \(preview.affectedObjectIDs.count)")
    print("  custody_objects: \(preview.custodyObjectIDs.count)")
    print("  agent_bindings: \(preview.agentBindingIDs.count)")
    if !preview.affectedObjectIDs.isEmpty {
      print("  affected_object_ids:")
      for id in preview.affectedObjectIDs { print("    - \(CLI.scalar(id))") }
    }
  }

  private static func askWorldCellDeleteConfirmation(_ question: String) throws -> Bool {
    guard isInteractiveInput else { return false }
    guard let answer = try CommandRuntimeIO.readLine(prompt: "\(question) [y/N]: ") else {
      return false
    }
    switch answer.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "y", "yes": return true
    default: return false
    }
  }

  private static func awaitWorldCellDeleteUnlock(
    _ challenge: WorldCellDeletionChallenge
  ) throws {
    while true {
      let remaining = challenge.unlocksAt.timeIntervalSince(Date())
      guard remaining > 0 else { return }
      // The interactive console is synchronous, so use the same bounded
      // runtime sleep mechanism as other CLI confirmation paths without
      // weakening the service's timestamp check.
      Thread.sleep(forTimeInterval: min(1, max(0.001, remaining)))
    }
  }

  private static func inventoryListenCommand(
    _ arguments: inout Arguments,
    inventory: InventoryStore,
    runtime: WorldRuntime,
    worldURL: URL,
    productLock: ProductStateLock?,
    layout: ProductLayout
  ) throws {
    let operation = try arguments.require("listener operation")
    switch operation {
    case "enable", "disable":
      let query = try arguments.require("world object id")
      try arguments.requireEmpty()
      try runApplicationMutation(
        .worldListener(worldID: runtime.harness.world.hash),
        productLock: productLock,
        layout: layout,
        inventory: inventory
      ) {
        try runtime.setListener(operation == "enable", objectQuery: query)
        try saveWorld(runtime)
      }
      let object = try runtime.harness.resolveObject(query)
      print("object_id: \(CLI.scalar(object.hash))")
      print("listener_enabled: \(operation == "enable")")
    case "list":
      let inventoryID = try arguments.value(for: "--inventory").map {
        try inventory.resolve($0).id
      }
      try arguments.requireEmpty()
      let objects = runtime.listeners.compactMap(runtime.harness.findObject).filter {
        inventoryID == nil || $0.lineage?.inventoryObjectID == inventoryID
      }.sorted { $0.hash < $1.hash }
      if objects.isEmpty {
        print("listeners: []")
      } else {
        print("listeners:")
        for object in objects {
          print("  - object_id: \(CLI.scalar(object.hash))")
          print("    inventory_object_id: \(CLI.scalar(object.lineage!.inventoryObjectID))")
        }
      }
    default:
      throw MikroKhorosError.command("listener operation must be enable, disable, or list")
    }
  }

  private static func worldNotificationsCommand(
    _ arguments: inout Arguments,
    inventory: InventoryStore,
    runtime: WorldRuntime,
    worldURL: URL,
    treasuryAuthority: TreasuryAuthorityState
  ) async throws {
    let operation = try arguments.require("notification operation")
    switch operation {
    case "show":
      let notification = try WorldNotificationProjection.resolve(
        arguments.require("notification id"),
        from: runtime
      )
      try arguments.requireEmpty()
      print(try JSONOutput.render(notification))
    case "list", "follow":
      let inventoryID = try arguments.value(for: "--inventory").map {
        try inventory.resolve($0).id
      }
      let objectID = try arguments.value(for: "--object").map {
        try runtime.exactWorldObject($0).hash
      }
      let type = try arguments.value(for: "--type")
      let limit =
        try arguments.value(for: "--limit").map {
          try CLI.integer($0, label: "notification limit")
        } ?? WorldNotificationProjection.defaultLimit
      try arguments.requireEmpty()
      func matches(_ notification: WorldNotificationSnapshot) -> Bool {
        (inventoryID == nil || notification.inventoryObjectID == inventoryID)
          && (objectID == nil || notification.objectID == objectID)
          && (type == nil || notification.type == type)
      }
      let boundedLimit = min(limit, WorldNotificationProjection.maximumLimit)
      let initial = try WorldNotificationProjection.bounded(
        WorldNotificationProjection.orderedSnapshots(from: runtime)
          .filter { WorldNotificationProjection.isRenderable($0) && matches($0) },
        limit: boundedLimit,
        maximumBytes: WorldNotificationProjection.maximumBytes
      )
      guard operation == "follow" else {
        printNotificationList(initial)
        return
      }
      for notification in initial { print(try JSONOutput.render(notification)) }
      var seen = Set(initial.map(\.id))
      while !Task.isCancelled {
        try await Task.sleep(for: .milliseconds(500))
        let document = try WorldStore.loadMigratingIfNeeded(
          from: worldURL,
          maximumBytes: runtime.configuration.runtime.maximumWorldBytes
        )
        let latest = try WorldRuntime(
          document: document,
          configuration: runtime.configuration,
          inventory: inventory,
          treasuryAuthority: treasuryAuthority
        )
        let latestNotifications = try WorldNotificationProjection.bounded(
          WorldNotificationProjection.orderedSnapshots(from: latest)
            .filter { WorldNotificationProjection.isRenderable($0) && matches($0) },
          limit: boundedLimit,
          maximumBytes: WorldNotificationProjection.maximumBytes
        )
        for notification in latestNotifications where !seen.contains(notification.id) {
          print(try JSONOutput.render(notification))
          _ = fflush(nil)
          seen.insert(notification.id)
        }
      }
    default:
      throw MikroKhorosError.command("notification operation must be list, show, or follow")
    }
  }

  private static func inventoryRestockCommand(
    _ arguments: inout Arguments,
    inventory: InventoryStore,
    runtime: WorldRuntime,
    worldURL: URL,
    productLock: ProductStateLock?,
    layout: ProductLayout
  ) throws {
    let operation = try arguments.require("restock operation")
    switch operation {
    case "create":
      let inventoryID = try inventory.resolve(arguments.require("Inventory object id")).id
      guard let merchant = try arguments.value(for: "--merchant"),
        let priceText = try arguments.value(for: "--price")
      else {
        throw MikroKhorosError.command("restock create requires --merchant and --price")
      }
      let price = try CLI.decimal(priceText, label: "price")
      let coordinate = try arguments.value(for: "--at").map(CLI.coordinate) ?? .origin
      let autoAdapt = arguments.flag("--auto-adapt")
      try arguments.requireEmpty()
      let rule = try runApplicationMutation(
        .worldRestock(worldID: runtime.harness.world.hash),
        productLock: productLock,
        layout: layout,
        inventory: inventory
      ) {
        let rule = try runtime.createRestockRule(
          inventoryID: inventoryID,
          merchantQuery: merchant,
          price: price,
          at: coordinate,
          autoAdapt: autoAdapt
        )
        try saveWorld(runtime)
        return rule
      }
      printRestockRule(rule)
    case "list":
      let inventoryID = try arguments.value(for: "--inventory").map {
        try inventory.resolve($0).id
      }
      let merchantID = try arguments.value(for: "--merchant").map {
        try runtime.exactWorldObject($0).hash
      }
      try arguments.requireEmpty()
      let rules = runtime.restockRules.values.filter {
        (inventoryID == nil || $0.inventoryObjectID == inventoryID)
          && (merchantID == nil || $0.merchantID == merchantID)
      }.sorted { $0.id < $1.id }
      if rules.isEmpty {
        print("restock_rules: []")
      } else {
        print("restock_rules:")
        for rule in rules {
          print("  - id: \(CLI.scalar(rule.id))")
          print("    inventory_object_id: \(CLI.scalar(rule.inventoryObjectID))")
          print("    merchant_id: \(CLI.scalar(rule.merchantID))")
          print("    price: \(CLI.scalar(formatAmount(rule.price)))")
          print("    enabled: \(rule.enabled)")
          print("    copies_created: \(rule.createdObjectIDs.count)")
        }
      }
    case "show":
      let rule = try runtime.resolveRestockRule(arguments.require("restock rule id"))
      try arguments.requireEmpty()
      printRestockRule(rule)
    case "set":
      let query = try arguments.require("restock rule id")
      let price = try arguments.value(for: "--price").map {
        try CLI.decimal($0, label: "price")
      }
      let enabled = try arguments.value(for: "--enabled").map {
        try CLI.boolean($0, label: "enabled")
      }
      guard price != nil || enabled != nil else {
        throw MikroKhorosError.command("restock set requires --price or --enabled")
      }
      try arguments.requireEmpty()
      let rule = try runApplicationMutation(
        .worldRestock(worldID: runtime.harness.world.hash),
        productLock: productLock,
        layout: layout,
        inventory: inventory
      ) {
        let rule = try runtime.updateRestockRule(query, price: price, enabled: enabled)
        try saveWorld(runtime)
        return rule
      }
      printRestockRule(rule)
    case "run":
      let query = try arguments.require("restock rule id")
      let count =
        try arguments.value(for: "--count").map {
          try CLI.integer($0, label: "restock count")
        } ?? 1
      try arguments.requireEmpty()
      let before = try runtime.resolveRestockRule(query).createdObjectIDs.count
      let rule = try runApplicationMutation(
        .worldRestock(worldID: runtime.harness.world.hash),
        productLock: productLock,
        layout: layout,
        inventory: inventory
      ) {
        let rule = try runtime.runRestockRule(query, count: count)
        try saveWorld(runtime)
        return rule
      }
      printRestockRule(rule)
      print("created_now: \(rule.createdObjectIDs.count - before)")
    case "delete":
      let query = try arguments.require("restock rule id")
      let yes = arguments.flag("--yes")
      try arguments.requireEmpty()
      let rule = try runtime.resolveRestockRule(query)
      try requireConfirmation(yes: yes, question: "Delete restock rule \(rule.id)?")
      try runApplicationMutation(
        .worldRestock(worldID: runtime.harness.world.hash),
        productLock: productLock,
        layout: layout,
        inventory: inventory
      ) {
        try runtime.deleteRestockRule(rule.id)
        try saveWorld(runtime)
      }
      print("deleted_restock_rule: \(CLI.scalar(rule.id))")
      print("existing_stock_changed: false")
    default:
      throw MikroKhorosError.command(
        "restock operation must be create, list, show, set, run, or delete"
      )
    }
  }

  private static func printInventoryObject(
    _ object: InventoryObjectRecord,
    inventory: InventoryStore
  ) throws {
    let package = try inventory.package(contentHash: object.packageHash)
    let readiness = try inventory.readiness(of: object)
    let configuration: JSONValue
    if WebPresentationContext.isActive {
      let redacted = inventory.redactedConfiguration(of: object, manifest: package.manifest)
      let fieldIDs = Set(package.manifest.management.fields.map(\.id)).union(redacted.keys).sorted()
      configuration = .object(
        Dictionary(
          uniqueKeysWithValues: fieldIDs.map { fieldID in
            (fieldID, .object(["present": .bool(redacted[fieldID] != nil)]))
          }
        )
      )
    } else {
      configuration = .object(
        inventory.redactedConfiguration(of: object, manifest: package.manifest)
      )
    }
    let bindingStatus: JSONValue =
      object.worldBinding.map { binding in
        let available =
          (try? WorldStore.url(for: binding.worldID)).map {
            FileManager.default.fileExists(atPath: $0.path)
          } ?? false
        return .string(available ? "available" : "unavailable")
      } ?? .null
    print(
      try JSONOutput.render(
        JSONValue.object([
          "id": .string(object.id),
          "name": .string(object.name),
          "revision": .number(Double(object.revision)),
          "duplicate": object.forkProvenance.map { provenance in
            .object([
              "parent_inventory_object_id": .string(provenance.parentInventoryObjectID),
              "parent_revision": .number(Double(provenance.parentRevision)),
              "duplicated_at": .string(
                ISO8601DateFormatter().string(from: provenance.forkedAt)),
            ])
          } ?? .null,
          "world_binding": object.worldBinding.map { .string($0.worldID) } ?? .null,
          "world_binding_status": bindingStatus,
          "template_source": object.templateSource.map { source in
            .object([
              "template_id": .string(source.templateID),
              "template_version": .string(source.templateVersion),
              "component": .string(source.componentKey),
              "created_at": .string(
                ISO8601DateFormatter().string(from: source.createdAt)
              ),
            ])
          } ?? .null,
          "deleted": .bool(object.deleted),
          "ready": .bool(readiness.ready),
          "missing": .object([
            "configuration": .array(readiness.missingConfiguration.map(JSONValue.string)),
            "credentials": .array(readiness.missingCredentials.map(JSONValue.string)),
            "capabilities": .array(
              readiness.missingCapabilities.map(\.rawValue).map(JSONValue.string)
            ),
          ]),
          "configuration": configuration,
          "requested_capabilities": .array(
            object.requestedCapabilities.map(\.rawValue).sorted().map(JSONValue.string)
          ),
          "granted_capabilities": .array(
            object.grantedCapabilities.map(\.rawValue).sorted().map(JSONValue.string)
          ),
          "created_at": .string(ISO8601DateFormatter().string(from: object.createdAt)),
          "updated_at": .string(ISO8601DateFormatter().string(from: object.updatedAt)),
        ])
      )
    )
  }

  private static func printCapabilities(_ object: InventoryObjectRecord) {
    print("inventory_object_id: \(CLI.scalar(object.id))")
    print("requested:")
    for capability in object.requestedCapabilities.sorted(by: { $0.rawValue < $1.rawValue }) {
      print("  - \(CLI.scalar(capability.rawValue))")
    }
    print("granted:")
    for capability in object.grantedCapabilities.sorted(by: { $0.rawValue < $1.rawValue }) {
      print("  - \(CLI.scalar(capability.rawValue))")
    }
    print("missing:")
    for capability in object.requestedCapabilities.subtracting(object.grantedCapabilities)
      .sorted(by: { $0.rawValue < $1.rawValue })
    {
      print("  - \(CLI.scalar(capability.rawValue))")
    }
  }

  private static func printDeployment(
    _ deployment: ObjectDeploymentRecord,
    source: InventoryObjectRecord,
    worldID: String
  ) {
    let lineage = deployment.snapshot.lineage
    print("deployment:")
    print("  inventory_object_id: \(CLI.scalar(lineage.inventoryObjectID))")
    print("  source_revision: \(lineage.inventoryRevision)")
    let worldBinding = source.worldBinding.map { CLI.scalar($0.worldID) } ?? "null"
    let forkParent =
      source.forkProvenance.map { CLI.scalar($0.parentInventoryObjectID) } ?? "null"
    let forkRevision = source.forkProvenance.map { String($0.parentRevision) } ?? "null"
    print("  world_binding: \(worldBinding)")
    print("  duplicate_parent: \(forkParent)")
    print("  duplicate_parent_revision: \(forkRevision)")
    print("  deployment_id: \(CLI.scalar(lineage.deploymentID))")
    print("  object_id: \(CLI.scalar(deployment.snapshot.objectID))")
    print("  world_id: \(CLI.scalar(worldID))")
    print("  destination_object_id: \(CLI.scalar(deployment.destinationObjectID))")
    print("  requested: \(CLI.scalar(deployment.requestedCoordinate.description))")
    print("  actual: \(CLI.scalar(deployment.actualCoordinate.description))")
    print("  adapted: \(deployment.adapted)")
  }

  private static func inventorySourceValue(
    _ source: InventoryObjectRecord
  ) -> JSONValue {
    .object([
      "id": .string(source.id),
      "world_binding": source.worldBinding.map { .string($0.worldID) } ?? .null,
      "duplicate": source.forkProvenance.map { provenance in
        .object([
          "parent_inventory_object_id": .string(provenance.parentInventoryObjectID),
          "parent_revision": .number(Double(provenance.parentRevision)),
          "duplicated_at": .string(ISO8601DateFormatter().string(from: provenance.forkedAt)),
        ])
      } ?? .null,
    ])
  }

  private static func printDeletionPreview(_ preview: WorldCopyDeletionPreview) {
    print("deletion_preview:")
    print("  roots:")
    for id in preview.rootObjectIDs { print("    - \(CLI.scalar(id))") }
    print("  affected:")
    for id in preview.affectedObjectIDs { print("    - \(CLI.scalar(id))") }
  }

  private static func printRestockRule(_ rule: RestockRule) {
    print("restock_rule:")
    print("  id: \(CLI.scalar(rule.id))")
    print("  inventory_object_id: \(CLI.scalar(rule.inventoryObjectID))")
    print("  merchant_id: \(CLI.scalar(rule.merchantID))")
    print("  price: \(CLI.scalar(formatAmount(rule.price)))")
    print("  enabled: \(rule.enabled)")
    print("  requested: \(CLI.scalar(rule.requestedCoordinate.description))")
    print("  auto_adapt: \(rule.autoAdapt)")
    print("  created_objects:")
    for stock in rule.createdObjects {
      print("    - object_id: \(CLI.scalar(stock.objectID))")
      print("      creation_price: \(CLI.scalar(formatAmount(stock.price)))")
    }
  }

  private static func printNotificationList(_ notifications: [WorldNotificationSnapshot]) {
    if notifications.isEmpty {
      print("notifications: []")
      return
    }
    print("notifications:")
    for notification in notifications {
      print("  - id: \(CLI.scalar(notification.id))")
      print(
        "    timestamp: \(CLI.scalar(ISO8601DateFormatter().string(from: notification.timestamp)))"
      )
      print("    world_id: \(CLI.scalar(notification.worldID))")
      print("    source: \(CLI.scalar(notification.source.rawValue))")
      print("    inventory_object_id: \(CLI.scalar(notification.inventoryObjectID))")
      print("    object_id: \(CLI.scalar(notification.objectID))")
      print("    type: \(CLI.scalar(notification.type))")
      print("    title: \(CLI.scalar(notification.title))")
      print("    body: \(CLI.scalar(notification.body))")
      if notification.sourceMetadata != .null {
        print("    source_metadata: \(CLI.scalar(notification.sourceMetadata.description))")
      }
    }
  }

  /// Resolves the one authoritative location for a concrete object.
  ///
  /// `MikroObject.parentSpace` only describes a direct container edge and
  /// cannot represent an agent attachment or holding root. Building the same
  /// bounded index used by WorldRuntime's projections gives the CLI a
  /// complete path for every valid object and makes a valid Backpack
  /// attachment impossible to mis-report as `detached`.
  private static func objectLocationIndex(for runtime: WorldRuntime) throws -> ObjectLocationIndex {
    let (maximumDepth, overflow) = runtime.harness.limits.maximumObjectInvocationDepth
      .multipliedReportingOverflow(by: 64)
    guard !overflow, maximumDepth > 0 else {
      throw MikroKhorosError.runtime(
        "world.object_location_unavailable",
        "the world object location index cannot be constructed"
      )
    }
    let index: ObjectLocationIndex
    do {
      index = try ObjectLocationIndex(
        world: runtime.harness.world,
        registeredObjects: runtime.harness.objects,
        agents: runtime.harness.agents,
        maxDepth: maximumDepth
      )
    } catch {
      throw MikroKhorosError.runtime(
        "world.object_location_unavailable",
        "the selected world has no authoritative object locations"
      )
    }
    return index
  }

  private static func objectLocation(
    _ object: MikroObject,
    index: ObjectLocationIndex
  ) throws -> String {
    guard let location = index.location(for: object) else {
      throw MikroKhorosError.runtime(
        "world.object_location_unavailable",
        "the selected world object has no authoritative location",
        details: ["object_id": object.hash]
      )
    }
    return location.locationPath.description
  }

  private static func encodableJSON<Value: Encodable>(_ value: Value) throws -> JSONValue {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    return try JSONDecoder().decode(JSONValue.self, from: encoder.encode(value))
  }

  private static func inlineJSON(_ value: JSONValue) throws -> String {
    let data = try JSONEncoder().encode(value)
    guard let result = String(data: data, encoding: .utf8) else {
      throw MikroKhorosError.command("could not encode structured output")
    }
    return result
  }

  private static func splitAssignment(_ value: String) throws -> (String, String) {
    guard let separator = value.firstIndex(of: "="), separator != value.startIndex else {
      throw MikroKhorosError.command("assignment must use field=value syntax")
    }
    return (
      String(value[..<separator]),
      String(value[value.index(after: separator)...])
    )
  }

  private static func resolveManagementInputs(
    _ assignments: [String],
    action: ManagementAction
  ) throws -> [String: String] {
    var submitted = Dictionary(
      uniqueKeysWithValues: action.inputDefaults.map { key, value in
        (key, managementInputText(value))
      })
    var explicit = Set<String>()
    let parameters = Set(action.parameters)
    for assignment in assignments {
      let (key, value) = try splitAssignment(assignment)
      guard parameters.contains(key) else {
        throw MikroKhorosError.command("management action input '\(key)' is unknown")
      }
      guard explicit.insert(key).inserted else {
        throw MikroKhorosError.command("management action input '\(key)' is repeated")
      }
      submitted[key] = value
    }
    guard Set(submitted.keys) == parameters else {
      let missing = action.parameters.filter { submitted[$0] == nil }
      throw MikroKhorosError.command(
        "management action inputs are missing: \(missing.joined(separator: ", "))"
      )
    }
    return submitted
  }

  /// Parses the generic context passed to a world-object view. Views do not
  /// own an action parameter list: their declared result is output-only, while
  /// `enteredValues` is bounded context for navigation/composer views. Keep
  /// the same `key=value` surface as world actions, but preserve JSON types so
  /// `false`, `0`, empty collections, and nested selectors are not flattened
  /// into strings before the SDK host sees them.
  private static func resolveManagementViewInputs(
    _ assignments: [String]
  ) throws -> [String: JSONValue] {
    var values: [String: JSONValue] = [:]
    for assignment in assignments {
      let (key, rawValue) = try splitAssignment(assignment)
      guard values[key] == nil else {
        throw MikroKhorosError.command("management view input '\(key)' is repeated")
      }
      guard key.count <= 128, !key.contains(where: { $0.isWhitespace || $0.isNewline }) else {
        throw MikroKhorosError.command(
          "management view input field must be a bounded single-line identifier"
        )
      }
      // Keep the action-input convention for unquoted text (and for an
      // intentionally empty string), while decoding JSON literals/arrays/
      // objects into their native `JSONValue` shape when supplied.
      let value = StructuredTextParser.parse(rawValue) ?? .string(rawValue)
      values[key] = value
    }
    return values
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

  private static func managementValue(_ raw: String, field: ManagementField) throws
    -> JSONValue
  {
    switch field.kind {
    case .text, .choice, .url, .path:
      return .string(raw)
    case .secret:
      throw MikroKhorosError.command("secret fields require the secret command")
    case .integer:
      guard let value = Int(raw) else {
        throw MikroKhorosError.command("\(field.id) must be an integer")
      }
      return .number(Double(value))
    case .decimal:
      guard let value = Double(raw), value.isFinite else {
        throw MikroKhorosError.command("\(field.id) must be a finite decimal")
      }
      return .number(value)
    case .boolean:
      return .bool(try CLI.boolean(raw, label: field.id))
    }
  }

  private static func requireConfirmation(yes: Bool, question: String) throws {
    if yes { return }
    guard isInteractiveInput else {
      throw MikroKhorosError.runtime(
        "command.confirmation_required",
        "non-interactive execution requires --yes"
      )
    }
    guard try CommandRuntimeIO.readLine(prompt: "\(question) [y/N]: ")?.lowercased() == "y" else {
      throw MikroKhorosError.runtime("command.cancelled", "operation cancelled")
    }
  }

  private static var isInteractiveInput: Bool {
    CommandRuntimeIO.active.isInteractive
  }

  private static func readHiddenSecret(prompt: String) throws -> String {
    guard isInteractiveInput else {
      throw MikroKhorosError.runtime(
        "inventory.secret_input_required",
        "non-interactive secret entry requires --stdin or --from-env"
      )
    }
    do {
      return try CommandRuntimeIO.readLine(prompt: prompt, hidden: true) ?? ""
    } catch {
      throw MikroKhorosError.command("could not configure hidden terminal input")
    }
  }

  private static func trimmedSecretData(_ input: Data) -> Data {
    var result = input
    if result.last == 0x0a { result.removeLast() }
    if result.last == 0x0d { result.removeLast() }
    return result
  }

  private static func assignedWorldID(
    for command: ParsedCommand,
    agents: AgentStore
  ) throws -> String? {
    switch command.kind {
    case .agentShow, .agentConfigure, .agentAdd, .agentRemove, .agentProfileSet,
      .agentProfileClear, .agentRetry, .agentShell:
      guard let selector = command.fieldValues["agent-id"]?.last else { return nil }
      return try agents.resolve(selector).worldAssignment?.worldID
    case .help, .web, .initialize, .status, .doctor, .configShow, .configPath, .configKeys,
      .configGet, .configSet, .configReset, .configValidate, .dataReset, .adapters, .agentCreate,
      .agentList, .libraryFetch, .libraryList,
      .inventoryInstall, .inventoryPackageAvailable, .inventoryPackageList,
      .inventoryPackageShow, .inventoryPackageRemove, .inventoryCreate,
      .inventoryFolderCreate, .inventoryFolderList, .inventoryFolderShow,
      .inventoryFolderRename, .inventoryFolderMove, .inventoryFolderDelete,
      .inventoryMove, .inventoryFork, .inventoryList, .inventoryShow,
      .inventoryInterface, .inventoryConfigure, .inventoryDelete, .inventorySecretSet,
      .inventorySecretClear, .inventoryCapabilityList, .inventoryCapabilityGrant,
      .inventoryCapabilityRevoke, .inventoryActionList, .inventoryActionRun,
      .inventoryViewList, .inventoryViewShow, .inventoryDeploy, .inventoryCopiesList,
      .inventoryCopiesShow, .inventoryCopiesDelete, .inventoryListenEnable,
      .inventoryListenDisable, .inventoryListenList, .inventoryReportsList,
      .inventoryReportsShow, .inventoryReportsFollow, .inventoryRestockCreate,
      .inventoryRestockList, .inventoryRestockShow, .inventoryRestockSet,
      .inventoryRestockRun, .inventoryRestockDelete, .worldList, .worldUse,
      .worldCreate, .worldRename, .worldDelete, .worldTemplateList,
      .worldTemplateShow, .worldTemplateCreate, .worldTemplateStatus,
      .worldTemplateApply, .worldShow,
      .worldInspect, .worldExport, .worldObjectList, .worldObjectShow,
      .worldObjectInterface, .worldObjectActionList, .worldObjectActionRun,
      .worldObjectViewList, .worldObjectViewShow, .worldObjectMove:
      return nil
    }
  }

  private static func commandRequiresWorld(_ kind: CommandKind) -> Bool {
    switch kind {
    case .agentAdd, .agentRemove, .agentRetry, .agentShell, .libraryFetch, .libraryList,
      .inventoryFork, .inventoryDeploy, .inventoryCopiesList, .inventoryCopiesShow,
      .inventoryCopiesDelete, .inventoryListenEnable, .inventoryListenDisable,
      .inventoryListenList, .inventoryReportsList, .inventoryReportsShow,
      .inventoryReportsFollow, .inventoryRestockCreate, .inventoryRestockList,
      .inventoryRestockShow, .inventoryRestockSet, .inventoryRestockRun,
      .inventoryRestockDelete, .worldTemplateStatus, .worldTemplateApply,
      .worldTemplateCreate,
      .worldShow, .worldInspect, .worldExport, .worldObjectList, .worldObjectShow,
      .worldObjectInterface, .worldObjectActionList, .worldObjectActionRun,
      .worldObjectViewList, .worldObjectViewShow, .worldObjectMove:
      true
    case .help, .web, .initialize, .status, .doctor, .configShow, .configPath, .configKeys,
      .configGet, .configSet, .configReset, .configValidate, .dataReset, .adapters,
      .agentCreate, .agentList, .agentShow, .agentConfigure, .agentProfileSet,
      .agentProfileClear, .inventoryInstall, .inventoryPackageAvailable,
      .inventoryPackageList, .inventoryPackageShow, .inventoryPackageRemove,
      .inventoryCreate, .inventoryFolderCreate, .inventoryFolderList,
      .inventoryFolderShow, .inventoryFolderRename, .inventoryFolderMove,
      .inventoryFolderDelete, .inventoryMove, .inventoryList, .inventoryShow,
      .inventoryInterface, .inventoryConfigure, .inventoryDelete,
      .inventorySecretSet, .inventorySecretClear, .inventoryCapabilityList,
      .inventoryCapabilityGrant, .inventoryCapabilityRevoke, .inventoryActionList,
      .inventoryActionRun, .inventoryViewList, .inventoryViewShow, .worldCreate,
      .worldList, .worldUse, .worldRename, .worldDelete,
      .worldTemplateList, .worldTemplateShow:
      false
    }
  }

  private static func requireWorldTarget(
    _ query: String?,
    runtime: WorldRuntime
  ) throws -> String {
    guard let query else { return runtime.harness.world.hash }
    let matchesIdentity =
      query == runtime.harness.world.hash
      || (query.count >= 4 && runtime.harness.world.hash.hasPrefix(query))
    let matchesName = runtime.document.worldName.caseInsensitiveCompare(query) == .orderedSame
    guard matchesIdentity || matchesName else {
      throw MikroKhorosError.runtime(
        "selector.not_found",
        "the selected world does not match the active world",
        suggestions: ["run `khoros world list` and select the intended world"]
      )
    }
    return runtime.harness.world.hash
  }

  /// The World root is the cell-mutation boundary.  A destination such as a
  /// facility/container remains on the legacy deployment path because it is
  /// a local-space placement operation, not an Add action on the selected
  /// World grid.  Resolve aliases through the authoritative object graph so
  /// a world name or ID prefix cannot accidentally be treated as a child.
  private static func isWorldRootInstall(
    _ command: ParsedCommand,
    runtime: WorldRuntime
  ) -> Bool {
    guard command.kind == .inventoryDeploy else { return false }
    let query = command.fieldValues["to"]?.last ?? "world"
    return isWorldRootDestination(query, runtime: runtime)
  }

  private static func isWorldRootDestination(
    _ query: String,
    runtime: WorldRuntime
  ) -> Bool {
    if query.caseInsensitiveCompare("world") == .orderedSame {
      return true
    }
    guard let resolved = try? runtime.harness.resolveObject(query) else { return false }
    return resolved === runtime.harness.world
  }

  /// Only one exact `--object` target is eligible for the cell service.  The
  /// older deployment/all scopes intentionally stay available for
  /// compatibility and continue to use their existing broad preview path.
  private static func isExactWorldCellDelete(_ command: ParsedCommand) -> Bool {
    guard command.kind == .inventoryCopiesDelete else { return false }
    let objectIDs = command.fieldValues["object"] ?? []
    let deploymentIDs = command.fieldValues["deployment"] ?? []
    let all = command.fieldValues["all"]?.last == "true"
    return objectIDs.count == 1 && deploymentIDs.isEmpty && !all
  }

  private static func synchronizeAgentCatalog(
    _ agents: AgentStore,
    runtime: WorldRuntime
  ) throws {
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
    if nextDocument != original { try agents.restoreDocument(nextDocument) }
  }

  /// Runs every remaining legacy mutation through the application composition
  /// boundary. The runner already retains the canonical product lock, so the
  /// lock is passed through explicitly and never reacquired here.
  private static func runApplicationMutation<T>(
    _ mutation: ProductApplicationMutation,
    productLock: ProductStateLock?,
    layout: ProductLayout,
    inventory: InventoryStore? = nil,
    agents: AgentStore? = nil,
    worlds: WorldCatalogStore? = nil,
    operation: () throws -> T
  ) throws -> T {
    guard let productLock else {
      throw MikroKhorosError.runtime(
        "persistence.lock_not_held",
        "the application mutation requires the product lock"
      )
    }
    let priorInventory = inventory?.document
    let priorAgents = agents?.document
    let priorWorlds = worlds?.document
    return try ProductApplicationTransactionCoordinator(layout: layout).run(
      mutation,
      whileHolding: productLock,
      operation: operation,
      restoreInMemory: {
        if let inventory, let priorInventory {
          try inventory.restoreDocument(priorInventory, persist: false)
        }
        if let agents, let priorAgents {
          try agents.restoreDocument(priorAgents, persist: false)
        }
        if let worlds, let priorWorlds {
          try worlds.restoreDocument(priorWorlds, persist: false)
        }
      }
    )
  }

  private static func runApplicationMutation<T>(
    _ mutation: ProductApplicationMutation,
    productLock: ProductStateLock?,
    layout: ProductLayout,
    inventory: InventoryStore? = nil,
    agents: AgentStore? = nil,
    worlds: WorldCatalogStore? = nil,
    operation: () async throws -> T
  ) async throws -> T {
    guard let productLock else {
      throw MikroKhorosError.runtime(
        "persistence.lock_not_held",
        "the application mutation requires the product lock"
      )
    }
    let priorInventory = inventory?.document
    let priorAgents = agents?.document
    let priorWorlds = worlds?.document
    return try await ProductApplicationTransactionCoordinator(layout: layout).run(
      mutation,
      whileHolding: productLock,
      operation: operation,
      restoreInMemory: {
        if let inventory, let priorInventory {
          try inventory.restoreDocument(priorInventory, persist: false)
        }
        if let agents, let priorAgents {
          try agents.restoreDocument(priorAgents, persist: false)
        }
        if let worlds, let priorWorlds {
          try worlds.restoreDocument(priorWorlds, persist: false)
        }
      }
    )
  }

  /// Credential garbage collection can remove any unreferenced opaque
  /// version while an Inventory mutation is saved. Include every currently
  /// retained version as an exact transaction target; new secret versions are
  /// self-cleaned by `InventoryStore.setSecret` if the Inventory write fails.
  private static func existingCredentialHandles(in layout: ProductLayout) -> Set<String> {
    guard
      let urls = try? FileManager.default.contentsOfDirectory(
        at: layout.credentialsDirectoryURL,
        includingPropertiesForKeys: nil,
        options: [.skipsHiddenFiles]
      )
    else { return [] }
    return Set(
      urls.map(\.lastPathComponent).filter(InventoryIdentity.isValid)
    )
  }

  private static func saveWorld(_ runtime: WorldRuntime) throws {
    let url = try WorldStore.url(for: runtime.harness.world.hash)
    let references = runtime.activeInventoryArtifactReferences
    if let inventory = runtime.inventory {
      let retained = inventory.worldReferences(for: runtime.harness.world.hash)
        .union(references)
      try inventory.synchronizeWorldReferences(
        worldID: runtime.harness.world.hash,
        credentialHandles: retained.credentialHandles,
        packageHashes: retained.packageHashes
      )
    }
    try WorldStore.save(
      runtime.document,
      to: url,
      maximumBytes: runtime.configuration.runtime.maximumWorldBytes
    )
    if let inventory = runtime.inventory {
      try inventory.synchronizeWorldReferences(
        worldID: runtime.harness.world.hash,
        credentialHandles: references.credentialHandles,
        packageHashes: references.packageHashes
      )
    }
  }

  private struct PendingRequestPersistenceOutcome {
    let turn: AgentTurn?
    let failure: Error?
  }

  private static func handleReadyAgents(
    runtime: WorldRuntime,
    inventory: InventoryStore?,
    worldURL _: URL,
    productLock: ProductStateLock?,
    layout: ProductLayout
  ) async throws {
    for agent in runtime.harness.activeAgents
    where agent.aiProfile != nil && !agent.pendingBroadcasts.isEmpty {
      let outcome = try await runApplicationMutation(
        .worldRuntime(worldID: runtime.harness.world.hash),
        productLock: productLock,
        layout: layout,
        inventory: inventory
      ) {
        try await persistPendingRequest(runtime: runtime, agent: agent)
      }
      if let requestError = outcome.failure { throw requestError }
      guard let turn = outcome.turn else { continue }
      print("agent_turn: \(CLI.scalar(agent.hash))")
      print(turn.text)
    }
  }

  /// A provider transport/protocol failure invalidates the native session in
  /// memory. Persist that invalidation before surfacing the original failure,
  /// while leaving the unread world event available for an explicit retry.
  private static func persistPendingRequest(
    runtime: WorldRuntime,
    agent: Agent
  ) async throws -> PendingRequestPersistenceOutcome {
    do {
      let turn = try await runtime.handlePendingRequest(for: agent)
      if turn != nil { try saveWorld(runtime) }
      return PendingRequestPersistenceOutcome(turn: turn, failure: nil)
    } catch let requestError {
      try saveWorld(runtime)
      return PendingRequestPersistenceOutcome(turn: nil, failure: requestError)
    }
  }

  private static func worldCommand(
    _ arguments: inout Arguments,
    runtime: WorldRuntime
  ) throws {
    switch try arguments.require("world operation") {
    case "show":
      _ = arguments.pop()
      try arguments.requireEmpty()
      print("world:")
      print("  id: \(CLI.scalar(runtime.harness.world.hash))")
      print("  name: \(CLI.scalar(runtime.document.worldName))")
      print(
        "  notifications: \(WorldNotificationProjection.orderedSnapshots(from: runtime).count)"
      )
      if runtime.document.templateApplications.isEmpty {
        print("  templates: []")
      } else {
        print("  templates:")
        for application in runtime.document.templateApplications {
          let definition = try WorldTemplateCatalog.installedCLI().resolve(
            application.templateID
          )
          let active = application.components.filter {
            runtime.harness.findObject($0.rootObjectID) != nil
          }.count
          print("    - id: \(CLI.scalar(application.templateID))")
          print("      version: \(CLI.scalar(application.templateVersion))")
          print("      application_id: \(CLI.scalar(application.id))")
          print("      status: \(active == definition.components.count ? "healthy" : "degraded")")
          print("      active_components: \(active)")
          print("      expected_components: \(definition.components.count)")
        }
      }
      if runtime.harness.world.container!.items.isEmpty {
        print("  objects: []")
      } else {
        print("  objects:")
        for item in runtime.harness.world.container!.items {
          print("    - position: \(CLI.scalar(item.coordinate.description))")
          print("      id: \(CLI.scalar(item.object.hash))")
          print("      type: \(CLI.scalar(CLI.humanObjectType(item.object.typeName)))")
          print("      name: \(CLI.scalar(item.object.name))")
        }
      }
      if runtime.harness.activeAgents.isEmpty {
        print("  agents: []")
      } else {
        print("  agents:")
        for agent in runtime.harness.activeAgents {
          print("    - id: \(CLI.scalar(agent.hash))")
          print("      name: \(CLI.scalar(agent.name))")
          print("      position: \(CLI.scalar(runtime.harness.agentPath(agent)))")
          print("      occupied_holdings: \(agent.holdings.occupiedRoots.count)")
        }
      }
    case "inspect":
      let query = arguments.pop()
      try arguments.requireEmpty()
      let snapshot: JSONValue
      if let query {
        snapshot = try runtime.harness.administrativeSnapshot(for: query)
      } else {
        snapshot = runtime.administrativeWorldSnapshot()
      }
      print(try JSONOutput.render(CLI.humanObjectProjection(snapshot)))
    case "export":
      try arguments.requireEmpty()
      print(try JSONOutput.render(runtime.document))
    default:
      throw MikroKhorosError.command("world operation must be show, inspect, or export")
    }
  }

  private static func worldObjectCommand(
    _ arguments: inout Arguments,
    inventory: InventoryStore,
    runtime: WorldRuntime,
    productLock: ProductStateLock,
    layout: ProductLayout
  ) throws {
    guard try arguments.require("world operation") == "object" else {
      throw MikroKhorosError.command("world object command is required")
    }
    switch try arguments.require("world object operation") {
    case "list":
      let container = try arguments.value(for: "--container").map { query in
        query == "world"
          ? runtime.harness.world.hash : try runtime.harness.resolveObject(query).hash
      }
      let type = try arguments.value(for: "--type").map(CLI.runtimeObjectType)
      let inventoryID = try arguments.value(for: "--inventory").map {
        try inventory.resolve($0).id
      }
      let deployment = try arguments.value(for: "--deployment").map {
        try runtime.resolveDeploymentID($0, inventoryID: inventoryID)
      }
      try arguments.requireEmpty()
      // This is the exact concrete-object index, not the Inventory source
      // catalog and not the root-only Using navigation.  Agent lifecycle
      // instances, owned children, nested objects, holdings, and fixed
      // attachments therefore remain discoverable by their stable ID.
      let objects = runtime.concreteObjects(
        containerID: container,
        type: type,
        packageID: nil,
        inventoryID: inventoryID,
        deploymentID: deployment
      )
      let locations = try objectLocationIndex(for: runtime)
      if objects.isEmpty {
        print("objects: []")
      } else {
        print("objects:")
        for object in objects {
          print("  - id: \(CLI.scalar(object.hash))")
          print("    type: \(CLI.scalar(CLI.humanObjectType(object.typeName)))")
          print("    name: \(CLI.scalar(object.name))")
          print("    location: \(CLI.scalar(try objectLocation(object, index: locations)))")
          print("    instance_revision: \(object.instanceRevision)")
          print(
            "    inventory: \(object.lineage.map { CLI.scalar($0.inventoryObjectID) } ?? "null")")
        }
      }
    case "show":
      let object = try runtime.exactWorldObject(arguments.require("world object id"))
      try arguments.requireEmpty()
      var values: [String: JSONValue] = [
        "administrative": CLI.humanObjectProjection(
          try runtime.harness.administrativeSnapshot(for: object.hash)
        ),
        "management": CLI.humanObjectProjection(
          try runtime.worldManagementInterface(for: object.hash)
        ),
      ]
      if let stateful = object as? RuntimeAdapterObject {
        values["adapter"] = .object([
          "id": .string(stateful.runtimeAdapterID),
          "version": .string(stateful.runtimeAdapterVersion),
          "state": .object(stateful.runtimeAdapterState),
        ])
      }
      print(try JSONOutput.render(CLI.humanObjectProjection(JSONValue.object(values))))
    case "interface":
      let id = try runtime.exactWorldObject(arguments.require("world object id")).hash
      try arguments.requireEmpty()
      print(
        try JSONOutput.render(
          CLI.humanObjectProjection(runtime.worldManagementInterface(for: id))
        )
      )
    case "action":
      try worldObjectActionCommand(
        &arguments,
        inventory: inventory,
        runtime: runtime,
        productLock: productLock,
        layout: layout
      )
    case "view":
      try worldObjectViewCommand(&arguments, runtime: runtime)
    case "move":
      let object = try runtime.exactWorldObject(arguments.require("world object id"))
      guard let destination = try arguments.value(for: "--to") else {
        throw MikroKhorosError.command("world object move requires --to")
      }
      let coordinate = try arguments.value(for: "--at").map(CLI.coordinate) ?? .origin
      let autoAdapt = arguments.flag("--auto-adapt")
      try arguments.requireEmpty()
      let actual = try runApplicationMutation(
        .worldRuntime(worldID: runtime.harness.world.hash),
        productLock: productLock,
        layout: layout,
        inventory: inventory
      ) {
        let actual = try runtime.moveWorldObject(
          objectID: object.hash,
          to: destination,
          at: coordinate,
          autoAdapt: autoAdapt
        )
        try saveWorld(runtime)
        return actual
      }
      print("object_id: \(CLI.scalar(object.hash))")
      print("destination: \(CLI.scalar(destination))")
      print("coordinate: \(CLI.scalar(actual.description))")
      print("adapted: \(actual != coordinate)")
    default:
      throw MikroKhorosError.command(
        "world object operation must be list, show, interface, action, view, or move")
    }
  }

  private static func worldObjectActionCommand(
    _ arguments: inout Arguments,
    inventory: InventoryStore,
    runtime: WorldRuntime,
    productLock: ProductStateLock,
    layout: ProductLayout
  ) throws {
    let operation = try arguments.require("world object action operation")
    let object = try runtime.exactWorldObject(arguments.require("world object id"))
    let management = try worldManagementDescriptor(from: runtime, objectID: object.hash)
    switch operation {
    case "list":
      try arguments.requireEmpty()
      let actions = management.actions.filter { $0.scope.acceptsWorld }
      if actions.isEmpty {
        print("actions: []")
      } else {
        print("actions:")
        for action in actions {
          print("  - id: \(CLI.scalar(action.id))")
          print("    summary: \(CLI.scalar(action.summary))")
          print("    mutating: \(action.mutating)")
          print("    inputs:")
          for parameter in action.parameters {
            print("      - id: \(CLI.scalar(parameter))")
            print("        type: \((action.inputTypes[parameter] ?? .text).rawValue)")
            let defaultValue =
              action.inputDefaults[parameter].map(managementInputText).map(CLI.scalar) ?? "null"
            print("        default: \(defaultValue)")
            let choices = action.inputChoices[parameter] ?? []
            print("        choices: \(CLI.scalar(choices.joined(separator: ",")))")
          }
        }
      }
    case "run":
      let actionID = try arguments.require("world object action id")
      let assignments = try arguments.repeatedValues(for: "--input")
      try arguments.requireEmpty()
      guard
        let action = management.actions.first(where: {
          $0.id == actionID && $0.scope.acceptsWorld
        })
      else {
        throw MikroKhorosError.runtime(
          "object.management_action_unknown", "the selected object does not declare this action")
      }
      let submitted = try resolveManagementInputs(assignments, action: action)
      let result: JSONValue
      if action.mutating {
        result = try runApplicationMutation(
          .worldObjectAction(worldID: runtime.harness.world.hash),
          productLock: productLock,
          layout: layout,
          inventory: inventory
        ) {
          try runtime.runWorldManagementActionAtomically(
            objectID: object.hash,
            actionID: actionID,
            inputs: action.parameters.map { submitted[$0]! },
            whileHolding: productLock
          )
        }
      } else {
        result = try runtime.runWorldManagementAction(
          objectID: object.hash,
          actionID: actionID,
          inputs: action.parameters.map { submitted[$0]! }
        )
      }
      print("object_id: \(CLI.scalar(object.hash))")
      print("action: \(CLI.scalar(actionID))")
      print("instance_revision: \(object.instanceRevision)")
      print("result: \(try inlineJSON(CLI.humanObjectProjection(result)))")
    default:
      throw MikroKhorosError.command("world object action operation must be list or run")
    }
  }

  private static func worldObjectViewCommand(
    _ arguments: inout Arguments,
    runtime: WorldRuntime
  ) throws {
    let operation = try arguments.require("world object view operation")
    let object = try runtime.exactWorldObject(arguments.require("world object id"))
    let management = try worldManagementDescriptor(from: runtime, objectID: object.hash)
    switch operation {
    case "list":
      try arguments.requireEmpty()
      let views = management.views.filter { $0.scope.acceptsWorld }
      if views.isEmpty {
        print("views: []")
      } else {
        print("views:")
        for view in views {
          print("  - id: \(CLI.scalar(view.id))")
          print("    summary: \(CLI.scalar(view.summary))")
        }
      }
    case "show":
      let viewID = try arguments.require("world object view id")
      let assignments = try arguments.repeatedValues(for: "--input")
      try arguments.requireEmpty()
      let enteredValues = try resolveManagementViewInputs(assignments)
      // Validate the CLI payload at the same bounded SDK boundary used by
      // Web and native Using hosts before handing it to the runtime adapter.
      _ = try ObjectHumanUsingViewRequest(
        worldID: runtime.harness.world.hash,
        objectID: object.hash,
        viewID: viewID,
        enteredValues: enteredValues
      )
      print(
        try JSONOutput.render(
          CLI.humanObjectProjection(
            runtime.renderWorldManagementView(
              objectID: object.hash,
              viewID: viewID,
              enteredValues: enteredValues
            )
          )))
    default:
      throw MikroKhorosError.command("world object view operation must be list or show")
    }
  }

  private static func worldManagementDescriptor(
    from runtime: WorldRuntime,
    objectID: String
  ) throws -> ObjectManagementInterface {
    // TODO(runtime-management-provider): switch to a typed native management-provider API
    // when runtime exposes it (for example, runtime.worldManagementDescriptor(for:)).
    // That API should avoid package-type dispatch and provide scope-aware action/view
    // declarations directly for concrete world objects.
    let interface = try runtime.worldManagementInterface(for: objectID)
    guard case .object(let root) = interface,
      let object = root["object"],
      case .object(let objectContract) = object
    else {
      throw MikroKhorosError.runtime(
        "object.management_interface_unavailable",
        "the selected object does not expose a management contract"
      )
    }
    let data = try JSONEncoder().encode(objectContract)
    return try JSONDecoder().decode(ObjectManagementInterface.self, from: data)
  }

  private static func writeError(_ error: Error) {
    let issue: RuntimeIssue
    if let known = error as? MikroKhorosError {
      issue = known.issue
    } else {
      issue = RuntimeIssue(code: "cli.failed", message: "command failed")
    }
    var lines = [
      "error:",
      "  code: \(CLI.scalar(String(issue.code.prefix(128))))",
      "  message: \(CLI.scalar(String(issue.message.prefix(1_024))))",
    ]
    if issue.details.isEmpty {
      lines.append("  details: {}")
    } else {
      lines.append("  details:")
      for key in issue.details.keys.sorted() {
        lines.append(
          "    \(CLI.scalar(String(key.prefix(128)))): "
            + CLI.scalar(String(issue.details[key]!.prefix(2_048)))
        )
      }
    }
    if !issue.suggestions.isEmpty {
      lines.append("  try:")
      for suggestion in issue.suggestions.prefix(16) {
        lines.append("    - \(CLI.scalar(String(suggestion.prefix(1_024))))")
      }
    }
    CommandRuntimeIO.writeError(lines.joined(separator: "\n") + "\n")
  }
}
