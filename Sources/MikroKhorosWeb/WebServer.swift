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
import NIOCore
import NIOHTTP1
import NIOPosix

#if os(Windows)
  import WinSDK
#elseif os(Linux)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

// This guard runs before the route is classified.  It must retain the
// web capability gateway's documented 64 KiB budget; the World command route
// applies its stricter 8 KiB limit only after classification in `asyncRoute`.
private let webMaximumRequestBytes = 64 * 1_024
private let webMaximumRequestLineCharacters = 8_192
private let webMaximumHeaderBytes = 16_384
private let webMaximumWorldCreationBytes = 512
private let webMaximumAgentAdditionBytes = 1_024
private let webMaximumCommandRequestBytes = 8_192
private let webMaximumCommandSourceCharacters = 4_096
private let webMaximumCapabilityRequestBytes = 64 * 1_024
private let webMaximumCapabilityStreamChunkBytes = 256 * 1_024 + 128
private let webTokenLifetime: TimeInterval = 90
private let webRequestIDHeader = "x-mikrokhoros-request-id"
private let webBindRetryDelaysMilliseconds: [Int64] = [50, 100, 200, 400, 800]
private let webListenerProbeTimeoutMilliseconds: Int64 = 250
private let webIncompleteRequestTimeoutMilliseconds: Int64 = 5_000
private let webRejectedBody = Data(#"{"error":"request_rejected"}"#.utf8)
private let webPublicErrorCodes: Set<String> = [
  "projection_unavailable",
  "product_busy",
  "capability_unavailable",
  "service_stopping",
  "contract_mismatch",
]
private let webSecurityHeaders: [String: String] = [
  "cache-control": "no-store",
  "content-security-policy":
    "default-src 'none'; script-src 'self'; style-src 'self'; font-src 'self'; "
    + "img-src 'self'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; "
    + "form-action 'none'; object-src 'none'",
  "cross-origin-opener-policy": "same-origin",
  "cross-origin-resource-policy": "same-origin",
  "permissions-policy": "camera=(), microphone=(), geolocation=(), payment=()",
  "referrer-policy": "no-referrer",
  "x-content-type-options": "nosniff",
]

/// Identifies the point at which a listener bind failed without retaining the
/// underlying platform description.  The stage and numeric code are useful to
/// an operator inspecting a startup log, while the public error remains the
/// deliberately bounded `WebServingError` value.
enum WebBindDiagnosticStage: String, Sendable {
  case initialBind = "initial-bind"
  case retryBind = "retry-bind"
}

struct WebBindDiagnostic: Equatable, Sendable {
  let stage: WebBindDiagnosticStage
  let osCode: Int32?
}

enum WebBindDiagnostics {
  private static let lock = NSLock()

  /// Formats only a fixed stage and a typed numeric code.  Do not add the
  /// address, port, socket description, or source path here: this line is
  /// intentionally safe to emit from a local startup diagnostic.
  static func redactedLine(_ diagnostic: WebBindDiagnostic) -> String {
    let code = diagnostic.osCode.map(String.init) ?? "unknown"
    return "web bind failed stage=\(diagnostic.stage.rawValue) os_code=\(code)\n"
  }

  static func emit(_ diagnostic: WebBindDiagnostic) {
    let line = redactedLine(diagnostic)
    lock.lock()
    defer { lock.unlock() }
    FileHandle.standardError.write(Data(line.utf8))
  }
}

private func webMillisecondsRemaining(until deadline: ContinuousClock.Instant) -> Int64 {
  let components = (deadline - ContinuousClock.now).components
  // `Duration` represents negative fractional values with a negative seconds
  // component and a positive attoseconds component (for example, -1.1s as
  // -2s + .9s).  Checking attoseconds alone would incorrectly resurrect an
  // expired deadline with a one-millisecond budget.
  guard
    components.seconds > 0
      || (components.seconds == 0 && components.attoseconds > 0)
  else { return 0 }
  return max(
    1,
    components.seconds * 1_000
      + components.attoseconds / 1_000_000_000_000_000
  )
}

private let webRouteKeys: Set<String> = [
  "view", "world", "container", "focus", "agent", "source", "folder", "package", "version",
  "template", "setting",
]
private let webViews: Set<String> = [
  "world", "agentManager", "inventory", "packages", "templates", "settings",
]
private let webRouteIdentityKeys: Set<String> = ["world", "container", "focus"]
private let webMaximumRouteValueCharacters = 256
private let webListenerMarkerHeader = "x-mikrokhoros-listener"
private let webListenerMarkerValue = "khoros-web/1"

public struct KhorosWebRequest: Sendable {
  public let method: String
  public let uri: String
  public let headers: [String: [String]]
  public let body: Data

  public init(
    method: String,
    uri: String,
    headers: [String: [String]] = [:],
    body: Data = Data()
  ) {
    self.method = method
    self.uri = uri
    self.headers = headers.reduce(into: [:]) { result, item in
      result[item.key.lowercased(), default: []].append(contentsOf: item.value)
    }
    self.body = body
  }
}

public struct KhorosWebResponse: Sendable, Equatable {
  public let statusCode: Int
  public let headers: [String: String]
  public let body: Data
  fileprivate let operationalErrorCode: String?
  fileprivate let operationalCause: String?

  public init(statusCode: Int, headers: [String: String] = [:], body: Data = Data()) {
    self.statusCode = statusCode
    self.headers = headers
    self.body = body
    operationalErrorCode = nil
    operationalCause = nil
  }

  fileprivate init(
    statusCode: Int,
    headers: [String: String],
    body: Data,
    operationalErrorCode: String?,
    operationalCause: String?
  ) {
    self.statusCode = statusCode
    self.headers = headers
    self.body = body
    self.operationalErrorCode = operationalErrorCode
    self.operationalCause = operationalCause
  }

  // Correlation metadata is deliberately transport-internal.  Keep the
  // public value semantics stable so callers comparing responses continue to
  // observe only the documented status, headers, and body.
  public static func == (lhs: KhorosWebResponse, rhs: KhorosWebResponse) -> Bool {
    lhs.statusCode == rhs.statusCode
      && lhs.headers == rhs.headers
      && lhs.body == rhs.body
  }
}

private final class WebStreamLifetime: @unchecked Sendable {
  private let lock = NSLock()
  private var task: Task<Void, Never>?
  private var cancellationRequested = false
  private var outputSuppressed = false

  func install(_ task: Task<Void, Never>) {
    let shouldCancel = lock.withLock {
      self.task = task
      return cancellationRequested
    }
    if shouldCancel { task.cancel() }
  }

  func cancel() {
    let task = lock.withLock { () -> Task<Void, Never>? in
      cancellationRequested = true
      outputSuppressed = true
      return self.task
    }
    task?.cancel()
  }

  /// Stops producing bytes for a quiescing connection and propagates
  /// cancellation to the owned relay/source task. A provider may still take
  /// time to observe cancellation at its transaction boundary; the request
  /// tracker retains this lifetime until the task has actually finished.
  func quiesce() {
    let task = lock.withLock { () -> Task<Void, Never>? in
      outputSuppressed = true
      return self.task
    }
    task?.cancel()
  }

  var mayYield: Bool {
    lock.withLock { !cancellationRequested && !outputSuppressed }
  }

  func drainAndWait() async {
    let task = lock.withLock { self.task }
    guard let task else { return }
    await task.value
  }

  func cancelAndWait() async {
    cancel()
    await drainAndWait()
  }
}

private struct WebSessionBoundStream: Sendable {
  let stream: AsyncThrowingStream<String, Error>
  let lifetime: WebStreamLifetime
}

private enum KhorosWebStreamRoute: Sendable {
  case response(KhorosWebResponse)
  case stream(
    headers: [String: String],
    body: AsyncThrowingStream<String, Error>,
    lifetime: WebStreamLifetime
  )
}

/// The bounded HTTP router is intentionally transport-neutral so request
/// security rules can be tested without opening a socket.
public final class KhorosWebRouter: @unchecked Sendable {
  private let projection: WorldProjectionService
  private let worldCreation: WorldCreationService
  private let agentPresence: WorldAgentPresenceService
  private let webProjections: WebProjectionService
  private let commandConsole: (any WorldCommandConsoleServing)?
  private let webCapabilities: (any WebCapabilityServing)?
  private let sessions: WebSessionStore
  private let assets: WebAssetStore
  private let stateLock = NSLock()
  private var expectedHost = "127.0.0.1:0"
  private var expectedOrigin = "http://127.0.0.1:0"
  private var expectedSessionCookieName = "khoros_session_0"

  public init(
    projection: WorldProjectionService,
    commandConsole: (any WorldCommandConsoleServing)? = nil,
    webCapabilities: (any WebCapabilityServing)? = nil,
    assets: WebAssetStore = WebAssetStore(),
    sessions: WebSessionStore = WebSessionStore()
  ) {
    self.projection = projection
    worldCreation = WorldCreationService(layout: projection.layout)
    agentPresence = WorldAgentPresenceService(layout: projection.layout, readLockTimeout: 2)
    webProjections = WebProjectionService(layout: projection.layout)
    self.commandConsole = commandConsole
    self.webCapabilities = webCapabilities
    self.assets = assets
    self.sessions = sessions
  }

  public func setEndpoint(port: Int) {
    stateLock.lock()
    expectedHost = "127.0.0.1:\(port)"
    expectedOrigin = "http://127.0.0.1:\(port)"
    expectedSessionCookieName = "khoros_session_\(port)"
    stateLock.unlock()
  }

  public func installBootstrapToken() -> String {
    sessions.installBootstrapToken()
  }

  public func route(_ request: KhorosWebRequest) -> KhorosWebResponse {
    let requestID = WebRequestID.make()
    let startedAt = ProcessInfo.processInfo.systemUptime
    let response = finalize(
      routeInternal(request),
      request: request,
      requestID: requestID,
      startedAt: startedAt
    )
    return headResponseIfNeeded(response, request: request)
  }

  /// Routes finite command-console and web capability POSTs without turning the
  /// ordinary static/projection router into an asynchronous API.
  public func routeAsync(_ request: KhorosWebRequest) async -> KhorosWebResponse {
    guard requiresAsyncRoute(request) else { return route(request) }
    let requestID = WebRequestID.make()
    let startedAt = ProcessInfo.processInfo.systemUptime
    let response = finalize(
      await asyncRoute(request),
      request: request,
      requestID: requestID,
      startedAt: startedAt
    )
    return headResponseIfNeeded(response, request: request)
  }

  fileprivate func requiresAsyncRoute(_ request: KhorosWebRequest) -> Bool {
    guard let target = parseTarget(request.uri) else { return false }
    return target.path == "/api/v1/world-command/completions"
      || target.path == "/api/v1/world-command/execute"
      || target.path == "/api/v1/web/completions"
      || target.path == "/api/v1/web/execute"
      || target.path == "/api/v1/web/prepare"
      || target.path == "/api/v1/web/commit"
      || target.path == "/api/v1/web/secret"
      || target.path == "/api/v1/web/agent-controller"
  }

  fileprivate func requiresStreamingRoute(_ request: KhorosWebRequest) -> Bool {
    guard let target = parseTarget(request.uri) else { return false }
    return target.path == "/api/v1/web/report-follow"
  }

  /// Produces the terminal response used when a decoded request arrives after
  /// the listener has entered graceful shutdown.  Authentication still uses
  /// the ordinary host/port-bound cookie check: an authenticated caller gets a
  /// safe operational envelope, while an unauthenticated caller retains the
  /// generic pre-authentication response.
  fileprivate func serviceStoppingResponse(
    for request: KhorosWebRequest
  ) -> KhorosWebResponse {
    let startedAt = ProcessInfo.processInfo.systemUptime
    let response: KhorosWebResponse
    if !validHost(request.headers) || !validOrigin(request.headers, method: request.method) {
      response = failure(400)
    } else if authenticatedSession(request.headers) != nil {
      response = operationalFailure(503, code: "service_stopping", cause: "service_stopping")
    } else {
      response = failure(400)
    }
    return headResponseIfNeeded(
      finalize(
        response,
        request: request,
        requestID: WebRequestID.make(),
        startedAt: startedAt
      ),
      request: request
    )
  }

  fileprivate func routeStream(_ request: KhorosWebRequest) async -> KhorosWebStreamRoute {
    let requestID = WebRequestID.make()
    let startedAt = ProcessInfo.processInfo.systemUptime
    let routed = await routeStreamInternal(request)
    switch routed {
    case .response(let response):
      return .response(
        finalize(
          response,
          request: request,
          requestID: requestID,
          startedAt: startedAt
        )
      )
    case .stream(var headers, let body, let lifetime):
      headers[webRequestIDHeader] = requestID
      return .stream(headers: headers, body: body, lifetime: lifetime)
    }
  }

  private func routeStreamInternal(_ request: KhorosWebRequest) async -> KhorosWebStreamRoute {
    guard request.uri.utf8.count <= webMaximumRequestLineCharacters,
      request.body.count <= webMaximumCapabilityRequestBytes
    else { return .response(failure(413)) }
    guard headerBytes(request.headers) <= webMaximumHeaderBytes else {
      return .response(failure(431))
    }
    guard validHost(request.headers), validOrigin(request.headers, method: request.method) else {
      return .response(failure(400))
    }
    guard !request.headers.keys.contains("transfer-encoding"),
      !request.headers.keys.contains("content-transfer-encoding")
    else { return .response(failure(400)) }
    if let lengths = request.headers["content-length"] {
      guard lengths.count == 1, let declared = Int(lengths[0]), declared == request.body.count
      else { return .response(failure(400)) }
    }
    guard let target = parseTarget(request.uri), target.query.isEmpty,
      target.path == "/api/v1/web/report-follow"
    else { return .response(failure(400)) }
    guard request.method.uppercased() == "POST" else { return .response(failure(405)) }
    guard let sessionID = authenticatedSession(request.headers) else {
      return .response(failure(401))
    }
    guard request.headers["content-type"]?.count == 1,
      request.headers["content-type"]?.first == "application/json"
    else { return .response(failure(415)) }
    guard let body = StrictWebRequestBody.decode(request.body, allowsSecret: false) else {
      return .response(failure(400))
    }
    guard let webCapabilities else {
      return .response(operationalFailure(503, code: "capability_unavailable"))
    }
    let context = webCapabilityContext(sessionID: sessionID)
    do {
      guard
        try webCapabilities.descriptors(in: context)
          .first(where: { $0.id == body.operationID })?.interaction == .reportStream
      else { return .response(failure(400)) }
      let stream = try await webCapabilities.reportStream(
        WebCapabilityRequest(
          capabilityID: body.operationID,
          fields: body.fields,
          exactWorldID: body.worldID,
          sessionID: sessionID,
          interaction: .reportStream
        ),
        in: context
      )
      guard let sessionExpiry = sessions.expiration(for: sessionID) else {
        return .response(failure(401))
      }
      var headers = securityHeaders
      headers["content-type"] = "text/plain; charset=utf-8"
      headers["transfer-encoding"] = "chunked"
      let bounded = sessionBoundStream(
        stream,
        sessionID: sessionID,
        expiresAt: sessionExpiry
      )
      return .stream(
        headers: headers,
        body: bounded.stream,
        lifetime: bounded.lifetime
      )
    } catch {
      return .response(webCapabilityFailure(error))
    }
  }

  private func routeInternal(_ request: KhorosWebRequest) -> KhorosWebResponse {
    guard request.uri.utf8.count <= webMaximumRequestLineCharacters,
      request.body.count <= webMaximumRequestBytes
    else { return failure(413) }
    guard headerBytes(request.headers) <= webMaximumHeaderBytes else { return failure(431) }
    guard validHost(request.headers), validOrigin(request.headers, method: request.method) else {
      return failure(400)
    }
    guard !request.headers.keys.contains(where: { $0 == "transfer-encoding" }),
      !request.headers.keys.contains(where: { $0 == "content-transfer-encoding" })
    else { return failure(400) }
    if let lengths = request.headers["content-length"] {
      guard lengths.count == 1, let declared = Int(lengths[0]), declared >= 0,
        declared == request.body.count
      else { return failure(400) }
    }

    guard let target = parseTarget(request.uri) else { return failure(400) }
    let method = request.method.uppercased()
    if method == "POST" && target.path == "/api/v1/session" {
      return session(request: request, target: target)
    }
    if method == "POST" {
      guard authenticatedSession(request.headers) != nil else { return failure(401) }
      switch target.path {
      case "/api/v1/worlds":
        return createWorld(request: request, target: target)
      case "/api/v1/world-agents":
        return addWorldAgent(request: request, target: target)
      case "/api/v1/world-command/completions", "/api/v1/world-command/execute":
        return operationalFailure(503, code: "capability_unavailable")
      case "/api/v1/web/completions", "/api/v1/web/execute",
        "/api/v1/web/prepare", "/api/v1/web/commit",
        "/api/v1/web/secret", "/api/v1/web/agent-controller",
        "/api/v1/web/report-follow":
        return operationalFailure(503, code: "capability_unavailable")
      default:
        return failure(405)
      }
    }
    guard method == "GET" || method == "HEAD" else { return failure(405) }
    guard request.body.isEmpty else { return failure(400) }
    if let lengths = request.headers["content-length"], lengths[0] != "0" {
      return failure(400)
    }
    let headOnly = method == "HEAD"

    if let asset = assets.asset(for: target.path) {
      guard target.query.isEmpty || validWebDeepLink(target) else { return failure(400) }
      return response(
        statusCode: 200,
        contentType: asset.contentType,
        body: asset.data,
        headOnly: headOnly,
        extraHeaders: target.path == "/"
          ? [webListenerMarkerHeader: webListenerMarkerValue]
          : [:]
      )
    }
    guard target.path.hasPrefix("/api/v1/") else { return failure(404) }
    guard let sessionID = authenticatedSession(request.headers) else { return failure(401) }
    guard
      target.query.isEmpty || target.path == "/api/v1/world"
        || target.path == "/api/v1/object" || target.path == "/api/v1/world-agents"
    else { return failure(400) }
    switch target.path {
    case "/api/v1/web/capabilities":
      return webCapabilityCatalog(sessionID: sessionID, headOnly: headOnly)
    case "/api/v1/agents", "/api/v1/inventory",
      "/api/v1/packages", "/api/v1/templates",
      "/api/v1/settings":
      guard target.query.isEmpty else { return failure(400) }
      return webProjection(target.path, headOnly: headOnly)
    case "/api/v1/world":
      return world(target: target, headOnly: headOnly)
    case "/api/v1/object":
      return object(target: target, headOnly: headOnly)
    case "/api/v1/world-agents":
      return worldAgentOptions(target: target, headOnly: headOnly)
    case "/api/v1/worlds":
      return failure(405)
    case "/api/v1/world-command/completions", "/api/v1/world-command/execute":
      return failure(405)
    case "/api/v1/web/completions", "/api/v1/web/execute",
      "/api/v1/web/prepare", "/api/v1/web/commit",
      "/api/v1/web/secret", "/api/v1/web/agent-controller",
      "/api/v1/web/report-follow":
      return failure(405)
    default:
      return failure(404)
    }
  }

  private func asyncRoute(_ request: KhorosWebRequest) async -> KhorosWebResponse {
    guard request.uri.utf8.count <= webMaximumRequestLineCharacters,
      request.body.count <= webMaximumRequestBytes
    else { return failure(413) }
    guard headerBytes(request.headers) <= webMaximumHeaderBytes else { return failure(431) }
    guard validHost(request.headers), validOrigin(request.headers, method: request.method) else {
      return failure(400)
    }
    guard !request.headers.keys.contains(where: { $0 == "transfer-encoding" }),
      !request.headers.keys.contains(where: { $0 == "content-transfer-encoding" })
    else { return failure(400) }
    if let lengths = request.headers["content-length"] {
      guard lengths.count == 1, let declared = Int(lengths[0]), declared >= 0,
        declared == request.body.count
      else { return failure(400) }
    }
    guard let target = parseTarget(request.uri), target.query.isEmpty else {
      return failure(400)
    }
    guard request.method.uppercased() == "POST" else { return failure(405) }
    guard let sessionID = authenticatedSession(request.headers) else { return failure(401) }
    guard request.headers["content-type"]?.count == 1,
      request.headers["content-type"]?.first == "application/json"
    else { return failure(415) }
    if target.path.hasPrefix("/api/v1/web/") {
      return await webCapabilityRoute(
        request,
        target: target,
        sessionID: sessionID
      )
    }
    guard request.body.count <= webMaximumCommandRequestBytes else { return failure(413) }
    guard let body = StrictWorldCommandBody.decode(request.body),
      InventoryIdentity.isValid(body.worldID),
      body.worldID == body.worldID.lowercased(),
      body.source.count <= webMaximumCommandSourceCharacters,
      !body.source.contains(where: { $0.isNewline || $0 == "\0" })
    else { return failure(400) }
    guard let commandConsole else {
      return operationalFailure(
        503,
        code: "capability_unavailable",
        cause: "command_console_unavailable"
      )
    }

    let commandRequest = WorldCommandConsoleRequest(
      layout: projection.layout,
      worldID: body.worldID,
      source: body.source
    )
    do {
      switch target.path {
      case "/api/v1/world-command/completions":
        return try json(await commandConsole.completions(for: commandRequest))
      case "/api/v1/world-command/execute":
        guard !body.source.trimmingCharacters(in: .whitespaces).isEmpty else {
          return failure(400)
        }
        return try json(await commandConsole.execute(commandRequest))
      default:
        return failure(404)
      }
    } catch WorldCommandConsoleServiceError.busy {
      return failure(409, cause: "command_console_busy")
    } catch WorldCommandConsoleServiceError.invalidContext {
      return failure(400, cause: "command_console_invalid_context")
    } catch {
      return operationalFailure(
        503,
        code: "capability_unavailable",
        cause: "command_console_failure"
      )
    }
  }

  private func webCapabilityCatalog(
    sessionID: String,
    headOnly: Bool
  ) -> KhorosWebResponse {
    guard let webCapabilities else {
      return operationalFailure(503, code: "capability_unavailable")
    }
    do {
      let descriptors = try webCapabilities.descriptors(
        in: webCapabilityContext(sessionID: sessionID)
      )
      guard descriptors.map(\.id).count == Set(descriptors.map(\.id)).count else {
        return operationalFailure(
          503,
          code: "capability_unavailable",
          cause: "capability_catalog_duplicate"
        )
      }
      let catalog = WebCapabilityCatalogResponse(
        capabilities: descriptors.map(WebCapabilityDescriptorResponse.init)
      )
      return try json(catalog, headOnly: headOnly)
    } catch {
      return operationalFailure(
        503,
        code: "capability_unavailable",
        cause: "capability_catalog_failure"
      )
    }
  }

  private func webProjection(
    _ path: String,
    headOnly: Bool
  ) -> KhorosWebResponse {
    do {
      switch path {
      case "/api/v1/agents":
        return try json(webProjections.agents(), headOnly: headOnly)
      case "/api/v1/inventory":
        return try json(webProjections.inventory(), headOnly: headOnly)
      case "/api/v1/packages":
        return try json(webProjections.packages(), headOnly: headOnly)
      case "/api/v1/templates":
        return try json(webProjections.templates(), headOnly: headOnly)
      case "/api/v1/settings":
        return try json(webProjections.settings(), headOnly: headOnly)
      default:
        return failure(404)
      }
    } catch let error as WebProjectionFailure {
      return operationalFailure(
        503,
        code: error.publicCode,
        cause: projectionDiagnosticCause(error)
      )
    } catch {
      return operationalFailure(
        503,
        code: "projection_unavailable",
        cause: "projection_internal_failure"
      )
    }
  }

  private func webCapabilityRoute(
    _ request: KhorosWebRequest,
    target: ParsedTarget,
    sessionID: String
  ) async -> KhorosWebResponse {
    guard request.body.count <= webMaximumCapabilityRequestBytes else {
      return failure(413)
    }
    guard request.headers["content-type"]?.count == 1,
      request.headers["content-type"]?.first == "application/json"
    else { return failure(415) }
    guard let webCapabilities else {
      return operationalFailure(503, code: "capability_unavailable")
    }
    let context = webCapabilityContext(sessionID: sessionID)
    do {
      switch target.path {
      case "/api/v1/web/completions":
        guard let body = StrictWebCompletionBody.decode(request.body) else {
          return failure(400)
        }
        let values = try await webCapabilities.completions(
          for: WebCapabilityCompletionRequest(
            capabilityID: body.operationID,
            fieldID: body.fieldID,
            source: body.source,
            fields: body.fields,
            exactWorldID: body.worldID
          ),
          in: context
        )
        return try json(WebCompletionResponse(values: values))
      case "/api/v1/web/commit":
        guard let body = StrictWebCommitBody.decode(request.body), body.confirmed else {
          return failure(400)
        }
        let result = try await webCapabilities.commit(
          WebCapabilityCommitRequest(planID: body.planID, sessionID: sessionID),
          in: context
        )
        return try json(result)
      case "/api/v1/web/execute", "/api/v1/web/prepare",
        "/api/v1/web/secret", "/api/v1/web/agent-controller":
        guard
          let body = StrictWebRequestBody.decode(
            request.body,
            allowsSecret: target.path == "/api/v1/web/secret"
          )
        else { return failure(400) }
        guard
          let mode = try webCapabilities.descriptors(in: context)
            .first(where: { $0.id == body.operationID })?.interaction
        else { return failure(400) }
        switch target.path {
        case "/api/v1/web/prepare":
          guard mode == .confirmation else { return failure(400) }
        case "/api/v1/web/secret":
          guard mode == .secret else { return failure(400) }
        case "/api/v1/web/agent-controller":
          guard mode == .agentController else { return failure(400) }
        default:
          guard ![.confirmation, .secret, .agentController, .reportStream].contains(mode)
          else { return failure(400) }
        }
        let capabilityRequest = WebCapabilityRequest(
          capabilityID: body.operationID,
          fields: body.fields,
          exactWorldID: body.worldID,
          sessionID: sessionID,
          secret: body.secret.map { Data($0.utf8) },
          interaction: mode
        )
        if mode == .confirmation {
          let plan = try await webCapabilities.prepare(capabilityRequest, in: context)
          return try json(WebCapabilityPlanResponse(plan))
        }
        let result = try await webCapabilities.execute(capabilityRequest, in: context)
        if try isDownloadCapability(body.operationID, context: context) {
          guard result.accepted else { return try json(result) }
          guard !result.outputTruncated else {
            return try json(truncatedDownloadFailure(result))
          }
          let filename = "mikrokhoros-world-export.txt"
          return response(
            statusCode: 200,
            contentType: "application/octet-stream",
            body: Data(result.standardOutput.utf8),
            extraHeaders: ["content-disposition": "attachment; filename=\"\(filename)\""]
          )
        }
        return try json(result)
      default:
        return failure(404)
      }
    } catch {
      return webCapabilityFailure(error)
    }
  }

  private func isDownloadCapability(
    _ id: String,
    context: WebCapabilityContext
  ) throws -> Bool {
    guard let webCapabilities else { return false }
    return try webCapabilities.descriptors(in: context).first(where: { $0.id == id })?
      .interaction == .download
  }

  private func truncatedDownloadFailure(
    _ result: WebCapabilityExecutionResult
  ) -> WebCapabilityExecutionResult {
    WebCapabilityExecutionResult(
      accepted: false,
      displayCommand: result.displayCommand,
      standardError:
        "The private export exceeds the browser transfer limit. "
        + "Run the displayed command in the local CLI to write the complete export.",
      exitStatus: 1,
      outputTruncated: true,
      category: .failure
    )
  }

  private func sessionBoundStream(
    _ source: AsyncThrowingStream<String, Error>,
    sessionID: String,
    expiresAt: Date
  ) -> WebSessionBoundStream {
    let lifetime = WebStreamLifetime()
    let stream = AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
      let relay = Task { [sessions] in
        await withTaskGroup(of: Void.self) { group in
          group.addTask {
            do {
              for try await chunk in source {
                guard !Task.isCancelled, sessions.contains(sessionID) else { break }
                if lifetime.mayYield { continuation.yield(chunk) }
              }
            } catch {
              if lifetime.mayYield { continuation.finish(throwing: error) }
            }
          }
          group.addTask {
            let interval = max(0, expiresAt.timeIntervalSinceNow)
            do { try await Task.sleep(for: .seconds(interval)) } catch { return }
          }
          _ = await group.next()
          group.cancelAll()
        }
        continuation.finish()
      }
      // The relay owns both its producer and expiry child tasks through the
      // task group.  Keep the owner reachable from the request handler so a
      // disconnected client or a server stop can cancel and join the relay;
      // cancellation of the outer stream iterator alone is not sufficient for
      // every AsyncThrowingStream producer.
      lifetime.install(relay)
    }
    return WebSessionBoundStream(stream: stream, lifetime: lifetime)
  }

  private func webCapabilityContext(sessionID: String) -> WebCapabilityContext {
    stateLock.withLock {
      WebCapabilityContext(
        layout: projection.layout,
        sessionID: sessionID,
        hostState: WebHostState(
          lifecycle: .running,
          address: "127.0.0.1",
          port: Int(expectedHost.split(separator: ":").last ?? "")
        )
      )
    }
  }

  private func webCapabilityFailure(_ error: Error) -> KhorosWebResponse {
    guard let error = error as? WebCapabilityError else {
      return operationalFailure(
        503,
        code: "capability_unavailable",
        cause: "capability_internal_failure"
      )
    }
    switch error {
    case .invalidSession:
      return failure(401, cause: "capability_invalid_session")
    case .busy:
      return failure(409, cause: "capability_busy")
    case .productBusy:
      return operationalFailure(
        503,
        code: "product_busy",
        cause: "capability_product_busy"
      )
    case .expiredPlan, .replayedPlan, .tamperedPlan, .invalidPlan:
      return failure(410, cause: "capability_plan_invalid")
    case .unavailable:
      return operationalFailure(
        503,
        code: "capability_unavailable",
        cause: "capability_unavailable"
      )
    case .unknownCapability, .invalidField, .missingField, .duplicateField, .invalidValue,
      .invalidWorldContext, .globalOptionsRejected, .wrongInteraction, .secretRequired,
      .secretNotAllowed:
      return failure(400)
    }
  }

  private func session(request: KhorosWebRequest, target: ParsedTarget) -> KhorosWebResponse {
    guard target.query.isEmpty,
      request.headers["content-type"]?.count == 1,
      request.headers["content-type"]?.first == "application/json",
      request.body.count <= 512,
      let token = StrictSessionBody.decode(request.body),
      token.count == 64,
      token.allSatisfy(\.isHexDigit)
    else { return failure(401) }

    // A browser can lose the response to a successful one-time exchange and
    // retry the launch URL. Once it already has a valid, port-bound session,
    // acknowledge that retry without consuming the bootstrap token again or
    // minting another session. Requests without that cookie still follow the
    // strict single-use bootstrap path below.
    guard
      let cookie = authenticatedSession(request.headers)
        ?? sessions.consumeBootstrapToken(token)
    else { return failure(401) }
    let body = Data(#"{"ok":true}"#.utf8)
    let cookieName = stateLock.withLock { expectedSessionCookieName }
    return response(
      statusCode: 200,
      contentType: "application/json",
      body: body,
      extraHeaders: [
        "set-cookie": "\(cookieName)=\(cookie); Path=/; HttpOnly; SameSite=Strict"
      ]
    )
  }

  private func createWorld(
    request: KhorosWebRequest,
    target: ParsedTarget
  ) -> KhorosWebResponse {
    guard target.query.isEmpty else { return failure(400) }
    guard request.body.count <= webMaximumWorldCreationBytes else { return failure(413) }
    guard request.headers["content-type"]?.count == 1,
      request.headers["content-type"]?.first == "application/json"
    else { return failure(415) }
    guard let name = StrictWorldCreationBody.decode(request.body) else { return failure(400) }
    do {
      let result = try worldCreation.createBareWorld(name: name)
      return try json(result, statusCode: 201)
    } catch WorldCreationError.invalidName {
      return failure(400)
    } catch {
      return operationalFailure(
        503,
        code: "capability_unavailable",
        cause: "world_creation_failure"
      )
    }
  }

  private func addWorldAgent(
    request: KhorosWebRequest,
    target: ParsedTarget
  ) -> KhorosWebResponse {
    guard target.query.isEmpty else { return failure(400) }
    guard request.body.count <= webMaximumAgentAdditionBytes else { return failure(413) }
    guard request.headers["content-type"]?.count == 1,
      request.headers["content-type"]?.first == "application/json"
    else { return failure(415) }
    guard let body = StrictWorldAgentAdditionBody.decode(request.body) else {
      return failure(400)
    }
    do {
      let result = try agentPresence.addAgent(
        worldID: body.worldID,
        agentID: body.agentID,
        coordinate: Coordinate(x: body.x, y: body.y),
        autoAdapt: body.autoAdapt
      )
      return try json(result, statusCode: 201)
    } catch WorldAgentPresenceError.invalidSelector {
      return failure(400)
    } catch WorldAgentPresenceError.alreadyPresent,
      WorldAgentPresenceError.assignedElsewhere
    {
      return failure(409)
    } catch {
      return operationalFailure(
        503,
        code: "capability_unavailable",
        cause: "world_agent_presence_failure"
      )
    }
  }

  private func world(target: ParsedTarget, headOnly: Bool) -> KhorosWebResponse {
    guard Set(target.allowedQueryKeys).isSubset(of: ["container", "focus", "world"]),
      target.queryValues.allSatisfy({ $0.value.count == 1 })
    else { return failure(400) }
    let world = target.queryValues["world"]?.first
    let container = target.queryValues["container"]?.first
    let focus = target.queryValues["focus"]?.first
    guard [world, container, focus].compactMap({ $0 }).allSatisfy(InventoryIdentity.isValid) else {
      return failure(400)
    }
    do {
      let snapshot = try projection.snapshotExact(world: world, container: container, focus: focus)
      return try json(snapshot, headOnly: headOnly)
    } catch WorldProjectionError.invalidSelector {
      return failure(400)
    } catch let error as WebProjectionFailure {
      return operationalFailure(
        503,
        code: error.publicCode,
        cause: projectionDiagnosticCause(error)
      )
    } catch {
      return operationalFailure(
        503,
        code: "projection_unavailable",
        cause: "projection_internal_failure"
      )
    }
  }

  private func object(target: ParsedTarget, headOnly: Bool) -> KhorosWebResponse {
    guard target.allowedQueryKeys == ["object", "world"],
      target.queryValues.allSatisfy({ $0.value.count == 1 }),
      let world = target.queryValues["world"]?.first,
      let object = target.queryValues["object"]?.first,
      InventoryIdentity.isValid(world), InventoryIdentity.isValid(object)
    else { return failure(400) }
    do {
      let snapshot = try projection.objectSnapshot(world: world, object: object)
      return try json(snapshot, headOnly: headOnly)
    } catch WorldProjectionError.invalidSelector {
      return failure(404)
    } catch let error as WebProjectionFailure {
      return operationalFailure(
        503,
        code: error.publicCode,
        cause: projectionDiagnosticCause(error)
      )
    } catch {
      return operationalFailure(
        503,
        code: "projection_unavailable",
        cause: "projection_internal_failure"
      )
    }
  }

  private func worldAgentOptions(
    target: ParsedTarget,
    headOnly: Bool
  ) -> KhorosWebResponse {
    guard target.allowedQueryKeys == ["world"],
      target.queryValues["world"]?.count == 1,
      let worldID = target.queryValues["world"]?.first,
      InventoryIdentity.isValid(worldID)
    else { return failure(400) }
    do {
      return try json(agentPresence.options(worldID: worldID), headOnly: headOnly)
    } catch WorldAgentPresenceError.invalidSelector {
      return failure(400)
    } catch let error as WebProjectionFailure {
      return operationalFailure(
        503,
        code: error.publicCode,
        cause: projectionDiagnosticCause(error)
      )
    } catch {
      return operationalFailure(
        503,
        code: "projection_unavailable",
        cause: "projection_internal_failure"
      )
    }
  }

  private func json<Value: Encodable>(
    _ value: Value,
    statusCode: Int = 200,
    headOnly: Bool = false
  ) throws -> KhorosWebResponse {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let body = try encoder.encode(value)
    return response(
      statusCode: statusCode,
      contentType: "application/json",
      body: body,
      headOnly: headOnly
    )
  }

  private func response(
    statusCode: Int,
    contentType: String,
    body: Data,
    headOnly: Bool = false,
    extraHeaders: [String: String] = [:]
  ) -> KhorosWebResponse {
    var headers = securityHeaders
    headers["content-type"] = contentType
    headers["content-length"] = String(body.count)
    headers.merge(extraHeaders) { _, new in new }
    return KhorosWebResponse(
      statusCode: statusCode,
      headers: headers,
      body: headOnly ? Data() : body
    )
  }

  private func failure(
    _ statusCode: Int,
    cause: String = "request_rejected"
  ) -> KhorosWebResponse {
    let response = response(
      statusCode: statusCode,
      contentType: "application/json",
      body: webRejectedBody
    )
    return KhorosWebResponse(
      statusCode: response.statusCode,
      headers: response.headers,
      body: response.body,
      operationalErrorCode: nil,
      operationalCause: cause
    )
  }

  private func operationalFailure(
    _ statusCode: Int,
    code: String,
    cause: String? = nil
  ) -> KhorosWebResponse {
    return KhorosWebResponse(
      statusCode: statusCode,
      headers: response(
        statusCode: statusCode,
        contentType: "application/json",
        body: webRejectedBody
      ).headers,
      body: webRejectedBody,
      operationalErrorCode: code,
      operationalCause: cause ?? code
    )
  }

  fileprivate func internalFailure() -> KhorosWebResponse {
    operationalFailure(
      503,
      code: "projection_unavailable",
      cause: "router_internal_failure"
    )
  }

  fileprivate func internalFailure(for request: KhorosWebRequest) -> KhorosWebResponse {
    let response = finalize(
      internalFailure(),
      request: request,
      requestID: WebRequestID.make(),
      startedAt: ProcessInfo.processInfo.systemUptime
    )
    return headResponseIfNeeded(response, request: request)
  }

  private func headResponseIfNeeded(
    _ response: KhorosWebResponse,
    request: KhorosWebRequest
  ) -> KhorosWebResponse {
    guard request.method.uppercased() == "HEAD" else { return response }
    return KhorosWebResponse(
      statusCode: response.statusCode,
      headers: response.headers,
      body: Data(),
      operationalErrorCode: response.operationalErrorCode,
      operationalCause: response.operationalCause
    )
  }

  /// Adds an opaque correlation value to every response.  Authenticated
  /// operational failures get a stable body that can be shown to a user and
  /// correlated with the redacted host-side diagnostic, while all
  /// pre-authentication failures retain the deliberately generic contract.
  private func finalize(
    _ response: KhorosWebResponse,
    request: KhorosWebRequest,
    requestID: String,
    startedAt: TimeInterval
  ) -> KhorosWebResponse {
    var headers = response.headers
    headers[webRequestIDHeader] = requestID
    // Host and Origin are part of the trust boundary.  A valid cookie carried
    // to a different authority must not turn a pre-authentication rejection
    // into an authenticated diagnostic or an operational error envelope.
    let authenticated =
      validHost(request.headers)
      && validOrigin(request.headers, method: request.method)
      && authenticatedSession(request.headers) != nil
    guard authenticated else {
      return KhorosWebResponse(
        statusCode: response.statusCode,
        headers: headers,
        body: response.body,
        operationalErrorCode: response.operationalErrorCode,
        operationalCause: response.operationalCause
      )
    }

    let requestedCode =
      response.operationalErrorCode
      ?? (response.statusCode == 503 ? "projection_unavailable" : "request_rejected")
    let code =
      webPublicErrorCodes.contains(requestedCode)
      ? requestedCode
      : (response.statusCode == 503 ? "projection_unavailable" : "request_rejected")
    let body: Data
    if response.statusCode == 503 {
      let envelope = WebErrorEnvelope(error: code, requestID: requestID)
      body = (try? JSONEncoder().encode(envelope)) ?? Data()
      headers["content-type"] = "application/json"
      headers["content-length"] = String(body.count)
    } else {
      body = response.body
    }
    if response.statusCode < 200 || response.statusCode >= 300 {
      WebRequestDiagnostics.emit(
        WebRequestDiagnostic(
          requestID: requestID,
          method: request.method,
          route: diagnosticRoute(for: request.uri),
          statusCode: response.statusCode,
          category: code,
          cause: response.operationalCause ?? code,
          durationMilliseconds: max(
            0,
            Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1_000)
          )
        )
      )
    }
    return KhorosWebResponse(
      statusCode: response.statusCode,
      headers: headers,
      body: body,
      operationalErrorCode: response.operationalErrorCode,
      operationalCause: response.operationalCause
    )
  }

  private func diagnosticRoute(for uri: String) -> String {
    guard let path = parseTarget(uri)?.path else { return "invalid" }
    switch path {
    case "/", "/styles.css", "/app.js", "/favicon.svg":
      return path
    case "/api/v1/agents", "/api/v1/inventory", "/api/v1/packages",
      "/api/v1/templates", "/api/v1/settings", "/api/v1/world",
      "/api/v1/object", "/api/v1/world-agents", "/api/v1/worlds",
      "/api/v1/web/capabilities":
      return path
    case let path where path.hasPrefix("/api/v1/web/"):
      return "/api/v1/web/*"
    case let path where path.hasPrefix("/api/v1/world-command/"):
      return "/api/v1/world-command/*"
    case let path where path.hasPrefix("/api/v1/"):
      return "/api/v1/*"
    default:
      return "other"
    }
  }

  private var securityHeaders: [String: String] {
    webSecurityHeaders
  }

  private func validHost(_ headers: [String: [String]]) -> Bool {
    stateLock.lock()
    let expected = expectedHost
    stateLock.unlock()
    return headers["host"]?.count == 1 && headers["host"]?.first == expected
  }

  private func validOrigin(_ headers: [String: [String]], method: String) -> Bool {
    guard let values = headers["origin"] else { return method.uppercased() != "POST" }
    guard values.count == 1 else { return false }
    stateLock.lock()
    let expected = expectedOrigin
    stateLock.unlock()
    return values[0] == expected
  }

  private func authenticatedSession(_ headers: [String: [String]]) -> String? {
    guard let values = headers["cookie"], values.count == 1 else { return nil }
    let cookieName = stateLock.withLock { expectedSessionCookieName }
    var sessionValue: String?
    for piece in values[0].split(separator: ";", omittingEmptySubsequences: true) {
      let pair = piece.trimmingCharacters(in: .whitespaces)
        .split(separator: "=", maxSplits: 1)
      guard pair.count == 2 else { continue }
      guard pair[0] == cookieName else { continue }
      guard sessionValue == nil else { return nil }
      sessionValue = String(pair[1])
    }
    guard let value = sessionValue,
      value.count == 64,
      value.allSatisfy(\.isHexDigit),
      sessions.contains(value)
    else { return nil }
    return value
  }

  private func parseTarget(_ uri: String) -> ParsedTarget? {
    guard !uri.isEmpty, !uri.contains("#"), uri.first == "/" else { return nil }
    let parts = uri.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
    let rawPath = String(parts[0])
    guard !rawPath.isEmpty, !rawPath.contains("\\"),
      !rawPath.lowercased().contains("%2f"),
      !rawPath.lowercased().contains("%5c"),
      !rawPath.lowercased().contains("%00"),
      let path = rawPath.removingPercentEncoding,
      path.unicodeScalars.allSatisfy({ $0.value >= 0x20 }),
      !path.contains("//"),
      !path.split(separator: "/", omittingEmptySubsequences: false).contains("..")
    else { return nil }
    let rawQuery = parts.count == 2 ? String(parts[1]) : ""
    var queryValues: [String: [String]] = [:]
    if !rawQuery.isEmpty {
      for component in rawQuery.split(separator: "&", omittingEmptySubsequences: false) {
        let pair = component.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        guard pair.count == 2, let key = String(pair[0]).removingPercentEncoding,
          let value = String(pair[1]).removingPercentEncoding,
          !key.isEmpty, !key.contains("."), !value.contains(where: \.isNewline)
        else { return nil }
        queryValues[key, default: []].append(value)
      }
    }
    return ParsedTarget(path: path, queryValues: queryValues)
  }

  /// Client routes are allowed only on the root document. Static assets retain
  /// their query-free contract so route parameters cannot broaden asset serving.
  private func validWebDeepLink(_ target: ParsedTarget) -> Bool {
    guard target.path == "/", !target.queryValues.isEmpty else { return false }
    for (key, values) in target.queryValues {
      guard webRouteKeys.contains(key), values.count == 1,
        let value = values.first,
        !value.isEmpty,
        value.count <= webMaximumRouteValueCharacters,
        !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
      else { return false }
      if key == "view" && !webViews.contains(value) { return false }
      if webRouteIdentityKeys.contains(key), !InventoryIdentity.isValid(value) {
        return false
      }
    }
    return true
  }

  private func headerBytes(_ headers: [String: [String]]) -> Int {
    headers.reduce(0) { total, pair in
      total + pair.key.utf8.count + pair.value.reduce(0) { $0 + $1.utf8.count }
    }
  }
}

