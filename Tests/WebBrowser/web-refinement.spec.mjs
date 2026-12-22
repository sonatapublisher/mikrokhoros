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

import {
  test,
  expect,
} from "./fixtures.mjs";
import {
  AGENT_ALPHA_ID,
  AGENT_ARCHIVIST_ID,
  AGENT_BUILDER_ID,
  AGENT_EXTRA_ID,
  CONTAINER_ID,
  OBJECT_ID,
  WORLD_ID,
  fixtureAgent,
  fixtureAgentManagerSnapshot,
  fixtureInventorySnapshot,
  fixtureObject,
  fixtureObjectSnapshot,
  fixtureObjectWorkspace,
  fixtureTemplatesSnapshot,
  fixtureWorld,
} from "./mock-web-host.mjs";

const EMPTY_CELL = { x: 2, y: 0 };
const THIRD_EMPTY_CELL = { x: 3, y: 0 };

function agentRows(page) {
  return page.locator("#primaryAgents .agent-row").evaluateAll((rows) => (
    rows.map((row) => row.dataset.agentId)
  ));
}

function intersection(left, right) {
  return left.left < right.right
    && left.right > right.left
    && left.top < right.bottom
    && left.bottom > right.top;
}

async function clippedControls(page) {
  return page.evaluate(() => {
    const selectors = [
      "#appViewTrigger",
      "#primaryNavigation button",
      ".workspace-context-actions > button",
      "#worldTrigger",
      "#notificationTrigger",
      "#viewTrigger",
      "#allAgentsTrigger",
      "#addAgentButton",
      "#inventoryShortcut",
      ".workspace-header-actions > button",
      ".native-entity-actions > button",
    ];
    const viewport = { left: 0, top: 0, right: innerWidth, bottom: innerHeight };
    const visible = (element) => {
      const style = getComputedStyle(element);
      const rect = element.getBoundingClientRect();
      return !element.hidden
        && style.display !== "none"
        && style.visibility !== "hidden"
        && rect.width > 0
        && rect.height > 0;
    };
    const results = [];
    for (const selector of selectors) {
      for (const element of document.querySelectorAll(selector)) {
        if (!visible(element)) continue;
        const rect = element.getBoundingClientRect();
        const style = getComputedStyle(element);
        const overflowing = element.scrollWidth > element.clientWidth + 1
          && ["hidden", "clip"].includes(style.overflowX);
        const outsideViewport = rect.left < viewport.left - 1 || rect.right > viewport.right + 1;
        if (overflowing || outsideViewport) {
          results.push({
            selector,
            text: element.innerText,
            clientWidth: element.clientWidth,
            scrollWidth: element.scrollWidth,
            left: rect.left,
            right: rect.right,
            overflowX: style.overflowX,
          });
        }
      }
    }
    return results;
  });
}

