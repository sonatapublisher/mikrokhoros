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

import { test, expect, selectWebView } from "./fixtures.mjs";
import {
  AGENT_ALPHA_ID, AGENT_BUILDER_ID, SOURCE_ID, WORLD_ID,
  fixtureAgent, fixtureAgentManagerSnapshot, fixtureInventorySnapshot, fixtureTemplatesSnapshot,
} from "./mock-web-host.mjs";

function windowAt(offset, total = 2) {
  return {
    offset, total, limit: 1,
    ...(offset > 0 ? { previousOffset: offset - 1 } : {}),
    ...(offset + 1 < total ? { nextOffset: offset + 1 } : {}),
  };
}

const atlas = fixtureAgent({ id: AGENT_ALPHA_ID, name: "Atlas" });
const lin = fixtureAgent({ id: AGENT_BUILDER_ID, name: "Lin Nguyen" });

function installProfiles(host) {
  const body = fixtureAgentManagerSnapshot({ agents: [atlas, lin] });
  for (const item of body.agents) item.hasProfile = true;
  host.setRoute("agents", { body });
  const fields = ["agent-id", "adapter", "model", "name", "endpoint"].map((id) => ({
    id, label: id, help: id === "model" ? "Model identifier for the selected adapter." : "",
    syntax: id === "agent-id" ? "positional" : `option --${id}`,
    cardinality: ["agent-id", "adapter"].includes(id) ? "required" : "optional",
    completion: id === "agent-id" ? "agentID" : "none", historyPolicy: "omit",
    choices: [], kind: "text", control: "textField",
  }));
  fields.push({
    id: "reasoning", label: "Reasoning effort", help: "Provider reasoning effort.",
    syntax: "option --reasoning", cardinality: "optional", completion: "choices",
    historyPolicy: "omit", choices: ["low", "high"], kind: "choice", control: "select",
  });
  host.setRoute("capabilities", { body: { capabilities: [{
    id: "agentProfileSet", command: "agent profile set", summary: "Update an agent.",
    view: "agentManager", section: "Profiles", scope: "assignmentDerived",
    mode: "form", enabled: true, fields, refreshTargets: ["agents"],
    successTestID: "profile-update", failureTestID: "profile-failure",
  }] } });
}

test("a catalog deep link, paging and multi-word search can reach a later agent", async ({ page, host }) => {
  const requests = [];
  await page.route("**/api/v1/agents*", async (route) => {
    const params = new URL(route.request().url()).searchParams;
    requests.push(Object.fromEntries(params));
    const searched = params.get("q") === "Lin Nguyen";
    const last = params.get("focus") === lin.id || params.get("offset") === "1";
    const body = fixtureAgentManagerSnapshot({ agents: [last || searched ? lin : atlas], count: 2 });
    body.page = searched ? windowAt(0, 1) : windowAt(last ? 1 : 0);
    await route.fulfill({ json: body });
  });
  await page.goto(host.url(`view=agentManager&agent=${lin.id}`));
  const workspace = page.locator("#workspaceContent");
  await expect(workspace.getByRole("heading", { name: lin.name })).toBeVisible();
  expect(requests[0]).toEqual({ focus: lin.id });
  await expect(page.locator(".catalog-range")).toHaveText("2–2 of 2");
  await page.getByRole("button", { name: "Previous agent manager" }).click();
  await expect(workspace.getByRole("heading", { name: atlas.name })).toBeVisible();
  await expect(page).toHaveURL(new RegExp(`agent=${atlas.id}`));
  await page.getByRole("button", { name: "Next agent manager" }).click();
  await expect(page).toHaveURL(new RegExp(`agent=${lin.id}`));
  await page.getByRole("button", { name: "Previous agent manager" }).click();
  await expect(workspace.getByRole("heading", { name: atlas.name })).toBeVisible();
  const search = page.getByRole("searchbox");
  await search.fill("Lin Nguyen");
  await expect(workspace.getByRole("heading", { name: lin.name })).toBeVisible();
  expect(requests.at(-1)).toEqual({ offset: "0", q: "Lin Nguyen" });
  await expect(page.locator(".catalog-pager")).toHaveCount(0);
  await search.clear();
  await expect(workspace.getByRole("heading", { name: atlas.name })).toBeVisible();
});

