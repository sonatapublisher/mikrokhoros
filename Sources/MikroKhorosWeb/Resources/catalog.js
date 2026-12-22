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

// Keep the catalog wire format, editor allowlist and request lifetimes
// independent of the DOM. A late response cannot complete a newer request.
export function startCatalogRequest(runtime, view) {
  runtime.domainRequests.get(view)?.abort();
  const controller = new AbortController();
  const generation = (runtime.domainGenerations.get(view) || 0) + 1;
  runtime.domainGenerations.set(view, generation);
  runtime.domainRequests.set(view, controller);
  const current = () => runtime.domainRequests.get(view) === controller
    && runtime.domainGenerations.get(view) === generation && !controller.signal.aborted;
  return {
    signal: controller.signal,
    generation,
    current,
    finish() { if (current()) runtime.domainRequests.delete(view); },
  };
}

export function cancelCatalogRequests(runtime, views) {
  for (const view of views) {
    runtime.domainRequests.get(view)?.abort();
    const generation = (runtime.domainGenerations.get(view) || 0) + 1;
    runtime.domainGenerations.set(view, generation);
    const previous = runtime.domainStatuses.get(view);
    if (previous?.loading) {
      runtime.domainStatuses.set(view, {
        ...previous, generation, loading: false,
        stale: Boolean(previous.snapshot || runtime.domainSnapshots.get(view)),
      });
    }
  }
  runtime.domainRequests.clear();
}

// Query strings use percent-encoded spaces. The native host decodes literal
// plus signs as data rather than application/x-www-form-urlencoded spaces.
export function catalogURL(path, { offset, focus, partOffset, query } = {}) {
  const params = new URLSearchParams();
  if (focus) {
    params.set("focus", focus);
    if (partOffset !== undefined) params.set("partOffset", String(partOffset));
  } else if (offset !== undefined) {
    params.set("offset", String(offset));
  }
  if (query) params.set("q", query);
  return params.size ? `${path}?${params.toString().replaceAll("+", "%20")}` : path;
}

const EDITABLE_PROFILE_FIELDS = new Set([
  "adapter", "model", "name", "endpoint", "temperature", "max-output-tokens", "reasoning", "service-tier",
]);

export function profileFields(value, agentID) {
  const invalid = () => { throw new Error("mikrokhoros Web returned an invalid agent profile."); };
  if (value?.agentID !== agentID || Object.keys(value).some((key) => !["agentID", "profileValues"].includes(key))) invalid();
  const fields = value.profileValues;
  if (!fields || typeof fields !== "object" || Array.isArray(fields)) invalid();
  for (const [key, item] of Object.entries(fields)) {
    if (!EDITABLE_PROFILE_FIELDS.has(key) || typeof item !== "string" || item.length > 2048 || item.includes("\0")) invalid();
    if (key === "endpoint") {
      let url;
      try { url = new URL(item); } catch { invalid(); }
      if (!["http:", "https:"].includes(url.protocol) || url.username || url.password || url.search || url.hash) invalid();
    }
  }
  return { ...fields, agentID };
}

function validPage(page, returned, maximum, overall = 1_000_000) {
  if (page == null) return true;
  const { limit, offset, total, nextOffset, previousOffset } = page;
  if (!Number.isSafeInteger(limit) || limit < 1 || limit > maximum
    || !Number.isSafeInteger(offset) || offset < 0
    || !Number.isSafeInteger(total) || total < 0 || total > overall
    || offset > Math.max(0, total - 1) || returned > Math.min(total - offset, limit)) return false;
  const next = offset + limit < total ? offset + limit : null;
  const previous = offset > 0 ? Math.max(0, offset - limit) : null;
  return (previousOffset ?? null) === previous && (nextOffset ?? null) === next;
}

// Large placement menus use the same bounded windows as the catalogs.
// Earlier single-page hosts omit the window entirely.
export function validChoicePage(page, count, offset) {
  if (count > 256 || (page == null && offset > 0)) return false;
  if (page == null) return true;
  return validPage(page, count, 256)
    && count === Math.min(page.limit, page.total - page.offset)
    && page.offset === (offset < page.total ? offset : Math.floor(Math.max(0, page.total - 1) / page.limit) * page.limit);
}

