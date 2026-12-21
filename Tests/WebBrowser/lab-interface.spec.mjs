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

import { expect, test, openFresh } from "./fixtures.mjs";
import {
  OBJECT_ID,
  SECOND_OBJECT_ID,
  SOURCE_ID,
  WORLD_ID,
  fixtureAgent,
  fixtureInventorySnapshot,
  fixtureObject,
  fixtureObjectSnapshot,
  fixtureWorld,
  fixtureWorldObjectIndexPage,
} from "./mock-web-host.mjs";

function primaryView(page, name) {
  return page.getByRole("navigation", { name: "Main views" })
    .getByRole("button", { name, exact: true });
}

async function checkGeometry(page) {
  // Let the application's ResizeObserver project cells into the new bounds.
  await page.waitForFunction(() => {
    const viewport = document.querySelector("#worldViewport").getBoundingClientRect();
    const origin = document.querySelector("#world-cell-0-0")?.getBoundingClientRect();
    return origin && Math.abs(origin.left + origin.width / 2 - viewport.left - viewport.width / 2) < 1
      && Math.abs(origin.top + origin.height / 2 - viewport.top - viewport.height / 2) < 1;
  }, null, { timeout: 2500 });
  const bounds = await page.evaluate(() => {
    const rect = (selector) => document.querySelector(selector).getBoundingClientRect();
    const map = rect("#worldViewport");
    const controls = rect(".map-instruments");
    const dock = rect("#worldConsoleDock");
    const center = rect("#world-cell-0-0");
    return {
      centerError: Math.hypot(center.left + center.width / 2 - map.left - map.width / 2,
        center.top + center.height / 2 - map.top - map.height / 2),
      overlap: Math.max(map.bottom - controls.top, controls.bottom - dock.top),
      overflow: Math.max(dock.bottom - innerHeight, dock.right - innerWidth),
      mapHeight: map.height,
    };
  });
  expect(bounds.centerError).toBeLessThan(1);
  expect(bounds.overlap).toBeLessThanOrEqual(0.5);
  expect(bounds.overflow).toBeLessThanOrEqual(0.5);
  return bounds.mapHeight;
}

test("a direct Inventory entry loads World on demand and supports browser history", async ({ page, host }) => {
  await page.goto(host.url("view=inventory"));
  await expect(primaryView(page, "Inventory")).toHaveAttribute("aria-current", "page");
  expect(host.requestCount("/api/v1/world", "GET")).toBe(0);
  await primaryView(page, "World").click();
  await expect(page.locator("#worldCommandInput")).toBeEnabled();
  await expect(page.locator("#spaceTitle")).toHaveText("Browser Test World");
  await expect(page).toHaveURL(new RegExp(`world=${WORLD_ID}`));
  expect(host.requestCount("/api/v1/world", "GET")).toBe(1);
  await page.goBack();
  await expect(primaryView(page, "Inventory")).toHaveAttribute("aria-current", "page");
  await expect(page.locator("#worldMain")).toBeHidden();
  await page.goForward();
  await expect(primaryView(page, "World")).toHaveAttribute("aria-current", "page");
  await expect(page.locator("#worldCommandInput")).toBeEnabled();
});

test("a late initial World projection cannot change the selected view or its URL", async ({ page, host }) => {
  // Keep the request pending until the reader explicitly selects Inventory.
  let release;
  const gate = new Promise((resolve) => { release = resolve; });
  await page.route("**/api/v1/world{,?*}", async (route) => {
    await gate;
    await route.continue();
  });
  await page.goto(host.url());
  await expect(page.locator("#hostState")).toHaveText("Local host");
  await primaryView(page, "Inventory").click();
  await expect(page.locator("#workspaceTitle")).toHaveText("Inventory");
  release();
  await expect.poll(() => host.requestCount("/api/v1/world", "GET")).toBe(1);
  await expect(page.locator("#spaceTitle")).toHaveText("Browser Test World");
  await expect(page).toHaveURL(/view=inventory/);
  await expect(primaryView(page, "Inventory")).toHaveAttribute("aria-current", "page");
  await expect(page.locator("#workspaceMain")).toBeVisible();
});