public typealias WebRouter = KhorosWebRouter
public typealias WebRequest = KhorosWebRequest
public typealias WebResponse = KhorosWebResponse

private struct WebErrorEnvelope: Encodable {
  let error: String
  let requestID: String

  enum CodingKeys: String, CodingKey {
    case error
    case requestID = "request_id"
  }
}

private func projectionDiagnosticCause(_ failure: WebProjectionFailure) -> String {
  switch failure {
  case .productBusy:
    "projection_product_busy"
  case .notInitialized:
    "projection_not_initialized"
  case .invalidRequiredState:
    "projection_invalid_required_state"
  case .missingRequiredResource:
    "projection_missing_required_resource"
  case .internalFailure:
    "projection_internal_failure"
  }
}

private enum WebRequestID {
  static func make() -> String {
    String(WebRandomToken.make().prefix(24))
  }
}

/// The host-side failure record deliberately contains only bounded transport
/// metadata.  In particular, it never stores the request URI (which can carry
/// selectors), headers, body, persisted product values, or filesystem paths.
private struct WebRequestDiagnostic: Sendable {
  let requestID: String
  let method: String
  let route: String
  let statusCode: Int
  let category: String
  let cause: String
  let durationMilliseconds: Int
}

private enum WebRequestDiagnostics {
  private static let lock = NSLock()
  private static let publicCategories: Set<String> = [
    "projection_unavailable", "product_busy", "capability_unavailable",
    "service_stopping", "contract_mismatch", "request_rejected",
  ]
  private static let internalCauses: Set<String> = [
    "router_internal_failure",
    "service_stopping",
    "contract_mismatch",
    "projection_product_busy",
    "projection_not_initialized",
    "projection_invalid_required_state",
    "projection_missing_required_resource",
    "projection_internal_failure",
    "projection_catalog_failure",
    "capability_unavailable",
    "capability_catalog_duplicate",
    "capability_catalog_failure",
    "capability_invalid_session",
    "capability_busy",
    "capability_product_busy",
    "capability_plan_invalid",
    "capability_internal_failure",
    "command_console_busy",
    "command_console_invalid_context",
    "command_console_unavailable",
    "command_console_failure",
    "world_creation_failure",
    "world_agent_presence_failure",
    "request_rejected",
  ]

