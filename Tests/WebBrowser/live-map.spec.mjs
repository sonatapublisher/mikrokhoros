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

import { expect, test, openFresh, selectWebView } from "./fixtures.mjs";
import {
  AGENT_ALPHA_ID, AGENT_BUILDER_ID, CONTAINER_ID, WORLD_ID, fixtureAgent, fixtureWorld,
} from "./mock-web-host.mjs";

const live = (page) => page.getByRole("menuitemcheckbox", { name: "Live map", exact: true });
const requests = (host) => host.requestCount("/api/v1/world", "GET");

function town(x = 1, focused = false) {
  const mira = fixtureAgent({ name: "Mira", coordinate: { x, y: 0 }, isFocused: focused });
  const theo = fixtureAgent({ id: AGENT_BUILDER_ID, name: "Theo", coordinate: { x: -x, y: 1 } });
  return fixtureWorld({ primaryAgents: [mira, theo], focusedAgentID: focused ? mira.id : null });
}

async function toggle(page, enabled) {
  await page.locator("#viewTrigger").click();
  await expect(live(page)).toHaveAttribute("aria-checked", String(!enabled));
  await live(page).click();
  await expect(page.locator("#viewTrigger")).toBeFocused();
}

test("My view updates both residents without moving the camera or submitting an action", async ({ page, host }) => {
  host.setRoute("world", { body: town() });
  await openFresh(page, host);
  await page.clock.install();
  const map = page.locator("#worldViewport");
  await page.getByRole("button", { name: "Zoom in", exact: true }).click();
  await map.press("ArrowRight");
  await page.clock.fastForward(5_000);
  expect(requests(host)).toBe(1);
  host.setRoute("world", { body: town(2) });
  await toggle(page, true);
  await expect(page.locator("#world-cell-2-0")).toHaveAttribute("aria-label", /Mira/);
  await expect(page.locator("#world-cell--2-1")).toHaveAttribute("aria-label", /Theo/);
  await expect(page.locator("#zoomIndicator")).toHaveText("115%");
  await expect(map).toHaveAttribute("data-active-coordinate", "1,0");
  await expect(page.locator("#humanViewButton")).toHaveAttribute("aria-pressed", "true");
  await expect(page).not.toHaveURL(/focus=/);
  host.setRoute("world", { body: town(0) });
  await page.clock.fastForward(3_000);
  await expect(page.locator("#world-cell-0-0")).toHaveAttribute("aria-label", /Mira/);
  await toggle(page, false);
  const stopped = requests(host);
  await page.clock.fastForward(10_000);
  expect(requests(host)).toBe(stopped);
  expect(host.requestCount("/api/v1/world-command/execute", "POST")).toBe(0);
});

test("live map pauses for a menu and ends on leaving the World view", async ({ page, host }) => {
  host.setRoute("world", { body: town() });
  await openFresh(page, host);
  await page.clock.install();
  await toggle(page, true);
  await expect.poll(() => requests(host)).toBe(2);
  await page.locator("#viewTrigger").click();
  await expect(live(page)).toHaveAttribute("aria-checked", "true");
  await page.clock.fastForward(5_000);
  expect(requests(host)).toBe(2);
  await page.keyboard.press("Escape");
  host.setRoute("world", { body: town(2) });
  await page.clock.fastForward(5_000);
  await expect(page.locator("#world-cell-2-0")).toHaveAttribute("aria-label", /Mira/);
  await selectWebView(page, "inventory");
  const stopped = requests(host);
  await page.clock.fastForward(6_000);
  expect(requests(host)).toBe(stopped);
  await page.locator('#primaryNavigation [data-view="world"]').click();
  await page.locator("#viewTrigger").click();
  await expect(live(page)).toHaveAttribute("aria-checked", "false");
});