test("the map and command dock stay separate through resizing and minimization", async ({ page, host }) => {
  await openFresh(page, host);
  const initial = await checkGeometry(page);
  const resize = page.locator("#consoleResizeHandle");
  await resize.press("ArrowUp");
  await expect(resize).toHaveAttribute("aria-valuenow", "152");
  await expect.poll(async () => checkGeometry(page)).toBeCloseTo(initial - 12, 0);
  await page.locator("#consoleMinimize").click();
  await expect(page.locator("#worldConsolePanel")).toBeHidden();
  await expect.poll(async () => checkGeometry(page)).toBeGreaterThan(initial);
  await page.locator("#worldCommandInput").fill("world show");
  await page.locator("#worldCommandSubmit").click();
  await expect(page.locator("#consoleOutputLog")).toContainText("Browser harness command output.");
  await expect(page.locator("#worldConsolePanel")).toBeVisible();
  await checkGeometry(page);
  expect(host.requestCount("/api/v1/world-command/execute", "POST")).toBe(1);
});

test("rulers, labels, keyboard movement and zoom controls describe the same cells", async ({ page, host }) => {
  host.setRoute("world", { body: fixtureWorld({
    objects: [fixtureObject({ name: "Library", coordinate: { x: 1, y: 0 } })],
    primaryAgents: [fixtureAgent({ name: "Orion" })],
  }) });
  await openFresh(page, host);
  const map = page.locator("#worldViewport");
  const label = map.locator("#world-cell-1-0 .entity-label");
  await expect(label).toHaveText("Library");
  await expect(label).toBeVisible();
  await expect(page.locator("#mapSummary")).toHaveText("1 object · 1 agent");
  await page.getByRole("button", { name: "Zoom in", exact: true }).click();
  await expect(page.locator("#zoomIndicator")).toHaveText("115%");
  await map.press("ArrowRight");
  await expect(map).toHaveAttribute("data-active-coordinate", "1,0");
  await expect(page.locator("#mapCoordinate")).toHaveText("X 1 Y 0");
  const centered = await map.evaluate((viewport) => {
    const one = [...viewport.querySelectorAll(".tick-x")].find((item) => item.textContent === "1");
    const tick = one.getBoundingClientRect();
    const cell = viewport.querySelector("#world-cell-1-0").getBoundingClientRect();
    return Math.abs(tick.x + tick.width / 2 - cell.x - cell.width / 2);
  });
  expect(centered).toBeLessThan(1);
  await page.getByRole("button", { name: "Recenter map" }).click();
  await expect(map).toHaveAttribute("data-active-coordinate", "0,0");
  await expect(page.locator("#zoomIndicator")).toHaveText("100%");
  await page.locator("#viewTrigger").click();
  await page.getByRole("menuitemcheckbox", { name: /Map labels/ }).click();
  await expect(label).toBeHidden();
  await expect(map.locator("#world-cell-1-0")).toHaveAttribute("aria-label", /Library/);
  await map.press("ArrowLeft");
  await map.press("0");
  await expect(map).toHaveAttribute("data-active-coordinate", "0,0");
  await checkGeometry(page);
});

