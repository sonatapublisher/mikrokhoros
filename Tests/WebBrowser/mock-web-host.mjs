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
import { createHash, randomBytes } from "node:crypto";
import { readFile } from "node:fs/promises";
import { extname, relative, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const HERE = resolve(fileURLToPath(new URL(".", import.meta.url)));
const REPOSITORY_ROOT = resolve(HERE, "../..");
const RESOURCE_ROOT = resolve(REPOSITORY_ROOT, "Sources/MikroKhorosWeb/Resources");

export const BROWSER_SESSION_COOKIE = "khoros_session_browser_test";
export const WORLD_ID = "0123456789abcdef0123456789abcdef";
export const AGENT_ID = "fedcba9876543210fedcba9876543210";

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
  "packages",
  "templates",
  "settings",
  "worldCommandCompletions",
  "worldCommandExecute",
]);

const VALID_VIEW_NAMES = new Set(["agentManager", "inventory", "packages", "templates", "settings"]);

function copy(value) {
  if (value === undefined) return undefined;
  return structuredClone(value);
}

function delay(milliseconds) {
  if (!milliseconds) return Promise.resolve();
  return new Promise((resolvePromise) => setTimeout(resolvePromise, milliseconds));
}

function randomToken() {
  return randomBytes(32).toString("hex");
}

function requestID(prefix, sequence) {
  return `${prefix}-${sequence}`;
}

function json(value) {
  return JSON.stringify(value);
}

function parseCookies(header) {
  const cookies = new Map();
  if (typeof header !== "string") return cookies;
  for (const part of header.split(";")) {
    const separator = part.indexOf("=");
    if (separator < 1) continue;
    const name = part.slice(0, separator).trim();
    const value = part.slice(separator + 1).trim();
    if (name && !cookies.has(name)) cookies.set(name, value);
  }
  return cookies;
}

function validToken(value) {
  return typeof value === "string" && /^[0-9a-f]{64}$/.test(value);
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
    reports: [],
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

function defaultPackages() {
  return {
    packages: [],
    retainedPackages: [],
    counts: { available: 0, retained: 0 },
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
    counts: { worlds: 1, agents: 0, inventorySources: 0, packages: 0, templates: 0 },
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
    packages: makeRoute(defaultPackages()),
    templates: makeRoute(defaultTemplates()),
    settings: makeRoute(defaultSettings()),
    worldCommandCompletions: makeRoute(defaultCompletions()),
    worldCommandExecute: makeRoute(defaultCommandResult()),
  };
}

function routeForPath(pathname, method) {
  if (method === "GET" && pathname === "/api/v1/world") return "world";
  if (method === "GET" && pathname === "/api/v1/web/capabilities") return "capabilities";
  if (method === "GET" && pathname === "/api/v1/agents") return "agents";
  if (method === "GET" && pathname === "/api/v1/inventory") return "inventory";
  if (method === "GET" && pathname === "/api/v1/packages") return "packages";
  if (method === "GET" && pathname === "/api/v1/templates") return "templates";
  if (method === "GET" && pathname === "/api/v1/settings") return "settings";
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
  const assetName = pathname === "/" ? "index.html" : pathname.slice(1);
  if (!assetName || assetName.includes("\\") || assetName.includes("\0")) {
    response.writeHead(404, { "content-type": "text/plain; charset=utf-8" });
    response.end("Not found");
    return;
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
  const sessions = new Set();
  const bootstrapTokens = new Set();
  const routes = createRoutes();
  const requests = [];
  let requestSequence = 0;
  let sessionSequence = 0;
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

  function installBootstrapToken() {
    const token = randomToken();
    bootstrapTokens.add(token);
    return token;
  }

  function launchURL(token, query = "") {
    if (!validToken(token)) throw new Error("launch URL requires a 64-character hexadecimal token");
    const suffix = typeof query === "string"
      ? query.replace(/^\?/, "")
      : new URLSearchParams(query).toString();
    return `${baseURL}/${suffix ? `?${suffix}` : ""}#token=${token}`;
  }

  function sessionCookie(request) {
    return parseCookies(request.headers.cookie).get(BROWSER_SESSION_COOKIE) || null;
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

  async function routeSession(request, response, entry, body) {
    let payload;
    try {
      payload = JSON.parse(body.toString("utf8"));
    } catch {
      payload = null;
    }
    const token = payload?.token;
    const cookie = sessionCookie(request);
    const existingSession = cookie && sessions.has(cookie) ? cookie : null;
    const session = existingSession || (validToken(token) && bootstrapTokens.has(token) ? randomToken() : null);
    const sequence = ++sessionSequence;
    if (!session) {
      const plan = {
        status: 401,
        body: { error: "request_rejected" },
        requestID: `launch-${sequence}`,
        contentType: "application/json; charset=utf-8",
      };
      apiResponse(response, plan, entry);
      return;
    }
    if (!existingSession) {
      bootstrapTokens.delete(token);
      sessions.add(session);
    }
    const plan = {
      status: 200,
      body: { ok: true },
      requestID: null,
      contentType: "application/json; charset=utf-8",
    };
    apiResponse(response, plan, entry, {
      "set-cookie": `${BROWSER_SESSION_COOKIE}=${session}; Path=/; HttpOnly; SameSite=Strict`,
    });
  }

  async function routeAPI(request, response, entry, routeName, body) {
    const cookie = sessionCookie(request);
    if (!cookie || !sessions.has(cookie)) {
      const plan = {
        status: 401,
        body: { error: "request_rejected" },
        requestID: `session-${entry.sequence}`,
      };
      apiResponse(response, plan, entry);
      return;
    }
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
    const routeName = method === "POST" && parsed.pathname === "/api/v1/session"
      ? "session"
      : routeForPath(parsed.pathname, method);
    const entry = recordRequest(request, body, routeName);

    if (routeName === "session") {
      await routeSession(request, response, entry, body);
      return;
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
    installBootstrapToken,
    launchURL,
    setRoute,
    expireSessions() {
      sessions.clear();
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
