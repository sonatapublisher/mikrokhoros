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
import MikroKhorosServices
import MikroKhorosTemplates
import NIOCore
import NIOHTTP1
import NIOPosix

#if os(Windows)
  // WinSDK also defines UUID. Lifecycle tokens use Foundation's value type.
  import struct Foundation.UUID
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
private let webMaximumInventoryScopeMoveBytes = 2_048
private let webMaximumWorldCellMutationBytes = 4_096
private let webMaximumTemplateMutationBytes = 8_192
private let webMaximumCommandRequestBytes = 8_192
private let webMaximumCommandSourceCharacters = 4_096
private let webMaximumCapabilityRequestBytes = 64 * 1_024
private let webMaximumCapabilityStreamChunkBytes = 256 * 1_024 + 128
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
  "view", "world", "container", "focus", "agent", "source", "folder", "inventoryGroup", "package",
  "version",
  "template", "setting",
]
private let webViews: Set<String> = [
  // `packages` is accepted only so an older bookmark can reach the app and
  // be redirected to the canonical Inventory surface. It is not advertised
  // by the primary Web navigation or capability catalog.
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

private struct WebBoundStream: Sendable {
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
  private let userTemplateProduct: PersistentWorldTemplateProductService
  private let agentPresence: WorldAgentPresenceService
  private let webProjections: WebProjectionService
  private let commandConsole: (any WorldCommandConsoleServing)?
  private let webCapabilities: (any WebCapabilityServing)?
  /// The dedicated product-data reset service is intentionally held by the
  /// router, rather than exposed as a generic capability.  Its state machine
  /// therefore remains the single authority for the two confirmations and
  /// the delayed second confirmation.
  private let productDataReset: ProductDataResetService?
  /// The scope-move service owns the short-lived confirmation map.  Keep one
  /// service per local Web router so a browser can perform preview -> first
  /// confirmation -> delayed second confirmation across separate requests.
  /// Its own confirmation lock remains the authority for token transitions;
  /// this lock only protects lazy service construction.
  private let inventoryScopeMoveStateLock = NSLock()
  private var inventoryScopeMoveService: InventoryScopeMoveService?
  /// World-cell mutations use a separate product service because their
  /// confirmation state and exact-object authority are distinct from
  /// Inventory source scope moves.  The router retains one instance so a
  /// browser can perform preview -> begin -> first -> delayed second across
  /// requests without moving the challenge into browser state.
  private let worldCellMutationStateLock = NSLock()
  private var worldCellMutationService: WorldCellMutationService?
  private let assets: WebAssetStore
  /// A router is the native authority boundary for one host instance.  The
  /// capability layer still needs a private action context to bind prepared
  /// plans and command requests, but that value never comes from browser
  /// input.
  private let actionContextID: String
  private let stateLock = NSLock()
  private let productDataResetLock = NSLock()
  private var expectedHost = "127.0.0.1:0"
  private var expectedOrigin = "http://127.0.0.1:0"

  public init(
    projection: WorldProjectionService,
    commandConsole: (any WorldCommandConsoleServing)? = nil,
    webCapabilities: (any WebCapabilityServing)? = nil,
    assets: WebAssetStore = WebAssetStore(),
    productDataReset: ProductDataResetService? = nil
  ) {
    self.projection = projection
    worldCreation = WorldCreationService(layout: projection.layout)
    userTemplateProduct = PersistentWorldTemplateProductService(layout: projection.layout)
    agentPresence = WorldAgentPresenceService(layout: projection.layout, readLockTimeout: 2)
    webProjections = WebProjectionService(layout: projection.layout)
    self.commandConsole = commandConsole
    self.webCapabilities = webCapabilities
    self.productDataReset =
      productDataReset
      ?? (try? ProductDataResetService(
        root: projection.layout.canonicalRoot
      ))
    self.assets = assets
    actionContextID = WebRandomToken.make()
  }

  public func setEndpoint(port: Int) {
    stateLock.lock()
    expectedHost = "127.0.0.1:\(port)"
    expectedOrigin = "http://127.0.0.1:\(port)"
    stateLock.unlock()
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
    return target.path == "/api/v1/web/notification-follow"
      || target.path == "/api/v1/web/report-follow"
  }

  /// Produces the terminal response used when a decoded request arrives after
  /// the listener has entered graceful shutdown.  Authority is established by
  /// the exact loopback Host/Origin pair; no browser credential is involved.
  fileprivate func serviceStoppingResponse(
    for request: KhorosWebRequest
  ) -> KhorosWebResponse {
    let startedAt = ProcessInfo.processInfo.systemUptime
    let response: KhorosWebResponse
    if !validHost(request.headers) || !validOrigin(request.headers, method: request.method) {
      response = failure(400)
    } else {
      response = operationalFailure(503, code: "service_stopping", cause: "service_stopping")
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
      target.path == "/api/v1/web/notification-follow"
        || target.path == "/api/v1/web/report-follow"
    else { return .response(failure(400)) }
    guard request.method.uppercased() == "POST" else { return .response(failure(405)) }
    guard request.headers["content-type"]?.count == 1,
      request.headers["content-type"]?.first == "application/json"
    else { return .response(failure(415)) }
    guard let body = StrictWebRequestBody.decode(request.body, allowsSecret: false) else {
      return .response(failure(400))
    }
    guard let webCapabilities else {
      return .response(operationalFailure(503, code: "capability_unavailable"))
    }
    let context = webCapabilityContext()
    do {
      // Keep already-open clients on the old report spelling working, while
      // validating and executing the canonical notification capability.
      let operationID = canonicalNotificationCapabilityID(body.operationID)
      let descriptor = try webCapabilities.descriptors(in: context)
        .first(where: { $0.id == operationID })
      guard
        descriptor?.interaction == .notificationStream
          || descriptor?.interaction == .reportStream
      else { return .response(failure(400)) }
      let stream = try await webCapabilities.notificationStream(
        WebCapabilityRequest(
          capabilityID: operationID,
          fields: body.fields,
          exactWorldID: body.worldID,
          sessionID: actionContextID,
          interaction: .notificationStream
        ),
        in: context
      )
      var headers = securityHeaders
      headers["content-type"] = "text/plain; charset=utf-8"
      headers["transfer-encoding"] = "chunked"
      let bounded = lifetimeBoundStream(
        stream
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
    // Browser bootstrap/session exchange was intentionally removed.  The
    // local listener is already the authority boundary and serves its API
    // directly after the exact Host/Origin check above.
    if target.path == "/api/v1/session" { return failure(404) }
    if method == "POST" {
      switch target.path {
      case "/api/v1/worlds":
        return createWorld(request: request, target: target)
      case "/api/v1/templates/preview":
        return userTemplateMutation(request: request, target: target, previewOnly: true)
      case "/api/v1/templates":
        return userTemplateMutation(request: request, target: target, previewOnly: false)
      case "/api/v1/world-agents":
        return addWorldAgent(request: request, target: target)
      case "/api/v1/world-command/completions", "/api/v1/world-command/execute":
        return operationalFailure(503, code: "capability_unavailable")
      case "/api/v1/web/completions", "/api/v1/web/execute",
        "/api/v1/web/prepare", "/api/v1/web/commit",
        "/api/v1/web/secret", "/api/v1/web/agent-controller",
        "/api/v1/web/notification-follow", "/api/v1/web/report-follow":
        return operationalFailure(503, code: "capability_unavailable")
      case "/api/v1/settings/data-reset":
        return productDataResetMutation(request: request, target: target)
      case "/api/v1/inventory/scope-move":
        return inventoryScopeMoveMutation(request: request, target: target)
      case "/api/v1/world/cell", "/api/v1/world-cell":
        return worldCellMutation(request: request, target: target)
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
    guard
      target.query.isEmpty || target.path == "/api/v1/world"
        || ["/api/v1/agents", "/api/v1/inventory", "/api/v1/templates"].contains(target.path)
        || target.path == "/api/v1/object" || target.path == "/api/v1/world-agents"
        || target.path == "/api/v1/world-objects"
    else { return failure(400) }
    switch target.path {
    case "/api/v1/web/capabilities":
      return webCapabilityCatalog(headOnly: headOnly)
    case "/api/v1/agents", "/api/v1/inventory", "/api/v1/templates",
      "/api/v1/settings":
      return webProjection(target, headOnly: headOnly)
    case "/api/v1/settings/data-reset":
      guard target.query.isEmpty else { return failure(400) }
      return productDataResetStatus(headOnly: headOnly)
    case "/api/v1/world":
      return world(target: target, headOnly: headOnly)
    case "/api/v1/object":
      return object(target: target, headOnly: headOnly)
    case "/api/v1/world-objects":
      return worldObjects(target: target, headOnly: headOnly)
    case "/api/v1/world-agents":
      return worldAgentOptions(target: target, headOnly: headOnly)
    case "/api/v1/worlds":
      return failure(405)
    case "/api/v1/packages":
      // Package storage is an implementation detail behind Inventory. Keep
      // the old URL an explicit tombstone so it can never become a discoverable
      // projection by accident when new API cases are added.
      return failure(404)
    case "/api/v1/world-command/completions", "/api/v1/world-command/execute":
      return failure(405)
    case "/api/v1/web/completions", "/api/v1/web/execute",
      "/api/v1/web/prepare", "/api/v1/web/commit",
      "/api/v1/web/secret", "/api/v1/web/agent-controller",
      "/api/v1/web/notification-follow", "/api/v1/web/report-follow":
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
    guard request.headers["content-type"]?.count == 1,
      request.headers["content-type"]?.first == "application/json"
    else { return failure(415) }
    if target.path.hasPrefix("/api/v1/web/") {
      return await webCapabilityRoute(
        request,
        target: target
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
    headOnly: Bool
  ) -> KhorosWebResponse {
    guard let webCapabilities else {
      return operationalFailure(503, code: "capability_unavailable")
    }
    do {
      let descriptors = try webCapabilities.descriptors(
        in: webCapabilityContext()
      ).filter { descriptor in
        // The browser catalog is canonical by construction. Package storage
        // and the old report-stream spelling remain accepted only as hidden
        // compatibility paths for clients that already know them.
        descriptor.placement != .packages
          && descriptor.interaction != .reportStream
          && descriptor.id != "inventoryReportsFollow"
      }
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

  private func catalogRequest(_ target: ParsedTarget) -> WebCatalogRequest? {
    let params = target.queryValues
    let allowed: Set<String> = ["offset", "limit", "focus", "partOffset", "q"]
    guard params.allSatisfy({ allowed.contains($0.key) && $0.value.count == 1 }) else { return nil }
    func number(_ key: String, default value: Int, range: ClosedRange<Int>) -> Int? {
      guard let raw = params[key]?.first else { return value }
      guard let parsed = Int(raw), String(parsed) == raw, range.contains(parsed) else { return nil }
      return parsed
    }
    let query = params["q"]?.first ?? ""
    let focus = params["focus"]?.first
    guard let offset = number("offset", default: 0, range: 0...Int.max),
      let partOffset = number("partOffset", default: 0, range: 0...Int.max),
      let limit = number("limit", default: 1_024, range: 1...1_024),
      query.count <= 128, query.utf8.count <= 512,
      !query.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
      params["partOffset"] == nil || (focus != nil && target.path != "/api/v1/agents")
    else { return nil }
    if let focus {
      guard params["offset"] == nil else { return nil }
      if target.path == "/api/v1/templates" {
        guard !focus.isEmpty, focus.utf8.count <= 1_154,
          focus.utf8.allSatisfy({ (0x21...0x7E).contains($0) })
        else { return nil }
      } else {
        guard InventoryIdentity.isValid(focus), focus == focus.lowercased() else { return nil }
      }
    }
    return WebCatalogRequest(
      offset: offset, limit: limit, focus: focus, partOffset: partOffset, query: query
    )
  }

  private func webProjection(
    _ target: ParsedTarget,
    headOnly: Bool
  ) -> KhorosWebResponse {
    do {
      if target.path == "/api/v1/agents", let values = target.queryValues["profile"] {
        guard target.queryValues.count == 1, values.count == 1, let id = values.first,
          InventoryIdentity.isValid(id), id == id.lowercased()
        else { return failure(400) }
        guard let editor = try webProjections.profileEditor(agentID: id) else {
          return failure(404)
        }
        return try json(editor, headOnly: headOnly)
      }
      guard let page = catalogRequest(target) else { return failure(400) }
      switch target.path {
      case "/api/v1/agents":
        return try json(webProjections.agents(request: page), headOnly: headOnly)
      case "/api/v1/inventory":
        return try json(webProjections.inventory(request: page), headOnly: headOnly)
      case "/api/v1/templates":
        return try json(webProjections.templates(request: page), headOnly: headOnly)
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

  /// Resolves a typed ObjectSDK management field through the exact selected
  /// World's human-host service.  The browser supplies only bounded identity
  /// and entered values; it never receives a runtime or Inventory reference.
  /// Objects that do not expose a host resolver simply return no dynamic
  /// options and remain ordinary free-form controls.
  private func resolveObjectManagementOptions(
    objectID: String,
    actionID: String,
    fieldID: String,
    query: String,
    enteredValues: [String: JSONValue],
    worldID: String
  ) throws -> [ObjectManagementOption] {
    let context = try ProductReadContext(layout: projection.layout)
    let runtime = try context.withCanonicalRoot {
      try context.worldRuntime(worldID: worldID)
    }
    guard let object = runtime.harness.findObject(objectID), object !== runtime.harness.world,
      let host = try runtime.humanUsingHostService(for: object)
    else { return [] }
    let request = try ObjectManagementOptionRequest(
      worldID: worldID,
      objectID: objectID,
      actionID: actionID,
      fieldID: fieldID,
      query: query,
      enteredValues: enteredValues
    )
    return try context.withCanonicalRoot {
      try host.resolveManagementOptions(request)
    }
  }

  private func productDataResetStatus(headOnly: Bool) -> KhorosWebResponse {
    guard let productDataReset else {
      return operationalFailure(
        503,
        code: "capability_unavailable",
        cause: "product_data_reset_unavailable"
      )
    }
    productDataResetLock.lock()
    defer { productDataResetLock.unlock() }
    do {
      try productDataReset.recoverPending()
      return try json(
        productDataResetResponse(includeToken: false),
        headOnly: headOnly
      )
    } catch {
      return operationalFailure(
        503,
        code: "capability_unavailable",
        cause: "product_data_reset_status_failed"
      )
    }
  }

  private func productDataResetMutation(
    request: KhorosWebRequest,
    target: ParsedTarget
  ) -> KhorosWebResponse {
    guard target.query.isEmpty else { return failure(400) }
    guard request.headers["content-type"]?.count == 1,
      request.headers["content-type"]?.first == "application/json"
    else { return failure(415) }
    guard let body = StrictProductDataResetBody.decode(request.body) else {
      return failure(400)
    }
    guard let productDataReset else {
      return operationalFailure(
        503,
        code: "capability_unavailable",
        cause: "product_data_reset_unavailable"
      )
    }

    productDataResetLock.lock()
    defer { productDataResetLock.unlock() }
    do {
      switch body.action {
      case "preview":
        try productDataReset.recoverPending()
      case "confirm_first":
        try productDataReset.recoverPending()
        _ = try productDataReset.confirmFirst()
      case "confirm_second":
        try productDataReset.recoverPending()
        guard let token = body.token else { return failure(400) }
        _ = try productDataReset.confirmSecond(token: token)
        // Capture the completed reset state while the root is still the
        // service's empty first-run boundary.  Bootstrap then creates the
        // canonical system sources before this request returns; those sources
        // must not make the just-completed confirmation look cancelled.
        let completedResponse = try productDataResetResponse(includeToken: false)
        // Reset returns the product to its operational first-run state in the
        // same request.  General therefore contains every canonical built-in
        // source immediately; the running Web host does not require a restart
        // and read projections remain free of write side effects.
        try PersistentProductBootstrapService(layout: projection.layout).bootstrap()
        return try json(completedResponse)
      case "cancel":
        // Cancellation is also a startup/recovery boundary.  If a previous
        // reset crashed after staging, restore that state before clearing the
        // in-memory challenge so this endpoint cannot leave partial data
        // behind.
        try productDataReset.recoverPending()
        productDataReset.cancelConfirmation()
      default:
        return failure(400)
      }
      return try json(productDataResetResponse(includeToken: body.action == "confirm_first"))
    } catch {
      return productDataResetFailure(error)
    }
  }

  private func productDataResetResponse(
    includeToken: Bool
  ) throws -> WebProductDataResetResponse {
    guard let productDataReset else {
      throw MikroKhorosError.runtime(
        "product.reset_unavailable",
        "product data reset is unavailable"
      )
    }
    let preview = try productDataReset.preview()
    switch productDataReset.confirmationState {
    case .awaitingFirstConfirmation:
      return WebProductDataResetResponse(
        state: "awaiting_first_confirmation",
        root: preview.root.path,
        dataEntryCount: preview.dataEntryCount,
        emptyState: preview.dataEntryCount == 0 ? "first_run_empty" : nil,
        challengeID: nil,
        token: nil,
        issuedAt: nil,
        unlocksAt: nil,
        expiresAt: nil,
        secondsUntilUnlock: nil,
        secondsUntilExpiry: nil,
        removedExistingData: nil,
        completedAt: nil
      )
    case .waitingForSecondConfirmation(let challenge):
      let now = Date()
      return WebProductDataResetResponse(
        state: "waiting_for_second_confirmation",
        root: challenge.root.path,
        dataEntryCount: preview.dataEntryCount,
        emptyState: nil,
        challengeID: challenge.id,
        token: includeToken ? challenge.token : nil,
        issuedAt: challenge.issuedAt,
        unlocksAt: challenge.unlocksAt,
        expiresAt: challenge.expiresAt,
        secondsUntilUnlock: challenge.secondsUntilUnlocked(at: now),
        secondsUntilExpiry: challenge.secondsUntilExpiry(at: now),
        removedExistingData: nil,
        completedAt: nil
      )
    case .completed(let result):
      return WebProductDataResetResponse(
        state: "completed",
        root: result.root.path,
        dataEntryCount: 0,
        emptyState: "first_run_empty",
        challengeID: nil,
        token: nil,
        issuedAt: nil,
        unlocksAt: nil,
        expiresAt: nil,
        secondsUntilUnlock: 0,
        secondsUntilExpiry: nil,
        removedExistingData: result.removedExistingData,
        completedAt: result.completedAt
      )
    }
  }

  private func productDataResetFailure(_ error: Error) -> KhorosWebResponse {
    guard let runtimeError = error as? MikroKhorosError else {
      return operationalFailure(
        503,
        code: "capability_unavailable",
        cause: "product_data_reset_failed"
      )
    }
    let issue = runtimeError.issue
    let conflictCodes: Set<String> = [
      "product.reset_confirmation_required",
      "product.reset_confirmation_invalid",
      "product.reset_confirmation_locked",
      "product.reset_confirmation_expired",
      "product.reset_busy",
      "product.reset_recovery_required",
    ]
    guard conflictCodes.contains(issue.code) else {
      return operationalFailure(
        503,
        code: "capability_unavailable",
        cause: "product_data_reset_failed"
      )
    }
    let secondsRemaining = issue.details["seconds_remaining"].flatMap(Int.init)
    let response = WebProductDataResetErrorResponse(
      error: issue.code,
      message: productDataResetMessage(for: issue.code),
      secondsRemaining: secondsRemaining
    )
    return (try? json(response, statusCode: 409)) ?? failure(409)
  }

  /// Routes the exact World-cell object surface.  This endpoint is kept
  /// outside the generic capability catalog because it is a product-level
  /// mutation: selecting a source may create/reuse a World source, while
  /// deleting a concrete object may remove a subtree and world-local Using
  /// state.  The dedicated service owns both the product transaction and the
  /// delayed two-confirmation challenge; the Web router only validates the
  /// bounded transport and formats its snapshots.
  private func worldCellMutation(
    request: KhorosWebRequest,
    target: ParsedTarget
  ) -> KhorosWebResponse {
    guard target.query.isEmpty else { return failure(400) }
    guard request.body.count <= webMaximumWorldCellMutationBytes else {
      return failure(413)
    }
    guard request.headers["content-type"]?.count == 1,
      request.headers["content-type"]?.first == "application/json"
    else { return failure(415) }
    guard let body = StrictWorldCellMutationBody.decode(request.body) else {
      return failure(400)
    }

    do {
      switch body.action {
      case "source_options":
        guard let worldID = body.worldID else { return failure(400) }
        return try withWorldCellMutationRead(bootstrap: true) { service in
          let options = try service.sourceOptions(for: worldID)
          return try json(
            WebWorldCellSourceOptionsResponse(
              worldID: worldID, options: options, offset: body.offset))
        }
      case "add_preview", "preview_add":
        guard let worldID = body.worldID,
          let sourceID = body.sourceID,
          let x = body.x,
          let y = body.y
        else { return failure(400) }
        return try withWorldCellMutationRead(bootstrap: true) { service in
          let preview = try service.previewAdd(
            sourceID: sourceID,
            worldID: worldID,
            at: Coordinate(x: x, y: y)
          )
          return try json(WebWorldCellAddResponse.preview(preview))
        }
      case "add":
        guard let worldID = body.worldID,
          let sourceID = body.sourceID,
          let x = body.x,
          let y = body.y
        else { return failure(400) }
        // Bootstrap and recover before handing the request to the mutation
        // service.  The service then acquires its own product lock for the
        // authoritative preview/revalidation and cross-file commit.
        let service = try worldCellMutationService(bootstrap: true)
        let deployment = try service.add(
          sourceID: sourceID,
          worldID: worldID,
          at: Coordinate(x: x, y: y),
          autoAdapt: body.autoAdapt
        )
        return try json(WebWorldCellAddResponse.completed(deployment), statusCode: 201)
      case "delete_preview", "preview_delete":
        guard let worldID = body.worldID, let objectID = body.objectID else {
          return failure(400)
        }
        return try withWorldCellMutationRead(bootstrap: false) { service in
          let preview = try service.previewDelete(worldID: worldID, objectID: objectID)
          return try json(WebWorldCellDeleteResponse.preview(preview))
        }
      case "delete":
        guard let worldID = body.worldID, let objectID = body.objectID else {
          return failure(400)
        }
        let service = try worldCellMutationService(bootstrap: false)
        let result = try service.delete(worldID: worldID, objectID: objectID)
        return try json(WebWorldCellDeleteResponse.completed(result))
      case "begin":
        guard let worldID = body.worldID, let objectID = body.objectID else {
          return failure(400)
        }
        return try withWorldCellMutationRead(bootstrap: false) { service in
          let challenge = try service.beginDelete(worldID: worldID, objectID: objectID)
          return try json(WebWorldCellDeleteResponse.awaitingFirst(challenge))
        }
      case "confirm_first":
        guard let token = body.token else { return failure(400) }
        guard let service = existingWorldCellMutationService() else {
          return worldCellMutationFailure(
            MikroKhorosError.runtime(
              "world.cell_delete_confirmation_required",
              "the World object deletion requires a valid first confirmation"
            )
          )
        }
        let challenge = try service.confirmFirst(token: token)
        return try json(WebWorldCellDeleteResponse.waitingForSecond(challenge))
      case "confirm_second":
        guard let token = body.token else { return failure(400) }
        guard let service = existingWorldCellMutationService() else {
          return worldCellMutationFailure(
            MikroKhorosError.runtime(
              "world.cell_delete_confirmation_required",
              "the World object deletion requires a valid second confirmation"
            )
          )
        }
        let result = try service.confirmSecond(token: token)
        return try json(WebWorldCellDeleteResponse.completed(result))
      case "cancel":
        existingWorldCellMutationService()?.cancelConfirmation(token: body.token)
        return try json(WebWorldCellDeleteResponse.cancelled)
      default:
        return failure(400)
      }
    } catch {
      return worldCellMutationFailure(error)
    }
  }

  /// Opens the same recovered product boundary used by the cell service for
  /// read phases.  Bootstrap is intentionally explicit because a direct
  /// in-process router may be constructed before the long-lived Web server's
  /// startup session; source options must never show a falsely empty General
  /// catalog in that case.
  private func withWorldCellMutationRead<T>(
    bootstrap: Bool,
    _ body: (WorldCellMutationService) throws -> T
  ) throws -> T {
    let lock = try ProductStateLock(
      root: projection.layout.canonicalRoot,
      acquisitionTimeout: ProductReadContext.webReadLockTimeout,
      retryInterval: ProductReadContext.webReadLockRetryInterval
    )
    defer { withExtendedLifetime(lock) {} }
    try ProductDataResetService.recoverPending(
      root: projection.layout.canonicalRoot,
      whileHolding: lock
    )
    try ProductStateTransaction.recoverPending(root: projection.layout.canonicalRoot)
    if bootstrap {
      _ = try PersistentProductBootstrapService(layout: projection.layout).bootstrap(
        whileHolding: lock
      )
    }
    let service = try worldCellMutationServiceAssumingLocked()
    try service.inventory.reloadFromDisk()
    return try body(service)
  }

  private func worldCellMutationService(
    bootstrap: Bool
  ) throws -> WorldCellMutationService {
    let lock = try ProductStateLock(
      root: projection.layout.canonicalRoot,
      acquisitionTimeout: ProductReadContext.webReadLockTimeout,
      retryInterval: ProductReadContext.webReadLockRetryInterval
    )
    defer { withExtendedLifetime(lock) {} }
    try ProductDataResetService.recoverPending(
      root: projection.layout.canonicalRoot,
      whileHolding: lock
    )
    try ProductStateTransaction.recoverPending(root: projection.layout.canonicalRoot)
    if bootstrap {
      _ = try PersistentProductBootstrapService(layout: projection.layout).bootstrap(
        whileHolding: lock
      )
    }
    let service = try worldCellMutationServiceAssumingLocked()
    try service.inventory.reloadFromDisk()
    return service
  }

  /// Lazy construction happens only after recovery/bootstrap has completed.
  /// The service is retained by the router so the Web confirmation sequence
  /// has one bounded challenge authority for its lifetime.
  private func worldCellMutationServiceAssumingLocked()
    throws -> WorldCellMutationService
  {
    worldCellMutationStateLock.lock()
    defer { worldCellMutationStateLock.unlock() }
    if let worldCellMutationService { return worldCellMutationService }
    let configuration = try ConfigurationStore.load(
      from: projection.layout.configurationURL
    )
    let inventory = try InventoryStore(
      url: projection.layout.inventoryURL,
      packageDirectory: projection.layout.packagesDirectoryURL,
      limits: configuration.runtime,
      runtimeRegistry: .installedCLI()
    )
    let service = try WorldCellMutationService(
      inventory: inventory,
      root: projection.layout.canonicalRoot,
      configuration: configuration,
      transactionBoundary: ProductApplicationTransactionCoordinator(
        layout: projection.layout
      )
    )
    worldCellMutationService = service
    return service
  }

  private func existingWorldCellMutationService() -> WorldCellMutationService? {
    worldCellMutationStateLock.withLock { worldCellMutationService }
  }

  private func worldCellMutationFailure(_ error: Error) -> KhorosWebResponse {
    if let cellError = error as? WorldCellMutationError {
      let code: String
      let message: String
      let statusCode: Int
      switch cellError {
      case .objectNotFound:
        code = "world.cell_object_not_found"
        message = "The exact World object no longer exists."
        statusCode = 404
      case .worldRootCannotBeDeleted:
        code = "world.cell_world_root_forbidden"
        message = "The World root is not a concrete object and cannot be deleted."
        statusCode = 409
      case .fixedBackpackAttachment:
        code = "object.fixed_agent_attachment"
        message = "Backpack is a fixed agent attachment; use backpack open or close."
        statusCode = 409
      case .objectLineageMissing:
        code = "world.cell_object_lineage_missing"
        message = "The exact World object has no verified Inventory source lineage."
        statusCode = 409
      case .objectNotPlacedInWorld:
        code = "world.cell_object_not_placed"
        message = "Only an object placed in a World cell can use this action."
        statusCode = 409
      case .deletionPreviewChanged:
        code = "world.cell_delete_plan_stale"
        message = "The exact object or its impact changed; preview it again."
        statusCode = 409
      }
      return webWorldCellErrorResponse(code: code, message: message, statusCode: statusCode)
    }

    guard let runtimeError = error as? MikroKhorosError else {
      return operationalFailure(
        503,
        code: "capability_unavailable",
        cause: "world_cell_mutation_failed"
      )
    }
    let issue = runtimeError.issue
    let statusCode: Int
    if issue.code == "world.cell_source_deleted"
      || issue.code == "world.cell_source_scope_mismatch"
      || issue.code == "world.cell_add_plan_stale"
      || issue.code == "world.cell_delete_plan_stale"
      || issue.code == "world.cell_delete_confirmation_required"
      || issue.code == "world.cell_delete_confirmation_not_required"
      || issue.code == "world.cell_delete_confirmation_locked"
      || issue.code == "world.cell_delete_confirmation_expired"
      || issue.code == "object.fork_install_duplicate"
      || issue.code == "object.fork_install_stale_duplicate"
      || issue.code == "object.fixed_agent_attachment"
    {
      statusCode = 409
    } else if issue.code == "world.id_invalid" || issue.code == "world.identity_invalid" {
      statusCode = 400
    } else if issue.code == "world.persistence_failed" {
      return operationalFailure(
        503,
        code: "capability_unavailable",
        cause: "world_cell_persistence_failed"
      )
    } else {
      return operationalFailure(
        503,
        code: "capability_unavailable",
        cause: "world_cell_mutation_failed"
      )
    }
    return webWorldCellErrorResponse(
      code: issue.code,
      message: issue.message,
      statusCode: statusCode,
      secondsRemaining: issue.details["seconds_remaining"].flatMap(Int.init)
    )
  }

  private func webWorldCellErrorResponse(
    code: String,
    message: String,
    statusCode: Int,
    secondsRemaining: Int? = nil
  ) -> KhorosWebResponse {
    let response = WebWorldCellErrorResponse(
      error: code,
      message: String(message.prefix(256)),
      secondsRemaining: secondsRemaining
    )
    return (try? json(response, statusCode: statusCode)) ?? failure(statusCode)
  }

  /// Routes the dedicated Inventory scope operation.  This is intentionally
  /// not a generic Web capability: moving an object between General and a
  /// World has a product-level transaction and, when dependent installations
  /// exist, a host-owned two-confirmation protocol.
  private func inventoryScopeMoveMutation(
    request: KhorosWebRequest,
    target: ParsedTarget
  ) -> KhorosWebResponse {
    guard target.query.isEmpty else { return failure(400) }
    guard request.body.count <= webMaximumInventoryScopeMoveBytes else {
      return failure(413)
    }
    guard request.headers["content-type"]?.count == 1,
      request.headers["content-type"]?.first == "application/json"
    else { return failure(415) }
    guard let body = StrictInventoryScopeMoveBody.decode(request.body) else {
      return failure(400)
    }

    do {
      switch body.action {
      case "preview", "begin":
        guard let objectID = body.objectID, let destination = body.destination else {
          return failure(400)
        }
        let scope = try inventoryScopeMoveDestination(destination)
        if body.action == "preview" {
          return try withInventoryScopeMoveRead { service in
            let preview = try service.preview(id: objectID, to: scope)
            return try json(WebInventoryScopeMoveResponse.preview(preview))
          }
        }
        // Read the preview under the product lock, then let the service own
        // the actual harmless move or challenge creation. Calling move from
        // inside the read helper would try to acquire the same product lock a
        // second time and deadlock the local Web request.
        let (service, preview) = try withInventoryScopeMoveRead { service in
          (service, try service.preview(id: objectID, to: scope))
        }
        if !preview.requiresConfirmation {
          let result = try service.move(id: objectID, to: scope)
          return try json(
            WebInventoryScopeMoveResponse.completed(
              preview: preview,
              result: result
            )
          )
        }
        let challenge = try service.beginMove(id: objectID, to: scope)
        return try json(WebInventoryScopeMoveResponse.awaitingFirst(challenge))
      case "confirm_first":
        guard let token = body.token else { return failure(400) }
        return try withInventoryScopeMoveRead { service in
          let challenge = try service.confirmFirst(token: token)
          return try json(WebInventoryScopeMoveResponse.waitingForSecond(challenge))
        }
      case "confirm_second":
        guard let token = body.token else { return failure(400) }
        guard let service = existingInventoryScopeMoveService() else {
          return inventoryScopeMoveFailure(
            MikroKhorosError.runtime(
              "inventory.move_confirmation_required",
              "the Inventory move requires a valid first confirmation"
            )
          )
        }
        let result = try service.confirmSecond(token: token)
        return try json(
          WebInventoryScopeMoveResponse.completed(
            preview: nil,
            result: result
          )
        )
      case "cancel":
        existingInventoryScopeMoveService()?.cancelConfirmation(token: body.token)
        return try json(WebInventoryScopeMoveResponse.cancelled)
      default:
        return failure(400)
      }
    } catch {
      return inventoryScopeMoveFailure(error)
    }
  }

  /// Preview and first-confirmation requests are read phases.  Hold the
  /// product lock while loading/recovering and calling the service so the
  /// preview cannot combine an Inventory document from one generation with a
  /// World catalog from another.  The second confirmation deliberately does
  /// not use this helper: ``InventoryScopeMoveService.confirmSecond`` acquires
  /// the product lock for its atomic commit.
  private func withInventoryScopeMoveRead<T>(
    _ body: (InventoryScopeMoveService) throws -> T
  ) throws -> T {
    let lock = try ProductStateLock(
      root: projection.layout.canonicalRoot,
      acquisitionTimeout: ProductReadContext.webReadLockTimeout,
      retryInterval: ProductReadContext.webReadLockRetryInterval
    )
    defer { withExtendedLifetime(lock) {} }
    try ProductDataResetService.recoverPending(
      root: projection.layout.canonicalRoot,
      whileHolding: lock
    )
    try ProductStateTransaction.recoverPending(root: projection.layout.canonicalRoot)
    let service = try inventoryScopeMoveServiceAssumingLocked()
    try service.inventory.reloadFromDisk()
    return try body(service)
  }

  /// Lazy construction happens only after the caller has taken the product
  /// lock.  The service is retained by the router so its bounded challenge
  /// state survives the individual HTTP requests in a Web confirmation flow.
  private func inventoryScopeMoveServiceAssumingLocked() throws
    -> InventoryScopeMoveService
  {
    inventoryScopeMoveStateLock.lock()
    defer { inventoryScopeMoveStateLock.unlock() }
    if let inventoryScopeMoveService { return inventoryScopeMoveService }
    let configuration = try ConfigurationStore.load(
      from: projection.layout.configurationURL
    )
    let inventory = try InventoryStore(
      url: projection.layout.inventoryURL,
      packageDirectory: projection.layout.packagesDirectoryURL,
      limits: configuration.runtime,
      runtimeRegistry: .installedCLI()
    )
    let service = try InventoryScopeMoveService(
      inventory: inventory,
      root: projection.layout.canonicalRoot,
      configuration: configuration,
      transactionBoundary: ProductApplicationTransactionCoordinator(
        layout: projection.layout
      )
    )
    inventoryScopeMoveService = service
    return service
  }

  private func existingInventoryScopeMoveService() -> InventoryScopeMoveService? {
    inventoryScopeMoveStateLock.withLock { inventoryScopeMoveService }
  }

  private func inventoryScopeMoveDestination(
    _ value: String
  ) throws -> InventoryObjectScope {
    if value == "general" { return .general }
    guard InventoryIdentity.isValid(value) else {
      throw MikroKhorosError.runtime(
        "world.id_invalid",
        "the selected World identity is invalid"
      )
    }
    return .world(value)
  }

  private func inventoryScopeMoveFailure(_ error: Error) -> KhorosWebResponse {
    guard let runtimeError = error as? MikroKhorosError else {
      return operationalFailure(
        503,
        code: "capability_unavailable",
        cause: "inventory_scope_move_failed"
      )
    }
    let issue = runtimeError.issue
    let conflictCodes: Set<String> = [
      "inventory.move_confirmation_required",
      "inventory.move_confirmation_locked",
      "inventory.move_confirmation_expired",
      "inventory.move_confirmation_unavailable",
      "inventory.move_plan_stale",
      "inventory.move_recovery_failed",
      "inventory.move_destination_contaminated",
    ]
    let statusCode: Int
    if issue.code == "inventory.move_destination_missing"
      || issue.code == "world.id_invalid"
    {
      statusCode = 400
    } else if issue.code == "inventory.object_not_found" {
      statusCode = 404
    } else if conflictCodes.contains(issue.code) || issue.code.hasPrefix("inventory.move_") {
      statusCode = 409
    } else {
      return operationalFailure(
        503,
        code: "capability_unavailable",
        cause: "inventory_scope_move_failed"
      )
    }
    let response = WebInventoryScopeMoveErrorResponse(
      error: issue.code,
      message: inventoryScopeMoveMessage(for: issue.code),
      secondsRemaining: issue.details["seconds_remaining"].flatMap(Int.init)
    )
    return (try? json(response, statusCode: statusCode)) ?? failure(statusCode)
  }

  private func inventoryScopeMoveMessage(for code: String) -> String {
    switch code {
    case "inventory.move_confirmation_required":
      return "This move has installed World duplicates. Confirm it twice to remove them."
    case "inventory.move_confirmation_locked":
      return "The second confirmation is locked until the safety countdown finishes."
    case "inventory.move_confirmation_expired":
      return "The move confirmation expired. Preview the move and start again."
    case "inventory.move_plan_stale":
      return "Inventory or World state changed. Preview the move again."
    case "inventory.move_destination_missing":
      return "Choose a World that exists in the current World list."
    case "inventory.move_destination_contaminated":
      return "The destination already contains this object. Choose another destination."
    case "inventory.move_recovery_failed":
      return "The move needs product recovery before it can be retried."
    case "world.id_invalid":
      return "Choose General or an exact World from the current World list."
    default:
      return "The Inventory move could not be completed."
    }
  }

  private func productDataResetMessage(for code: String) -> String {
    switch code {
    case "product.reset_confirmation_required":
      return "Confirm the reset in two steps before product data can be deleted."
    case "product.reset_confirmation_invalid":
      return "That reset confirmation is no longer valid. Start again."
    case "product.reset_confirmation_locked":
      return "The second confirmation is locked until the countdown finishes."
    case "product.reset_confirmation_expired":
      return "The reset confirmation expired. Start the two-step confirmation again."
    case "product.reset_busy":
      return "Product data is busy. Try again when the current operation finishes."
    case "product.reset_recovery_required":
      return "An interrupted reset needs recovery before another reset can begin."
    default:
      return "Product data reset could not be completed."
    }
  }

  private func webCapabilityRoute(
    _ request: KhorosWebRequest,
    target: ParsedTarget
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
    let context = webCapabilityContext()
    do {
      switch target.path {
      case "/api/v1/web/completions":
        guard let body = StrictWebCompletionBody.decode(request.body) else {
          return failure(400)
        }
        if let objectID = body.objectID, let actionID = body.actionID {
          guard let worldID = body.worldID,
            InventoryIdentity.isValid(worldID),
            InventoryIdentity.isValid(objectID)
          else { return failure(400) }
          let options = try resolveObjectManagementOptions(
            objectID: objectID,
            actionID: actionID,
            fieldID: body.fieldID,
            query: body.source,
            enteredValues: body.enteredValues,
            worldID: worldID
          )
          return try json(
            WebManagementOptionsResponse(values: Array(options.prefix(64)))
          )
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
          WebCapabilityCommitRequest(planID: body.planID, sessionID: actionContextID),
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
          guard
            ![
              .confirmation, .secret, .agentController, .reportStream, .notificationStream,
            ].contains(mode)
          else { return failure(400) }
        }
        let capabilityRequest = WebCapabilityRequest(
          capabilityID: body.operationID,
          fields: body.fields,
          exactWorldID: body.worldID,
          sessionID: actionContextID,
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

  private func lifetimeBoundStream(
    _ source: AsyncThrowingStream<String, Error>
  ) -> WebBoundStream {
    let lifetime = WebStreamLifetime()
    let stream = AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
      let relay = Task {
        do {
          for try await chunk in source {
            guard !Task.isCancelled else { break }
            if lifetime.mayYield { continuation.yield(chunk) }
          }
        } catch {
          if lifetime.mayYield { continuation.finish(throwing: error) }
        }
        continuation.finish()
      }
      // Keep the relay reachable from the request handler so a disconnected
      // client or a server stop can cancel and join it.  Access is bound to
      // this native router/connection lifetime; browser credentials do not
      // participate in stream delivery.
      lifetime.install(relay)
    }
    return WebBoundStream(stream: stream, lifetime: lifetime)
  }

  private func webCapabilityContext() -> WebCapabilityContext {
    stateLock.withLock {
      WebCapabilityContext(
        layout: projection.layout,
        sessionID: actionContextID,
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
      // This is an internal prepared-plan/action-context mismatch, not
      // browser authentication. Keep it in the bounded plan-invalid family;
      // the web transport has no browser credential to expire.
      return failure(410, cause: "capability_plan_invalid")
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

  private func createWorld(
    request: KhorosWebRequest,
    target: ParsedTarget
  ) -> KhorosWebResponse {
    guard target.query.isEmpty else { return failure(400) }
    guard request.body.count <= webMaximumWorldCreationBytes else { return failure(413) }
    guard request.headers["content-type"]?.count == 1,
      request.headers["content-type"]?.first == "application/json"
    else { return failure(415) }
    guard let body = StrictWorldCreationBody.decode(request.body) else { return failure(400) }
    do {
      let result = try worldCreation.createWorld(
        name: body.name,
        selection: body.selection
      )
      return try json(result, statusCode: 201)
    } catch WorldCreationError.invalidName {
      return failure(400)
    } catch let error as WorldTemplateError {
      switch error {
      case .invalid, .notFound, .sourceUnavailable, .objectUnmaterializable,
        .placementConflict, .stalePlan:
        return failure(400, cause: "world_template_invalid")
      case .corrupt, .unsupportedSchema, .transactionRequired:
        return operationalFailure(
          503,
          code: "capability_unavailable",
          cause: "world_template_unavailable"
        )
      }
    } catch {
      return operationalFailure(
        503,
        code: "capability_unavailable",
        cause: "world_creation_failure"
      )
    }
  }

  /// Captures a complete, sanitized spatial World into the durable user
  /// template store. The product service owns the read lock, recovery, and
  /// transaction; this route only validates the bounded wire DTO and maps its
  /// result to a redacted preview/creation response.
  private func userTemplateMutation(
    request: KhorosWebRequest,
    target: ParsedTarget,
    previewOnly: Bool
  ) -> KhorosWebResponse {
    guard target.query.isEmpty else { return failure(400) }
    guard request.body.count <= webMaximumTemplateMutationBytes else {
      return failure(413)
    }
    guard request.headers["content-type"]?.count == 1,
      request.headers["content-type"]?.first == "application/json"
    else { return failure(415) }
    guard let body = StrictUserTemplateBody.decode(request.body) else {
      return failure(400)
    }
    do {
      let requestValue = try WebUserTemplateCaptureRequest(
        worldID: body.worldID,
        templateID: body.templateID,
        version: body.version,
        displayName: body.displayName,
        summary: body.summary
      )
      if previewOnly {
        let preview = try userTemplateProduct.preview(requestValue)
        return try json(WebUserTemplateCaptureResponse(preview: preview))
      }
      let result = try userTemplateProduct.create(requestValue)
      return try json(
        WebUserTemplateCaptureResponse(result: result),
        statusCode: 201
      )
    } catch let error as WorldTemplateError {
      switch error {
      case .invalid, .notFound, .sourceUnavailable, .objectUnmaterializable,
        .placementConflict, .stalePlan:
        return failure(400, cause: "template_request_invalid")
      case .corrupt, .unsupportedSchema:
        return operationalFailure(
          503,
          code: "capability_unavailable",
          cause: "template_catalog_unavailable"
        )
      case .transactionRequired:
        return operationalFailure(
          503,
          code: "capability_unavailable",
          cause: "template_transaction_unavailable"
        )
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
        code: "capability_unavailable",
        cause: previewOnly ? "template_preview_failure" : "template_creation_failure"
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

  /// Cursor-paged exact World object index. This is intentionally a separate
  /// read route from the bounded World map response: the latter remains fast
  /// for the dot-grid, while this route lets a human inspect every placed,
  /// nested, held, or attached instance without a 256-row truncation.
  private func worldObjects(target: ParsedTarget, headOnly: Bool) -> KhorosWebResponse {
    guard target.allowedQueryKeys.allSatisfy({ ["cursor", "limit", "world"].contains($0) }),
      target.queryValues.allSatisfy({ $0.value.count == 1 }),
      let world = target.queryValues["world"]?.first,
      InventoryIdentity.isValid(world)
    else { return failure(400) }
    let cursor = target.queryValues["cursor"]?.first
    if let cursor, !InventoryIdentity.isValid(cursor) { return failure(400) }
    let limit: Int
    if let rawLimit = target.queryValues["limit"]?.first {
      guard let parsed = Int(rawLimit), (1...256).contains(parsed) else {
        return failure(400)
      }
      limit = parsed
    } else {
      limit = 128
    }
    do {
      let snapshot = try projection.objectIndexSnapshot(
        world: world,
        cursor: cursor,
        limit: limit
      )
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
        cause: "world_object_index_failure"
      )
    }
  }

  private func worldAgentOptions(
    target: ParsedTarget,
    headOnly: Bool
  ) -> KhorosWebResponse {
    let rawOffset = target.queryValues["offset"]?.first ?? "0"
    guard target.allowedQueryKeys == ["world"] || target.allowedQueryKeys == ["offset", "world"],
      target.queryValues["world"]?.count == 1, (target.queryValues["offset"]?.count ?? 1) == 1,
      let offset = Int(rawOffset), offset >= 0, String(offset) == rawOffset,
      let worldID = target.queryValues["world"]?.first,
      InventoryIdentity.isValid(worldID)
    else { return failure(400) }
    do {
      return try json(agentPresence.options(worldID: worldID, offset: offset), headOnly: headOnly)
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

  /// Adds an opaque correlation value to every response. Operational failures
  /// from an authority-valid local caller get a stable body that can be shown
  /// to a user and correlated with the redacted host-side diagnostic, while
  /// authority failures retain the deliberately generic contract.
  private func finalize(
    _ response: KhorosWebResponse,
    request: KhorosWebRequest,
    requestID: String,
    startedAt: TimeInterval
  ) -> KhorosWebResponse {
    var headers = response.headers
    headers[webRequestIDHeader] = requestID
    // Host and Origin are the trust boundary. The listener is loopback-only,
    // so an authority-valid request is already inside the native host
    // boundary; no browser credential is needed to promote an operational
    // failure to its stable envelope.
    guard validHost(request.headers), validOrigin(request.headers, method: request.method) else {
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
    case "/", "/styles.css", "/app.js", "/catalog.js", "/brand.svg", "/favicon.svg":
      return path
    case "/api/v1/agents", "/api/v1/inventory",
      "/api/v1/templates", "/api/v1/settings", "/api/v1/settings/data-reset", "/api/v1/world",
      "/api/v1/object", "/api/v1/world-objects", "/api/v1/world-agents", "/api/v1/worlds",
      "/api/v1/inventory/scope-move",
      "/api/v1/world/cell", "/api/v1/world-cell",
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

  private func canonicalNotificationCapabilityID(_ id: String) -> String {
    id == "inventoryReportsFollow" ? "worldNotificationsFollow" : id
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

/// Wire response for the Settings-only product reset state machine.  The
/// token is emitted only by the first confirmation response; a status read
/// never gives a browser a fresh token for a pending challenge.
private struct WebProductDataResetResponse: Encodable {
  let state: String
  let root: String
  let dataEntryCount: Int
  let emptyState: String?
  let challengeID: String?
  let token: String?
  let issuedAt: Date?
  let unlocksAt: Date?
  let expiresAt: Date?
  let secondsUntilUnlock: Int?
  let secondsUntilExpiry: Int?
  let removedExistingData: Bool?
  let completedAt: Date?

  enum CodingKeys: String, CodingKey {
    case state, root
    case dataEntryCount = "data_entry_count"
    case emptyState = "empty_state"
    case challengeID = "challenge_id"
    case token
    case issuedAt = "issued_at"
    case unlocksAt = "unlocks_at"
    case expiresAt = "expires_at"
    case secondsUntilUnlock = "seconds_until_unlock"
    case secondsUntilExpiry = "seconds_until_expiry"
    case removedExistingData = "removed_existing_data"
    case completedAt = "completed_at"
  }
}

private struct WebProductDataResetErrorResponse: Encodable {
  let error: String
  let message: String
  let secondsRemaining: Int?

  enum CodingKeys: String, CodingKey {
    case error, message
    case secondsRemaining = "seconds_remaining"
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
  case .migrationRequired:
    "projection_migration_required"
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
  let kind: String?
  let control: String?
  let completion: String
  let historyPolicy: String
  let defaultValue: String?
  let currentValue: String?
  let effectiveValue: String?
  let valueSource: String?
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
    kind = field.kind
    control = field.control
    completion = field.completion.canonicalKind
    historyPolicy = field.historyPolicy.rawValue
    defaultValue = field.safeDefault
    currentValue = field.currentValue
    effectiveValue = field.effectiveValue
    valueSource = field.valueSource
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

/// Dynamic ObjectSDK management options use the same bounded Web transport as
/// command completions, but carry the exact object/action context required by
/// ``ObjectHumanHostService``.  Keep this response additive so older command
/// completion clients continue to receive their existing value/label rows.
private struct WebManagementOptionsResponse: Encodable {
  let values: [ObjectManagementOption]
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

private struct StrictProductDataResetBody {
  let action: String
  let token: String?

  static func decode(_ data: Data) -> StrictProductDataResetBody? {
    guard let object = StrictJSONDocument.object(data),
      Set(object.keys).isSubset(of: ["action", "token"]),
      let action = StrictWebRequestBody.boundedString(object["action"], maximum: 32),
      ["preview", "confirm_first", "confirm_second", "cancel"].contains(action)
    else { return nil }
    let token: String?
    if let raw = object["token"] {
      guard let value = StrictWebRequestBody.boundedString(raw, maximum: 128) else {
        return nil
      }
      token = value
    } else {
      token = nil
    }
    if action == "confirm_second", token == nil { return nil }
    return StrictProductDataResetBody(action: action, token: token)
  }
}

/// Strict body for the dedicated Inventory scope-move state machine.  The
/// route deliberately accepts only primitive values and an exact key set per
/// action; this prevents Foundation's permissive JSON object decoder from
/// silently folding duplicate or unknown members into a mutation request.
private struct StrictInventoryScopeMoveBody {
  let action: String
  let objectID: String?
  let destination: String?
  let token: String?

  static func decode(_ data: Data) -> StrictInventoryScopeMoveBody? {
    guard let object = StrictJSONPrimitiveObject.decode(data),
      let actionValue = object["action"],
      case .string(let action) = actionValue,
      ["preview", "begin", "confirm_first", "confirm_second", "cancel"].contains(action)
    else { return nil }

    let objectID: String?
    let destination: String?
    let token: String?
    switch action {
    case "preview", "begin":
      guard Set(object.keys) == ["action", "object_id", "to"],
        let objectValue = object["object_id"],
        case .string(let decodedObjectID) = objectValue,
        InventoryIdentity.isValid(decodedObjectID),
        let destinationValue = object["to"],
        case .string(let decodedDestination) = destinationValue,
        decodedDestination == "general" || InventoryIdentity.isValid(decodedDestination)
      else { return nil }
      objectID = decodedObjectID
      destination = decodedDestination
      token = nil
    case "confirm_first", "confirm_second":
      guard Set(object.keys) == ["action", "token"],
        let tokenValue = object["token"],
        case .string(let decodedToken) = tokenValue,
        InventoryIdentity.isValid(decodedToken)
      else { return nil }
      objectID = nil
      destination = nil
      token = decodedToken
    case "cancel":
      guard Set(object.keys).isSubset(of: ["action", "token"]) else { return nil }
      if let tokenValue = object["token"] {
        guard case .string(let decodedToken) = tokenValue,
          InventoryIdentity.isValid(decodedToken)
        else { return nil }
        token = decodedToken
      } else {
        token = nil
      }
      objectID = nil
      destination = nil
    default:
      return nil
    }
    return StrictInventoryScopeMoveBody(
      action: action,
      objectID: objectID,
      destination: destination,
      token: token
    )
  }
}

/// Strict body for the exact World-cell Add/Delete endpoint.  Cell mutations
/// are deliberately not represented as generic `inventoryDeploy` or
/// `inventoryCopiesDelete` capability requests: the object ID, source ID,
/// coordinate, and confirmation action are all validated as one bounded
/// product-level request.
private struct StrictWorldCellMutationBody {
  let action: String
  private(set) var offset: Int = 0
  let worldID: String?
  let sourceID: String?
  let objectID: String?
  let x: Int?
  let y: Int?
  let autoAdapt: Bool
  let token: String?

  static func decode(_ data: Data) -> StrictWorldCellMutationBody? {
    guard let object = StrictJSONPrimitiveObject.decode(data),
      let actionValue = object["action"],
      case .string(let action) = actionValue,
      action.count <= 32,
      !action.contains("\0")
    else { return nil }

    switch action {
    case "source_options", "options":
      guard Set(object.keys).isSubset(of: ["action", "world_id", "offset"]),
        let worldID = exactIdentity(object["world_id"]),
        case .integer(let offset) = object["offset"] ?? .integer(0), offset >= 0
      else { return nil }
      return StrictWorldCellMutationBody(
        action: "source_options", offset: offset, worldID: worldID, sourceID: nil,
        objectID: nil, x: nil, y: nil, autoAdapt: false, token: nil)
    case "add_preview", "preview_add", "add":
      let required: Set<String> = ["action", "source_id", "world_id", "x", "y"]
      guard Set(object.keys).isSubset(of: required.union(["auto_adapt"])),
        required.isSubset(of: Set(object.keys)),
        let worldID = exactIdentity(object["world_id"]),
        let sourceID = exactIdentity(object["source_id"]),
        let x = boundedCoordinate(object["x"]),
        let y = boundedCoordinate(object["y"])
      else { return nil }
      let autoAdapt: Bool
      if let raw = object["auto_adapt"] {
        guard case .boolean(let value) = raw else { return nil }
        autoAdapt = value
      } else {
        autoAdapt = false
      }
      return StrictWorldCellMutationBody(
        action: action == "preview_add" ? "add_preview" : action,
        worldID: worldID,
        sourceID: sourceID,
        objectID: nil,
        x: x,
        y: y,
        autoAdapt: autoAdapt,
        token: nil
      )
    case "delete_preview", "preview_delete", "delete", "begin":
      guard Set(object.keys) == ["action", "object_id", "world_id"],
        let worldID = exactIdentity(object["world_id"]),
        let objectID = exactIdentity(object["object_id"])
      else { return nil }
      // `world_id` is required for all cell operations. The key-set check
      // above is written out below to retain strict duplicate/unknown-key
      // rejection while making the required World identity explicit.
      return StrictWorldCellMutationBody(
        action: action == "preview_delete" ? "delete_preview" : action,
        worldID: worldID,
        sourceID: nil,
        objectID: objectID,
        x: nil,
        y: nil,
        autoAdapt: false,
        token: nil
      )
    case "confirm_first", "confirm_second":
      guard Set(object.keys) == ["action", "token"],
        let token = exactIdentity(object["token"])
      else { return nil }
      return StrictWorldCellMutationBody(
        action: action,
        worldID: nil,
        sourceID: nil,
        objectID: nil,
        x: nil,
        y: nil,
        autoAdapt: false,
        token: token
      )
    case "cancel":
      guard Set(object.keys).isSubset(of: ["action", "token"]) else { return nil }
      let token: String?
      if let raw = object["token"] {
        guard let value = exactIdentity(raw) else { return nil }
        token = value
      } else {
        token = nil
      }
      return StrictWorldCellMutationBody(
        action: action,
        worldID: nil,
        sourceID: nil,
        objectID: nil,
        x: nil,
        y: nil,
        autoAdapt: false,
        token: token
      )
    default:
      return nil
    }
  }

  private static func exactIdentity(_ value: StrictJSONPrimitive?) -> String? {
    guard case .string(let value) = value,
      InventoryIdentity.isValid(value)
    else { return nil }
    return value
  }

  private static func boundedCoordinate(_ value: StrictJSONPrimitive?) -> Int? {
    guard case .integer(let value) = value,
      (-1_000_000...1_000_000).contains(value)
    else { return nil }
    return value
  }
}

private struct WebWorldCellSourceOptionResponse: Encodable {
  let id: String
  let name: String
  let scope: String
  let worldID: String?

  enum CodingKeys: String, CodingKey {
    case id, name, scope
    case worldID = "world_id"
  }

  init(_ option: WorldCellSourceOption) {
    id = option.id
    name = option.name
    scope = option.scope.isGeneral ? "general" : "world"
    worldID = option.scope.worldID
  }
}

private struct WebWorldCellSourceOptionsResponse: Encodable {
  let state: String
  let worldID: String
  let sources: [WebWorldCellSourceOptionResponse]
  let page: WebCatalogPage?

  enum CodingKeys: String, CodingKey {
    case state
    case worldID = "world_id"
    case sources
    case page
  }

  init(worldID: String, options: [WorldCellSourceOption], offset: Int) {
    state = "source_options"
    self.worldID = worldID
    let window = WebCatalogPage(total: options.count, offset: offset, limit: 256)
    page = options.count > window.limit || offset > 0 ? window : nil
    sources = window.slice(options).map(WebWorldCellSourceOptionResponse.init)
  }
}

private struct WebWorldCellAddResponse: Encodable {
  let state: String
  let worldID: String
  let sourceID: String
  let sourceName: String?
  let sourceScope: String?
  let x: Int?
  let y: Int?
  let willCreateWorldSource: Bool?
  let objectID: String?
  let actualX: Int?
  let actualY: Int?

  enum CodingKeys: String, CodingKey {
    case state
    case worldID = "world_id"
    case sourceID = "source_id"
    case sourceName = "source_name"
    case sourceScope = "source_scope"
    case x, y
    case willCreateWorldSource = "will_create_world_source"
    case objectID = "object_id"
    case actualX = "actual_x"
    case actualY = "actual_y"
  }

  static func preview(_ preview: WorldCellAddPreview) -> WebWorldCellAddResponse {
    WebWorldCellAddResponse(
      state: "add_preview",
      worldID: preview.worldID,
      sourceID: preview.source.id,
      sourceName: preview.source.name,
      sourceScope: preview.source.scope.isGeneral ? "general" : "world",
      x: preview.coordinate.x,
      y: preview.coordinate.y,
      willCreateWorldSource: preview.willCreateWorldSource,
      objectID: nil,
      actualX: nil,
      actualY: nil
    )
  }

  static func completed(_ deployment: ObjectDeploymentRecord) -> WebWorldCellAddResponse {
    WebWorldCellAddResponse(
      state: "added",
      worldID: deployment.destinationObjectID,
      sourceID: deployment.snapshot.lineage.inventoryObjectID,
      sourceName: nil,
      sourceScope: nil,
      x: deployment.requestedCoordinate.x,
      y: deployment.requestedCoordinate.y,
      willCreateWorldSource: nil,
      objectID: deployment.snapshot.objectID,
      actualX: deployment.actualCoordinate.x,
      actualY: deployment.actualCoordinate.y
    )
  }
}

private struct WebWorldCellErrorResponse: Encodable {
  let error: String
  let message: String
  let secondsRemaining: Int?

  enum CodingKeys: String, CodingKey {
    case error, message
    case secondsRemaining = "seconds_remaining"
  }
}

private struct WebWorldCellDeleteResponse: Encodable {
  let state: String
  let worldID: String?
  let objectID: String?
  let inventorySourceID: String?
  let rootObjectIDs: [String]
  let affectedObjectIDs: [String]
  let usingObjectIDs: [String]
  let listenerObjectIDs: [String]
  let restockRuleIDs: [String]
  let notificationIDs: [String]
  let custodyObjectIDs: [String]
  let equipmentBindingObjectIDs: [String]
  let agentBindingIDs: [String]
  let requiresTwoConfirmations: Bool
  let affectedObjectCount: Int
  let custodyObjectCount: Int
  let agentBindingCount: Int
  let challengeID: String?
  let token: String?
  let issuedAt: Date?
  let unlocksAt: Date?
  let expiresAt: Date?
  let secondsUntilUnlock: Int?
  let secondsUntilExpiry: Int?

  enum CodingKeys: String, CodingKey {
    case state
    case worldID = "world_id"
    case objectID = "object_id"
    case inventorySourceID = "inventory_source_id"
    case rootObjectIDs = "root_object_ids"
    case affectedObjectIDs = "affected_object_ids"
    case usingObjectIDs = "using_object_ids"
    case listenerObjectIDs = "listener_object_ids"
    case restockRuleIDs = "restock_rule_ids"
    case notificationIDs = "notification_ids"
    case custodyObjectIDs = "custody_object_ids"
    case equipmentBindingObjectIDs = "equipment_binding_object_ids"
    case agentBindingIDs = "agent_binding_ids"
    case requiresTwoConfirmations = "requires_two_confirmations"
    case affectedObjectCount = "affected_object_count"
    case custodyObjectCount = "custody_object_count"
    case agentBindingCount = "agent_binding_count"
    case challengeID = "challenge_id"
    case token
    case issuedAt = "issued_at"
    case unlocksAt = "unlocks_at"
    case expiresAt = "expires_at"
    case secondsUntilUnlock = "seconds_until_unlock"
    case secondsUntilExpiry = "seconds_until_expiry"
  }

  static func preview(_ preview: WorldCellDeletionPreview) -> WebWorldCellDeleteResponse {
    make(state: "delete_preview", preview: preview, challenge: nil)
  }

  static func awaitingFirst(
    _ challenge: WorldCellDeletionChallenge
  ) -> WebWorldCellDeleteResponse {
    make(state: "awaiting_first_confirmation", preview: challenge.preview, challenge: challenge)
  }

  static func waitingForSecond(
    _ challenge: WorldCellDeletionChallenge
  ) -> WebWorldCellDeleteResponse {
    make(state: "waiting_for_second_confirmation", preview: challenge.preview, challenge: challenge)
  }

  static func completed(_ result: WorldCellDeletionResult) -> WebWorldCellDeleteResponse {
    make(state: "completed", preview: result.preview, challenge: nil)
  }

  static let cancelled = WebWorldCellDeleteResponse(
    state: "cancelled",
    worldID: nil,
    objectID: nil,
    inventorySourceID: nil,
    rootObjectIDs: [],
    affectedObjectIDs: [],
    usingObjectIDs: [],
    listenerObjectIDs: [],
    restockRuleIDs: [],
    notificationIDs: [],
    custodyObjectIDs: [],
    equipmentBindingObjectIDs: [],
    agentBindingIDs: [],
    requiresTwoConfirmations: false,
    affectedObjectCount: 0,
    custodyObjectCount: 0,
    agentBindingCount: 0,
    challengeID: nil,
    token: nil,
    issuedAt: nil,
    unlocksAt: nil,
    expiresAt: nil,
    secondsUntilUnlock: nil,
    secondsUntilExpiry: nil
  )

  private static func make(
    state: String,
    preview: WorldCellDeletionPreview,
    challenge: WorldCellDeletionChallenge?
  ) -> WebWorldCellDeleteResponse {
    let notificationIDs = canonicalIDs(
      preview.restockNotificationIDs + preview.reportIDs
    )
    let now = Date()
    return WebWorldCellDeleteResponse(
      state: state,
      worldID: preview.worldID,
      objectID: preview.objectID,
      inventorySourceID: preview.inventoryObjectID,
      rootObjectIDs: boundedIDs(preview.rootObjectIDs),
      affectedObjectIDs: boundedIDs(preview.affectedObjectIDs),
      usingObjectIDs: boundedIDs(preview.usingObjectIDs),
      listenerObjectIDs: boundedIDs(preview.listenerObjectIDs),
      restockRuleIDs: boundedIDs(preview.restockRuleIDs),
      notificationIDs: boundedIDs(notificationIDs),
      custodyObjectIDs: boundedIDs(preview.custodyObjectIDs),
      equipmentBindingObjectIDs: boundedIDs(preview.equipmentBindingObjectIDs),
      agentBindingIDs: boundedIDs(preview.agentBindingIDs),
      requiresTwoConfirmations: preview.requiresTwoStepConfirmation,
      affectedObjectCount: preview.affectedObjectIDs.count,
      custodyObjectCount: preview.custodyObjectIDs.count,
      agentBindingCount: preview.agentBindingIDs.count,
      challengeID: challenge?.id,
      token: challenge?.token,
      issuedAt: challenge?.issuedAt,
      unlocksAt: challenge?.unlocksAt,
      expiresAt: challenge?.expiresAt,
      secondsUntilUnlock: challenge.map { $0.secondsUntilUnlocked(at: now) },
      secondsUntilExpiry: challenge.map { $0.secondsUntilExpiry(at: now) }
    )
  }

  private static func boundedIDs(_ values: [String]) -> [String] {
    Array(values.prefix(256))
  }

  private static func canonicalIDs(_ values: [String]) -> [String] {
    Array(Set(values)).sorted()
  }
}

private struct WebInventoryScopeMoveErrorResponse: Encodable {
  let error: String
  let message: String
  let secondsRemaining: Int?

  enum CodingKeys: String, CodingKey {
    case error, message
    case secondsRemaining = "seconds_remaining"
  }
}

private struct WebInventoryScopeMoveResponse: Encodable {
  let state: String
  let objectID: String?
  let from: String?
  let to: String?
  let requiresConfirmation: Bool
  let dependentDuplicateCount: Int
  let affectedWorldCount: Int
  let concreteObjectCount: Int
  let affectedWorldIDs: [String]
  let dependentForkIDs: [String]
  let challengeID: String?
  let token: String?
  let issuedAt: Date?
  let unlocksAt: Date?
  let expiresAt: Date?
  let secondsUntilUnlock: Int?
  let secondsUntilExpiry: Int?
  let movedObjectID: String?
  let deletedForkIDs: [String]
  let cleanedWorldIDs: [String]

  enum CodingKeys: String, CodingKey {
    case state
    case objectID = "object_id"
    case from, to
    case requiresConfirmation = "requires_confirmation"
    case dependentDuplicateCount = "dependent_duplicate_count"
    case affectedWorldCount = "affected_world_count"
    case concreteObjectCount = "concrete_object_count"
    case affectedWorldIDs = "affected_world_ids"
    case dependentForkIDs = "dependent_fork_ids"
    case challengeID = "challenge_id"
    case token
    case issuedAt = "issued_at"
    case unlocksAt = "unlocks_at"
    case expiresAt = "expires_at"
    case secondsUntilUnlock = "seconds_until_unlock"
    case secondsUntilExpiry = "seconds_until_expiry"
    case movedObjectID = "moved_object_id"
    case deletedForkIDs = "deleted_fork_ids"
    case cleanedWorldIDs = "cleaned_world_ids"
  }

  static func preview(_ preview: InventoryScopeMovePreview)
    -> WebInventoryScopeMoveResponse
  {
    base(
      state: "preview",
      preview: preview,
      challenge: nil,
      result: nil
    )
  }

  static func awaitingFirst(_ challenge: InventoryScopeMoveChallenge)
    -> WebInventoryScopeMoveResponse
  {
    base(
      state: "awaiting_first_confirmation",
      preview: challenge.preview,
      challenge: challenge,
      result: nil
    )
  }

  static func waitingForSecond(_ challenge: InventoryScopeMoveChallenge)
    -> WebInventoryScopeMoveResponse
  {
    base(
      state: "waiting_for_second_confirmation",
      preview: challenge.preview,
      challenge: challenge,
      result: nil
    )
  }

  static func completed(
    preview: InventoryScopeMovePreview?,
    result: InventoryScopeMoveResult
  ) -> WebInventoryScopeMoveResponse {
    let fallback =
      preview
      ?? InventoryScopeMovePreview(
        plan: InventoryObjectMovePlan(
          objectID: result.movedObject.id,
          from: result.movedObject.scope,
          to: result.movedObject.scope
        )
      )
    return base(
      state: "completed",
      preview: fallback,
      challenge: nil,
      result: result
    )
  }

  static let cancelled = WebInventoryScopeMoveResponse(
    state: "cancelled",
    objectID: nil,
    from: nil,
    to: nil,
    requiresConfirmation: false,
    dependentDuplicateCount: 0,
    affectedWorldCount: 0,
    concreteObjectCount: 0,
    affectedWorldIDs: [],
    dependentForkIDs: [],
    challengeID: nil,
    token: nil,
    issuedAt: nil,
    unlocksAt: nil,
    expiresAt: nil,
    secondsUntilUnlock: nil,
    secondsUntilExpiry: nil,
    movedObjectID: nil,
    deletedForkIDs: [],
    cleanedWorldIDs: []
  )

  private static func base(
    state: String,
    preview: InventoryScopeMovePreview,
    challenge: InventoryScopeMoveChallenge?,
    result: InventoryScopeMoveResult?
  ) -> WebInventoryScopeMoveResponse {
    WebInventoryScopeMoveResponse(
      state: state,
      objectID: preview.plan.objectID,
      from: scopeValue(preview.plan.from),
      to: scopeValue(preview.plan.to),
      requiresConfirmation: preview.requiresConfirmation,
      dependentDuplicateCount: preview.dependentForkIDs.count,
      affectedWorldCount: preview.affectedWorldIDs.count,
      concreteObjectCount: preview.concreteObjectIDs.count,
      affectedWorldIDs: preview.affectedWorldIDs,
      dependentForkIDs: preview.dependentForkIDs,
      challengeID: challenge?.id,
      token: challenge?.token,
      issuedAt: challenge?.issuedAt,
      unlocksAt: challenge?.unlocksAt,
      expiresAt: challenge?.expiresAt,
      secondsUntilUnlock: challenge.map { $0.secondsUntilUnlocked(at: Date()) },
      secondsUntilExpiry: challenge.map { $0.secondsUntilExpiry(at: Date()) },
      movedObjectID: result?.movedObject.id,
      deletedForkIDs: result?.deletedForkIDs ?? [],
      cleanedWorldIDs: result?.cleanedWorldIDs ?? []
    )
  }

  private static func scopeValue(_ scope: InventoryObjectScope) -> String {
    scope.isGeneral ? "general" : (scope.worldID ?? "")
  }
}

private struct StrictWebCompletionBody {
  let operationID: String
  let fieldID: String
  let source: String
  let worldID: String?
  let fields: [String: [String]]
  let objectID: String?
  let actionID: String?
  let enteredValues: [String: JSONValue]

  static func decode(_ data: Data) -> StrictWebCompletionBody? {
    guard let object = StrictJSONDocument.object(data),
      Set(object.keys).isSubset(of: [
        "actionID", "enteredValues", "fieldID", "fields", "objectID", "operationID", "source",
        "worldID",
      ]),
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
    let objectID: String?
    if let raw = object["objectID"] {
      guard let decoded = StrictWebRequestBody.boundedString(raw, maximum: 64) else {
        return nil
      }
      objectID = decoded
    } else {
      objectID = nil
    }
    let actionID: String?
    if let raw = object["actionID"] {
      guard let decoded = StrictWebRequestBody.boundedString(raw, maximum: 128) else {
        return nil
      }
      actionID = decoded
    } else {
      actionID = nil
    }
    let enteredValues: [String: JSONValue]
    if let raw = object["enteredValues"] {
      guard let values = raw as? [String: Any], values.count <= 128,
        let encoded = try? JSONSerialization.data(withJSONObject: values),
        let decoded = try? JSONDecoder().decode([String: JSONValue].self, from: encoded),
        encoded.count <= 16_384
      else { return nil }
      enteredValues = decoded
    } else {
      enteredValues = [:]
    }
    return StrictWebCompletionBody(
      operationID: operationID,
      fieldID: fieldID,
      source: source,
      worldID: worldID,
      fields: fields,
      objectID: objectID,
      actionID: actionID,
      enteredValues: enteredValues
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

private struct StrictWorldCreationBody {
  let name: String
  let selection: WebTemplateSelectionRequest

  static func decode(_ data: Data) -> StrictWorldCreationBody? {
    guard let object = StrictJSONPrimitiveObject.decode(data),
      Set(object.keys).isSubset(of: [
        "name", "templateID", "templateVersion", "templateContentHash",
      ]),
      let value = object["name"], case .string(let name) = value
    else { return nil }
    let templateID: String?
    if let templateValue = object["templateID"] {
      switch templateValue {
      case .string(let value):
        guard !value.isEmpty, value.count <= 256, !value.contains("\0") else { return nil }
        templateID = value
      case .null:
        templateID = nil
      case .integer, .boolean:
        return nil
      }
    } else {
      // Compatibility/noninteractive request with no explicit template stays
      // Empty. The browser always sends its visible selector value.
      templateID = nil
    }

    let version: String?
    if let versionValue = object["templateVersion"] {
      guard case .string(let value) = versionValue,
        isCanonicalSemanticVersion(value)
      else { return nil }
      version = value
    } else {
      version = nil
    }
    let contentHash: String?
    if let hashValue = object["templateContentHash"] {
      guard case .string(let value) = hashValue, isContentHash(value) else { return nil }
      contentHash = value
    } else {
      contentHash = nil
    }

    if templateID == nil {
      guard version == nil, contentHash == nil else { return nil }
    }
    if version == nil {
      guard contentHash == nil else { return nil }
    }
    let selection: WebTemplateSelectionRequest?
    if templateID == "empty" {
      guard version == nil, contentHash == nil else { return nil }
      selection = try? WebTemplateSelectionRequest(templateID: "empty")
    } else if let templateID {
      if let version {
        guard let contentHash else { return nil }
        selection = try? WebTemplateSelectionRequest(
          templateID: templateID,
          version: version,
          contentHash: contentHash
        )
      } else {
        selection = try? WebTemplateSelectionRequest(templateID: templateID)
      }
    } else {
      selection = try? WebTemplateSelectionRequest(templateID: nil)
    }
    guard let selection else { return nil }
    return StrictWorldCreationBody(name: name, selection: selection)
  }

  private static func isCanonicalSemanticVersion(_ value: String) -> Bool {
    let pieces = value.split(separator: ".", omittingEmptySubsequences: false)
    guard pieces.count == 3, pieces.allSatisfy({ !$0.isEmpty }) else {
      return false
    }
    guard
      pieces.allSatisfy({ piece in
        piece.allSatisfy { $0.isNumber }
          && (piece.count == 1 || piece.first != "0")
      })
    else {
      return false
    }
    return pieces.allSatisfy { Int($0) != nil }
  }

  private static func isContentHash(_ value: String) -> Bool {
    value.count == 64
      && value.unicodeScalars.allSatisfy { scalar in
        ("0"..."9").contains(scalar) || ("a"..."f").contains(scalar)
      }
  }
}

private struct StrictUserTemplateBody {
  let worldID: String
  let templateID: String
  let version: String?
  let displayName: String
  let summary: String

  static func decode(_ data: Data) -> StrictUserTemplateBody? {
    guard let object = StrictJSONPrimitiveObject.decode(data),
      Set(object.keys).isSubset(of: [
        "world_id", "template_id", "version", "display_name", "summary",
      ]),
      let worldValue = object["world_id"], case .string(let worldID) = worldValue,
      InventoryIdentity.isValid(worldID), worldID == worldID.lowercased(),
      let templateValue = object["template_id"], case .string(let templateID) = templateValue,
      validIdentifier(templateID),
      let displayValue = object["display_name"], case .string(let displayName) = displayValue,
      validText(displayName, maximum: 128)
    else { return nil }

    let version: String?
    if let versionValue = object["version"] {
      guard case .string(let value) = versionValue,
        isCanonicalSemanticVersion(value)
      else { return nil }
      version = value
    } else {
      version = nil
    }
    let summary: String
    if let summaryValue = object["summary"] {
      guard case .string(let value) = summaryValue,
        value.isEmpty || validText(value, maximum: 512)
      else { return nil }
      summary = value
    } else {
      summary = ""
    }
    return StrictUserTemplateBody(
      worldID: worldID,
      templateID: templateID,
      version: version,
      displayName: displayName,
      summary: summary
    )
  }

  private static func validIdentifier(_ value: String) -> Bool {
    !value.isEmpty && value.count <= 256
      && value.unicodeScalars.allSatisfy {
        !CharacterSet.whitespacesAndNewlines.contains($0) && $0.value != 0
      }
  }

  private static func validText(_ value: String, maximum: Int) -> Bool {
    !value.isEmpty && value.count <= maximum
      && !value.contains("\0")
      && !value.contains(where: { $0.isNewline })
  }

  private static func isCanonicalSemanticVersion(_ value: String) -> Bool {
    let pieces = value.split(separator: ".", omittingEmptySubsequences: false)
    guard pieces.count == 3, pieces.allSatisfy({ !$0.isEmpty }) else {
      return false
    }
    guard
      pieces.allSatisfy({ piece in
        piece.allSatisfy { $0.isNumber }
          && (piece.count == 1 || piece.first != "0")
      })
    else {
      return false
    }
    return pieces.allSatisfy { Int($0) != nil }
  }
}

private struct WebUserTemplateExclusionResponse: Encodable {
  let objectID: String
  let reason: String
  let ancestorObjectID: String?

  enum CodingKeys: String, CodingKey {
    case objectID = "object_id"
    case reason
    case ancestorObjectID = "ancestor_object_id"
  }

  init(_ exclusion: WorldTemplateExclusion) {
    objectID = exclusion.objectID.rawValue
    reason = exclusion.reason.rawValue
    ancestorObjectID = exclusion.ancestorObjectID?.rawValue
  }
}

private struct WebUserTemplateIssueResponse: Encodable {
  let objectID: String?
  let code: String
  let message: String

  enum CodingKeys: String, CodingKey {
    case objectID = "object_id"
    case code, message
  }

  init(_ issue: WorldTemplateCaptureIssue) {
    objectID = issue.objectID?.rawValue
    code = String(issue.code.prefix(128))
    message = String(issue.message.prefix(256))
  }
}

private struct WebUserTemplateCaptureResponse: Encodable {
  let state: String
  let worldID: String
  let worldName: String
  let worldFingerprint: String
  let templateID: String
  let version: String
  let contentHash: String?
  let displayName: String
  let summary: String
  let canCreate: Bool
  let includedObjectCount: Int
  let includedSourceCount: Int
  let excludedObjectCount: Int
  let exclusions: [WebUserTemplateExclusionResponse]
  let issues: [WebUserTemplateIssueResponse]

  enum CodingKeys: String, CodingKey {
    case state
    case worldID = "world_id"
    case worldName = "world_name"
    case worldFingerprint = "world_fingerprint"
    case templateID = "template_id"
    case version
    case contentHash = "content_hash"
    case displayName = "display_name"
    case summary
    case canCreate = "can_create"
    case includedObjectCount = "included_object_count"
    case includedSourceCount = "included_source_count"
    case excludedObjectCount = "excluded_object_count"
    case exclusions, issues
  }

  private init(
    preview: UserWorldTemplateCreationPreview,
    state: String,
    contentHash: String?
  ) {
    self.state = state
    worldID = preview.capture.worldID.rawValue
    worldName = String(preview.capture.worldName.prefix(128))
    worldFingerprint = String(preview.worldFingerprint.prefix(256))
    templateID = preview.request.templateID.rawValue
    version = preview.request.version.description
    self.contentHash = contentHash
    displayName = preview.request.displayName
    summary = preview.request.summary
    canCreate = preview.capture.canCreate
    includedObjectCount = max(0, preview.capture.includedObjectCount)
    includedSourceCount = max(0, preview.capture.includedSourceCount)
    excludedObjectCount = max(0, preview.capture.excludedObjectCount)
    exclusions = Array(preview.capture.exclusions.prefix(256)).map(
      WebUserTemplateExclusionResponse.init
    )
    issues = Array(preview.capture.issues.prefix(64)).map(WebUserTemplateIssueResponse.init)
  }

  init(preview: UserWorldTemplateCreationPreview) {
    self.init(preview: preview, state: "preview", contentHash: nil)
  }

  init(result: UserWorldTemplateCreationResult) {
    self.init(
      preview: result.preview,
      state: "created",
      contentHash: result.record.contentHash.rawValue
    )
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
  case null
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
    if consumeSequence([0x6E, 0x75, 0x6C, 0x6C]) {  // null
      return .null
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
            // The stream lifetime owns the relay and its provider iterator.
            // Join that ownership boundary before queuing the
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
      // Finish the trust-boundary check and give authority-valid callers the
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
  private let assets: WebAssetStore
  private let lock = NSLock()
  private var lifecycle = Lifecycle.idle
  private var channel: Channel?
  private var connections: WebConnectionRegistry?
  private var group: MultiThreadedEventLoopGroup?
  private var threadPool: NIOThreadPool?
  private var shutdownSignal: ShutdownSignal?

  public init(
    commandConsole: (any WorldCommandConsoleServing)? = nil,
    webCapabilities: (any WebCapabilityServing)? = nil,
    assets: WebAssetStore = WebAssetStore()
  ) {
    self.commandConsole = commandConsole
    self.webCapabilities = webCapabilities
    testLifecycleEvent = nil
    self.assets = assets
  }

  init(
    testLifecycleEvent: @escaping @Sendable (KhorosWebServerLifecycleTestEvent) async -> Void
  ) {
    commandConsole = nil
    webCapabilities = nil
    self.testLifecycleEvent = testLifecycleEvent
    assets = WebAssetStore()
  }

  public func webResourceDiagnostic() -> WebResourceDiagnostic {
    WebResourceDiagnostic(
      availability: assets.isAvailable ? .available : .unavailable
    )
  }

  public func serve(
    _ request: WebLaunchRequest,
    onLaunch: @escaping @Sendable (URL) -> Void
  ) async throws {
    guard webResourceDiagnostic().availability == .available else {
      throw WebServingError.missingWebResources
    }
    try Task.checkCancellation()
    let startToken = try reserveStart()

    let layout = ProductLayout(
      canonicalRoot: request.canonicalRoot,
      configurationURL: request.configurationURL
    )
    // A fresh/reset product enters Web with the complete canonical General
    // catalog. Bootstrap is an explicit application mutation; projections
    // remain read-only and never seed Inventory as a side effect.
    try PersistentProductBootstrapService(layout: layout).bootstrap()
    let projection = WorldProjectionService(
      layout: layout,
      defaultWorldSelector: request.worldSelector,
      readLockTimeout: 2,
      propagateOperationalFailures: true
    )
    let router = KhorosWebRouter(
      projection: projection,
      commandConsole: commandConsole,
      webCapabilities: webCapabilities,
      assets: assets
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
      func makeBootstrap(retryingReleasedAddress: Bool) -> ServerBootstrap {
        let listener = ServerBootstrap(group: eventGroup).serverChannelOption(.backlog, value: 128)
        // Linux needs address reuse on both generations. On macOS keep the
        // first bind exclusive and opt in only after the bounded probe found
        // no listener. Windows has different semantics and stays exclusive.
        // Never enable SO_REUSEPORT or fall back to a different fixed port.
        #if os(Linux)
          _ = listener.serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
        #elseif !os(Windows)
          if retryingReleasedAddress {
            _ = listener.serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
          }
        #endif
        return
          listener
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
      guard installChannel(serverChannel, for: startToken) else {
        try? await serverChannel.close()
        throw CancellationError()
      }
      guard let launchURL = URL(string: "http://127.0.0.1:\(port)/") else {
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
    bootstrap: (Bool) -> ServerBootstrap,
    host: String,
    port: Int,
    group: EventLoopGroup
  ) async throws -> Channel {
    do {
      return try await bootstrap(false).bind(host: host, port: port).get()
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
          return try await bootstrap(true).bind(host: host, port: port).get()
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