test("only the requested editor receives details and the selected agent is fixed", async ({ page, host }) => {
  installProfiles(host);
  const edits = [];
  await page.route("**/api/v1/agents?profile=*", async (route) => {
    const agentID = new URL(route.request().url()).searchParams.get("profile");
    edits.push(agentID);
    await route.fulfill({ json: { agentID, profileValues: { adapter: "openai", model: "mock-a", name: "Researcher" } } });
  });
  await page.goto(host.url("view=agentManager"));
  const open = page.getByRole("button", { name: "Edit profile" });
  await expect(open).toBeVisible();
  expect(edits).toEqual([]);
  await open.click();
  const form = page.locator("#operationDetail form");
  await expect(form.locator('[name="model"]')).toHaveValue("mock-a");
  await expect(form.locator('[name="agent-id"]')).toHaveAttribute("type", "hidden");
  await expect(form.locator('[name="agent-id"]')).toHaveValue(atlas.id);
  await expect(form.locator('[name="credential-env"], [name="working-directory"]')).toHaveCount(0);
  expect(edits).toEqual([atlas.id]);
  await page.getByRole("button", { name: "Cancel" }).click();
  await expect(form).toHaveCount(0);
});

test("a late profile cannot open on the next agent or replace another view", async ({ page, host }) => {
  installProfiles(host);
  let release;
  const pending = new Promise((resolve) => { release = resolve; });
  const requested = [];
  await page.route("**/api/v1/agents?profile=*", async (route) => {
    const agentID = new URL(route.request().url()).searchParams.get("profile");
    requested.push(agentID);
    if (agentID === atlas.id) await pending;
    await route.fulfill({ json: {
      agentID, profileValues: { adapter: "openai", model: agentID === atlas.id ? "late" : "second" },
    } });
  });
  await page.goto(host.url("view=agentManager"));
  await page.getByRole("button", { name: "Edit profile" }).click();
  await expect.poll(() => requested.slice()).toEqual([atlas.id]);
  await page.locator("#domainSidebarContent").getByRole("button", { name: lin.name }).click();
  await page.getByRole("button", { name: "Edit profile" }).click();
  await expect(page.locator('#operationDetail [name="model"]')).toHaveValue("second");
  release();
  await expect(page.locator('#operationDetail [name="agent-id"]')).toHaveValue(lin.id);
  await page.getByRole("button", { name: "Cancel" }).click();
  await selectWebView(page, "inventory");
  await expect(page.locator("#actionBackdrop")).toBeHidden();
});

test("the browser rejects mismatched editor targets and host-only data", async ({ page, host }) => {
  installProfiles(host);
  const answers = [
    { agentID: lin.id, profileValues: { model: "wrong agent" } },
    { agentID: atlas.id, profileValues: { "credential-env": "NEVER_PRESENT" } },
    { agentID: atlas.id, profileValues: { "working-directory": "/fixture" } },
  ];
  await page.route("**/api/v1/agents?profile=*", async (route) => {
    await route.fulfill({ json: answers.shift() });
  });
  await page.goto(host.url("view=agentManager"));
  const open = page.getByRole("button", { name: "Edit profile" });
  for (let remaining = 2; remaining >= 0; remaining -= 1) {
    await open.click();
    await expect.poll(() => answers.length).toBe(remaining);
    await expect(open).toBeEnabled();
    await expect(page.locator("#actionBackdrop")).toBeHidden();
  }
});