  static func emit(_ diagnostic: WebRequestDiagnostic) {
    let method = String(
      diagnostic.method.uppercased().prefix(16).map { character in
        character.isLetter || character.isNumber || character == "-" ? character : "_"
      }
    )
    let category =
      publicCategories.contains(diagnostic.category)
      ? diagnostic.category
      : "projection_unavailable"
    let cause =
      internalCauses.contains(diagnostic.cause)
      ? diagnostic.cause
      : "internal_failure"
    let line =
      "web request failed id=\(diagnostic.requestID) method=\(method) "
      + "route=\(diagnostic.route) status=\(diagnostic.statusCode) "
      + "category=\(category) cause=\(cause) "
      + "duration_ms=\(diagnostic.durationMilliseconds)\n"
    lock.lock()
    defer { lock.unlock() }
    FileHandle.standardError.write(Data(line.utf8))
  }
}

public final class WebAssetStore: @unchecked Sendable {
  public struct Asset: Sendable {
    public let data: Data
    public let contentType: String

    public init(data: Data, contentType: String) {
      self.data = data
      self.contentType = contentType
    }
  }

  private let bundle: Bundle?
  private let phosphorIcons: [String: String] = [
    "archive": "ph-archive",
    "arrow-elbow-down-left": "ph-arrow-elbow-down-left",
    "arrow-left": "ph-arrow-left",
    "arrow-square-out": "ph-arrow-square-out",
    "bell": "ph-bell",
    "caret-down": "ph-caret-down",
    "check": "ph-check",
    "circle-notch": "ph-circle-notch",
    "crosshair": "ph-crosshair",
    "cube": "ph-cube",
    "dots-three": "ph-dots-three",
    "eye": "ph-eye",
    "file-text": "ph-file-text",
    "gear-six": "ph-gear-six",
    "globe": "ph-globe",
    "info": "ph-info",
    "magnifying-glass": "ph-magnifying-glass",
    "magnifying-glass-minus": "ph-magnifying-glass-minus",
    "magnifying-glass-plus": "ph-magnifying-glass-plus",
    "package": "ph-package",
    "plus": "ph-plus",
    "push-pin": "ph-push-pin",
    "shield": "ph-shield",
    "sidebar-simple": "ph-sidebar-simple",
    "user-plus": "ph-user-plus",
    "x": "ph-x",
  ]
  private let identityShapes: [String: String] = [
    "heart": "identity-heart-fill",
    "hexagon": "identity-hexagon-fill",
    "pentagon": "identity-pentagon-fill",
    "seal": "identity-seal-fill",
    "shield": "identity-shield-fill",
    "square": "identity-square-fill",
    "star": "identity-star-fill",
    "triangle": "identity-triangle-fill",
  ]

