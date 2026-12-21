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

import { test, expect, openFresh, selectWebView, waitForRequestCount } from "./fixtures.mjs";

test.describe("local Web reliability contract", () => {
  test("opens the direct loopback URL without a bootstrap exchange, cookie, or fragment", async ({ page, host }) => {
    await openFresh(page, host);

    expect(new URL(page.url()).hash).toBe("");
    expect(await page.evaluate(() => window.location.hash)).toBe("");
    expect(await page.context().cookies(host.baseURL)).toEqual([]);
    expect(host.requestCount("/api/v1/session", "POST")).toBe(0);
    expect(host.transportViolations()).toEqual([]);
    expect(host.requestCount("/api/v1/world", "GET")).toBeGreaterThan(0);
    expect(host.requestCount("/api/v1/web/capabilities", "GET")).toBeGreaterThan(0);
  });

  test("normalizes an obsolete fragment without treating its value as authentication", async ({ page, host }) => {
    await page.goto(`${host.url()}#obsolete-fragment-value`);
    await expect(page.locator("#globalWebState")).toBeHidden();
    await expect(page.locator("#worldStatus")).toBeHidden();
    expect(new URL(page.url()).hash).toBe("");
    expect(host.requestCount("/api/v1/session", "POST")).toBe(0);
    expect(host.transportViolations()).toEqual([]);
  });

  test("does not send legacy loopback cookies to direct API requests", async ({ page, host }) => {
    const parsed = new URL(host.baseURL);
    await page.context().addCookies([{
      name: "legacy_khoros_session",
      value: "stale",
      domain: parsed.hostname,
      path: "/",
    }]);
    await openFresh(page, host);
    expect(await page.context().cookies(host.baseURL)).toHaveLength(1);
    expect(host.transportViolations()).toEqual([]);
    expect(host.requests().filter((request) => request.path.startsWith("/api/")).every((request) => !request.headers.cookie)).toBe(true);
  });

  test("reloads and opens a deep link in new tabs and browser profiles", async ({ page, browser, host }) => {
    await openFresh(page, host);
    await page.reload();
    await expect(page.locator("#globalWebState")).toBeHidden();
    await expect(page.locator("#worldStatus")).toBeHidden();

    const deepLink = host.url("view=inventory");
    await page.goto(deepLink);
    await expect(page.locator("#workspaceTitle")).toHaveText("Inventory");
    await expect(page.locator("#globalWebState")).toBeHidden();
    expect(new URL(page.url()).hash).toBe("");

    const secondPage = await page.context().newPage();
    await secondPage.goto(deepLink);
    await expect(secondPage.locator("#workspaceTitle")).toHaveText("Inventory");
    await expect(secondPage.locator("#globalWebState")).toBeHidden();
    await secondPage.close();

    const secondContext = await browser.newContext();
    const profilePage = await secondContext.newPage();
    try {
      await profilePage.goto(host.url("view=packages"));
      await expect(profilePage.locator("#workspaceTitle")).toHaveText("Inventory");
      await expect(profilePage.locator("#globalWebState")).toBeHidden();
      expect(await secondContext.cookies(host.baseURL)).toEqual([]);
    } finally {
      await secondContext.close();
    }
    expect(host.requestCount("/api/v1/session", "POST")).toBe(0);
    expect(host.transportViolations()).toEqual([]);
  });

  test("keeps stale view data and exposes a request ID after a bounded 503 refresh", async ({ page, host }) => {
    await openFresh(page, host);
    await selectWebView(page, "agentManager");
    await expect(page.locator("#workspaceContent .native-empty-state h2")).toHaveText("No agents");

    host.setRoute("agents", {
      failures: 4,
      failureStatus: 503,
      failureBody: { error: "projection_unavailable", request_id: "agents-stale-42" },
      failureRequestID: "agents-stale-42",
    });
    await page.locator("#workspaceRefresh").click();

    const state = page.locator("#workspaceState");
    await expect(state).toBeVisible();
    await expect(state).toContainText("Showing the last successful Agent Manager data");
    await expect(state).toContainText("Request agents-stale-42");
    await expect(page.locator("#workspaceContent .native-empty-state h2")).toHaveText("No agents");
    await waitForRequestCount(host, "/api/v1/agents", 5);
  });

  test("stops after the client retry budget when the World projection remains unavailable", async ({ page, host }) => {
    host.setRoute("world", {
      failures: 100,
      failureStatus: 503,
      failureBody: { error: "projection_unavailable" },
      failureRequestID: "world-retry-budget",
    });
    await page.goto(host.url());

    await expect(page.locator("#worldStatus h1")).toHaveText("This world could not be opened");
    await expect(page.locator("#worldStatus")).toContainText("Retry");
    await expect(page.locator("#worldStatus")).toContainText("Request world-retry-budget");
    await waitForRequestCount(host, "/api/v1/world", 4);
    await page.waitForTimeout(200);
    expect(host.requestCount("/api/v1/world", "GET")).toBe(4);
  });

  test("enters global host-offline state after repeated connection refusal and stops at the retry budget", async ({ page, host }) => {
    host.setRoute("world", {
      failures: 100,
      failureClose: true,
      failureRequestID: "network-refused",
    });
    await page.goto(host.url());

    const globalState = page.locator("#globalWebState");
    await expect(globalState).toBeVisible();
    await expect(globalState).toContainText("Local host unavailable");
    await expect(globalState).toContainText("The local mikrokhoros host is not running");
    await expect(globalState.getByRole("button", { name: "Retry" })).toBeVisible();
    await expect.poll(
      () => host.requestCount("/api/v1/world", "GET"),
      { timeout: 7_500, intervals: [25, 50, 100, 250] },
    ).toBeGreaterThanOrEqual(4);
    const settledRequestCount = host.requestCount("/api/v1/world", "GET");
    await page.waitForTimeout(250);
    expect(host.requestCount("/api/v1/world", "GET")).toBe(settledRequestCount);
  });

  test("keeps a malformed capability response local while the World remains usable", async ({ page, host }) => {
    host.setRoute("capabilities", { body: { ok: true } });
    await page.goto(host.url());

    const globalState = page.locator("#globalWebState");
    await expect(globalState).toBeHidden();
    await expect(page.locator("#worldCommandInput")).toBeEnabled();
  });

  test("accepts the canonical Inventory scope completion from the capability catalog", async ({ page, host }) => {
    host.setRoute("capabilities", {
      body: {
        capabilities: [{
          id: "inventoryMove",
          command: "inventory move",
          summary: "Move one Inventory object between General and a World.",
          view: "inventory",
          section: "Sources",
          scope: "global",
          mode: "form",
          enabled: false,
          fields: [{
            id: "to",
            label: "destination scope",
            help: "Choose General or an existing World.",
            syntax: "option --to",
            cardinality: "required",
            completion: "inventoryScope",
            historyPolicy: "store",
            choices: [],
            kind: "autocomplete",
            control: "autocomplete",
          }],
          refreshTargets: ["inventory"],
          successTestID: "web-inventory-move-success",
          failureTestID: "web-inventory-move-failure",
        }],
      },
    });
    await page.goto(host.url());

    await expect(page.locator("#globalWebState")).toBeHidden();
    await expect(page.locator("#worldCommandInput")).toBeEnabled();
  });

  test("surfaces malformed World JSON as a retryable World error", async ({ page, host }) => {
    host.setRoute("world", { body: "{malformed" });
    await page.goto(host.url());

    const globalState = page.locator("#globalWebState");
    await expect(globalState).toBeHidden();
    await expect(page.locator("#worldStatus")).toBeVisible();
    await expect(page.locator("#worldStatus")).toContainText("Local Web response incompatible");
    await expect(page.locator("#worldStatus")).toContainText("The local host returned data this page could not read");
    await expect(page.locator("#worldStatus")).toContainText("Retry");
    await expect(page.locator("#worldCommandInput")).toBeDisabled();
  });

  test("renders a degraded World snapshot with bounded issue details while keeping the map usable", async ({ page, host }) => {
    const current = host.setRoute("world");
    host.setRoute("world", {
      body: {
        ...current.body,
        availability: {
          state: "degraded",
          issues: [
            { code: "world_objects_unavailable", scope: "world_objects", subjectID: "0123456789abcdef0123456789abcdef" },
            { code: "world_notifications_unavailable", scope: "notifications" },
          ],
        },
      },
    });

    await page.goto(host.url());
    await expect(page.locator("#globalWebState")).toBeHidden();

    const status = page.locator("#worldStatus");
    await expect(status).toBeVisible();
    await expect(status.locator("h1")).toHaveText("World partially available");
    await expect(status).toContainText("Some World details could not be loaded");
    await expect(status).toContainText("World objects unavailable (World objects)");
    await expect(status).toContainText("World notifications unavailable (Notifications)");
    await expect(page.locator("#globalWebState")).toBeHidden();
    await expect(page.locator("#entityLayer .world-cell").first()).toBeVisible();
    await expect(page.locator("#worldCommandInput")).toBeEnabled();
  });

  test("keeps an incomplete World response local to the World view", async ({ page, host }) => {
    const current = host.setRoute("world");
    const malformed = { ...current.body };
    delete malformed.container;
    host.setRoute("world", { body: malformed });
    await page.goto(host.url());

    const globalState = page.locator("#globalWebState");
    await expect(globalState).toBeHidden();
    await expect(page.locator("#worldStatus")).toBeVisible();
    await expect(page.locator("#worldStatus")).toContainText("Local Web response incompatible");
    await expect(page.locator("#worldCommandInput")).toBeDisabled();
  });

  test("rejects World availability metadata with an invalid issue shape", async ({ page, host }) => {
    const current = host.setRoute("world");
    host.setRoute("world", {
      body: {
        ...current.body,
        availability: {
          state: "degraded",
          issues: [{ code: "world_objects_unavailable" }],
        },
      },
    });
    await page.goto(host.url());

    await expect(page.locator("#globalWebState")).toBeHidden();
    await expect(page.locator("#worldStatus")).toBeVisible();
    await expect(page.locator("#worldStatus")).toContainText("Local Web response incompatible");
    await expect(page.locator("#worldCommandInput")).toBeDisabled();
  });

  test("keeps a malformed domain response scoped to that domain", async ({ page, host }) => {
    await openFresh(page, host);
    await selectWebView(page, "agentManager");
    host.setRoute("agents", { body: { malformed: true } });

    await page.locator("#workspaceRefresh").click();
    await expect(page.locator("#globalWebState")).toBeHidden();
    await expect(page.locator("#workspaceState")).toBeVisible();
    await expect(page.locator("#workspaceState")).toContainText("Local Web response incompatible");
    await expect(page.locator("#workspaceState").getByRole("button", { name: "Retry" })).toBeVisible();

    await selectWebView(page, "inventory");
    await expect(page.locator("#globalWebState")).toBeHidden();
    await expect(page.locator("#workspaceContent .native-empty-state h2")).toHaveText("No Inventory sources");
  });

  test("does not let a late domain response repaint the newer view", async ({ page, host }) => {
    await openFresh(page, host);
    host.setRoute("agents", { delay: 650 });

    await selectWebView(page, "agentManager");
    await host.waitForRequest({ path: "/api/v1/agents", method: "GET" });
    await selectWebView(page, "inventory");
    await expect(page.locator("#workspaceContent .native-empty-state h2")).toHaveText("No Inventory sources");

    await page.waitForTimeout(800);
    await expect(page.locator("#workspaceTitle")).toHaveText("Inventory");
    await expect(page.locator("#workspaceContent .native-empty-state h2")).toHaveText("No Inventory sources");
  });

  test("navigates across every Web domain view and back to World with valid projections", async ({ page, host }) => {
    await openFresh(page, host);

    for (const view of ["agentManager", "inventory", "templates", "settings"]) {
      await selectWebView(page, view);
      await expect(page.locator("#workspaceState")).toBeHidden();
      await expect(page.locator("#workspaceContent")).not.toBeEmpty();
    }

    await page.getByRole("navigation", { name: "Main views" })
      .getByRole("button", { name: "World", exact: true }).click();
    await expect(page.locator("#worldMain")).toBeVisible();
    await expect(page.locator("#workspaceMain")).toBeHidden();
    await expect(page.locator("#worldStatus")).toBeHidden();

    for (const path of ["/api/v1/agents", "/api/v1/inventory", "/api/v1/templates", "/api/v1/settings"]) {
      expect(host.requestCount(path, "GET")).toBeGreaterThan(0);
      expect(host.requests({ path, method: "GET" }).every((request) => request.response?.status === 200)).toBe(true);
    }
    const packagesResponse = await page.request.get(`${host.baseURL}/api/v1/packages`);
    expect(packagesResponse.status()).toBe(404);
  });

  test("does not automatically retry a failed World mutation", async ({ page, host }) => {
    await openFresh(page, host);
    host.setRoute("worldCommandExecute", {
      failures: 1,
      failureStatus: 503,
      failureBody: { error: "capability_unavailable", request_id: "mutation-once" },
      failureRequestID: "mutation-once",
    });

    const input = page.locator("#worldCommandInput");
    await expect(input).toBeEnabled();
    await input.fill("world show");
    await page.waitForTimeout(250);
    await page.locator("#worldCommandSubmit").click();

    const entry = page.locator("#consoleOutputLog .console-output-entry").last();
    await expect(entry.locator(".console-output-status")).toHaveText("Exit 1");
    await expect(entry.locator(".console-output-stream.is-error")).toContainText("World command service could not complete");
    expect(host.requestCount("/api/v1/world-command/execute", "POST")).toBe(1);
    await page.waitForTimeout(1_700);
    expect(host.requestCount("/api/v1/world-command/execute", "POST")).toBe(1);
  });
});