test("space, whole world and reusable Inventory open different projections", async ({ page, host }) => {
  const library = fixtureObject({ id: OBJECT_ID, name: "Library" });
  const nested = fixtureObject({ id: SECOND_OBJECT_ID, name: "Catalog", path: "world/library/catalog" });
  host.setRoute("world", { body: fixtureWorld({ objects: [library], concreteObjectCount: 2 }) });
  host.setRoute("object", { body: fixtureObjectSnapshot({ object: library }) });
  host.setRoute("worldObjects", { body: fixtureWorldObjectIndexPage({ objects: [library, nested] }) });
  const inventory = fixtureInventorySnapshot({ sources: [{ id: SOURCE_ID, name: "Reader" }] });
  inventory.sources[0].readiness.isReady = false;
  inventory.sources[0].readiness.missingConfigurationFieldIDs = ["location"];
  inventory.counts.readySources = 0;
  host.setRoute("inventory", { body: inventory });
  await openFresh(page, host);
  await expect(page.locator("#spaceObjects .space-object")).toHaveCount(1);
  await expect(page.locator("#spaceObjects")).not.toContainText("Catalog");
  await page.locator("#spaceObjects .space-object").click();
  await expect(page.locator("#inspectorTitle")).toHaveText("Library");
  await page.locator("#inspectorClose").click();
  await expect(page.locator("#spaceObjects .space-object")).toBeFocused();
  await page.locator("#inventoryShortcut").click();
  await expect(page.locator("#operationDetail")).toContainText("All world objects");
  await expect(page.locator(".object-index-row")).toHaveCount(2);
  await expect(page.locator("#operationDetail")).toContainText("Catalog");
  expect(host.requestCount("/api/v1/inventory", "GET")).toBe(0);
  await page.keyboard.press("Escape");
  await primaryView(page, "Inventory").click();
  await expect(page.locator(".inventory-object-card")).toContainText("Reader");
  await expect(page.locator(".inventory-object-card")).toContainText("Needs setup");
  expect(host.requestCount("/api/v1/world-objects", "GET")).toBe(1);
});

test("the compact menu and drawer remain usable without covering map controls", async ({ page, host }) => {
  await page.setViewportSize({ width: 320, height: 680 });
  await openFresh(page, host);
  await expect(page.locator("#primaryNavigation")).toBeHidden();
  await page.locator("#sidebarToggle").click();
  const drawer = await page.locator(".sidebar").boundingBox();
  const backdrop = await page.locator("#sidebarBackdrop").boundingBox();
  expect(drawer.x + drawer.width).toBeLessThanOrEqual(backdrop.x);
  await page.locator("#sidebarBackdrop").click();
  await page.locator("#appViewTrigger").click();
  await page.locator('#appViewMenu [data-app-view="agentManager"]').click();
  await expect(page.locator("#workspaceTitle")).toHaveText("Agent Manager");
  await page.locator("#appViewTrigger").click();
  await page.locator('#appViewMenu [data-app-view="world"]').click();
  await expect(page.locator("#worldMain")).toBeVisible();
  for (const width of [320, 390, 760, 761, 925, 1140, 1440]) {
    await page.setViewportSize({ width, height: 760 });
    await expect.poll(async () => checkGeometry(page)).toBeGreaterThan(300);
    const overflow = await page.evaluate(() => Array.from(document.querySelectorAll(
      ".masthead button, .map-instruments button, #worldCommandSubmit, #consoleMinimize",
    )).filter((button) => {
      const rect = button.getBoundingClientRect();
      return rect.width && (rect.left < 0 || rect.right > innerWidth || rect.width < 24 || rect.height < 24);
    }).map((button) => button.id || button.textContent));
    expect(overflow, `visible controls at ${width}px`).toEqual([]);
  }
});

test("object summaries use a stable field order and retain the order of recorded items", async ({ page, host }) => {
  const object = fixtureObject({ name: "Archive" });
  const details = fixtureObjectSnapshot({ object });
  details.interface.base = {
    functions: [], notes: null, lineage: {}, location: { anchored: false },
    identity: { name: "Archive" }, capabilities: [], events: ["second", "first"],
  };
  host.setRoute("world", { body: fixtureWorld({ objects: [object] }) });
  host.setRoute("object", { body: details });
  await openFresh(page, host);
  await page.locator("#spaceObjects .space-object").click();
  const overview = page.locator("#inspectorContent .data-tree");
  await expect(overview.locator(":scope > .data-row > .data-key")).toHaveText([
    "Identity", "Location", "Lineage", "Capabilities", "Functions", "Events", "Notes",
  ]);
  await expect(overview.locator(".data-empty")).toHaveText(["No fields", "No entries", "No entries"]);
  await expect(overview.locator(".array-item")).toHaveText(["second", "first"]);
  await expect(overview.getByText("No", { exact: true })).toBeVisible();
  await expect(overview.getByText("Unavailable", { exact: true })).toBeVisible();
});