  public init() {
    bundle = WebAssetContract.resourceBundle()
  }

  public init(bundle: Bundle) {
    self.bundle = bundle
  }

  public func asset(for path: String) -> Asset? {
    let resource: (name: String, extension: String, subdirectory: String?, type: String)?
    switch path {
    case "/": resource = ("index", "html", nil, "text/html; charset=utf-8")
    case "/styles.css": resource = ("styles", "css", nil, "text/css; charset=utf-8")
    case "/app.js": resource = ("app", "js", nil, "text/javascript; charset=utf-8")
    case "/fonts/google-sans-flex.woff2":
      resource = ("google-sans-flex-latin", "woff2", "fonts", "font/woff2")
    case "/fonts/google-sans-flex-latin.woff2":
      resource = ("google-sans-flex-latin", "woff2", "fonts", "font/woff2")
    case "/fonts/google-sans-flex-latin-ext.woff2":
      resource = ("google-sans-flex-latin-ext", "woff2", "fonts", "font/woff2")
    case "/fonts/google-sans-flex-vietnamese.woff2":
      resource = ("google-sans-flex-vietnamese", "woff2", "fonts", "font/woff2")
    default:
      let phosphorPrefix = "/icons/phosphor/"
      let identityPrefix = "/identity-shapes/"
      if path.hasPrefix(phosphorPrefix), path.hasSuffix(".svg") {
        let name = String(path.dropFirst(phosphorPrefix.count).dropLast(4))
        guard let resourceName = phosphorIcons[name] else { return nil }
        resource = (resourceName, "svg", "icons/phosphor", "image/svg+xml")
      } else if path.hasPrefix(identityPrefix), path.hasSuffix(".svg") {
        let name = String(path.dropFirst(identityPrefix.count).dropLast(4))
        guard let resourceName = identityShapes[name] else { return nil }
        resource = (resourceName, "svg", "identity-shapes", "image/svg+xml")
      } else {
        return nil
      }
    }
    guard let resource, let url = resourceURL(resource), let data = try? Data(contentsOf: url)
    else { return nil }
    return Asset(data: data, contentType: resource.type)
  }

  private func resourceURL(
    _ resource: (name: String, extension: String, subdirectory: String?, type: String)
  ) -> URL? {
    guard let bundle else { return nil }
    // SwiftPM may flatten processed resources into the bundle root. Keep the
    // subdirectory lookup as a fallback for manually assembled bundles and
    // older SwiftPM layouts, while resolving the packaged product reliably.
    return bundle.url(
      forResource: resource.name,
      withExtension: resource.extension,
      subdirectory: nil
    )
      ?? resource.subdirectory.flatMap {
        bundle.url(
          forResource: resource.name,
          withExtension: resource.extension,
          subdirectory: $0
        )
      }
  }
}

public final class WebSessionStore: @unchecked Sendable {
  private let lock = NSLock()
  private var bootstrapToken: (value: String, expiresAt: Date)?
  private var sessionTokens: [String: Date] = [:]

  public init() {}

  public func installBootstrapToken(now: Date = Date()) -> String {
    let token = WebRandomToken.make()
    lock.lock()
    bootstrapToken = (token, now.addingTimeInterval(webTokenLifetime))
    lock.unlock()
    return token
  }

  public func consumeBootstrapToken(_ value: String, now: Date = Date()) -> String? {
    lock.lock()
    defer { lock.unlock() }
    guard let bootstrapToken, bootstrapToken.value == value, bootstrapToken.expiresAt > now else {
      return nil
    }
    self.bootstrapToken = nil
    let session = WebRandomToken.make()
    sessionTokens[session] = now.addingTimeInterval(8 * 60 * 60)
    return session
  }

  public func contains(_ value: String, now: Date = Date()) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard let expiresAt = sessionTokens[value], expiresAt > now else {
      sessionTokens.removeValue(forKey: value)
      return false
    }
    return true
  }

  public func expiration(for value: String, now: Date = Date()) -> Date? {
    lock.lock()
    defer { lock.unlock() }
    guard let expiresAt = sessionTokens[value], expiresAt > now else {
      sessionTokens.removeValue(forKey: value)
      return nil
    }
    return expiresAt
  }

  public func invalidateAll() {
    lock.lock()
    bootstrapToken = nil
    sessionTokens.removeAll()
    lock.unlock()
  }
}

private enum WebRandomToken {
  static func make() -> String {
    var generator = SystemRandomNumberGenerator()
    var bytes = [UInt8](repeating: 0, count: 32)
    for index in bytes.indices { bytes[index] = generator.next() }
    return bytes.map { String(format: "%02x", $0) }.joined()
  }
}

private struct WebCapabilityCatalogResponse: Encodable {
  let capabilities: [WebCapabilityDescriptorResponse]
}

private struct WebCapabilityDescriptorResponse: Encodable {
  let id: String
  let command: String
  let summary: String
  let view: String
  let section: String
  let scope: String
  let mode: String
  let enabled: Bool
  let fields: [WebCapabilityFieldResponse]
  let refreshTargets: [String]
  let successTestID: String
  let failureTestID: String

  init(_ descriptor: WebCapabilityDescriptor) {
    id = descriptor.id
    command = descriptor.syntax
    summary = descriptor.summary
    view = descriptor.placement.rawValue
    section = descriptor.section
    scope = descriptor.scope.rawValue
    mode = descriptor.interaction.rawValue
    enabled = descriptor.enabled
    fields = descriptor.fields.map(WebCapabilityFieldResponse.init)
    refreshTargets = descriptor.refreshTargets.map(\.rawValue)
    successTestID = descriptor.successTestID
    failureTestID = descriptor.failureTestID
  }
}

private struct WebCapabilityFieldResponse: Encodable {
  let id: String
  let label: String
  let help: String
  let syntax: String
  let cardinality: String
  let completion: String
  let historyPolicy: String
  let defaultValue: String?
  let choices: [String]

  init(_ field: WebCapabilityField) {
    id = field.id
    label = field.label
    help = field.help
    switch field.syntax {
    case .positional:
      syntax = "positional"
    case .option(let spelling):
      syntax = "option \(spelling)"
    case .flag(let spelling):
      syntax = "flag \(spelling)"
    }
    cardinality = field.cardinality.rawValue
    completion = field.completion.canonicalKind
    historyPolicy = field.historyPolicy.rawValue
    defaultValue = field.safeDefault
    if case .choices(let values) = field.completion { choices = values } else { choices = [] }
  }
}

private struct WebCapabilityPlanResponse: Encodable {
  let planID: String
  let operationID: String
  let expiresAt: Date
  let command: String
  let summary: String

  init(_ plan: WebCapabilityPlan) {
    planID = plan.planID
    operationID = plan.capabilityID
    expiresAt = plan.expiresAt
    command = plan.commandSummary
    summary = plan.consequenceSummary
  }
}

private struct WebCompletionResponse: Encodable {
  let values: [WebCapabilityCompletionValue]
}

private struct StrictWebRequestBody {
  let operationID: String
  let worldID: String?
  let fields: [String: [String]]
  let secret: String?

  static func decode(_ data: Data, allowsSecret: Bool) -> StrictWebRequestBody? {
    guard let object = StrictJSONDocument.object(data) else { return nil }
    var allowed = Set(["fields", "operationID", "worldID"])
    if allowsSecret { allowed.insert("secret") }
    guard Set(object.keys).isSubset(of: allowed),
      let operationID = boundedString(object["operationID"], maximum: 256),
      let fields = fields(object["fields"])
    else { return nil }
    let worldID: String?
    if let value = object["worldID"] {
      guard let decoded = boundedString(value, maximum: 64) else { return nil }
      worldID = decoded
    } else {
      worldID = nil
    }
    let secret: String?
    if let value = object["secret"] {
      guard allowsSecret, let decoded = boundedString(value, maximum: 16_384) else { return nil }
      secret = decoded
    } else {
      secret = nil
    }
    return StrictWebRequestBody(
      operationID: operationID,
      worldID: worldID,
      fields: fields,
      secret: secret
    )
  }

  fileprivate static func boundedString(_ value: Any?, maximum: Int) -> String? {
    guard let value = value as? String,
      !value.isEmpty,
      value.count <= maximum,
      !value.contains("\0")
    else { return nil }
    return value
  }

  fileprivate static func fields(_ value: Any?) -> [String: [String]]? {
    guard let value else { return [:] }
    guard let object = value as? [String: Any], object.count <= 128 else { return nil }
    var result: [String: [String]] = [:]
    for (key, raw) in object {
      guard !key.isEmpty, key.count <= 128,
        let values = raw as? [Any], values.count <= 64
      else { return nil }
      var decoded: [String] = []
      for item in values {
        guard let string = item as? String,
          string.count <= 16_384,
          !string.contains("\0")
        else { return nil }
        decoded.append(string)
      }
      result[key] = decoded
    }
    return result
  }
}

private struct StrictWebCompletionBody {
  let operationID: String
  let fieldID: String
  let source: String
  let worldID: String?
  let fields: [String: [String]]

  static func decode(_ data: Data) -> StrictWebCompletionBody? {
    guard let object = StrictJSONDocument.object(data),
      Set(object.keys).isSubset(of: ["fieldID", "fields", "operationID", "source", "worldID"]),
      let operationID = StrictWebRequestBody.boundedString(
        object["operationID"], maximum: 256
      ),
      let fieldID = StrictWebRequestBody.boundedString(object["fieldID"], maximum: 128),
      let fields = StrictWebRequestBody.fields(object["fields"])
    else { return nil }
    let source: String
    if let raw = object["source"] {
      guard let decoded = raw as? String, decoded.count <= 1_024, !decoded.contains("\0") else {
        return nil
      }
      source = decoded
    } else {
      source = ""
    }
    let worldID: String?
    if let raw = object["worldID"] {
      guard let decoded = StrictWebRequestBody.boundedString(raw, maximum: 64) else {
        return nil
      }
      worldID = decoded
    } else {
      worldID = nil
    }
    return StrictWebCompletionBody(
      operationID: operationID,
      fieldID: fieldID,
      source: source,
      worldID: worldID,
      fields: fields
    )
  }
}

private struct StrictWebCommitBody {
  let planID: String
  let confirmed: Bool

  static func decode(_ data: Data) -> StrictWebCommitBody? {
    guard let object = StrictJSONDocument.object(data),
      Set(object.keys) == ["confirmed", "planID"],
      let planID = StrictWebRequestBody.boundedString(object["planID"], maximum: 64),
      let confirmed = object["confirmed"] as? Bool
    else { return nil }
    return StrictWebCommitBody(planID: planID, confirmed: confirmed)
  }
}

/// Validates every JSON object before Foundation materializes it so literal or
/// escaped duplicate members are rejected at every nesting depth.
private struct StrictJSONDocument {
  private static let maximumDepth = 64
  private static let maximumNodes = 4_096

  private let bytes: [UInt8]
  private var index = 0
  private var remainingNodes = Self.maximumNodes

  private init(_ data: Data) { bytes = Array(data) }

  static func object(_ data: Data) -> [String: Any]? {
    var parser = StrictJSONDocument(data)
    parser.skipWhitespace()
    guard parser.value(depth: 0), parser.finished else { return nil }
    guard let value = try? JSONSerialization.jsonObject(with: data),
      let object = value as? [String: Any]
    else { return nil }
    return object
  }

  private var finished: Bool {
    var copy = self
    copy.skipWhitespace()
    return copy.index == copy.bytes.count
  }

  private mutating func value(depth: Int) -> Bool {
    skipWhitespace()
    guard depth <= Self.maximumDepth, index < bytes.count, remainingNodes > 0 else {
      return false
    }
    remainingNodes -= 1
    switch bytes[index] {
    case 0x7B: return object(depth: depth)
    case 0x5B: return array(depth: depth)
    case 0x22: return jsonString() != nil
    case 0x74: return consumeSequence([0x74, 0x72, 0x75, 0x65])
    case 0x66: return consumeSequence([0x66, 0x61, 0x6C, 0x73, 0x65])
    case 0x6E: return consumeSequence([0x6E, 0x75, 0x6C, 0x6C])
    default: return number()
    }
  }

  private mutating func object(depth: Int) -> Bool {
    guard consume(0x7B) else { return false }
    skipWhitespace()
    var keys: Set<String> = []
    if consume(0x7D) { return true }
    while true {
      guard let key = jsonString(), keys.insert(key).inserted else { return false }
      skipWhitespace()
      guard consume(0x3A), value(depth: depth + 1) else { return false }
      skipWhitespace()
      if consume(0x7D) { return true }
      guard consume(0x2C) else { return false }
      skipWhitespace()
    }
  }

  private mutating func array(depth: Int) -> Bool {
    guard consume(0x5B) else { return false }
    skipWhitespace()
    if consume(0x5D) { return true }
    while true {
      guard value(depth: depth + 1) else { return false }
      skipWhitespace()
      if consume(0x5D) { return true }
      guard consume(0x2C) else { return false }
      skipWhitespace()
    }
  }

  private mutating func number() -> Bool {
    let start = index
    _ = consume(0x2D)
    guard index < bytes.count else {
      index = start
      return false
    }
    if consume(0x30) {
      if index < bytes.count, (0x30...0x39).contains(bytes[index]) {
        index = start
        return false
      }
    } else {
      guard index < bytes.count, (0x31...0x39).contains(bytes[index]) else {
        index = start
        return false
      }
      index += 1
      while index < bytes.count, (0x30...0x39).contains(bytes[index]) { index += 1 }
    }
    if consume(0x2E) {
      guard index < bytes.count, (0x30...0x39).contains(bytes[index]) else {
        index = start
        return false
      }
      while index < bytes.count, (0x30...0x39).contains(bytes[index]) { index += 1 }
    }
    if index < bytes.count, bytes[index] == 0x65 || bytes[index] == 0x45 {
      index += 1
      if index < bytes.count, bytes[index] == 0x2B || bytes[index] == 0x2D { index += 1 }
      guard index < bytes.count, (0x30...0x39).contains(bytes[index]) else {
        index = start
        return false
      }
      while index < bytes.count, (0x30...0x39).contains(bytes[index]) { index += 1 }
    }
    return index > start
  }

