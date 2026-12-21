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

import { test as base, expect } from "@playwright/test";

import { createMockWebHost } from "./mock-web-host.mjs";

export { expect };

export const test = base.extend({
  host: [async ({}, use) => {
    const host = await createMockWebHost();
    try {
      await use(host);
    } finally {
      await host.close();
    }
  }, { auto: true }],
});

export async function openFresh(page, host, { query = "" } = {}) {
  await page.goto(host.url(query));
  await expect(page.locator("#globalWebState")).toBeHidden();
  await expect(page.locator("#worldStatus")).toBeHidden();
}

export async function selectWebView(page, view) {
  if (view === "settings") {
    await page.locator("#settingsButton").click();
  } else {
    const primary = page.locator(`#primaryNavigation [data-view="${view}"]`);
    if (await primary.isVisible()) {
      await primary.click();
      await expect(primary).toHaveAttribute("aria-current", "page");
    } else {
      await page.locator("#appViewTrigger").click();
      await page.locator(`#appViewMenu [data-app-view="${view}"]`).click();
    }
  }
  await expect(page.locator("#workspaceTitle")).toHaveText({
    agentManager: "Agent Manager",
    inventory: "Inventory",
    templates: "Templates",
    settings: "Settings",
  }[view]);
}

export async function waitForRequestCount(host, path, count, method = "GET") {
  await expect.poll(
    () => host.requestCount(path, method),
    { timeout: 7_500, intervals: [25, 50, 100, 250] },
  ).toBe(count);
}