test("a source composition pages within one source while preserving parent identity", async ({ page, host }) => {
  await page.route("**/api/v1/inventory*", async (route) => {
    const params = new URL(route.request().url()).searchParams;
    const second = params.get("partOffset") === "1" && params.get("focus") === SOURCE_ID;
    const body = fixtureInventorySnapshot({ sources: [{ id: SOURCE_ID, name: "Station" }] });
    body.sources[0].partPage = windowAt(second ? 1 : 0);
    body.sources[0].composition = second
      ? [{ nodeKey: "reader", parentNodeKey: "root", kind: "owned", title: "Child reader", summary: "" }]
      : [{ nodeKey: "root", kind: "source", title: "Station root", summary: "" }];
    await route.fulfill({ json: body });
  });
  await page.goto(host.url(`view=inventory&source=${SOURCE_ID}`));
  await expect(page.getByText("Station root", { exact: true })).toBeVisible();
  await page.getByRole("button", { name: "Next objects" }).click();
  await expect(page.getByText("Child reader", { exact: true })).toBeVisible();
  await expect(page.locator(".inventory-composition-row")).toHaveCount(1);
  await page.getByRole("button", { name: "Previous objects" }).click();
  await expect(page.getByText("Station root", { exact: true })).toBeVisible();
});

test("template pages keep their full totals and the World picker browses separately", async ({ page, host }) => {
  await page.route("**/api/v1/templates*", async (route) => {
    const params = new URL(route.request().url()).searchParams;
    const second = params.get("offset") === "1" || params.get("focus")?.startsWith("second@");
    const body = fixtureTemplatesSnapshot({ templates: [{
      id: second ? "second" : "first", displayName: second ? "Second experiment" : "First experiment",
      placements: [{ componentKey: "module", id: "root", kind: "source", displayName: "Sensor" }],
    }] });
    body.count = 2;
    body.page = windowAt(second ? 1 : 0);
    body.templates[0].partPage = windowAt(0, 3);
    body.templates[0].componentCount = 2;
    await route.fulfill({ json: body });
  });
  await page.goto(host.url("view=templates"));
  await expect(page.locator("#workspaceContent")).toContainText("3 objects");
  await page.getByRole("button", { name: "Next templates" }).click();
  await expect(page.getByRole("heading", { name: "Second experiment" })).toBeVisible();
  await page.getByRole("button", { name: "Create World…", exact: true }).click();
  await page.locator("#worldTemplateChoiceTrigger").click();
  await page.getByRole("menuitem", { name: "Next template choices" }).click();
  await page.getByRole("menuitemradio", { name: /Second experiment/ }).click();
  await expect(page.locator("#worldTemplateChoiceValue")).toContainText("Second experiment");
  await page.locator("#worldCreateCancel").click();
  await expect(page.getByRole("heading", { name: "Second experiment" })).toBeVisible();
});

test("a malformed continuation stays local to its view and never enables paging", async ({ page, host }) => {
  const body = fixtureAgentManagerSnapshot({ agents: [atlas], count: 2 });
  body.page = { offset: 0, total: 2, nextOffset: 0, limit: 1 };
  host.setRoute("agents", { body });
  await page.goto(host.url("view=agentManager"));
  await expect(page.locator("#workspaceContent")).toContainText("Local Web response incompatible");
  await expect(page.locator(".catalog-pager")).toHaveCount(0);
  await selectWebView(page, "inventory");
  await expect(page.getByRole("heading", { name: "General" })).toBeVisible();
});