  private mutating func jsonString() -> String? {
    guard index < bytes.count, bytes[index] == 0x22 else { return nil }
    let start = index
    index += 1
    while index < bytes.count {
      let byte = bytes[index]
      if byte == 0x22 {
        index += 1
        return try? JSONDecoder().decode(
          String.self,
          from: Data(bytes[start..<index])
        )
      }
      if byte < 0x20 { return nil }
      if byte == 0x5C {
        index += 1
        guard index < bytes.count else { return nil }
        if bytes[index] == 0x75 {
          guard index + 4 < bytes.count,
            bytes[(index + 1)...(index + 4)].allSatisfy(Self.isHexDigit)
          else { return nil }
          index += 5
          continue
        }
        guard
          [0x22, 0x2F, 0x5C, 0x62, 0x66, 0x6E, 0x72, 0x74]
            .contains(bytes[index])
        else { return nil }
      }
      index += 1
    }
    return nil
  }

  private mutating func skipWhitespace() {
    while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) {
      index += 1
    }
  }

  private mutating func consume(_ byte: UInt8) -> Bool {
    guard index < bytes.count, bytes[index] == byte else { return false }
    index += 1
    return true
  }

  private mutating func consumeSequence(_ sequence: [UInt8]) -> Bool {
    guard index + sequence.count <= bytes.count,
      Array(bytes[index..<(index + sequence.count)]) == sequence
    else { return false }
    index += sequence.count
    return true
  }

  private static func isHexDigit(_ byte: UInt8) -> Bool {
    (0x30...0x39).contains(byte)
      || (0x41...0x46).contains(byte)
      || (0x61...0x66).contains(byte)
  }
}

private struct StrictSessionBody {
  static func decode(_ data: Data) -> String? {
    guard let object = StrictJSONPrimitiveObject.decode(data), object.count == 1,
      let value = object["token"], case .string(let token) = value
    else { return nil }
    return token
  }
}

private struct StrictWorldCreationBody {
  static func decode(_ data: Data) -> String? {
    guard let object = StrictJSONPrimitiveObject.decode(data), object.count == 1,
      let value = object["name"], case .string(let name) = value
    else { return nil }
    return name
  }
}

private struct StrictWorldAgentAdditionBody {
  let worldID: String
  let agentID: String
  let x: Int
  let y: Int
  let autoAdapt: Bool

  static func decode(_ data: Data) -> StrictWorldAgentAdditionBody? {
    guard let object = StrictJSONPrimitiveObject.decode(data),
      Set(object.keys) == ["agentID", "autoAdapt", "worldID", "x", "y"],
      let worldValue = object["worldID"], case .string(let worldID) = worldValue,
      let agentValue = object["agentID"], case .string(let agentID) = agentValue,
      let xValue = object["x"], case .integer(let x) = xValue,
      let yValue = object["y"], case .integer(let y) = yValue,
      let adaptValue = object["autoAdapt"], case .boolean(let autoAdapt) = adaptValue
    else { return nil }
    return StrictWorldAgentAdditionBody(
      worldID: worldID,
      agentID: agentID,
      x: x,
      y: y,
      autoAdapt: autoAdapt
    )
  }
}

private struct StrictWorldCommandBody {
  let worldID: String
  let source: String

  static func decode(_ data: Data) -> StrictWorldCommandBody? {
    guard let object = StrictJSONPrimitiveObject.decode(data),
      Set(object.keys) == ["source", "worldID"],
      let worldValue = object["worldID"], case .string(let worldID) = worldValue,
      let sourceValue = object["source"], case .string(let source) = sourceValue
    else { return nil }
    return StrictWorldCommandBody(worldID: worldID, source: source)
  }
}

/// A bounded primitive-only JSON object reader. Foundation's general JSON object
/// representation folds duplicate members, so state-bearing browser requests use
/// this small parser to reject literal and escaped duplicates before decoding.
private enum StrictJSONPrimitive {
  case string(String)
  case integer(Int)
  case boolean(Bool)
}

private struct StrictJSONPrimitiveObject {
  private let bytes: [UInt8]
  private var index = 0

  private init(_ data: Data) {
    bytes = Array(data)
  }

  static func decode(_ data: Data) -> [String: StrictJSONPrimitive]? {
    var parser = StrictJSONPrimitiveObject(data)
    return parser.decode()
  }

  private mutating func decode() -> [String: StrictJSONPrimitive]? {
    skipWhitespace()
    guard consume(0x7B) else { return nil }  // {
    skipWhitespace()
    var object: [String: StrictJSONPrimitive] = [:]
    if consume(0x7D) {  // }
      skipWhitespace()
      return index == bytes.count ? object : nil
    }
    while true {
      guard let key = jsonString(), object[key] == nil else { return nil }
      skipWhitespace()
      guard consume(0x3A) else { return nil }  // :
      skipWhitespace()
      guard let value = primitive() else { return nil }
      object[key] = value
      skipWhitespace()
      if consume(0x7D) { break }  // }
      guard consume(0x2C) else { return nil }  // ,
      skipWhitespace()
    }
    skipWhitespace()
    guard index == bytes.count else { return nil }
    return object
  }

  private mutating func primitive() -> StrictJSONPrimitive? {
    guard index < bytes.count else { return nil }
    if bytes[index] == 0x22 {
      return jsonString().map(StrictJSONPrimitive.string)
    }
    if consumeSequence([0x74, 0x72, 0x75, 0x65]) {  // true
      return .boolean(true)
    }
    if consumeSequence([0x66, 0x61, 0x6C, 0x73, 0x65]) {  // false
      return .boolean(false)
    }
    return jsonInteger().map(StrictJSONPrimitive.integer)
  }

  private mutating func jsonInteger() -> Int? {
    let start = index
    _ = consume(0x2D)  // -
    guard index < bytes.count else {
      index = start
      return nil
    }
    if bytes[index] == 0x30 {
      index += 1
      if index < bytes.count, (0x30...0x39).contains(bytes[index]) {
        index = start
        return nil
      }
    } else {
      guard (0x31...0x39).contains(bytes[index]) else {
        index = start
        return nil
      }
      index += 1
      while index < bytes.count, (0x30...0x39).contains(bytes[index]) { index += 1 }
    }
    guard let value = Int(String(decoding: bytes[start..<index], as: UTF8.self)) else {
      index = start
      return nil
    }
    return value
  }

  private mutating func jsonString() -> String? {
    guard index < bytes.count, bytes[index] == 0x22 else { return nil }
    let start = index
    index += 1
    while index < bytes.count {
      let byte = bytes[index]
      if byte == 0x22 {
        index += 1
        let data = Data(bytes[start..<index])
        return try? JSONDecoder().decode(String.self, from: data)
      }
      if byte < 0x20 { return nil }
      if byte == 0x5C {
        index += 1
        guard index < bytes.count else { return nil }
        let escape = bytes[index]
        if escape == 0x75 {
          guard index + 4 < bytes.count,
            bytes[(index + 1)...(index + 4)].allSatisfy(Self.isHexDigit)
          else { return nil }
          index += 5
          continue
        }
        guard [0x22, 0x2F, 0x5C, 0x62, 0x66, 0x6E, 0x72, 0x74].contains(escape)
        else { return nil }
      }
      index += 1
    }
    return nil
  }

  private mutating func skipWhitespace() {
    while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) {
      index += 1
    }
  }

  private mutating func consume(_ byte: UInt8) -> Bool {
    guard index < bytes.count, bytes[index] == byte else { return false }
    index += 1
    return true
  }

  private mutating func consumeSequence(_ sequence: [UInt8]) -> Bool {
    guard index + sequence.count <= bytes.count,
      Array(bytes[index..<(index + sequence.count)]) == sequence
    else { return false }
    index += sequence.count
    return true
  }

  private static func isHexDigit(_ byte: UInt8) -> Bool {
    (0x30...0x39).contains(byte)
      || (0x41...0x46).contains(byte)
      || (0x61...0x66).contains(byte)
  }
}

private struct ParsedTarget {
  let path: String
  let queryValues: [String: [String]]

  var query: String { queryValues.isEmpty ? "" : "present" }
  var allowedQueryKeys: [String] { queryValues.keys.sorted() }
}

private func protocolHTTPHeaders(requestID: String, bodyLength: Int) -> HTTPHeaders {
  var headers = HTTPHeaders()
  for (name, value) in webSecurityHeaders {
    headers.add(name: name, value: value)
  }
  headers.add(name: webRequestIDHeader, value: requestID)
  headers.add(name: "content-type", value: "application/json")
  headers.add(name: "content-length", value: String(bodyLength))
  headers.add(name: "connection", value: "close")
  return headers
}

private final class KhorosHTTPHandler: ChannelInboundHandler, @unchecked Sendable {
  typealias InboundIn = HTTPServerRequestPart
  typealias OutboundOut = HTTPServerResponsePart

  private let router: KhorosWebRouter
  private let threadPool: NIOThreadPool
  private let connections: WebConnectionRegistry
  private let requestTasks: WebRequestTaskTracker
  private var requestHead: HTTPRequestHead?
  private var body = Data()
  private var responseInFlight = false
  private var streamTask: Task<Void, Never>?
  private var streamLifetime: WebStreamLifetime?
  private var pendingTaskIDs: Set<UUID> = []
  private var pendingWorkIDs: Set<UUID> = []
  private var protocolErrorPending = false
  private var quiescing = false
  private var requestGeneration: UInt64 = 0
  private var requestDeadlineTask: Scheduled<Void>?
  private var streamResponseStarted = false

  init(
    router: KhorosWebRouter,
    threadPool: NIOThreadPool,
    connections: WebConnectionRegistry
  ) {
    self.router = router
    self.threadPool = threadPool
    self.connections = connections
    requestTasks = connections.requestTasks
  }

  func channelRead(context: ChannelHandlerContext, data: NIOAny) {
    switch Self.unwrapInboundIn(data) {
    case .head(let head):
      guard !protocolErrorPending else {
        context.close(promise: nil)
        return
      }
      guard !quiescing else {
        rejectServiceStopping(request: head, context: context)
        return
      }
      guard requestHead == nil, !responseInFlight else {
        rejectProtocolRequest(statusCode: 400, request: head, context: context)
        return
      }
      requestGeneration &+= 1
      requestHead = head
      body.removeAll(keepingCapacity: true)
      context.pipeline.fireUserInboundEventTriggered(
        KhorosHTTPReadTimeoutEvent.messageStarted
      )
      scheduleRequestDeadline(context: context)
      if head.uri.utf8.count > webMaximumRequestLineCharacters {
        rejectProtocolRequest(statusCode: 413, request: head, context: context)
      } else if headerBytes(head.headers) > webMaximumHeaderBytes {
        rejectProtocolRequest(statusCode: 431, request: head, context: context)
      } else {
        let lengths = head.headers["content-length"]
        if lengths.count == 1,
          let declared = Int(lengths[0]),
          declared > webMaximumRequestBytes
        {
          rejectProtocolRequest(statusCode: 413, request: head, context: context)
        }
      }
    case .body(var buffer):
      guard !protocolErrorPending else { return }
      guard let request = requestHead else {
        context.close(promise: nil)
        return
      }
      let count = buffer.readableBytes
      guard body.count + count <= webMaximumRequestBytes,
        let bytes = buffer.readBytes(length: count)
      else {
        rejectProtocolRequest(
          statusCode: 413,
          request: request,
          context: context
        )
        return
      }
      body.append(contentsOf: bytes)
    case .end:
      guard !protocolErrorPending else { return }
      guard let head = requestHead else {
        context.close(promise: nil)
        return
      }
      context.pipeline.fireUserInboundEventTriggered(
        KhorosHTTPReadTimeoutEvent.messageCompleted
      )
      cancelRequestDeadline()
      requestHead = nil
      responseInFlight = true
      let generation = requestGeneration
      streamResponseStarted = false
      var requestHeaders: [String: [String]] = [:]
      for header in head.headers {
        requestHeaders[header.name.lowercased(), default: []].append(header.value)
      }
      let request = KhorosWebRequest(
        method: head.method.rawValue,
        uri: head.uri,
        headers: requestHeaders,
        body: body
      )
      let eventLoop = context.eventLoop
      let contextBox = HandlerContextBox(context)
      if router.requiresStreamingRoute(request) {
        guard let taskID = requestTasks.reserve() else {
          rejectServiceStopping(request: head, context: context)
          return
        }
        pendingTaskIDs.insert(taskID)
        let completionState = WebRequestCompletionState()
        let completeTask: @Sendable () -> Void = {
          self.requestTasks.complete(taskID)
          eventLoop.execute { self.pendingTaskIDs.remove(taskID) }
        }
        let task = Task { [router, request] in
          defer {
            if !completionState.isQueued { completeTask() }
          }
          let routed = await router.routeStream(request)
          switch routed {
          case .response(let response):
            guard !Task.isCancelled else { return }
            completionState.markQueued()
            eventLoop.execute {
              self.write(
                response,
                for: head,
                generation: generation,
                context: contextBox.value,
                completion: completeTask
              )
              self.streamTask = nil
            }
          case .stream(let headers, let stream, let lifetime):
            guard !Task.isCancelled else {
              await lifetime.cancelAndWait()
              return
            }
            eventLoop.execute {
              self.streamLifetime = lifetime
            }
            eventLoop.execute {
              self.writeStreamHead(
                headers: headers,
                for: head,
                generation: generation,
                context: contextBox.value
              )
            }
            do {
              for try await chunk in stream {
                guard !Task.isCancelled else { break }
                let data = Data(chunk.utf8)
                guard !data.isEmpty else { continue }
                guard
                  await self.writeStreamChunk(
                    data,
                    eventLoop: eventLoop,
                    context: contextBox,
                    generation: generation
                  )
                else { break }
              }
            } catch {
              // A stream cannot change status after its response head. Ending it
              // preserves the bounded, inert transport contract.
            }
            // `sessionBoundStream` owns a relay task and its producer/expiry
            // children.  Join that ownership boundary before queuing the
            // terminal response so no producer can continue after the channel
            // has been closed or the request tracker has drained.
            if Task.isCancelled {
              // A quiescing connection must let a cancellation-insensitive
              // provider reach its own transaction boundary. A disconnected
              // channel calls lifetime.cancel() from channelInactive first.
              await lifetime.drainAndWait()
            } else {
              await lifetime.cancelAndWait()
            }
            completionState.markQueued()
            eventLoop.execute {
              self.finishStream(
                for: head,
                generation: generation,
                context: contextBox.value,
                completion: completeTask
              )
              self.streamTask = nil
            }
          }
        }
        guard requestTasks.attach(taskID, task: task) else {
          pendingTaskIDs.remove(taskID)
          rejectServiceStopping(request: head, context: context)
          return
        }
        streamTask = task
      } else if router.requiresAsyncRoute(request) {
        guard let taskID = requestTasks.reserve() else {
          rejectServiceStopping(request: head, context: context)
          return
        }
        pendingTaskIDs.insert(taskID)
        let completionState = WebRequestCompletionState()
        let completeTask: @Sendable () -> Void = {
          self.requestTasks.complete(taskID)
          eventLoop.execute { self.pendingTaskIDs.remove(taskID) }
        }
        let task = Task { [router, request] in
          defer {
            if !completionState.isQueued { completeTask() }
          }
          let response = await router.routeAsync(request)
          guard !Task.isCancelled else { return }
          completionState.markQueued()
          eventLoop.execute {
            self.write(
              response,
              for: head,
              generation: generation,
              context: contextBox.value,
              completion: completeTask
            )
          }
        }
        guard requestTasks.attach(taskID, task: task) else {
          pendingTaskIDs.remove(taskID)
          rejectServiceStopping(request: head, context: context)
          return
        }
      } else {
        guard let workID = requestTasks.reserveWork() else {
          rejectServiceStopping(request: head, context: context)
          return
        }
        pendingWorkIDs.insert(workID)
        let completeWork: @Sendable () -> Void = {
          self.requestTasks.completeWork(workID)
          eventLoop.execute { self.pendingWorkIDs.remove(workID) }
        }
        let future = threadPool.runIfActive(eventLoop: eventLoop) { [router, request] in
          router.route(request)
        }
        future.whenComplete { result in
          eventLoop.execute {
            switch result {
            case .success(let response):
              self.write(
                response,
                for: head,
                generation: generation,
                context: contextBox.value,
                completion: completeWork
              )
            case .failure:
              self.write(
                self.errorResponse(for: request),
                for: head,
                generation: generation,
                context: contextBox.value,
                completion: completeWork
              )
            }
          }
        }
      }
    }
  }