test("an old read cannot repaint Follow and returning to My view resumes updates", async ({ page, host }) => {
  host.setRoute("world", { body: town() });
  await openFresh(page, host);
  let release;
  const gate = new Promise((resolve) => { release = resolve; });
  const seen = [];
  await page.route("**/api/v1/world?*", async (route) => {
    const url = new URL(route.request().url());
    seen.push(url.searchParams.get("focus"));
    if (seen.length === 1) {
      await gate;
      await route.fulfill({ json: town(3) }).catch(() => {});
    } else await route.continue();
  });
  await toggle(page, true);
  await expect.poll(() => seen.length).toBe(1);
  host.setRoute("world", { body: town(2, true) });
  const mira = page.locator(`#primaryAgents [data-agent-id="${AGENT_ALPHA_ID}"]`);
  await mira.click();
  await expect(mira).toHaveAttribute("aria-pressed", "true");
  release();
  await expect(page.locator("#world-cell-2-0")).toHaveAttribute("aria-label", /Mira/);
  expect(seen.slice(0, 2)).toEqual([null, AGENT_ALPHA_ID]);
  host.setRoute("world", { body: town(1) });
  await page.locator("#humanViewButton").click();
  await expect(page.locator("#world-cell-1-0")).toHaveAttribute("aria-label", /Mira/);
  host.setRoute("world", { body: town(0) });
  await expect(page.locator("#world-cell-0-0")).toHaveAttribute("aria-label", /Mira/);
  expect(seen.at(-1)).toBeNull();
});

test("the selected container stays exact and a mismatched response stops updates", async ({ page, host }) => {
  const container = { id: CONTAINER_ID, name: "Room", path: "world/room", parentContainerID: WORLD_ID };
  host.setRoute("world", { body: fixtureWorld({ container }) });
  await openFresh(page, host, { query: { world: WORLD_ID, container: CONTAINER_ID } });
  await page.clock.install();
  host.setRoute("world", { body: town() });
  const read = page.waitForRequest((request) => new URL(request.url()).pathname === "/api/v1/world");
  await toggle(page, true);
  const url = new URL((await read).url());
  expect(url.searchParams.get("world")).toBe(WORLD_ID);
  expect(url.searchParams.get("container")).toBe(CONTAINER_ID);
  await expect(page.locator("#toast")).toContainText("Live map stopped");
  await expect(page.locator("#primaryAgents")).not.toContainText("Mira");
  await expect(page).toHaveURL(new RegExp(`container=${CONTAINER_ID}`));
  const stopped = requests(host);
  await page.clock.fastForward(10_000);
  expect(requests(host)).toBe(stopped);
});

test("no overlapping reads and an explicit stop discards the late result", async ({ page, host }) => {
  host.setRoute("world", { body: town() });
  await openFresh(page, host);
  await page.clock.install();
  let reads = 0;
  let release;
  const gate = new Promise((resolve) => { release = resolve; });
  await page.route("**/api/v1/world?*", async (route) => {
    reads += 1;
    await gate;
    await route.fulfill({ json: town(3) }).catch(() => {});
  });
  await toggle(page, true);
  await expect.poll(() => reads).toBe(1);
  await page.clock.fastForward(9_000);
  expect(reads).toBe(1);
  await toggle(page, false);
  release();
  await page.clock.fastForward(5_000);
  await expect(page.locator("#world-cell-1-0")).toHaveAttribute("aria-label", /Mira/);
  expect(reads).toBe(1);
});

test("reopening the root uses one read, restores the camera and leaves live map off", async ({ page, host }) => {
  host.setRoute("world", { body: town() });
  await openFresh(page, host);
  const map = page.locator("#worldViewport");
  await page.getByRole("button", { name: "Zoom in", exact: true }).click();
  await map.press("ArrowRight");
  await toggle(page, true);
  await expect.poll(() => requests(host)).toBe(2);
  const before = requests(host);
  await page.goto(host.url());
  await expect(page.locator("#zoomIndicator")).toHaveText("115%");
  await expect(map).toHaveAttribute("data-active-coordinate", "1,0");
  await page.locator("#viewTrigger").click();
  await expect(live(page)).toHaveAttribute("aria-checked", "false");
  expect(requests(host) - before).toBe(1);
});