test("profile labels focus their fields, retain hints and reflow with the dialog", async ({ page, host }) => {
  installProfiles(host);
  await page.route("**/api/v1/agents?profile=*", async (route) => {
    const agentID = new URL(route.request().url()).searchParams.get("profile");
    await route.fulfill({ json: { agentID, profileValues: { adapter: "openai", model: "test" } } });
  });
  await page.setViewportSize({ width: 1200, height: 840 });
  await page.goto(host.url("view=agentManager"));
  await page.getByRole("button", { name: "Edit profile" }).click();
  const dialog = page.getByRole("dialog", { name: "Edit profile", exact: true });
  const adapter = dialog.getByLabel("adapter", { exact: true });
  const model = dialog.getByRole("textbox", { name: "model", exact: true });
  await expect(dialog).toBeVisible();
  await expect(adapter).toHaveValue("openai");
  await expect(model).toHaveAccessibleDescription("Model identifier for the selected adapter.");
  await dialog.locator("label").filter({ hasText: /^model$/i }).click();
  await expect(model).toBeFocused();
  const first = await adapter.boundingBox();
  const second = await model.boundingBox();
  expect(second.x).toBeGreaterThan(first.x + first.width);
  await page.setViewportSize({ width: 320, height: 680 });
  await expect.poll(async () => (await model.boundingBox()).y > (await adapter.boundingBox()).y).toBe(true);
  const locked = dialog.locator(".action-world-lock");
  const id = locked.locator("code");
  await expect(id).toHaveText(atlas.id);
  expect((await id.boundingBox()).y).toBeGreaterThan((await locked.locator("span").boundingBox()).y);
  expect(await id.evaluate((element) => element.scrollWidth <= element.clientWidth)).toBe(true);
  expect((await locked.boundingBox()).width).toBeLessThanOrEqual((await adapter.boundingBox()).width + 1);
  expect(await dialog.evaluate((element) => element.scrollWidth <= element.clientWidth + 1)).toBe(true);
  await model.press("Escape");
  await expect(dialog).toHaveCount(0);
  await expect(page.getByRole("button", { name: "Edit profile" })).toBeFocused();
});

test("profile choices expose their hint and retain keyboard focus on mobile", async ({ page, host }) => {
  installProfiles(host);
  await page.route("**/api/v1/agents?profile=*", async (route) => {
    const agentID = new URL(route.request().url()).searchParams.get("profile");
    await route.fulfill({ json: { agentID, profileValues: { adapter: "openai", reasoning: "low" } } });
  });
  await page.setViewportSize({ width: 320, height: 680 });
  await page.goto(host.url("view=agentManager"));
  await page.getByRole("button", { name: "Edit profile" }).click();
  const choice = page.getByRole("button", { name: "Choose Reasoning effort" });
  await expect(choice).toHaveAccessibleDescription("Provider reasoning effort.");
  await expect(choice).toHaveCSS("border-top-width", "1px");
  await choice.press("Enter");
  await page.getByRole("option", { name: /^high/i }).press("Enter");
  await expect(choice).toBeFocused();
  await expect(choice).toHaveText("high");
  await expect(page.locator("#operationDetail [name=reasoning]")).toHaveValue("high");
});

test("Add agent keeps its exact target while browsing a full page of unavailable identities", async ({ page, host }) => {
  const writes = [];
  await page.route("**/api/v1/world-agents*", async (route) => {
    if (route.request().method() === "POST") {
      writes.push(route.request().postDataJSON());
      const coordinate = { x: 0, y: 0 };
      await route.fulfill({ status: 201, json: {
        worldID: WORLD_ID, agentID: lin.id, name: lin.name, requested: coordinate, actual: coordinate, adapted: false,
      } });
      return;
    }
    const second = new URL(route.request().url()).searchParams.get("offset") === "256";
    const agents = second ? [{ id: lin.id, name: lin.name, visual: lin.visual, state: "available" }]
      : Array.from({ length: 256 }, (_, i) => ({
        id: (i + 1).toString(16).padStart(32, "0"), name: `Agent ${i}`, visual: atlas.visual, state: "assignedElsewhere",
      }));
    const window = second ? { offset: 256, previousOffset: 0 } : { offset: 0, nextOffset: 256 };
    await route.fulfill({ json: { worldID: WORLD_ID, agents, page: { ...window, limit: 256, total: 257 } } });
  });
  await page.goto(host.url());
  await page.locator("#addAgentButton").click();
  const trigger = page.locator("#agentChoiceTrigger");
  const add = page.locator("#agentAddSubmit");
  await expect(add).toBeDisabled();
  await trigger.click();
  const next = page.getByRole("menuitem", { name: "Next agent choices" });
  await expect(next).toBeInViewport();
  await next.press("Enter");
  const option = page.getByRole("menuitemradio", { name: /Lin Nguyen/ });
  await expect(option).toBeFocused();
  await expect(add).toBeDisabled();
  await option.press("Enter");
  await expect(trigger).toContainText(lin.name);
  await trigger.click();
  await page.getByRole("menuitem", { name: "Previous agent choices" }).click();
  await expect(next).toBeVisible();
  await next.press("Escape");
  await expect(trigger).toBeFocused();
  await expect(trigger).toContainText(lin.name);
  await expect(add).toBeVisible();
  await add.click();
  await expect(page.locator("#agentAddBackdrop")).toBeHidden();
  expect(writes).toEqual([{ worldID: WORLD_ID, agentID: lin.id, x: 0, y: 0, autoAdapt: false }]);
});