  func channelReadComplete(context: ChannelHandlerContext) { context.flush() }

  func channelInactive(context: ChannelHandlerContext) {
    cancelRequestDeadline()
    requestGeneration &+= 1
    requestTasks.cancel(ids: pendingTaskIDs)
    pendingTaskIDs.removeAll()
    streamLifetime?.cancel()
    streamLifetime = nil
    streamTask?.cancel()
    streamTask = nil
    streamResponseStarted = false
    connections.remove(context.channel)
    context.fireChannelInactive()
  }

  func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
    if let timeoutEvent = event as? KhorosHTTPReadTimeoutEvent {
      guard !protocolErrorPending else { return }
      switch timeoutEvent {
      case .timedOut(let incompleteMessage):
        if let request = requestHead {
          rejectProtocolRequest(
            statusCode: 408,
            request: request,
            context: context
          )
        } else if incompleteMessage || !responseInFlight {
          // This is either a connection that never sent a complete head or an
          // incomplete message arriving while a prior response is in flight.
          // An idle keep-alive timeout may let an active response finish, but
          // an incomplete message must close the channel immediately so it
          // cannot extend its deadline behind that prior response.
          context.close(promise: nil)
        }
      case .messageStarted, .messageCompleted, .responseCompleted:
        context.fireUserInboundEventTriggered(event)
      }
      return
    }
    guard event is ChannelShouldQuiesceEvent else {
      context.fireUserInboundEventTriggered(event)
      return
    }

    quiescing = true
    streamLifetime?.quiesce()
    streamTask?.cancel()
    streamTask = nil
    cancelRequestDeadline()
    if let request = requestHead, !protocolErrorPending {
      // A request head may already have been decoded when shutdown begins.
      // Finish the trust-boundary check and give authenticated callers the
      // same safe service-stopping response as a head received afterwards;
      // do not silently drop a request that is still uploading its body.
      rejectServiceStopping(request: request, context: context)
    } else if protocolErrorPending {
      context.close(promise: nil)
    } else if !responseInFlight {
      context.close(promise: nil)
    }
    context.fireUserInboundEventTriggered(event)
  }

  private func scheduleRequestDeadline(context: ChannelHandlerContext) {
    cancelRequestDeadline()
    let contextBox = HandlerContextBox(context)
    requestDeadlineTask = context.eventLoop.scheduleTask(
      in: .milliseconds(webIncompleteRequestTimeoutMilliseconds)
    ) { [weak self, contextBox] in
      guard let self, let request = self.requestHead, !self.protocolErrorPending else { return }
      self.rejectProtocolRequest(statusCode: 408, request: request, context: contextBox.value)
    }
  }

  private func cancelRequestDeadline() {
    requestDeadlineTask?.cancel()
    requestDeadlineTask = nil
  }

  private func rejectProtocolRequest(
    statusCode: Int,
    request: HTTPRequestHead,
    context: ChannelHandlerContext
  ) {
    requestGeneration &+= 1
    cancelRequestDeadline()
    requestTasks.cancel(ids: pendingTaskIDs)
    pendingTaskIDs.removeAll()
    streamTask?.cancel()
    streamTask = nil
    requestHead = nil
    body.removeAll(keepingCapacity: true)
    protocolErrorPending = true
    responseInFlight = true
    let requestID = WebRequestID.make()
    let headers = protocolHTTPHeaders(
      requestID: requestID,
      bodyLength: webRejectedBody.count
    )
    let head = HTTPResponseHead(
      version: request.version,
      status: HTTPResponseStatus(statusCode: statusCode),
      headers: headers
    )
    context.write(Self.wrapOutboundOut(.head(head)), promise: nil)
    if request.method != .HEAD {
      var buffer = context.channel.allocator.buffer(capacity: webRejectedBody.count)
      buffer.writeBytes(webRejectedBody)
      context.write(Self.wrapOutboundOut(.body(.byteBuffer(buffer))), promise: nil)
    }
    let contextBox = HandlerContextBox(context)
    context.writeAndFlush(Self.wrapOutboundOut(.end(nil))).whenComplete { _ in
      self.responseInFlight = false
      contextBox.value.close(promise: nil)
    }
  }

  private func rejectServiceStopping(
    request: HTTPRequestHead,
    context: ChannelHandlerContext
  ) {
    var headers: [String: [String]] = [:]
    for header in request.headers {
      headers[header.name.lowercased(), default: []].append(header.value)
    }
    let webRequest = KhorosWebRequest(
      method: request.method.rawValue,
      uri: request.uri,
      headers: headers
    )
    let response = router.serviceStoppingResponse(for: webRequest)
    rejectResponse(response, request: request, context: context)
  }

  private func rejectResponse(
    _ response: KhorosWebResponse,
    request: HTTPRequestHead,
    context: ChannelHandlerContext
  ) {
    requestGeneration &+= 1
    cancelRequestDeadline()
    requestTasks.cancel(ids: pendingTaskIDs)
    pendingTaskIDs.removeAll()
    streamTask?.cancel()
    streamTask = nil
    requestHead = nil
    body.removeAll(keepingCapacity: true)
    protocolErrorPending = true
    responseInFlight = true

    var headers = HTTPHeaders()
    for (name, value) in response.headers {
      headers.add(name: name, value: value)
    }
    headers.replaceOrAdd(name: "connection", value: "close")
    headers.replaceOrAdd(
      name: "content-length",
      value: response.headers["content-length"] ?? String(response.body.count)
    )
    let head = HTTPResponseHead(
      version: request.version,
      status: HTTPResponseStatus(statusCode: response.statusCode),
      headers: headers
    )
    context.write(Self.wrapOutboundOut(.head(head)), promise: nil)
    if request.method != .HEAD, !response.body.isEmpty {
      var buffer = context.channel.allocator.buffer(capacity: response.body.count)
      buffer.writeBytes(response.body)
      context.write(Self.wrapOutboundOut(.body(.byteBuffer(buffer))), promise: nil)
    }
    let contextBox = HandlerContextBox(context)
    context.writeAndFlush(Self.wrapOutboundOut(.end(nil))).whenComplete { _ in
      self.responseInFlight = false
      contextBox.value.close(promise: nil)
    }
  }

  private func headerBytes(_ headers: HTTPHeaders) -> Int {
    headers.reduce(0) { total, header in
      total + header.name.utf8.count + header.value.utf8.count
    }
  }

  private func write(
    _ response: KhorosWebResponse,
    for request: HTTPRequestHead,
    generation: UInt64,
    context: ChannelHandlerContext,
    completion: (@Sendable () -> Void)? = nil
  ) {
    guard generation == requestGeneration, !protocolErrorPending, context.channel.isActive else {
      responseInFlight = false
      completion?()
      return
    }
    var headers = HTTPHeaders()
    for (name, value) in response.headers { headers.add(name: name, value: value) }
    if quiescing { headers.replaceOrAdd(name: "connection", value: "close") }
    let head = HTTPResponseHead(
      version: request.version,
      status: HTTPResponseStatus(statusCode: response.statusCode),
      headers: headers
    )
    context.write(Self.wrapOutboundOut(.head(head)), promise: nil)
    if request.method != .HEAD, !response.body.isEmpty {
      var buffer = context.channel.allocator.buffer(capacity: response.body.count)
      buffer.writeBytes(response.body)
      context.write(Self.wrapOutboundOut(.body(.byteBuffer(buffer))), promise: nil)
    }
    let writeFuture = context.writeAndFlush(Self.wrapOutboundOut(.end(nil)))
    let contextBox = HandlerContextBox(context)
    writeFuture.whenComplete { _ in
      self.responseInFlight = false
      completion?()
      contextBox.value.pipeline.fireUserInboundEventTriggered(
        KhorosHTTPReadTimeoutEvent.responseCompleted
      )
      if !request.isKeepAlive || self.quiescing { contextBox.value.close(promise: nil) }
    }
  }

  private func writeStreamHead(
    headers responseHeaders: [String: String],
    for request: HTTPRequestHead,
    generation: UInt64,
    context: ChannelHandlerContext
  ) {
    guard generation == requestGeneration, !protocolErrorPending,
      !quiescing, context.channel.isActive
    else { return }
    var headers = HTTPHeaders()
    for (name, value) in responseHeaders { headers.add(name: name, value: value) }
    let head = HTTPResponseHead(version: request.version, status: .ok, headers: headers)
    context.writeAndFlush(Self.wrapOutboundOut(.head(head)), promise: nil)
    streamResponseStarted = true
  }

  private func writeStreamChunk(
    _ data: Data,
    eventLoop: any EventLoop,
    context: HandlerContextBox,
    generation: UInt64
  ) async -> Bool {
    // Handler state is confined to the channel's event loop.  The stream task
    // may run on a different executor, so perform all state checks inside the
    // event-loop closure below rather than racing a concurrent quiesce or
    // channel-inactive transition here.
    guard data.count <= webMaximumCapabilityStreamChunkBytes else { return false }
    return await withCheckedContinuation { continuation in
      eventLoop.execute {
        let channelContext = context.value
        guard generation == self.requestGeneration, !self.protocolErrorPending,
          !self.quiescing, channelContext.channel.isActive, channelContext.channel.isWritable
        else {
          continuation.resume(returning: false)
          return
        }
        var buffer = channelContext.channel.allocator.buffer(capacity: data.count)
        buffer.writeBytes(data)
        channelContext.writeAndFlush(
          Self.wrapOutboundOut(.body(.byteBuffer(buffer)))
        ).whenComplete { result in
          switch result {
          case .success:
            continuation.resume(returning: true)
          case .failure:
            continuation.resume(returning: false)
          }
        }
      }
    }
  }

  private func finishStream(
    for request: HTTPRequestHead,
    generation: UInt64,
    context: ChannelHandlerContext,
    completion: (@Sendable () -> Void)? = nil
  ) {
    guard generation == requestGeneration, !protocolErrorPending else {
      completion?()
      return
    }
    guard context.channel.isActive else {
      completion?()
      return
    }
    guard streamResponseStarted else {
      responseInFlight = false
      context.close(promise: nil)
      completion?()
      return
    }
    let writeFuture = context.writeAndFlush(Self.wrapOutboundOut(.end(nil)))
    let contextBox = HandlerContextBox(context)
    writeFuture.whenComplete { _ in
      self.responseInFlight = false
      self.streamResponseStarted = false
      completion?()
      contextBox.value.pipeline.fireUserInboundEventTriggered(
        KhorosHTTPReadTimeoutEvent.responseCompleted
      )
      if !request.isKeepAlive || self.quiescing { contextBox.value.close(promise: nil) }
    }
  }

  private func errorResponse(for request: KhorosWebRequest) -> KhorosWebResponse {
    router.internalFailure(for: request)
  }
}

private final class HandlerContextBox: @unchecked Sendable {
  let value: ChannelHandlerContext

  init(_ value: ChannelHandlerContext) {
    self.value = value
  }
}

/// Replaces NIO's generic parser error response so an oversized header gets
/// the documented 431 status while every other malformed HTTP request gets a
/// bounded 400. The parser is terminal after an error, so both responses close
/// only after their bytes have been flushed.
private final class KhorosHTTPProtocolErrorHandler: ChannelDuplexHandler, @unchecked Sendable {
  typealias InboundIn = HTTPServerRequestPart
  typealias InboundOut = HTTPServerRequestPart
  typealias OutboundIn = HTTPServerResponsePart
  typealias OutboundOut = HTTPServerResponsePart

  private var hasUnterminatedResponse = false

  func errorCaught(context: ChannelHandlerContext, error: Error) {
    guard error is HTTPParserError else {
      context.fireErrorCaught(error)
      context.close(promise: nil)
      return
    }
    if !hasUnterminatedResponse, context.channel.isActive {
      let requestID = WebRequestID.make()
      let statusCode: Int
      if case HTTPParserError.headerOverflow = error {
        statusCode = 431
      } else {
        statusCode = 400
      }
      let head = HTTPResponseHead(
        version: .http1_1,
        status: HTTPResponseStatus(statusCode: statusCode),
        headers: protocolHTTPHeaders(
          requestID: requestID,
          bodyLength: webRejectedBody.count
        )
      )
      context.write(Self.wrapOutboundOut(.head(head)), promise: nil)
      var buffer = context.channel.allocator.buffer(capacity: webRejectedBody.count)
      buffer.writeBytes(webRejectedBody)
      context.write(Self.wrapOutboundOut(.body(.byteBuffer(buffer))), promise: nil)
      let contextBox = HandlerContextBox(context)
      context.writeAndFlush(Self.wrapOutboundOut(.end(nil))).whenComplete { _ in
        self.hasUnterminatedResponse = false
        contextBox.value.close(promise: nil)
      }
    }
    context.fireErrorCaught(error)
  }

  func write(
    context: ChannelHandlerContext,
    data: NIOAny,
    promise: EventLoopPromise<Void>?
  ) {
    let response = Self.unwrapOutboundIn(data)
    switch response {
    case .head(let head) where (100..<200).contains(head.status.code):
      precondition(!hasUnterminatedResponse)
    case .head:
      precondition(!hasUnterminatedResponse)
      hasUnterminatedResponse = true
    case .body:
      precondition(hasUnterminatedResponse)
    case .end:
      precondition(hasUnterminatedResponse)
      hasUnterminatedResponse = false
    }
    context.write(data, promise: promise)
  }
}

private enum KhorosHTTPReadTimeoutEvent: Sendable {
  case timedOut(incompleteMessage: Bool)
  case messageStarted
  case messageCompleted
  case responseCompleted
}

/// Keeps a small, transport-level account of request boundaries in the bytes
/// received by a connection.  `ByteToMessageHandler` owns its decoder buffer,
/// so the raw timeout handler cannot otherwise tell the difference between a
/// complete request and a complete request followed by an incomplete request
/// in the same socket read.  The account is deliberately only used for
/// timeout classification; NIO remains the sole authority for HTTP parsing and
/// validation.
private struct WebHTTPRawMessageAccounting {
  private var bytes = Data()
  private var completeMessageEnds: [Int] = []
  private var opaqueRemainder = false

  var hasPendingMessage: Bool {
    opaqueRemainder || !bytes.isEmpty
  }

  mutating func append(_ data: Data) {
    guard !data.isEmpty else { return }
    // A request cannot be accepted beyond the server's body and header
    // budgets.  Once the accounting copy reaches a bounded ceiling, retain
    // only the fact that bytes are pending and let the real decoder produce
    // the definitive protocol error.
    let maximum = webMaximumRequestBytes + webMaximumHeaderBytes + 8_192
    if bytes.count + data.count > maximum {
      opaqueRemainder = true
      return
    }
    bytes.append(data)
    rescan()
  }