test("an explicit room wins over saved root and reopens from the root URL", async ({ page, host }) => {
  const room = { id: CONTAINER_ID, name: "Room", path: "world/room", parentContainerID: WORLD_ID };
  const queries = [];
  await page.route("**/api/v1/world{,?*}", async (route) => {
    const query = new URL(route.request().url()).searchParams;
    queries.push(query.get("container"));
    await route.fulfill({ json: query.get("container") === CONTAINER_ID
      ? fixtureWorld({ container: room }) : town() });
  });
  await openFresh(page, host);
  await page.goto(host.url({ world: WORLD_ID, container: CONTAINER_ID }));
  await expect(page.locator("#humanViewButton")).toHaveAttribute("aria-label", /world\/room/);
  await page.getByRole("button", { name: "Zoom in", exact: true }).click();
  await page.goto(host.url());
  await expect(page.locator("#humanViewButton")).toHaveAttribute("aria-label", /world\/room/);
  await expect(page.locator("#zoomIndicator")).toHaveText("115%");
  await expect(page).toHaveURL(new RegExp(`container=${CONTAINER_ID}`));
  expect(queries).toEqual([null, CONTAINER_ID, null, CONTAINER_ID]);
});

test("a delayed first focus cannot cancel a second resident or steal its camera", async ({ page, host }) => {
  host.setRoute("world", { body: town() });
  await openFresh(page, host);
  let release;
  const gate = new Promise((resolve) => { release = resolve; });
  const seen = [];
  await page.route("**/api/v1/world?*", async (route) => {
    const id = new URL(route.request().url()).searchParams.get("focus");
    seen.push(id);
    if (id === AGENT_ALPHA_ID) await gate;
    const body = town(2, id === AGENT_ALPHA_ID);
    if (id === AGENT_BUILDER_ID) {
      body.focusedAgentID = id;
      body.primaryAgents[1].isFocused = true;
    }
    await route.fulfill({ json: body });
  });
  const mira = page.locator(`#primaryAgents [data-agent-id="${AGENT_ALPHA_ID}"]`);
  const theo = page.locator(`#primaryAgents [data-agent-id="${AGENT_BUILDER_ID}"]`);
  await mira.click();
  await expect.poll(() => seen.length).toBe(1);
  await theo.click();
  await expect(theo).toHaveAttribute("aria-pressed", "true");
  release();
  await expect.poll(() => seen.length).toBeGreaterThanOrEqual(3);
  expect(seen.slice(0, 3)).toEqual([AGENT_ALPHA_ID, AGENT_BUILDER_ID, AGENT_BUILDER_ID]);
  await expect(page).toHaveURL(new RegExp(`focus=${AGENT_BUILDER_ID}`));
  await expect(theo).toHaveAttribute("aria-pressed", "true");
});

test("the hidden tab stops reading and resumes with exactly one fresh projection", async ({ page, host }) => {
  host.setRoute("world", { body: town() });
  await openFresh(page, host);
  await page.clock.install();
  await toggle(page, true);
  await expect.poll(() => requests(host)).toBe(2);
  const hide = (hidden) => page.evaluate((value) => {
    Object.defineProperty(document, "hidden", { configurable: true, value });
    document.dispatchEvent(new Event("visibilitychange"));
  }, hidden);
  await hide(true);
  host.setRoute("world", { body: town(2) });
  await page.clock.fastForward(8_000);
  expect(requests(host)).toBe(2);
  await hide(false);
  await expect(page.locator("#world-cell-2-0")).toHaveAttribute("aria-label", /Mira/);
  expect(requests(host)).toBe(3);
});

test("following an agent stops polling while the Inventory is open", async ({ page, host }) => {
  host.setRoute("world", { body: town() });
  await openFresh(page, host);
  await page.clock.install();
  await toggle(page, true);
  await expect.poll(() => requests(host)).toBe(2);
  host.setRoute("world", { body: town(1, true) });
  const row = page.locator(`#primaryAgents [data-agent-id="${AGENT_ALPHA_ID}"]`);
  await row.click();
  await expect(row).toHaveAttribute("aria-pressed", "true");
  await selectWebView(page, "inventory");
  const stopped = requests(host);
  await page.clock.fastForward(10_000);
  // A round trip to the mock host gives any stray poll time to arrive.
  await page.request.get(host.url());
  expect(requests(host)).toBe(stopped);
  await page.locator('#primaryNavigation [data-view="world"]').click();
  host.setRoute("world", { body: town(2, true) });
  await page.clock.fastForward(3_000);
  await expect(page.locator("#world-cell-2-0")).toHaveAttribute("aria-label", /Mira/);
});