export function normalizedDomainSnapshot(view, value, { isExactID, isVisualIdentity, strictWebObject, strictWebString }) {
  if (!value || typeof value !== "object" || Array.isArray(value)) throw new Error("mikrokhoros Web returned an invalid view.");
  // `worlds` is additive to the Inventory wire shape. A browser can still
  // talk to an older local host while the new sidebar simply has no world
  // groups to display.
  if (view === "inventory" && !Array.isArray(value.worlds)) value = { ...value, worlds: [] };
  if (view === "inventory") {
    // Folder/package-era keys are accepted at the transport compatibility
    // boundary, but they are not part of the canonical Inventory UI model.
    // Strip them before storing the snapshot so no later renderer can
    // accidentally make the old hierarchy active again.
    const { folders: _folders, ...withoutFolders } = value;
    const sources = Array.isArray(value.sources)
      ? value.sources.map((source) => {
        if (!source || typeof source !== "object" || Array.isArray(source)) return source;
        const { folderID: _folderID, ...withoutFolderID } = source;
        return withoutFolderID;
      })
      : value.sources;
    const counts = value.counts && typeof value.counts === "object" && !Array.isArray(value.counts)
      ? { ...value.counts }
      : value.counts;
    if (counts && typeof counts === "object" && !Array.isArray(counts)) delete counts.folders;
    value = { ...withoutFolders, sources, counts };
  }
  const arrays = {
    agentManager: ["agents"],
    // Inventory navigation is scoped by General/World.  Older hosts may
    // still send `folders`; the compatibility decoder ignores that extra
    // implementation detail instead of requiring it from canonical hosts.
    inventory: ["sources", "worlds"],
    templates: ["templates"],
    settings: ["groups", "adapters"],
  };
  for (const key of arrays[view] || []) {
    if (!Array.isArray(value[key])) throw new Error("mikrokhoros Web returned an incomplete view.");
  }
  const boundedText = (candidate, maximum = 1024) => (
    typeof candidate === "string" && candidate.length <= maximum
  );
  const boundedString = (candidate, maximum = 1024) => (
    boundedText(candidate, maximum) && candidate.length > 0
  );
  const boundedArray = (candidate, item = boundedString, maximum = 512) => (
    Array.isArray(candidate) && candidate.length <= maximum && candidate.every(item)
  );
  const count = (candidate, maximum = 1_000_000) => (
    Number.isSafeInteger(candidate) && candidate >= 0 && candidate <= maximum
  );
  const identifier = (candidate) => isExactID(candidate);
  const optionalText = (candidate, maximum = 1024) => (
    candidate === undefined || candidate === null || boundedText(candidate, maximum)
  );
  const optionalIdentifier = (candidate) => (
    candidate === undefined || candidate === null || identifier(candidate)
  );
  const dateValue = (candidate) => boundedString(candidate, 128);
  const coordinate = (candidate) => (
    candidate
    && typeof candidate === "object"
    && !Array.isArray(candidate)
    && Number.isSafeInteger(candidate.x)
    && Number.isSafeInteger(candidate.y)
  );
  const visual = (candidate) => isVisualIdentity(candidate);
  const optionalVisual = (candidate) => candidate === undefined || candidate === null || visual(candidate);
  const validMap = (candidate, valueCheck, maximum = 512) => (
    candidate
    && typeof candidate === "object"
    && !Array.isArray(candidate)
    && Object.keys(candidate).length <= maximum
    && Object.entries(candidate).every(([key, entry]) => boundedString(key, 256) && valueCheck(entry, key))
  );
  const boundedJSON = (candidate, depth = 0, maximumString = 512) => {
    if (depth > 4) return false;
    if (candidate === null || typeof candidate === "boolean") return true;
    if (typeof candidate === "string") return boundedText(candidate, maximumString);
    if (typeof candidate === "number") return Number.isFinite(candidate);
    if (Array.isArray(candidate)) return candidate.length <= 64 && candidate.every((entry) => boundedJSON(entry, depth + 1, maximumString));
    if (typeof candidate === "object") {
      const keys = Object.keys(candidate);
      return keys.length <= 64 && keys.every((key) => boundedString(key, 128))
        && keys.every((key) => boundedJSON(candidate[key], depth + 1, maximumString));
    }
    return false;
  };

  const managementKinds = new Set(["text", "integer", "decimal", "boolean", "choice", "url", "path", "secret"]);
  const managementControls = new Set([
    "short_text", "long_text", "integer", "decimal", "toggle", "select",
    "autocomplete", "list", "navigation", "object_selector", "secret",
  ]);
  const managementScopes = new Set(["inventory", "world", "both"]);
  const managementSources = new Set(["summary", "configuration", "state"]);
  const validKindMap = (candidate, allowedKeys = null) => validMap(
    candidate,
    (entry, key) => (!allowedKeys || allowedKeys.has(key)) && managementKinds.has(entry),
    64,
  );
  const validManagementResultSchema = (schema, depth = 0) => {
    if (!schema || typeof schema !== "object" || Array.isArray(schema) || depth > 8) return false;
    const keys = Object.keys(schema);
    if (schema.type === "scalar") {
      return keys.sort().join(",") === "kind,type"
        && managementKinds.has(schema.kind)
        && schema.kind !== "secret";
    }
    if (schema.type === "array") {
      return keys.sort().join(",") === "element,type"
        && validManagementResultSchema(schema.element, depth + 1);
    }
    if (schema.type === "object") {
      if (keys.sort().join(",") !== "fields,type"
        || !schema.fields
        || typeof schema.fields !== "object"
        || Array.isArray(schema.fields)
        || Object.keys(schema.fields).length > 32) return false;
      return Object.entries(schema.fields).every(([key, value]) => (
        boundedString(key, 128) && validManagementResultSchema(value, depth + 1)
      ));
    }
    return false;
  };
  const validManagementField = (field) => {
    if (!field || typeof field !== "object" || Array.isArray(field)) return false;
    if (!boundedString(field.id, 128) || !boundedString(field.label, 256) || !boundedText(field.summary, 1024)) return false;
    if (!managementKinds.has(field.kind) || typeof field.required !== "boolean" || typeof field.deployable !== "boolean") return false;
    if (field.control !== undefined && field.control !== null
      && (!boundedString(field.control, 64) || !managementControls.has(field.control))) return false;
    if (field.valueShape !== undefined && field.valueShape !== null
      && !["scalar", "repeated"].includes(field.valueShape)) return false;
    if (field.optionSource !== undefined && field.optionSource !== null
      && !["static", "dynamic"].includes(field.optionSource)) return false;
    if (field.completion !== undefined && field.completion !== null) {
      const completion = field.completion;
      if (!completion || typeof completion !== "object" || Array.isArray(completion)
        || Object.keys(completion).some((key) => !["minimumCharacters", "maximumSuggestions", "caseSensitive"].includes(key))
        || !Number.isSafeInteger(completion.minimumCharacters)
        || completion.minimumCharacters < 0 || completion.minimumCharacters > 1_048_576
        || !Number.isSafeInteger(completion.maximumSuggestions)
        || completion.maximumSuggestions < 1 || completion.maximumSuggestions > 64
        || typeof completion.caseSensitive !== "boolean") return false;
    }
    if (!boundedArray(field.choices, (entry) => boundedString(entry, 256), 64)) return false;
    if (field.kind === "choice" && field.choices.length === 0 && field.optionSource !== "dynamic") return false;
    if (!(["choice", "select", "autocomplete"].includes(field.kind)
      || ["select", "autocomplete"].includes(field.control))
      && field.choices.length !== 0) return false;
    if (field.defaultValue !== undefined && field.defaultValue !== null) {
      if (!boundedJSON(field.defaultValue) || field.kind === "secret") return false;
    }
    if (field.currentValue !== undefined && field.currentValue !== null) {
      if (!boundedJSON(field.currentValue, 0, 256 * 1024) || field.kind === "secret") return false;
    }
    if (field.effectiveValue !== undefined && field.effectiveValue !== null) {
      if (!boundedJSON(field.effectiveValue, 0, 256 * 1024) || field.kind === "secret") return false;
    }
    if (field.valueSource !== undefined && field.valueSource !== null
      && !["stored", "inherited_from_general", "default", "redacted", "absent"].includes(field.valueSource)) return false;
    if (field.credentialSource !== undefined && field.credentialSource !== null
      && !["local", "general", "cleared", "absent"].includes(field.credentialSource)) return false;
    if (field.kind !== "secret" && field.credentialSource !== undefined && field.credentialSource !== null) return false;
    if (field.valueSource === "redacted"
      && (field.currentValue !== undefined && field.currentValue !== null
        || field.effectiveValue !== undefined && field.effectiveValue !== null)) return false;
    if (field.minimum !== undefined && field.minimum !== null && !Number.isFinite(field.minimum)) return false;
    if (field.maximum !== undefined && field.maximum !== null && !Number.isFinite(field.maximum)) return false;
    if (field.minimum !== undefined && field.minimum !== null && field.maximum !== undefined && field.maximum !== null
      && field.minimum > field.maximum) return false;
    if (field.minimumCharacters !== undefined && field.minimumCharacters !== null
      && (!Number.isSafeInteger(field.minimumCharacters) || field.minimumCharacters < 0)) return false;
    if (field.maximumCharacters !== undefined && field.maximumCharacters !== null
      && (!Number.isSafeInteger(field.maximumCharacters) || field.maximumCharacters < 0)) return false;
    if (field.minimumCharacters !== undefined && field.minimumCharacters !== null
      && field.maximumCharacters !== undefined && field.maximumCharacters !== null
      && field.minimumCharacters > field.maximumCharacters) return false;
    return true;
  };
  const validManagementAction = (action) => {
    if (!action || typeof action !== "object" || Array.isArray(action)) return false;
    if (!boundedString(action.id, 128) || !boundedText(action.summary, 1024)) return false;
    if (!boundedArray(action.parameters, (entry) => boundedString(entry, 128), 32)
      || new Set(action.parameters).size !== action.parameters.length) return false;
    const parameters = new Set(action.parameters);
    if (action.inputFields !== undefined && action.inputFields !== null) {
      if (!boundedArray(action.inputFields, validManagementField, 32)) return false;
      const inputFieldIDs = new Set();
      if (!action.inputFields.every((field) => parameters.has(field.id)
        && !inputFieldIDs.has(field.id)
        && (inputFieldIDs.add(field.id) || true))) return false;
    }
    if (!validKindMap(action.inputTypes, parameters)) return false;
    if (!validMap(action.inputDefaults, (entry, key) => parameters.has(key) && boundedJSON(entry), 32)) return false;
    if (!validMap(
      action.inputChoices,
      (entry, key) => parameters.has(key) && boundedArray(entry, (choice) => boundedString(choice, 256), 64),
      32,
    )) return false;
    if (typeof action.mutating !== "boolean" || !managementScopes.has(action.scope)) return false;
    if (!boundedArray(action.requiredCapabilityIDs, (entry) => boundedString(entry, 128), 32)) return false;
    if (action.usingOperationID !== undefined && action.usingOperationID !== null
      && !boundedString(action.usingOperationID, 128)) return false;
    if (!validKindMap(action.result)) return false;
    return true;
  };
  const validManagementView = (viewValue) => (
    viewValue
    && typeof viewValue === "object"
    && !Array.isArray(viewValue)
    && boundedString(viewValue.id, 128)
    && boundedText(viewValue.summary, 1024)
    && boundedString(viewValue.source, 64)
    && managementSources.has(viewValue.source)
    && managementScopes.has(viewValue.scope)
    && validKindMap(viewValue.result)
    && (viewValue.resultSchema === undefined || viewValue.resultSchema === null
      || validManagementResultSchema(viewValue.resultSchema))
  );
  const validManagementReport = (report) => (
    report
    && typeof report === "object"
    && !Array.isArray(report)
    && boundedString(report.type, 128)
    && boundedText(report.summary, 1024)
    && Number.isSafeInteger(report.maximumTitleCharacters)
    && report.maximumTitleCharacters > 0
    && report.maximumTitleCharacters <= 8_192
    && Number.isSafeInteger(report.maximumBodyCharacters)
    && report.maximumBodyCharacters > 0
    && report.maximumBodyCharacters <= 1_048_576
    && (report.maximumPayloadBytes === undefined || report.maximumPayloadBytes === null
      || (Number.isSafeInteger(report.maximumPayloadBytes) && report.maximumPayloadBytes > 0 && report.maximumPayloadBytes <= 1_048_576))
    && validKindMap(report.payload)
  );
  const validManagementContract = (management) => (
    management
    && typeof management === "object"
    && !Array.isArray(management)
    && boundedArray(management.fields, validManagementField)
    && boundedArray(management.actions, validManagementAction)
    && boundedArray(management.views, validManagementView)
    && boundedArray(
      management.notifications !== undefined ? management.notifications : management.reports,
      validManagementReport,
    )
    && !(management.notifications !== undefined && management.reports !== undefined)
  );
  const validInventoryComposition = (composition, page) => {
    // Full legacy graphs need one root and all parent edges locally.
    // For a page, a parent may live in a different, server-validated slice.
    if (composition == null) return page == null;
    if (!Array.isArray(composition) || composition.length > 256
      || !validPage(page, composition.length, 256)) return false;
    if (!composition.length) return page?.total === 0;
    const partial = Boolean(page && page.total > composition.length);
    const nodeIDs = new Set();
    let sourceCount = 0;
    for (const entry of composition) {
      if (!strictWebObject(entry)) return false;
      const allowed = new Set(["nodeKey", "title", "summary", "parentNodeKey", "kind"]);
      if (Object.keys(entry).some((key) => !allowed.has(key))) return false;
      if (!strictWebString(entry.nodeKey, 128)
        || !strictWebString(entry.title, 256)
        || !strictWebString(entry.summary, 1_024, { empty: true })
        || !["source", "owned"].includes(entry.kind)
        || (entry.parentNodeKey !== undefined && entry.parentNodeKey !== null
          && !strictWebString(entry.parentNodeKey, 128))
        || nodeIDs.has(entry.nodeKey)) return false;
      nodeIDs.add(entry.nodeKey);
      if (entry.kind === "source") {
        sourceCount += 1;
        if (entry.nodeKey !== "root"
          || (entry.parentNodeKey !== undefined && entry.parentNodeKey !== null)) return false;
      } else if (entry.parentNodeKey === undefined || entry.parentNodeKey === null) {
        return false;
      }
    }
    const needsRoot = !page?.offset;
    if (sourceCount !== Number(needsRoot) || nodeIDs.has("root") !== needsRoot) return false;
    return composition.every((entry) => (
      entry.kind === "source"
      || (partial || nodeIDs.has(entry.parentNodeKey))
      && entry.parentNodeKey !== entry.nodeKey
    ));
  };
  const validManagementSummary = (management) => (
    management
    && typeof management === "object"
    && !Array.isArray(management)
    && count(management.fieldCount, 512)
    && count(management.actionCount, 512)
    && count(management.viewCount, 512)
  );
  const validNotificationSummary = (notifications) => (
    notifications
    && typeof notifications === "object"
    && !Array.isArray(notifications)
    && count(notifications.unreadCount, 64)
    && typeof notifications.canRetry === "boolean"
  );
  const validPresence = (presence) => {
    if (presence === undefined || presence === null) return true;
    if (
      !presence
      || typeof presence !== "object"
      || Array.isArray(presence)
      || typeof presence.isActive !== "boolean"
      || !identifier(presence.worldID)
      || !optionalText(presence.worldName, 128)
      || !identifier(presence.containerID)
      || !coordinate(presence.coordinate)
      || !boundedArray(
        presence.equipment,
        (item) => item && typeof item === "object" && !Array.isArray(item)
          && identifier(item.id) && boundedString(item.name, 128) && visual(item.visual),
        4,
      )
      || !count(presence.equipmentCount, 4)
      || presence.equipmentCount < presence.equipment.length
      || !boundedArray(
        presence.lifecycle,
        (item) => item && typeof item === "object" && !Array.isArray(item)
          && boundedString(item.role, 64) && boundedString(item.label, 128)
          && identifier(item.id) && boundedString(item.name, 128) && visual(item.visual)
          && (item.subtitle === undefined || item.subtitle === null || boundedString(item.subtitle, 128)),
        16,
      )
      || !Array.isArray(presence.holdings)
      || presence.holdings.length !== 4
      || !presence.holdings.every((item) => (
        item && typeof item === "object" && !Array.isArray(item)
        && Number.isSafeInteger(item.slot) && item.slot >= 1 && item.slot <= 4
        && optionalIdentifier(item.objectID) && optionalText(item.name, 128) && optionalVisual(item.visual)
      ))
      || new Set(presence.holdings.map((item) => item.slot)).size !== 4
      || !optionalIdentifier(presence.primaryHoldingID)
      || !validNotificationSummary(presence.notifications)
    ) return false;
    return true;
  };

  if (view === "agentManager") {
    if (!value.agents.every((agent) => (
      agent
      && typeof agent === "object"
      && !Array.isArray(agent)
      && identifier(agent.id)
      && boundedString(agent.name, 128)
      && Number.isSafeInteger(agent.maximumActionsPerResponse)
      && agent.maximumActionsPerResponse >= 0
      && agent.maximumActionsPerResponse <= 1_000_000
      && typeof agent.hasProfile === "boolean"
      && visual(agent.visual)
      && validNotificationSummary(agent.notifications)
      && validPresence(agent.activePresence)
      && (agent.worldAssignment === undefined || agent.worldAssignment === null || (
        typeof agent.worldAssignment === "object"
        && !Array.isArray(agent.worldAssignment)
        && identifier(agent.worldAssignment.worldID)
        && dateValue(agent.worldAssignment.assignedAt)
        && optionalText(agent.worldAssignment.worldName, 128)
      ))
      && dateValue(agent.createdAt)
      && dateValue(agent.updatedAt)
    ))) throw new Error("mikrokhoros Web returned an invalid Agent Manager view.");
    if (!count(value.count) || value.count < value.agents.length) throw new Error("mikrokhoros Web returned an invalid Agent Manager count.");
  }
  if (view === "inventory") {
    if (!value.sources.every((source) => (
      source
      && typeof source === "object"
      && !Array.isArray(source)
      && identifier(source.id)
      && boundedString(source.name, 128)
      && Number.isSafeInteger(source.revision)
      && source.revision >= 0
      && boundedArray(source.configurationFieldIDs, (item) => boundedString(item, 128))
      && boundedArray(source.credentialFieldIDs, (item) => boundedString(item, 128))
      && boundedArray(source.requestedCapabilityIDs, (item) => boundedString(item, 256))
      && boundedArray(source.grantedCapabilityIDs, (item) => boundedString(item, 256))
      && source.readiness && typeof source.readiness === "object" && !Array.isArray(source.readiness)
      && typeof source.readiness.isReady === "boolean"
      && boundedArray(source.readiness.missingConfigurationFieldIDs, (item) => boundedString(item, 128))
      && boundedArray(source.readiness.missingCredentialFieldIDs, (item) => boundedString(item, 128))
      && boundedArray(source.readiness.missingCapabilityIDs, (item) => boundedString(item, 256))
      && validManagementContract(source.management)
      && validInventoryComposition(source.composition, source.partPage)
      && (source.scope === undefined || ["general", "world"].includes(source.scope))
      && (source.origin === undefined || ["general", "world_direct", "forked_from_general"].includes(source.origin))
      && optionalIdentifier(source.worldID)
      && optionalIdentifier(source.parentSourceID)
      && (source.inheritsFromGeneral === undefined || typeof source.inheritsFromGeneral === "boolean")
      && optionalIdentifier(source.worldBindingID)
      && (source.forkProvenance === undefined || source.forkProvenance === null || (
        typeof source.forkProvenance === "object" && !Array.isArray(source.forkProvenance)
        && identifier(source.forkProvenance.parentSourceID)
        && Number.isSafeInteger(source.forkProvenance.parentRevision)
        && source.forkProvenance.parentRevision >= 0
        && dateValue(source.forkProvenance.forkedAt)
      ))
      && (source.templateSource === undefined || source.templateSource === null || (
        typeof source.templateSource === "object" && !Array.isArray(source.templateSource)
        && boundedString(source.templateSource.templateID, 512)
        && boundedString(source.templateSource.templateVersion, 128)
        && boundedString(source.templateSource.componentKey, 512)
      ))
      && visual(source.visual)
      && dateValue(source.updatedAt)
    ))) throw new Error("mikrokhoros Web returned an invalid Inventory source.");
    if (!value.worlds.every((world) => (
      world && typeof world === "object" && !Array.isArray(world)
      && identifier(world.id) && boundedString(world.name, 256) && count(world.sourceCount)
    ))) throw new Error("mikrokhoros Web returned an invalid Inventory World group.");
    if (!value.counts || typeof value.counts !== "object" || Array.isArray(value.counts)
      || !count(value.counts.sources) || !count(value.counts.readySources)
      || value.counts.sources < value.sources.length) {
      throw new Error("mikrokhoros Web returned invalid Inventory counts.");
    }
  }
  if (view === "templates") {
    if (!value.templates.every((template) => (
      template && typeof template === "object" && !Array.isArray(template)
      && boundedString(template.id, 512)
      && boundedString(template.version, 128)
      && boundedString(template.displayName, 512)
      && boundedText(template.summary, 2048)
      && boundedString(template.contentHash, 512)
      // `trusted` was the original template projection flag.  Newer
      // projections may call the same user-facing distinction `isBuiltIn`
      // (or `builtIn`/`origin`) while retaining the rest of this shape.  The
      // renderer already normalizes all of those spellings through
      // templateIsBuiltIn; keep the transport validator equally compatible
      // instead of rejecting a valid canonical snapshot before rendering it.
      && (template.trusted === undefined || template.trusted === null || typeof template.trusted === "boolean")
      && (template.isBuiltIn === undefined || template.isBuiltIn === null || typeof template.isBuiltIn === "boolean")
      && (template.builtIn === undefined || template.builtIn === null || typeof template.builtIn === "boolean")
      && (template.origin === undefined || template.origin === null || boundedString(template.origin, 64))
      && (template.scope === undefined || template.scope === null || boundedString(template.scope, 64))
      && boundedArray(template.components, (item) => (
        item && typeof item === "object" && !Array.isArray(item)
        && boundedString(item.key, 512)
        && boundedString(item.inventoryName, 256)
        && coordinate(item.requestedCoordinate)
        && boundedArray(item.ownedObjectKeys, (entry) => boundedString(entry, 512))
      ))
      && (template.componentCount == null || count(template.componentCount))
      && validPage(template.partPage, template.placements?.length, 256)
      && boundedArray(template.placements, (item) => (
        item && typeof item === "object" && !Array.isArray(item)
        && boundedString(item.componentKey, 512)
        && boundedString(item.kind, 128)
        && boundedString(item.id, 512)
        && boundedString(item.displayName, 512)
        && optionalText(item.parentID, 512)
        && (item.requestedCoordinate === undefined || item.requestedCoordinate === null || coordinate(item.requestedCoordinate))
      ))
    ))) throw new Error("mikrokhoros Web returned an invalid Templates view.");
    if (!count(value.count)) throw new Error("mikrokhoros Web returned an invalid Templates count.");
  }
  if (view === "settings") {
    if (!value.groups.every((group) => (
      group && typeof group === "object" && !Array.isArray(group)
      && boundedString(group.id, 128) && boundedString(group.label, 256)
      && boundedArray(group.settings, (setting) => (
        setting && typeof setting === "object" && !Array.isArray(setting)
        && boundedString(setting.key, 256) && boundedString(setting.label, 256)
        && boundedText(setting.value, 2048)
      ))
    ))) throw new Error("mikrokhoros Web returned an invalid Settings group.");
    if (!value.adapters.every((adapter) => (
      adapter && typeof adapter === "object" && !Array.isArray(adapter)
      && boundedString(adapter.id, 256)
      && boundedString(adapter.label, 256)
      && typeof adapter.declared === "boolean"
      && typeof adapter.detected === "boolean"
      && (adapter.status == null || boundedString(adapter.status, 64))
      && (adapter.executable == null || boundedString(adapter.executable, 256))
      && (adapter.version == null || boundedText(adapter.version, 512))
      && (adapter.auth == null || boundedString(adapter.auth, 64))
      && (adapter.modelSource == null || boundedString(adapter.modelSource, 64))
      && (adapter.models == null || boundedArray(adapter.models, (model) => boundedString(model, 256)))
      && (adapter.reasoning == null || boundedArray(adapter.reasoning, (effort) => boundedString(effort, 64)))
      && (adapter.serviceTiers == null || boundedArray(adapter.serviceTiers, (tier) => boundedString(tier, 128)))
    ))) throw new Error("mikrokhoros Web returned an invalid Settings adapter.");
    if (!value.status || typeof value.status !== "object" || Array.isArray(value.status)
      || !["ready", "degraded", "unavailable"].includes(value.status.state)
      || typeof value.status.hasCurrentWorld !== "boolean") {
      throw new Error("mikrokhoros Web returned an invalid Settings status.");
    }
    if (!value.counts || typeof value.counts !== "object" || Array.isArray(value.counts)
      || !count(value.counts.worlds) || !count(value.counts.agents)
      || !count(value.counts.inventorySources)
      || !count(value.counts.templates)) {
      throw new Error("mikrokhoros Web returned invalid Settings counts.");
    }
    if (value.currentWorld !== undefined && value.currentWorld !== null && (
      typeof value.currentWorld !== "object" || Array.isArray(value.currentWorld)
      || !identifier(value.currentWorld.id) || !boundedString(value.currentWorld.name, 128)
    )) throw new Error("mikrokhoros Web returned an invalid current World.");
  }

  if (view !== "settings") {
    const records = view === "agentManager" ? value.agents : view === "templates" ? value.templates : value.sources;
    const total = view === "inventory" ? value.counts.sources : value.count;
    const maximum = { agentManager: 512, inventory: 1024, templates: 128 }[view];
    if (!validPage(value.page, records.length, maximum, total)) {
      throw new Error("mikrokhoros Web returned invalid catalog pagination.");
    }
    // A legacy host may include editor data in list rows. Never retain that
    // data, even when the rest of its snapshot is usable.
    if (view === "agentManager") {
      value = { ...value, agents: records.map(({ profileValues: _private, ...row }) => row) };
    }
  }

  const rawAvailability = value.availability;
  const availability = rawAvailability === undefined
    ? { state: "ready", issues: [] }
    : rawAvailability;
  if (
    !availability
    || typeof availability !== "object"
    || !["ready", "degraded"].includes(availability.state)
    || !Array.isArray(availability.issues)
    || availability.issues.length > 32
    || !availability.issues.every((issue) => (
      issue
      && typeof issue === "object"
      && boundedString(issue.code, 64)
      && boundedString(issue.scope, 64)
      && (issue.subjectID === null || issue.subjectID === undefined || boundedString(issue.subjectID, 128))
    ))
    || (availability.state === "ready" && availability.issues.length > 0)
  ) throw new Error("mikrokhoros Web returned invalid availability metadata.");
  return { ...value, availability };
}