  /// Marks one decoder `.end` as consumed and reports whether bytes for a
  /// subsequent message remain.  The decoder's end event is authoritative;
  /// the scanner is only a conservative way to retain trailing bytes when a
  /// single raw read contains more than one message boundary.
  mutating func consumeCompletedMessage() -> Bool {
    rescan()
    guard let end = completeMessageEnds.first, end <= bytes.count else {
      // Unsupported framing (or malformed input) is handled by NIO.  Do not
      // retain a stale copy after the decoder has already completed a message.
      bytes.removeAll(keepingCapacity: true)
      completeMessageEnds.removeAll(keepingCapacity: true)
      opaqueRemainder = false
      return false
    }
    bytes.removeSubrange(0..<end)
    completeMessageEnds.removeAll(keepingCapacity: true)
    rescan()
    return hasPendingMessage
  }

  mutating func reset() {
    bytes.removeAll(keepingCapacity: true)
    completeMessageEnds.removeAll(keepingCapacity: true)
    opaqueRemainder = false
  }

  private mutating func rescan() {
    completeMessageEnds.removeAll(keepingCapacity: true)
    guard !bytes.isEmpty else { return }
    var offset = 0
    while offset < bytes.count {
      guard let end = completeMessageEnd(from: offset) else { break }
      completeMessageEnds.append(end)
      offset = end
    }
  }

  private func completeMessageEnd(from offset: Int) -> Int? {
    let delimiter = Data([13, 10, 13, 10])
    guard
      let headerRange = bytes.range(
        of: delimiter,
        options: [],
        in: offset..<bytes.count
      )
    else { return nil }
    let bodyStart = headerRange.upperBound
    let headerData = bytes.subdata(in: offset..<bodyStart)
    let headerText = String(decoding: headerData, as: UTF8.self)
    var contentLength: Int?
    var isChunked = false
    for (index, line) in headerText.split(separator: "\r\n", omittingEmptySubsequences: true)
      .enumerated()
    {
      guard index > 0 else { continue }
      let pair = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
      guard pair.count == 2 else { continue }
      let name = pair[0].trimmingCharacters(in: .whitespaces).lowercased()
      let value = pair[1].trimmingCharacters(in: .whitespaces).lowercased()
      if name == "content-length", let length = Int(value), length >= 0 {
        contentLength = length
      } else if name == "transfer-encoding", value.split(separator: ",").contains("chunked") {
        isChunked = true
      }
    }
    if isChunked {
      return completeChunkedMessageEnd(from: bodyStart)
    }
    let length = contentLength ?? 0
    guard bodyStart <= bytes.count, length <= bytes.count - bodyStart else { return nil }
    let end = bodyStart + length
    return end
  }

  private func completeChunkedMessageEnd(from offset: Int) -> Int? {
    var cursor = offset
    while true {
      guard
        let lineEnd = bytes.range(
          of: Data([13, 10]),
          options: [],
          in: cursor..<bytes.count
        )
      else { return nil }
      let sizeText = String(decoding: bytes.subdata(in: cursor..<lineEnd.lowerBound), as: UTF8.self)
        .split(separator: ";", maxSplits: 1, omittingEmptySubsequences: true)
        .first
      guard let sizeText, let size = Int(sizeText.trimmingCharacters(in: .whitespaces), radix: 16)
      else { return nil }
      cursor = lineEnd.upperBound
      guard cursor <= bytes.count, size <= bytes.count - cursor,
        bytes.count - cursor - size >= 2
      else { return nil }
      cursor += size
      guard bytes[cursor] == 13, bytes[cursor + 1] == 10 else { return nil }
      cursor += 2
      if size == 0 {
        // The zero chunk itself is followed by CRLF; trailers, if present,
        // terminate with a second empty line.  Supporting the common empty
        // trailer form keeps accounting precise without becoming a second
        // full HTTP parser.
        return cursor <= bytes.count ? cursor : nil
      }
    }
  }
}

/// Bounds each HTTP message from its first raw byte until its decoded `.end`.
/// The deadline is intentionally absolute; resetting it for each received byte
/// would let a slowloris keep a parser alive forever.  The handler sits before
/// NIO's HTTP parser so it can also start a fresh deadline when a keep-alive
/// connection sends a second request after an idle interval.
/// This custom handler is intentionally `@unchecked Sendable` because NIO
/// creates one instance per child channel inside a sendable bootstrap
/// initializer; all mutable state is confined to that channel's event loop.
private final class KhorosHTTPReadTimeoutHandler: ChannelInboundHandler, @unchecked Sendable {
  typealias InboundIn = ByteBuffer

  private var scheduledTask: Scheduled<Void>?
  private var messageStarted = false
  private var rawMessages = WebHTTPRawMessageAccounting()

  func handlerAdded(context: ChannelHandlerContext) {
    // Bound a connection that never sends its first byte as well as a slow
    // header/body.  A completed message replaces this timer with a new idle
    // timer; the next raw byte resets it again, so every keep-alive message
    // gets its own five-second budget.
    schedule(context: context)
  }

  func channelActive(context: ChannelHandlerContext) {
    context.fireChannelActive()
  }

  func channelRead(context: ChannelHandlerContext, data: NIOAny) {
    let buffer = Self.unwrapInboundIn(data)
    if buffer.readableBytes > 0 {
      var copy = buffer
      let bytes = copy.readBytes(length: copy.readableBytes) ?? []
      rawMessages.append(Data(bytes))
      if !messageStarted {
        messageStarted = true
        schedule(context: context)
      }
    }
    context.fireChannelRead(data)
  }

  func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
    switch event {
    case KhorosHTTPReadTimeoutEvent.messageStarted:
      if !messageStarted {
        messageStarted = true
        schedule(context: context)
      }
    case KhorosHTTPReadTimeoutEvent.messageCompleted:
      messageStarted = rawMessages.consumeCompletedMessage()
      if !messageStarted {
        schedule(context: context)
      }
    case KhorosHTTPReadTimeoutEvent.responseCompleted:
      // A later raw read marks `messageStarted` while the previous response
      // is still flushing.  Do not erase that state here: its timeout must
      // close even when `responseInFlight` remains true.
      if !messageStarted {
        schedule(context: context)
      }
    case KhorosHTTPReadTimeoutEvent.timedOut:
      break
    default:
      break
    }
    context.fireUserInboundEventTriggered(event)
  }

  func channelInactive(context: ChannelHandlerContext) {
    scheduledTask?.cancel()
    scheduledTask = nil
    messageStarted = false
    rawMessages.reset()
    context.fireChannelInactive()
  }

  private func schedule(context: ChannelHandlerContext) {
    scheduledTask?.cancel()
    let contextBox = HandlerContextBox(context)
    scheduledTask = context.eventLoop.scheduleTask(
      in: .milliseconds(webIncompleteRequestTimeoutMilliseconds)
    ) { [weak self, contextBox] in
      guard let self else { return }
      self.scheduledTask = nil
      contextBox.value.fireUserInboundEventTriggered(
        KhorosHTTPReadTimeoutEvent.timedOut(incompleteMessage: self.messageStarted)
      )
    }
  }
}

private final class WebRequestCompletionState: @unchecked Sendable {
  private let lock = NSLock()
  private var completionQueued = false

  var isQueued: Bool { lock.withLock { completionQueued } }

  func markQueued() {
    lock.withLock { completionQueued = true }
  }
}

/// Tracks asynchronous route work independently of the NIO channel.  A
/// browser disconnect must cancel its own work, and a host shutdown must be
/// able to stop accepting new work before it quiesces existing connections.
private final class WebRequestTaskTracker: @unchecked Sendable {
  private let lock = NSLock()
  private var tasks: [UUID: Task<Void, Never>] = [:]
  private var work: Set<UUID> = []
  private var reservations: Set<UUID> = []
  private var drainWaiters: [CheckedContinuation<Void, Never>] = []
  private var accepting = true

  func reserve() -> UUID? {
    lock.withLock {
      guard accepting else { return nil }
      let id = UUID()
      reservations.insert(id)
      return id
    }
  }

  func attach(_ id: UUID, task: Task<Void, Never>) -> Bool {
    let result = lock.withLock {
      guard accepting, reservations.remove(id) != nil else {
        return (cancel: true, waiters: takeDrainWaitersIfDrained())
      }
      tasks[id] = task
      return (cancel: false, waiters: [CheckedContinuation<Void, Never>]())
    }
    if result.cancel { task.cancel() }
    resume(result.waiters)
    return !result.cancel
  }

  func complete(_ id: UUID) {
    let waiters = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
      reservations.remove(id)
      tasks.removeValue(forKey: id)
      return takeDrainWaitersIfDrained()
    }
    resume(waiters)
  }

  func reserveWork() -> UUID? {
    lock.withLock {
      guard accepting else { return nil }
      let id = UUID()
      work.insert(id)
      return id
    }
  }

  func completeWork(_ id: UUID) {
    let waiters = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
      work.remove(id)
      return takeDrainWaitersIfDrained()
    }
    resume(waiters)
  }

  func cancel(ids: Set<UUID>) {
    let result = lock.withLock {
      // Keep attached tasks in the table until their own completion path runs.
      // Removing them here would make shutdown believe work had drained while
      // a cancellation-insensitive capability could still be executing.
      for id in ids { reservations.remove(id) }
      return (
        pending: ids.compactMap { tasks[$0] },
        waiters: takeDrainWaitersIfDrained()
      )
    }
    for task in result.pending { task.cancel() }
    resume(result.waiters)
  }

  func stopAccepting() {
    lock.withLock { accepting = false }
  }

  func cancelAll() {
    let result = lock.withLock {
      accepting = false
      reservations.removeAll()
      return (
        pending: Array(tasks.values),
        waiters: takeDrainWaitersIfDrained()
      )
    }
    for task in result.pending { task.cancel() }
    resume(result.waiters)
  }

  var count: Int {
    lock.withLock { tasks.count + work.count + reservations.count }
  }

  func waitForDrain(timeoutMilliseconds: Int64? = nil) async {
    if let timeoutMilliseconds {
      let deadline = ContinuousClock.now.advanced(by: .milliseconds(timeoutMilliseconds))
      while count > 0, ContinuousClock.now < deadline {
        do {
          try await Task.sleep(for: .milliseconds(10))
        } catch {
          break
        }
      }
    } else {
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        let resumeImmediately = lock.withLock {
          guard !isDrained else { return true }
          drainWaiters.append(continuation)
          return false
        }
        if resumeImmediately { continuation.resume() }
      }
    }
  }

  private var isDrained: Bool {
    tasks.isEmpty && work.isEmpty && reservations.isEmpty
  }

  private func takeDrainWaitersIfDrained() -> [CheckedContinuation<Void, Never>] {
    guard isDrained else { return [] }
    let waiters = drainWaiters
    drainWaiters.removeAll()
    return waiters
  }

  private func resume(_ waiters: [CheckedContinuation<Void, Never>]) {
    for waiter in waiters { waiter.resume() }
  }
}

/// Owns accepted child channels for the lifetime of one web host.  The
/// listener is closed first; existing channels then receive NIO's quiesce
/// event, giving the current response a bounded opportunity to finish before
/// pending request tasks and channels are canceled.
private final class WebConnectionRegistry: @unchecked Sendable {
  let requestTasks = WebRequestTaskTracker()
  private let lock = NSLock()
  private var channels: [ObjectIdentifier: Channel] = [:]
  private var closing = false

  func register(_ channel: Channel) -> Bool {
    lock.withLock {
      guard !closing else { return false }
      channels[ObjectIdentifier(channel)] = channel
      return true
    }
  }

  func remove(_ channel: Channel) {
    _ = lock.withLock { channels.removeValue(forKey: ObjectIdentifier(channel)) }
  }

  func shutdown() async {
    let snapshot = lock.withLock { () -> [Channel] in
      closing = true
      requestTasks.stopAccepting()
      return Array(channels.values)
    }
    let quiesceFutures = snapshot.map { channel in
      channel.eventLoop.submit {
        channel.pipeline.fireUserInboundEventTriggered(ChannelShouldQuiesceEvent())
      }
    }
    for future in quiesceFutures { try? await future.get() }

    await requestTasks.waitForDrain(timeoutMilliseconds: 2_000)
    if requestTasks.count > 0 {
      requestTasks.cancelAll()
    }

    let remaining = lock.withLock { Array(channels.values) }
    for channel in remaining { try? await channel.close() }
    // Retained tasks are joined before the event loop and thread pool can be
    // released. This matters for cancellation-insensitive capability work:
    // sending cancellation is not the same as completing the transaction.
    await requestTasks.waitForDrain()
  }
}

/// Internal synchronization points used to make host-lifecycle regressions
/// deterministic. Product callers cannot construct a host with this observer.
enum KhorosWebServerLifecycleTestEvent: Sendable {
  case beforeLaunchCallback
  case waitingForShutdown
  case beforeShutdownCompletion
}

enum WebListenerProbe {
  enum Result: Equatable, Sendable {
    case mikroKhoros
    case other
    case unreachable
  }

  static func classify(
    port: Int,
    group: EventLoopGroup,
    timeoutMilliseconds: Int64 = webListenerProbeTimeoutMilliseconds
  ) async -> Result {
    guard (1...65_535).contains(port) else { return .unreachable }
    guard timeoutMilliseconds > 0 else { return .unreachable }
    let deadline = ContinuousClock.now.advanced(by: .milliseconds(timeoutMilliseconds))

    let completion = WebListenerProbeCompletion()
    let connection = WebListenerProbeConnectionCompletion()
    let connectFuture = ClientBootstrap(group: group)
      .channelInitializer { channel in
        channel.pipeline.addHTTPClientHandlers().flatMap {
          channel.pipeline.addHandler(
            WebListenerProbeResponseHandler(port: port, completion: completion)
          )
        }
      }
      .connect(host: "127.0.0.1", port: port)
    connectFuture.whenComplete { result in
      switch result {
      case .success(let channel):
        connection.finish(channel)
      case .failure:
        connection.finish(nil)
      }
    }
    let connectTimeout = group.next().scheduleTask(
      in: .milliseconds(webMillisecondsRemaining(until: deadline))
    ) {
      connection.finish(nil)
    }
    guard let probeChannel = await connection.wait() else {
      connectTimeout.cancel()
      return .unreachable
    }
    connectTimeout.cancel()
    defer { probeChannel.close(promise: nil) }
    let headerTimeoutMilliseconds = webMillisecondsRemaining(until: deadline)
    guard headerTimeoutMilliseconds > 0 else { return .unreachable }
    let timeout = probeChannel.eventLoop.scheduleTask(
      in: .milliseconds(headerTimeoutMilliseconds)
    ) {
      // A successful TCP connect without an HTTP response is not a confirmed
      // listener identity.  Treat it as unreachable so fixed-port startup can
      // complete its bounded same-port retry rather than misreporting a
      // generic service collision.
      completion.finish(.unreachable)
    }
    defer { timeout.cancel() }
    return await completion.wait()
  }

  static func servingError(for port: Int, result: Result) -> WebServingError {
    switch result {
    case .mikroKhoros:
      .portUnavailable(port: port, listener: .mikroKhoros)
    case .other:
      .portUnavailable(port: port, listener: .other)
    case .unreachable:
      .portReleasing(port: port)
    }
  }
}

/// Finishes the listener probe exactly once. The channel callback and its
/// deadline can run on different event loops, so this narrow synchronization
/// point keeps the externally observable classification deterministic.
private final class WebListenerProbeCompletion: @unchecked Sendable {
  private let lock = NSLock()
  private var result: WebListenerProbe.Result?
  private var waiter: CheckedContinuation<WebListenerProbe.Result, Never>?

  func wait() async -> WebListenerProbe.Result {
    await withCheckedContinuation { continuation in
      lock.lock()
      if let result {
        lock.unlock()
        continuation.resume(returning: result)
      } else {
        waiter = continuation
        lock.unlock()
      }
    }
  }

  func finish(_ result: WebListenerProbe.Result) {
    lock.lock()
    guard self.result == nil else {
      lock.unlock()
      return
    }
    self.result = result
    let continuation = waiter
    waiter = nil
    lock.unlock()
    continuation?.resume(returning: result)
  }
}

