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
  test("exchanges a fresh fragment once, removes it, and carries the cookie to projections", async ({ page, host }) => {
    const token = host.installBootstrapToken();

    await openFresh(page, host, { token });

    expect(new URL(page.url()).hash).toBe("");
    expect(await page.evaluate(() => window.location.hash)).toBe("");

    const cookies = await page.context().cookies(host.baseURL);
    const sessionCookie = cookies.find((cookie) => cookie.name === "khoros_session_browser_test");
    expect(sessionCookie?.httpOnly).toBe(true);
    expect(sessionCookie?.value).toMatch(/^[0-9a-f]{64}$/);

    const sessionRequest = host.requests({ path: "/api/v1/session", method: "POST" })[0];
    expect(JSON.parse(sessionRequest.body).token).toBe(token);
    const worldRequest = host.requests({ path: "/api/v1/world", method: "GET" })[0];
    expect(worldRequest.headers.cookie).toContain(`${sessionCookie.name}=${sessionCookie.value}`);
    expect(worldRequest.response.status).toBe(200);
  });

  test("replaying the same link in its browser context is idempotent and retains the same cookie", async ({ page, host }) => {
    const token = host.installBootstrapToken();
    const launch = host.launchURL(token);

    await openFresh(page, host, { token });
    const firstCookie = (await page.context().cookies(host.baseURL))
      .find((cookie) => cookie.name === "khoros_session_browser_test");
    expect(firstCookie).toBeTruthy();

    await page.goto(launch);
    await expect(page.locator("#globalWebState")).toBeHidden();
    await expect(page.locator("#worldStatus")).toBeHidden();

    const secondCookie = (await page.context().cookies(host.baseURL))
      .find((cookie) => cookie.name === "khoros_session_browser_test");
    expect(secondCookie?.value).toBe(firstCookie?.value);
    expect(host.requestCount("/api/v1/session", "POST")).toBe(2);
    const sessionResponses = host.requests({ path: "/api/v1/session", method: "POST" })
      .map((request) => request.response?.status);
    expect(sessionResponses).toEqual([200, 200]);
  });

  test("rejects a consumed launch token in a separate browser context", async ({ page, browser, host }) => {
    const token = host.installBootstrapToken();
    const launch = host.launchURL(token);
    await openFresh(page, host, { token });

    const secondContext = await browser.newContext();
    const secondPage = await secondContext.newPage();
    try {
      await secondPage.goto(launch);
      const globalState = secondPage.locator("#globalWebState");
      await expect(globalState).toBeVisible();
      await expect(globalState).toContainText("Launch link unavailable");
      await expect(globalState).toContainText("already used in another browser");
      expect(new URL(secondPage.url()).hash).toBe("");
      expect(host.requests({ path: "/api/v1/session", method: "POST" })
        .at(-1).response.status).toBe(401);
    } finally {
      await secondContext.close();
    }
  });

  test("turns a projection 401 into a global session-ended state", async ({ page, host }) => {
    await openFresh(page, host);
    host.expireSessions();

    await page.reload();
    const globalState = page.locator("#globalWebState");
    await expect(globalState).toBeVisible();
    await expect(globalState).toContainText("Session ended");
    await expect(globalState).toContainText("This local session has ended");
    await expect(page.locator("#worldCommandInput")).toBeDisabled();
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
    await page.goto(host.launchURL(host.installBootstrapToken()));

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
    await page.goto(host.launchURL(host.installBootstrapToken()));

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

  test("renders a global contract-mismatch state for a malformed successful response", async ({ page, host }) => {
    host.setRoute("capabilities", { body: { ok: true } });
    await page.goto(host.launchURL(host.installBootstrapToken()));

    const globalState = page.locator("#globalWebState");
    await expect(globalState).toBeVisible();
    await expect(globalState).toContainText("Web assets need reinstalling");
    await expect(globalState).toContainText("do not match this khoros binary");
    await expect(page.locator("#worldCommandInput")).toBeDisabled();
  });

  test("treats malformed World JSON as a global contract mismatch", async ({ page, host }) => {
    host.setRoute("world", { body: "{malformed" });
    await page.goto(host.launchURL(host.installBootstrapToken()));

    const globalState = page.locator("#globalWebState");
    await expect(globalState).toBeVisible();
    await expect(globalState).toContainText("Web assets need reinstalling");
    await expect(globalState).toContainText("do not match this khoros binary");
    await expect(page.locator("#worldStatus")).toBeHidden();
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
            { code: "world_reports_unavailable", scope: "reports" },
          ],
        },
      },
    });

    await page.goto(host.launchURL(host.installBootstrapToken()));
    await expect(page.locator("#globalWebState")).toBeHidden();

    const status = page.locator("#worldStatus");
    await expect(status).toBeVisible();
    await expect(status.locator("h1")).toHaveText("World partially available");
    await expect(status).toContainText("Some World details could not be loaded");
    await expect(status).toContainText("World objects unavailable (World objects)");
    await expect(status).toContainText("World reports unavailable (Reports)");
    await expect(page.locator("#globalWebState")).toBeHidden();
    await expect(page.locator("#entityLayer .world-cell").first()).toBeVisible();
    await expect(page.locator("#worldCommandInput")).toBeEnabled();
  });

  test("rejects an available World response without its selected container", async ({ page, host }) => {
    const current = host.setRoute("world");
    const malformed = { ...current.body };
    delete malformed.container;
    host.setRoute("world", { body: malformed });
    await page.goto(host.launchURL(host.installBootstrapToken()));

    const globalState = page.locator("#globalWebState");
    await expect(globalState).toBeVisible();
    await expect(globalState).toContainText("Web assets need reinstalling");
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
    await page.goto(host.launchURL(host.installBootstrapToken()));

    await expect(page.locator("#globalWebState")).toBeVisible();
    await expect(page.locator("#globalWebState")).toContainText("Web assets need reinstalling");
    await expect(page.locator("#worldCommandInput")).toBeDisabled();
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

    for (const view of ["agentManager", "inventory", "packages", "templates", "settings"]) {
      await selectWebView(page, view);
      await expect(page.locator("#workspaceState")).toBeHidden();
      await expect(page.locator("#workspaceContent")).not.toBeEmpty();
    }

    await page.locator("#appViewTrigger").click();
    await page.locator('#appViewMenu [data-app-view="world"]').click();
    await expect(page.locator("#worldMain")).toBeVisible();
    await expect(page.locator("#workspaceMain")).toBeHidden();
    await expect(page.locator("#worldStatus")).toBeHidden();

    for (const path of ["/api/v1/agents", "/api/v1/inventory", "/api/v1/packages", "/api/v1/templates", "/api/v1/settings"]) {
      expect(host.requestCount(path, "GET")).toBeGreaterThan(0);
      expect(host.requests({ path, method: "GET" }).every((request) => request.response?.status === 200)).toBe(true);
    }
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