test.describe("refined World and Web projection behavior", () => {
  test("opens a direct Inventory route when the World projection fails", async ({ page, host }) => {
    const inventory = fixtureInventorySnapshot({
      sources: [{ id: "1234567890abcdef1234567890abcdef", name: "General source" }],
    });
    host.setRoute("world", {
      failures: 100,
      failureStatus: 503,
      failureBody: { error: "projection_unavailable" },
      failureRequestID: "world-not-needed-for-inventory",
    });
    host.setRoute("inventory", { body: inventory });

    await page.goto(host.url("view=inventory"));
    await expect(page.locator("#workspaceTitle")).toHaveText("Inventory");
    await expect(page.locator("#globalWebState")).toBeHidden();
    await expect(page.locator("#workspaceContent")).toContainText("General source");
    expect(host.requestCount("/api/v1/inventory", "GET")).toBeGreaterThan(0);
    expect(host.requestCount("/api/v1/world", "GET")).toBe(0);
  });

  test("keeps a usable World projection when a nested refresh becomes unavailable", async ({ page, host }) => {
    const object = fixtureObject({ coordinate: { x: 1, y: 0 } });
    const initial = fixtureWorld({
      container: {
        id: CONTAINER_ID,
        name: "Nested fixture container",
        path: "world/containers/nested",
        parentContainerID: WORLD_ID,
      },
      objects: [object],
      concreteObjectCount: 1,
    });
    host.setRoute("world", { body: initial });

    await page.goto(host.url({ world: WORLD_ID, container: CONTAINER_ID }));
    await expect(page.locator("#entityLayer .world-cell.is-occupied")).toHaveCount(1);
    const beforeRequests = host.requestCount("/api/v1/world", "GET");

    host.setRoute("world", {
      failures: 100,
      failureStatus: 503,
      failureBody: { error: "projection_unavailable" },
      failureRequestID: "nested-world-refresh",
    });
    await page.locator("#humanViewButton").click();
    await expect.poll(
      () => host.requestCount("/api/v1/world", "GET"),
      { timeout: 7_500, intervals: [25, 50, 100, 250] },
    ).toBeGreaterThan(beforeRequests);
    await expect(page.locator("#entityLayer .world-cell.is-occupied")).toHaveCount(1, { timeout: 7_500 });
    await expect(page.locator("#worldCommandInput")).toBeEnabled();
    await expect(page.locator("#worldStatus h1")).not.toHaveText("This world could not be opened");
    expect(page.url()).toContain(`world=${WORLD_ID}`);
  });

  test("keeps Agent and Object console context independently when each detail is held", async ({ page, host }) => {
    const agent = fixtureAgent({
      id: AGENT_ALPHA_ID,
      name: "Atlas",
      coordinate: { x: 1, y: 0 },
    });
    const object = fixtureObject({
      id: OBJECT_ID,
      name: "Protocol Surface",
      coordinate: { x: 1, y: 0 },
    });
    host.setRoute("world", {
      body: fixtureWorld({ primaryAgents: [agent], objects: [object], concreteObjectCount: 1 }),
    });

    await page.goto(host.url());
    const occupiedCell = page.locator("#world-cell-1-0");
    const emptyCell = page.locator("#world-cell-2-0");
    await occupiedCell.hover();
    await page.locator("#consoleAgentTab").click();
    await expect(page.locator("#consoleAgentContent")).toContainText("Atlas");
    await page.locator("#consoleAgentContextMode").click();
    await expect(page.locator("#consoleAgentContextMode")).toHaveAttribute("aria-pressed", "true");
    await expect(page.locator("#consoleAgentKeptCoordinate")).toHaveText("(1,0)");

    await emptyCell.hover();
    await expect(page.locator("#consoleAgentContent")).toContainText("Atlas");
    await expect(page.locator("#consoleObjectContent")).toContainText("No object at (2,0).");

    await page.locator("#consoleObjectTab").click();
    await page.locator("#consoleObjectContextMode").click();
    await expect(page.locator("#consoleObjectContextMode")).toHaveAttribute("aria-pressed", "true");
    await expect(page.locator("#consoleObjectKeptCoordinate")).toHaveText("(2,0)");
    await page.locator("#world-cell-3-0").hover();
    await expect(page.locator("#consoleAgentContent")).toContainText("Atlas");
    await expect(page.locator("#consoleObjectContent")).toContainText("No object at (2,0).");
  });

  test("promotes the explicitly selected agent without resetting the stable order", async ({ page, host }) => {
    const alpha = fixtureAgent({ id: AGENT_ALPHA_ID, name: "Alpha", coordinate: { x: 0, y: 0 } });
    const builder = fixtureAgent({ id: AGENT_BUILDER_ID, name: "Builder", coordinate: { x: 1, y: 0 } });
    const archivist = fixtureAgent({ id: AGENT_ARCHIVIST_ID, name: "Archivist", coordinate: { x: 2, y: 0 } });
    const extra = fixtureAgent({ id: AGENT_EXTRA_ID, name: "Extra", coordinate: { x: 3, y: 0 } });
    host.setRoute("world", {
      body: fixtureWorld({ primaryAgents: [alpha, builder, archivist], otherAgents: [extra] }),
    });
    await page.goto(host.url());
    await expect(page.locator("#primaryAgents .agent-row")).toHaveCount(3);
    await page.locator("#allAgentsTrigger").click();
    await expect.poll(() => agentRows(page)).toEqual([
      AGENT_ALPHA_ID,
      AGENT_BUILDER_ID,
      AGENT_ARCHIVIST_ID,
      AGENT_EXTRA_ID,
    ]);

    const focusedAlpha = fixtureAgent({ id: AGENT_ALPHA_ID, name: "Alpha", coordinate: { x: 0, y: 0 } });
    const focusedBuilder = fixtureAgent({ id: AGENT_BUILDER_ID, name: "Builder", coordinate: { x: 1, y: 0 } });
    const focusedArchivist = fixtureAgent({ id: AGENT_ARCHIVIST_ID, name: "Archivist", coordinate: { x: 2, y: 0 } });
    const focusedExtra = fixtureAgent({
      id: AGENT_EXTRA_ID,
      name: "Extra",
      coordinate: { x: 3, y: 0 },
      isFocused: true,
    });
    host.setRoute("world", {
      body: fixtureWorld({
        focusedAgentID: AGENT_EXTRA_ID,
        primaryAgents: [focusedExtra, focusedAlpha, focusedBuilder],
        otherAgents: [focusedArchivist],
      }),
    });
    const beforeFocusRequest = host.requestCount("/api/v1/world", "GET");
    await page.locator(`[data-agent-id="${AGENT_EXTRA_ID}"]`).click();
    await expect.poll(
      () => host.requestCount("/api/v1/world", "GET"),
      { timeout: 7_500, intervals: [25, 50, 100, 250] },
    ).toBeGreaterThan(beforeFocusRequest);
    await expect.poll(() => agentRows(page)).toEqual([
      AGENT_EXTRA_ID,
      AGENT_ALPHA_ID,
      AGENT_BUILDER_ID,
      AGENT_ARCHIVIST_ID,
    ]);
    await expect(page.locator(`[data-agent-id="${AGENT_EXTRA_ID}"]`)).toHaveAttribute("aria-pressed", "true");
  });

  test("exposes the keyboard active cell and opens its accessible cell menu", async ({ page, host }) => {
    const agent = fixtureAgent({
      id: AGENT_ALPHA_ID,
      name: "Keyboard Agent",
      coordinate: { x: 1, y: 0 },
    });
    const object = fixtureObject({
      id: OBJECT_ID,
      name: "Keyboard Object",
      coordinate: { x: 1, y: 0 },
    });
    host.setRoute("world", {
      body: fixtureWorld({ primaryAgents: [agent], objects: [object], concreteObjectCount: 1 }),
    });
    await page.goto(host.url());
    const viewport = page.locator("#worldViewport");
    await expect(viewport).toHaveAttribute("tabindex", "0");
    await expect(viewport).toHaveAttribute("aria-label", /Use arrow keys/);
    await viewport.focus();
    await viewport.press("ArrowRight");
    const activeCell = page.locator("#world-cell-1-0");
    await expect(viewport).toHaveAttribute("aria-activedescendant", "world-cell-1-0");
    await expect(viewport).toHaveAttribute("data-active-coordinate", "1,0");
    await expect(activeCell).toHaveClass(/is-keyboard-active/);
    await expect(activeCell).toHaveAttribute("aria-current", "location");
    await expect(activeCell).toHaveAttribute("aria-label", /Keyboard Object/);
    await viewport.press("Enter");
    await expect(page.locator("#cellQuickMenu")).toBeVisible();
    const menu = page.locator("#cellQuickMenu");
    await expect(menu.getByRole("menuitem", { name: "Open interface" })).toBeVisible();
    await expect(menu.getByRole("menuitem")).toHaveCount(3);
  });

  test("does not clip long labels or header actions at desktop and narrow widths", async ({ page, host }) => {
    const longWorldName = "World label with enough characters to verify the complete context control remains measurable and readable";
    const longAgentName = "Agent label with enough characters to verify the complete entity header remains measurable and readable";
    const longWorld = fixtureWorld({
      worldName: longWorldName,
      worlds: [{ id: WORLD_ID, name: longWorldName, isCurrent: true }],
      container: { id: WORLD_ID, name: longWorldName, path: "world", parentContainerID: null },
    });
    host.setRoute("world", { body: longWorld });
    host.setRoute("agents", {
      body: fixtureAgentManagerSnapshot({
        agents: [fixtureAgent({ id: AGENT_ALPHA_ID, name: longAgentName })],
      }),
    });
    await page.setViewportSize({ width: 1365, height: 900 });
    await page.goto(host.url());
    await expect(page.locator("#worldTriggerLabel")).toHaveText(longWorldName);
    expect(await clippedControls(page)).toEqual([]);

    await page.goto(host.url("view=agentManager"));
    await expect(page.locator("#workspaceTitle")).toHaveText("Agent Manager");
    await expect(page.locator("#workspaceContent .native-entity-header h2")).toHaveText(longAgentName);
    expect(await clippedControls(page)).toEqual([]);

    await page.setViewportSize({ width: 420, height: 820 });
    await expect.poll(() => page.locator("#appShell").getAttribute("data-sidebar")).toBe("collapsed");
    expect(await clippedControls(page)).toEqual([]);
  });

  test("keeps the compact sidebar overlay and global status away from sidebar rows", async ({ page, host }) => {
    await page.setViewportSize({ width: 390, height: 844 });
    host.setRoute("world", {
      failures: 100,
      failureClose: true,
      failureRequestID: "mobile-host-offline",
    });
    host.setRoute("agents", {
      body: fixtureAgentManagerSnapshot({
        agents: [fixtureAgent({ id: AGENT_ALPHA_ID, name: "Visible agent" })],
      }),
    });
    await page.goto(host.url("view=agentManager"));
    const sidebarToggle = page.locator("#sidebarToggle");
    await expect(sidebarToggle).toHaveAttribute("aria-label", "Expand sidebar");
    await sidebarToggle.click();
    await expect(page.locator("#sidebarBackdrop")).toBeVisible();
    await expect(page.locator("#appShell")).toHaveAttribute("data-sidebar", "expanded");

    const geometry = await page.evaluate(() => {
      const state = document.querySelector("#globalWebState");
      const sidebar = document.querySelector(".sidebar");
      const backdrop = document.querySelector("#sidebarBackdrop");
      const rect = (element) => {
        const value = element?.getBoundingClientRect();
        return value ? { left: value.left, top: value.top, right: value.right, bottom: value.bottom } : null;
      };
      const rows = Array.from(sidebar?.querySelectorAll(".sidebar-row, .domain-entity-row") || [])
        .filter((row) => !row.hidden && getComputedStyle(row).display !== "none")
        .map((row) => ({ text: row.innerText, rect: rect(row) }));
      return {
        state: state && !state.hidden ? rect(state) : null,
        sidebar: rect(sidebar),
        backdrop: backdrop && !backdrop.hidden ? rect(backdrop) : null,
        rows,
      };
    });
    if (geometry.state) {
      expect(geometry.rows.filter((row) => intersection(row.rect, geometry.state))).toEqual([]);
    }
    expect(geometry.rows.every((row) => row.rect.left >= geometry.sidebar.left - 1)).toBe(true);
    expect(geometry.rows.every((row) => row.rect.right <= geometry.sidebar.right + 1)).toBe(true);
    expect(geometry.backdrop?.right).toBeGreaterThan(geometry.sidebar.right);
    await page.locator("#sidebarBackdrop").click({ position: { x: 8, y: 8 } });
    await expect(page.locator("#appShell")).toHaveAttribute("data-sidebar", "collapsed");
    await expect(page.locator("#sidebarBackdrop")).toBeHidden();
  });

  test("opens a generic schema-rendered object interface from a populated cell", async ({ page, host }) => {
    const object = fixtureObject({
      id: OBJECT_ID,
      name: "Schema Object",
      coordinate: { x: 1, y: 0 },
      summary: "Declared by a generic object protocol.",
    });
    host.setRoute("world", {
      body: fixtureWorld({ objects: [object], concreteObjectCount: 1 }),
    });
    host.setRoute("object", {
      body: fixtureObjectSnapshot({ object, workspace: fixtureObjectWorkspace() }),
    });
    await page.goto(host.url());
    await page.locator("#world-cell-1-0").click();
    await expect(page.locator("#cellQuickMenu")).toBeVisible();
    await page.getByRole("menuitem", { name: "Open interface" }).click();
    await expect(page.locator("#inspectorBackdrop")).toBeVisible();
    await expect(page.locator("#inspectorTitle")).toHaveText("Schema Object");
    await expect(page.locator("#inspectorNav [role='tab']")).toHaveCount(2);
    await page.locator("#inspectorNav [role='tab']", { hasText: "Using" }).click();
    await expect(page.locator("#inspectorContent")).toContainText("Status");
    await expect(page.locator("#inspectorContent")).toContainText("Ready");
    await expect(page.locator("#inspectorContent")).toContainText("The object is available in this World.");
    await expect(page.locator("#inspectorIdentity")).toContainText("generic object protocol");
  });
});