/// Bridges the asynchronous TCP connect to a bounded probe deadline. A
/// timeout can win before NIO finishes the connect; in that case a late
/// successful channel is closed immediately rather than being leaked.
private final class WebListenerProbeConnectionCompletion: @unchecked Sendable {
  private let lock = NSLock()
  private var channel: Channel?
  private var finished = false
  private var waiter: CheckedContinuation<Channel?, Never>?

  func wait() async -> Channel? {
    await withCheckedContinuation { continuation in
      let result = lock.withLock { () -> Channel?? in
        guard !finished else { return channel }
        waiter = continuation
        return nil
      }
      if let result { continuation.resume(returning: result) }
    }
  }

  func finish(_ channel: Channel?) {
    let lateChannel: Channel?
    let continuation: CheckedContinuation<Channel?, Never>?
    lock.lock()
    if finished {
      lateChannel = channel
      continuation = nil
    } else {
      finished = true
      self.channel = channel
      lateChannel = nil
      continuation = waiter
      waiter = nil
    }
    lock.unlock()
    if let lateChannel { lateChannel.close(promise: nil) }
    continuation?.resume(returning: channel)
  }
}

/// Performs a single unredirected HTTP request after TCP connect. This uses the
/// same HTTP parser and loopback behavior as the server rather than relying on
/// platform URL loading behavior during a bind-collision diagnostic.
private final class WebListenerProbeResponseHandler: ChannelInboundHandler, @unchecked Sendable {
  typealias InboundIn = HTTPClientResponsePart
  typealias OutboundOut = HTTPClientRequestPart

  private let port: Int
  private let completion: WebListenerProbeCompletion

  init(port: Int, completion: WebListenerProbeCompletion) {
    self.port = port
    self.completion = completion
  }

  func channelActive(context: ChannelHandlerContext) {
    let headers = HTTPHeaders([
      ("host", "127.0.0.1:\(port)"),
      ("cache-control", "no-store"),
    ])
    let head = HTTPRequestHead(version: .http1_1, method: .HEAD, uri: "/", headers: headers)
    context.write(Self.wrapOutboundOut(.head(head)), promise: nil)
    context.writeAndFlush(Self.wrapOutboundOut(.end(nil)), promise: nil)
  }

  func channelRead(context: ChannelHandlerContext, data: NIOAny) {
    guard case .head(let head) = Self.unwrapInboundIn(data) else { return }
    let result: WebListenerProbe.Result =
      head.headers.first(name: webListenerMarkerHeader) == webListenerMarkerValue
      ? .mikroKhoros
      : .other
    completion.finish(result)
    context.close(promise: nil)
  }

  func errorCaught(context: ChannelHandlerContext, error: Error) {
    completion.finish(.unreachable)
    context.close(promise: nil)
  }

  func channelInactive(context: ChannelHandlerContext) {
    completion.finish(.unreachable)
    context.fireChannelInactive()
  }
}

public final class KhorosWebServer: KhorosWebServing, WebResourceDiagnosing, @unchecked Sendable {
  private enum Lifecycle {
    case idle
    case starting(UUID)
    case running(UUID)
    case stopping(UUID)
  }

  private struct ShutdownResources {
    let token: UUID
    let channel: Channel?
    let connections: WebConnectionRegistry?
    let group: MultiThreadedEventLoopGroup?
    let threadPool: NIOThreadPool?
    let completion: ShutdownSignal
  }

  private enum StopAction {
    case none
    case wait(ShutdownSignal)
    case shutDown(ShutdownResources)
  }

  /// A stop owner finishes this signal only after the lifecycle has reached
  /// `.idle`. All overlapping stop callers join it instead of returning while
  /// resources or state are still being torn down.
  private final class ShutdownSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        let resumeImmediately = lock.withLock {
          guard !finished else { return true }
          waiters.append(continuation)
          return false
        }
        if resumeImmediately { continuation.resume() }
      }
    }

    func finish() {
      let pending = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
        guard !finished else { return [] }
        finished = true
        let pending = waiters
        waiters.removeAll()
        return pending
      }
      for continuation in pending { continuation.resume() }
    }
  }

  private let commandConsole: (any WorldCommandConsoleServing)?
  private let webCapabilities: (any WebCapabilityServing)?
  private let testLifecycleEvent: (@Sendable (KhorosWebServerLifecycleTestEvent) async -> Void)?
  private let lock = NSLock()
  private var lifecycle = Lifecycle.idle
  private var channel: Channel?
  private var connections: WebConnectionRegistry?
  private var group: MultiThreadedEventLoopGroup?
  private var threadPool: NIOThreadPool?
  private var shutdownSignal: ShutdownSignal?

  public init(
    commandConsole: (any WorldCommandConsoleServing)? = nil,
    webCapabilities: (any WebCapabilityServing)? = nil
  ) {
    self.commandConsole = commandConsole
    self.webCapabilities = webCapabilities
    testLifecycleEvent = nil
  }

  init(
    testLifecycleEvent: @escaping @Sendable (KhorosWebServerLifecycleTestEvent) async -> Void
  ) {
    commandConsole = nil
    webCapabilities = nil
    self.testLifecycleEvent = testLifecycleEvent
  }

  public func webResourceDiagnostic() -> WebResourceDiagnostic {
    let report = WebAssetContract.report()
    let compatibility: WebResourceCompatibility
    switch report.status {
    case .compatible:
      compatibility = .compatible
    case .missing:
      compatibility = .missing
    case .incomplete:
      compatibility = .incomplete
    case .mismatch:
      compatibility = .mismatch
    }
    return WebResourceDiagnostic(
      compatibility: compatibility,
      contractVersion: report.contractVersion
    )
  }

  public func serve(
    _ request: WebLaunchRequest,
    onLaunch: @escaping @Sendable (URL) -> Void
  ) async throws {
    guard webResourceDiagnostic().compatibility == .compatible else {
      throw WebServingError.invalidInstallation
    }
    try Task.checkCancellation()
    let startToken = try reserveStart()

    let layout = ProductLayout(
      canonicalRoot: request.canonicalRoot,
      configurationURL: request.configurationURL
    )
    let projection = WorldProjectionService(
      layout: layout,
      defaultWorldSelector: request.worldSelector,
      readLockTimeout: 2,
      propagateOperationalFailures: true
    )
    let router = KhorosWebRouter(
      projection: projection,
      commandConsole: commandConsole,
      webCapabilities: webCapabilities
    )
    let eventGroup = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    let workPool = NIOThreadPool(numberOfThreads: 2)
    let connectionRegistry = WebConnectionRegistry()
    workPool.start()
    guard
      installResources(
        group: eventGroup,
        threadPool: workPool,
        connections: connectionRegistry,
        for: startToken
      )
    else {
      try? await workPool.shutdownGracefully()
      try? await eventGroup.shutdownGracefully()
      await stop(startToken)
      throw CancellationError()
    }
    do {
      let desiredPort: Int
      switch request.portSelection {
      case .stable:
        desiredPort = WebPortSelection.stablePort
      case .explicit(let port):
        guard (1...65_535).contains(port) else { throw WebServerError.invalidPort }
        desiredPort = port
      case .available:
        desiredPort = 0
      }
      func makeBootstrap() -> ServerBootstrap {
        ServerBootstrap(group: eventGroup)
          .serverChannelOption(.backlog, value: 128)
          .childChannelInitializer { channel in
            guard connectionRegistry.register(channel) else {
              return channel.close()
            }
            return channel.pipeline.addHandler(
              KhorosHTTPReadTimeoutHandler(),
              position: .first
            ).flatMap {
              channel.pipeline.configureHTTPServerPipeline(
                withPipeliningAssistance: false,
                withErrorHandling: false
              )
            }.flatMap {
              channel.pipeline.addHandler(KhorosHTTPProtocolErrorHandler())
            }.flatMap {
              channel.pipeline.addHandler(
                KhorosHTTPHandler(
                  router: router,
                  threadPool: workPool,
                  connections: connectionRegistry
                )
              )
            }
          }
      }
      let serverChannel: Channel
      do {
        serverChannel = try await bind(
          bootstrap: makeBootstrap,
          host: "127.0.0.1",
          port: desiredPort,
          group: eventGroup
        )
      } catch {
        throw error
      }
      guard let port = serverChannel.localAddress?.port else {
        try? await serverChannel.close()
        throw WebServerError.bindFailed
      }
      router.setEndpoint(port: port)
      let token = router.installBootstrapToken()
      guard installChannel(serverChannel, for: startToken) else {
        try? await serverChannel.close()
        throw CancellationError()
      }
      guard let launchURL = URL(string: "http://127.0.0.1:\(port)/#token=\(token)") else {
        await stop(startToken)
        throw WebServerError.bindFailed
      }
      await testLifecycleEvent?(.beforeLaunchCallback)
      guard isRunning(startToken) else {
        await stop(startToken)
        return
      }
      try Task.checkCancellation()
      onLaunch(launchURL)
      try await withTaskCancellationHandler {
        try await serverChannel.closeFuture.get()
      } onCancel: {
        serverChannel.close(promise: nil)
      }
      await stop(startToken)
    } catch {
      await stop(startToken)
      throw error
    }
  }

  public func stop() async {
    await stop(expectedToken: nil)
  }

  private func stop(_ token: UUID) async {
    await stop(expectedToken: token)
  }

  private func stop(expectedToken: UUID?) async {
    switch beginStop(expectedToken: expectedToken) {
    case .none:
      return
    case .wait(let completion):
      await testLifecycleEvent?(.waitingForShutdown)
      await completion.wait()
    case .shutDown(let resources):
      await shutDown(resources)
      await testLifecycleEvent?(.beforeShutdownCompletion)
      completeStop(resources)
    }
  }

  private func bind(
    bootstrap: () -> ServerBootstrap,
    host: String,
    port: Int,
    group: EventLoopGroup
  ) async throws -> Channel {
    do {
      return try await bootstrap().bind(host: host, port: port).get()
    } catch {
      let originalFailure = WebBindDiagnostic(
        stage: .initialBind,
        osCode: bindOSCode(error)
      )
      guard port != 0, isAddressInUse(error) else {
        WebBindDiagnostics.emit(originalFailure)
        if error is WebServerError { throw error }
        throw WebServerError.bindFailed
      }

      // A fixed listener that is already reachable is a real collision.  An
      // unreachable endpoint can instead be the short-lived teardown state
      // left by an abruptly terminated process, so retry only that exact port.
      let deadline = ContinuousClock.now.advanced(by: .seconds(2))
      let probe = await WebListenerProbe.classify(
        port: port,
        group: group,
        timeoutMilliseconds: min(
          webListenerProbeTimeoutMilliseconds,
          webMillisecondsRemaining(until: deadline)
        )
      )
      guard probe == .unreachable else {
        WebBindDiagnostics.emit(originalFailure)
        throw WebListenerProbe.servingError(for: port, result: probe)
      }

      for delay in webBindRetryDelaysMilliseconds {
        let remaining = webMillisecondsRemaining(until: deadline)
        guard remaining > 0 else { throw WebServerError.portReleasing(port: port) }
        try await Task.sleep(for: .milliseconds(min(delay, remaining)))
        guard ContinuousClock.now < deadline else {
          throw WebServerError.portReleasing(port: port)
        }
        do {
          return try await bootstrap().bind(host: host, port: port).get()
        } catch {
          let retryFailure = WebBindDiagnostic(
            stage: .retryBind,
            osCode: bindOSCode(error)
          )
          guard isAddressInUse(error) else {
            WebBindDiagnostics.emit(retryFailure)
            if error is WebServerError { throw error }
            throw WebServerError.bindFailed
          }
        }
      }

      let remaining = webMillisecondsRemaining(until: deadline)
      guard remaining > 0 else { throw WebServerError.portReleasing(port: port) }
      let finalProbe = await WebListenerProbe.classify(
        port: port,
        group: group,
        timeoutMilliseconds: min(webListenerProbeTimeoutMilliseconds, remaining)
      )
      if finalProbe != .unreachable {
        WebBindDiagnostics.emit(originalFailure)
        throw WebListenerProbe.servingError(for: port, result: finalProbe)
      }
      WebBindDiagnostics.emit(originalFailure)
      throw WebServerError.portReleasing(port: port)
    }
  }

  private func isAddressInUse(_ error: Error) -> Bool {
    #if os(Windows)
      // NIO intentionally keeps its Winsock error domain package-private.
      // Compare the localized rendering with a synthetic error carrying the
      // numeric code instead of matching English text, which would fail on a
      // localized Windows installation.
      guard let ioError = error as? IOError else { return false }
      let addressInUse = IOError(winsock: CInt(WSAEADDRINUSE), reason: "bind")
      return ioError.localizedDescription == addressInUse.localizedDescription
    #else
      guard let ioError = error as? IOError else { return false }
      return ioError.errnoCode == EADDRINUSE
    #endif
  }

  private func bindOSCode(_ error: Error) -> Int32? {
    guard let ioError = error as? IOError else { return nil }
    #if os(Windows)
      // NIO keeps Winsock's error domain package-private.  We can still retain
      // the typed address-in-use code that controls the retry policy; other
      // Windows domains remain intentionally opaque rather than risking a
      // localized description in the diagnostic.
      return isAddressInUse(ioError) ? Int32(WSAEADDRINUSE) : nil
    #else
      return Int32(ioError.errnoCode)
    #endif
  }

  private func reserveStart() throws -> UUID {
    lock.lock()
    defer { lock.unlock() }
    guard case .idle = lifecycle else {
      throw WebServerError.alreadyRunning
    }
    let token = UUID()
    lifecycle = .starting(token)
    return token
  }

  private func installResources(
    group: MultiThreadedEventLoopGroup,
    threadPool: NIOThreadPool,
    connections: WebConnectionRegistry,
    for token: UUID
  ) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard case .starting(let currentToken) = lifecycle, currentToken == token else {
      return false
    }
    self.group = group
    self.threadPool = threadPool
    self.connections = connections
    return true
  }

  private func installChannel(_ channel: Channel, for token: UUID) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard case .starting(let currentToken) = lifecycle, currentToken == token else {
      return false
    }
    self.channel = channel
    lifecycle = .running(token)
    return true
  }

  private func isRunning(_ token: UUID) -> Bool {
    lock.withLock {
      guard case .running(let currentToken) = lifecycle else { return false }
      return currentToken == token
    }
  }

  private func beginStop(expectedToken: UUID?) -> StopAction {
    lock.lock()
    defer { lock.unlock() }
    switch lifecycle {
    case .starting(let currentToken), .running(let currentToken):
      guard expectedToken == nil || expectedToken == currentToken else { return .none }
      let completion = ShutdownSignal()
      lifecycle = .stopping(currentToken)
      shutdownSignal = completion
      let resources = ShutdownResources(
        token: currentToken,
        channel: channel,
        connections: connections,
        group: group,
        threadPool: threadPool,
        completion: completion
      )
      channel = nil
      connections = nil
      group = nil
      threadPool = nil
      return .shutDown(resources)
    case .stopping(let currentToken):
      guard expectedToken == nil || expectedToken == currentToken else { return .none }
      guard let shutdownSignal else {
        preconditionFailure("stopping lifecycle is missing its shutdown signal")
      }
      return .wait(shutdownSignal)
    case .idle:
      return .none
    }
  }

  private func shutDown(_ resources: ShutdownResources) async {
    try? await resources.channel?.close()
    await resources.connections?.shutdown()
    try? await resources.threadPool?.shutdownGracefully()
    try? await resources.group?.shutdownGracefully()
  }

  private func completeStop(_ resources: ShutdownResources) {
    let completion = lock.withLock { () -> ShutdownSignal in
      guard case .stopping(let currentToken) = lifecycle, currentToken == resources.token else {
        preconditionFailure("shutdown completion did not own the active lifecycle")
      }
      guard shutdownSignal === resources.completion else {
        preconditionFailure("shutdown completion did not own the active signal")
      }
      lifecycle = .idle
      shutdownSignal = nil
      return resources.completion
    }
    completion.finish()
  }
}

public typealias MikroKhorosWebHost = KhorosWebServer
public typealias WebServerError = WebServingError
