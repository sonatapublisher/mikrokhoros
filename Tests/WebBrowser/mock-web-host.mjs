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

import { createServer } from "node:http";
import { createHash } from "node:crypto";
import { readFile } from "node:fs/promises";
import { extname, relative, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const HERE = resolve(fileURLToPath(new URL(".", import.meta.url)));
const REPOSITORY_ROOT = resolve(HERE, "../..");
const RESOURCE_ROOT = resolve(REPOSITORY_ROOT, "Sources/MikroKhorosWeb/Resources");

export const WORLD_ID = "0123456789abcdef0123456789abcdef";
export const AGENT_ID = "fedcba9876543210fedcba9876543210";
// Stable, protocol-shaped identifiers used by the focused browser fixtures.
// Keeping these values deterministic makes request assertions and route
// deep-links reproducible while still exercising the same exact-ID contract as
// a real local host.
export const CONTAINER_ID = "11111111111111111111111111111111";
export const AGENT_ALPHA_ID = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
export const AGENT_BUILDER_ID = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
export const AGENT_ARCHIVIST_ID = "cccccccccccccccccccccccccccccccc";
export const AGENT_EXTRA_ID = "dddddddddddddddddddddddddddddddd";
export const OBJECT_ID = "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee";
export const SECOND_OBJECT_ID = "ffffffffffffffffffffffffffffffff";
export const SOURCE_ID = "1234567890abcdef1234567890abcdef";

const MIME_TYPES = Object.freeze({
  ".css": "text/css; charset=utf-8",
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".json": "application/json; charset=utf-8",
  ".svg": "image/svg+xml",
  ".txt": "text/plain; charset=utf-8",
  ".woff2": "font/woff2",
});

const ROUTES = Object.freeze([
  "world",
  "capabilities",
  "agents",
  "inventory",
  "templates",
  "settings",
  "object",
  "worldObjects",
  "worldAgents",
  "worldAgentAddition",
  "worldCreation",
  "worldCommandCompletions",
  "worldCommandExecute",
]);

const VALID_VIEW_NAMES = new Set(["agentManager", "inventory", "templates", "settings"]);

function copy(value) {
  if (value === undefined) return undefined;
  return structuredClone(value);
}

function delay(milliseconds) {
  if (!milliseconds) return Promise.resolve();
  return new Promise((resolvePromise) => setTimeout(resolvePromise, milliseconds));
}

function requestID(prefix, sequence) {
  return `${prefix}-${sequence}`;
}

function json(value) {
  return JSON.stringify(value);
}

function responseHeaders(plan, requestIDValue) {
  return {
    "cache-control": "no-store",
    "content-type": plan.contentType || "application/json; charset=utf-8",
    ...(requestIDValue ? { "x-mikrokhoros-request-id": requestIDValue } : {}),
    ...(plan.headers || {}),
  };
}

function makeRoute(defaultBody) {
  return {
    failures: 0,
    failureStatus: 503,
    failureBody: { error: "projection_unavailable" },
    failureRequestID: null,
    failureDelay: 0,
    failureClose: false,
    status: 200,
    body: defaultBody,
    requestIDPrefix: "mock",
    delay: 0,
    close: false,
    headers: {},
    contentType: "application/json; charset=utf-8",
  };
}

function defaultWorld() {
  return {
    state: "available",
    worlds: [{ id: WORLD_ID, name: "Browser Test World", isCurrent: true }],
    primaryAgents: [],
    otherAgents: [],
    objects: [],
    notifications: [],
    currentWorldID: WORLD_ID,
    selectedWorldID: WORLD_ID,
    focusedAgentID: null,
    message: null,
    worldName: "Browser Test World",
    inventoryObjectCount: 0,
    availability: { state: "ready", issues: [] },
    container: {
      id: WORLD_ID,
      name: "Browser Test World",
      path: "world",
      parentContainerID: null,
    },
  };
}

/**
 * A small valid visual identity shared by fixture builders. The browser
 * validates shape/color indexes rather than interpreting their semantic names,
 * so fixtures intentionally use numeric protocol values.
 */
export function fixtureVisual(shapeIndex = 0, colorIndex = 0) {
  return { shapeIndex, colorIndex };
}

/**
 * Build an exact World agent projection. Callers can override any field to
 * model focus, ordering, held objects, long labels, and keyboard targets.
 */
export function fixtureAgent(overrides = {}) {
  const {
    id = AGENT_ALPHA_ID,
    name = "Atlas",
    coordinate = { x: 1, y: 0 },
    path = "world/agents/atlas",
    visual = fixtureVisual(1, 2),
    isFocused = false,
    primaryHeldObject = null,
    ...rest
  } = overrides;
  return {
    id,
    name,
    containerID: WORLD_ID,
    coordinate: { ...coordinate },
    path,
    visual: { ...visual },
    isFocused,
    primaryHeldObject: primaryHeldObject === null ? null : { ...primaryHeldObject },
    ...rest,
  };
}

/**
 * Build an exact World object projection. No object-name-specific behavior is
 * encoded here; tests use the returned identity through the generic object
 * interface endpoint.
 */
export function fixtureObject(overrides = {}) {
  const {
    id = OBJECT_ID,
    name = "Protocol Surface",
    type = "fixture.object",
    summary = "A protocol-shaped object fixture.",
    coordinate = { x: 1, y: 0 },
    hasContainer = false,
    canMove = true,
    path = "world/objects/protocol-surface",
    visual = fixtureVisual(6, 4),
    ...rest
  } = overrides;
  return {
    id,
    name,
    type,
    summary,
    coordinate: coordinate === null ? null : { ...coordinate },
    hasContainer,
    canMove,
    path,
    visual: { ...visual },
    ...rest,
  };
}

/**
 * Build a valid World snapshot with optional populated agents/objects. The
 * merge is intentionally shallow at the top level so each test states its
 * exact projection instead of inheriting hidden fixture state.
 */
export function fixtureWorld(overrides = {}) {
  const value = copy(defaultWorld());
  Object.assign(value, copy(overrides));
  if (!Object.prototype.hasOwnProperty.call(value, "concreteObjectCount")) {
    value.concreteObjectCount = Array.isArray(value.objects) ? value.objects.length : 0;
  }
  return value;
}

export function fixtureWorldObjectIndexPage({ worldID = WORLD_ID, objects = [] } = {}) {
  return {
    state: "available",
    worldID,
    objects: objects.map((object) => ({
      id: object.id,
      sourceID: SOURCE_ID,
      sourceRevision: 1,
      name: object.name,
      type: object.type,
      summary: object.summary,
      coordinate: object.coordinate,
      hasContainer: Boolean(object.hasContainer),
      canMove: Boolean(object.canMove),
      fixedAttachment: Boolean(object.fixedAttachment),
      attachmentRole: object.attachmentRole || "placed",
      canDrop: object.canDrop === undefined ? true : Boolean(object.canDrop),
      canDelete: object.canDelete === undefined ? false : Boolean(object.canDelete),
      pinEligible: object.pinEligible === undefined ? true : Boolean(object.pinEligible),
      locationKind: object.locationKind || "world",
      path: object.path,
      visual: { ...object.visual },
    })),
    concreteObjectCount: objects.length,
    availability: { state: "ready", issues: [] },
  };
}

export function fixtureObjectSnapshot({ worldID = WORLD_ID, object = fixtureObject(), workspace = null } = {}) {
  return {
    state: "available",
    worldID,
    object: { ...object, coordinate: object.coordinate === null ? null : { ...object.coordinate }, visual: { ...object.visual } },
    interface: {
      base: {
        summary: "Declared by the object interface.",
        protocol: "object-interface",
      },
      object: {
        actions: [],
        views: [],
        notifications: [],
      },
      ...(workspace ? { workspace } : {}),
    },
    availability: { state: "ready", issues: [] },
  };
}

export function fixtureObjectWorkspace() {
  return {
    title: "Object surface",
    summary: "A generic schema-rendered object interface.",
    selectedRegionID: "status",
    regions: [{
      id: "status",
      label: "Status",
      kind: "detail",
      summary: "Current object state.",
      items: [{ id: "status-ready", label: "Ready", summary: "The object is available in this World." }],
      selectedItemID: "status-ready",
    }],
  };
}

function fixtureManagementContract() {
  return { fields: [], actions: [], views: [], notifications: [] };
}

export function fixtureAgentManagerSnapshot({ agents = [], count = agents.length } = {}) {
  return {
    agents: agents.map((agent) => ({
      id: agent.id,
      name: agent.name,
      maximumActionsPerResponse: 8,
      hasProfile: false,
      visual: { ...agent.visual },
      notifications: { unreadCount: 0, canRetry: false },
      createdAt: "2026-08-29T00:00:00.000Z",
      updatedAt: "2026-08-29T00:00:00.000Z",
    })),
    count,
    availability: { state: "ready", issues: [] },
  };
}

export function fixtureInventorySnapshot({ sources = [], worlds = [], counts = null } = {}) {
  const sourceValues = sources.map((source) => ({
    id: source.id || SOURCE_ID,
    name: source.name || "Fixture source",
    revision: source.revision === undefined ? 1 : source.revision,
    configurationFieldIDs: [],
    credentialFieldIDs: [],
    requestedCapabilityIDs: [],
    grantedCapabilityIDs: [],
    readiness: {
      isReady: true,
      missingConfigurationFieldIDs: [],
      missingCredentialFieldIDs: [],
      missingCapabilityIDs: [],
    },
    management: fixtureManagementContract(),
    scope: source.scope || "general",
    origin: source.origin || "general",
    visual: { ...(source.visual || fixtureVisual(0, 3)) },
    updatedAt: source.updatedAt || "2026-08-29T00:00:00.000Z",
  }));
  return {
    sources: sourceValues,
    worlds: worlds.map((world) => ({
      id: world.id || WORLD_ID,
      name: world.name || "Fixture World",
      sourceCount: world.sourceCount === undefined ? 0 : world.sourceCount,
    })),
    counts: counts || {
      sources: sourceValues.length,
      readySources: sourceValues.filter((source) => source.readiness.isReady).length,
    },
    availability: { state: "ready", issues: [] },
  };
}

export function fixtureTemplatesSnapshot({ templates = [] } = {}) {
  return {
    templates: templates.map((template) => ({
      id: template.id || "fixture-template",
      version: template.version || "1.0.0",
      displayName: template.displayName || "Fixture template",
      summary: template.summary || "A protocol-shaped template fixture.",
      contentHash: template.contentHash || "fixture-content-hash",
      trusted: Boolean(template.trusted),
      components: Array.isArray(template.components) ? template.components : [],
      placements: Array.isArray(template.placements) ? template.placements : [],
    })),
    count: templates.length,
    availability: { state: "ready", issues: [] },
  };
}

function defaultCapabilities() {
  return { capabilities: [] };
}

function defaultAgents() {
  return {
    agents: [],
    count: 0,
    availability: { state: "ready", issues: [] },
  };
}

function defaultInventory() {
  return {
    folders: [],
    sources: [],
    counts: { folders: 0, sources: 0, readySources: 0 },
    availability: { state: "ready", issues: [] },
  };
}

function defaultTemplates() {
  return {
    templates: [],
    count: 0,
    availability: { state: "ready", issues: [] },
  };
}

function defaultSettings() {
  return {
    groups: [],
    adapters: [],
    status: { state: "ready", hasCurrentWorld: true },
    counts: { worlds: 1, agents: 0, inventorySources: 0, templates: 0 },
    currentWorld: { id: WORLD_ID, name: "Browser Test World" },
    availability: { state: "ready", issues: [] },
  };
}

function defaultCommandResult(source = "world show") {
  return {
    accepted: true,
    displayCommand: source,
    exitStatus: 0,
    outputTruncated: false,
    refreshWorld: false,
    standardError: "",
    standardOutput: "Browser harness command output.",
  };
}

function defaultObject() {
  return fixtureObject();
}

function defaultObjectSnapshot() {
  return fixtureObjectSnapshot({ object: defaultObject() });
}

function defaultWorldObjects() {
  return fixtureWorldObjectIndexPage({ objects: [] });
}

function defaultWorldAgents() {
  return { worldID: WORLD_ID, agents: [] };
}

function defaultWorldAgentAddition() {
  return {
    worldID: WORLD_ID,
    agentID: AGENT_ID,
    name: "Browser Test Agent",
    requested: { x: 0, y: 0 },
    actual: { x: 0, y: 0 },
    adapted: false,
  };
}

function defaultWorldCreation() {
  return { id: "22222222222222222222222222222222", name: "Created World" };
}

function defaultCompletions() {
  return {
    suggestions: [{ value: "world show", summary: "Show the selected World." }],
  };
}

function createRoutes() {
  return {
    world: makeRoute(defaultWorld()),
    capabilities: makeRoute(defaultCapabilities()),
    agents: makeRoute(defaultAgents()),
    inventory: makeRoute(defaultInventory()),
    templates: makeRoute(defaultTemplates()),
    settings: makeRoute(defaultSettings()),
    object: makeRoute(defaultObjectSnapshot()),
    worldObjects: makeRoute(defaultWorldObjects()),
    worldAgents: makeRoute(defaultWorldAgents()),
    worldAgentAddition: makeRoute(defaultWorldAgentAddition()),
    worldCreation: makeRoute(defaultWorldCreation()),
    worldCommandCompletions: makeRoute(defaultCompletions()),
    worldCommandExecute: makeRoute(defaultCommandResult()),
  };
}

function routeForPath(pathname, method) {
  if (method === "GET" && pathname === "/api/v1/world") return "world";
  if (method === "GET" && pathname === "/api/v1/web/capabilities") return "capabilities";
  if (method === "GET" && pathname === "/api/v1/agents") return "agents";
  if (method === "GET" && pathname === "/api/v1/inventory") return "inventory";
  if (method === "GET" && pathname === "/api/v1/templates") return "templates";
  if (method === "GET" && pathname === "/api/v1/settings") return "settings";
  if (method === "GET" && pathname === "/api/v1/object") return "object";
  if (method === "GET" && pathname === "/api/v1/world-objects") return "worldObjects";
  if (method === "GET" && pathname === "/api/v1/world-agents") return "worldAgents";
  if (method === "POST" && pathname === "/api/v1/world-agents") return "worldAgentAddition";
  if (method === "POST" && pathname === "/api/v1/worlds") return "worldCreation";
  if (method === "POST" && pathname === "/api/v1/world-command/completions") return "worldCommandCompletions";
  if (method === "POST" && pathname === "/api/v1/world-command/execute") return "worldCommandExecute";
  return null;
}

function planForRoute(route, sequence) {
  const failed = route.failures > 0;
  if (failed) route.failures -= 1;
  const status = failed ? route.failureStatus : route.status;
  const body = failed ? copy(route.failureBody) : copy(route.body);
  const responseID = failed
    ? route.failureRequestID || requestID(route.requestIDPrefix, sequence)
    : route.successRequestID || null;
  return {
    status,
    body,
    requestID: responseID,
    delay: failed ? route.failureDelay : route.delay,
    close: failed ? route.failureClose : route.close,
    headers: route.headers,
    contentType: route.contentType,
  };
}

async function requestBody(request) {
  const chunks = [];
  for await (const chunk of request) chunks.push(Buffer.from(chunk));
  return Buffer.concat(chunks);
}

async function serveStatic(pathname, response) {
  let assetName = pathname === "/" ? "index.html" : pathname.slice(1);
  if (!assetName || assetName.includes("\\") || assetName.includes("\0")) {
    response.writeHead(404, { "content-type": "text/plain; charset=utf-8" });
    response.end("Not found");
    return;
  }
  if (assetName.startsWith("icons/phosphor/") && assetName.endsWith(".svg")) {
    const iconName = assetName.slice("icons/phosphor/".length);
    assetName = `icons/phosphor/${iconName.startsWith("ph-") ? iconName : `ph-${iconName}`}`;
  } else if (assetName.startsWith("identity-shapes/") && assetName.endsWith(".svg")) {
    const shapeName = assetName.slice("identity-shapes/".length);
    const canonicalName = shapeName.startsWith("identity-")
      ? shapeName
      : `identity-${shapeName.replace(/\.svg$/, "-fill.svg")}`;
    assetName = `identity-shapes/${canonicalName}`;
  }
  const assetPath = resolve(RESOURCE_ROOT, assetName);
  const relativePath = relative(RESOURCE_ROOT, assetPath);
  if (relativePath.startsWith("..") || relativePath.includes("\0")) {
    response.writeHead(404, { "content-type": "text/plain; charset=utf-8" });
    response.end("Not found");
    return;
  }
  try {
    const data = await readFile(assetPath);
    response.writeHead(200, {
      "cache-control": "no-store",
      "content-type": MIME_TYPES[extname(assetPath).toLowerCase()] || "application/octet-stream",
      "x-mikrokhoros-browser-harness": "live-resources",
    });
    response.end(data);
  } catch {
    response.writeHead(404, { "content-type": "text/plain; charset=utf-8" });
    response.end("Not found");
  }
}

function responseBody(body) {
  if (body === undefined || body === null) return Buffer.alloc(0);
  if (Buffer.isBuffer(body)) return body;
  if (typeof body === "string") return Buffer.from(body, "utf8");
  return Buffer.from(json(body), "utf8");
}

/**
 * Starts a bounded loopback host for browser tests.
 *
 * The host intentionally has no dependency on the Swift executable. It is a
 * transport-level test double that serves the real checked-in Web resources
 * and lets tests vary response timing/status without copying production code.
 */
export async function createMockWebHost({ host: listenHost = "127.0.0.1" } = {}) {
  const routes = createRoutes();
  const requests = [];
  const transportViolations = [];
  let requestSequence = 0;
  let closed = false;
  let server;

  function routeConfig(name) {
    if (!ROUTES.includes(name)) throw new Error(`Unknown mock route: ${name}`);
    return routes[name];
  }

  function setRoute(name, changes = {}) {
    const route = routeConfig(name);
    for (const [key, value] of Object.entries(changes)) {
      if (!(key in route)) throw new Error(`Unknown ${name} route option: ${key}`);
      route[key] = copy(value);
    }
    return route;
  }

  function url(query = "") {
    const suffix = typeof query === "string"
      ? query.replace(/^\?/, "")
      : new URLSearchParams(query).toString();
    return `${baseURL}/${suffix ? `?${suffix}` : ""}`;
  }

  function recordRequest(request, body, routeName) {
    const requestIDValue = requestID("request", requestSequence);
    const entry = {
      id: requestIDValue,
      sequence: requestSequence,
      method: request.method,
      path: new URL(request.url, baseURL).pathname,
      url: request.url,
      route: routeName,
      headers: Object.fromEntries(
        Object.entries(request.headers).map(([key, value]) => [key.toLowerCase(), Array.isArray(value) ? value.join(", ") : value || ""]),
      ),
      body: body.length ? body.toString("utf8") : "",
      response: null,
      startedAt: Date.now(),
      endedAt: null,
    };
    requests.push(entry);
    return entry;
  }

  function finishRequest(entry, plan) {
    entry.response = {
      status: plan.status,
      requestID: plan.requestID || null,
    };
    entry.endedAt = Date.now();
  }

  function apiResponse(response, plan, entry, extraHeaders = {}) {
    if (plan.close) {
      finishRequest(entry, plan);
      response.destroy();
      return;
    }
    const body = responseBody(plan.body);
    const headers = {
      ...responseHeaders(plan, plan.requestID),
      ...extraHeaders,
      "content-length": body.byteLength,
    };
    finishRequest(entry, plan);
    response.writeHead(plan.status, headers);
    response.end(body);
  }

  async function routeAPI(request, response, entry, routeName, body) {
    const route = routeConfig(routeName);
    const plan = planForRoute(route, entry.sequence);
    if (routeName === "worldCommandCompletions" && body.length) {
      try {
        const source = JSON.parse(body.toString("utf8"))?.source;
        if (typeof source === "string" && route.status === 200 && route.body === undefined) plan.body = defaultCompletions();
      } catch {
        // The production client owns request validation; the mock only needs
        // to return the configured transport response.
      }
    }
    await delay(plan.delay);
    apiResponse(response, plan, entry);
  }

  server = createServer(async (request, response) => {
    const parsed = new URL(request.url || "/", baseURL);
    const method = (request.method || "GET").toUpperCase();
    const body = await requestBody(request);
    requestSequence += 1;
    const routeName = routeForPath(parsed.pathname, method);
    const entry = recordRequest(request, body, routeName);
    if (request.headers.cookie && parsed.pathname.startsWith("/api/")) {
      transportViolations.push({ type: "cookie", request: entry });
    }
    if (routeName) {
      await routeAPI(request, response, entry, routeName, body);
      return;
    }
    if (method !== "GET" && method !== "HEAD") {
      const plan = { status: 405, body: "Method not allowed", contentType: "text/plain; charset=utf-8" };
      apiResponse(response, plan, entry);
      return;
    }
    await serveStatic(parsed.pathname, response);
    entry.response = { status: response.statusCode || 200, requestID: null };
    entry.endedAt = Date.now();
  });

  await new Promise((resolvePromise, reject) => {
    server.once("error", reject);
    server.listen(0, listenHost, resolvePromise);
  });
  const address = server.address();
  const port = typeof address === "object" && address ? address.port : null;
  if (!port) throw new Error("mock Web host did not receive a loopback port");
  const baseURL = `http://${listenHost}:${port}`;

  return {
    baseURL,
    port,
    repositoryRoot: REPOSITORY_ROOT,
    resourceRoot: RESOURCE_ROOT,
    url,
    setRoute,
    transportViolations() {
      return transportViolations.map((violation) => ({ ...violation, request: { ...violation.request } }));
    },
    requestCount(pathname, method = "GET") {
      return requests.filter((entry) => entry.path === pathname && entry.method === method).length;
    },
    requests({ pathname = null, path = pathname, method = null, route = null } = {}) {
      return requests.filter((entry) => (
        (path === null || entry.path === path)
        && (method === null || entry.method === method)
        && (route === null || entry.route === route)
      )).map((entry) => ({ ...entry, headers: { ...entry.headers }, response: entry.response && { ...entry.response } }));
    },
    async waitForRequest({ path: pathname, method = null, count = 1, timeout = 5_000 } = {}) {
      const deadline = Date.now() + timeout;
      while (Date.now() < deadline) {
        const found = requests.filter((entry) => (
          (pathname === undefined || entry.path === pathname)
          && (method === null || method === undefined || entry.method === method)
        ));
        if (found.length >= count) return found[found.length - 1];
        await delay(20);
      }
      throw new Error(`Timed out waiting for ${method || "any"} ${pathname || "any path"} request #${count}`);
    },
    async close() {
      if (closed) return;
      closed = true;
      await new Promise((resolvePromise) => server.close(() => resolvePromise()));
    },
  };
}

export function sha256(data) {
  return createHash("sha256").update(data).digest("hex");
}

export function liveResourcePath(name) {
  return resolve(RESOURCE_ROOT, name);
}

export function validViewName(value) {
  return VALID_VIEW_NAMES.has(value);
}