test("search filters sources and settings separately and clears on navigation", async ({ page, host }) => {
  host.setRoute("inventory", { body: fixtureInventorySnapshot({
    sources: [{ id: SOURCE_ID, name: "Reader" }, { id: SECOND_OBJECT_ID, name: "Pencil" }],
  }) });
  await page.goto(host.url("view=inventory"));
  const search = page.locator("#domainSearch");
  const cards = page.locator(".inventory-object-card");
  await expect(cards).toHaveCount(2);
  await search.fill("pEnCiL");
  await expect(cards).toHaveCount(1);
  await expect(cards).toContainText("Pencil");
  await search.fill("neither");
  await expect(page.locator("#workspaceMain")).toContainText("No matching sources");
  await page.locator("#settingsButton").click();
  await expect(search).toHaveValue("");
  await search.fill("runtime");
  const sidebar = page.locator("#domainSidebarContent");
  await expect(sidebar.getByRole("button")).toHaveText(["Runtime limits"]);
  await search.fill("no matching section");
  await expect(sidebar).toContainText("No matching settings.");
  await primaryView(page, "Inventory").click();
  await expect(search).toHaveValue("");
  await expect(cards).toHaveCount(2);
});

test("sidebar width has keyboard controls and the compact drawer restores focus on Escape", async ({ page, host }) => {
  await openFresh(page, host);
  const handle = page.locator("#sidebarResizeHandle");
  await handle.press("Home");
  await expect(handle).toHaveAttribute("aria-valuenow", "208");
  await checkGeometry(page);
  await handle.press("End");
  await expect(handle).toHaveAttribute("aria-valuenow", "352");
  await checkGeometry(page);
  await handle.press("0");
  await expect(handle).toHaveAttribute("aria-valuenow", "240");
  await page.setViewportSize({ width: 390, height: 844 });
  const trigger = page.locator("#sidebarToggle");
  await expect(trigger).toHaveAccessibleName("Expand sidebar");
  await trigger.press("Enter");
  await expect(page.locator("#worldMain")).toHaveJSProperty("inert", true);
  await expect(page.locator("#sidebarBackdrop")).toBeVisible();
  await page.keyboard.press("Escape");
  await expect(page.locator("#worldMain")).toHaveJSProperty("inert", false);
  await expect(page.locator("#sidebarBackdrop")).toBeHidden();
  await expect(trigger).toBeFocused();
  await checkGeometry(page);
});

test("compact navigation reveals the new map and uses the exact indexed container name", async ({ page, host }) => {
  await page.setViewportSize({ width: 320, height: 680 });
  const library = fixtureObject({ name: "Library", hasContainer: true });
  host.setRoute("world", { body: fixtureWorld({ objects: [library] }) });
  host.setRoute("object", { body: fixtureObjectSnapshot({ object: library }) });
  await openFresh(page, host);
  const toggle = page.locator("#sidebarToggle");
  await expect(toggle).toHaveAttribute("aria-expanded", "false");
  await toggle.click();
  const item = page.locator("#spaceObjects .space-object");
  await item.click();
  await page.locator("#inspectorClose").click();
  await expect(toggle).toHaveAttribute("aria-expanded", "true");
  await expect(item).toBeFocused();
  await item.click();
  host.setRoute("world", { body: fixtureWorld({
    container: { id: library.id, name: "Internal name", path: "world/library", parentContainerID: WORLD_ID },
    objectIndex: [library], concreteObjectCount: 1,
  }) });
  await page.locator("#openContainerButton").click();
  await expect(page.locator("#spaceTitle")).toHaveText("Library");
  await expect(toggle).toHaveAttribute("aria-expanded", "false");
  await expect(page.locator("#worldViewport")).toBeFocused();
  await expect(page.locator("#worldMain")).toHaveJSProperty("inert", false);
  await expect(page).toHaveURL(new RegExp(`container=${library.id}`));
});