test("closing and reopening Add agent discards an outstanding reply for the same world", async ({ page, host }) => {
  let release;
  const pending = new Promise((resolve) => { release = resolve; });
  let count = 0;
  await page.route("**/api/v1/world-agents?*", async (route) => {
    const record = ++count === 1 ? atlas : lin;
    if (record === atlas) await pending;
    const { id, name, visual } = record;
    await route.fulfill({ json: { worldID: WORLD_ID, agents: [{ id, name, visual, state: "available" }] } });
  });
  await page.goto(host.url());
  const open = page.locator("#addAgentButton");
  await open.click();
  await expect.poll(() => count).toBe(1);
  await page.locator("#agentAddCancel").click();
  await open.click();
  await expect(page.locator("#agentChoiceValue")).toHaveText(lin.name);
  release();
  await page.locator("#agentChoiceTrigger").click();
  await expect(page.getByRole("menuitemradio", { name: /Lin Nguyen/ })).toBeVisible();
  await expect(page.locator("#agentChoiceValue")).toHaveText(lin.name);
});

test("Add object browses sources independently and sends only the explicitly selected identity", async ({ page, host }) => {
  const requests = [];
  await page.route("**/api/v1/world/cell", async (route) => {
    const body = route.request().postDataJSON();
    requests.push(body);
    const second = body.offset === 1;
    if (body.action === "add") {
      await route.fulfill({ status: 201, json: { state: "added", object_id: atlas.id } });
    } else {
      await route.fulfill({ json: {
        state: "source_options", world_id: WORLD_ID, page: windowAt(second ? 1 : 0),
        sources: second ? [{ id: SOURCE_ID, name: "General sensor", scope: "general" }]
          : [{ id: lin.id, name: "Local sensor", scope: "world", world_id: WORLD_ID }],
      } });
    }
  });
  await page.goto(host.url());
  await page.locator("#world-cell-2-0").click();
  await page.getByRole("menuitem", { name: /Add object/ }).click();
  const trigger = page.getByRole("button", { name: /Object source:/ });
  await expect(trigger).toContainText("Local sensor");
  await trigger.click();
  await page.getByRole("menuitem", { name: "Next source choices" }).click();
  const general = page.getByRole("menuitemradio", { name: /General sensor/ });
  await expect(general).toBeFocused();
  await expect(trigger).toContainText("Local sensor");
  await general.press("Escape");
  await expect(trigger).toBeFocused();
  await expect(trigger).toContainText("Local sensor");
  await trigger.click();
  await general.click();
  await expect(trigger).toContainText("General sensor");
  await page.getByRole("button", { name: "Continue", exact: true }).click();
  await expect(page.locator("#actionBackdrop")).toBeHidden();
  expect(requests).toEqual([
    { action: "source_options", world_id: WORLD_ID },
    { action: "source_options", world_id: WORLD_ID, offset: 1 },
    { action: "add", world_id: WORLD_ID, source_id: SOURCE_ID, x: 2, y: 0, auto_adapt: false },
  ]);
});
