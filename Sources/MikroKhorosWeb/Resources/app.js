import {
  cancelCatalogRequests, catalogURL, normalizedDomainSnapshot, profileFields, startCatalogRequest,
  validChoicePage,
} from "./catalog.js";

const ID_PATTERN = /^[0-9a-f]{32}$/;
const PREFERENCES_KEY = "mikrokhoros.web.preferences.v1";
const WEB_RETRY_DELAYS_MS = Object.freeze([100, 400, 1000]);
const WEB_ERROR_CODES = new Set([
  "projection_unavailable",
  "product_busy",
  "capability_unavailable",
  "service_stopping",
  "contract_mismatch",
]);
const WEB_LIFECYCLE_STATES = Object.freeze({
  bootstrapping: "bootstrapping",
  ready: "ready",
  hostOffline: "hostOffline",
});
const RESPONSE_INVALID_ERROR_CODE = "responseInvalid";
const RESPONSE_INVALID_TITLE = "Local Web response incompatible";
const RESPONSE_INVALID_MESSAGE = "The local host returned data this page could not read. Reload; if it persists, restart khoros web.";
// Packages remain a compatibility route, but are no longer a human-facing
// primary destination.  Inventory is the user's object surface; package
// storage is an implementation detail behind it.
const PRIMARY_WEB_VIEWS = ["world", "agentManager", "inventory", "templates"];
const ROUTABLE_WEB_VIEWS = [...PRIMARY_WEB_VIEWS, "settings"];
const DOMAIN_VIEW_KEYS = Object.freeze([
  "agentManager",
  "inventory",
  "templates",
  "settings",
]);
const WEB_VIEW_META = {
  world: { label: "World", icon: "globe", description: "Inspect agents and objects in the selected world." },
  agentManager: { label: "Agent Manager", icon: "user-plus", description: "Create agents, edit their profiles and assign them to worlds." },
  inventory: { label: "Inventory", icon: "archive", description: "Configure object sources and install copies in your worlds." },
  templates: { label: "Templates", icon: "file-text", description: "Inspect a starting layout before creating or updating a world." },
  settings: { label: "Settings", icon: "gear-six", description: "Check the local host, agent defaults and runtime limits." },
};
const MAX_PINS_PER_WORLD = 12;
const FOLLOW_INTERVAL_MS = 1800;
const OBJECT_CLICK_DELAY_MS = 200;
const DRAG_THRESHOLD_PX = 6;
const MIN_ZOOM = 0.55;
const MAX_ZOOM = 1.9;
const MAX_CAMERA_COORDINATE = 1_000_000;
const CONSOLE_MIN_HEIGHT = 140;
const CONSOLE_MAX_HEIGHT = 520;
const CONSOLE_DEFAULT_HEIGHT = 140;
const SIDEBAR_MIN_WIDTH = 208;
const SIDEBAR_DEFAULT_WIDTH = 240;
const SIDEBAR_MAX_WIDTH = 352;
const SIDEBAR_MIN_MAIN_WIDTH = 480;
const SIDEBAR_KEYBOARD_STEP = 12;
const SIDEBAR_LARGE_KEYBOARD_STEP = 24;
const CONSOLE_COMPLETION_DELAY_MS = 120;
const CONSOLE_MAX_ENTRIES = 60;
const CONSOLE_MAX_QUEUE_DEPTH = 16;
// A hidden input backs each custom combobox. Keep its renderer update
// available to the generic prefill path so persisted values are visible in
// the trigger, not only in the submitted hidden value.
const WEB_COMBOBOX_UPDATERS = new WeakMap();
const SHAPES = [
  "shield",
  "square",
  "triangle",
  "pentagon",
  "hexagon",
  "seal",
  "star",
  "heart",
];
const COLORS = [
  "#246BFE",
  "#6C4DFF",
  "#A33CFF",
  "#D82D86",
  "#E54D42",
  "#E26400",
  "#9A6A00",
  "#5E7F00",
  "#009B65",
  "#00969B",
  "#007DB3",
  "#4A57D1",
];
const INTERFACE_SECTION_ORDER = ["fields", "actions", "views", "notifications"];

// Human-facing object labels are intentionally separate from runtime names.
// Runtime names/IDs remain lossless, while the small secondary line on a card
// follows the product's lowercase vocabulary (for example `Eye` / `eye`).
const OBJECT_ROLE_SUBTITLES = Object.freeze({
  eye: "eye",
  messager: "messenger",
  messenger: "messenger",
});

const elements = {
  appShell: document.querySelector("#appShell"),
  sidebar: document.querySelector(".sidebar"),
  worldMain: document.querySelector("#worldMain"),
  sidebarToggle: document.querySelector("#sidebarToggle"),
  sidebarBackdrop: document.querySelector("#sidebarBackdrop"),
  sidebarResizeHandle: document.querySelector("#sidebarResizeHandle"),
  primaryNavigation: document.querySelector("#primaryNavigation"),
  hostState: document.querySelector("#hostState"),
  spaceTitle: document.querySelector("#spaceTitle"),
  spaceObjects: document.querySelector("#spaceObjects"),
  mapSummary: document.querySelector("#mapSummary"),
  mapCoordinate: document.querySelector("#mapCoordinate"),
  mapActions: document.querySelectorAll("[data-map-action]"),
  appViewTrigger: document.querySelector("#appViewTrigger"),
  appViewMenu: document.querySelector("#appViewMenu"),
  worldTrigger: document.querySelector("#worldTrigger"),
  worldTriggerLabel: document.querySelector("#worldTriggerLabel"),
  worldMenu: document.querySelector("#worldMenu"),
  humanViewButton: document.querySelector("#humanViewButton"),
  primaryAgents: document.querySelector("#primaryAgents"),
  allAgentsAnchor: document.querySelector("#allAgentsAnchor"),
  allAgentsTrigger: document.querySelector("#allAgentsTrigger"),
  allAgentsLabel: document.querySelector("#allAgentsLabel"),
  addAgentButton: document.querySelector("#addAgentButton"),
  agentsEmpty: document.querySelector("#agentsEmpty"),
  inventoryShortcut: document.querySelector("#inventoryShortcut"),
  inventoryCount: document.querySelector("#inventoryCount"),
  pinnedObjects: document.querySelector("#pinnedObjects"),
  settingsButton: document.querySelector("#settingsButton"),
  helpButton: document.querySelector("#helpButton"),
  worldContextPicker: document.querySelector("#worldContextPicker"),
  sidebarScroll: document.querySelector("#sidebarScroll"),
  domainSidebar: document.querySelector("#domainSidebar"),
  domainSearch: document.querySelector("#domainSearch"),
  domainSidebarContent: document.querySelector("#domainSidebarContent"),
  domainSidebarAction: document.querySelector("#domainSidebarAction"),
  workspaceMain: document.querySelector("#workspaceMain"),
  workspaceEyebrow: document.querySelector("#workspaceEyebrow"),
  workspaceTitle: document.querySelector("#workspaceTitle"),
  workspaceDescription: document.querySelector("#workspaceDescription"),
  webCapabilityContextActions: document.querySelector("#webCapabilityContextActions"),
  workspaceRefresh: document.querySelector("#workspaceRefresh"),
  globalWebState: document.querySelector("#globalWebState"),
  workspaceScrollRegion: document.querySelector("#workspaceScrollRegion"),
  workspaceState: document.querySelector("#workspaceState"),
  workspaceContent: document.querySelector("#workspaceContent"),
  workspaceWelcome: document.querySelector("#workspaceWelcome"),
  workspaceWelcomeIcon: document.querySelector("#workspaceWelcomeIcon"),
  workspaceWelcomeTitle: document.querySelector("#workspaceWelcomeTitle"),
  workspaceWelcomeCopy: document.querySelector("#workspaceWelcomeCopy"),
  operationDetail: document.querySelector("#operationDetail"),
  actionBackdrop: document.querySelector("#actionBackdrop"),
  actionDialog: document.querySelector("#actionDialog"),
  actionDialogClose: document.querySelector("#actionDialogClose"),
  helpBackdrop: document.querySelector("#helpBackdrop"),
  helpDialog: document.querySelector("#helpDialog"),
  helpClose: document.querySelector("#helpClose"),
  helpSearch: document.querySelector("#helpSearch"),
  helpResults: document.querySelector("#helpResults"),
  helpEmpty: document.querySelector("#helpEmpty"),
  structuralPath: document.querySelector("#structuralPath"),
  containerBack: document.querySelector("#containerBack"),
  notificationTrigger: document.querySelector("#notificationTrigger"),
  notificationPopover: document.querySelector("#notificationPopover"),
  notificationCue: document.querySelector("#notificationCue"),
  notificationPreview: document.querySelector("#notificationPreview"),
  reportCount: document.querySelector("#reportCount"),
  reportList: document.querySelector("#reportList"),
  viewTrigger: document.querySelector("#viewTrigger"),
  viewMenu: document.querySelector("#viewMenu"),
  worldViewport: document.querySelector("#worldViewport"),
  worldLayer: document.querySelector("#worldLayer"),
  entityLayer: document.querySelector("#entityLayer"),
  cellQuickMenu: document.querySelector("#cellQuickMenu"),
  worldStatus: document.querySelector("#worldStatus"),
  zoomIndicator: document.querySelector("#zoomIndicator"),
  worldConsoleDock: document.querySelector("#worldConsoleDock"),
  worldConsolePanel: document.querySelector("#worldConsolePanel"),
  consoleResizeHandle: document.querySelector("#consoleResizeHandle"),
  consoleOutputTab: document.querySelector("#consoleOutputTab"),
  consoleAgentTab: document.querySelector("#consoleAgentTab"),
  consoleObjectTab: document.querySelector("#consoleObjectTab"),
  consoleOutputPanel: document.querySelector("#consoleOutputPanel"),
  consoleAgentPanel: document.querySelector("#consoleAgentPanel"),
  consoleObjectPanel: document.querySelector("#consoleObjectPanel"),
  consoleOutputLog: document.querySelector("#consoleOutputLog"),
  consoleOutputEmpty: document.querySelector("#consoleOutputEmpty"),
  consoleAgentContextMode: document.querySelector("#consoleAgentContextMode"),
  consoleAgentContextModeLabel: document.querySelector("#consoleAgentContextModeLabel"),
  consoleAgentKeptCoordinate: document.querySelector("#consoleAgentKeptCoordinate"),
  consoleAgentContent: document.querySelector("#consoleAgentContent"),
  consoleObjectContextMode: document.querySelector("#consoleObjectContextMode"),
  consoleObjectContextModeLabel: document.querySelector("#consoleObjectContextModeLabel"),
  consoleObjectKeptCoordinate: document.querySelector("#consoleObjectKeptCoordinate"),
  consoleObjectContent: document.querySelector("#consoleObjectContent"),
  commandSuggestions: document.querySelector("#commandSuggestions"),
  worldCommandForm: document.querySelector("#worldCommandForm"),
  worldCommandInput: document.querySelector("#worldCommandInput"),
  worldCommandSubmit: document.querySelector("#worldCommandSubmit"),
  commandHighlight: document.querySelector("#commandHighlight"),
  consoleMinimize: document.querySelector("#consoleMinimize"),
  worldCreateBackdrop: document.querySelector("#worldCreateBackdrop"),
  worldCreateDialog: document.querySelector("#worldCreateDialog"),
  worldCreateForm: document.querySelector("#worldCreateForm"),
  worldNameInput: document.querySelector("#worldNameInput"),
  worldTemplateChoiceTrigger: document.querySelector("#worldTemplateChoiceTrigger"),
  worldTemplateChoiceMenu: document.querySelector("#worldTemplateChoiceMenu"),
  worldTemplateChoiceValue: document.querySelector("#worldTemplateChoiceValue"),
  worldTemplateChoiceHint: document.querySelector("#worldTemplateChoiceHint"),
  worldCreateError: document.querySelector("#worldCreateError"),
  worldCreateCancel: document.querySelector("#worldCreateCancel"),
  worldCreateSubmit: document.querySelector("#worldCreateSubmit"),
  worldCreateSubmitLabel: document.querySelector("#worldCreateSubmitLabel"),
  templateCreateBackdrop: document.querySelector("#templateCreateBackdrop"),
  templateCreateDialog: document.querySelector("#templateCreateDialog"),
  templateCreateForm: document.querySelector("#templateCreateForm"),
  templateCreateWorldTrigger: document.querySelector("#templateCreateWorldTrigger"),
  templateCreateWorldMenu: document.querySelector("#templateCreateWorldMenu"),
  templateCreateWorldValue: document.querySelector("#templateCreateWorldValue"),
  templateCreateWorldHint: document.querySelector("#templateCreateWorldHint"),
  templateCreateID: document.querySelector("#templateCreateID"),
  templateCreateVersion: document.querySelector("#templateCreateVersion"),
  templateCreateName: document.querySelector("#templateCreateName"),
  templateCreateSummary: document.querySelector("#templateCreateSummary"),
  templateCreatePreviewButton: document.querySelector("#templateCreatePreviewButton"),
  templateCreateSubmit: document.querySelector("#templateCreateSubmit"),
  templateCreateSubmitLabel: document.querySelector("#templateCreateSubmitLabel"),
  templateCreateCancel: document.querySelector("#templateCreateCancel"),
  templateCreateError: document.querySelector("#templateCreateError"),
  templateCreatePreviewPanel: document.querySelector("#templateCreatePreviewPanel"),
  templateCreatePreviewState: document.querySelector("#templateCreatePreviewState"),
  templateCreateCounts: document.querySelector("#templateCreateCounts"),
  templateCreateExclusions: document.querySelector("#templateCreateExclusions"),
  templateCreateIssues: document.querySelector("#templateCreateIssues"),
  agentAddBackdrop: document.querySelector("#agentAddBackdrop"),
  agentAddDialog: document.querySelector("#agentAddDialog"),
  agentAddForm: document.querySelector("#agentAddForm"),
  agentChoiceTrigger: document.querySelector("#agentChoiceTrigger"),
  agentChoiceMenu: document.querySelector("#agentChoiceMenu"),
  agentChoiceSymbol: document.querySelector("#agentChoiceSymbol"),
  agentChoiceValue: document.querySelector("#agentChoiceValue"),
  agentChoiceHint: document.querySelector("#agentChoiceHint"),
  agentCoordinateX: document.querySelector("#agentCoordinateX"),
  agentCoordinateY: document.querySelector("#agentCoordinateY"),
  agentAutoAdapt: document.querySelector("#agentAutoAdapt"),
  agentAddError: document.querySelector("#agentAddError"),
  agentAddCancel: document.querySelector("#agentAddCancel"),
  agentAddSubmit: document.querySelector("#agentAddSubmit"),
  agentAddSubmitLabel: document.querySelector("#agentAddSubmitLabel"),
  inspectorBackdrop: document.querySelector("#inspectorBackdrop"),
  objectInspector: document.querySelector("#objectInspector"),
  inspectorTitle: document.querySelector("#inspectorTitle"),
  inspectorType: document.querySelector("#inspectorType"),
  inspectorSymbol: document.querySelector("#inspectorSymbol"),
  inspectorIdentity: document.querySelector("#inspectorIdentity"),
  inspectorNav: document.querySelector("#inspectorNav"),
  inspectorContent: document.querySelector("#inspectorContent"),
  openContainerButton: document.querySelector("#openContainerButton"),
  pinObjectButton: document.querySelector("#pinObjectButton"),
  pinObjectLabel: document.querySelector("#pinObjectLabel"),
  inspectorClose: document.querySelector("#inspectorClose"),
  toast: document.querySelector("#toast"),
  liveRegion: document.querySelector("#liveRegion"),
};

const state = {
  snapshot: null,
  worldObjectIndexPage: null,
  worldObjectIndexLoading: false,
  worldObjectIndexSequence: 0,
  selectedObject: null,
  objectPresentationGeneration: 0,
  objectPresentationValues: {},
  objectPresentationSelections: new Map(),
  cameraX: 0,
  cameraY: 0,
  zoom: 1,
  labels: true,
  following: false,
  followedAgentID: null,
  followGeneration: 0,
  followTimer: null,
  followRequest: null,
  pendingObjectActivation: null,
  pointerGesture: null,
  consumeNextEmptyCellActivation: false,
  emptyCellDismissalClearTimer: null,
  suppressNextMapClick: false,
  suppressClearTimer: null,
  keyboardCell: { x: 0, y: 0 },
  activeSurface: null,
  loadingSequence: 0,
  inspectorReturnFocus: null,
  toastTimer: null,
  productDataResetTimer: null,
  productDataResetSequence: 0,
  // The host-issued reset token exists only while the second confirmation is
  // visible.  Closing the dialog must explicitly cancel that challenge so a
  // half-confirmed destructive operation is never left staged on the host.
  productDataResetToken: null,
  inventoryScopeMoveTimer: null,
  inventoryScopeMoveSequence: 0,
  inventoryScopeMoveToken: null,
  worldCellMutationTimer: null,
  worldCellMutationSequence: 0,
  worldCellMutationToken: null,
  agentOrderByWorld: new Map(),
  expandedAgentWorlds: new Set(),
  knownWorlds: [],
  currentWorldID: null,
  worldCreateReturnFocus: null,
  worldCreateInFlight: false,
  worldCreateTemplateID: "default-khoros",
  worldCreateTemplateSelection: null,
  worldObjectMutationInFlight: false,
  templateCreateReturnFocus: null,
  templateCreateInFlight: false,
  templateCreateRequest: null,
  templateCreatePreview: null,
  templateCreatePreviewSignature: null,
  templateCreateWorldID: null,
  agentAddReturnFocus: null,
  agentAddInFlight: false,
  agentAddLoading: false,
  agentAddWorldID: null,
  agentAddOptions: [],
  agentAddSelection: null,
  agentAddPage: null,
  agentAddRequest: null,
  agentAddAutoAdapt: false,
  consoleTab: "output",
  consoleMinimized: false,
  consoleHeight: CONSOLE_DEFAULT_HEIGHT,
  consoleResizeGesture: null,
  sidebarPreferredWidth: SIDEBAR_DEFAULT_WIDTH,
  sidebarResizeGesture: null,
  consoleHover: null,
  consoleLiveCoordinate: null,
  consoleLastCoordinate: null,
  consoleContextFrozen: false,
  consoleContextWorldID: null,
  consoleContextContainerID: null,
  // Agent and Object context panes keep their own follow/keep state.  The
  // pointer location is shared as an input, but changing tabs never silently
  // changes the other pane's selected detail.
  consoleContexts: {
    agent: { hover: null, liveCoordinate: null, lastCoordinate: null, frozen: false },
    object: { hover: null, liveCoordinate: null, lastCoordinate: null, frozen: false },
  },
  consoleSuggestions: [],
  consoleSuggestionIndex: -1,
  consoleCompletionSequence: 0,
  consoleCompletionTimer: null,
  consoleQueue: [],
  consoleRunning: false,
  webView: "world",
  webLifecycle: WEB_LIFECYCLE_STATES.bootstrapping,
  webLifecycleGeneration: 0,
  webLifecycleRequestID: null,
  domainSnapshots: new Map(),
  domainSelections: {},
  domainStatuses: new Map(),
  domainRequests: new Map(),
  domainGenerations: new Map(),
  capabilities: [],
  capabilitiesLoaded: false,
  capabilitiesError: null,
  capabilitiesErrorCode: null,
  capabilitiesErrorRequestID: null,
  capabilitiesGeneration: 0,
  capabilitiesRequest: null,
  selectedOperationID: null,
  webRequest: null,
  webCombobox: null,
  webAutocomplete: null,
  streamController: null,
  controllerTranscript: [],
  actionWorldLock: null,
  helpReturnFocus: null,
  privateRevealed: false,
  workspaceScrollPositions: new Map(),
  domainSidebarScrollPositions: new Map(),
  activeWorkspaceScrollKey: null,
};

function node(tag, className, text) {
  const value = document.createElement(tag);
  if (className) value.className = className;
  if (text !== undefined && text !== null) value.textContent = String(text);
  return value;
}

function setupPrimaryNavigation() {
  for (const view of PRIMARY_WEB_VIEWS) {
    const meta = WEB_VIEW_META[view];
    const link = node("button", "primary-view");
    link.type = "button";
    link.dataset.view = view;
    link.append(icon(meta.icon, "control-icon"), node("span", "", meta.label));
    link.setAttribute("aria-current", state.webView === view ? "page" : "false");
    link.addEventListener("click", () => {
      if (state.webView !== view) switchWebView(view);
    });
    elements.primaryNavigation.append(link);

    const option = node("button", "menu-row");
    option.type = "button";
    option.dataset.appView = view;
    option.setAttribute("role", "menuitemradio");
    option.setAttribute("aria-checked", state.webView === view ? "true" : "false");
    option.classList.toggle("is-selected", state.webView === view);
    const check = icon("check", "menu-check");
    check.hidden = state.webView !== view;
    option.append(icon(meta.icon, "menu-icon"), node("span", "", meta.label), check);
    elements.appViewMenu.append(option);
  }
}

function formatKey(value) {
  return String(value)
    .replace(/[_-]+/g, " ")
    .replace(/([a-z0-9])([A-Z])/g, "$1 $2")
    .replace(/^./, (letter) => letter.toUpperCase());
}

function objectSubtitle(item) {
  const explicit = item?.subtitle;
  if (typeof explicit === "string" && explicit.trim()) return explicit.trim().toLocaleLowerCase();
  const role = String(item?.role || item?.type || item?.name || "object")
    .replace(/\.object$/i, "")
    .trim()
    .toLocaleLowerCase();
  return OBJECT_ROLE_SUBTITLES[role] || role || "object";
}

function humanObjectType(value) {
  return String(value || "object").toLocaleLowerCase() === "messager.object"
    ? "messenger.object"
    : String(value || "object");
}

function humanObjectName(item) {
  const raw = String(item?.name || "").trim();
  const type = humanObjectType(item?.type).toLocaleLowerCase();
  if (type === "messenger.object") return "Messenger";
  const role = objectSubtitle(item);
  if (raw && raw.toLocaleLowerCase() !== role.toLocaleLowerCase()) return raw;
  return formatKey(role || raw || "object");
}

function humanTemplateObjectLabel(value) {
  const raw = String(value || "").trim();
  if (!raw) return "Object";
  return /[A-Z]/.test(raw) ? raw : formatKey(raw);
}

function safeIndex(value, count) {
  const numeric = Number(value);
  if (!Number.isFinite(numeric)) return 0;
  return Math.abs(Math.trunc(numeric)) % count;
}

function visualFor(value) {
  const shapeIndex = safeIndex(value?.shapeIndex, SHAPES.length);
  const colorIndex = safeIndex(value?.colorIndex, COLORS.length);
  return {
    color: COLORS[colorIndex],
    shape: SHAPES[shapeIndex],
  };
}

function applySymbol(element, identity) {
  const visual = visualFor(identity);
  element.style.setProperty("--entity-color", visual.color);
  element.style.setProperty("--entity-mask", `url("/identity-shapes/${visual.shape}.svg")`);
}

function contrastColor(hex) {
  const red = Number.parseInt(hex.slice(1, 3), 16);
  const green = Number.parseInt(hex.slice(3, 5), 16);
  const blue = Number.parseInt(hex.slice(5, 7), 16);
  const luminance = (0.2126 * red + 0.7152 * green + 0.0722 * blue) / 255;
  return luminance > 0.56 ? "#151515" : "#FFFFFF";
}

function isExactID(value) {
  return typeof value === "string" && ID_PATTERN.test(value);
}

function getCoordinates(entity) {
  const coordinate = entity?.coordinate;
  if (!coordinate) return null;
  const x = Number(coordinate.x);
  const y = Number(coordinate.y);
  if (!Number.isSafeInteger(x) || !Number.isSafeInteger(y)) return null;
  return { x, y };
}

function preferences() {
  try {
    const parsed = JSON.parse(window.localStorage.getItem(PREFERENCES_KEY) || "{}");
    const pins = parsed && typeof parsed.pins === "object" ? parsed.pins : {};
    const reports = parsed && typeof parsed.reports === "object" ? parsed.reports : {};
    const views = parsed && typeof parsed.views === "object" ? parsed.views : {};
    const inspector = parsed && typeof parsed.inspector === "object" ? parsed.inspector : {};
    const rawSidebar = parsed && typeof parsed.sidebar === "object" ? parsed.sidebar : {};
    const sidebarWidth = Number(rawSidebar.width);
    const sidebar = Number.isFinite(sidebarWidth)
      && sidebarWidth >= SIDEBAR_MIN_WIDTH
      && sidebarWidth <= SIDEBAR_MAX_WIDTH
      ? { width: Math.round(sidebarWidth) }
      : {};
    return { pins, reports, views, inspector, sidebar };
  } catch {
    return { pins: {}, reports: {}, views: {}, inspector: {}, sidebar: {} };
  }
}

function savePreferences(next) {
  try {
    window.localStorage.setItem(PREFERENCES_KEY, JSON.stringify(next));
  } catch {
    showToast("This browser could not save presentation preferences.");
  }
}

function worldUsingObjects(snapshot = state.snapshot) {
  return Array.isArray(snapshot?.usingObjects) ? snapshot.usingObjects : [];
}

function worldUsingObjectIDs(snapshot = state.snapshot) {
  return new Set(worldUsingObjects(snapshot).map((object) => object?.id).filter(isExactID));
}

function isWorldUsingObjectID(objectID, snapshot = state.snapshot) {
  return isExactID(objectID) && worldUsingObjectIDs(snapshot).has(objectID);
}

function worldSelectableObjects(snapshot = state.snapshot) {
  // `objectIndex` is the authoritative exact-object registry. It includes
  // placed, nested, held, and fixed attachment records; root-only
  // `usingObjects` is only a compatibility fallback for old hosts that have
  // not shipped the index yet.
  const hasCanonicalIndex = Array.isArray(snapshot?.objectIndex);
  const sources = hasCanonicalIndex
    ? snapshot.objectIndex
    : Array.isArray(snapshot?.selectableObjects)
      ? snapshot.selectableObjects
      : [
        ...(Array.isArray(snapshot?.usingObjects) ? snapshot.usingObjects : []),
        ...(Array.isArray(snapshot?.objects) ? snapshot.objects : []),
      ];
  const byID = new Map();
  for (const object of sources) {
    if (!isExactID(object?.id) || byID.has(object.id)) continue;
    byID.set(object.id, object);
  }
  return Array.from(byID.values());
}

function worldSelectableObjectIDs(snapshot = state.snapshot) {
  return new Set(worldSelectableObjects(snapshot).map((object) => object.id));
}

function isWorldSelectableObjectID(objectID, snapshot = state.snapshot) {
  return isExactID(objectID) && worldSelectableObjectIDs(snapshot).has(objectID);
}

function isObjectPinEligible(object, snapshot = state.snapshot) {
  if (!isExactID(object?.id) || object?.pinEligible === false) return false;
  const hasCanonicalIndex = Array.isArray(snapshot?.objectIndex)
    || Array.isArray(snapshot?.selectableObjects);
  if (object?.pinEligible === true) return true;
  if (hasCanonicalIndex) return isWorldSelectableObjectID(object.id, snapshot);
  // An old host has no canonical index, so retain the former using/map
  // fallback and allow an exact object response to remain pinnable.
  return isWorldSelectableObjectID(object.id, snapshot);
}

function isFixedBackpackAttachment(object) {
  if (!object || typeof object !== "object") return false;
  // New hosts provide an exact lifecycle authority bit. A protected facility
  // can also have canMove/canDelete=false, which must never make it look like
  // an agent Backpack. Only use the bounded legacy identity fallback when the
  // authority field is absent.
  if (object.fixedAttachment === true) return true;
  if (object.fixedAttachment === false) return false;
  const role = String(object.role || object.attachmentRole || "").toLocaleLowerCase();
  const type = String(object.type || "").toLocaleLowerCase();
  const name = String(object.name || "").toLocaleLowerCase();
  const path = String(object.path || "").toLocaleLowerCase();
  return role === "backpack"
    || type.includes("backpack.object")
    || (name === "backpack" && (path.includes("backpack") || path.includes("agent") || path.includes("holding")));
}

function pinnedIDs(worldID, snapshot = state.snapshot) {
  if (!isExactID(worldID)) return [];
  const stored = preferences().pins[worldID];
  if (!Array.isArray(stored)) return [];
  return Array.from(new Set(stored.filter(isExactID)))
    .slice(0, MAX_PINS_PER_WORLD);
}

function setPinned(worldID, objectID, pinned, snapshot = state.snapshot, object = null) {
  if (!isExactID(worldID) || !isExactID(objectID)) return;
  // Pins are exact-object navigation affordances. The canonical object index
  // includes placed, nested, held, and dropped objects; `usingObjects` and
  // `objects` remain compatibility fallbacks for older hosts.
  if (pinned && !isWorldSelectableObjectID(objectID, snapshot)
    && object?.pinEligible !== true) return;
  const next = preferences();
  const values = pinnedIDs(worldID, snapshot).filter((value) => value !== objectID);
  if (pinned) values.unshift(objectID);
  next.pins[worldID] = values.slice(0, MAX_PINS_PER_WORLD);
  savePreferences(next);
}

function reportSeen(worldID) {
  if (!isExactID(worldID)) return null;
  const value = preferences().reports[worldID];
  return isExactID(value) ? value : null;
}

function markLatestReportSeen() {
  const snapshot = state.snapshot;
  const report = worldNotifications(snapshot)[0] || null;
  markReportSeen(report);
}

function worldNotifications(snapshot = state.snapshot) {
  return Array.isArray(snapshot?.notifications)
    ? snapshot.notifications
    : (Array.isArray(snapshot?.reports) ? snapshot.reports : []);
}

function markReportSeen(report) {
  const worldID = report?.worldID || state.snapshot?.selectedWorldID;
  if (!isExactID(worldID) || !isExactID(report?.id)) return;
  const next = preferences();
  next.reports[worldID] = report.id;
  savePreferences(next);
  elements.notificationCue.hidden = true;
}

function finiteCoordinate(value, fallback = 0) {
  const numeric = Number(value);
  if (!Number.isFinite(numeric)) return fallback;
  return Math.max(-MAX_CAMERA_COORDINATE, Math.min(MAX_CAMERA_COORDINATE, numeric));
}

function storedHumanView(worldID) {
  if (!isExactID(worldID)) return null;
  const raw = preferences().views[worldID];
  if (!raw || typeof raw !== "object") return null;
  const zoom = Number(raw.zoom);
  const cell = raw.keyboardCell ?? raw.keyboard;
  const keyboard = cell && typeof cell === "object" ? cell : {};
  return {
    containerID: isExactID(raw.containerID) ? raw.containerID : worldID,
    cameraX: finiteCoordinate(raw.cameraX),
    cameraY: finiteCoordinate(raw.cameraY),
    zoom: Number.isFinite(zoom) ? Math.max(MIN_ZOOM, Math.min(MAX_ZOOM, zoom)) : 1,
    keyboardCell: {
      x: Math.round(finiteCoordinate(keyboard.x)),
      y: Math.round(finiteCoordinate(keyboard.y)),
    },
  };
}

function currentHumanView() {
  const worldID = state.snapshot?.selectedWorldID;
  const containerID = state.snapshot?.container?.id;
  if (!isExactID(worldID) || !isExactID(containerID)) return null;
  return {
    containerID,
    cameraX: finiteCoordinate(state.cameraX),
    cameraY: finiteCoordinate(state.cameraY),
    zoom: Math.max(MIN_ZOOM, Math.min(MAX_ZOOM, Number(state.zoom) || 1)),
    keyboardCell: {
      x: Math.round(finiteCoordinate(state.keyboardCell?.x)),
      y: Math.round(finiteCoordinate(state.keyboardCell?.y)),
    },
  };
}

function saveHumanView() {
  if (state.following) return;
  const worldID = state.snapshot?.selectedWorldID;
  const view = currentHumanView();
  if (!isExactID(worldID) || !view) return;
  const next = preferences();
  next.views[worldID] = view;
  savePreferences(next);
  renderHumanView();
}

function saveStoredHumanView(worldID, view) {
  if (!isExactID(worldID) || !view) return;
  const next = preferences();
  next.views[worldID] = view;
  savePreferences(next);
}

function rememberedInspectorPage(worldID, objectID) {
  if (!isExactID(worldID) || !isExactID(objectID)) return null;
  const page = preferences().inspector?.[worldID]?.[objectID];
  return typeof page === "string" && page.length <= 128 ? page : null;
}

function rememberInspectorPage(worldID, objectID, pageID) {
  if (!isExactID(worldID) || !isExactID(objectID) || typeof pageID !== "string") return;
  const next = preferences();
  if (!next.inspector[worldID] || typeof next.inspector[worldID] !== "object") {
    next.inspector[worldID] = {};
  }
  next.inspector[worldID][objectID] = pageID.slice(0, 128);
  savePreferences(next);
}

function showToast(message) {
  window.clearTimeout(state.toastTimer);
  elements.toast.textContent = message;
  elements.toast.hidden = false;
  state.toastTimer = window.setTimeout(() => {
    elements.toast.hidden = true;
  }, 3200);
}

function announce(message) {
  elements.liveRegion.textContent = "";
  window.setTimeout(() => {
    elements.liveRegion.textContent = message;
  }, 20);
}

function consoleMaximumHeight() {
  const mainHeight = elements.worldMain.getBoundingClientRect().height || window.innerHeight;
  return Math.max(
    CONSOLE_MIN_HEIGHT,
    Math.min(CONSOLE_MAX_HEIGHT, Math.floor(mainHeight * 0.52)),
  );
}

function setConsoleHeight(value) {
  const next = Math.round(Math.max(CONSOLE_MIN_HEIGHT, Math.min(consoleMaximumHeight(), value)));
  state.consoleHeight = next;
  elements.worldConsoleDock.style.setProperty("--console-panel-height", `${next}px`);
  elements.consoleResizeHandle.setAttribute("aria-valuemax", String(consoleMaximumHeight()));
  elements.consoleResizeHandle.setAttribute("aria-valuenow", String(next));
}

function isSidebarCollapsed() {
  return elements.appShell.dataset.sidebar === "collapsed";
}

function setSidebarCollapsed(collapsed) {
  elements.appShell.dataset.sidebar = collapsed ? "collapsed" : "expanded";
  elements.sidebarToggle.setAttribute("aria-expanded", collapsed ? "false" : "true");
  elements.sidebarToggle.setAttribute("aria-label", collapsed ? "Expand sidebar" : "Collapse sidebar");
  updateMobileSidebarSurface();
  updateSidebarResizeHandle();
}

function isCompactSidebarViewport() {
  return window.matchMedia("(max-width: 760px)").matches;
}

// Only explicit navigation should dismiss the drawer. Background refreshes
// and closing a detail dialog must leave the person's place in the list intact.
function revealMapFromSidebar() {
  if (!isCompactSidebarViewport() || isSidebarCollapsed()) return false;
  setSidebarCollapsed(true);
  elements.worldViewport.focus({ preventScroll: true });
  return true;
}

function updateMobileSidebarSurface() {
  const backdrop = elements.sidebarBackdrop;
  if (!backdrop) return;
  const open = isCompactSidebarViewport() && !isSidebarCollapsed();
  backdrop.hidden = !open;
  backdrop.setAttribute("aria-hidden", open ? "false" : "true");
  backdrop.dataset.open = open ? "true" : "false";
  elements.worldMain.inert = open;
  elements.workspaceMain.inert = open;
}

function sidebarMaximumWidth() {
  const shellWidth = elements.appShell.getBoundingClientRect().width || window.innerWidth;
  return Math.max(
    SIDEBAR_MIN_WIDTH,
    Math.min(SIDEBAR_MAX_WIDTH, Math.floor(shellWidth - SIDEBAR_MIN_MAIN_WIDTH)),
  );
}

function normalizedSidebarPreferredWidth(value) {
  const numeric = Number(value);
  if (!Number.isFinite(numeric)) return SIDEBAR_DEFAULT_WIDTH;
  return Math.round(Math.max(SIDEBAR_MIN_WIDTH, Math.min(SIDEBAR_MAX_WIDTH, numeric)));
}

function effectiveSidebarWidth() {
  return Math.max(SIDEBAR_MIN_WIDTH, Math.min(sidebarMaximumWidth(), state.sidebarPreferredWidth));
}

function sidebarResizeEnabled() {
  return !isSidebarCollapsed() && !isCompactSidebarViewport();
}

function updateSidebarResizeHandle() {
  const handle = elements.sidebarResizeHandle;
  if (!handle) return;
  const enabled = sidebarResizeEnabled();
  const maximum = sidebarMaximumWidth();
  const width = Math.round(effectiveSidebarWidth());
  handle.hidden = !enabled;
  handle.tabIndex = enabled ? 0 : -1;
  handle.setAttribute("aria-hidden", enabled ? "false" : "true");
  handle.setAttribute("aria-valuemin", String(SIDEBAR_MIN_WIDTH));
  handle.setAttribute("aria-valuemax", String(maximum));
  handle.setAttribute("aria-valuenow", String(width));
  handle.setAttribute(
    "aria-valuetext",
    width === SIDEBAR_DEFAULT_WIDTH
      ? `Sidebar width ${width} pixels, default`
      : `Sidebar width ${width} pixels`,
  );
}

function applySidebarWidth() {
  elements.appShell.style.setProperty("--sidebar-preferred-width", `${state.sidebarPreferredWidth}px`);
  updateSidebarResizeHandle();
}

function restoreSidebarWidth() {
  state.sidebarPreferredWidth = normalizedSidebarPreferredWidth(preferences().sidebar?.width);
  applySidebarWidth();
}

function persistSidebarWidth() {
  const next = preferences();
  next.sidebar = { width: state.sidebarPreferredWidth };
  savePreferences(next);
}

function setSidebarPreferredWidth(value, { persist = false, constrainToViewport = true } = {}) {
  const normalized = normalizedSidebarPreferredWidth(value);
  state.sidebarPreferredWidth = constrainToViewport
    ? Math.min(sidebarMaximumWidth(), normalized)
    : normalized;
  applySidebarWidth();
  if (persist) persistSidebarWidth();
}

function finishSidebarResize({ pointerID = null, commit = false, releaseCapture = false } = {}) {
  const gesture = state.sidebarResizeGesture;
  if (!gesture || (pointerID !== null && gesture.id !== pointerID)) return;
  state.sidebarResizeGesture = null;
  elements.appShell.classList.remove("is-resizing-sidebar");
  document.body.classList.remove("is-resizing-sidebar");
  if (releaseCapture && pointerID !== null) {
    try {
      elements.sidebarResizeHandle.releasePointerCapture(pointerID);
    } catch {
      // Pointer capture may already have ended.
    }
  }
  if (commit) {
    persistSidebarWidth();
    return;
  }
  state.sidebarPreferredWidth = gesture.originPreferredWidth;
  applySidebarWidth();
}

function setConsoleMinimized(minimized) {
  state.consoleMinimized = Boolean(minimized);
  elements.worldConsoleDock.classList.toggle("is-minimized", state.consoleMinimized);
  elements.worldConsolePanel.hidden = state.consoleMinimized;
  elements.consoleMinimize.setAttribute("aria-expanded", state.consoleMinimized ? "false" : "true");
  elements.consoleMinimize.setAttribute(
    "aria-label",
    state.consoleMinimized ? "Show command information" : "Minimize command information",
  );
}

function selectConsoleTab(name, { focus = false } = {}) {
  const tabs = {
    output: [elements.consoleOutputTab, elements.consoleOutputPanel],
    agent: [elements.consoleAgentTab, elements.consoleAgentPanel],
    object: [elements.consoleObjectTab, elements.consoleObjectPanel],
  };
  if (!tabs[name]) return;
  state.consoleTab = name;
  for (const [key, [tab, panel]] of Object.entries(tabs)) {
    const selected = key === name;
    tab.classList.toggle("is-selected", selected);
    tab.setAttribute("aria-selected", selected ? "true" : "false");
    tab.tabIndex = selected ? 0 : -1;
    panel.hidden = !selected;
  }
  renderConsoleContextMode();
  if (focus) tabs[name][0].focus({ preventScroll: true });
}

function syntaxSpan(className, text) {
  const span = node("span", className);
  span.textContent = text;
  return span;
}

function renderCommandHighlight() {
  const source = elements.worldCommandInput.value;
  const fragment = document.createDocumentFragment();
  let index = 0;
  let tokenIndex = 0;
  let commandBudget = 3;
  while (index < source.length) {
    const character = source[index];
    if (/\s/u.test(character)) {
      let end = index + 1;
      while (end < source.length && /\s/u.test(source[end])) end += 1;
      fragment.append(document.createTextNode(source.slice(index, end)));
      index = end;
      continue;
    }
    if (character === "\"" || character === "'") {
      const quote = character;
      let end = index + 1;
      let escaping = false;
      let closed = false;
      while (end < source.length) {
        const current = source[end];
        if (escaping) escaping = false;
        else if (current === "\\" && quote === "\"") escaping = true;
        else if (current === quote) {
          end += 1;
          closed = true;
          break;
        }
        end += 1;
      }
      fragment.append(syntaxSpan(closed ? "syntax-string" : "syntax-error", source.slice(index, end)));
      tokenIndex += 1;
      index = end;
      continue;
    }
    let end = index + 1;
    while (end < source.length && !/\s/u.test(source[end]) && source[end] !== "\"" && source[end] !== "'") {
      end += 1;
    }
    const token = source.slice(index, end);
    if (tokenIndex === 0 && token.toLowerCase() === "khoros") commandBudget = 4;
    let className = "syntax-text";
    if (token.startsWith("--")) className = "syntax-option";
    else if (/^-?\d+(?:,-?\d+)?$/u.test(token)) className = "syntax-number";
    else if (tokenIndex < commandBudget) className = "syntax-command";
    fragment.append(syntaxSpan(className, token));
    tokenIndex += 1;
    index = end;
  }
  elements.commandHighlight.replaceChildren(fragment);
  elements.commandHighlight.scrollLeft = elements.worldCommandInput.scrollLeft;
}

function closeCommandSuggestions() {
  state.consoleSuggestions = [];
  state.consoleSuggestionIndex = -1;
  elements.commandSuggestions.replaceChildren();
  elements.commandSuggestions.hidden = true;
  elements.worldCommandInput.setAttribute("aria-expanded", "false");
  elements.worldCommandInput.setAttribute("aria-activedescendant", "");
}

function setCommandSuggestionIndex(index) {
  const count = state.consoleSuggestions.length;
  if (!count) return;
  state.consoleSuggestionIndex = (index + count) % count;
  for (const [itemIndex, row] of Array.from(elements.commandSuggestions.children).entries()) {
    const selected = itemIndex === state.consoleSuggestionIndex;
    row.classList.toggle("is-selected", selected);
    row.setAttribute("aria-selected", selected ? "true" : "false");
    if (selected) row.scrollIntoView({ block: "nearest" });
  }
  elements.worldCommandInput.setAttribute(
    "aria-activedescendant",
    `commandSuggestion${state.consoleSuggestionIndex}`,
  );
}

function acceptCommandSuggestion(index = state.consoleSuggestionIndex) {
  const suggestion = state.consoleSuggestions[index];
  if (!suggestion) return false;
  elements.worldCommandInput.value = suggestion.value;
  renderCommandHighlight();
  closeCommandSuggestions();
  elements.worldCommandInput.focus({ preventScroll: true });
  return true;
}

function validCommandSuggestions(result) {
  if (!result || typeof result !== "object" || Array.isArray(result)) return null;
  if (Object.keys(result).sort().join(",") !== "suggestions") return null;
  if (!Array.isArray(result.suggestions) || result.suggestions.length > 8) return null;
  const suggestions = [];
  for (const value of result.suggestions) {
    if (
      !value
      || typeof value !== "object"
      || Array.isArray(value)
      || Object.keys(value).sort().join(",") !== "summary,value"
      || typeof value.value !== "string"
      || typeof value.summary !== "string"
      || Array.from(value.value).length > 4096
      || value.value.includes("\n")
      || value.value.includes("\r")
      || Array.from(value.summary).length > 512
    ) return null;
    suggestions.push(value);
  }
  return suggestions;
}

function renderCommandSuggestions(suggestions) {
  elements.commandSuggestions.replaceChildren();
  state.consoleSuggestions = suggestions;
  if (!suggestions.length) {
    closeCommandSuggestions();
    return;
  }
  suggestions.forEach((suggestion, index) => {
    const row = node("button", "command-suggestion");
    row.id = `commandSuggestion${index}`;
    row.type = "button";
    row.setAttribute("role", "option");
    row.setAttribute("aria-selected", "false");
    row.append(node("code", "", suggestion.value));
    row.append(node("span", "", suggestion.summary));
    row.addEventListener("pointerdown", (event) => {
      event.preventDefault();
      acceptCommandSuggestion(index);
    });
    elements.commandSuggestions.append(row);
  });
  elements.commandSuggestions.hidden = false;
  elements.worldCommandInput.setAttribute("aria-expanded", "true");
  setCommandSuggestionIndex(0);
}

function scheduleCommandCompletions() {
  window.clearTimeout(state.consoleCompletionTimer);
  const source = elements.worldCommandInput.value;
  const sequence = ++state.consoleCompletionSequence;
  if (!source.trim() || !isExactID(state.snapshot?.selectedWorldID)) {
    closeCommandSuggestions();
    return;
  }
  state.consoleCompletionTimer = window.setTimeout(async () => {
    try {
      const result = await requestWorldCommand("completions", source);
      if (sequence !== state.consoleCompletionSequence || source !== elements.worldCommandInput.value) return;
      const suggestions = validCommandSuggestions(result);
      if (!suggestions) throw responseInvalidError();
      renderCommandSuggestions(suggestions.filter((value) => value.value !== source));
    } catch {
      if (sequence === state.consoleCompletionSequence) closeCommandSuggestions();
    }
  }, CONSOLE_COMPLETION_DELAY_MS);
}

function consoleEntry({ status = "Running…" } = {}) {
  const log = elements.consoleOutputLog;
  const shouldStick = log.scrollHeight - log.scrollTop - log.clientHeight < 28;
  elements.consoleOutputEmpty.hidden = true;
  const entry = node("article", "console-output-entry");
  const heading = node("div", "console-output-command");
  heading.append(node("span", "", "›"));
  const command = node("code", "", "Running command…");
  const stateLabel = node("span", "console-output-status", status);
  heading.append(command);
  heading.append(stateLabel);
  entry.append(heading);
  log.append(entry);
  while (log.querySelectorAll(".console-output-entry").length > CONSOLE_MAX_ENTRIES) {
    log.querySelector(".console-output-entry")?.remove();
  }
  if (shouldStick) log.scrollTop = log.scrollHeight;
  return { entry, command, stateLabel, shouldStick };
}

function finishConsoleEntry(parts, result) {
  const log = elements.consoleOutputLog;
  const shouldStick = parts.shouldStick
    || log.scrollHeight - log.scrollTop - log.clientHeight < 28;
  parts.command.textContent = result.displayCommand;
  parts.stateLabel.textContent = result.exitStatus === 0 ? "Done" : `Exit ${result.exitStatus}`;
  parts.stateLabel.classList.toggle("is-success", result.exitStatus === 0);
  parts.stateLabel.classList.toggle("is-error", result.exitStatus !== 0);
  if (result.standardOutput) {
    const output = node("pre", "console-output-stream");
    output.setAttribute("aria-label", "Standard output");
    output.textContent = result.standardOutput;
    parts.entry.append(output);
  }
  if (result.standardError) {
    const error = node("pre", "console-output-stream is-error");
    error.setAttribute("aria-label", "Standard error");
    error.textContent = result.standardError;
    parts.entry.append(error);
  }
  if (!result.standardOutput && !result.standardError && result.exitStatus === 0) {
    parts.entry.append(node("pre", "console-output-stream", "Command completed."));
  }
  if (result.outputTruncated) {
    parts.entry.append(node("p", "console-truncated-note", "Output reached the World console limit."));
  }
  if (shouldStick) log.scrollTop = log.scrollHeight;
}

function validCommandExecution(result) {
  if (!result || typeof result !== "object" || Array.isArray(result)) return false;
  if (
    Object.keys(result).sort().join(",")
      !== "accepted,displayCommand,exitStatus,outputTruncated,refreshWorld,standardError,standardOutput"
  ) return false;
  return typeof result.accepted === "boolean"
    && typeof result.displayCommand === "string"
    && typeof result.standardOutput === "string"
    && typeof result.standardError === "string"
    && Number.isInteger(result.exitStatus)
    && typeof result.outputTruncated === "boolean"
    && typeof result.refreshWorld === "boolean"
    && Array.from(result.displayCommand).length <= 4096
    && Array.from(result.standardOutput).length <= 131072
    && Array.from(result.standardError).length <= 131072;
}

async function processConsoleQueue() {
  if (state.consoleRunning || !state.consoleQueue.length) return;
  const source = state.consoleQueue.shift();
  state.consoleRunning = true;
  const parts = consoleEntry();
  try {
    const result = await requestWorldCommand("execute", source);
    if (!validCommandExecution(result)) throw responseInvalidError();
    finishConsoleEntry(parts, result);
    if (result.refreshWorld && result.exitStatus === 0) {
      await loadWorld({
        route: currentRoute(),
        mode: state.following ? "follow-refresh" : "preserve-camera",
        quiet: true,
      });
    }
  } catch (error) {
    const message = error?.code === "busy"
      ? "Another World command is already running. This command was not retried."
      : error?.code === "world"
        ? "Choose an available World before running a command."
        : error?.code === "hostOffline"
          ? "The local mikrokhoros host is not running."
          : error?.code === RESPONSE_INVALID_ERROR_CODE
            ? RESPONSE_INVALID_MESSAGE
          : "The World command service could not complete this request.";
    finishConsoleEntry(parts, {
      displayCommand: "command request",
      standardOutput: "",
      standardError: message,
      exitStatus: 1,
      outputTruncated: false,
    });
  } finally {
    state.consoleRunning = false;
    if (state.consoleQueue.length) window.queueMicrotask(processConsoleQueue);
  }
}

function submitWorldCommand(event) {
  event.preventDefault();
  if (!guardWebAction()) return;
  const source = elements.worldCommandInput.value.trim();
  if (!source) return;
  if (!isExactID(state.snapshot?.selectedWorldID)) {
    showToast("Choose an available World before running a command.");
    return;
  }
  if (state.consoleQueue.length >= CONSOLE_MAX_QUEUE_DEPTH) {
    showToast("The World command queue is full.");
    return;
  }
  state.consoleQueue.push(source);
  elements.worldCommandInput.value = "";
  renderCommandHighlight();
  closeCommandSuggestions();
  selectConsoleTab("output");
  if (state.consoleMinimized) setConsoleMinimized(false);
  processConsoleQueue();
}

function consoleDataRow(key, value, { mono = false } = {}) {
  const row = node("div", "console-data-row");
  row.append(node("span", "console-data-key", key));
  row.append(node("span", `console-data-value${mono ? " is-mono" : ""}`, value));
  return row;
}

function consoleContextHeading(entity, subtitle) {
  const heading = node("div", "console-context-heading");
  const symbol = node("span", "console-context-symbol");
  applySymbol(symbol, entity.visual);
  const copy = node("span", "row-copy");
  copy.append(node("strong", "", entity.name));
  copy.append(node("code", "", subtitle));
  heading.append(symbol);
  heading.append(copy);
  return heading;
}

function consoleContextFor(tab = state.consoleTab) {
  if (!state.consoleContexts || typeof state.consoleContexts !== "object") {
    state.consoleContexts = {
      agent: { hover: null, liveCoordinate: null, lastCoordinate: null, frozen: false },
      object: { hover: null, liveCoordinate: null, lastCoordinate: null, frozen: false },
    };
  }
  if (!state.consoleContexts[tab]) {
    state.consoleContexts[tab] = { hover: null, liveCoordinate: null, lastCoordinate: null, frozen: false };
  }
  return state.consoleContexts[tab];
}

function consoleContextCoordinate(tab = state.consoleTab) {
  const context = consoleContextFor(tab);
  // The pointer leaves the map to select a tab. Keep its last cell until
  // another one is inspected or the World / container context changes.
  return context.hover?.coordinate || context.lastCoordinate || null;
}

function renderConsoleAgentContext() {
  const content = elements.consoleAgentContent;
  content.replaceChildren();
  const coordinate = consoleContextCoordinate("agent");
  if (!coordinate) {
    content.append(node("p", "console-empty-state", "Point to a World cell to inspect its agents."));
    return;
  }
  const agents = occupantsAt(coordinate).agents;
  if (!agents.length) {
    content.append(node("p", "console-empty-state", `No agent at (${coordinate.x},${coordinate.y}).`));
    return;
  }
  for (const agent of agents) {
    const group = node("article", "console-context-group");
    group.append(consoleContextHeading(agent, `agent · (${coordinate.x},${coordinate.y})`));
    group.append(consoleDataRow("Identity", agent.id, { mono: true }));
    group.append(consoleDataRow("Path", agent.path || "world", { mono: true }));
    group.append(consoleDataRow("State", agent.isFocused ? "Focused" : "Active"));
    const holding = agent.primaryHeldObject?.visual;
    group.append(
      consoleDataRow(
        "Primary holding",
        holding ? `${visualFor(holding).shape} · color ${holding.colorIndex + 1}` : "None",
      ),
    );
    content.append(group);
  }
}

function renderConsoleObjectContext() {
  const content = elements.consoleObjectContent;
  content.replaceChildren();
  const coordinate = consoleContextCoordinate("object");
  if (!coordinate) {
    content.append(node("p", "console-empty-state", "Point to a World cell to inspect its object."));
    return;
  }
  const objects = occupantsAt(coordinate).objects;
  if (!objects.length) {
    content.append(node("p", "console-empty-state", `No object at (${coordinate.x},${coordinate.y}).`));
    return;
  }
  for (const object of objects) {
    const group = node("article", "console-context-group");
    group.append(consoleContextHeading(object, `${object.type} · (${coordinate.x},${coordinate.y})`));
    group.append(consoleDataRow("Identity", object.id, { mono: true }));
    group.append(consoleDataRow("Path", object.path || "world", { mono: true }));
    group.append(consoleDataRow("Container", object.hasContainer ? "Openable" : "No"));
    group.append(consoleDataRow("Summary", object.summary || "No summary"));
    content.append(group);
  }
}

function renderConsoleContext() {
  renderConsoleAgentContext();
  renderConsoleObjectContext();
  renderConsoleContextMode();
}

function setConsoleHover(coordinate) {
  const next = coordinate ? { ...coordinate } : null;
  renderMapCoordinate(next || state.keyboardCell);
  for (const tab of ["agent", "object"]) {
    const context = consoleContextFor(tab);
    context.liveCoordinate = next ? { ...next } : null;
    if (context.liveCoordinate) context.lastCoordinate = { ...context.liveCoordinate };
    if (!context.frozen) {
      context.hover = context.liveCoordinate
        ? { coordinate: { ...context.liveCoordinate } }
        : null;
    }
  }
  // Keep the legacy aliases synchronized for older code paths while all
  // rendering and interaction decisions use the per-tab records above.
  const active = consoleContextFor();
  state.consoleLiveCoordinate = active.liveCoordinate ? { ...active.liveCoordinate } : null;
  state.consoleLastCoordinate = active.lastCoordinate ? { ...active.lastCoordinate } : null;
  state.consoleHover = active.hover ? { coordinate: { ...active.hover.coordinate } } : null;
  state.consoleContextFrozen = active.frozen;
  renderConsoleContext();
}

function renderConsoleContextMode() {
  const modeControls = [
    ["agent", elements.consoleAgentContextMode, elements.consoleAgentContextModeLabel, elements.consoleAgentKeptCoordinate],
    ["object", elements.consoleObjectContextMode, elements.consoleObjectContextModeLabel, elements.consoleObjectKeptCoordinate],
  ];
  for (const [tab, control, label, keptCoordinate] of modeControls) {
    const context = consoleContextFor(tab);
    const coordinate = context.hover?.coordinate;
    control.classList.toggle("is-kept", context.frozen);
    control.setAttribute("aria-pressed", context.frozen ? "true" : "false");
    label.textContent = context.frozen ? "to follow hover" : "to keep detail";
    keptCoordinate.hidden = !context.frozen || !coordinate;
    keptCoordinate.textContent = coordinate ? `(${coordinate.x},${coordinate.y})` : "";
    control.setAttribute(
      "aria-label",
      context.frozen && coordinate
        ? `Press C to follow hover. Detail kept at (${coordinate.x},${coordinate.y}).`
        : "Press C to keep the current detail.",
    );
  }
}

function clearConsoleContext() {
  for (const tab of ["agent", "object"]) {
    const context = consoleContextFor(tab);
    context.liveCoordinate = null;
    context.lastCoordinate = null;
    context.hover = null;
    context.frozen = false;
  }
  state.consoleLiveCoordinate = null;
  state.consoleLastCoordinate = null;
  state.consoleHover = null;
  state.consoleContextFrozen = false;
  renderConsoleContext();
}

function toggleConsoleContextFreeze() {
  if (state.consoleTab !== "agent" && state.consoleTab !== "object") return;
  const context = consoleContextFor(state.consoleTab);
  const label = state.consoleTab === "agent" ? "Agent" : "Object";
  if (context.frozen) {
    context.frozen = false;
    context.hover = context.liveCoordinate
      ? { coordinate: { ...context.liveCoordinate } }
      : null;
    state.consoleContextFrozen = false;
    renderConsoleContext();
    announce(`${label} detail now follows World cells.`);
    return;
  }
  const coordinate = context.hover?.coordinate || context.lastCoordinate;
  if (!coordinate) {
    showToast("Point to a World cell before keeping its detail.");
    announce("Point to a World cell before keeping its detail.");
    return;
  }
  context.hover = { coordinate: { ...coordinate } };
  context.frozen = true;
  state.consoleContextFrozen = true;
  renderConsoleContext();
  announce(`${label} detail kept at (${coordinate.x},${coordinate.y}).`);
}

function reconcileConsoleContext(previousSnapshot, nextSnapshot) {
  const previousWorld = previousSnapshot?.selectedWorldID;
  const previousContainer = previousSnapshot?.container?.id;
  const nextWorld = nextSnapshot?.selectedWorldID;
  const nextContainer = nextSnapshot?.container?.id;
  if (previousWorld !== nextWorld || previousContainer !== nextContainer) {
    clearConsoleContext();
  }
  state.consoleContextWorldID = nextWorld || null;
  state.consoleContextContainerID = nextContainer || null;
  renderConsoleContext();
}

function setWorldCommandAvailability(available) {
  setWebActionAvailable(elements.worldCommandInput, available);
  setWebActionAvailable(elements.worldCommandSubmit, available);
  elements.worldCommandInput.placeholder = available ? "world show" : "Choose an available World";
  if (!available) closeCommandSuggestions();
}

function setStatus(title, description, symbol = "circle-notch", { requestID = null, retry = null } = {}) {
  const heading = elements.worldStatus.querySelector("h1");
  const paragraph = elements.worldStatus.querySelector("p");
  const image = elements.worldStatus.querySelector("img");
  elements.worldStatus.querySelector(".world-status-actions")?.remove();
  heading.textContent = title;
  paragraph.textContent = description;
  image.src = `/icons/phosphor/${WEB_ICON_ALIAS[symbol] || symbol}.svg`;
  elements.worldStatus.hidden = false;
  const safeRequestID = boundedRequestID(requestID);
  if (!retry && !safeRequestID) return;
  const actions = node("div", "world-status-actions");
  if (retry) {
    const button = node("button", "world-status-action", "Retry");
    button.type = "button";
    button.addEventListener("click", retry);
    actions.append(button);
  }
  if (safeRequestID) actions.append(node("code", "world-status-reference", `Request ${safeRequestID}`));
  elements.worldStatus.append(actions);
}

function clearStatus() {
  elements.worldStatus.querySelector(".world-status-actions")?.remove();
  elements.worldStatus.hidden = true;
}

function webLifecycleCopy() {
  if (state.webLifecycle === WEB_LIFECYCLE_STATES.hostOffline) {
    return {
      title: "Local host unavailable",
      message: "The local mikrokhoros host is not running.",
      icon: "circle-notch",
      action: "Retry",
    };
  }
  return null;
}

function webActionsAllowed() {
  return state.webLifecycle === WEB_LIFECYCLE_STATES.ready;
}

function webActionError() {
  if (webActionsAllowed()) return null;
  const copy = webLifecycleCopy();
  const code = state.webLifecycle === WEB_LIFECYCLE_STATES.hostOffline
    ? "hostOffline"
    : "notReady";
  return webClientError(
    code,
    copy?.message || "The local Web host is still starting. Try again in a moment.",
    { requestID: state.webLifecycleRequestID },
  );
}

function guardWebAction({ notify = true } = {}) {
  const error = webActionError();
  if (!error) return true;
  if (notify) {
    showToast(error.message);
    announce(error.message);
  }
  return false;
}

function requireWebAction() {
  const error = webActionError();
  if (error) throw error;
}

function webGenerationCurrent(generation) {
  return generation === state.webLifecycleGeneration;
}

function staleWebResultError(generation = state.webLifecycleGeneration) {
  return webClientError(
    "stale",
    "The local Web result is no longer current.",
    { generation },
  );
}

function requireWebGeneration(generation) {
  if (!webGenerationCurrent(generation)) throw staleWebResultError(generation);
}

function purgeWebSensitiveState() {
  setLiveMap(null);
  liveMap.loading = false;
  cancelPendingObjectActivation();
  window.clearTimeout(state.emptyCellDismissalClearTimer);
  window.clearTimeout(state.suppressClearTimer);
  window.clearTimeout(state.toastTimer);
  window.clearInterval(state.productDataResetTimer);
  window.clearInterval(state.inventoryScopeMoveTimer);
  window.clearInterval(state.worldCellMutationTimer);
  window.clearTimeout(state.followTimer);
  window.clearTimeout(state.consoleCompletionTimer);
  state.emptyCellDismissalClearTimer = null;
  state.suppressClearTimer = null;
  state.toastTimer = null;
  state.productDataResetTimer = null;
  cancelProductDataResetChallenge();
  state.productDataResetToken = null;
  state.productDataResetSequence += 1;
  state.inventoryScopeMoveTimer = null;
  cancelInventoryScopeMoveChallenge();
  state.inventoryScopeMoveSequence += 1;
  state.worldCellMutationTimer = null;
  cancelWorldCellMutationChallenge();
  state.worldCellMutationSequence += 1;
  state.consoleCompletionTimer = null;
  state.consoleCompletionSequence += 1;
  state.pointerGesture = null;
  state.consumeNextEmptyCellActivation = false;
  state.suppressNextMapClick = false;
  stopFollowPolling();
  state.following = false;
  state.followedAgentID = null;
  cancelDomainRequests();
  cancelWebActivity();
  closeActiveSurface({ restoreFocus: false });
  closeActionSheet({ restoreFocus: false });
  closeHelp({ restoreFocus: false });
  closeInspector();
  closeWorldCreateDialog({ restoreFocus: false, force: true });
  closeTemplateCreateDialog({ restoreFocus: false, force: true });
  closeAgentAddDialog({ restoreFocus: false, force: true });
  state.worldCreateInFlight = false;
  state.agentAddInFlight = false;
  state.agentAddLoading = false;
  state.agentAddWorldID = null;
  clearAgentChoices();
  state.agentAddAutoAdapt = false;

  state.snapshot = null;
  state.selectedObject = null;
  state.objectPresentationGeneration += 1;
  state.objectPresentationValues = {};
  state.objectPresentationSelections.clear();
  state.loadingSequence += 1;
  state.knownWorlds = [];
  state.currentWorldID = null;
  state.lastWorldRoute = null;
  state.agentOrderByWorld.clear();
  state.expandedAgentWorlds.clear();
  state.domainSnapshots.clear();
  state.domainSelections = {};
  state.domainStatuses.clear();
  state.capabilities = [];
  state.capabilitiesLoaded = false;
  state.capabilitiesError = null;
  state.capabilitiesErrorCode = null;
  state.capabilitiesErrorRequestID = null;
  state.capabilitiesRequest?.abort?.();
  state.capabilitiesGeneration += 1;
  state.capabilitiesRequest = null;
  state.consoleQueue = [];
  state.consoleRunning = false;
  state.consoleSuggestions = [];
  state.consoleSuggestionIndex = -1;
  state.consoleLiveCoordinate = null;
  state.consoleLastCoordinate = null;
  state.consoleHover = null;
  state.consoleContextWorldID = null;
  state.consoleContextContainerID = null;
  state.consoleContextFrozen = false;
  state.consoleContexts = {
    agent: { hover: null, liveCoordinate: null, lastCoordinate: null, frozen: false },
    object: { hover: null, liveCoordinate: null, lastCoordinate: null, frozen: false },
  };
  state.controllerTranscript = [];
  state.selectedOperationID = null;
  state.actionWorldLock = null;
  state.actionReturnFocus = null;
  state.activeActionLabel = null;
  state.privateRevealed = false;
  state.workspaceScrollPositions.clear();
  state.domainSidebarScrollPositions.clear();
  state.activeWorkspaceScrollKey = null;

  try {
    const sidebar = preferences().sidebar || {};
    window.localStorage.setItem(PREFERENCES_KEY, JSON.stringify({
      pins: {},
      reports: {},
      views: {},
      inspector: {},
      sidebar,
    }));
  } catch {
    // A storage failure must not prevent the in-memory purge.
  }

  elements.worldLayer.replaceChildren();
  elements.entityLayer.replaceChildren();
  elements.primaryAgents.replaceChildren();
  elements.pinnedObjects.replaceChildren();
  elements.reportList.replaceChildren();
  elements.worldMenu.replaceChildren();
  elements.cellQuickMenu.replaceChildren();
  elements.commandSuggestions.replaceChildren();
  elements.consoleOutputLog.replaceChildren();
  elements.consoleAgentContent.replaceChildren();
  elements.consoleObjectContent.replaceChildren();
  elements.consoleOutputEmpty.hidden = false;
  elements.notificationPreview.textContent = "No notifications";
  elements.notificationCue.hidden = true;
  elements.reportCount.textContent = "0";
  elements.structuralPath.textContent = "world";
  renderSpaceOverview(null);
  elements.worldTriggerLabel.textContent = "Create a world";
  elements.worldTrigger.title = "Create a world";
  elements.workspaceContent.replaceChildren();
  elements.workspaceState.replaceChildren();
  elements.workspaceState.hidden = true;
  elements.domainSidebarContent.replaceChildren();
  elements.domainSidebarAction.replaceChildren();
  elements.webCapabilityContextActions.replaceChildren();
  elements.operationDetail.replaceChildren();
  elements.operationDetail.hidden = true;
  elements.inspectorIdentity.replaceChildren();
  elements.inspectorNav.replaceChildren();
  elements.inspectorContent.replaceChildren();
  elements.inspectorBackdrop.hidden = true;
  elements.worldCreateBackdrop.hidden = true;
  elements.templateCreateBackdrop.hidden = true;
  elements.agentAddBackdrop.hidden = true;
  elements.worldCommandInput.value = "";
  elements.commandHighlight.replaceChildren();
  elements.toast.hidden = true;
  clearStatus();
  setWorldCommandAvailability(false);
  updateWebActionAvailability();
}

function updateWebActionControl(control) {
  if (!control) return;
  const available = control.dataset.webActionAvailable !== "false";
  const busy = control.dataset.webActionBusy === "true";
  const disabled = !webActionsAllowed() || !available || busy;
  control.disabled = disabled;
  control.setAttribute("aria-disabled", disabled ? "true" : "false");
}

function markWebAction(control, { available = true, busy = false } = {}) {
  if (!control) return control;
  control.dataset.webAction = "true";
  control.dataset.webActionAvailable = available ? "true" : "false";
  control.dataset.webActionBusy = busy ? "true" : "false";
  updateWebActionControl(control);
  return control;
}

function setWebActionAvailable(control, available) {
  if (!control) return;
  control.dataset.webAction = "true";
  control.dataset.webActionAvailable = available ? "true" : "false";
  updateWebActionControl(control);
}

function setWebActionBusy(control, busy) {
  if (!control) return;
  control.dataset.webAction = "true";
  control.dataset.webActionBusy = busy ? "true" : "false";
  updateWebActionControl(control);
}

function updateWebActionAvailability() {
  for (const control of document.querySelectorAll("[data-web-action]")) {
    updateWebActionControl(control);
  }
}

function retryWebConnection() {
  if (state.webLifecycle !== WEB_LIFECYCLE_STATES.hostOffline) return;
  state.webLifecycleGeneration += 1;
  state.webLifecycle = WEB_LIFECYCLE_STATES.bootstrapping;
  state.webLifecycleRequestID = null;
  renderGlobalWebState();
  // Reload the same direct loopback URL so a restarted host can be reached
  // without changing the page's route or browser state.
  window.location.reload();
}

function renderGlobalWebState() {
  const target = elements.globalWebState;
  if (!target) return;
  const copy = webLifecycleCopy();
  const starting = state.webLifecycle === WEB_LIFECYCLE_STATES.bootstrapping;
  for (const link of elements.primaryNavigation.children) link.disabled = starting;
  elements.appViewTrigger.disabled = starting;
  elements.settingsButton.disabled = starting;
  elements.hostState.dataset.lifecycle = state.webLifecycle;
  elements.hostState.textContent = copy ? "Offline" : webActionsAllowed() ? "Local host" : "Connecting";
  target.replaceChildren();
  target.hidden = !copy;
  target.classList.toggle("is-error", Boolean(copy));
  if (!copy) return;
  const mark = node("span", "global-web-state-icon");
  mark.append(icon(copy.icon || "info", "control-icon"));
  target.append(
    mark,
    node("span", "global-web-state-copy", `${copy.title}: ${copy.message}`),
  );
  if (copy.action) {
    const retry = node("button", "global-web-state-action", copy.action);
    retry.type = "button";
    retry.addEventListener("click", retryWebConnection);
    target.append(retry);
  }
  if (state.webLifecycleRequestID) {
    const reference = node("code", "global-web-state-reference", `Request ${state.webLifecycleRequestID}`);
    target.append(reference);
  }
}

function waitForWebRetry(delay, signal) {
  if (signal?.aborted) {
    return Promise.reject(new DOMException("The request was cancelled.", "AbortError"));
  }
  return new Promise((resolve, reject) => {
    let timer = null;
    let cancel = null;
    const finish = () => {
      if (timer !== null) window.clearTimeout(timer);
      if (signal && cancel) signal.removeEventListener("abort", cancel);
      resolve();
    };
    timer = window.setTimeout(finish, delay);
    if (!signal) return;
    cancel = () => {
      window.clearTimeout(timer);
      signal.removeEventListener("abort", cancel);
      reject(new DOMException("The request was cancelled.", "AbortError"));
    };
    signal.addEventListener("abort", cancel, { once: true });
  });
}

function boundedRequestID(value) {
  if (typeof value !== "string") return null;
  const trimmed = value.trim();
  return /^[A-Za-z0-9._:-]{1,128}$/.test(trimmed) ? trimmed : null;
}

function publicWebErrorCode(value) {
  return typeof value === "string" && WEB_ERROR_CODES.has(value)
    ? value
    : null;
}

function webClientError(code, message, details = {}) {
  const error = new Error(message || "The local Web request could not be completed.");
  error.code = code;
  Object.assign(error, details);
  return error;
}

function markWebReady({ force = false } = {}) {
  if (
    force
    || state.webLifecycle === WEB_LIFECYCLE_STATES.bootstrapping
    || state.webLifecycle === WEB_LIFECYCLE_STATES.hostOffline
  ) {
    state.webLifecycle = WEB_LIFECYCLE_STATES.ready;
    state.webLifecycleRequestID = null;
    updateWebActionAvailability();
    renderGlobalWebState();
  }
}

function markHostOffline(requestID = null) {
  state.webLifecycleGeneration += 1;
  state.webLifecycle = WEB_LIFECYCLE_STATES.hostOffline;
  state.webLifecycleRequestID = boundedRequestID(requestID);
  purgeWebSensitiveState();
  state.capabilities = [];
  state.capabilitiesLoaded = false;
  state.capabilitiesError = "hostOffline";
  state.capabilitiesErrorCode = null;
  state.capabilitiesErrorRequestID = null;
  state.controllerTranscript = [];
  state.consoleQueue = [];
  cancelDomainRequests();
  cancelWebActivity();
  clearSensitiveFields();
  closeActiveSurface({ restoreFocus: false });
  closeActionSheet({ restoreFocus: false });
  closeWorldCreateDialog({ restoreFocus: false, force: true });
  closeTemplateCreateDialog({ restoreFocus: false, force: true });
  closeAgentAddDialog({ restoreFocus: false, force: true });
  setWorldCommandAvailability(false);
  updateWebActionAvailability();
  renderHelpResults();
  renderGlobalWebState();
}

async function webResponseError(
  response,
  { generation = state.webLifecycleGeneration } = {},
) {
  let payload = null;
  try {
    const source = typeof response.clone === "function" ? response.clone() : response;
    payload = await source.json();
  } catch {
    payload = null;
  }
  requireWebGeneration(generation);
  const requestID = boundedRequestID(
    response.headers?.get?.("X-mikrokhoros-Request-ID")
      || payload?.request_id
      || payload?.requestID,
  );
  const status = Number(response.status) || 0;
  const publicCode = publicWebErrorCode(payload?.error)
    || (status === 503 ? "projection_unavailable" : null);
  const clientCode = publicCode === "contract_mismatch" ? RESPONSE_INVALID_ERROR_CODE : publicCode;
  const error = webClientError(
    clientCode || "request",
    webErrorMessage(status, publicCode),
    { status, requestID, publicCode },
  );
  return error;
}

async function webJSONResponse(response, { generation = state.webLifecycleGeneration } = {}) {
  try {
    const payload = await response.json();
    requireWebGeneration(generation);
    return payload;
  } catch {
    if (!webGenerationCurrent(generation)) throw staleWebResultError(generation);
    throw responseInvalidError(
      response.headers?.get?.("X-mikrokhoros-Request-ID"),
    );
  }
}

function responseInvalidError(requestID = null) {
  const error = webClientError(
    RESPONSE_INVALID_ERROR_CODE,
    RESPONSE_INVALID_MESSAGE,
    { requestID: boundedRequestID(requestID), publicCode: "contract_mismatch" },
  );
  return error;
}

function isNetworkWebError(error) {
  return Boolean(
    error
    && error.name !== "AbortError"
    && (
      error.code === "network"
      || error.code === "hostOffline"
      || error instanceof TypeError
      || (typeof error.message === "string" && /failed to fetch|networkerror|load failed/i.test(error.message))
    )
  );
}

async function fetchWebMutation(path, options, { generation = state.webLifecycleGeneration } = {}) {
  requireWebAction();
  try {
    const response = await window.fetch(path, {
      ...options,
      // The local Web boundary is intentionally a plain loopback API. Never
      // send cookies left behind by an older installation or another route.
      credentials: "omit",
    });
    requireWebGeneration(generation);
    markWebReady();
    return response;
  } catch (error) {
    if (error?.name === "AbortError") throw error;
    if (!webGenerationCurrent(generation)) throw staleWebResultError(generation);
    if (isNetworkWebError(error)) {
      const offline = webClientError("hostOffline", "The local mikrokhoros host is not running.");
      markHostOffline();
      throw offline;
    }
    throw error;
  }
}

async function requestProductDataReset(action, token = null) {
  const generation = state.webLifecycleGeneration;
  const body = { action, ...(typeof token === "string" && token ? { token } : {}) };
  const response = await fetchWebMutation(
    "/api/v1/settings/data-reset",
    {
      method: "POST",
      headers: { "content-type": "application/json", Accept: "application/json" },
      body: JSON.stringify(body),
    },
    { generation },
  );
  requireWebGeneration(generation);
  let payload = null;
  try { payload = await response.json(); } catch { throw responseInvalidError(); }
  requireWebGeneration(generation);
  if (!response.ok) {
    const error = webClientError(
      payload?.error || "request",
      payload?.message || "Product data reset could not be completed.",
      { status: response.status, secondsRemaining: payload?.seconds_remaining },
    );
    throw error;
  }
  if (!payload || typeof payload !== "object" || typeof payload.state !== "string") {
    throw responseInvalidError();
  }
  return payload;
}

/// The Inventory scope move has its own host state machine rather than going
/// through the generic capability catalog.  Keep the request body deliberately
/// small and let the host return the authoritative counts and countdown.
async function requestInventoryScopeMove(action, { objectID = null, to = null, token = null } = {}) {
  const generation = state.webLifecycleGeneration;
  const body = {
    action,
    ...(typeof objectID === "string" && objectID ? { object_id: objectID } : {}),
    ...(typeof to === "string" && to ? { to } : {}),
    ...(typeof token === "string" && token ? { token } : {}),
  };
  const response = await fetchWebMutation(
    "/api/v1/inventory/scope-move",
    {
      method: "POST",
      headers: { "content-type": "application/json", Accept: "application/json" },
      body: JSON.stringify(body),
      // Let a late begin response arrive after a modal closes so its token
      // can be cancelled explicitly. The host-side challenge is bounded even
      // when a browser navigation interrupts this request.
      signal: new AbortController().signal,
    },
    { generation },
  );
  requireWebGeneration(generation);
  let payload = null;
  try { payload = await response.json(); } catch { throw responseInvalidError(); }
  requireWebGeneration(generation);
  if (!response.ok) {
    const error = webClientError(
      payload?.error || "inventory_scope_move_failed",
      payload?.message || "The Inventory move could not be completed.",
      {
        status: response.status,
        secondsRemaining: payload?.seconds_remaining,
      },
    );
    throw error;
  }
  if (!payload || typeof payload !== "object" || typeof payload.state !== "string") {
    throw responseInvalidError();
  }
  return payload;
}

/// World-cell mutations have a dedicated application-service endpoint because
/// Add may create/reuse an Inventory source while Delete may require a durable
/// two-step challenge.  Keep this transport independent of generic command
/// capabilities so the browser cannot accidentally split one product
/// transaction into several mutations.
async function requestWorldCellMutation(action, {
  worldID = null,
  offset = 0,
  sourceID = null,
  objectID = null,
  x = null,
  y = null,
  autoAdapt = null,
  token = null,
} = {}) {
  const generation = state.webLifecycleGeneration;
  const body = {
    action,
    ...(action === "source_options" && offset > 0 ? { offset } : {}),
    ...(typeof worldID === "string" && worldID ? { world_id: worldID } : {}),
    ...(typeof sourceID === "string" && sourceID ? { source_id: sourceID } : {}),
    ...(typeof objectID === "string" && objectID ? { object_id: objectID } : {}),
    ...(Number.isInteger(x) ? { x } : {}),
    ...(Number.isInteger(y) ? { y } : {}),
    ...(typeof autoAdapt === "boolean" ? { auto_adapt: autoAdapt } : {}),
    ...(typeof token === "string" && token ? { token } : {}),
  };
  const response = await fetchWebMutation(
    "/api/v1/world/cell",
    {
      method: "POST",
      headers: { "content-type": "application/json", Accept: "application/json" },
      body: JSON.stringify(body),
    },
    { generation },
  );
  requireWebGeneration(generation);
  let payload = null;
  try { payload = await response.json(); } catch { throw responseInvalidError(); }
  requireWebGeneration(generation);
  if (!response.ok) {
    throw webClientError(
      payload?.error || "world_cell_mutation_failed",
      payload?.message || "The World object change could not be completed.",
      { status: response.status, secondsRemaining: payload?.seconds_remaining },
    );
  }
  if (!payload || typeof payload !== "object" || typeof payload.state !== "string") {
    throw responseInvalidError();
  }
  return payload;
}

async function requestJSON(
  path,
  { signal = null, retry = true, generation = state.webLifecycleGeneration } = {},
) {
  requireWebGeneration(generation);
  let attempt = 0;
  while (true) {
    try {
      const response = await window.fetch(path, {
        method: "GET",
        credentials: "omit",
        headers: { Accept: "application/json" },
        ...(signal ? { signal } : {}),
      });
      requireWebGeneration(generation);
      markWebReady();
      if (retry && response.status >= 500 && response.status <= 599 && attempt < WEB_RETRY_DELAYS_MS.length) {
        await waitForWebRetry(WEB_RETRY_DELAYS_MS[attempt], signal);
        requireWebGeneration(generation);
        attempt += 1;
        continue;
      }
      if (!response.ok) throw await webResponseError(response, { generation });
      const payload = await webJSONResponse(response, { generation });
      requireWebGeneration(generation);
      markWebReady();
      return payload;
    } catch (error) {
      if (error?.name === "AbortError") throw error;
      if (!webGenerationCurrent(generation)) throw staleWebResultError(generation);
      if (WEB_ERROR_CODES.has(error?.code)) throw error;
      if (retry && isNetworkWebError(error) && attempt < WEB_RETRY_DELAYS_MS.length) {
        await waitForWebRetry(WEB_RETRY_DELAYS_MS[attempt], signal);
        requireWebGeneration(generation);
        attempt += 1;
        continue;
      }
      if (isNetworkWebError(error)) {
        const offline = webClientError(
          "hostOffline",
          "The local mikrokhoros host is not running.",
          { status: 0, requestID: error?.requestID || null },
        );
        markHostOffline(offline.requestID);
        throw offline;
      }
      throw error;
    }
  }
}

async function requestWorldCommand(endpoint, source) {
  requireWebAction();
  const generation = state.webLifecycleGeneration;
  const worldID = state.snapshot?.selectedWorldID;
  if (!isExactID(worldID)) {
    const error = new Error("world");
    error.code = "world";
    throw error;
  }
  const response = await fetchWebMutation(`/api/v1/world-command/${endpoint}`, {
    method: "POST",
    headers: {
      Accept: "application/json",
      "Content-Type": "application/json",
    },
    body: JSON.stringify({ worldID, source }),
  }, { generation });
  if (response.status === 409) {
    const error = new Error("busy");
    error.code = "busy";
    throw error;
  }
  if (!response.ok) throw await webResponseError(response, { generation });
  return webJSONResponse(response, { generation });
}

async function requestWorldCreation(name, templateSelection = "default-khoros") {
  requireWebAction();
  const generation = state.webLifecycleGeneration;
  const selected = findWorldCreateTemplate(templateSelection);
  if (!selected) throw new Error("Choose an available World template.");
  const body = { name };
  if (selected?.kind === "empty") {
    body.templateID = null;
  } else if (selected?.kind === "user") {
    body.templateID = selected.id;
    body.templateVersion = selected.version;
    body.templateContentHash = selected.contentHash;
  } else {
    body.templateID = selected?.id || "default-khoros";
  }
  const response = await fetchWebMutation("/api/v1/worlds", {
    method: "POST",
    headers: {
      Accept: "application/json",
      "Content-Type": "application/json",
    },
    body: JSON.stringify(body),
  }, { generation });
  if (response.status === 400 || response.status === 422) {
    const error = new Error("validation");
    error.code = "validation";
    throw error;
  }
  if (response.status !== 201) throw await webResponseError(response, { generation });
  const result = await webJSONResponse(response, { generation });
  const keys = result && typeof result === "object" && !Array.isArray(result)
    ? Object.keys(result).sort()
    : [];
  if (
    keys.length < 2
    || !keys.includes("id")
    || !keys.includes("name")
    || keys.some((key) => !["id", "name", "templateID"].includes(key))
    || !isExactID(result.id)
    || typeof result.name !== "string"
    || Array.from(result.name).length > 128
    || result.name.includes("\n")
    || result.name.includes("\r")
    || (result.templateID !== undefined && result.templateID !== null && !strictWebString(result.templateID, 256))
  ) {
    throw responseInvalidError();
  }
  return result;
}

function isVisualIdentity(value) {
  return (
    value
    && typeof value === "object"
    && !Array.isArray(value)
    && Object.keys(value).sort().join(",") === "colorIndex,shapeIndex"
    && Number.isInteger(value.shapeIndex)
    && value.shapeIndex >= 0
    && value.shapeIndex < SHAPES.length
    && Number.isInteger(value.colorIndex)
    && value.colorIndex >= 0
    && value.colorIndex < COLORS.length
  );
}

function isAgentDisplayName(value) {
  return (
    typeof value === "string"
    && Array.from(value).length > 0
    && Array.from(value).length <= 128
    && !value.includes("\n")
    && !value.includes("\r")
  );
}

async function requestWorldAgentOptions(worldID, offset, signal) {
  const generation = state.webLifecycleGeneration;
  const suffix = offset ? `&offset=${offset}` : "";
  const result = await requestJSON(`/api/v1/world-agents?world=${encodeURIComponent(worldID)}${suffix}`, { generation, signal });
  requireWebGeneration(generation);
  const keys = result && typeof result === "object" && !Array.isArray(result)
    ? Object.keys(result).sort()
    : [];
  const validStates = new Set(["available", "present", "assignedElsewhere"]);
  if (
    !["agents,worldID", "agents,page,worldID"].includes(keys.join(","))
    || result.worldID !== worldID
    || !Array.isArray(result.agents)
    || !validChoicePage(result.page, result.agents.length, offset)
  ) {
    throw responseInvalidError();
  }
  const seen = new Set();
  for (const agent of result.agents) {
    const agentKeys = agent && typeof agent === "object" && !Array.isArray(agent)
      ? Object.keys(agent).sort()
      : [];
    if (
      agentKeys.join(",") !== "id,name,state,visual"
      || !isExactID(agent.id)
      || seen.has(agent.id)
      || !isAgentDisplayName(agent.name)
      || !validStates.has(agent.state)
      || !isVisualIdentity(agent.visual)
    ) {
      throw responseInvalidError();
    }
    seen.add(agent.id);
  }
  return result;
}

async function requestWorldAgentAddition(payload) {
  requireWebAction();
  const generation = state.webLifecycleGeneration;
  const response = await fetchWebMutation("/api/v1/world-agents", {
    method: "POST",
    headers: {
      Accept: "application/json",
      "Content-Type": "application/json",
    },
    body: JSON.stringify(payload),
  }, { generation });
  if (response.status === 400 || response.status === 422) {
    const error = new Error("validation");
    error.code = "validation";
    throw error;
  }
  if (response.status === 409) {
    const error = new Error("conflict");
    error.code = "conflict";
    throw error;
  }
  if (response.status !== 201) throw await webResponseError(response, { generation });
  const result = await webJSONResponse(response, { generation });
  const keys = result && typeof result === "object" && !Array.isArray(result)
    ? Object.keys(result).sort()
    : [];
  const validCoordinate = (value) => (
    value
    && typeof value === "object"
    && !Array.isArray(value)
    && Object.keys(value).sort().join(",") === "x,y"
    && Number.isSafeInteger(value.x)
    && Number.isSafeInteger(value.y)
  );
  if (
    keys.join(",") !== "actual,adapted,agentID,name,requested,worldID"
    || result.worldID !== payload.worldID
    || result.agentID !== payload.agentID
    || !isAgentDisplayName(result.name)
    || typeof result.adapted !== "boolean"
    || !validCoordinate(result.requested)
    || !validCoordinate(result.actual)
  ) {
    throw responseInvalidError();
  }
  return result;
}

function closeActiveSurface({ restoreFocus = true } = {}) {
  const active = state.activeSurface;
  if (!active) return;
  active.panel.hidden = true;
  active.trigger.setAttribute("aria-expanded", "false");
  state.activeSurface = null;
  if (restoreFocus) active.trigger.focus({ preventScroll: true });
}

function openSurface(trigger, panel, { focusFirst = true, focusPanel = false } = {}) {
  if (state.activeSurface?.panel === panel) {
    closeActiveSurface();
    return;
  }
  closeActiveSurface({ restoreFocus: false });
  panel.hidden = false;
  trigger.setAttribute("aria-expanded", "true");
  state.activeSurface = { trigger, panel };
  if (focusPanel) {
    panel.focus({ preventScroll: true });
  } else if (focusFirst && panel.getAttribute("role") === "menu") {
    const first = menuItems(panel)[0];
    first?.focus({ preventScroll: true });
  }
}

function menuItems(menu) {
  return Array.from(menu.querySelectorAll("[role^='menuitem']")).filter(
    (item) => !item.disabled && item.getAttribute("aria-disabled") !== "true",
  );
}

function menuKeyboard(event) {
  const menu = event.currentTarget;
  if (event.key === "Escape") {
    event.preventDefault();
    // The containing dialog has its own Escape handler on document.
    event.stopPropagation();
    closeActiveSurface();
    return;
  }
  const items = menuItems(menu);
  if (!items.length) return;
  const current = items.indexOf(document.activeElement);
  let target = null;
  if (event.key === "ArrowDown") target = items[(current + 1 + items.length) % items.length];
  if (event.key === "ArrowUp") target = items[(current - 1 + items.length) % items.length];
  if (event.key === "Home") target = items[0];
  if (event.key === "End") target = items[items.length - 1];
  if (target) {
    event.preventDefault();
    target.focus();
  }
  if ((event.key === "Enter" || event.key === " ") && current >= 0) {
    event.preventDefault();
    items[current].click();
  }
}

function wireSurface(trigger, panel, options) {
  trigger.addEventListener("click", () => openSurface(trigger, panel, options));
  panel.addEventListener("keydown", menuKeyboard);
}

function worldAPIPath(route = currentRoute()) {
  const parameters = new URLSearchParams();
  if (route.world) parameters.set("world", route.world);
  if (route.container) parameters.set("container", route.container);
  if (route.focus) parameters.set("focus", route.focus);
  const query = parameters.toString();
  return query ? `/api/v1/world?${query}` : "/api/v1/world";
}

function worldObjectIndexAPIPath(worldID, { cursor = null, limit = 128 } = {}) {
  if (!isExactID(worldID)) throw responseInvalidError();
  const parameters = new URLSearchParams({ world: worldID, limit: String(limit) });
  if (cursor) parameters.set("cursor", cursor);
  return `/api/v1/world-objects?${parameters.toString()}`;
}

async function requestWorldObjectIndexPage(worldID, { cursor = null, limit = 128, generation = state.webLifecycleGeneration } = {}) {
  const payload = await requestJSON(worldObjectIndexAPIPath(worldID, { cursor, limit }), { generation });
  requireWebGeneration(generation);
  const page = normalizedWorldObjectIndexPage(payload);
  if (page.state === "available" && page.worldID !== worldID) throw responseInvalidError();
  return page;
}

function normalizedWorldSnapshot(value) {
  if (!value || typeof value !== "object" || Array.isArray(value)) {
    throw responseInvalidError();
  }
  const allowedKeys = new Set([
    "state",
    "message",
    "worlds",
    "currentWorldID",
    "selectedWorldID",
    "worldName",
    "container",
    "focusedAgentID",
    "primaryAgents",
    "otherAgents",
    "usingObjects",
    "objects",
    "objectIndex",
    "selectableObjects",
    "notifications",
    "reports",
    "inventoryObjectCount",
    "concreteObjectCount",
    "availability",
  ]);
  if (Object.keys(value).some((key) => !allowedKeys.has(key))) throw responseInvalidError();
  const text = (candidate, maximum = 1024) => (
    typeof candidate === "string" && candidate.length <= maximum
  );
  const string = (candidate, maximum = 1024) => text(candidate, maximum) && candidate.length > 0;
  const count = (candidate, maximum = 1_000_000) => (
    Number.isSafeInteger(candidate) && candidate >= 0 && candidate <= maximum
  );
  const optionalID = (candidate) => candidate === undefined || candidate === null || isExactID(candidate);
  const coordinate = (candidate) => (
    candidate
    && typeof candidate === "object"
    && !Array.isArray(candidate)
    && Number.isSafeInteger(candidate.x)
    && Number.isSafeInteger(candidate.y)
  );
  const boundedJSON = (candidate, depth = 0) => {
    if (depth > 4) return false;
    if (candidate === null || typeof candidate === "boolean") return true;
    if (typeof candidate === "string") return text(candidate, 256 * 1024);
    if (typeof candidate === "number") return Number.isFinite(candidate);
    if (Array.isArray(candidate)) return candidate.length <= 64 && candidate.every((entry) => boundedJSON(entry, depth + 1));
    if (typeof candidate === "object") {
      const keys = Object.keys(candidate);
      return keys.length <= 64 && keys.every((key) => string(key, 128))
        && keys.every((key) => boundedJSON(candidate[key], depth + 1));
    }
    return false;
  };
  const stateValues = new Set(["available", "empty", "unavailable"]);
  if (value.notifications !== undefined && value.reports !== undefined) {
    throw responseInvalidError();
  }
  const notifications = Array.isArray(value.notifications)
    ? value.notifications
    : value.reports;
  const usingObjects = Array.isArray(value.usingObjects) ? value.usingObjects : [];
  const hasCanonicalObjectIndex = Array.isArray(value.objectIndex)
    || Array.isArray(value.selectableObjects);
  const objectIndex = Array.isArray(value.objectIndex)
    ? value.objectIndex
    : (Array.isArray(value.selectableObjects) ? value.selectableObjects : []);
  const selectableObjects = Array.isArray(value.selectableObjects)
    ? value.selectableObjects
    : objectIndex;
  const concreteObjectCount = value.concreteObjectCount === undefined
    ? objectIndex.length
    : value.concreteObjectCount;
  if (!stateValues.has(value.state) || !Array.isArray(value.worlds)
    || !Array.isArray(value.primaryAgents) || !Array.isArray(value.otherAgents)
    || !Array.isArray(usingObjects) || !Array.isArray(value.objects)
    || (hasCanonicalObjectIndex && (!Array.isArray(objectIndex) || !Array.isArray(selectableObjects)))
    || !Array.isArray(notifications)
    || !optionalID(value.currentWorldID) || !optionalID(value.selectedWorldID)
    || !optionalID(value.focusedAgentID)
    || !((value.message === undefined || value.message === null) ? true : text(value.message, 2048))
    || !((value.worldName === undefined || value.worldName === null) ? true : string(value.worldName, 128))
    || !count(value.inventoryObjectCount)
    || !count(concreteObjectCount) || concreteObjectCount < objectIndex.length
    || value.worlds.length > 128 || value.primaryAgents.length > 128
    || value.otherAgents.length > 128 || usingObjects.length > 256 || value.objects.length > 256
    || objectIndex.length > 2_048 || selectableObjects.length > 2_048
    || notifications.length > 32
  ) throw responseInvalidError();

  const worldIDs = new Set();
  if (!value.worlds.every((world) => (
    world && typeof world === "object" && !Array.isArray(world)
    && isExactID(world.id) && string(world.name, 128) && typeof world.isCurrent === "boolean"
    && !worldIDs.has(world.id) && (worldIDs.add(world.id) || true)
  ))) throw responseInvalidError();
  if (value.currentWorldID && !worldIDs.has(value.currentWorldID)) throw responseInvalidError();
  if (value.selectedWorldID && !worldIDs.has(value.selectedWorldID)) throw responseInvalidError();

  const validContainer = value.container !== undefined && value.container !== null
    && typeof value.container === "object" && !Array.isArray(value.container)
    && isExactID(value.container.id) && string(value.container.name, 128)
    && string(value.container.path, 1024) && optionalID(value.container.parentContainerID);
  if (value.container !== undefined && value.container !== null && !validContainer) {
    throw responseInvalidError();
  }

  const availability = value.availability === undefined
    ? { state: "ready", issues: [] }
    : value.availability;
  if (
    !strictWebObject(availability)
    || Object.keys(availability).some((key) => !["state", "issues"].includes(key))
    || !["ready", "degraded"].includes(availability.state)
    || !Array.isArray(availability.issues)
    || availability.issues.length > 32
    || !availability.issues.every((issue) => (
      strictWebObject(issue)
      && Object.keys(issue).every((key) => ["code", "scope", "subjectID"].includes(key))
      && strictWebString(issue.code, 64)
      && strictWebString(issue.scope, 64)
      && (issue.subjectID === undefined || issue.subjectID === null || strictWebString(issue.subjectID, 128))
    ))
    || (availability.state === "ready" && availability.issues.length > 0)
  ) throw responseInvalidError();

  // An available response is actionable only when it names both the selected
  // world and the exact container that was projected. Treating a partial
  // success as an empty World would silently discard the server's degraded
  // metadata and can send commands to the wrong context.
  if (value.state === "available" && (!isExactID(value.selectedWorldID) || !validContainer)) {
    throw responseInvalidError();
  }

  const agentIDs = new Set();
  const validAgent = (agent) => (
    agent && typeof agent === "object" && !Array.isArray(agent)
    && isExactID(agent.id) && string(agent.name, 128) && isExactID(agent.containerID)
    && coordinate(agent.coordinate) && string(agent.path, 1024)
    && isVisualIdentity(agent.visual) && typeof agent.isFocused === "boolean"
    && (agent.primaryHeldObject === undefined || agent.primaryHeldObject === null
      || (agent.primaryHeldObject && typeof agent.primaryHeldObject === "object"
        && !Array.isArray(agent.primaryHeldObject) && isVisualIdentity(agent.primaryHeldObject.visual)))
    && !agentIDs.has(agent.id) && (agentIDs.add(agent.id) || true)
  );
  if (!value.primaryAgents.every(validAgent) || !value.otherAgents.every(validAgent)) {
    throw responseInvalidError();
  }
  const validObject = (object) => {
    if (
      !object || typeof object !== "object" || Array.isArray(object)
      || !isExactID(object.id) || !string(object.name, 256) || !string(object.type, 256)
      || !text(object.summary, 2048)
      || (object.coordinate !== undefined && object.coordinate !== null && !coordinate(object.coordinate))
      || typeof object.hasContainer !== "boolean" || typeof object.canMove !== "boolean"
      || !string(object.path, 1024) || !isVisualIdentity(object.visual)
    ) return false;
    const optionalIDs = [
      "parentID", "ownerID", "containerID", "agentID", "sourceID", "sourceId", "inventoryObjectID",
      "inventoryObjectId", "inventorySourceID", "inventorySourceId", "sourceObjectID", "lineageID",
    ];
    if (optionalIDs.some((key) => object[key] !== undefined && object[key] !== null && !isExactID(object[key]))) return false;
    const optionalTextKeys = [
      "owner", "locationKind", "deleteBlockReason", "attachmentRole", "location",
      "definitionID", "definitionHash", "definitionNodeKey", "materializationOperationID", "materializationReason",
    ];
    if (optionalTextKeys.some((key) => object[key] !== undefined && object[key] !== null && !text(object[key], 256))) return false;
    if (object.sourceRevision !== undefined && object.sourceRevision !== null
      && (!Number.isSafeInteger(object.sourceRevision) || object.sourceRevision < 0)) return false;
    const optionalBooleanKeys = [
      "pinEligible", "deleteEligible", "fixedAttachment", "canDelete", "canDrop", "isHeld",
      "isNested", "isDropped", "isUsing", "anchored",
    ];
    if (optionalBooleanKeys.some((key) => object[key] !== undefined && object[key] !== null && typeof object[key] !== "boolean")) return false;
    if (object.custodyState !== undefined && object.custodyState !== null && !text(object.custodyState, 128)) return false;
    if (object.lineage !== undefined && object.lineage !== null && !boundedJSON(object.lineage)) return false;
    return true;
  };
  const objectIDs = new Set();
  if (!value.objects.every((object) => validObject(object) && !objectIDs.has(object.id) && (objectIDs.add(object.id) || true))) {
    throw responseInvalidError();
  }
  const usingObjectIDs = new Set();
  if (!usingObjects.every((object) => validObject(object)
    && !usingObjectIDs.has(object.id) && (usingObjectIDs.add(object.id) || true))) {
    throw responseInvalidError();
  }
  const indexIDs = new Set();
  if (!objectIndex.every((object) => validObject(object)
    && !indexIDs.has(object.id) && (indexIDs.add(object.id) || true))) {
    throw responseInvalidError();
  }
  const selectableIDs = new Set();
  if (!selectableObjects.every((object) => validObject(object)
    && !selectableIDs.has(object.id) && (selectableIDs.add(object.id) || true))) {
    throw responseInvalidError();
  }
  if (!notifications.every((report) => (
    report && typeof report === "object" && !Array.isArray(report)
    && isExactID(report.id) && string(report.timestamp, 128) && isExactID(report.worldID)
    && isExactID(report.objectID) && isExactID(report.inventoryObjectID)
    && Number.isSafeInteger(report.inventoryRevision) && report.inventoryRevision >= 0
    && (report.source === undefined || ["object", "restock"].includes(report.source))
    && string(report.type, 128) && text(report.title, 8_192) && text(report.body, 1_048_576)
    && boundedJSON(report.payload)
    && (report.sourceMetadata === undefined || boundedJSON(report.sourceMetadata))
  ))) throw responseInvalidError();
  // Keep the old in-memory spelling as an alias for legacy rendering code;
  // the transport and all new callers use `notifications`.
  const canonicalIndexFields = hasCanonicalObjectIndex
    ? { objectIndex, selectableObjects }
    : { objectIndex: undefined, selectableObjects: undefined };
  return {
    ...value,
    usingObjects,
    ...canonicalIndexFields,
    notifications,
    reports: notifications,
    concreteObjectCount,
    availability,
  };
}

const WEB_MANAGEMENT_KINDS = new Set(["text", "integer", "decimal", "boolean", "choice", "url", "path", "secret"]);
// Management controls are declared by the Object SDK.  Keep this allow-list
// deliberately small so a package cannot smuggle arbitrary host UI through
// the Web contract; an omitted control remains valid for old manifests and is
// resolved from `kind` by the compatibility path.
const WEB_MANAGEMENT_CONTROLS = new Set([
  "short_text", "long_text", "integer", "decimal", "toggle", "select",
  "autocomplete", "list", "navigation", "object_selector", "secret",
]);
const WEB_MANAGEMENT_SCOPES = new Set(["inventory", "world", "both"]);
const WEB_MANAGEMENT_SOURCES = new Set(["summary", "configuration", "state"]);

function strictWebString(value, maximum = 1024, { empty = false } = {}) {
  return typeof value === "string"
    && (empty || value.length > 0)
    && Array.from(value).length <= maximum
    && !value.includes("\0");
}

function strictWebObject(value) {
  return value && typeof value === "object" && !Array.isArray(value);
}

function strictWebMap(value, item, maximum = 64) {
  return strictWebObject(value)
    && Object.keys(value).length <= maximum
    && Object.keys(value).every((key) => strictWebString(key, 128))
    && Object.entries(value).every(([key, entry]) => item(entry, key));
}

function strictWebJSON(value, depth = 0) {
  if (depth > 4) return false;
  if (value === null || typeof value === "boolean") return true;
  if (typeof value === "string") return Array.from(value).length <= 256 * 1024;
  if (typeof value === "number") return Number.isFinite(value);
  if (Array.isArray(value)) return value.length <= 128 && value.every((entry) => strictWebJSON(entry, depth + 1));
  if (strictWebObject(value)) {
    const keys = Object.keys(value);
    return keys.length <= 128
      && keys.every((key) => strictWebString(key, 128))
      && keys.every((key) => strictWebJSON(value[key], depth + 1));
  }
  return false;
}

function strictWebKindMap(value, allowedKeys = null) {
  return strictWebMap(
    value,
    (entry, key) => (!allowedKeys || allowedKeys.has(key)) && WEB_MANAGEMENT_KINDS.has(entry),
  );
}

function strictWebManagementResultSchema(value, depth = 0) {
  if (!strictWebObject(value) || depth > 8) return false;
  const type = value.type;
  if (type === "scalar") {
    return Object.keys(value).sort().join(",") === "kind,type"
      && WEB_MANAGEMENT_KINDS.has(value.kind)
      && value.kind !== "secret";
  }
  if (type === "array") {
    return Object.keys(value).sort().join(",") === "element,type"
      && strictWebManagementResultSchema(value.element, depth + 1);
  }
  if (type === "object") {
    if (Object.keys(value).sort().join(",") !== "fields,type"
      || !strictWebObject(value.fields)
      || Object.keys(value.fields).length > 32) return false;
    return Object.entries(value.fields).every(([key, schema]) => (
      strictWebString(key, 128)
      && strictWebManagementResultSchema(schema, depth + 1)
    ));
  }
  return false;
}

function strictWebManagementCompletion(value) {
  if (!strictWebObject(value)) return false;
  const keys = Object.keys(value).sort().join(",");
  return keys === "caseSensitive,maximumSuggestions,minimumCharacters"
    && Number.isSafeInteger(value.minimumCharacters)
    && value.minimumCharacters >= 0
    && value.minimumCharacters <= 1_048_576
    && Number.isSafeInteger(value.maximumSuggestions)
    && value.maximumSuggestions > 0
    && value.maximumSuggestions <= 64
    && typeof value.caseSensitive === "boolean";
}

function strictWebManagementField(field) {
  if (!strictWebObject(field) || !strictWebString(field.id, 128)) return false;
  const allowed = new Set([
    "id", "label", "summary", "kind", "control", "valueShape", "optionSource", "completion",
    "required", "deployable", "defaultValue", "choices", "minimum", "maximum",
    "minimumCharacters", "maximumCharacters", "currentValue", "effectiveValue", "valueSource", "credentialSource",
  ]);
  if (Object.keys(field).some((key) => !allowed.has(key))) return false;
  if (!strictWebString(field.label, 256) || !strictWebString(field.summary, 1024, { empty: true })) return false;
  if (!WEB_MANAGEMENT_KINDS.has(field.kind) || typeof field.required !== "boolean" || typeof field.deployable !== "boolean") return false;
  if (field.control !== undefined && field.control !== null
    && (!strictWebString(field.control, 64) || !WEB_MANAGEMENT_CONTROLS.has(field.control))) return false;
  if (field.valueShape !== undefined && field.valueShape !== null
    && !["scalar", "repeated"].includes(field.valueShape)) return false;
  if (field.optionSource !== undefined && field.optionSource !== null
    && !["static", "dynamic"].includes(field.optionSource)) return false;
  if (field.completion !== undefined && field.completion !== null
    && !strictWebManagementCompletion(field.completion)) return false;
  if (!Array.isArray(field.choices) || field.choices.length > 64 || !field.choices.every((choice) => strictWebString(choice, 256)) || new Set(field.choices).size !== field.choices.length) return false;
  if (field.kind === "choice" && field.choices.length === 0 && field.optionSource !== "dynamic") return false;
  if (!(field.kind === "choice" || ["select", "autocomplete"].includes(field.control))
    && field.choices.length !== 0) return false;
  if (field.defaultValue !== undefined && field.defaultValue !== null && (!strictWebJSON(field.defaultValue) || field.kind === "secret")) return false;
  if (field.currentValue !== undefined && field.currentValue !== null && (!strictWebJSON(field.currentValue) || field.kind === "secret")) return false;
  if (field.effectiveValue !== undefined && field.effectiveValue !== null && (!strictWebJSON(field.effectiveValue) || field.kind === "secret")) return false;
  if (field.valueSource !== undefined && field.valueSource !== null && !["stored", "inherited_from_general", "default", "redacted", "absent"].includes(field.valueSource)) return false;
  if (field.credentialSource !== undefined && field.credentialSource !== null
    && !["local", "general", "cleared", "absent"].includes(field.credentialSource)) return false;
  if (field.kind !== "secret" && field.credentialSource !== undefined && field.credentialSource !== null) return false;
  if (field.valueSource === "redacted" && (field.currentValue !== undefined && field.currentValue !== null || field.effectiveValue !== undefined && field.effectiveValue !== null)) return false;
  if (field.minimum !== undefined && field.minimum !== null && !Number.isFinite(field.minimum)) return false;
  if (field.maximum !== undefined && field.maximum !== null && !Number.isFinite(field.maximum)) return false;
  if (field.minimum !== undefined && field.maximum !== undefined && field.minimum !== null && field.maximum !== null && field.minimum > field.maximum) return false;
  for (const key of ["minimumCharacters", "maximumCharacters"]) {
    if (field[key] !== undefined && field[key] !== null && (!Number.isSafeInteger(field[key]) || field[key] < 0 || field[key] > 1_048_576)) return false;
  }
  if (field.minimumCharacters !== undefined && field.maximumCharacters !== undefined && field.minimumCharacters !== null && field.maximumCharacters !== null && field.minimumCharacters > field.maximumCharacters) return false;
  return true;
}

const WEB_MANAGEMENT_REGION_ROLES = new Set([
  "context", "navigation", "collection", "detail", "composer",
]);

function strictWebManagementPresentation(value, { actionIDs, viewIDs }) {
  if (!strictWebObject(value) || Object.keys(value).sort().join(",") !== "regions") return false;
  if (!Array.isArray(value.regions) || value.regions.length > 8) return false;
  const regionIDs = new Set();
  const roles = new Set();
  for (const region of value.regions) {
    if (!strictWebObject(region)) return false;
    const allowed = new Set(["id", "role", "view_id", "action_id"]);
    if (Object.keys(region).some((key) => !allowed.has(key))) return false;
    if (!strictWebString(region.id, 128) || regionIDs.has(region.id)) return false;
    if (!WEB_MANAGEMENT_REGION_ROLES.has(region.role) || roles.has(region.role)) return false;
    const viewID = region.view_id;
    const actionID = region.action_id;
    if ((viewID === undefined || viewID === null) && (actionID === undefined || actionID === null)) return false;
    if (viewID !== undefined && viewID !== null
      && (!strictWebString(viewID, 128) || !viewIDs.has(viewID))) return false;
    if (actionID !== undefined && actionID !== null
      && (!strictWebString(actionID, 128) || !actionIDs.has(actionID))) return false;
    regionIDs.add(region.id);
    roles.add(region.role);
  }
  return true;
}

function strictWebManagementContract(value) {
  if (!strictWebObject(value)) return false;
  // Inventory Config contracts have a `fields` array. World objects expose
  // only their Human Using surface, so their contract deliberately omits
  // Config fields and contains actions/views/notifications only. Keep the
  // distinction structural: an absent field list is valid only for the
  // world-shaped contract, never as a way to bypass field validation on an
  // Inventory response.
  const hasFields = Object.prototype.hasOwnProperty.call(value, "fields");
  const allowedKeys = new Set([
    "actions", "views", "notifications", "reports", "presentation",
    ...(hasFields ? ["fields"] : []),
  ]);
  if (Object.keys(value).some((key) => !allowedKeys.has(key))) return false;
  if (!Object.prototype.hasOwnProperty.call(value, "actions")
    || !Object.prototype.hasOwnProperty.call(value, "views")) return false;
  const notificationValues = Array.isArray(value.notifications) ? value.notifications : value.reports;
  if (!Array.isArray(notificationValues)) return false;
  if (value.notifications !== undefined && value.reports !== undefined) return false;
  if (!["actions", "views"].every((key) => Array.isArray(value[key]) && value[key].length <= 512)
    || (hasFields && (!Array.isArray(value.fields) || value.fields.length > 512))
    || notificationValues.length > 512) return false;

  if (hasFields) {
    const fieldIDs = new Set();
    for (const field of value.fields) {
    if (!strictWebManagementField(field) || fieldIDs.has(field.id)) return false;
    fieldIDs.add(field.id);
    const allowed = new Set([
      "id", "label", "summary", "kind", "control", "valueShape", "optionSource", "completion",
      "required", "deployable", "defaultValue", "choices",
      "minimum", "maximum", "minimumCharacters", "maximumCharacters",
      "currentValue", "effectiveValue", "valueSource", "credentialSource",
    ]);
    if (Object.keys(field).some((key) => !allowed.has(key))) return false;
    if (!strictWebString(field.label, 256) || !strictWebString(field.summary, 1024, { empty: true })) return false;
    if (!WEB_MANAGEMENT_KINDS.has(field.kind) || typeof field.required !== "boolean" || typeof field.deployable !== "boolean") return false;
    if (field.control !== undefined && field.control !== null
      && (!strictWebString(field.control, 64) || !WEB_MANAGEMENT_CONTROLS.has(field.control))) return false;
    if (field.valueShape !== undefined && field.valueShape !== null
      && !["scalar", "repeated"].includes(field.valueShape)) return false;
    if (field.optionSource !== undefined && field.optionSource !== null
      && !["static", "dynamic"].includes(field.optionSource)) return false;
    if (field.completion !== undefined && field.completion !== null
      && !strictWebManagementCompletion(field.completion)) return false;
    if (!Array.isArray(field.choices) || field.choices.length > 64 || !field.choices.every((choice) => strictWebString(choice, 256)) || new Set(field.choices).size !== field.choices.length) return false;
    if (field.kind === "choice" && field.choices.length === 0 && field.optionSource !== "dynamic") return false;
    if (!(["choice", "select", "autocomplete"].includes(field.kind)
      || ["select", "autocomplete"].includes(field.control))
      && field.choices.length !== 0) return false;
    if (field.defaultValue !== undefined && field.defaultValue !== null && (!strictWebJSON(field.defaultValue) || field.kind === "secret")) return false;
    if (field.currentValue !== undefined && field.currentValue !== null && (!strictWebJSON(field.currentValue) || field.kind === "secret")) return false;
    if (field.effectiveValue !== undefined && field.effectiveValue !== null && (!strictWebJSON(field.effectiveValue) || field.kind === "secret")) return false;
    if (field.valueSource !== undefined && field.valueSource !== null && !["stored", "inherited_from_general", "default", "redacted", "absent"].includes(field.valueSource)) return false;
    if (field.credentialSource !== undefined && field.credentialSource !== null
      && !["local", "general", "cleared", "absent"].includes(field.credentialSource)) return false;
    if (field.kind !== "secret" && field.credentialSource !== undefined && field.credentialSource !== null) return false;
    if (field.valueSource === "redacted" && (field.currentValue !== undefined && field.currentValue !== null || field.effectiveValue !== undefined && field.effectiveValue !== null)) return false;
    if (field.minimum !== undefined && field.minimum !== null && !Number.isFinite(field.minimum)) return false;
    if (field.maximum !== undefined && field.maximum !== null && !Number.isFinite(field.maximum)) return false;
    if (field.minimum !== undefined && field.maximum !== undefined && field.minimum !== null && field.maximum !== null && field.minimum > field.maximum) return false;
    for (const key of ["minimumCharacters", "maximumCharacters"]) {
      if (field[key] !== undefined && field[key] !== null && (!Number.isSafeInteger(field[key]) || field[key] < 0 || field[key] > 1_048_576)) return false;
    }
    if (field.minimumCharacters !== undefined && field.maximumCharacters !== undefined && field.minimumCharacters !== null && field.maximumCharacters !== null && field.minimumCharacters > field.maximumCharacters) return false;
    }
  }

  const actionIDs = new Set();
  for (const action of value.actions) {
    if (!strictWebObject(action) || !strictWebString(action.id, 128) || actionIDs.has(action.id)) return false;
    actionIDs.add(action.id);
    const allowed = new Set(["id", "summary", "parameters", "inputFields", "inputTypes", "inputDefaults", "inputChoices", "mutating", "requiredCapabilityIDs", "scope", "result", "usingOperationID"]);
    if (Object.keys(action).some((key) => !allowed.has(key))) return false;
    if (!strictWebString(action.summary, 1024, { empty: true }) || !Array.isArray(action.parameters) || action.parameters.length > 32 || !action.parameters.every((parameter) => strictWebString(parameter, 128)) || new Set(action.parameters).size !== action.parameters.length) return false;
    const parameters = new Set(action.parameters);
    if (action.inputFields !== undefined && action.inputFields !== null) {
      if (!Array.isArray(action.inputFields) || action.inputFields.length > 32) return false;
      const inputFieldIDs = new Set();
      if (!action.inputFields.every((field) => strictWebManagementField(field)
        && parameters.has(field.id)
        && !inputFieldIDs.has(field.id)
        && (inputFieldIDs.add(field.id) || true))) return false;
    }
    if (!strictWebKindMap(action.inputTypes, parameters)) return false;
    if (!strictWebMap(action.inputDefaults, (entry, key) => parameters.has(key) && strictWebJSON(entry), 32)) return false;
    if (!strictWebMap(action.inputChoices, (entry, key) => parameters.has(key) && Array.isArray(entry) && entry.length <= 64 && entry.every((choice) => strictWebString(choice, 256)) && new Set(entry).size === entry.length, 32)) return false;
    if (typeof action.mutating !== "boolean" || !WEB_MANAGEMENT_SCOPES.has(action.scope)) return false;
    if (!Array.isArray(action.requiredCapabilityIDs) || action.requiredCapabilityIDs.length > 32 || !action.requiredCapabilityIDs.every((id) => strictWebString(id, 128)) || new Set(action.requiredCapabilityIDs).size !== action.requiredCapabilityIDs.length) return false;
    if (action.usingOperationID !== undefined && action.usingOperationID !== null
      && !strictWebString(action.usingOperationID, 128)) return false;
    if (!strictWebKindMap(action.result)) return false;
  }

  const viewIDs = new Set();
  for (const view of value.views) {
    if (!strictWebObject(view) || !strictWebString(view.id, 128) || viewIDs.has(view.id)) return false;
    viewIDs.add(view.id);
    const allowed = new Set(["id", "summary", "source", "scope", "result", "resultSchema"]);
    if (Object.keys(view).some((key) => !allowed.has(key))) return false;
    if (!strictWebString(view.summary, 1024, { empty: true }) || !WEB_MANAGEMENT_SOURCES.has(view.source) || !WEB_MANAGEMENT_SCOPES.has(view.scope) || !strictWebKindMap(view.result)) return false;
    if (view.resultSchema !== undefined && view.resultSchema !== null
      && !strictWebManagementResultSchema(view.resultSchema)) return false;
  }

  const reportTypes = new Set();
  for (const report of notificationValues) {
    if (!strictWebObject(report) || !strictWebString(report.type, 128) || reportTypes.has(report.type)) return false;
    reportTypes.add(report.type);
    const allowed = new Set(["type", "summary", "maximumTitleCharacters", "maximumBodyCharacters", "maximumPayloadBytes", "payload"]);
    if (Object.keys(report).some((key) => !allowed.has(key))) return false;
    if (!strictWebString(report.summary, 1024, { empty: true }) || !Number.isSafeInteger(report.maximumTitleCharacters) || report.maximumTitleCharacters < 1 || report.maximumTitleCharacters > 8192 || !Number.isSafeInteger(report.maximumBodyCharacters) || report.maximumBodyCharacters < 1 || report.maximumBodyCharacters > 1_048_576) return false;
    if (report.maximumPayloadBytes !== undefined && report.maximumPayloadBytes !== null && (!Number.isSafeInteger(report.maximumPayloadBytes) || report.maximumPayloadBytes < 1 || report.maximumPayloadBytes > 1_048_576)) return false;
    if (!strictWebKindMap(report.payload)) return false;
  }
  if (value.presentation !== undefined && value.presentation !== null
    && !strictWebManagementPresentation(value.presentation, { actionIDs, viewIDs })) return false;
  return true;
}

function validObjectWorkspace(value) {
  if (!strictWebObject(value)) return false;
  const keys = Object.keys(value);
  if (keys.some((key) => !["title", "summary", "regions", "selectedRegionID"].includes(key))) return false;
  if (value.title !== undefined && value.title !== null && !strictWebString(value.title, 256)) return false;
  if (value.summary !== undefined && value.summary !== null && !strictWebString(value.summary, 2_048, { empty: true })) return false;
  if (value.selectedRegionID !== undefined && value.selectedRegionID !== null && !strictWebString(value.selectedRegionID, 128)) return false;
  if (!Array.isArray(value.regions) || value.regions.length > 8) return false;
  const regionIDs = new Set();
  return value.regions.every((region) => {
    if (!strictWebObject(region)) return false;
    const regionKeys = Object.keys(region);
    if (regionKeys.some((key) => !["id", "label", "kind", "summary", "items", "selectedItemID", "actions"].includes(key))) return false;
    if (!strictWebString(region.id, 128) || regionIDs.has(region.id)) return false;
    regionIDs.add(region.id);
    if (!strictWebString(region.label, 256)) return false;
    if (region.kind !== undefined && region.kind !== null && !strictWebString(region.kind, 64)) return false;
    if (region.summary !== undefined && region.summary !== null && !strictWebString(region.summary, 1_024, { empty: true })) return false;
    if (region.selectedItemID !== undefined && region.selectedItemID !== null && !strictWebString(region.selectedItemID, 256)) return false;
    if (!Array.isArray(region.items) || region.items.length > 256 || !region.items.every((item) => strictWebJSON(item))) return false;
    if (region.actions !== undefined && region.actions !== null && (!Array.isArray(region.actions) || region.actions.length > 32 || !region.actions.every((item) => strictWebJSON(item)))) return false;
    return true;
  });
}

function normalizedObjectSnapshot(value) {
  if (!value || typeof value !== "object" || Array.isArray(value)) throw responseInvalidError();
  const topLevelKeys = Object.keys(value).sort();
  const allowedKeys = new Set(["state", "message", "worldID", "object", "interface", "availability"]);
  if (topLevelKeys.some((key) => !allowedKeys.has(key))) throw responseInvalidError();
  if (!["available", "unavailable"].includes(value.state)) throw responseInvalidError();
  if (value.state === "available" && !isExactID(value.worldID)) throw responseInvalidError();
  if (value.worldID !== undefined && value.worldID !== null && !isExactID(value.worldID)) throw responseInvalidError();
  if (value.message !== undefined && value.message !== null
    && (typeof value.message !== "string" || value.message.length > 2048)) throw responseInvalidError();
  const availability = value.availability === undefined
    ? { state: "ready", issues: [] }
    : value.availability;
  if (
    !strictWebObject(availability)
    || Object.keys(availability).some((key) => !["state", "issues"].includes(key))
    || !["ready", "degraded"].includes(availability.state)
    || !Array.isArray(availability.issues)
    || availability.issues.length > 32
    || !availability.issues.every((issue) => (
      strictWebObject(issue)
      && ["code", "scope", "subjectID"].every((key) => key in issue || key === "subjectID")
      && Object.keys(issue).every((key) => ["code", "scope", "subjectID"].includes(key))
      && strictWebString(issue.code, 64)
      && strictWebString(issue.scope, 64)
      && (issue.subjectID === undefined || issue.subjectID === null || strictWebString(issue.subjectID, 128))
    ))
    || (availability.state === "ready" && availability.issues.length > 0)
  ) throw responseInvalidError();
  if (value.interface !== undefined && value.interface !== null) {
    if (
      !strictWebObject(value.interface)
      || Object.keys(value.interface).some((key) => !["base", "object", "workspace"].includes(key))
      || !Object.prototype.hasOwnProperty.call(value.interface, "base")
      || !Object.prototype.hasOwnProperty.call(value.interface, "object")
      || !strictWebJSON(value.interface.base)
      || !strictWebManagementContract(value.interface.object)
      || (value.interface.workspace !== undefined && value.interface.workspace !== null && !validObjectWorkspace(value.interface.workspace))
    ) throw responseInvalidError();
  } else if (value.state === "available") {
    throw responseInvalidError();
  }
  const object = value.object;
  if (object === undefined || object === null) {
    if (value.state === "available") throw responseInvalidError();
    return value;
  }
  if (
    typeof object !== "object"
    || Array.isArray(object)
    || Object.keys(object).some((key) => !new Set([
      "id", "name", "type", "summary", "coordinate", "hasContainer", "canMove", "path", "visual",
      "parentID", "ownerID", "containerID", "agentID", "sourceID", "sourceId", "inventoryObjectID", "inventoryObjectId",
      "inventorySourceID", "inventorySourceId", "sourceObjectID", "lineageID", "owner", "locationKind",
      "deleteBlockReason", "attachmentRole", "location", "pinEligible", "deleteEligible", "fixedAttachment",
      "canDelete", "canDrop", "isHeld", "isNested", "isDropped", "isUsing", "anchored", "custodyState", "lineage",
      "subtitle", "workspace", "sourceRevision", "definitionID", "definitionHash", "definitionNodeKey", "materializationOperationID", "materializationReason",
    ]).has(key))
    || !isExactID(object.id)
    || typeof object.name !== "string" || object.name.length === 0 || object.name.length > 256
    || typeof object.type !== "string" || object.type.length === 0 || object.type.length > 256
    || typeof object.summary !== "string" || object.summary.length > 2048
    || (object.coordinate !== undefined && object.coordinate !== null
      && (!object.coordinate || typeof object.coordinate !== "object" || Array.isArray(object.coordinate)
        || !Number.isSafeInteger(object.coordinate.x) || !Number.isSafeInteger(object.coordinate.y)))
    || typeof object.hasContainer !== "boolean"
    || typeof object.canMove !== "boolean"
    || typeof object.path !== "string" || object.path.length === 0 || object.path.length > 1024
    || !isVisualIdentity(object.visual)
    || [
      "parentID", "ownerID", "containerID", "agentID", "sourceID", "sourceId", "inventoryObjectID", "inventoryObjectId",
      "inventorySourceID", "inventorySourceId", "sourceObjectID", "lineageID",
    ].some((key) => object[key] !== undefined && object[key] !== null && !isExactID(object[key]))
    || ["owner", "locationKind", "deleteBlockReason", "attachmentRole", "location"].some((key) => object[key] !== undefined && object[key] !== null && (typeof object[key] !== "string" || object[key].length > 256))
    || ["definitionID", "definitionHash", "definitionNodeKey", "materializationOperationID", "materializationReason"].some((key) => object[key] !== undefined && object[key] !== null && (typeof object[key] !== "string" || object[key].length > 256))
    || (object.sourceRevision !== undefined && object.sourceRevision !== null
      && (!Number.isSafeInteger(object.sourceRevision) || object.sourceRevision < 0))
    || ["pinEligible", "deleteEligible", "fixedAttachment", "canDelete", "canDrop", "isHeld", "isNested", "isDropped", "isUsing", "anchored"].some((key) => object[key] !== undefined && object[key] !== null && typeof object[key] !== "boolean")
    || (object.custodyState !== undefined && object.custodyState !== null && (typeof object.custodyState !== "string" || object.custodyState.length > 128))
    || (object.lineage !== undefined && object.lineage !== null && !strictWebJSON(object.lineage))
    || (object.subtitle !== undefined && object.subtitle !== null && (typeof object.subtitle !== "string" || object.subtitle.length > 128))
    || (object.workspace !== undefined && object.workspace !== null && !validObjectWorkspace(object.workspace))
  ) throw responseInvalidError();
  return value;
}

// The full exact-object index is cursor-paged by the host. Keep its page
// validator independent from the World map validator so a page can grow past
// the map's compatibility 256-row projection without weakening any object
// identity, lineage, or location checks.
function validWorldObjectIndexEntry(object) {
  if (!strictWebObject(object)) return false;
  const allowed = new Set([
    "id", "sourceID", "sourceRevision", "definitionID", "definitionHash",
    "definitionNodeKey", "materializationOperationID", "materializationReason",
    "name", "type", "summary", "coordinate", "hasContainer", "canMove",
    "fixedAttachment", "attachmentRole", "canDrop", "canDelete",
    "deleteBlockReason", "pinEligible", "locationKind", "path", "visual",
  ]);
  if (Object.keys(object).some((key) => !allowed.has(key))) return false;
  if (!isExactID(object.id)
    || !strictWebString(object.name, 256)
    || !strictWebString(object.type, 256)
    || !strictWebString(object.summary, 2_048, { empty: true })
    || !isVisualIdentity(object.visual)
    || !strictWebString(object.locationKind, 64)
    || !strictWebString(object.path, 1_024)) return false;
  if (object.coordinate !== undefined && object.coordinate !== null) {
    if (!strictWebObject(object.coordinate)
      || Object.keys(object.coordinate).some((key) => !["x", "y"].includes(key))
      || !Number.isSafeInteger(object.coordinate.x)
      || !Number.isSafeInteger(object.coordinate.y)) return false;
  }
  for (const key of ["sourceID", "definitionID", "materializationOperationID"]) {
    if (object[key] !== undefined && object[key] !== null
      && (key === "sourceID" ? !isExactID(object[key]) : !strictWebString(object[key], 256))) return false;
  }
  for (const key of ["sourceRevision"]) {
    if (object[key] !== undefined && object[key] !== null
      && (!Number.isSafeInteger(object[key]) || object[key] < 0)) return false;
  }
  for (const key of ["definitionHash", "definitionNodeKey", "materializationReason", "attachmentRole", "deleteBlockReason"]) {
    if (object[key] !== undefined && object[key] !== null
      && !strictWebString(object[key], 256, { empty: key === "materializationReason" })) return false;
  }
  for (const key of ["hasContainer", "canMove", "fixedAttachment", "canDrop", "canDelete", "pinEligible"]) {
    if (typeof object[key] !== "boolean") return false;
  }
  return true;
}

function normalizedWorldObjectIndexPage(value) {
  if (!strictWebObject(value)) throw responseInvalidError();
  const allowed = new Set([
    "state", "message", "worldID", "objects", "concreteObjectCount", "nextCursor", "availability",
  ]);
  if (Object.keys(value).some((key) => !allowed.has(key))) throw responseInvalidError();
  if (![
    "available", "unavailable",
  ].includes(value.state)) throw responseInvalidError();
  if (value.state === "available" && !isExactID(value.worldID)) throw responseInvalidError();
  if (value.worldID !== undefined && value.worldID !== null && !isExactID(value.worldID)) throw responseInvalidError();
  if (value.message !== undefined && value.message !== null && !strictWebString(value.message, 2_048)) throw responseInvalidError();
  if (!Array.isArray(value.objects) || value.objects.length > 256
    || !Number.isSafeInteger(value.concreteObjectCount)
    || value.concreteObjectCount < 0 || value.concreteObjectCount > 1_000_000
    || value.concreteObjectCount < value.objects.length
    || (value.nextCursor !== undefined && value.nextCursor !== null && !isExactID(value.nextCursor))) {
    throw responseInvalidError();
  }
  const objectIDs = new Set();
  if (!value.objects.every((object) => validWorldObjectIndexEntry(object)
    && !objectIDs.has(object.id) && (objectIDs.add(object.id) || true))) {
    throw responseInvalidError();
  }
  const availability = value.availability === undefined
    ? { state: "ready", issues: [] }
    : value.availability;
  if (!strictWebObject(availability)
    || Object.keys(availability).some((key) => !["state", "issues"].includes(key))
    || !["ready", "degraded"].includes(availability.state)
    || !Array.isArray(availability.issues) || availability.issues.length > 32
    || !availability.issues.every((issue) => (
      strictWebObject(issue)
      && Object.keys(issue).every((key) => ["code", "scope", "subjectID"].includes(key))
      && strictWebString(issue.code, 64)
      && strictWebString(issue.scope, 64)
      && (issue.subjectID === undefined || issue.subjectID === null || strictWebString(issue.subjectID, 128))
    ))
    || (availability.state === "ready" && availability.issues.length > 0)) {
    throw responseInvalidError();
  }
  return { ...value, availability };
}

async function loadWorld({
  route = currentRoute(),
  mode = "preserve-camera",
  camera = null,
  quiet = false,
  suppressUnavailable = false,
  synchronizeRoute = true,
} = {}) {
  const lifecycleGeneration = state.webLifecycleGeneration;
  const sequence = ++state.loadingSequence;
  if (liveMap.world && route.world && route.world !== liveMap.world) setLiveMap(null);
  else pauseLiveMap();
  liveMap.loading = true;
  const previousSnapshot = state.snapshot;
  if (!quiet) {
    setStatus("Opening World…", "Reading the selected mikrokhoros world.");
    closeActiveSurface({ restoreFocus: false });
  }

  try {
    const payload = await requestJSON(worldAPIPath(route), { generation: lifecycleGeneration });
    requireWebGeneration(lifecycleGeneration);
    const snapshot = normalizedWorldSnapshot(payload);
    if (sequence !== state.loadingSequence) return false;
    if (mode === "follow" && (snapshot.selectedWorldID !== route.world
        || snapshot.focusedAgentID !== route.focus)) throw responseInvalidError();
    state.snapshot = snapshot;
    reconcileConsoleContext(previousSnapshot, snapshot);
    if (mode !== "follow-refresh") state.selectedObject = null;
    if (mode === "initial-human" && snapshot.state === "available" && state.webView === "world") {
      // The root URL may omit the world ID. Read its saved camera before the
      // first render can overwrite it. Only a different room needs another GET.
      const saved = storedHumanView(snapshot.selectedWorldID);
      if (!route.container && saved && saved.containerID !== snapshot.selectedWorldID
          && saved.containerID !== snapshot.container?.id) {
        return restoreHumanViewForWorld(snapshot.selectedWorldID, { historyMode: "replace" });
      }
      mode = "restore-human";
      camera = saved;
    }
    renderSnapshot(mode, camera);

    if (
      synchronizeRoute
      && state.webView === "world"
      && isExactID(snapshot.selectedWorldID)
      && currentRoute().world !== snapshot.selectedWorldID
    ) {
      const container = snapshot.container?.id;
      updateRoute(
        {
          world: snapshot.selectedWorldID,
          container: !state.following && isExactID(container) && container !== snapshot.selectedWorldID
            ? container
            : null,
          focus: state.following ? state.followedAgentID : null,
        },
        "replace",
      );
    }
    return true;
  } catch (error) {
    if (sequence !== state.loadingSequence || !webGenerationCurrent(lifecycleGeneration)) return false;
    if (state.webLifecycle !== WEB_LIFECYCLE_STATES.ready) return false;
    // Background refreshes explicitly opt into a usable stale World. This
    // keeps the map and object protocol available while the scoped refresh
    // error remains visible through the World status surface.
    const shouldKeepSnapshot = Boolean(
      previousSnapshot
      && (suppressUnavailable || error?.code !== RESPONSE_INVALID_ERROR_CODE),
    );
    if (shouldKeepSnapshot) {
      state.snapshot = previousSnapshot;
      renderSnapshot("preserve-camera");
      setStatus(
        suppressUnavailable ? "World refresh delayed" : "Showing previous World data",
        suppressUnavailable
          ? `The World remains usable with its last successful data. ${webViewErrorDescription("world", error)}`
          : webViewErrorDescription("world", error),
        "warning-circle",
        {
          requestID: error?.requestID,
          retry: () => {
            void loadWorld({
              route: currentRoute(),
              mode: "preserve-camera",
              quiet: true,
              suppressUnavailable,
            });
          },
        },
      );
    } else {
      state.snapshot = null;
      renderUnavailable(webViewErrorDescription("world", error), error);
    }
    return false;
  } finally {
    if (sequence === state.loadingSequence) {
      liveMap.loading = false;
      if (liveMap.world && (liveMap.world !== state.snapshot?.selectedWorldID
          || state.snapshot?.state !== "available")) setLiveMap(null);
      else scheduleLiveMap();
    }
  }
}

function renderSnapshot(mode, camera = null) {
  const snapshot = state.snapshot;
  const availabilityDescription = worldAvailabilityDescription(snapshot?.availability);
  renderWorldPicker(snapshot);
  renderAgents(snapshot);
  renderReports(snapshot);
  renderWorldInventoryShortcut(snapshot);
  renderPins();

  const available = snapshot?.state === "available" && isExactID(snapshot.selectedWorldID);
  if (!available) {
    setWorldCommandAvailability(false);
    clearConsoleContext();
    const empty = snapshot?.state === "empty";
    setStatus(
      empty ? "Create your first world" : "This world could not be opened",
      availabilityDescription || (empty
        ? "Open the World menu and choose Create new world."
        : "Choose another world or create a new one from the World menu."),
      empty ? "globe" : "shield",
    );
    elements.structuralPath.textContent = "world";
    elements.worldLayer.replaceChildren();
    elements.entityLayer.replaceChildren();
    elements.worldViewport.setAttribute("aria-activedescendant", "");
    elements.worldViewport.dataset.activeCoordinate = "";
    return;
  }

  setWorldCommandAvailability(true);
  if (availabilityDescription) {
    setStatus("World partially available", availabilityDescription, "warning-circle");
  } else {
    clearStatus();
  }
  updateStructuralPath(snapshot);
  elements.containerBack.hidden = !snapshot.container?.parentContainerID;
  elements.worldTrigger.disabled = false;

  if (mode === "follow" || mode === "follow-refresh") {
    recenterOnFollow(false);
  } else if (mode === "restore-human" || mode === "reset-human") {
    state.following = false;
    state.followedAgentID = null;
    updateStructuralPath(snapshot);
    const validCamera = camera && camera.containerID === snapshot.container?.id;
    state.cameraX = validCamera ? finiteCoordinate(camera.cameraX) : 0;
    state.cameraY = validCamera ? finiteCoordinate(camera.cameraY) : 0;
    state.zoom = validCamera
      ? Math.max(MIN_ZOOM, Math.min(MAX_ZOOM, Number(camera.zoom) || 1))
      : 1;
    state.keyboardCell = validCamera
      ? {
          x: Math.round(finiteCoordinate(camera.keyboardCell?.x)),
          y: Math.round(finiteCoordinate(camera.keyboardCell?.y)),
        }
      : { x: 0, y: 0 };
    renderWorld();
    saveHumanView();
  } else if (Number.isFinite(state.cameraX) && Number.isFinite(state.cameraY)) {
    renderWorld();
  } else {
    state.cameraX = 0;
    state.cameraY = 0;
    renderWorld();
  }
  renderAgents(snapshot);
  renderHumanView();
}

function worldAvailabilityDescription(availability) {
  if (availability?.state !== "degraded") return null;
  const issues = Array.isArray(availability.issues) ? availability.issues : [];
  const labels = issues.slice(0, 4).map((issue) => {
    const code = formatKey(String(issue?.code || "unavailable detail")
      .replace(/[^a-z0-9 _-]/gi, " ")
      .trim()) || "Unavailable detail";
    const scope = formatKey(String(issue?.scope || "World")
      .replace(/[^a-z0-9 _-]/gi, " ")
      .trim()) || "World";
    return `${code} (${scope})`;
  });
  const suffix = labels.length
    ? ` Issues: ${labels.join(", ")}${issues.length > labels.length ? ", and more" : ""}.`
    : " Some details may be unavailable.";
  return `Some World details could not be loaded.${suffix}`;
}

function activeFollowedAgent(snapshot = state.snapshot) {
  if (
    !state.following
    || !isExactID(state.followedAgentID)
    || snapshot?.state !== "available"
    || snapshot?.focusedAgentID !== state.followedAgentID
  ) return null;
  return [
    ...(Array.isArray(snapshot?.primaryAgents) ? snapshot.primaryAgents : []),
    ...(Array.isArray(snapshot?.otherAgents) ? snapshot.otherAgents : []),
  ].find((agent) => agent.id === state.followedAgentID) || null;
}

function structuralPathForSnapshot(snapshot = state.snapshot) {
  const followed = activeFollowedAgent(snapshot);
  if (typeof followed?.path === "string" && followed.path.trim()) return followed.path;
  return snapshot?.container?.path || "world";
}

function updateStructuralPath(snapshot = state.snapshot) {
  elements.structuralPath.textContent = structuralPathForSnapshot(snapshot);
}

function renderUnavailable(description, error = null) {
  setWorldCommandAvailability(false);
  clearConsoleContext();
  renderWorldPicker(null);
  renderAgents(null);
  renderWorldInventoryShortcut(null);
  elements.pinnedObjects.replaceChildren();
  elements.reportList.replaceChildren();
  elements.worldLayer.replaceChildren();
  elements.entityLayer.replaceChildren();
  elements.worldViewport.setAttribute("aria-activedescendant", "");
  elements.worldViewport.dataset.activeCoordinate = "";
  elements.cellQuickMenu.replaceChildren();
  elements.structuralPath.textContent = "world";
  elements.notificationPreview.textContent = "No notifications";
  elements.notificationCue.hidden = true;
  if (state.webLifecycle === WEB_LIFECYCLE_STATES.hostOffline) {
    clearStatus();
    return;
  }
  const retryable = error && error?.code !== "hostOffline";
  const title = webViewErrorTitle("world", error);
  setStatus(title === RESPONSE_INVALID_TITLE ? title : "This world could not be opened", description, "shield", {
    requestID: error?.requestID,
    retry: retryable
      ? () => {
          void loadWorld({
            route: currentRoute(),
            mode: "preserve-camera",
            quiet: true,
          });
        }
      : null,
  });
}

function renderWorldPicker(snapshot) {
  if (Array.isArray(snapshot?.worlds)) {
    state.knownWorlds = snapshot.worlds.filter(
      (world) => isExactID(world?.id) && typeof world?.name === "string",
    );
    state.currentWorldID = isExactID(snapshot.currentWorldID)
      ? snapshot.currentWorldID
      : state.knownWorlds.find((world) => world.isCurrent)?.id || null;
  }
  const worlds = state.knownWorlds;
  const selected = worlds.find((world) => world.id === snapshot?.selectedWorldID);
  const triggerLabel = selected?.name || (worlds.length ? "Choose world" : "Create a world");
  elements.worldTriggerLabel.textContent = triggerLabel;
  elements.worldTrigger.setAttribute(
    "aria-label",
    selected ? `Choose world. Current world: ${selected.name}` : triggerLabel,
  );
  elements.worldTrigger.title = selected ? `${selected.name} · ${selected.id}` : triggerLabel;
  elements.worldTrigger.disabled = false;
  elements.worldMenu.replaceChildren();

  for (const world of worlds) {
    const row = node("button", "menu-row");
    row.type = "button";
    markWebAction(row);
    row.setAttribute("role", "menuitemradio");
    row.setAttribute("aria-checked", world.id === snapshot?.selectedWorldID ? "true" : "false");
    if (world.id === snapshot?.selectedWorldID) row.classList.add("is-selected");
    row.append(icon("globe"));

    const copy = node("span");
    copy.className = "row-copy";
    copy.append(node("span", "row-title", world.name));
    copy.append(node("code", "row-subtitle identity-code", world.id));
    row.append(copy);

    if (world.id === snapshot?.selectedWorldID) {
      row.append(icon("check", "menu-check", "Viewed world"));
    } else if (world.isCurrent || world.id === state.currentWorldID) {
      row.append(node("span", "menu-meta", "Current"));
    } else {
      row.append(node("span", "menu-meta", ""));
    }

    row.addEventListener("click", () => {
      closeActiveSurface({ restoreFocus: false });
      const returnFocus = revealMapFromSidebar() ? null : elements.worldTrigger;
      restoreHumanViewForWorld(world.id, { returnFocus });
    });
    elements.worldMenu.append(row);
  }

  const createRow = node("button", "menu-row create-world-row");
  createRow.type = "button";
  createRow.setAttribute("role", "menuitem");
  markWebAction(createRow);
  createRow.append(icon("plus"));
  createRow.append(node("span", "row-title", "Create new world"));
  createRow.append(node("span", "menu-meta", ""));
  createRow.addEventListener("click", () => openWorldCreateDialog());
  elements.worldMenu.append(createRow);
}

function worldCreateTemplateOptions() {
  const templates = (state.creationCatalog || domainSnapshotFor("templates"))?.templates || [];
  const values = [
    {
      id: "default-khoros",
      key: "built-in:default-khoros",
      kind: "built-in",
      label: "default-khoros",
      summary: "Start with a library, market, warehouse, objective board and Athena.",
      builtIn: true,
    },
    {
      id: "empty",
      key: "empty",
      kind: "empty",
      label: "Empty",
      summary: "Start with a blank map. You decide what goes where.",
      builtIn: true,
    },
  ];
  const seenBuiltIns = new Set(["default-khoros"]);
  for (const template of templates) {
    if (!strictWebString(template?.id, 512)) continue;
    const builtIn = templateIsBuiltIn(template);
    const version = strictWebString(template.version, 128) ? template.version : null;
    const contentHash = strictWebString(template.contentHash, 128) ? template.contentHash : null;
    if (builtIn) {
      // The well-known default is rendered synchronously so World creation
      // stays usable while the catalog loads. Do not duplicate it when the
      // authoritative catalog arrives.
      if (seenBuiltIns.has(template.id) || !version || !contentHash) continue;
      seenBuiltIns.add(template.id);
      values.push({
        id: template.id,
        key: `built-in:${template.id}@${version}#${contentHash}`,
        kind: "built-in",
        version,
        contentHash,
        label: template.displayName || template.id,
        summary: template.summary || `${template.id}@${version}`,
        builtIn: true,
      });
      continue;
    }
    // A personal template is identified by all three values. An ID alone is
    // not enough: immutable versions may legitimately share the same ID.
    if (!version || !contentHash) continue;
    values.push({
      id: template.id,
      key: `user:${template.id}@${version}#${contentHash}`,
      kind: "user",
      version,
      contentHash,
      label: template.displayName || template.id,
      summary: template.summary || `${template.id}@${version}`,
      builtIn: false,
    });
  }
  // Keep an exact choice pinned while the picker browses another page.
  const current = state.worldCreateTemplateSelection;
  if (current?.key && !values.some((option) => option.key === current.key)) values.push(current);
  return values;
}

function findWorldCreateTemplate(selection) {
  const options = worldCreateTemplateOptions();
  if (selection && typeof selection === "object") {
    if (selection.key) {
      const byKey = options.find((option) => option.key === selection.key);
      if (byKey) return byKey;
    }
    if (selection.id && selection.version && selection.contentHash) {
      const byIdentity = options.find((option) => (
        option.id === selection.id
        && option.version === selection.version
        && option.contentHash === selection.contentHash
      ));
      if (byIdentity) return byIdentity;
    }
    selection = selection.id;
  }
  if (typeof selection === "string") {
    return options.find((option) => option.key === selection)
      || options.find((option) => option.id === selection);
  }
  return null;
}

function setWorldCreateTemplate(templateSelection) {
  const options = worldCreateTemplateOptions();
  const selected = findWorldCreateTemplate(templateSelection) || options[0];
  state.worldCreateTemplateID = selected.id;
  state.worldCreateTemplateSelection = { ...selected };
  if (elements.worldTemplateChoiceValue) {
    elements.worldTemplateChoiceValue.textContent = selected.kind === "user" && selected.version
      ? `${selected.label} · ${selected.version}`
      : selected.label;
  }
  if (elements.worldTemplateChoiceTrigger) {
    elements.worldTemplateChoiceTrigger.setAttribute("aria-label", `Template: ${selected.label}`);
  }
  if (elements.worldTemplateChoiceHint) elements.worldTemplateChoiceHint.textContent = selected.summary;
  for (const row of elements.worldTemplateChoiceMenu?.querySelectorAll("[role='menuitemradio']") || []) {
    const active = row.dataset.templateKey === selected.key;
    row.setAttribute("aria-checked", active ? "true" : "false");
    row.classList.toggle("is-selected", active);
    const check = row.querySelector(".menu-check");
    if (check) check.hidden = !active;
  }
  return selected;
}

async function loadCreationCatalog({ offset, focus } = {}) {
  state.creationCatalogRequest?.abort();
  const controller = new AbortController();
  state.creationCatalogRequest = controller;
  try {
    const data = await requestJSON(catalogURL(DOMAIN_ENDPOINTS.templates, { offset, focus }), {
      signal: controller.signal,
    });
    if (state.creationCatalogRequest !== controller || elements.worldCreateBackdrop.hidden) return;
    state.creationCatalog = normalizedDomainSnapshot("templates", data, catalogValidators);
    renderWorldCreateTemplateChoices();
    if (offset !== undefined) elements.worldTemplateChoiceMenu.querySelector(".catalog-pager button:enabled")?.focus();
  } catch (error) {
    if (error?.name !== "AbortError" && state.creationCatalogRequest === controller) {
      showToast("Unable to refresh World templates. Available choices are still shown.");
    }
  } finally {
    if (state.creationCatalogRequest === controller) state.creationCatalogRequest = null;
  }
}

function renderWorldCreateTemplateChoices() {
  const menu = elements.worldTemplateChoiceMenu;
  if (!menu) return;
  menu.replaceChildren();
  for (const option of worldCreateTemplateOptions()) {
    const row = node("button", "menu-row");
    row.type = "button";
    markWebAction(row);
    row.setAttribute("role", "menuitemradio");
    row.dataset.templateKey = option.key;
    const copy = node("span", "row-copy");
    copy.append(node("strong", "row-title", option.label));
    copy.append(node("span", "row-subtitle", option.summary));
    const check = icon("check", "menu-check", "Selected");
    check.hidden = true;
    row.append(
      icon(option.id === "empty" ? "archive" : option.builtIn ? "shield" : "file-text"),
      copy,
      check,
    );
    row.addEventListener("click", () => {
      setWorldCreateTemplate(option.key);
      closeActiveSurface({ restoreFocus: false });
      elements.worldTemplateChoiceTrigger.focus({ preventScroll: true });
    });
    menu.append(row);
  }
  appendMenuPager(menu, state.creationCatalog?.page, "Template choices", (offset) =>
    loadCreationCatalog({ offset }));
  setWorldCreateTemplate(state.worldCreateTemplateSelection?.key || state.worldCreateTemplateID || "default-khoros");
}

function openWorldCreateDialog(templateSelection = null, { returnFocus = elements.worldTrigger } = {}) {
  if (!guardWebAction()) return;
  closeActiveSurface({ restoreFocus: false });
  state.worldCreateReturnFocus = returnFocus;
  state.worldCreateTemplateSelection = null;
  state.creationCatalog = domainSnapshotFor("templates");
  renderWorldCreateTemplateChoices();
  const requestedTemplate = findWorldCreateTemplate(templateSelection) || findWorldCreateTemplate("default-khoros");
  const requestedTemplateKey = requestedTemplate?.key || "built-in:default-khoros";
  setWorldCreateTemplate(requestedTemplateKey);
  elements.worldCreateError.hidden = true;
  elements.worldCreateError.textContent = "";
  if (!elements.worldNameInput.value) elements.worldNameInput.value = "world";
  elements.worldCreateBackdrop.hidden = false;
  // The picker has its own request lifetime so paging cannot change a
  // background Templates view or overwrite the user's latest selection.
  const focus = requestedTemplate?.kind === "user" ? templateSelectionKey(requestedTemplate) : null;
  void loadCreationCatalog({ focus });
  window.requestAnimationFrame(() => {
    elements.worldNameInput.focus({ preventScroll: true });
    elements.worldNameInput.select();
  });
}

function closeWorldCreateDialog({ restoreFocus = true, force = false } = {}) {
  if (elements.worldCreateBackdrop.hidden || (state.worldCreateInFlight && !force)) return;
  state.creationCatalogRequest?.abort();
  state.creationCatalogRequest = null;
  state.creationCatalog = null;
  elements.worldCreateBackdrop.hidden = true;
  const returnFocus = state.worldCreateReturnFocus || elements.worldTrigger;
  state.worldCreateReturnFocus = null;
  if (restoreFocus && returnFocus?.isConnected) returnFocus.focus({ preventScroll: true });
}

function templateCreateWorldOptions() {
  const worlds = Array.isArray(state.knownWorlds) ? state.knownWorlds : [];
  const selectedID = state.snapshot?.selectedWorldID || state.currentWorldID;
  return worlds
    .filter((world) => isExactID(world?.id) && typeof world?.name === "string")
    .sort((left, right) => (
      (left.id === selectedID ? -1 : 0) - (right.id === selectedID ? -1 : 0)
      || String(left.name).localeCompare(String(right.name))
      || left.id.localeCompare(right.id)
    ));
}

function setTemplateCreateWorld(worldID) {
  const options = templateCreateWorldOptions();
  const selected = options.find((world) => world.id === worldID) || options[0] || null;
  state.templateCreateWorldID = selected?.id || null;
  if (elements.templateCreateWorldValue) {
    elements.templateCreateWorldValue.textContent = selected?.name || "Choose a World…";
  }
  if (elements.templateCreateWorldTrigger) {
    elements.templateCreateWorldTrigger.setAttribute(
      "aria-label",
      selected ? `Source World: ${selected.name}` : "Choose a source World",
    );
  }
  if (elements.templateCreateWorldHint) {
    elements.templateCreateWorldHint.textContent = selected
      ? "Only objects in the spatial World are captured; agent custody and private state are excluded."
      : "Create or open a World before capturing a template.";
  }
  for (const row of elements.templateCreateWorldMenu?.querySelectorAll("[role='menuitemradio']") || []) {
    const active = row.dataset.worldID === selected?.id;
    row.setAttribute("aria-checked", active ? "true" : "false");
    row.classList.toggle("is-selected", active);
    const check = row.querySelector(".menu-check");
    if (check) check.hidden = !active;
  }
  return selected;
}

function renderTemplateCreateWorldChoices() {
  const menu = elements.templateCreateWorldMenu;
  if (!menu) return;
  menu.replaceChildren();
  for (const world of templateCreateWorldOptions()) {
    const row = node("button", "menu-row");
    row.type = "button";
    markWebAction(row);
    row.setAttribute("role", "menuitemradio");
    row.dataset.worldID = world.id;
    row.append(icon("globe"));
    const copy = node("span", "row-copy");
    copy.append(node("span", "row-title", world.name));
    copy.append(node("code", "row-subtitle identity-code", world.id));
    row.append(copy);
    const check = icon("check", "menu-check", "Selected");
    check.hidden = true;
    row.append(check);
    row.addEventListener("click", () => {
      setTemplateCreateWorld(world.id);
      closeActiveSurface({ restoreFocus: false });
      elements.templateCreateWorldTrigger?.focus({ preventScroll: true });
      clearTemplateCreatePreview();
    });
    menu.append(row);
  }
  setTemplateCreateWorld(state.templateCreateWorldID || state.snapshot?.selectedWorldID);
}

function validTemplateCreateIdentifier(value) {
  return typeof value === "string"
    && value.length > 0
    && value.length <= 256
    && !value.includes("\0")
    && !value.includes("\n")
    && !value.includes("\r")
    && value.trim() !== ""
    && !/\s/u.test(value);
}

function validTemplateCreateVersion(value) {
  if (typeof value !== "string") return false;
  const pieces = value.split(".");
  return pieces.length === 3
    && pieces.every((piece) => /^\d+$/.test(piece) && (piece.length === 1 || piece[0] !== "0"));
}

function validTemplateCreateText(value, maximum, { empty = false } = {}) {
  return typeof value === "string"
    && (empty || value.length > 0)
    && value.length <= maximum
    && !value.includes("\0")
    && !value.includes("\n")
    && !value.includes("\r");
}

function templateCreatePayload() {
  const worldID = state.templateCreateWorldID;
  const templateID = elements.templateCreateID?.value.trim() || "";
  const version = elements.templateCreateVersion?.value.trim() || "";
  const displayName = elements.templateCreateName?.value.trim() || "";
  const summary = elements.templateCreateSummary?.value || "";
  if (!isExactID(worldID)
    || !validTemplateCreateIdentifier(templateID)
    || !validTemplateCreateVersion(version)
    || !validTemplateCreateText(displayName, 128)
    || !validTemplateCreateText(summary, 512, { empty: true })) return null;
  return {
    world_id: worldID,
    template_id: templateID,
    version,
    display_name: displayName,
    summary,
  };
}

function templateCreateSignature(payload) {
  if (!payload) return null;
  return [payload.world_id, payload.template_id, payload.version, payload.display_name, payload.summary].join("\u001f");
}

function setTemplateCreateError(message) {
  if (!elements.templateCreateError) return;
  elements.templateCreateError.textContent = message;
  elements.templateCreateError.hidden = !message;
}

function clearTemplateCreatePreview() {
  state.templateCreatePreview = null;
  state.templateCreatePreviewSignature = null;
  if (elements.templateCreatePreviewPanel) elements.templateCreatePreviewPanel.hidden = true;
  if (elements.templateCreateCounts) elements.templateCreateCounts.replaceChildren();
  if (elements.templateCreateExclusions) elements.templateCreateExclusions.replaceChildren();
  if (elements.templateCreateIssues) elements.templateCreateIssues.replaceChildren();
  if (elements.templateCreateSubmit) elements.templateCreateSubmit.disabled = true;
  if (elements.templateCreatePreviewState) elements.templateCreatePreviewState.textContent = "Not previewed";
}

function templateCreateResponseIsHash(value) {
  return typeof value === "string" && /^[0-9a-f]{64}$/.test(value);
}

function validateTemplateCreateResponse(value) {
  if (!value || typeof value !== "object" || Array.isArray(value)) throw responseInvalidError();
  const requiredStrings = ["state", "world_id", "world_name", "world_fingerprint", "template_id", "version", "display_name", "summary"];
  if (!requiredStrings.every((key) => strictWebString(value[key], key === "summary" || key === "display_name" ? 512 : 256))) throw responseInvalidError();
  if (!new Set(["preview", "created"]).has(value.state)
    || !isExactID(value.world_id)
    || !validTemplateCreateVersion(value.version)
    || typeof value.can_create !== "boolean"
    || !Number.isSafeInteger(value.included_object_count) || value.included_object_count < 0
    || !Number.isSafeInteger(value.included_source_count) || value.included_source_count < 0
    || !Number.isSafeInteger(value.excluded_object_count) || value.excluded_object_count < 0
    || !Array.isArray(value.exclusions) || value.exclusions.length > 256
    || !Array.isArray(value.issues) || value.issues.length > 64
    || (value.content_hash !== null && value.content_hash !== undefined && !templateCreateResponseIsHash(value.content_hash))) {
    throw responseInvalidError();
  }
  if (!value.exclusions.every((item) => (
    item && typeof item === "object" && !Array.isArray(item)
    && isExactID(item.object_id)
    && strictWebString(item.reason, 128)
    && (item.ancestor_object_id === null || item.ancestor_object_id === undefined || isExactID(item.ancestor_object_id))
  ))) throw responseInvalidError();
  if (!value.issues.every((item) => (
    item && typeof item === "object" && !Array.isArray(item)
    && (item.object_id === null || item.object_id === undefined || isExactID(item.object_id))
    && strictWebString(item.code, 128)
    && strictWebString(item.message, 256)
  ))) throw responseInvalidError();
  return value;
}

function renderTemplateCreatePreview(value) {
  state.templateCreatePreview = value;
  if (!elements.templateCreatePreviewPanel) return;
  elements.templateCreatePreviewPanel.hidden = false;
  elements.templateCreatePreviewState.textContent = value.can_create ? "Ready to create" : "Needs attention";
  elements.templateCreateCounts.replaceChildren(
    templateCaptureCount(value.included_object_count, "Objects included"),
    templateCaptureCount(value.included_source_count, "Sources included"),
    templateCaptureCount(value.excluded_object_count, "Objects excluded"),
  );
  const renderList = (target, title, rows, empty) => {
    target.replaceChildren();
    if (!rows.length) return;
    target.append(node("h3", "", title));
    const list = node("ul");
    for (const row of rows.slice(0, 24)) list.append(row);
    target.append(list);
    if (rows.length > 24) target.append(node("span", "", `Showing 24 of ${rows.length}.`));
    if (empty) target.append(node("span", "", empty));
  };
  renderList(
    elements.templateCreateExclusions,
    "Excluded from capture",
    value.exclusions.map((item) => node("li", "", `${formatKey(item.reason)} · ${item.object_id}`)),
  );
  renderList(
    elements.templateCreateIssues,
    "Needs attention",
    value.issues.map((item) => node("li", "", `${formatKey(item.code)}${item.object_id ? ` · ${item.object_id}` : ""}: ${item.message}`)),
  );
  elements.templateCreateSubmit.disabled = !value.can_create || state.templateCreateInFlight;
}

function templateCaptureCount(value, label) {
  const item = node("div", "template-capture-count");
  item.append(node("strong", "", String(value)), node("span", "", label));
  return item;
}

function setTemplateCreateBusy(busy, mode = null) {
  state.templateCreateInFlight = busy;
  elements.templateCreateDialog?.setAttribute("aria-busy", busy ? "true" : "false");
  for (const control of [
    elements.templateCreateWorldTrigger,
    elements.templateCreateID,
    elements.templateCreateVersion,
    elements.templateCreateName,
    elements.templateCreateSummary,
    elements.templateCreatePreviewButton,
  ]) if (control) control.disabled = busy;
  if (elements.templateCreateCancel) elements.templateCreateCancel.disabled = busy;
  setWebActionBusy(elements.templateCreatePreviewButton, busy && mode === "preview");
  setWebActionBusy(elements.templateCreateSubmit, busy && mode === "create");
  if (elements.templateCreatePreviewButton) {
    elements.templateCreatePreviewButton.lastElementChild.textContent = busy && mode === "preview" ? "Previewing…" : "Preview";
  }
  if (elements.templateCreateSubmitLabel) {
    elements.templateCreateSubmitLabel.textContent = busy && mode === "create" ? "Creating…" : "Create template";
  }
  if (!busy && state.templateCreatePreview) {
    elements.templateCreateSubmit.disabled = !state.templateCreatePreview.can_create
      || state.templateCreatePreviewSignature !== templateCreateSignature(templateCreatePayload());
  }
}

function templateCreateRequestError(error, action) {
  if (error?.code === "validation" || error?.publicCode === "template_request_invalid") {
    return action === "preview" ? "Check the World, ID, version, and display name." : "The template changed; preview it again.";
  }
  if (error?.publicCode === "contract_mismatch" || error?.code === RESPONSE_INVALID_ERROR_CODE) return RESPONSE_INVALID_MESSAGE;
  return action === "preview" ? "The World could not be previewed." : "The template could not be created.";
}

async function requestTemplateCapture(path, payload) {
  requireWebAction();
  const generation = state.webLifecycleGeneration;
  const controller = new AbortController();
  state.templateCreateRequest = controller;
  try {
    const response = await fetchWebMutation(path, {
      method: "POST",
      headers: { Accept: "application/json", "Content-Type": "application/json" },
      body: JSON.stringify(payload),
      signal: controller.signal,
    }, { generation });
    if (response.status === 400 || response.status === 422) {
      const error = new Error("validation");
      error.code = "validation";
      throw error;
    }
    if (response.status !== (path.endsWith("/preview") ? 200 : 201)) {
      throw await webResponseError(response, { generation });
    }
    return validateTemplateCreateResponse(await webJSONResponse(response, { generation }));
  } finally {
    if (state.templateCreateRequest === controller) state.templateCreateRequest = null;
  }
}

async function submitTemplateCreatePreview() {
  if (!guardWebAction() || state.templateCreateInFlight) return;
  const payload = templateCreatePayload();
  if (!payload) {
    setTemplateCreateError("Choose a World and enter a valid ID, version, and display name.");
    return;
  }
  setTemplateCreateError("");
  setTemplateCreateBusy(true, "preview");
  try {
    const response = await requestTemplateCapture("/api/v1/templates/preview", payload);
    state.templateCreatePreviewSignature = templateCreateSignature(payload);
    renderTemplateCreatePreview(response);
  } catch (error) {
    if (error?.name !== "AbortError") setTemplateCreateError(templateCreateRequestError(error, "preview"));
  } finally {
    setTemplateCreateBusy(false);
  }
}

async function submitTemplateCreate(event) {
  event.preventDefault();
  if (!guardWebAction() || state.templateCreateInFlight) return;
  const payload = templateCreatePayload();
  const signature = templateCreateSignature(payload);
  if (!payload) {
    setTemplateCreateError("Choose a World and enter a valid ID, version, and display name.");
    return;
  }
  if (!state.templateCreatePreview || state.templateCreatePreviewSignature !== signature) {
    setTemplateCreateError("Preview this World before creating the template.");
    return;
  }
  if (!state.templateCreatePreview.can_create) {
    setTemplateCreateError("This World cannot be captured until the preview issues are resolved.");
    return;
  }
  setTemplateCreateError("");
  setTemplateCreateBusy(true, "create");
  try {
    const result = await requestTemplateCapture("/api/v1/templates", payload);
    const createdKey = result.content_hash
      ? `${result.template_id}@${result.version}#${result.content_hash}`
      : `${result.template_id}@${result.version}`;
    if (state.webView === "templates") {
      elements.domainSearch.value = "";
      setDomainRoute({ template: createdKey }, { mode: "replace" });
    }
    await loadDomainSnapshot("templates", { quiet: true, focus: createdKey });
    nativeState().domainSelections.templates = { templateKey: createdKey };
    closeTemplateCreateDialog({ restoreFocus: false, force: true });
    if (state.webView === "templates") renderDomainView();
    announce(`${result.display_name} created.`);
  } catch (error) {
    if (error?.name !== "AbortError") setTemplateCreateError(templateCreateRequestError(error, "create"));
  } finally {
    if (!elements.templateCreateBackdrop.hidden) setTemplateCreateBusy(false);
  }
}

function openTemplateCreateDialog({ worldID = null, trigger = null } = {}) {
  if (!guardWebAction()) return;
  closeActiveSurface({ restoreFocus: false });
  closeActionSheet({ restoreFocus: false });
  state.templateCreateReturnFocus = trigger || (document.activeElement instanceof HTMLElement ? document.activeElement : null);
  state.templateCreatePreview = null;
  state.templateCreatePreviewSignature = null;
  state.templateCreateWorldID = worldID || state.snapshot?.selectedWorldID || state.currentWorldID || null;
  if (elements.templateCreateID) elements.templateCreateID.value = "my-template";
  if (elements.templateCreateVersion) elements.templateCreateVersion.value = "1.0.0";
  if (elements.templateCreateName) elements.templateCreateName.value = "";
  if (elements.templateCreateSummary) elements.templateCreateSummary.value = "";
  renderTemplateCreateWorldChoices();
  clearTemplateCreatePreview();
  setTemplateCreateError("");
  setTemplateCreateBusy(false);
  elements.templateCreateBackdrop.hidden = false;
  window.requestAnimationFrame(() => elements.templateCreateWorldTrigger?.focus({ preventScroll: true }));
}

function closeTemplateCreateDialog({ restoreFocus = true, force = false } = {}) {
  if (elements.templateCreateBackdrop.hidden || (state.templateCreateInFlight && !force)) return;
  state.templateCreateRequest?.abort?.();
  state.templateCreateRequest = null;
  state.templateCreateInFlight = false;
  elements.templateCreateBackdrop.hidden = true;
  state.templateCreatePreview = null;
  state.templateCreatePreviewSignature = null;
  const returnFocus = state.templateCreateReturnFocus;
  state.templateCreateReturnFocus = null;
  if (restoreFocus && returnFocus?.isConnected) returnFocus.focus({ preventScroll: true });
}

function setWorldCreateBusy(busy) {
  state.worldCreateInFlight = busy;
  elements.worldCreateDialog.setAttribute("aria-busy", busy ? "true" : "false");
  elements.worldNameInput.disabled = busy;
  if (elements.worldTemplateChoiceTrigger) elements.worldTemplateChoiceTrigger.disabled = busy;
  elements.worldCreateCancel.disabled = busy;
  setWebActionBusy(elements.worldCreateSubmit, busy);
  elements.worldCreateSubmitLabel.textContent = busy ? "Creating…" : "Create";
}

function showWorldCreateError(message) {
  elements.worldCreateError.textContent = message;
  elements.worldCreateError.hidden = false;
}

function validWorldName(name) {
  return (
    typeof name === "string"
    && name.trim().length > 0
    && Array.from(name).length <= 128
    && !name.includes("\n")
    && !name.includes("\r")
  );
}

async function submitWorldCreation(event) {
  event.preventDefault();
  if (!guardWebAction()) {
    closeWorldCreateDialog({ restoreFocus: false, force: true });
    return;
  }
  if (state.worldCreateInFlight) return;
  const name = elements.worldNameInput.value;
  elements.worldCreateError.hidden = true;
  elements.worldCreateError.textContent = "";
  if (!validWorldName(name)) {
    showWorldCreateError("Enter a single-line world name of 1–128 characters.");
    elements.worldNameInput.focus();
    return;
  }

  setWorldCreateBusy(true);
  let created = null;
  try {
    created = await requestWorldCreation(
      name,
      state.worldCreateTemplateSelection || state.worldCreateTemplateID || "default-khoros",
    );
    state.knownWorlds = [
      ...state.knownWorlds.filter((world) => world.id !== created.id),
      { id: created.id, name: created.name, isCurrent: true },
    ].map((world) => ({ ...world, isCurrent: world.id === created.id }));
    state.currentWorldID = created.id;
    renderWorldPicker({
      worlds: state.knownWorlds,
      selectedWorldID: created.id,
      currentWorldID: created.id,
    });
    setWorldCreateBusy(false);
    elements.worldNameInput.value = "world";
    setWorldCreateTemplate("default-khoros");
    closeWorldCreateDialog({ restoreFocus: false, force: true });
    const opened = await restoreHumanViewForWorld(created.id, { historyMode: "replace" });
    elements.worldTrigger.focus({ preventScroll: true });
    announce(`${created.name} created.`);
    if (!opened) showToast("The world was created but could not be opened yet.");
  } catch (error) {
    if (error?.code === "validation") {
      showWorldCreateError("Enter a single-line world name of 1–128 characters.");
    } else {
      showWorldCreateError("The world could not be created.");
    }
  } finally {
    if (!created) setWorldCreateBusy(false);
  }
}

function showAgentAddError(message) {
  elements.agentAddError.textContent = message;
  elements.agentAddError.hidden = false;
}

function clearAgentChoices() {
  state.agentAddRequest?.abort();
  state.agentAddRequest = null;
  state.agentAddOptions = [];
  state.agentAddSelection = null;
  state.agentAddPage = null;
}

function selectedAgentOption() {
  return state.agentAddSelection?.state === "available" ? state.agentAddSelection : null;
}

function renderAgentChoice() {
  const options = state.agentAddOptions;
  const available = options.filter((agent) => agent.state === "available");
  const paged = state.agentAddPage?.total > options.length;
  const selected = selectedAgentOption();
  elements.agentChoiceMenu.replaceChildren();

  if (state.agentAddLoading) {
    elements.agentChoiceValue.textContent = "Loading agents…";
    elements.agentChoiceSymbol.hidden = true;
  } else if (selected) {
    elements.agentChoiceValue.textContent = selected.name;
    applySymbol(elements.agentChoiceSymbol, selected.visual);
    elements.agentChoiceSymbol.hidden = false;
  } else {
    elements.agentChoiceValue.textContent = paged
      ? "Choose an agent"
      : options.length ? "No agent can be added" : "No agent identities";
    elements.agentChoiceSymbol.hidden = true;
  }

  elements.agentChoiceHint.textContent = state.agentAddLoading
    ? "Reading the user-owned agent catalog."
    : paged && !available.length
      ? "No available agents on this page. Browse the other pages to choose an agent."
      : available.length
      ? "Choose a user-owned identity that can enter this World."
      : options.length
        ? "Every identity is already present here or assigned to another World."
        : "No user-owned agent identities are available.";

  for (const agent of options) {
    const eligible = agent.state === "available";
    const isSelected = agent.id === selected?.id;
    const row = node("button", "menu-row");
    row.type = "button";
    row.setAttribute("role", "menuitemradio");
    row.setAttribute("aria-checked", isSelected ? "true" : "false");
    if (!eligible) row.setAttribute("aria-disabled", "true");
    row.classList.toggle("is-selected", isSelected);
    const symbol = node("span", "agent-symbol");
    applySymbol(symbol, agent.visual);
    row.append(symbol);
    const copy = node("span", "row-copy");
    copy.append(node("span", "row-title", agent.name));
    copy.append(node("code", "row-subtitle identity-code", agent.id));
    row.append(copy);
    const stateLabel = isSelected
      ? "Selected"
      : agent.state === "present"
        ? "Present"
        : agent.state === "assignedElsewhere"
          ? "Another World"
          : "";
    row.append(node("span", "candidate-state", stateLabel));
    if (eligible) {
      row.addEventListener("click", () => {
        closeActiveSurface({ restoreFocus: false });
        state.agentAddSelection = agent;
        renderAgentChoice();
        elements.agentChoiceTrigger.focus({ preventScroll: true });
      });
    }
    elements.agentChoiceMenu.append(row);
  }

  appendMenuPager(elements.agentChoiceMenu, state.agentAddPage, "Agent choices", (offset) =>
    loadAgentChoices(state.agentAddWorldID, offset));

  const formDisabled = state.agentAddLoading || state.agentAddInFlight;
  markWebAction(elements.agentChoiceTrigger, {
    available: options.length > 0,
    busy: formDisabled,
  });
  elements.agentCoordinateX.disabled = formDisabled || !webActionsAllowed();
  elements.agentCoordinateY.disabled = formDisabled || !webActionsAllowed();
  markWebAction(elements.agentAutoAdapt, { busy: formDisabled });
  markWebAction(elements.agentAddSubmit, {
    available: Boolean(selected),
    busy: formDisabled,
  });
}

function setAgentAddLoading(loading) {
  state.agentAddLoading = loading;
  elements.agentAddDialog.setAttribute(
    "aria-busy",
    loading || state.agentAddInFlight ? "true" : "false",
  );
  renderAgentChoice();
}

function setAgentAddBusy(busy) {
  state.agentAddInFlight = busy;
  elements.agentAddDialog.setAttribute(
    "aria-busy",
    busy || state.agentAddLoading ? "true" : "false",
  );
  elements.agentAddCancel.disabled = busy;
  elements.agentAddSubmitLabel.textContent = busy ? "Adding…" : "Add agent";
  renderAgentChoice();
}

async function openAgentAddDialog() {
  if (!guardWebAction()) return;
  const worldID = state.snapshot?.selectedWorldID;
  if (!isExactID(worldID)) return;
  closeActiveSurface({ restoreFocus: false });
  state.agentAddReturnFocus = elements.addAgentButton;
  state.agentAddWorldID = worldID;
  clearAgentChoices();
  state.agentAddAutoAdapt = false;
  elements.agentAutoAdapt.setAttribute("aria-pressed", "false");
  elements.agentAutoAdapt.querySelector("img").hidden = true;
  elements.agentCoordinateX.value = "0";
  elements.agentCoordinateY.value = "0";
  elements.agentAddError.hidden = true;
  elements.agentAddError.textContent = "";
  elements.agentAddBackdrop.hidden = false;
  setAgentAddLoading(true);
  window.requestAnimationFrame(() => {
    if (!elements.agentAddBackdrop.hidden) elements.agentAddDialog.focus({ preventScroll: true });
  });
  await loadAgentChoices(worldID);
}

async function loadAgentChoices(worldID, offset = 0) {
  if (state.agentAddRequest || !worldID || !guardWebAction()) return;
  const first = state.agentAddLoading;
  const request = new AbortController();
  state.agentAddRequest = request;
  const current = () => state.agentAddRequest === request && state.agentAddWorldID === worldID
    && !elements.agentAddBackdrop.hidden;
  elements.agentAddError.hidden = true;
  try {
    const result = await requestWorldAgentOptions(worldID, offset, request.signal);
    if (!current()) return;
    state.agentAddOptions = result.agents;
    state.agentAddPage = result.page;
    if (first) {
      state.agentAddSelection = result.agents.find((agent) => agent.state === "available") || null;
    } else {
      // Browsing never silently changes the target of Add agent.
      const visible = result.agents.find((agent) => agent.id === state.agentAddSelection?.id);
      if (visible || !result.page?.total) state.agentAddSelection = visible || null;
    }
    setAgentAddLoading(false);
    if (first) {
      const target = elements.agentChoiceTrigger.disabled ? elements.agentAddCancel : elements.agentChoiceTrigger;
      target.focus({ preventScroll: true });
    } else {
      focusChoicePage(elements.agentChoiceMenu);
    }
  } catch (error) {
    if (!current()) return;
    if (first) setAgentAddLoading(false);
    showAgentAddError("The agent catalog could not be opened.");
    if (first) elements.agentAddCancel.focus({ preventScroll: true });
  } finally {
    if (current()) state.agentAddRequest = null;
  }
}

function closeAgentAddDialog({ restoreFocus = true, force = false } = {}) {
  if (elements.agentAddBackdrop.hidden || (state.agentAddInFlight && !force)) return;
  if (state.activeSurface?.panel === elements.agentChoiceMenu) {
    closeActiveSurface({ restoreFocus: false });
  }
  elements.agentAddBackdrop.hidden = true;
  state.agentAddLoading = false;
  state.agentAddWorldID = null;
  clearAgentChoices();
  const returnFocus = state.agentAddReturnFocus || elements.addAgentButton;
  state.agentAddReturnFocus = null;
  if (restoreFocus && returnFocus?.isConnected) returnFocus.focus({ preventScroll: true });
}

function parseCoordinateInput(value) {
  const text = String(value).trim();
  if (!/^-?(0|[1-9]\d*)$/.test(text)) return null;
  const numeric = Number(text);
  return Number.isSafeInteger(numeric) ? numeric : null;
}

async function submitAgentAddition(event) {
  event.preventDefault();
  if (!guardWebAction()) {
    closeAgentAddDialog({ restoreFocus: false, force: true });
    return;
  }
  if (state.agentAddInFlight || state.agentAddLoading) return;
  const worldID = state.agentAddWorldID;
  const agent = selectedAgentOption();
  const x = parseCoordinateInput(elements.agentCoordinateX.value);
  const y = parseCoordinateInput(elements.agentCoordinateY.value);
  elements.agentAddError.hidden = true;
  elements.agentAddError.textContent = "";
  if (!isExactID(worldID) || !agent || agent.state !== "available") {
    showAgentAddError("Choose an agent that can enter this World.");
    elements.agentChoiceTrigger.focus({ preventScroll: true });
    return;
  }
  if (x === null || y === null) {
    showAgentAddError("Enter complete integer coordinates for X and Y.");
    (x === null ? elements.agentCoordinateX : elements.agentCoordinateY).focus();
    return;
  }

  setAgentAddBusy(true);
  let added = null;
  try {
    added = await requestWorldAgentAddition({
      worldID,
      agentID: agent.id,
      x,
      y,
      autoAdapt: state.agentAddAutoAdapt,
    });
    setAgentAddBusy(false);
    closeAgentAddDialog({ restoreFocus: false, force: true });
    const route = currentRoute();
    const opened = await loadWorld({
      route,
      mode: state.following ? "follow-refresh" : "preserve-camera",
    });
    elements.addAgentButton.focus({ preventScroll: true });
    announce(`${added.name} added to this World.`);
    showToast(
      opened
        ? `${added.name} added at (${added.actual.x},${added.actual.y}).`
        : `${added.name} was added, but the World could not be refreshed yet.`,
    );
  } catch (error) {
    if (error?.code === "validation") {
      showAgentAddError("Choose a valid agent and complete integer coordinates.");
    } else if (error?.code === "conflict") {
      showAgentAddError("That agent is already present or belongs to another World.");
    } else {
      showAgentAddError("The agent could not be added.");
    }
  } finally {
    if (!added) setAgentAddBusy(false);
  }
}

function agentRow(agent) {
  const row = node("button", "sidebar-row agent-row");
  row.type = "button";
  markWebAction(row);
  row.dataset.agentId = agent.id;
  const selected = state.following && agent.id === state.followedAgentID;
  row.classList.toggle("is-selected", selected);
  row.setAttribute("aria-pressed", selected ? "true" : "false");
  const symbol = node("span", "agent-symbol");
  applySymbol(symbol, agent.visual);
  row.append(symbol);
  const copy = node("span", "row-copy");
  copy.append(node("span", "row-title", agent.name));
  copy.append(node("code", "row-subtitle", agent.path || agent.id));
  row.append(copy);
  row.append(node("span", "presence-dot"));
  row.setAttribute("aria-label", `${agent.name}, active agent`);
  row.addEventListener("click", () => focusAgent(agent.id));
  return row;
}

function orderedAgentLists(snapshot) {
  const primary = Array.isArray(snapshot?.primaryAgents) ? snapshot.primaryAgents : [];
  const others = Array.isArray(snapshot?.otherAgents) ? snapshot.otherAgents : [];
  const all = [...primary, ...others];
  const worldID = snapshot?.selectedWorldID;
  if (!isExactID(worldID)) return { primary, others };

  const byID = new Map(all.map((agent) => [agent.id, agent]));
  const previous = state.agentOrderByWorld.get(worldID) || [];
  const next = [
    ...previous.filter((agentID) => byID.has(agentID)),
    ...all.map((agent) => agent.id).filter((agentID) => !previous.includes(agentID)),
  ];
  state.agentOrderByWorld.set(worldID, next);
  const ordered = next.map((agentID) => byID.get(agentID)).filter(Boolean);
  return {
    primary: ordered.slice(0, 3),
    others: ordered.slice(3),
  };
}

function promoteAgentInWorldOrder(worldID, agentID) {
  if (!isExactID(worldID) || !isExactID(agentID)) return;
  const all = [
    ...(Array.isArray(state.snapshot?.primaryAgents) ? state.snapshot.primaryAgents : []),
    ...(Array.isArray(state.snapshot?.otherAgents) ? state.snapshot.otherAgents : []),
  ];
  if (!all.some((agent) => agent?.id === agentID)) return;
  const byID = new Map(all.map((agent) => [agent.id, agent]));
  const previous = state.agentOrderByWorld.get(worldID) || [];
  const next = [
    agentID,
    ...previous.filter((candidate) => candidate !== agentID && byID.has(candidate)),
    ...all.map((agent) => agent.id).filter((candidate) => candidate !== agentID && !previous.includes(candidate)),
  ];
  state.agentOrderByWorld.set(worldID, next);
}

function renderAgents(snapshot) {
  const { primary, others } = orderedAgentLists(snapshot);
  const all = [...primary, ...others];
  const worldID = snapshot?.selectedWorldID;
  const canExpand = isExactID(worldID) && all.length >= 3;
  if (!canExpand && isExactID(worldID)) state.expandedAgentWorlds.delete(worldID);
  const expanded = canExpand && state.expandedAgentWorlds.has(worldID);
  const visible = expanded ? all : primary;
  elements.primaryAgents.replaceChildren(...visible.map(agentRow));
  elements.agentsEmpty.hidden = all.length > 0;
  elements.allAgentsAnchor.hidden = !canExpand;
  elements.allAgentsLabel.textContent = `All ${all.length} agents`;
  elements.allAgentsTrigger.setAttribute("aria-expanded", expanded ? "true" : "false");
  elements.allAgentsTrigger.setAttribute(
    "aria-label",
    expanded ? "Collapse to three active agents" : `Show all ${all.length} active agents`,
  );
  setWebActionAvailable(elements.addAgentButton, isExactID(snapshot?.selectedWorldID));
}

function renderHumanView() {
  const snapshot = state.snapshot;
  const worldID = snapshot?.selectedWorldID;
  const saved = state.following ? storedHumanView(worldID) : null;
  const path = state.following ? "Saved view" : (snapshot?.container?.path || "world");
  const x = Math.round(finiteCoordinate(saved?.cameraX ?? state.cameraX));
  const y = Math.round(finiteCoordinate(saved?.cameraY ?? state.cameraY));
  const zoom = Math.round((Number(saved?.zoom ?? state.zoom) || 1) * 100);
  elements.humanViewButton.classList.toggle("is-selected", !state.following);
  elements.humanViewButton.setAttribute("aria-pressed", state.following ? "false" : "true");
  elements.humanViewButton.setAttribute(
    "aria-label",
    `My view, ${path}, position ${x}, ${y}, zoom ${zoom} percent`,
  );
}

// This preference belongs to one open world in this tab. Keep it separate
// from Follow, which deliberately moves the camera to a specific agent.
const liveMap = { world: null, timer: null, request: null, loading: false };

function pauseLiveMap() {
  window.clearTimeout(liveMap.timer);
  liveMap.timer = null;
  liveMap.request?.abort();
  liveMap.request = null;
}

function setLiveMap(world) {
  pauseLiveMap();
  liveMap.world = world;
  const on = Boolean(world);
  const row = elements.viewMenu.querySelector("[data-view-action='live']");
  row.setAttribute("aria-checked", String(on));
  row.querySelector(".menu-check").hidden = !on;
  elements.viewTrigger.classList.toggle("has-live-map", on);
  elements.viewTrigger.setAttribute("aria-label", on ? "View, live map on" : "View");
  if (on) scheduleLiveMap(0);
}

function liveMapReady() {
  return Boolean(liveMap.world) && !liveMap.loading && !state.following
    && state.webView === "world" && !document.hidden
    && state.webLifecycle === WEB_LIFECYCLE_STATES.ready
    && state.snapshot?.state === "available"
    && state.snapshot.selectedWorldID === liveMap.world;
}

function liveMapBusy() {
  // Do not replace the control a person is using, even if a read has just finished.
  return state.activeSurface || state.pointerGesture || state.sidebarResizeGesture
    || state.pendingObjectActivation || state.consoleRunning || state.selectedObject
    || document.querySelector(".dialog-backdrop:not([hidden]), .inspector-backdrop:not([hidden])")
    || elements.primaryAgents.contains(document.activeElement)
    || elements.spaceObjects.contains(document.activeElement);
}

function scheduleLiveMap(delay = FOLLOW_INTERVAL_MS) {
  if (!liveMapReady() || liveMap.request || liveMap.timer !== null) return;
  liveMap.timer = window.setTimeout(refreshLiveMap, delay);
}

async function refreshLiveMap() {
  liveMap.timer = null;
  if (!liveMapReady() || liveMap.request) return;
  if (liveMapBusy()) {
    scheduleLiveMap();
    return;
  }
  const previous = state.snapshot;
  const world = liveMap.world;
  const container = previous.container?.id || world;
  const generation = state.webLifecycleGeneration;
  const request = new AbortController();
  liveMap.request = request;
  const started = performance.now();
  try {
    const path = worldAPIPath({ world, container: container === world ? null : container });
    const payload = await requestJSON(path, { signal: request.signal, generation, retry: false });
    if (liveMap.request !== request || !liveMapReady() || !webGenerationCurrent(generation)
        || state.snapshot !== previous || liveMapBusy()) return;
    const next = normalizedWorldSnapshot(payload);
    if (next.state !== "available" || next.selectedWorldID !== world || next.focusedAgentID
        || (next.container?.id || world) !== container) throw responseInvalidError();
    if (JSON.stringify(previous) === JSON.stringify(next)) return;
    state.snapshot = next;
    reconcileConsoleContext(previous, next);
    renderSnapshot("preserve-camera");
  } catch (error) {
    if (liveMap.request === request && webGenerationCurrent(generation) && error?.name !== "AbortError") {
      setLiveMap(null);
      showToast("Live map stopped. Check the world and turn it on again in View.");
    }
  } finally {
    if (liveMap.request === request) {
      liveMap.request = null;
      // A large world may take seconds to read. Back off between completed reads.
      scheduleLiveMap(Math.max(FOLLOW_INTERVAL_MS, (performance.now() - started) * 3));
    }
  }
}

function stopFollowPolling() {
  window.clearTimeout(state.followTimer);
  state.followTimer = null;
  state.followGeneration += 1;
  state.followRequest?.abort();
  state.followRequest = null;
}

function leaveFollowForManualNavigation() {
  if (!state.following) return;
  stopFollowPolling();
  state.following = false;
  state.followedAgentID = null;
  updateStructuralPath();
  const world = state.snapshot?.selectedWorldID;
  const container = state.snapshot?.container?.id;
  if (isExactID(world)) {
    updateRoute(
      {
        world,
        container: isExactID(container) && container !== world ? container : null,
      },
      "replace",
    );
  }
  renderAgents(state.snapshot);
  renderHumanView();
  scheduleLiveMap();
}

async function restoreHumanViewForWorld(
  worldID = state.snapshot?.selectedWorldID,
  { returnFocus = null, historyMode = "push" } = {},
) {
  if (
    state.webLifecycle !== WEB_LIFECYCLE_STATES.ready
    && state.webLifecycle !== WEB_LIFECYCLE_STATES.bootstrapping
    && !guardWebAction({ notify: false })
  ) return false;
  const webGeneration = state.webLifecycleGeneration;
  if (!isExactID(worldID)) return false;
  stopFollowPolling();
  state.following = false;
  state.followedAgentID = null;
  updateStructuralPath();
  const saved = storedHumanView(worldID) || {
    containerID: worldID,
    cameraX: 0,
    cameraY: 0,
    zoom: 1,
    keyboardCell: { x: 0, y: 0 },
  };
  const hasContainerHint = isExactID(saved.containerID) && saved.containerID !== worldID;
  const route = {
    world: worldID,
    container: hasContainerHint ? saved.containerID : null,
  };
  updateRoute(route, historyMode);
  let opened = await loadWorld({
    route,
    mode: "restore-human",
    camera: saved,
    suppressUnavailable: hasContainerHint,
  });
  if (!webGenerationCurrent(webGeneration)) return false;
  if (!opened && hasContainerHint) {
    const safe = {
      containerID: worldID,
      cameraX: 0,
      cameraY: 0,
      zoom: 1,
      keyboardCell: { x: 0, y: 0 },
    };
    saveStoredHumanView(worldID, safe);
    updateRoute({ world: worldID }, "replace");
    opened = await loadWorld({ route: { world: worldID }, mode: "reset-human", camera: safe });
    if (!webGenerationCurrent(webGeneration)) return false;
    if (opened) showToast("My view returned to this world's root.");
  }
  if (opened && returnFocus?.isConnected) returnFocus.focus({ preventScroll: true });
  return opened;
}

async function focusAgent(agentID) {
  if (!guardWebAction({ notify: false })) return;
  const webGeneration = state.webLifecycleGeneration;
  const world = state.snapshot?.selectedWorldID;
  if (!isExactID(world) || !isExactID(agentID)) return;
  revealMapFromSidebar();
  promoteAgentInWorldOrder(world, agentID);
  if (!state.following) saveHumanView();
  stopFollowPolling();
  state.following = true;
  state.followedAgentID = agentID;
  const generation = state.followGeneration;
  updateRoute({ world, focus: agentID });
  const opened = await loadWorld({ route: { world, focus: agentID }, mode: "follow" });
  if (!webGenerationCurrent(webGeneration) || generation !== state.followGeneration
      || !state.following || state.followedAgentID !== agentID || state.webView !== "world") return;
  if (!opened) {
    await restoreHumanViewForWorld(world, { historyMode: "replace" });
    return;
  }
  scheduleFollowPoll(generation);
  announce(`Following ${agentName(agentID)}.`);
}

function scheduleFollowPoll(generation = state.followGeneration, delay = FOLLOW_INTERVAL_MS) {
  window.clearTimeout(state.followTimer);
  state.followTimer = null;
  if (!state.following || generation !== state.followGeneration
      || state.webView !== "world" || document.hidden) return;
  state.followTimer = window.setTimeout(() => pollFollow(generation), delay);
}

async function pollFollow(generation) {
  if (
    !state.following
    || state.followRequest
    || state.webView !== "world"
    || generation !== state.followGeneration
    || document.hidden
  ) return;
  const world = state.snapshot?.selectedWorldID;
  const agentID = state.followedAgentID;
  if (!isExactID(world) || !isExactID(agentID)) return;
  const webGeneration = state.webLifecycleGeneration;
  if (liveMap.loading || liveMapBusy()) {
    scheduleFollowPoll(generation);
    return;
  }
  const sequence = state.loadingSequence;
  const request = new AbortController();
  state.followRequest = request;
  const started = performance.now();
  try {
    const payload = await requestJSON(worldAPIPath({ world, focus: agentID }), {
      generation: webGeneration, signal: request.signal,
    });
    requireWebGeneration(webGeneration);
    if (generation !== state.followGeneration || !state.following || document.hidden
        || state.webView !== "world" || state.followedAgentID !== agentID
        || sequence !== state.loadingSequence || liveMapBusy()) return;
    const snapshot = normalizedWorldSnapshot(payload);
    if (snapshot.selectedWorldID !== world || snapshot.focusedAgentID !== agentID
        || snapshot.state !== "available") throw responseInvalidError();
    reconcileConsoleContext(state.snapshot, snapshot);
    state.snapshot = snapshot;
    renderSnapshot("follow-refresh");
  } catch (error) {
    if (webGenerationCurrent(webGeneration) && generation === state.followGeneration
        && sequence === state.loadingSequence && state.following && error?.name !== "AbortError") {
      if (error?.code === "hostOffline") return;
      announce("The followed agent is no longer available. Returning to My view.");
      await restoreHumanViewForWorld(world, { historyMode: "replace" });
    }
  } finally {
    if (state.followRequest === request) {
      state.followRequest = null;
      scheduleFollowPoll(generation, Math.max(FOLLOW_INTERVAL_MS, (performance.now() - started) * 3));
    }
  }
}

function agentName(agentID) {
  const agents = [
    ...(state.snapshot?.primaryAgents || []),
    ...(state.snapshot?.otherAgents || []),
  ];
  return agents.find((agent) => agent.id === agentID)?.name || "agent";
}

// This list is local to the visible container. The exact World index also
// includes nested, held and attached instances, with its own pagination.
function renderSpaceOverview(snapshot) {
  const list = elements.spaceObjects;
  list.replaceChildren();
  if (snapshot?.state !== "available") {
    elements.spaceTitle.textContent = "World";
    elements.spaceTitle.removeAttribute("title");
    elements.mapSummary.textContent = "";
    elements.zoomIndicator.textContent = "—";
    renderMapCoordinate(null);
    for (const button of elements.mapActions) setWebActionAvailable(button, false);
    return;
  }
  const nested = snapshot.container?.parentContainerID;
  const instance = nested && worldSelectableObjects(snapshot).find((item) => item.id === snapshot.container.id);
  const name = instance ? humanObjectName(instance) : nested ? snapshot.container.name : snapshot.worldName;
  elements.spaceTitle.textContent = name || elements.worldTriggerLabel.textContent;
  elements.spaceTitle.title = elements.spaceTitle.textContent;
  const placed = (snapshot.objects || []).filter((object) => getCoordinates(object) && isExactID(object.id));
  const agents = allVisibleAgents().length;
  elements.mapSummary.textContent = `${placed.length} object${placed.length === 1 ? "" : "s"}  ·  ${agents} agent${agents === 1 ? "" : "s"}`;
  if (!placed.length) list.append(node("p", "sidebar-empty", "No objects placed here."));
  for (const object of placed.slice(0, 8)) {
    const { x, y } = getCoordinates(object);
    const row = node("button", "sidebar-row space-object");
    row.type = "button";
    row.title = `${humanObjectName(object)} (${x}, ${y})`;
    row.setAttribute("aria-haspopup", "dialog");
    markWebAction(row);
    row.append(
      domainIconMark(object.visual, "row-symbol"),
      node("span", "row-title", humanObjectName(object)),
      node("code", "object-position", `${x}, ${y}`),
    );
    row.addEventListener("click", () => {
      if (state.snapshot?.selectedWorldID !== snapshot.selectedWorldID
        || state.snapshot?.container?.id !== snapshot.container?.id) return;
      void openObject(object.id, row);
    });
    list.append(row);
  }
  if (placed.length > 8) list.append(node("p", "sidebar-empty", `Showing 8 of ${placed.length} objects here.`));
}

function renderWorldInventoryShortcut(snapshot) {
  renderSpaceOverview(snapshot);
  const button = elements.inventoryShortcut;
  const countElement = elements.inventoryCount;
  if (!button || !countElement) return;
  const worldID = snapshot?.selectedWorldID;
  const available = snapshot?.state === "available" && isExactID(worldID);
  button.disabled = !available;
  button.setAttribute("aria-haspopup", "dialog");
  button.setAttribute("aria-expanded", "false");
  if (!available) {
    countElement.textContent = "";
    button.setAttribute("aria-label", "All world objects unavailable until a World is selected");
    state.worldObjectIndexPage = null;
    return;
  }
  const count = Number.isSafeInteger(snapshot.concreteObjectCount)
    ? snapshot.concreteObjectCount
    : Array.isArray(snapshot.objectIndex) ? snapshot.objectIndex.length : 0;
  const label = `${count} object${count === 1 ? "" : "s"}`;
  countElement.textContent = label;
  button.setAttribute("aria-label", `All world objects, ${count} concrete object${count === 1 ? "" : "s"} in this World`);
}

function objectIndexLocationLabel(object) {
  const kind = formatKey(String(object?.locationKind || "location"));
  const path = typeof object?.path === "string" && object.path ? object.path : "Unavailable";
  return `${kind} · ${path}`;
}

function renderWorldObjectIndexDialog() {
  const page = state.worldObjectIndexPage;
  resetDialogFrame(
    "All world objects",
    "Every exact object in this World, including placed, nested, held, and attached instances.",
  );
  if (!page || page.state !== "available") {
    elements.operationDetail.append(
      node("p", "inline-status is-error", page?.message || "The object list for this World is unavailable."),
      resetDialogCancel(),
    );
    return;
  }
  const count = Number.isSafeInteger(page.concreteObjectCount) ? page.concreteObjectCount : page.objects.length;
  elements.operationDetail.append(
    node("p", "native-detail-copy", `${count} concrete object${count === 1 ? "" : "s"}. Select an exact object to open its Overview and Using surfaces.`),
  );
  if (page.availability?.state === "degraded") {
    elements.operationDetail.append(
      node("p", "native-notice native-notice-warning", "Some object details are unavailable. The exact object list remains bounded."),
    );
  }
  const list = node("div", "object-index-list");
  for (const object of page.objects) {
    const name = humanObjectName(object);
    const row = node("button", "object-index-row");
    row.type = "button";
    markWebAction(row);
    row.setAttribute("aria-label", `Open ${name}, ${objectIndexLocationLabel(object)}`);
    row.append(domainIconMark(object.visual, "native-chip-symbol"));
    const copy = node("span", "object-index-row-copy");
    copy.append(node("span", "object-index-row-title", name));
    copy.append(node("code", "object-index-row-meta", object.id));
    row.append(copy);
    row.append(node("span", "object-index-more", formatKey(object.locationKind || "Object")));
    row.append(node("span", "object-index-row-path", object.path || "Unavailable"));
    row.addEventListener("click", () => {
      closeActionSheet({ restoreFocus: false });
      void openObject(object.id, elements.inventoryShortcut);
    });
    list.append(row);
  }
  if (!page.objects.length) {
    list.append(node("p", "object-workspace-empty", "No concrete objects are currently materialized in this World."));
  }
  elements.operationDetail.append(list);
  const actions = node("div", "object-index-actions");
  if (page.nextCursor) {
    const more = node("button", "secondary-button", state.worldObjectIndexLoading ? "Loading…" : "Load more objects");
    more.type = "button";
    more.disabled = state.worldObjectIndexLoading;
    markWebAction(more, { available: !state.worldObjectIndexLoading });
    more.addEventListener("click", () => void loadMoreWorldObjectIndex(more));
    actions.append(more);
  }
  actions.append(resetDialogCancel());
  elements.operationDetail.append(actions);
}

async function loadMoreWorldObjectIndex(trigger = null) {
  const page = state.worldObjectIndexPage;
  const worldID = page?.worldID;
  const cursor = page?.nextCursor;
  if (state.worldObjectIndexLoading || page?.state !== "available" || !isExactID(worldID) || !isExactID(cursor)) return;
  const generation = state.webLifecycleGeneration;
  const sequence = state.worldObjectIndexSequence;
  state.worldObjectIndexLoading = true;
  if (trigger) setWebActionBusy(trigger, true);
  try {
    const next = await requestWorldObjectIndexPage(worldID, { cursor, limit: 128, generation });
    requireWebGeneration(generation);
    if (sequence !== state.worldObjectIndexSequence) return;
    if (next.state !== "available" || next.worldID !== worldID
      || next.objects.some((object) => object.id <= cursor)) {
      throw responseInvalidError();
    }
    const known = new Set(page.objects.map((object) => object.id));
    if (next.objects.some((object) => known.has(object.id))) throw responseInvalidError();
    state.worldObjectIndexPage = {
      ...next,
      objects: [...page.objects, ...next.objects],
      concreteObjectCount: next.concreteObjectCount,
    };
    renderWorldObjectIndexDialog();
  } catch (error) {
    if (error?.code === "stale" || error?.name === "AbortError") return;
    if (error?.code === RESPONSE_INVALID_ERROR_CODE) {
      showToast(RESPONSE_INVALID_MESSAGE);
    } else {
      showToast("More World objects could not be loaded.");
    }
  } finally {
    state.worldObjectIndexLoading = false;
    if (trigger?.isConnected) setWebActionBusy(trigger, false);
  }
}

async function openWorldObjectIndex(trigger = elements.inventoryShortcut) {
  if (!guardWebAction({ notify: false })) return;
  const worldID = state.snapshot?.selectedWorldID;
  if (!isExactID(worldID) || !trigger) return;
  const generation = state.webLifecycleGeneration;
  const sequence = ++state.worldObjectIndexSequence;
  state.worldObjectIndexLoading = true;
  state.worldObjectIndexPage = null;
  if (!openManagementDialog({
    title: "All world objects",
    summary: "Every exact object in this World, including placed, nested, held, and attached instances.",
    trigger,
  })) {
    state.worldObjectIndexLoading = false;
    return;
  }
  resetDialogFrame("All world objects", "Reading the objects in this world…");
  const loading = node("p", "inline-status", "Loading placed, nested, held, and attached objects…");
  loading.setAttribute("role", "status");
  loading.setAttribute("aria-live", "polite");
  elements.operationDetail.append(loading, resetDialogCancel());
  try {
    const page = await requestWorldObjectIndexPage(worldID, { limit: 128, generation });
    requireWebGeneration(generation);
    if (sequence !== state.worldObjectIndexSequence || state.snapshot?.selectedWorldID !== worldID) return;
    state.worldObjectIndexPage = page;
    renderWorldObjectIndexDialog();
  } catch (error) {
    if (error?.code === "stale" || error?.name === "AbortError") return;
    if (sequence !== state.worldObjectIndexSequence) return;
    state.worldObjectIndexPage = {
      state: "unavailable",
      message: error?.code === RESPONSE_INVALID_ERROR_CODE
        ? RESPONSE_INVALID_MESSAGE
        : "The object list for this World is unavailable.",
      worldID,
      objects: [],
      concreteObjectCount: 0,
      nextCursor: null,
      availability: { state: "degraded", issues: [] },
    };
    renderWorldObjectIndexDialog();
  } finally {
    if (sequence === state.worldObjectIndexSequence) state.worldObjectIndexLoading = false;
  }
}

async function renderPins() {
  const generation = state.webLifecycleGeneration;
  const snapshotAtStart = state.snapshot;
  const worldID = snapshotAtStart?.selectedWorldID;
  const ids = pinnedIDs(worldID, snapshotAtStart);
  elements.pinnedObjects.replaceChildren();
  if (!ids.length || !isExactID(worldID)) return;

  const direct = new Map(worldSelectableObjects(snapshotAtStart).map((object) => [object.id, object]));
  let results;
  try {
    results = await Promise.all(
      ids.map(async (objectID) => {
        if (direct.has(objectID)) return { objectID, object: direct.get(objectID) };
        try {
          const response = normalizedObjectSnapshot(await requestJSON(
            `/api/v1/object?world=${encodeURIComponent(worldID)}&object=${encodeURIComponent(objectID)}`,
            { generation },
          ));
          requireWebGeneration(generation);
          if (response.worldID !== worldID || response.state !== "available" || response.object?.id !== objectID) {
            throw responseInvalidError();
          }
          return { objectID, object: response.object };
        } catch (error) {
          if (error?.code === RESPONSE_INVALID_ERROR_CODE || error?.code === "stale") throw error;
          return { objectID, object: null };
        }
      }),
    );
    requireWebGeneration(generation);
  } catch (error) {
    if (error?.code === "stale" || error?.name === "AbortError") return;
    showToast(error?.code === RESPONSE_INVALID_ERROR_CODE
      ? RESPONSE_INVALID_MESSAGE
      : "Pinned objects could not be read.");
    return;
  }
  if (state.snapshot !== snapshotAtStart || !webGenerationCurrent(generation)) return;

  for (const result of results) {
    const row = node("button", "sidebar-row pinned-row");
    row.type = "button";
    markWebAction(row);
    const symbol = node("span", "row-icon identity-symbol");
    applySymbol(symbol, result.object?.visual);
    row.append(symbol);
    const copy = node("span", "row-copy");
    copy.append(node("span", "row-title", result.object ? humanObjectName(result.object) : "Unavailable"));
    copy.append(node("code", "row-subtitle", result.objectID));
    row.append(copy);
    if (result.object) {
      row.setAttribute("aria-label", `Pinned object: ${humanObjectName(result.object)}`);
      row.addEventListener("click", () => openObject(result.objectID, row));
    } else {
      row.append(node("span", "menu-meta", "Unpin"));
      row.setAttribute("aria-label", "Unavailable pinned object. Unpin.");
      row.title = "Unpin unavailable object";
      row.addEventListener("click", () => {
        if (!guardWebAction()) return;
        setPinned(worldID, result.objectID, false);
        renderPins();
        showToast("Unavailable object unpinned.");
      });
    }
    elements.pinnedObjects.append(row);
  }
}

function renderReports(snapshot) {
  const notifications = worldNotifications(snapshot);
  elements.reportCount.textContent = `Showing ${notifications.length} recent`;
  elements.reportList.replaceChildren();
  const latest = notifications[0];
  const preview = latest?.title || latest?.body || "No notifications";
  const hasUnread = Boolean(latest) && reportSeen(snapshot?.selectedWorldID) !== latest.id;
  elements.notificationPreview.textContent = preview;
  elements.notificationCue.hidden = !hasUnread;
  elements.notificationTrigger.setAttribute(
    "aria-label",
    `${hasUnread ? "New notification available. " : "Notifications. "}${preview}`,
  );

  if (!notifications.length) {
    const empty = node("p", "sidebar-empty", "No recent human notifications in this world.");
    elements.reportList.append(empty);
    return;
  }

  for (const report of notifications) {
    const row = node("button", "report-row");
    row.type = "button";
    markWebAction(row);
    row.append(icon("bell", "", ""));
    const copy = node("span", "report-copy");
    copy.append(node("strong", "", report.title || report.type || "Notification"));
    copy.append(node("span", "", report.body || report.type || "Stored notification"));
    row.append(copy);
    row.append(node("time", "report-time", relativeTime(report.timestamp)));
    row.addEventListener("click", () => {
      closeActiveSurface({ restoreFocus: false });
      markReportSeen(report);
      openReportDetail(report, elements.notificationTrigger);
    });
    elements.reportList.append(row);
  }
}

function openReportDetail(report, trigger) {
  if (!guardWebAction({ notify: false })) return;
  if (!report || typeof report !== "object") return;
  openManagementDialog({
    title: report.title || report.type || "Notification",
    summary: `Stored ${relativeTime(report.timestamp)} · ${report.type || "notification"}`,
    trigger,
  });
  const detail = node("article", "report-detail");
  if (report.body) detail.append(node("p", "report-detail-body", report.body));
  const identity = node("dl", "native-detail-grid");
  identity.append(
    valueLine("Notification ID", report.id, { mono: true }),
    valueLine("Type", report.type || "—", { mono: true }),
    valueLine("Recorded", compactDate(report.timestamp) || "Stored"),
  );
  detail.append(contentSection("Notification", identity));
  const lineage = node("dl", "native-detail-grid");
  lineage.append(
    valueLine("Source", report.source || "object", { mono: true }),
    valueLine("World", report.worldID, { mono: true }),
    valueLine("Object", report.objectID, { mono: true }),
    valueLine("Inventory source", report.inventoryObjectID, { mono: true }),
    valueLine("Inventory revision", report.inventoryRevision === undefined ? "—" : String(report.inventoryRevision)),
  );
  detail.append(contentSection("Lineage", lineage));
  if (report.sourceMetadata && typeof report.sourceMetadata === "object") {
    detail.append(contentSection("Source details", renderData(report.sourceMetadata, "source metadata")));
  }
  const payload = report.payload && typeof report.payload === "object"
    ? renderData(report.payload, "payload")
    : node("p", "report-detail-empty", "No structured notification payload was stored.");
  detail.append(contentSection("Payload", payload));
  if (isExactID(report.objectID) && isExactID(report.worldID)) {
    const actions = node("div", "operation-actions");
    const object = node("button", "native-button");
    object.type = "button";
    markWebAction(object);
    object.append(icon("cube", "control-icon"), node("span", "", "Open object"));
    object.addEventListener("click", async () => {
      if (!guardWebAction()) return;
      const generation = state.webLifecycleGeneration;
      closeActionSheet({ restoreFocus: false });
      if (state.snapshot?.selectedWorldID !== report.worldID) {
        switchWebView("world", { historyMode: null });
        updateRoute({ world: report.worldID }, "push");
        const opened = await loadWorld({ route: { world: report.worldID }, mode: "preserve-camera" });
        if (!webGenerationCurrent(generation)) return;
        if (!opened) return;
      }
      openObject(report.objectID, trigger);
    });
    actions.append(object);
    detail.append(actions);
  }
  elements.operationDetail.append(detail);
}

function relativeTime(value) {
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return "Stored";
  const seconds = Math.round((Date.now() - date.getTime()) / 1000);
  if (seconds < 60) return "Now";
  if (seconds < 3600) return `${Math.floor(seconds / 60)}m`;
  if (seconds < 86400) return `${Math.floor(seconds / 3600)}h`;
  return `${Math.floor(seconds / 86400)}d`;
}

function allVisibleAgents() {
  const snapshot = state.snapshot;
  if (!snapshot?.container) return [];
  const map = new Map();
  for (const agent of [...(snapshot.primaryAgents || []), ...(snapshot.otherAgents || [])]) {
    if (agent.containerID === snapshot.container.id) map.set(agent.id, agent);
  }
  return Array.from(map.values());
}

function screenPosition(coordinate) {
  const rect = elements.worldViewport.getBoundingClientRect();
  const cell = Number.parseFloat(getComputedStyle(document.documentElement).getPropertyValue("--cell-size")) * state.zoom;
  const availableHeight = rect.height;
  return {
    left: rect.width / 2 + (coordinate.x - state.cameraX) * cell,
    top: availableHeight / 2 + (coordinate.y - state.cameraY) * cell,
    cell,
  };
}

function worldCellElementID(coordinate) {
  return `world-cell-${coordinate.x}-${coordinate.y}`;
}

function renderAxes(rect, cell, startX, endX, startY, endY) {
  const originX = rect.width / 2 - state.cameraX * cell;
  const originY = rect.height / 2 - state.cameraY * cell;
  const layer = elements.worldLayer;
  layer.style.setProperty("--grid-cell", `${cell}px`);
  layer.style.setProperty("--grid-x", `${(originX - cell / 2) % cell}px`);
  layer.style.setProperty("--grid-y", `${(originY - cell / 2) % cell}px`);
  layer.style.setProperty("--origin-x", `${originX}px`);
  layer.style.setProperty("--origin-y", `${originY}px`);
  const ticks = document.createDocumentFragment();
  const stride = cell < 48 ? 2 : 1;
  for (let x = startX; x <= endX; x += 1) {
    const left = rect.width / 2 + (x - state.cameraX) * cell;
    if (left < 26 || left > rect.width - 14 || x % stride) continue;
    const tick = node("span", "map-tick tick-x", x);
    tick.style.left = `${left}px`;
    ticks.append(tick);
  }
  for (let y = startY; y <= endY; y += 1) {
    const top = rect.height / 2 + (y - state.cameraY) * cell;
    if (top < 26 || top > rect.height - 14 || y % stride) continue;
    const tick = node("span", "map-tick tick-y", y);
    tick.style.top = `${top}px`;
    ticks.append(tick);
  }
  layer.replaceChildren(ticks);
}

function renderMapCoordinate(coordinate) {
  elements.mapCoordinate.textContent = coordinate
    ? `X ${coordinate.x}  Y ${coordinate.y}`
    : "X —  Y —";
}

function renderWorld() {
  const snapshot = state.snapshot;
  if (snapshot?.state !== "available") return;
  const rect = elements.worldViewport.getBoundingClientRect();
  if (!rect.width || !rect.height) return;
  const baseCell = Number.parseFloat(getComputedStyle(document.documentElement).getPropertyValue("--cell-size"));
  const cell = baseCell * state.zoom;
  const columns = Math.ceil(rect.width / cell) + 4;
  const availableHeight = rect.height;
  const startX = Math.floor(state.cameraX - columns / 2);
  const endX = Math.ceil(state.cameraX + columns / 2);
  const halfUsableRows = availableHeight / (2 * cell);
  const startY = Math.floor(state.cameraY - halfUsableRows);
  const endY = Math.ceil(state.cameraY + halfUsableRows);
  const occupancy = new Map();
  for (const object of snapshot.objects || []) {
    const coordinate = getCoordinates(object);
    if (!coordinate) continue;
    const key = `${coordinate.x},${coordinate.y}`;
    const cell = occupancy.get(key) || { objects: [], agents: [] };
    cell.objects.push(object);
    occupancy.set(key, cell);
  }
  for (const agent of allVisibleAgents()) {
    const coordinate = getCoordinates(agent);
    if (!coordinate) continue;
    const key = `${coordinate.x},${coordinate.y}`;
    const cell = occupancy.get(key) || { objects: [], agents: [] };
    cell.agents.push(agent);
    occupancy.set(key, cell);
  }
  for (const cell of occupancy.values()) {
    cell.objects.sort((left, right) => (left.id < right.id ? -1 : left.id > right.id ? 1 : 0));
    cell.agents.sort((left, right) => (left.id < right.id ? -1 : left.id > right.id ? 1 : 0));
  }

  const cells = document.createDocumentFragment();
  for (let y = startY; y <= endY; y += 1) {
    for (let x = startX; x <= endX; x += 1) {
      const occupants = occupancy.get(`${x},${y}`) || { objects: [], agents: [] };
      const control = worldCell({ x, y }, occupants);
      if ((occupants.objects.length || occupants.agents.length)
        && !occupancy.has(`${x - 1},${y}`) && !occupancy.has(`${x + 1},${y}`)) {
        control.classList.add("has-label-space");
      }
      cells.append(control);
    }
  }
  renderAxes(rect, cell, startX, endX, startY, endY);
  elements.entityLayer.replaceChildren(cells);
  const activeCoordinate = state.keyboardCell;
  const activeCell = activeCoordinate
    ? document.getElementById(worldCellElementID(activeCoordinate))
    : null;
  elements.worldViewport.setAttribute("aria-activedescendant", activeCell?.id || "");
  elements.worldViewport.dataset.activeCoordinate = activeCell
    ? `${activeCoordinate.x},${activeCoordinate.y}`
    : "";
  elements.worldViewport.classList.toggle("labels-hidden", !state.labels);
  elements.zoomIndicator.textContent = `${Math.round(state.zoom * 100)}%`;
  renderMapCoordinate(consoleContextFor().liveCoordinate || state.keyboardCell);
  for (const button of elements.mapActions) {
    const action = button.dataset.mapAction;
    setWebActionAvailable(button, (action !== "zoom-in" || state.zoom < MAX_ZOOM)
      && (action !== "zoom-out" || state.zoom > MIN_ZOOM));
  }
  renderHumanView();
}

function worldCell(coordinate, occupants) {
  const control = node("button", "world-cell");
  control.type = "button";
  markWebAction(control);
  control.tabIndex = -1;
  control.id = worldCellElementID(coordinate);
  control.dataset.x = String(coordinate.x);
  control.dataset.y = String(coordinate.y);
  control.dataset.keyboardCoordinate = `${coordinate.x},${coordinate.y}`;
  const keyboardActive = state.keyboardCell?.x === coordinate.x && state.keyboardCell?.y === coordinate.y;
  control.classList.toggle("is-keyboard-active", keyboardActive);
  if (keyboardActive) control.setAttribute("aria-current", "location");
  const position = screenPosition(coordinate);
  control.style.left = `${position.left}px`;
  control.style.top = `${position.top}px`;
  control.style.setProperty("--world-zoom", String(state.zoom));

  const object = occupants.objects[0] || null;
  const representativeAgent = occupants.agents[0] || null;
  const held = representativeAgent?.primaryHeldObject || null;
  if (!object && !representativeAgent) {
    control.classList.add("is-empty");
  } else {
    control.classList.add("is-occupied");
    if (representativeAgent) {
      const agentColor = visualFor(representativeAgent.visual).color;
      control.classList.add("has-agent");
      control.style.setProperty("--agent-color", agentColor);
      if (held?.visual) {
        control.classList.add("agent-holding");
        control.style.setProperty("--agent-contrast", contrastColor(agentColor));
        const symbol = node("span", "cell-symbol held-object-symbol");
        applySymbol(symbol, held.visual);
        symbol.style.setProperty("--entity-color", contrastColor(agentColor));
        control.append(symbol);
      }
    }
    if (object && !held?.visual) {
      const symbol = node("span", "cell-symbol placed-object-symbol");
      applySymbol(symbol, object.visual);
      control.append(symbol);
    }
    const label = object ? humanObjectName(object) : representativeAgent.name;
    control.append(node("span", "entity-label", label));
    control.title = descriptionForOccupants(occupants);
    if (occupants.agents.length > 1) {
      control.append(node("span", "cell-occupant-count", String(occupants.agents.length)));
    }
  }
  control.setAttribute(
    "aria-label",
    `Position (${coordinate.x},${coordinate.y}). ${descriptionForOccupants(occupants)}`,
  );
  control.addEventListener("pointerenter", () => {
    if (!state.pointerGesture?.dragging) setConsoleHover(coordinate);
  });
  control.addEventListener("pointerleave", () => {
    if (!state.pointerGesture?.dragging) setConsoleHover(null);
  });
  control.addEventListener("click", () => handleCellClick(coordinate, occupants, control));
  control.addEventListener("dblclick", (event) => {
    const objectToOpen = occupants.objects.length === 1 ? occupants.objects[0] : null;
    if (!objectToOpen?.hasContainer) return;
    cancelPendingObjectActivation();
    event.preventDefault();
    openContainerObject(objectToOpen);
  });
  return control;
}

function descriptionForOccupants(occupants) {
  const names = [
    ...occupants.objects.map((value) => `${humanObjectName(value)}, object`),
    ...occupants.agents.map((value) => {
      const holding = value.primaryHeldObject ? ", holding an object" : "";
      return `${value.name}, agent${holding}`;
    }),
  ];
  return names.length ? names.join(". ") : "Empty position";
}

function cancelPendingObjectActivation() {
  if (!state.pendingObjectActivation) return;
  window.clearTimeout(state.pendingObjectActivation.timer);
  state.pendingObjectActivation = null;
}

function shouldConsumeEmptyCellDismissal(activeSurface, target) {
  if (!(target instanceof Element)) return false;
  return activeSurface?.panel === elements.cellQuickMenu
    && activeSurface.trigger.classList.contains("is-occupied")
    && Boolean(target.closest(".world-cell.is-empty"));
}

function handleCellClick(coordinate, occupants, trigger) {
  if (!guardWebAction({ notify: false })) return;
  if (state.suppressNextMapClick) return;
  cancelPendingObjectActivation();
  const object = occupants.objects.length === 1 ? occupants.objects[0] : null;
  const open = () => {
    state.pendingObjectActivation = null;
    openCellQuickMenu(coordinate, occupants, trigger);
  };
  if (object?.hasContainer) {
    state.pendingObjectActivation = {
      objectID: object.id,
      timer: window.setTimeout(open, OBJECT_CLICK_DELAY_MS),
    };
  } else {
    open();
  }
}

function quickMenuRow(iconName, label, action, meta = null, { available = true } = {}) {
  const row = node("button", "menu-row");
  row.type = "button";
  markWebAction(row, { available });
  row.setAttribute("role", "menuitem");
  if (!available) row.setAttribute("aria-disabled", "true");
  row.append(icon(iconName));
  row.append(node("span", "row-title", label));
  if (meta) row.append(node("span", "menu-meta", meta));
  row.addEventListener("click", action);
  return row;
}

function canDeleteWorldObject(object) {
  return !isFixedBackpackAttachment(object)
    && object?.deleteEligible !== false
    && object?.canDelete !== false
    // The canonical delete capability scopes the request by Inventory source
    // as well as the exact concrete object. Do not open a form that can only
    // fail because a legacy/partial projection omitted that lineage.
    && isExactID(worldObjectSourceID(object));
}

function isBackpackForbiddenAction(action, source) {
  if (!isFixedBackpackAttachment(source)) return false;
  const description = [action?.id, action?.label, action?.summary, action?.title]
    .filter((value) => typeof value === "string")
    .join(" ")
    .toLocaleLowerCase();
  return /\b(drop|delete|remove|move|world)\b/.test(description)
    || description.includes("inventorycopiesdelete")
    || description.includes("worldobjectmove");
}

function worldObjectSourceID(object) {
  const candidates = [
    object?.sourceID,
    object?.sourceId,
    object?.inventoryObjectID,
    object?.inventoryObjectId,
    object?.inventorySourceID,
    object?.inventorySourceId,
    object?.sourceObjectID,
    object?.lineage?.inventoryObjectID,
    object?.lineage?.inventoryObjectId,
    object?.lineage?.inventorySourceID,
    object?.lineage?.inventorySourceId,
    object?.lineage?.sourceID,
    object?.lineage?.sourceId,
  ];
  return candidates.find(isExactID) || null;
}

function worldObjectSourceOptions(worldID) {
  const snapshot = domainSnapshotFor("inventory");
  const sources = Array.isArray(snapshot?.sources) ? snapshot.sources : [];
  const unique = new Map();
  for (const source of sources) {
    if (!isExactID(source?.id) || unique.has(source.id)) continue;
    const binding = source.worldBindingID || source.worldID;
    if (binding && binding !== worldID) continue;
    unique.set(source.id, source);
  }
  return Array.from(unique.values()).sort((left, right) => {
    // Match the application service contract: sources already installed in
    // this World are the first choices; reusable General sources follow.
    // Keeping this ordering in the shared projection avoids a Web-only
    // preference that would diverge from CLI completion.
    const leftWorld = inventorySourceGroupID(left) === "general" ? 1 : 0;
    const rightWorld = inventorySourceGroupID(right) === "general" ? 1 : 0;
    return leftWorld - rightWorld
      || String(left.name || left.id).localeCompare(String(right.name || right.id))
      || left.id.localeCompare(right.id);
  });
}

function renderWorldObjectSourceMenu(menu, sources, selectedID, onSelect) {
  menu.replaceChildren();
  for (const source of sources) {
    const row = node("button", "menu-row");
    row.type = "button";
    markWebAction(row);
    row.setAttribute("role", "menuitemradio");
    row.dataset.sourceID = source.id;
    const copy = node("span", "row-copy");
    copy.append(node("strong", "row-title", source.name || source.id));
    row.append(domainIconMark(source.visual, "menu-icon"), copy);
    const origin = source.scope === "general" || inventorySourceGroupID(source) === "general"
      ? "General"
      : "World source";
    row.append(node("span", "menu-meta", origin));
    row.setAttribute("aria-checked", source.id === selectedID ? "true" : "false");
    row.classList.toggle("is-selected", source.id === selectedID);
    row.addEventListener("click", () => {
      onSelect(source);
      closeActiveSurface({ restoreFocus: false });
    });
    menu.append(row);
  }
}

function cancelWorldCellMutationToken(token) {
  if (typeof token !== "string" || !token) return;
  void requestWorldCellMutation("cancel", { token }).catch(() => {});
}

function cancelWorldCellMutationChallenge() {
  const token = state.worldCellMutationToken;
  state.worldCellMutationToken = null;
  window.clearInterval(state.worldCellMutationTimer);
  state.worldCellMutationTimer = null;
  cancelWorldCellMutationToken(token);
}

async function refreshAfterWorldCellMutation() {
  const route = currentRoute();
  await Promise.all([
    loadWorld({ route, mode: "preserve-camera", quiet: true, suppressUnavailable: true }),
    loadDomainSnapshot("inventory", { quiet: true }).catch(() => null),
  ]);
}

async function loadCellChoices(worldID, offset = 0) {
  const response = await requestWorldCellMutation("source_options", { worldID, offset });
  const sources = response?.sources;
  const seen = new Set();
  if (response?.state !== "source_options" || response.world_id !== worldID
    || !Array.isArray(sources) || !validChoicePage(response.page, sources.length, offset)) {
    throw responseInvalidError();
  }
  for (const source of sources) {
    if (!isExactID(source?.id) || seen.has(source.id) || typeof source.name !== "string"
      || (source.scope === "world" ? source.world_id !== worldID : source.scope !== "general" || source.world_id != null)) {
      throw responseInvalidError();
    }
    seen.add(source.id);
  }
  return response;
}

async function openWorldObjectAddDialog(coordinate, trigger) {
  if (!guardWebAction() || state.worldObjectMutationInFlight) return;
  const worldID = state.snapshot?.selectedWorldID;
  if (!isExactID(worldID)) return;
  cancelWorldCellMutationChallenge();
  const sequence = ++state.worldCellMutationSequence;
  if (!openManagementDialog({
    title: `Add object at (${coordinate.x},${coordinate.y})`,
    summary: "Choose an existing World source or a reusable General source.",
    trigger,
  })) return;
  resetDialogFrame(
    `Add object at (${coordinate.x},${coordinate.y})`,
    "Loading the authoritative object sources for this World…",
  );
  const loading = resetDialogStatus();
  loading.textContent = "Loading object sources…";
  elements.operationDetail.append(loading);
  state.worldObjectMutationInFlight = true;
  try {
    let catalog = await loadCellChoices(worldID);
    const current = () => sequence === state.worldCellMutationSequence && !elements.actionBackdrop.hidden;
    if (!current()) return;
    const sources = catalog.sources;
    if (!sources.length) {
      resetDialogFrame(
        `Add object at (${coordinate.x},${coordinate.y})`,
        "No Inventory sources are available for this World.",
      );
      elements.operationDetail.append(resetDialogCancel());
      return;
    }
    resetDialogFrame(
      `Add object at (${coordinate.x},${coordinate.y})`,
      "Choose an existing World source or a reusable General source.",
    );
    const form = node("form", "operation-form world-object-add-form");
    form.noValidate = true;
    const wrap = node("div", "generated-field");
    const header = node("span", "generated-field-header");
    header.append(node("span", "field-label", "Object source"), node("span", "field-cardinality", "Required"));
    const anchor = node("div", "menu-anchor form-menu-anchor");
    const choice = node("button", "text-field select-field");
    choice.type = "button";
    choice.setAttribute("aria-haspopup", "menu");
    choice.setAttribute("aria-expanded", "false");
    const value = node("span", "control-label");
    const menu = node("div", "floating-menu form-select-menu");
    menu.hidden = true;
    menu.setAttribute("role", "menu");
    menu.setAttribute("aria-label", "Object source");
    let selected = sources[0];
    const information = node("div", "native-notice");
    information.append(icon("info", "native-notice-icon"), node("p"));
    let paging = false;
    const browse = async (offset) => {
      if (paging || !current() || state.worldObjectMutationInFlight) return;
      paging = true;
      menu.setAttribute("aria-busy", "true");
      try {
        const page = await loadCellChoices(worldID, offset);
        if (!current() || menu.hidden || !menu.isConnected) return;
        catalog = page;
        renderChoices();
        focusChoicePage(menu);
      } catch {
        if (current()) showToast("The next page of object sources could not be loaded.");
      } finally {
        paging = false;
        menu.removeAttribute("aria-busy");
      }
    };
    const renderChoices = () => {
      renderWorldObjectSourceMenu(menu, catalog.sources, selected.id, update);
      appendMenuPager(menu, catalog.page, "Source choices", browse);
    };
    const update = (source) => {
      selected = source;
      value.textContent = source.name || source.id;
      choice.setAttribute("aria-label", `Object source: ${source.name || source.id}`);
      renderChoices();
      information.querySelector("p").textContent = source.scope === "general"
        ? "This General source will be added to this World when you continue."
        : "This source is already available in this World and will be reused.";
    };
    update(selected);
    choice.append(value, icon("caret-down", "control-icon"));
    choice.addEventListener("click", () => openSurface(choice, menu));
    menu.addEventListener("keydown", menuKeyboard);
    anchor.append(choice, menu);
    wrap.append(header, anchor, node("span", "field-hint", "General sources are installed or reused for this World automatically."));
    form.append(wrap, information);
    const location = node("dl", "native-detail-grid");
    location.append(valueLine("World", state.snapshot.worldName || worldID), valueLine("Cell", `(${coordinate.x}, ${coordinate.y})`, { mono: true }));
    form.append(contentSection("Placement", location));
    const status = resetDialogStatus();
    const actions = node("div", "operation-actions");
    const add = node("button", "action-button", "Continue");
    add.type = "submit";
    markWebAction(add);
    actions.append(add, resetDialogCancel());
    form.append(status, actions);
    form.addEventListener("submit", async (event) => {
      event.preventDefault();
      if (!selected || state.worldObjectMutationInFlight) return;
      state.worldObjectMutationInFlight = true;
      setWebActionBusy(add, true);
      status.classList.remove("is-error");
      status.textContent = "Adding object…";
      try {
        const result = await requestWorldCellMutation("add", {
          sourceID: selected.id,
          worldID,
          x: coordinate.x,
          y: coordinate.y,
          autoAdapt: false,
        });
        if (sequence !== state.worldCellMutationSequence) return;
        if (result?.state !== "added" || !isExactID(result?.object_id)) {
          throw responseInvalidError();
        }
        closeActionSheet({ restoreFocus: false });
        showToast(`${selected.name || "Object"} added.`);
        await refreshAfterWorldCellMutation();
      } catch (error) {
        if (sequence !== state.worldCellMutationSequence) return;
        status.textContent = error?.message || "The object could not be added.";
        status.classList.add("is-error");
        setWebActionBusy(add, false);
      } finally {
        state.worldObjectMutationInFlight = false;
      }
    });
    elements.operationDetail.append(form);
    choice.focus({ preventScroll: true });
  } catch (error) {
    if (sequence !== state.worldCellMutationSequence || elements.actionBackdrop.hidden) return;
    resetDialogFrame(
      `Add object at (${coordinate.x},${coordinate.y})`,
      "The object sources could not be loaded.",
    );
    const status = resetDialogStatus();
    status.classList.add("is-error");
    status.textContent = error?.message || "The object sources could not be loaded.";
    elements.operationDetail.append(status, resetDialogCancel());
  } finally {
    state.worldObjectMutationInFlight = false;
  }
}

function worldCellDeletionDetails(payload, object, coordinate) {
  const detail = node("dl", "native-detail-grid");
  detail.append(
    valueLine("Object", object?.name || "Object"),
    valueLine("Object ID", payload?.object_id || object?.id || "—", { mono: true }),
    valueLine("Cell", `(${coordinate.x}, ${coordinate.y})`, { mono: true }),
    valueLine("Objects affected", String(Math.max(0, Number(payload?.affected_object_count) || 0))),
  );
  const custody = Math.max(0, Number(payload?.custody_object_count) || 0);
  const agentBindings = Math.max(0, Number(payload?.agent_binding_count) || 0);
  if (custody) detail.append(valueLine("Custody objects", String(custody)));
  if (agentBindings) detail.append(valueLine("Agent bindings", String(agentBindings)));
  if (isExactID(payload?.inventory_source_id)) {
    detail.append(valueLine("Inventory source", payload.inventory_source_id, { mono: true }));
  }
  return contentSection("Exact impact", detail);
}

async function completeWorldCellDeletion(result, object, sequence) {
  if (sequence !== state.worldCellMutationSequence) return;
  if (result?.state !== "completed") throw responseInvalidError();
  state.worldCellMutationToken = null;
  window.clearInterval(state.worldCellMutationTimer);
  state.worldCellMutationTimer = null;
  closeActionSheet({ restoreFocus: false });
  closeInspector();
  showToast(`${object ? humanObjectName(object) : "Object"} deleted.`);
  await refreshAfterWorldCellMutation();
}

function renderWorldCellDeleteSecondConfirmation(challenge, object, coordinate, sequence) {
  if (sequence !== state.worldCellMutationSequence || elements.actionBackdrop.hidden) return;
  window.clearInterval(state.worldCellMutationTimer);
  state.worldCellMutationTimer = null;
  resetDialogFrame(
    `Delete ${humanObjectName(object)}`,
    "The first confirmation is recorded. The final button unlocks after the safety countdown.",
  );
  elements.operationDetail.append(worldCellDeletionDetails(challenge, object, coordinate));
  const form = node("form", "operation-form world-cell-delete-form");
  form.noValidate = true;
  const status = resetDialogStatus();
  const actions = node("div", "operation-actions");
  const confirm = node("button", "action-button", "Confirm and delete");
  confirm.type = "submit";
  markWebAction(confirm, { available: false });
  actions.append(confirm, resetDialogCancel());
  form.append(status, actions);
  elements.operationDetail.append(form);
  const initialRemaining = Math.max(0, Number(challenge?.seconds_until_unlock) || 0);
  const parsedUnlock = Date.parse(challenge?.unlocks_at || "");
  const unlockAt = Number.isFinite(parsedUnlock)
    ? parsedUnlock
    : Date.now() + initialRemaining * 1_000;
  const updateCountdown = () => {
    if (sequence !== state.worldCellMutationSequence) return;
    const remaining = Math.max(0, Math.ceil((unlockAt - Date.now()) / 1_000));
    if (remaining > 0) {
      status.textContent = `Final confirmation unlocks in ${remaining} second${remaining === 1 ? "" : "s"}.`;
      markWebAction(confirm, { available: false });
    } else {
      status.textContent = "The final confirmation is ready.";
      markWebAction(confirm, { available: true });
      window.clearInterval(state.worldCellMutationTimer);
      state.worldCellMutationTimer = null;
    }
  };
  updateCountdown();
  if (unlockAt > Date.now()) state.worldCellMutationTimer = window.setInterval(updateCountdown, 250);
  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (sequence !== state.worldCellMutationSequence || confirm.disabled || !state.worldCellMutationToken) return;
    state.worldObjectMutationInFlight = true;
    setWebActionBusy(confirm, true);
    status.classList.remove("is-error");
    status.textContent = "Deleting object…";
    try {
      const result = await requestWorldCellMutation("confirm_second", {
        token: state.worldCellMutationToken,
      });
      await completeWorldCellDeletion(result, object, sequence);
    } catch (error) {
      if (sequence !== state.worldCellMutationSequence) return;
      status.textContent = error?.message || "The object could not be deleted.";
      status.classList.add("is-error");
      setWebActionBusy(confirm, false);
    } finally {
      state.worldObjectMutationInFlight = false;
    }
  });
  confirm.focus({ preventScroll: true });
}

function renderWorldCellDeleteFirstConfirmation(challenge, object, coordinate, sequence) {
  if (sequence !== state.worldCellMutationSequence || elements.actionBackdrop.hidden) return;
  resetDialogFrame(
    `Delete ${humanObjectName(object)}`,
    "Confirm once to start the safety countdown.",
  );
  elements.operationDetail.append(worldCellDeletionDetails(challenge, object, coordinate));
  const warning = node("div", "native-notice native-notice-warning");
  warning.append(
    icon("warning-circle", "native-notice-icon"),
    node("p", "", "This object has a subtree, custody, or agent bindings. The host requires two confirmations."),
  );
  elements.operationDetail.append(warning);
  const form = node("form", "operation-form world-cell-delete-form");
  form.noValidate = true;
  const status = resetDialogStatus();
  status.textContent = "This is the first confirmation.";
  const actions = node("div", "operation-actions");
  const confirm = node("button", "action-button", "Confirm first");
  confirm.type = "submit";
  markWebAction(confirm);
  actions.append(confirm, resetDialogCancel());
  form.append(status, actions);
  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (sequence !== state.worldCellMutationSequence || !state.worldCellMutationToken) return;
    state.worldObjectMutationInFlight = true;
    setWebActionBusy(confirm, true);
    status.classList.remove("is-error");
    status.textContent = "Recording the first confirmation…";
    try {
      const waiting = await requestWorldCellMutation("confirm_first", {
        token: state.worldCellMutationToken,
      });
      if (sequence !== state.worldCellMutationSequence || elements.actionBackdrop.hidden) {
        cancelWorldCellMutationToken(waiting?.token || state.worldCellMutationToken);
        return;
      }
      if (waiting?.state !== "waiting_for_second_confirmation" || !waiting?.token) {
        throw responseInvalidError();
      }
      state.worldCellMutationToken = waiting.token;
      renderWorldCellDeleteSecondConfirmation(waiting, object, coordinate, sequence);
    } catch (error) {
      if (sequence !== state.worldCellMutationSequence) return;
      status.textContent = error?.message || "The first confirmation could not be recorded.";
      status.classList.add("is-error");
      setWebActionBusy(confirm, false);
    } finally {
      state.worldObjectMutationInFlight = false;
    }
  });
  elements.operationDetail.append(form);
  confirm.focus({ preventScroll: true });
}

async function openWorldObjectDeleteDialog(object, coordinate, trigger) {
  if (!guardWebAction() || !canDeleteWorldObject(object) || state.worldObjectMutationInFlight) return;
  const worldID = state.snapshot?.selectedWorldID;
  if (!isExactID(worldID) || !isExactID(object?.id)) return;
  cancelWorldCellMutationChallenge();
  const sequence = ++state.worldCellMutationSequence;
  if (!openManagementDialog({
    title: `Delete ${humanObjectName(object)}`,
    summary: "Reading the exact object impact from the authoritative World…",
    trigger,
  })) return;
  resetDialogFrame(
    `Delete ${humanObjectName(object)}`,
    "Reading the exact object impact from the authoritative World…",
  );
  const loading = resetDialogStatus();
  loading.textContent = "Loading deletion impact…";
  elements.operationDetail.append(loading);
  state.worldObjectMutationInFlight = true;
  try {
    const preview = await requestWorldCellMutation("delete_preview", {
      worldID,
      objectID: object.id,
    });
    if (sequence !== state.worldCellMutationSequence || elements.actionBackdrop.hidden) return;
    if (preview?.state !== "delete_preview" || preview?.object_id !== object.id) {
      throw responseInvalidError();
    }
    resetDialogFrame(
      `Delete ${humanObjectName(object)}`,
      preview.requires_two_confirmations
        ? "Review the exact impact before beginning the two-step confirmation."
        : "Review this exact leaf object before deleting it.",
    );
    elements.operationDetail.append(worldCellDeletionDetails(preview, object, coordinate));
    const form = node("form", "operation-form world-cell-delete-form");
    form.noValidate = true;
    const status = resetDialogStatus();
    const actions = node("div", "operation-actions");
    const remove = node(
      "button",
      "action-button",
      preview.requires_two_confirmations ? "Continue to first confirmation" : "Delete object",
    );
    remove.type = "submit";
    markWebAction(remove);
    actions.append(remove, resetDialogCancel());
    form.append(status, actions);
    form.addEventListener("submit", async (event) => {
      event.preventDefault();
      if (sequence !== state.worldCellMutationSequence || state.worldObjectMutationInFlight) return;
      state.worldObjectMutationInFlight = true;
      setWebActionBusy(remove, true);
      status.classList.remove("is-error");
      status.textContent = preview.requires_two_confirmations
        ? "Preparing the first confirmation…"
        : "Deleting object…";
      try {
        if (!preview.requires_two_confirmations) {
          const result = await requestWorldCellMutation("delete", { worldID, objectID: object.id });
          await completeWorldCellDeletion(result, object, sequence);
          return;
        }
        const challenge = await requestWorldCellMutation("begin", { worldID, objectID: object.id });
        if (sequence !== state.worldCellMutationSequence || elements.actionBackdrop.hidden) {
          cancelWorldCellMutationToken(challenge?.token);
          return;
        }
        if (challenge?.state !== "awaiting_first_confirmation" || !challenge?.token) {
          throw responseInvalidError();
        }
        state.worldCellMutationToken = challenge.token;
        renderWorldCellDeleteFirstConfirmation(challenge, object, coordinate, sequence);
      } catch (error) {
        if (sequence !== state.worldCellMutationSequence) return;
        status.textContent = error?.message || "The object could not be deleted.";
        status.classList.add("is-error");
        setWebActionBusy(remove, false);
      } finally {
        state.worldObjectMutationInFlight = false;
      }
    });
    elements.operationDetail.append(form);
    remove.focus({ preventScroll: true });
  } catch (error) {
    if (sequence !== state.worldCellMutationSequence || elements.actionBackdrop.hidden) return;
    resetDialogFrame(
      `Delete ${humanObjectName(object)}`,
      "This object cannot be deleted from the current World state.",
    );
    const status = resetDialogStatus();
    status.classList.add("is-error");
    status.textContent = error?.message || "The deletion impact could not be loaded.";
    elements.operationDetail.append(status, resetDialogCancel());
  } finally {
    state.worldObjectMutationInFlight = false;
  }
}

function cellMenuHeading(coordinate, title, visual = null) {
  const heading = node("div", "object-menu-heading");
  if (visual) {
    const symbol = node("span", "agent-symbol");
    applySymbol(symbol, visual);
    heading.append(symbol);
  } else {
    const marker = node("span", "row-icon empty-position-symbol");
    marker.append(node("span", "grid-dot"));
    heading.append(marker);
  }
  const copy = node("span", "row-copy");
  copy.append(node("strong", "row-title", title));
  copy.append(node("code", "row-subtitle", `(${coordinate.x},${coordinate.y})`));
  heading.append(copy);
  return heading;
}

function openCellQuickMenu(coordinate, occupants, trigger) {
  if (!guardWebAction({ notify: false })) return;
  elements.cellQuickMenu.replaceChildren();
  const worldID = state.snapshot?.selectedWorldID;
  const object = occupants.objects.length === 1 ? occupants.objects[0] : null;
  if (object) {
    elements.cellQuickMenu.append(cellMenuHeading(coordinate, humanObjectName(object), object.visual));
    elements.cellQuickMenu.append(
      quickMenuRow("arrow-square-out", "Open interface", () => {
        closeActiveSurface({ restoreFocus: false });
        openObject(object.id, trigger);
      }),
    );
    if (object.hasContainer) {
      elements.cellQuickMenu.append(
        quickMenuRow("globe", "Open container", () => {
          closeActiveSurface({ restoreFocus: false });
          openContainerObject(object);
        }),
      );
    }
    if (isObjectPinEligible(object)) {
      const isPinned = pinnedIDs(worldID).includes(object.id);
      elements.cellQuickMenu.append(
        quickMenuRow("push-pin", isPinned ? "Unpin object" : "Pin object", () => {
          setPinned(worldID, object.id, !isPinned);
          closeActiveSurface({ restoreFocus: false });
          renderPins();
          announce(`${humanObjectName(object)} ${isPinned ? "unpinned" : "pinned"}.`);
          trigger.focus({ preventScroll: true });
        }),
      );
    }
    if (canDeleteWorldObject(object)) {
      elements.cellQuickMenu.append(
        quickMenuRow("trash", "Delete object", () => {
          closeActiveSurface({ restoreFocus: false });
          openWorldObjectDeleteDialog(object, coordinate, trigger);
        }, "Exact object"),
      );
    }
  } else if (occupants.objects.length) {
    elements.cellQuickMenu.append(cellMenuHeading(coordinate, "Occupied position"));
    for (const placedObject of occupants.objects) {
      elements.cellQuickMenu.append(
        quickMenuRow("arrow-square-out", humanObjectName(placedObject), () => {
          closeActiveSurface({ restoreFocus: false });
          openObject(placedObject.id, trigger);
        }, "Object"),
      );
      if (canDeleteWorldObject(placedObject)) {
        elements.cellQuickMenu.append(
          quickMenuRow("trash", `Delete ${humanObjectName(placedObject)}`, () => {
            closeActiveSurface({ restoreFocus: false });
            openWorldObjectDeleteDialog(placedObject, coordinate, trigger);
          }, "Exact object"),
        );
      }
    }
  } else {
    const title = occupants.agents.length ? "Occupied position" : "Empty position";
    const visual = occupants.agents.length === 1 ? occupants.agents[0].visual : null;
    elements.cellQuickMenu.append(cellMenuHeading(coordinate, title, visual));
  }
  for (const agent of occupants.agents) {
    elements.cellQuickMenu.append(
      quickMenuRow("crosshair", `Follow ${agent.name}`, () => {
        closeActiveSurface({ restoreFocus: false });
        focusAgent(agent.id);
      }, agent.primaryHeldObject ? "Holding" : "Active"),
    );
  }
  if (!occupants.objects.length && !occupants.agents.length) {
    elements.cellQuickMenu.append(
      quickMenuRow("plus", "Add object…", () => {
        closeActiveSurface({ restoreFocus: false });
        openWorldObjectAddDialog(coordinate, trigger);
      }, "From Inventory"),
    );
    elements.cellQuickMenu.append(
      quickMenuRow("crosshair", "Center view here", () => {
        closeActiveSurface({ restoreFocus: false });
        leaveFollowForManualNavigation();
        state.cameraX = coordinate.x;
        state.cameraY = coordinate.y;
        state.keyboardCell = { ...coordinate };
        renderWorld();
        saveHumanView();
        elements.worldViewport.focus({ preventScroll: true });
      }),
    );
  }
  const viewport = elements.worldViewport.getBoundingClientRect();
  const position = screenPosition(coordinate);
  const availableBottom = viewport.height;
  elements.cellQuickMenu.style.left = `${Math.max(12, Math.min(viewport.width - 248, position.left + 18))}px`;
  elements.cellQuickMenu.style.top = `${Math.max(12, Math.min(availableBottom - 220, position.top - 12))}px`;
  trigger.setAttribute("aria-haspopup", "menu");
  trigger.setAttribute("aria-controls", "cellQuickMenu");
  openSurface(trigger, elements.cellQuickMenu);
}

function occupantsAt(coordinate) {
  const objects = (state.snapshot?.objects || []).filter((value) => {
    const item = getCoordinates(value);
    return item?.x === coordinate.x && item?.y === coordinate.y;
  });
  const agents = allVisibleAgents().filter((value) => {
    const item = getCoordinates(value);
    return item?.x === coordinate.x && item?.y === coordinate.y;
  });
  objects.sort((left, right) => (left.id < right.id ? -1 : left.id > right.id ? 1 : 0));
  agents.sort((left, right) => (left.id < right.id ? -1 : left.id > right.id ? 1 : 0));
  return { objects, agents };
}

function recenterOnFollow(announceChange = true) {
  const focused = [...(state.snapshot?.primaryAgents || []), ...(state.snapshot?.otherAgents || [])]
    .find((agent) => agent.id === state.followedAgentID);
  const coordinate = getCoordinates(focused) || { x: 0, y: 0 };
  state.cameraX = coordinate.x;
  state.cameraY = coordinate.y;
  state.keyboardCell = { ...coordinate };
  renderWorld();
  if (announceChange && focused) announce(`Recentered on ${focused.name}.`);
}

function setZoom(next, { manual = true } = {}) {
  if (!guardWebAction({ notify: false })) return;
  if (manual) leaveFollowForManualNavigation();
  state.zoom = Math.min(MAX_ZOOM, Math.max(MIN_ZOOM, next));
  elements.zoomIndicator.textContent = `${Math.round(state.zoom * 100)}%`;
  renderWorld();
  if (manual) saveHumanView();
}

function applyViewAction(action) {
  if (!guardWebAction({ notify: false })) return;
  if (action === "live") {
    const world = state.snapshot?.selectedWorldID;
    if (!isExactID(world) || state.snapshot?.state !== "available") {
      showToast("Open a world to use the live map.");
      return;
    }
    setLiveMap(liveMap.world ? null : world);
    const message = liveMap.world ? "Live map on. My view updates as agents move." : "Live map off.";
    announce(message);
    showToast(message);
    if (liveMap.world && state.following) void restoreHumanViewForWorld(world);
    return;
  }
  if (action === "world-actions") {
    openWorldActions();
    return;
  }
  if (action === "zoom-in") setZoom(state.zoom + 0.15);
  if (action === "zoom-out") setZoom(state.zoom - 0.15);
  if (action === "recenter") {
    leaveFollowForManualNavigation();
    state.cameraX = 0;
    state.cameraY = 0;
    state.keyboardCell = { x: 0, y: 0 };
    setZoom(1, { manual: false });
    saveHumanView();
    announce("Centered at 0, 0. Zoom 100%.");
  }
  if (action === "labels") {
    leaveFollowForManualNavigation();
    state.labels = !state.labels;
    const row = elements.viewMenu.querySelector("[data-view-action='labels']");
    row.setAttribute("aria-checked", state.labels ? "true" : "false");
    const marker = row.querySelector(".menu-check");
    marker.hidden = !state.labels;
    renderWorld();
    announce(`Map labels ${state.labels ? "shown" : "hidden"}.`);
  }
}

async function openObject(objectID, returnFocus) {
  if (!guardWebAction({ notify: false })) return;
  const generation = state.webLifecycleGeneration;
  const worldID = state.snapshot?.selectedWorldID;
  if (!isExactID(worldID) || !isExactID(objectID)) return;
  closeActiveSurface({ restoreFocus: false });
  state.inspectorReturnFocus = returnFocus || document.activeElement;
  try {
    const payload = await requestJSON(
      `/api/v1/object?world=${encodeURIComponent(worldID)}&object=${encodeURIComponent(objectID)}`,
      { generation },
    );
    requireWebGeneration(generation);
    const response = normalizedObjectSnapshot(payload);
    if (response.worldID !== worldID || (response.state === "available" && response.object?.id !== objectID)) throw responseInvalidError();
    if (response?.state !== "available" || !response.object) {
      showToast("That exact object is no longer available.");
      return;
    }
    state.objectPresentationGeneration += 1;
    state.objectPresentationValues = {};
    state.objectPresentationSelections.clear();
    state.selectedObject = response;
    renderInspector(response);
    elements.inspectorBackdrop.hidden = false;
    elements.objectInspector.focus();
  } catch (error) {
    if (error?.code === "stale" || error?.name === "AbortError") return;
    if (error?.code === "hostOffline") return;
    showToast(error?.code === RESPONSE_INVALID_ERROR_CODE
      ? RESPONSE_INVALID_MESSAGE
      : "The object interface could not be read.");
  }
}

function renderInspector(response) {
  const object = response.object;
  elements.inspectorTitle.textContent = humanObjectName(object);
  elements.inspectorType.textContent = objectSubtitle(object);
  applySymbol(elements.inspectorSymbol, object.visual);
  elements.inspectorIdentity.replaceChildren();
  elements.inspectorIdentity.append(node("p", "identity-summary", object.summary || "No object summary."));
  elements.inspectorIdentity.append(node("code", "identity-code", object.id));
  if (object.path) elements.inspectorIdentity.append(node("code", "identity-code", object.path));

  const worldID = response.worldID || state.snapshot?.selectedWorldID;
  const pinEligible = isObjectPinEligible(object, state.snapshot);
  const isPinned = pinEligible && pinnedIDs(worldID).includes(object.id);
  const pinLabel = isPinned ? "Unpin object" : "Pin object";
  elements.pinObjectLabel.textContent = pinLabel;
  elements.pinObjectButton.setAttribute("aria-label", pinLabel);
  elements.pinObjectButton.dataset.pinned = isPinned ? "true" : "false";
  elements.pinObjectButton.hidden = !pinEligible;
  elements.openContainerButton.hidden = !object.hasContainer;
  markWebAction(elements.pinObjectButton, { available: pinEligible });
  markWebAction(elements.openContainerButton, { available: object.hasContainer });

  const interfaceValue = response.interface && typeof response.interface === "object"
    ? response.interface
    : {};
  const workspace = interfaceValue.workspace || interfaceValue.base?.workspace || object.workspace;
  const declared = interfaceValue.object && typeof interfaceValue.object === "object"
    ? { ...interfaceValue.object }
    : {};
  // Accept the pre-notification spelling at the compatibility boundary, then
  // keep the in-memory interface canonical so user-facing tabs never expose
  // two names for the same human stream.
  if (declared.notifications === undefined && declared.reports !== undefined) {
    declared.notifications = declared.reports;
    delete declared.reports;
  }
  // Config belongs to an Inventory source.  An exact World object therefore
  // has only two human pages: its runtime Overview and its World-local Using
  // surface. Actions, views, notifications, and an optional rich
  // presentation are all rendered inside Using; they are not separate tabs.
  const sections = [
    { id: "overview", label: "Overview", value: interfaceValue.base || object },
    {
      id: "using",
      label: "Using",
      value: {
        management: declared,
        workspace: workspace && validObjectWorkspace(workspace) ? workspace : null,
      },
    },
  ];

  const remembered = rememberedInspectorPage(worldID, object.id);
  const selectedSection = sections.find((section) => section.id === remembered) || sections[0];
  elements.inspectorNav.replaceChildren();
  for (const [index, section] of sections.entries()) {
    const button = node("button", "inspector-nav-button");
    button.type = "button";
    markWebAction(button);
    button.id = `inspectorTab${index}`;
    button.dataset.sectionId = section.id;
    button.setAttribute("role", "tab");
    button.setAttribute("aria-controls", "inspectorContent");
    const selected = section === selectedSection;
    button.setAttribute("aria-selected", selected ? "true" : "false");
    button.tabIndex = selected ? 0 : -1;
    if (selected) button.classList.add("is-selected");
    button.append(icon(index === 0 ? "info" : "cube"));
    button.append(node("span", "", section.label));
    button.addEventListener("click", () => {
      selectInspectorSection(section, button, worldID, object.id);
    });
    button.addEventListener("keydown", (event) => {
      const tabs = Array.from(elements.inspectorNav.querySelectorAll("[role='tab']"));
      const current = tabs.indexOf(button);
      let next = null;
      if (event.key === "ArrowRight") next = tabs[(current + 1) % tabs.length];
      if (event.key === "ArrowLeft") next = tabs[(current - 1 + tabs.length) % tabs.length];
      if (event.key === "Home") next = tabs[0];
      if (event.key === "End") next = tabs[tabs.length - 1];
      if (next) {
        event.preventDefault();
        next.focus();
        next.click();
      }
    });
    elements.inspectorNav.append(button);
  }
  const selectedButton = elements.inspectorNav.querySelector("[aria-selected='true']");
  renderInterfaceSection(selectedSection, selectedButton);
}

function selectInspectorSection(section, button, worldID, objectID) {
  for (const sibling of elements.inspectorNav.children) {
    const selected = sibling === button;
    sibling.classList.toggle("is-selected", selected);
    sibling.setAttribute("aria-selected", selected ? "true" : "false");
    sibling.tabIndex = selected ? 0 : -1;
  }
  rememberInspectorPage(worldID, objectID, section.id);
  renderInterfaceSection(section, button);
}

function workspaceItemLabel(item, fallback = "Item") {
  if (item === null || item === undefined) return fallback;
  if (typeof item !== "object") return String(item);
  return item.label || item.name || item.title || item.subject || item.text || item.body || item.id || fallback;
}

function workspaceItemDetail(item) {
  if (item === null || item === undefined || typeof item !== "object") return "";
  return item.summary || item.preview || item.description || item.sender || item.authorName || item.author || item.role || "";
}

function renderObjectWorkspace(workspace, { source = null, worldID = null, management = null } = {}) {
  const root = node("section", "object-workspace-grid");
  root.setAttribute("aria-label", workspace.title || "Object workspace");
  const regions = Array.isArray(workspace?.regions) ? workspace.regions : [];
  const declaredActions = new Map(
    (Array.isArray(management?.actions) ? management.actions : [])
      .filter((action) => action && typeof action.id === "string")
      .map((action) => [action.id, action]),
  );
  const regionEntries = regions.slice(0, 8);
  for (const region of regionEntries) {
    const kind = String(region.kind || region.id || "context").toLocaleLowerCase();
    const card = node("article", `object-workspace-region workspace-region-${kind.replace(/[^a-z0-9_-]/g, "-")}`);
    card.dataset.regionID = region.id;
    const heading = node("header", "object-workspace-region-header");
    heading.append(node("h3", "", region.label));
    if (region.summary) heading.append(node("p", "", region.summary));
    card.append(heading);
    const list = node("div", "object-workspace-items");
    const items = Array.isArray(region.items) ? region.items : [];
    const selectedItemID = region.selectedItemID || null;
    for (const item of items.slice(0, 256)) {
      const itemID = item && typeof item === "object" && typeof item.id === "string" ? item.id : null;
      const isMessage = /message|chat|inbox|body/.test(kind);
      const itemNode = itemID && !isMessage ? node("button", "object-workspace-item") : node("article", `object-workspace-item${isMessage ? " workspace-message" : ""}`);
      if (itemNode instanceof HTMLButtonElement) {
        itemNode.type = "button";
        itemNode.setAttribute("aria-pressed", itemID === selectedItemID ? "true" : "false");
        itemNode.classList.toggle("is-selected", itemID === selectedItemID);
        itemNode.addEventListener("click", () => {
          for (const sibling of list.querySelectorAll("button.object-workspace-item")) {
            sibling.classList.toggle("is-selected", sibling === itemNode);
            sibling.setAttribute("aria-pressed", sibling === itemNode ? "true" : "false");
          }
          announce(`${workspaceItemLabel(item)} selected.`);
        });
      }
      const title = node("strong", "object-workspace-item-title", workspaceItemLabel(item));
      itemNode.append(title);
      const detail = workspaceItemDetail(item);
      if (detail && detail !== workspaceItemLabel(item)) itemNode.append(node("span", "object-workspace-item-detail", detail));
      if (item?.timestamp) itemNode.append(node("time", "object-workspace-item-time", relativeTime(item.timestamp)));
      list.append(itemNode);
    }
    if (!items.length) list.append(node("p", "object-workspace-empty", "Nothing here yet."));
    card.append(list);
    if (Array.isArray(region.actions) && region.actions.length) {
      const actions = node("div", "object-workspace-region-actions");
      for (const action of region.actions.slice(0, 8)) {
        const label = workspaceItemLabel(action, "Action");
        const button = node("button", "secondary-button", label);
        button.type = "button";
        // A workspace can expose generic action metadata. When the action is
        // declared by the exact ObjectSDK interface, open the same typed form
        // used by the Actions tab; otherwise keep an honest inert affordance
        // instead of inventing an object-name-specific endpoint.
        const actionID = typeof action === "string"
          ? action
          : action?.actionID || action?.actionId || action?.id || action?.operationID || null;
        const declaredAction = declaredActions.get(actionID);
        if (declaredAction && source && isExactID(source.id)) {
          markWebAction(button);
          button.addEventListener("click", () => openManagementActionForm({
            scope: "world",
            source,
            worldID,
            action: declaredAction,
            trigger: button,
          }));
        } else {
          button.disabled = true;
          button.title = "This workspace action is not declared by the exact object interface.";
        }
        actions.append(button);
      }
      card.append(actions);
    }
    root.append(card);
  }
  return root;
}

function presentationResolvedValues(item) {
  const values = item && typeof item === "object" && !Array.isArray(item)
    ? item.resolved_values
    : null;
  if (!strictWebObject(values) || !strictWebJSON(values)) return {};
  return { ...values };
}

function presentationSchemaPayload(payload, region, declaredView) {
  const schema = declaredView?.resultSchema;
  if (!schema) return null;
  if (Array.isArray(payload)) return payload;
  if (schema.type === "scalar"
    && (payload === null || ["string", "number", "boolean"].includes(typeof payload))) return payload;
  if (!strictWebObject(payload)) return null;
  const result = strictWebObject(declaredView.result) ? declaredView.result : {};
  const resultKeys = Object.keys(result);
  const declaredValues = resultKeys.filter((key) => (
    Object.prototype.hasOwnProperty.call(payload, key)
  ));
  if (declaredValues.length === 1) return payload[declaredValues[0]];
  if (Object.prototype.hasOwnProperty.call(payload, region.id)) return payload[region.id];
  // A structured object result can be returned directly when its legacy
  // result map is empty. Every other object shape must name exactly one
  // declared result key; this avoids choosing an arbitrary payload field.
  if (schema.type === "object" && resultKeys.length === 0) return payload;
  return null;
}

function presentationItems(payload, region, declaredView = null) {
  if (Array.isArray(payload)) return payload.slice(0, 256);
  if (declaredView?.resultSchema) {
    const value = presentationSchemaPayload(payload, region, declaredView);
    const schema = declaredView.resultSchema;
    if (schema.type === "array") return Array.isArray(value) ? value.slice(0, 256) : [];
    if (schema.type === "object") return strictWebObject(value) ? [value] : [];
    if (schema.type === "scalar") {
      return value === null || ["string", "number", "boolean"].includes(typeof value)
        ? [value]
        : [];
    }
    return [];
  }
  if (!payload || typeof payload !== "object") return [];
  if (Array.isArray(payload[region.id])) return payload[region.id].slice(0, 256);
  // A view's result declaration is the generic contract for the shape of an
  // object payload.  Some legacy/native views use a result key that is not
  // the presentation region id (for example, a conversation view returning
  // `messages`).  Resolve that key only when the bounded declaration has one
  // and only one array-valued match; never guess by taking an arbitrary array
  // from an unrelated payload field.
  const result = declaredView?.result;
  if (!result || typeof result !== "object" || Array.isArray(result)) return [];
  const resultKeys = Object.keys(result);
  if (resultKeys.length > 64) return [];
  const matchingKeys = resultKeys.filter((key) => Array.isArray(payload[key]));
  if (matchingKeys.length !== 1) return [];
  return payload[matchingKeys[0]].slice(0, 256);
}

function renderManagementSchemaValue(value, schema, depth = 0) {
  if (!schema || !strictWebManagementResultSchema(schema) || depth > 8) {
    return node("span", "object-schema-unavailable", "Unavailable");
  }
  if (schema.type === "scalar") {
    const scalar = node("span", `object-schema-scalar schema-kind-${schema.kind}`);
    scalar.textContent = value === null || value === undefined
      ? "Unavailable"
      : schema.kind === "boolean"
        ? (value === true || value === "true" ? "Yes" : "No")
        : managementValueText(value);
    return scalar;
  }
  if (schema.type === "array") {
    const list = node("div", "object-schema-array");
    if (!Array.isArray(value) || value.length === 0) {
      list.append(node("span", "object-schema-empty", "No values"));
      return list;
    }
    for (const item of value.slice(0, 256)) {
      const entry = node("div", "object-schema-array-item");
      entry.append(renderManagementSchemaValue(item, schema.element, depth + 1));
      list.append(entry);
    }
    return list;
  }
  const fields = node("dl", "object-schema-fields");
  let rendered = 0;
  if (strictWebObject(value)) {
    for (const [key, childSchema] of Object.entries(schema.fields || {})) {
      if (!Object.prototype.hasOwnProperty.call(value, key)) continue;
      const row = node("div", "object-schema-field");
      row.append(node("dt", "object-schema-field-label", formatKey(key)));
      const detail = node("dd", "object-schema-field-value");
      detail.append(renderManagementSchemaValue(value[key], childSchema, depth + 1));
      row.append(detail);
      fields.append(row);
      rendered += 1;
    }
  }
  if (!rendered) fields.append(node("div", "object-schema-empty", "No declared values"));
  return fields;
}

function parseManagementViewOutput(result) {
  if (result?.accepted === false) throw new Error("The declared object view was not available.");
  const source = String(result?.standardOutput || "").trim();
  if (!source) return {};
  let value;
  try {
    value = JSON.parse(source);
  } catch {
    throw new Error("The declared object view returned an invalid structured result.");
  }
  if (!strictWebJSON(value)) throw new Error("The declared object view returned an invalid structured result.");
  return value;
}

function presentationInputAssignments(values) {
  return Object.entries(values || {}).map(([key, value]) => (
    `${key}=${typeof value === "string" ? value : JSON.stringify(value)}`
  ));
}

function rebuildPresentationValues(regions, throughIndex = regions.length - 1) {
  const values = {};
  for (const region of regions.slice(0, throughIndex + 1)) {
    Object.assign(values, state.objectPresentationSelections.get(region.id) || {});
  }
  state.objectPresentationValues = values;
}

function presentationRegionLabel(region) {
  return formatKey(region?.id || "region");
}

function presentationRegionHasSelection(region) {
  const values = state.objectPresentationSelections.get(region?.id);
  return values && typeof values === "object" && Object.keys(values).length > 0;
}

function presentationActionIsReady(regions, index) {
  // Presentation regions form a generic master-detail chain. A control bound
  // to a downstream region is visible only after every upstream selector has
  // resolved an exact value; this keeps actions from submitting an ambiguous
  // contact/thread without teaching the client Messenger semantics.
  return regions.slice(0, index).every((region) => presentationRegionHasSelection(region));
}

function presentationRegionUsesSelector(region) {
  return ["context", "navigation", "collection"].includes(
    String(region?.role || "").toLocaleLowerCase(),
  );
}

function presentationActionLabel(action) {
  const declaredLabel = typeof action?.label === "string" && action.label.trim()
    ? action.label.trim()
    : null;
  if (declaredLabel) return declaredLabel;
  const actionID = String(action?.id || "action").trim();
  const readableID = actionID.replace(/[_-]+/g, " ").trim();
  if (/\screate$/i.test(readableID)) {
    const subject = readableID.replace(/\screate$/i, "").trim();
    if (subject) return `New ${formatKey(subject)}`;
  }
  return formatKey(actionID || "action");
}

function presentationItemNode(item, {
  region,
  regions,
  index,
  list,
  rerender,
  resultSchema = null,
}) {
  const resolved = presentationResolvedValues(item);
  const selectable = Object.keys(resolved).length > 0;
  const itemID = item && typeof item === "object" && typeof item.id === "string"
    ? item.id
    : null;
  const itemNode = selectable
    ? node("button", "object-workspace-item")
    : node("article", `object-workspace-item${region.role === "detail" ? " workspace-message" : ""}`);
  if (selectable) {
    itemNode.type = "button";
    // A region becomes visible as soon as its own view resolves, while the
    // remaining declared views are still loading through the single bounded
    // Web command channel. Keep selection disabled until the complete
    // presentation is ready so a fast click cannot race the next view and
    // replace valid content with a transient `busy` result.
    itemNode.disabled = true;
    const selectedValues = state.objectPresentationSelections.get(region.id) || {};
    const selected = JSON.stringify(selectedValues) === JSON.stringify(resolved);
    itemNode.setAttribute("aria-pressed", selected ? "true" : "false");
    itemNode.classList.toggle("is-selected", selected);
    itemNode.addEventListener("click", () => {
      for (const downstream of regions.slice(index + 1)) {
        state.objectPresentationSelections.delete(downstream.id);
      }
      state.objectPresentationSelections.set(region.id, resolved);
      rebuildPresentationValues(regions, index);
      for (const sibling of list.querySelectorAll("button.object-workspace-item")) {
        sibling.classList.toggle("is-selected", sibling === itemNode);
        sibling.setAttribute("aria-pressed", sibling === itemNode ? "true" : "false");
      }
      announce(`${workspaceItemLabel(item)} selected.`);
      rerender();
    });
  }
  itemNode.append(node("strong", "object-workspace-item-title", workspaceItemLabel(item)));
  const detail = workspaceItemDetail(item);
  if (detail && detail !== workspaceItemLabel(item)) {
    itemNode.append(node("span", "object-workspace-item-detail", detail));
  }
  if (item?.timestamp) itemNode.append(node("time", "object-workspace-item-time", relativeTime(item.timestamp)));
  if (region.role === "detail" && typeof item?.read === "boolean") {
    itemNode.append(node("span", "object-workspace-item-status", item.read ? "Read" : "Delivered"));
  }
  if (resultSchema) {
    const schemaSurface = node("div", "object-workspace-schema-value");
    schemaSurface.append(renderManagementSchemaValue(item, resultSchema));
    itemNode.append(schemaSurface);
  }
  if (itemID) itemNode.dataset.itemID = itemID;
  return itemNode;
}

function appendPresentationSelector(card, {
  items,
  region,
  regions,
  index,
  rerender,
}) {
  const choices = [];
  const byValue = new Map();
  for (const [itemIndex, item] of items.entries()) {
    const resolved = presentationResolvedValues(item);
    if (!Object.keys(resolved).length) continue;
    const baseValue = typeof item?.id === "string" && item.id
      ? item.id
      : `presentation-item-${itemIndex}`;
    let value = baseValue;
    let suffix = 2;
    while (byValue.has(value)) value = `${baseValue}-${suffix++}`;
    const choice = {
      value,
      label: workspaceItemLabel(item),
      title: workspaceItemDetail(item) || workspaceItemLabel(item),
      item,
      resolved,
    };
    choices.push(choice);
    byValue.set(value, choice);
  }
  if (!choices.length) {
    card.append(node("p", "object-workspace-empty", "Nothing here yet."));
    return;
  }

  const selectedValues = state.objectPresentationSelections.get(region.id) || {};
  const selected = choices.find((choice) => (
    JSON.stringify(choice.resolved) === JSON.stringify(selectedValues)
  ));
  const selector = webChoiceControl({
    name: `presentation-${region.id}`,
    choices: choices.map(({ value, label, title }) => ({ value, label, title })),
    value: selected?.value || "",
    placeholder: `Choose ${presentationRegionLabel(region)}`,
    label: `Choose ${presentationRegionLabel(region)}`,
    preserveCurrentLabel: false,
  });
  selector.input.dataset.presentationSelector = region.id;
  selector.trigger.dataset.presentationSelectorTrigger = region.id;
  selector.trigger.disabled = true;
  selector.input.addEventListener("change", () => {
    const next = byValue.get(selector.input.value);
    for (const downstream of regions.slice(index + 1)) {
      state.objectPresentationSelections.delete(downstream.id);
    }
    if (next) state.objectPresentationSelections.set(region.id, next.resolved);
    else state.objectPresentationSelections.delete(region.id);
    rebuildPresentationValues(regions, next ? index : index - 1);
    rerender();
  });
  card.append(selector.root);

  const selectedDetail = node("p", "object-workspace-selector-detail");
  if (selected) selectedDetail.textContent = workspaceItemDetail(selected.item);
  card.append(selectedDetail);
}

function appendPresentationComposer(card, {
  action,
  source,
  worldID,
  descriptor,
  rerender,
  region,
  regions,
  index,
  selectorHost = null,
}) {
  if (
    !action
    || !descriptor
    || !isExactID(source?.id)
    || !presentationActionIsReady(regions, index)
  ) return;
  const form = node("form", "object-workspace-composer management-operation-form");
  form.noValidate = true;
  form.dataset.managementObjectID = source.id;
  form.dataset.managementActionID = action.id;
  const actionLabel = presentationActionLabel(action);
  const formID = `presentation-action-${region?.id || index}-${index}-${action.id}-${source.id}`
    .replace(/[^a-zA-Z0-9_-]/g, "-");
  form.id = formID;
  if (isExactID(worldID)) form.dataset.managementWorldID = worldID;
  const controls = new Map();
  for (const field of managementActionFields(action)) {
    if (Object.prototype.hasOwnProperty.call(state.objectPresentationValues, field.id)) {
      const input = node("input");
      input.type = "hidden";
      input.name = field.id;
      input.value = managementValueText(state.objectPresentationValues[field.id]);
      form.append(input);
      controls.set(field.id, input);
      continue;
    }
    controls.set(field.id, appendManagementFieldControl(form, field, {
      required: field.required === true,
      descriptor,
    }));
  }
  const status = node("p", "inline-status");
  status.setAttribute("role", "status");
  status.setAttribute("aria-live", "polite");
  const actions = node("div", "object-workspace-region-actions");
  const run = node("button", "action-button", actionLabel);
  run.type = "submit";
  markWebAction(run);
  actions.append(run);
  form.append(status, actions);
  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (!reportWebFormValidity(form)) return;
    setWebActionBusy(run, true);
    status.classList.remove("is-error");
    status.textContent = action.mutating ? "Sending…" : "Running…";
    const inputs = [];
    for (const parameter of Array.isArray(action.parameters) ? action.parameters : []) {
      const control = controls.get(parameter);
      if (!control) continue;
      const value = control.type === "checkbox" ? String(control.checked) : String(control.value);
      inputs.push(`${parameter}=${value}`);
    }
    try {
      const fields = managedCapabilityFields(descriptor, {
        scope: "world",
        sourceID: source.id,
        operationID: action.id,
        inputs,
      });
      const result = await runManagedCapability(descriptor, { fields, worldID });
      if (result.accepted === false) throw new Error("The declared object action was not accepted.");
      status.textContent = "Sent.";
      const longText = form.querySelector("textarea");
      if (longText) longText.value = "";
      rerender();
    } catch (error) {
      status.textContent = error?.message || webErrorMessage(0);
      status.classList.add("is-error");
    } finally {
      setWebActionBusy(run, false);
    }
  });

  if (["navigation", "collection"].includes(region?.role)) {
    const actionSurface = node(
      "div",
      `object-workspace-action${selectorHost ? " object-workspace-selector-action" : ""}`,
    );
    actionSurface.setAttribute("role", "group");
    actionSurface.setAttribute("aria-label", actionLabel);
    const reveal = node("button", "secondary-button object-workspace-action-trigger", actionLabel);
    reveal.type = "button";
    reveal.setAttribute("aria-expanded", "false");
    reveal.setAttribute("aria-controls", formID);
    reveal.addEventListener("click", () => {
      const isHidden = form.hidden;
      form.hidden = !isHidden;
      actionSurface.classList.toggle("is-expanded", isHidden);
      reveal.setAttribute("aria-expanded", isHidden ? "true" : "false");
      if (isHidden) {
        const firstInput = form.querySelector("input:not([type='hidden']), textarea, select, button[type='submit']");
        firstInput?.focus({ preventScroll: true });
      }
    });
    form.hidden = true;
    actionSurface.append(reveal, form);
    (selectorHost || card).append(actionSurface);
  } else {
    card.append(form);
  }
}

async function populateManagementPresentation(root, {
  management,
  presentation,
  source,
  worldID,
}) {
  // A presentation refresh replaces the controls that own any open choice or
  // autocomplete surface. Close those portals first so no floating menu can
  // outlive its trigger or retain stale event handlers.
  closeWebCombobox();
  closeWebAutocomplete();
  const generation = ++state.objectPresentationGeneration;
  root.replaceChildren();
  root.setAttribute("aria-busy", "true");
  const regions = Array.isArray(presentation?.regions) ? presentation.regions : [];
  const selectorStack = node("div", "object-workspace-selector-stack");
  const mainSurface = node("div", "object-workspace-main");
  root.append(selectorStack, mainSurface);
  const views = new Map((management.views || []).map((view) => [view.id, view]));
  const actions = new Map((management.actions || []).map((action) => [action.id, action]));
  const viewDescriptor = capabilityFor(NATIVE_ACTION_CANDIDATES.worldObjectView);
  const actionDescriptor = capabilityFor(NATIVE_ACTION_CANDIDATES.worldObjectAction);
  const rerender = () => populateManagementPresentation(root, {
    management, presentation, source, worldID,
  });
  for (const [index, region] of regions.entries()) {
    if (generation !== state.objectPresentationGeneration) return;
    const selectorRegion = presentationRegionUsesSelector(region);
    const card = node("article", `object-workspace-region workspace-region-${region.role}`);
    card.dataset.regionID = region.id;
    card.dataset.regionRole = region.role;
    const headingID = `presentation-region-${generation}-${index}`;
    card.setAttribute("aria-labelledby", headingID);
    const heading = node("header", "object-workspace-region-header");
    heading.id = headingID;
    const declaredView = region.view_id ? views.get(region.view_id) : null;
    const declaredAction = region.action_id ? actions.get(region.action_id) : null;
    heading.append(node("h3", "", presentationRegionLabel(region)));
    const summary = declaredView?.summary || declaredAction?.summary;
    if (summary) heading.append(node("p", "", summary));
    card.append(heading);
    (selectorRegion ? selectorStack : mainSurface).append(card);
    if (declaredView) {
      const list = selectorRegion ? null : node("div", "object-workspace-items");
      const loading = node("p", "object-workspace-empty", "Loading…");
      if (list) {
        list.append(loading);
        card.append(list);
      } else {
        card.append(loading);
      }
      if (!viewDescriptor) {
        const unavailable = node("p", "object-workspace-empty", "This declared view is unavailable in this host.");
        if (list) list.replaceChildren(unavailable);
        else loading.replaceWith(unavailable);
      } else {
        try {
          const fields = managedCapabilityFields(viewDescriptor, {
            scope: "world",
            sourceID: source.id,
            operationID: declaredView.id,
            inputs: presentationInputAssignments(state.objectPresentationValues),
          });
          const result = await runManagedCapability(viewDescriptor, { fields, worldID });
          if (generation !== state.objectPresentationGeneration) return;
          const payload = parseManagementViewOutput(result);
          const items = presentationItems(payload, region, declaredView);
          if (selectorRegion) {
            loading.remove();
            appendPresentationSelector(card, {
              items,
              region,
              regions,
              index,
              rerender,
            });
          } else {
            list.replaceChildren();
            const itemSchema = declaredView.resultSchema?.type === "array"
              ? declaredView.resultSchema.element
              : declaredView.resultSchema || null;
            for (const item of items) {
              list.append(presentationItemNode(item, {
                region, regions, index, list, rerender, resultSchema: itemSchema,
              }));
            }
            if (!items.length) list.append(node("p", "object-workspace-empty", "Nothing here yet."));
          }
        } catch (error) {
          if (generation !== state.objectPresentationGeneration) return;
          const failure = node("p", "object-workspace-empty", error?.message || "This view could not be opened.");
          if (list) list.replaceChildren(failure);
          else loading.replaceWith(failure);
        }
      }
    }
    if (declaredAction) {
      appendPresentationComposer(card, {
        action: declaredAction,
        source,
        worldID,
        descriptor: actionDescriptor,
        rerender,
        region,
        regions,
        index,
        selectorHost: selectorRegion ? selectorStack : null,
      });
    }
  }
  if (generation === state.objectPresentationGeneration) {
    root.setAttribute("aria-busy", "false");
    for (const item of root.querySelectorAll("button.object-workspace-item")) {
      item.disabled = false;
    }
    for (const trigger of root.querySelectorAll("[data-presentation-selector-trigger]")) {
      trigger.disabled = false;
    }
  }
}

function renderUsingSurface({ management, workspace }, { source, worldID }) {
  const root = node("section", "object-using-surface");
  const hostPathRestricted = managementContractUsesHostPaths(management);
  const presentation = management?.presentation;
  if (!hostPathRestricted && presentation && Array.isArray(presentation.regions) && presentation.regions.length) {
    const workspace = node("div", "object-workspace-grid object-workspace-shell object-workspace-vertical");
    root.append(workspace);
    void populateManagementPresentation(workspace, {
      management,
      presentation,
      source,
      worldID,
    });
    return root;
  }
  if (!hostPathRestricted && workspace && validObjectWorkspace(workspace)) {
    root.append(renderObjectWorkspace(workspace, { source, worldID, management }));
    return root;
  }
  const appendSection = (label, value) => {
    const section = node("section", "object-interface-inline");
    section.append(node("h3", "", label), value);
    root.append(section);
  };
  if (Array.isArray(management?.actions) && management.actions.length) {
    appendSection("Actions", renderManagementActions({
      scope: "world", source, worldID, entries: management.actions,
      hostPathRestricted,
    }));
  }
  if (Array.isArray(management?.views) && management.views.length) {
    appendSection("Views", renderManagementViews({
      scope: "world", source, worldID, entries: management.views,
      hostPathRestricted,
    }));
  }
  if (Array.isArray(management?.notifications) && management.notifications.length) {
    appendSection("Notifications", renderManagementReports(management.notifications));
  }
  if (!root.childElementCount) {
    root.append(node("div", "empty-interface", "This object declares no World-local Using interface."));
  }
  return root;
}

function renderInterfaceSection(section, tab = null) {
  elements.inspectorContent.replaceChildren();
  elements.inspectorContent.setAttribute("role", "tabpanel");
  elements.inspectorContent.tabIndex = 0;
  if (tab?.id) elements.inspectorContent.setAttribute("aria-labelledby", tab.id);
  // Exact identity belongs to Overview. Keeping it out of Using removes the
  // repeated description/ID/path strip from the task-focused object surface.
  elements.inspectorIdentity.hidden = section.id !== "overview";
  const exactObject = state.selectedObject?.object;
  const exactWorldID = state.selectedObject?.worldID || state.snapshot?.selectedWorldID;
  if (section.id === "using") {
    // The tab already names this surface. Keep the SDK-declared regions at
    // the top of the content so the first interaction is the contact/object
    // selector, not a repeated title, description, or status badge.
    elements.inspectorContent.append(renderUsingSurface(section.value, {
      source: exactObject,
      worldID: exactWorldID,
    }));
    return;
  }
  const heading = node("div", "interface-heading");
  const copy = node("div");
  copy.append(node("h2", "", section.label));
  copy.append(
    node(
      "p",
      "",
      "Where this object is, what it can do and which source it came from.",
    ),
  );
  heading.append(copy);
  if (section.id === "overview" && isExactID(exactObject?.id) && exactObject.canMove === true && !isFixedBackpackAttachment(exactObject)) {
    const move = node("button", "native-button");
    move.type = "button";
    markWebAction(move);
    move.append(icon("arrow-square-out", "control-icon"), node("span", "", "Move"));
    move.addEventListener("click", () => openContextAction(
      NATIVE_ACTION_CANDIDATES.worldObjectMove,
      { label: "Move object", prefill: { objectID: exactObject.id }, trigger: move },
    ));
    heading.append(move);
  } else {
    heading.append(node("span", "read-only-badge", section.id === "using" ? "World-local" : "Exact object"));
  }
  elements.inspectorContent.append(heading);

  if (
    section.value === null
    || section.value === undefined
    || (Array.isArray(section.value) && section.value.length === 0)
    || (typeof section.value === "object" && !Array.isArray(section.value) && Object.keys(section.value).length === 0)
  ) {
    elements.inspectorContent.append(
      node("div", "empty-interface", "This object declares no entries for this section."),
    );
    return;
  }
  elements.inspectorContent.append(renderData(section.value, section.id));
}

function renderData(value, key = "value", depth = 0) {
  if (Array.isArray(value)) {
    if (!value.length) return node("span", "data-empty", "No entries");
    const list = node("div", "data-array");
    for (const item of value) {
      const wrapper = node("div", "array-item");
      wrapper.append(renderData(item, key, depth + 1));
      list.append(wrapper);
    }
    return list;
  }

  if (value !== null && typeof value === "object") {
    if (!Object.keys(value).length) return node("span", "data-empty", "No fields");
    const group = node("div", depth > 0 ? "data-group" : "data-tree");
    // JSON objects are unordered. Make comparisons across refreshes stable
    // while preserving array order, including the order of recorded events.
    const first = key === "overview" ? ["identity", "location", "lineage", "capabilities", "functions"] : [];
    const keys = Object.keys(value).sort();
    const ordered = [...first.filter((name) => keys.includes(name)), ...keys.filter((name) => !first.includes(name))];
    for (const childKey of ordered) {
      const childValue = value[childKey];
      const row = node("div", "data-row");
      row.append(node("span", "data-key", formatKey(childKey)));
      const cell = node("div", "data-value");
      if (isCodeValue(childKey, childValue)) cell.classList.add("is-code");
      cell.append(renderData(childValue, childKey, depth + 1));
      row.append(cell);
      group.append(row);
    }
    return group;
  }

  const primitive = node("span");
  if (value === null) primitive.textContent = "Unavailable";
  else if (typeof value === "boolean") primitive.textContent = value ? "Yes" : "No";
  else if (String(key).toLocaleLowerCase() === "type" && typeof value === "string") {
    primitive.textContent = humanObjectType(value);
  }
  else primitive.textContent = String(value);
  return primitive;
}

function isCodeValue(key, value) {
  const normalized = String(key).toLowerCase();
  return (
    normalized.includes("id")
    || normalized.includes("type")
    || normalized.includes("package")
    || normalized.includes("coordinate")
    || normalized.includes("path")
    || (typeof value === "string" && ID_PATTERN.test(value))
  );
}

function closeInspector() {
  if (elements.inspectorBackdrop.hidden) return;
  elements.inspectorBackdrop.hidden = true;
  state.objectPresentationGeneration += 1;
  state.objectPresentationValues = {};
  state.objectPresentationSelections.clear();
  state.selectedObject = null;
  const returnFocus = state.inspectorReturnFocus;
  state.inspectorReturnFocus = null;
  if (returnFocus?.isConnected) returnFocus.focus({ preventScroll: true });
}

function toggleSelectedPin() {
  if (!guardWebAction()) return;
  const response = state.selectedObject;
  const object = response?.object;
  const worldID = response?.worldID || state.snapshot?.selectedWorldID;
  if (!isExactID(worldID) || !isExactID(object?.id) || !isObjectPinEligible(object, state.snapshot)) return;
  const shouldPin = elements.pinObjectButton.dataset.pinned !== "true";
  setPinned(worldID, object.id, shouldPin, state.snapshot, object);
  elements.pinObjectButton.dataset.pinned = shouldPin ? "true" : "false";
  const pinLabel = shouldPin ? "Unpin object" : "Pin object";
  elements.pinObjectLabel.textContent = pinLabel;
  elements.pinObjectButton.setAttribute("aria-label", pinLabel);
  renderPins();
  announce(`${humanObjectName(object)} ${shouldPin ? "pinned" : "unpinned"}.`);
}

async function openSelectedContainer() {
  if (!guardWebAction()) return;
  const object = state.selectedObject?.object;
  if (!object) return;
  closeInspector();
  await openContainerObject(object);
}

async function openContainerObject(object) {
  if (!guardWebAction({ notify: false })) return false;
  const generation = state.webLifecycleGeneration;
  const world = state.snapshot?.selectedWorldID;
  if (!isExactID(world) || !isExactID(object?.id) || !object.hasContainer) return false;
  revealMapFromSidebar();
  cancelPendingObjectActivation();
  leaveFollowForManualNavigation();
  updateRoute({ world, container: object.id });
  const opened = await loadWorld({
    route: { world, container: object.id },
    mode: "reset-human",
  });
  if (!webGenerationCurrent(generation)) return false;
  if (opened) {
    saveHumanView();
    announce(`Opened ${humanObjectName(object)}.`);
  }
  return opened;
}

function trapModalFocus(event, container) {
  const activePortalSurfaces = [state.webCombobox?.menu, state.webAutocomplete?.menu]
    .filter((surface) => surface?.isConnected && !surface.hidden);
  const scopes = [container, ...activePortalSurfaces];
  const controls = scopes.flatMap((scope) => Array.from(
    scope.querySelectorAll(
      "button:not([disabled]), input:not([disabled]), a[href], [tabindex]:not([tabindex='-1'])",
    ),
  )).filter((control, index, values) => (
    values.indexOf(control) === index
    && !control.hidden
    && control.getClientRects().length > 0
  ));
  if (!controls.length) return;
  const first = controls[0];
  const last = controls[controls.length - 1];
  const active = document.activeElement;
  const activeInsideScope = scopes.some((scope) => scope.contains(active));
  if (event.shiftKey && (active === first || !activeInsideScope)) {
    event.preventDefault();
    last.focus();
  } else if (!event.shiftKey && (active === last || !activeInsideScope)) {
    event.preventDefault();
    first.focus();
  }
}

function normalizedCapability(raw) {
  if (!strictWebObject(raw)) return null;
  const descriptorKeys = new Set([
    "id", "command", "summary", "view", "section", "scope", "mode", "enabled", "fields",
    "refreshTargets", "successTestID", "failureTestID",
  ]);
  if (Object.keys(raw).some((key) => !descriptorKeys.has(key))) return null;
  const views = new Set([...ROUTABLE_WEB_VIEWS, "help"]);
  const scopes = new Set(["global", "selectedWorld", "explicitWorld", "assignmentDerived"]);
  const modes = new Set(["projection", "form", "confirmation", "secret", "agentController", "notificationStream", "reportStream", "download", "privateViewer", "hostStatus", "help"]);
  const completions = new Set([
    "none", "choices", "file-or-url", "configurationKey", "adapterID", "agentID", "inventoryID",
    "inventoryFolderID", "packageID", "worldObjectID", "merchantID", "notificationID", "reportID", "restockRuleID",
    "worldID", "worldTemplateID", "inventoryScope",
  ]);
  const cardinalities = new Set(["required", "optional", "repeated", "requiredRepeated"]);
  const historyPolicies = new Set(["store", "omit"]);
  if (
    !strictWebString(raw.id, 256)
    || !strictWebString(raw.command, 4_096)
    || !strictWebString(raw.summary, 8_192, { empty: true })
    || !views.has(raw.view)
    || !strictWebString(raw.section, 256)
    || !scopes.has(raw.scope)
    || !modes.has(raw.mode)
    || typeof raw.enabled !== "boolean"
    || !Array.isArray(raw.fields) || raw.fields.length > 128
    || !Array.isArray(raw.refreshTargets) || raw.refreshTargets.length > 16
    || !raw.refreshTargets.every((target) => ["world", "agents", "inventory", "templates", "settings", "none"].includes(target))
    || new Set(raw.refreshTargets).size !== raw.refreshTargets.length
    || (raw.refreshTargets.includes("none") && raw.refreshTargets.length > 1)
    || !strictWebString(raw.successTestID, 256)
    || !strictWebString(raw.failureTestID, 256)
  ) return null;
  const fieldIDs = new Set();
    const fields = [];
  for (const field of raw.fields) {
    if (!strictWebObject(field) || Object.keys(field).some((key) => ![
    "id", "label", "help", "syntax", "cardinality", "completion", "historyPolicy", "defaultValue", "choices",
      "kind", "control", "currentValue", "effectiveValue", "valueSource",
    ].includes(key))) return null;
    if (
      !strictWebString(field.id, 128)
      || fieldIDs.has(field.id)
      || !strictWebString(field.label, 256)
      || !strictWebString(field.help, 2_048, { empty: true })
      || !strictWebString(field.syntax, 256)
      || !(field.syntax === "positional" || /^(option|flag) [^\s]{1,128}$/.test(field.syntax))
      || !cardinalities.has(field.cardinality)
      || !completions.has(field.completion)
      || !historyPolicies.has(field.historyPolicy)
      || (field.kind !== undefined && !strictWebString(field.kind, 64))
      || (field.control !== undefined && !strictWebString(field.control, 64))
      || (field.defaultValue !== undefined && field.defaultValue !== null && !strictWebString(field.defaultValue, 8_192, { empty: true }))
      || (field.currentValue !== undefined && field.currentValue !== null && !strictWebString(field.currentValue, 8_192, { empty: true }))
      || (field.effectiveValue !== undefined && field.effectiveValue !== null && !strictWebString(field.effectiveValue, 8_192, { empty: true }))
      || (field.kind === "secret" && (field.currentValue !== undefined && field.currentValue !== null || field.effectiveValue !== undefined && field.effectiveValue !== null))
      || (field.valueSource !== undefined && field.valueSource !== null && !["stored", "inherited_from_general", "default", "redacted", "absent"].includes(field.valueSource))
      || (field.valueSource === "redacted" && (field.currentValue !== undefined && field.currentValue !== null || field.effectiveValue !== undefined && field.effectiveValue !== null))
      || !Array.isArray(field.choices)
      || field.choices.length > 256
      || !field.choices.every((choice) => strictWebString(choice, 1_024))
      || new Set(field.choices).size !== field.choices.length
      || (field.completion === "choices" ? field.choices.length === 0 : field.choices.length !== 0)
  ) return null;
    fieldIDs.add(field.id);
    fields.push({
      id: field.id,
      label: field.label,
      help: field.help,
      syntax: field.syntax,
      cardinality: field.cardinality,
      completion: field.completion === "reportID" ? "notificationID" : field.completion,
      historyPolicy: field.historyPolicy,
      kind: typeof field.kind === "string" ? field.kind : "text",
      control: typeof field.control === "string" ? field.control : null,
      defaultValue: typeof field.defaultValue === "string" ? field.defaultValue : "",
      currentValue: typeof field.currentValue === "string" ? field.currentValue : null,
      effectiveValue: typeof field.effectiveValue === "string" ? field.effectiveValue : null,
      valueSource: typeof field.valueSource === "string" ? field.valueSource : "absent",
      choices: field.choices.slice(),
    });
  }
  return {
    id: raw.id,
    command: raw.command,
    summary: raw.summary,
    view: raw.view,
    section: raw.section,
    scope: raw.scope,
    // Older capability snapshots called this reportStream. Keep decoding
    // them, but expose only the canonical notificationStream to the UI.
    mode: raw.mode === "reportStream" ? "notificationStream" : raw.mode,
    enabled: raw.enabled,
    fields,
    refreshTargets: raw.refreshTargets.slice(),
    successTestID: raw.successTestID,
    failureTestID: raw.failureTestID,
  };
}

function rememberWorldRoute() {
  const route = currentRoute();
  state.lastWorldRoute = {
    world: route.world || state.snapshot?.selectedWorldID || null,
    container: route.container || state.snapshot?.container?.id || null,
  };
}

function cancelWebActivity() {
  cancelProfileRequest();
  closeWebCombobox();
  closeWebAutocomplete();
  if (state.webRequest) state.webRequest.abort();
  state.webRequest = null;
  if (state.streamController) state.streamController.abort();
  state.streamController = null;
}

function cancelDomainRequests() {
  window.clearTimeout(state.catalogSearchTimer);
  cancelProfileRequest();
  cancelCatalogRequests(nativeState(), DOMAIN_VIEW_KEYS);
}

function clearSensitiveFields() {
  for (const field of elements.operationDetail.querySelectorAll("input[type='password']")) field.value = "";
  state.privateRevealed = false;
}

function cardinalityInfo(field) {
  const value = field.cardinality.toLocaleLowerCase();
  return {
    required: value.includes("required") || value === "one" || value === "1" || value.includes("1.."),
    repeated: value.includes("repeat") || value.includes("many") || value.includes("*") || value.includes("..n"),
  };
}

function fieldInitialValue(field) {
  if (field?.valueSource === "redacted") return "";
  const value = field?.effectiveValue ?? field?.currentValue ?? field?.defaultValue;
  if (value === undefined || value === null) return "";
  return String(value);
}

function keepCurrentValueLabel(value) {
  const text = String(value ?? "");
  return text ? `Keep current value (${text})` : "Keep current value (empty)";
}

function inputKind(field, descriptor) {
  // Control kind is part of the typed capability contract.  Never infer it
  // from labels or identifiers: words such as "endpoint" and "profile name"
  // are ordinary text and previously triggered the wrong number/file inputs.
  if (descriptor?.mode === "secret") return "secret";
  const declared = String(field?.kind || "text").toLocaleLowerCase();
  const aliases = {
    multiline: "longtext",
    "long-text": "longtext",
    "long_text": "longtext",
    number: "decimal",
    toggle: "boolean",
    select: "choice",
    autocomplete: "text",
    object: "text",
    objectselector: "text",
    navigation: "text",
  };
  const control = String(field?.control || "").toLocaleLowerCase();
  const controlKind = {
    textarea: "longtext",
    toggle: "boolean",
    select: "choice",
    securetextfield: "secret",
  }[control];
  const resolved = controlKind || aliases[declared] || declared;
  return ["text", "longtext", "integer", "decimal", "boolean", "choice", "url", "path", "secret", "file"].includes(resolved)
    ? resolved
    : "text";
}

// Object SDK controls can live inside a clipped inspector, dialog, or scroll
// region.  Keep their menu in a body-level portal so the menu is a viewport
// surface rather than a child of whichever control happened to render it.
function webOverlayPortal() {
  let portal = document.querySelector("#webOverlayPortal");
  if (portal) return portal;
  portal = node("div", "web-overlay-portal");
  portal.id = "webOverlayPortal";
  document.body.append(portal);
  return portal;
}

function mountWebOverlaySurface(anchor, panel) {
  const originalParent = panel.parentNode;
  const originalNextSibling = panel.nextSibling;
  const originalStyle = panel.getAttribute("style");
  const originalClassName = panel.className;
  const portal = webOverlayPortal();
  let disposed = false;
  portal.append(panel);
  panel.classList.add("web-portal-surface");
  panel.style.position = "fixed";
  panel.style.right = "auto";
  panel.style.bottom = "auto";
  panel.style.left = "0px";
  panel.style.top = "0px";
  panel.style.maxWidth = "calc(100vw - 16px)";
  panel.style.zIndex = "1001";

  const reposition = () => {
    if (disposed || panel.hidden || !anchor.isConnected || !panel.isConnected) return;
    const anchorRect = anchor.getBoundingClientRect();
    const padding = 8;
    const gap = 6;
    const viewportWidth = Math.max(1, window.innerWidth);
    const viewportHeight = Math.max(1, window.innerHeight);
    const maximumWidth = Math.max(1, viewportWidth - padding * 2);
    const width = Math.min(maximumWidth, Math.max(anchorRect.width, Math.min(320, maximumWidth)));
    panel.style.width = `${width}px`;
    panel.style.minWidth = `${Math.min(214, maximumWidth)}px`;
    panel.style.maxHeight = `${Math.max(72, viewportHeight - padding * 2)}px`;

    const naturalHeight = Math.min(panel.scrollHeight || 0, viewportHeight - padding * 2);
    const spaceBelow = Math.max(0, viewportHeight - anchorRect.bottom - gap - padding);
    const spaceAbove = Math.max(0, anchorRect.top - gap - padding);
    const opensAbove = spaceBelow < naturalHeight && spaceAbove > spaceBelow;
    const availableHeight = Math.max(72, opensAbove ? spaceAbove : spaceBelow);
    panel.style.maxHeight = `${availableHeight}px`;

    const measured = panel.getBoundingClientRect();
    let left = anchorRect.left;
    if (left + measured.width > viewportWidth - padding) left = viewportWidth - padding - measured.width;
    left = Math.max(padding, left);
    let top = opensAbove
      ? anchorRect.top - measured.height - gap
      : anchorRect.bottom + gap;
    if (top + measured.height > viewportHeight - padding) top = viewportHeight - padding - measured.height;
    top = Math.max(padding, top);
    panel.style.left = `${Math.round(left)}px`;
    panel.style.top = `${Math.round(top)}px`;
    panel.dataset.placement = opensAbove ? "top" : "bottom";
  };
  const schedulePosition = () => window.requestAnimationFrame(reposition);
  window.addEventListener("resize", schedulePosition, { passive: true });
  window.addEventListener("scroll", schedulePosition, { capture: true, passive: true });
  schedulePosition();

  return {
    reposition,
    restore() {
      if (disposed) return;
      disposed = true;
      window.removeEventListener("resize", schedulePosition);
      window.removeEventListener("scroll", schedulePosition, true);
      panel.hidden = true;
      if (originalParent?.isConnected) {
        if (originalNextSibling?.parentNode === originalParent) originalParent.insertBefore(panel, originalNextSibling);
        else originalParent.append(panel);
      } else {
        panel.remove();
      }
      panel.className = originalClassName;
      if (originalStyle === null) panel.removeAttribute("style");
      else panel.setAttribute("style", originalStyle);
      delete panel.dataset.placement;
    },
  };
}

function closeWebAutocomplete({ restoreFocus = false } = {}) {
  const active = state.webAutocomplete;
  if (!active) return;
  window.clearTimeout(active.timer);
  active.controller?.abort();
  active.menu.hidden = true;
  active.input.setAttribute("aria-expanded", "false");
  active.portal?.restore();
  state.webAutocomplete = null;
  if (restoreFocus && active.input.isConnected) active.input.focus({ preventScroll: true });
}

function existingWebFields(form) {
  const fields = {};
  for (const control of form.querySelectorAll("[data-field-id], [data-management-field]")) {
    if (!control.name || control.type === "password" || control.type === "file") continue;
    let values = [];
    if (control.type === "checkbox") {
      // False is a real typed value, not an omitted field.  Sending both
      // states keeps dynamic option resolution from treating an unchecked
      // toggle as "not entered".
      values = [control.checked ? "true" : "false"];
    } else if (control.dataset.repeated === "true") {
      values = String(control.value || "").split(/\r?\n/).map((value) => value.trim()).filter(Boolean);
      if (!values.length && control.dataset.managementDirty === "true") values = [];
    } else {
      const value = String(control.value || "").trim();
      if (value || control.dataset.managementDirty === "true") values = [value];
    }
    if (values.length || control.dataset.managementDirty === "true") fields[control.name] = values;
  }
  return fields;
}

function managementEnteredValues(form) {
  const values = existingWebFields(form);
  return Object.fromEntries(Object.entries(values).map(([key, entries]) => [
    key,
    entries.length === 1 ? entries[0] : entries,
  ]));
}

function hydrateManagementField(form, fieldID, value) {
  if (!form || typeof fieldID !== "string") return;
  const escaped = typeof CSS !== "undefined" && typeof CSS.escape === "function"
    ? CSS.escape(fieldID)
    : fieldID.replace(/[^a-zA-Z0-9_-]/g, "\\$&");
  const control = form.querySelector(`[data-management-field="${escaped}"]`)
    || form.elements.namedItem(fieldID);
  if (!control) return;
  control.dataset.managementHydrating = "true";
  if (control.type === "checkbox") {
    control.checked = value === true || ["true", "yes", "1"].includes(String(value).toLocaleLowerCase());
  } else if (Array.isArray(value) || control.dataset.repeated === "true") {
    control.value = Array.isArray(value) ? value.map(String).join("\n") : String(value ?? "");
  } else {
    control.value = value === null || value === undefined ? "" : String(value);
  }
  WEB_COMBOBOX_UPDATERS.get(control)?.(String(control.value || ""));
  control.dispatchEvent(new Event("change", { bubbles: true }));
  delete control.dataset.managementHydrating;
}

function webAutocompleteControl(form, descriptor, field) {
  const root = node("div", "web-autocomplete");
  const input = node("input", "web-input");
  input.type = inputKind(field, descriptor) === "integer" ? "number" : "text";
  input.value = fieldInitialValue(field);
  input.autocomplete = "off";
  input.spellcheck = false;
  input.setAttribute("role", "combobox");
  input.setAttribute("aria-autocomplete", "list");
  input.setAttribute("aria-expanded", "false");
  input.placeholder = "Type to search";
  const listID = `completion-${descriptor.id}-${field.id}`.replace(/[^a-zA-Z0-9_-]/g, "-");
  input.setAttribute("aria-controls", listID);
  const menu = node("div", "web-autocomplete-menu floating-menu");
  menu.id = listID;
  menu.role = "listbox";
  menu.hidden = true;
  const staticChoices = Array.isArray(field.choices)
    ? field.choices.map((value) => ({ value: String(value), label: String(value) }))
    : [];
  const completion = field.completion && typeof field.completion === "object"
    ? field.completion
    : {};
  const minimumCharacters = Number.isSafeInteger(completion.minimumCharacters)
    ? completion.minimumCharacters
    : 0;
  const caseSensitive = completion.caseSensitive === true;
  const currentValue = fieldInitialValue(field);

  const choose = (option, item = null) => {
    input.value = option.dataset.completionValue || "";
    input.dispatchEvent(new Event("change", { bubbles: true }));
    const resolvedValues = item?.resolved_values || item?.resolvedValues;
    if (resolvedValues && typeof resolvedValues === "object" && !Array.isArray(resolvedValues)) {
      for (const [fieldID, value] of Object.entries(resolvedValues)) {
        hydrateManagementField(form, fieldID, value);
      }
    }
    closeWebAutocomplete();
    input.focus({ preventScroll: true });
  };

  const render = (values) => {
    menu.replaceChildren();
    const source = String(input.value || "");
    let visibleValues = values;
    if (currentValue !== "" && (source === "" || source === currentValue)) {
      const currentIndex = values.findIndex((item) => item && item.value === currentValue);
      const current = currentIndex >= 0 ? values[currentIndex] : { value: currentValue };
      visibleValues = [
        {
          ...current,
          label: keepCurrentValueLabel(current.label || currentValue),
          title: keepCurrentValueLabel(current.label || currentValue),
          current: true,
        },
        ...values.filter((item, index) => index !== currentIndex),
      ];
    }
    for (const item of visibleValues.slice(0, 64)) {
      if (!item || typeof item.value !== "string") continue;
      const option = node("button", "menu-row menu-row-text-only web-autocomplete-option");
      option.type = "button";
      option.role = "option";
      option.dataset.completionValue = item.value;
      option.completionItem = item;
      option.append(
        node("span", "ellipsis", typeof item.label === "string" ? item.label : item.value),
        item.label && item.label !== item.value ? node("code", "completion-value", item.value) : node("span"),
      );
      option.addEventListener("pointerdown", (event) => event.preventDefault());
      option.addEventListener("click", () => choose(option, item));
      menu.append(option);
    }
    menu.hidden = !menu.childElementCount;
    input.setAttribute("aria-expanded", menu.hidden ? "false" : "true");
    if (!menu.hidden) active?.portal?.reposition();
  };

  const complete = () => {
    closeWebAutocomplete();
    const active = { root, input, menu, timer: null, controller: null };
    state.webAutocomplete = active;
    active.portal = mountWebOverlaySurface(input, menu);
    const source = String(input.value || "");
    if (staticChoices.length && source.length >= minimumCharacters) {
      const needle = caseSensitive ? source : source.toLocaleLowerCase();
      render(staticChoices.filter((item) => {
        const value = caseSensitive ? item.value : item.value.toLocaleLowerCase();
        const label = caseSensitive ? item.label : item.label.toLocaleLowerCase();
        return !needle || value.includes(needle) || label.includes(needle);
      }));
      return;
    }
    if (field.optionSource === "static" || (field.optionSource === undefined && staticChoices.length)) {
      menu.hidden = true;
      input.setAttribute("aria-expanded", "false");
      return;
    }
    active.timer = window.setTimeout(async () => {
      const controller = new AbortController();
      active.controller = controller;
      const worldValue = form.elements.namedItem("__worldID")?.value
        || form.dataset.managementWorldID;
      const managedObjectID = form.dataset.managementObjectID;
      const managedActionID = form.dataset.managementActionID;
      try {
        const response = await fetchWebMutation("/api/v1/web/completions", {
          method: "POST",
          headers: { Accept: "application/json", "Content-Type": "application/json" },
          body: JSON.stringify({
            operationID: descriptor.id,
            fieldID: field.id,
            source: input.value,
            ...(isExactID(worldValue) ? { worldID: worldValue } : {}),
            fields: existingWebFields(form),
            ...(isExactID(managedObjectID) && managedActionID
              ? {
                objectID: managedObjectID,
                actionID: managedActionID,
                enteredValues: managementEnteredValues(form),
              }
              : {}),
          }),
          signal: controller.signal,
        });
        if (!response.ok) {
          if (state.webAutocomplete === active) await webResponseError(response);
          return;
        }
        if (state.webAutocomplete !== active) return;
        const payload = await webJSONResponse(response);
        render(Array.isArray(payload?.values) ? payload.values : []);
      } catch (error) {
        if (error?.name !== "AbortError" && state.webAutocomplete === active) {
          render([]);
        }
      }
    }, 120);
  };

  input.addEventListener("focus", complete);
  input.addEventListener("input", complete);
  input.addEventListener("keydown", (event) => {
    const options = Array.from(menu.querySelectorAll(".web-autocomplete-option"));
    const current = options.indexOf(document.activeElement);
    if (event.key === "Escape") {
      event.preventDefault();
      event.stopPropagation();
      closeWebAutocomplete({ restoreFocus: true });
      return;
    }
    if (event.key === "ArrowDown" && options.length) {
      event.preventDefault();
      options[Math.max(0, current + 1)]?.focus({ preventScroll: true });
    }
    if (event.key === "ArrowUp" && options.length) {
      event.preventDefault();
      options[Math.max(0, current - 1)]?.focus({ preventScroll: true });
    }
  });
  menu.addEventListener("keydown", (event) => {
    const options = Array.from(menu.querySelectorAll(".web-autocomplete-option"));
    const current = options.indexOf(document.activeElement);
    if (event.key === "ArrowDown") {
      event.preventDefault();
      options[(current + 1) % options.length]?.focus({ preventScroll: true });
    } else if (event.key === "ArrowUp") {
      event.preventDefault();
      options[(current - 1 + options.length) % options.length]?.focus({ preventScroll: true });
    } else if (event.key === "Enter" && document.activeElement?.dataset.completionValue) {
      event.preventDefault();
      choose(document.activeElement, document.activeElement.completionItem);
    } else if (event.key === "Escape") {
      event.preventDefault();
      event.stopPropagation();
      closeWebAutocomplete({ restoreFocus: true });
    }
  });
  root.append(input, menu);
  // Management controls consume the generic `{ root, control }` contract,
  // while generated command forms use the historical `input` name. Expose
  // both references so a dynamic ObjectSDK field works in either surface.
  return { root, input, control: input };
}

function isWorldFieldID(value) {
  return /^(world|worldid|world-id|world_id)$/i.test(value);
}

function closeWebCombobox({ restoreFocus = false } = {}) {
  const active = state.webCombobox;
  if (!active) return;
  active.menu.hidden = true;
  active.trigger.setAttribute("aria-expanded", "false");
  active.portal?.restore();
  state.webCombobox = null;
  if (restoreFocus && active.trigger.isConnected) active.trigger.focus({ preventScroll: true });
}

function webChoiceControl({
  name,
  choices,
  value = "",
  placeholder = "Choose an option",
  label,
  preserveCurrentLabel = true,
}) {
  const root = node("div", "web-combobox");
  // Preserve an authoritative stored value even when a refreshed choice list
  // no longer includes it. The user must see what is saved rather than have
  // the form silently substitute the first/default choice.
  const effectiveChoices = Array.isArray(choices) ? choices.slice() : [];
  if (value !== "") {
    const currentIndex = effectiveChoices.findIndex((choice) => choice.value === value);
    if (currentIndex > 0) {
      const [current] = effectiveChoices.splice(currentIndex, 1);
      effectiveChoices.unshift({
        ...current,
        current: true,
        label: preserveCurrentLabel
          ? keepCurrentValueLabel(current.label || value)
          : current.label || value,
        title: preserveCurrentLabel
          ? keepCurrentValueLabel(current.label || value)
          : current.title || current.label || value,
      });
    } else if (currentIndex === 0) {
      effectiveChoices[0] = {
        ...effectiveChoices[0],
        current: true,
        label: preserveCurrentLabel
          ? keepCurrentValueLabel(effectiveChoices[0].label || value)
          : effectiveChoices[0].label || value,
        title: preserveCurrentLabel
          ? keepCurrentValueLabel(effectiveChoices[0].label || value)
          : effectiveChoices[0].title || effectiveChoices[0].label || value,
      };
    } else if (currentIndex < 0) {
      effectiveChoices.unshift({
        value,
        label: preserveCurrentLabel ? keepCurrentValueLabel(value) : value,
        title: preserveCurrentLabel ? keepCurrentValueLabel(value) : value,
        current: true,
      });
    }
  }
  const input = node("input");
  input.type = "hidden";
  input.name = name;
  input.value = effectiveChoices.some((choice) => choice.value === value) ? value : "";
  input.dataset.webChoiceInput = "true";
  input.dataset.webChoiceLabel = label || placeholder;

  const trigger = node("button", "web-combobox-trigger");
  trigger.type = "button";
  trigger.setAttribute("aria-haspopup", "listbox");
  trigger.setAttribute("aria-expanded", "false");
  trigger.setAttribute("aria-label", label);
  trigger.dataset.webChoiceTrigger = "true";
  const triggerValue = node("span", "web-combobox-value");
  const chevron = icon("caret-down", "control-icon chevron");
  trigger.append(triggerValue, chevron);

  const menu = node("div", "web-combobox-menu floating-menu");
  menu.role = "listbox";
  menu.hidden = true;

  const update = (nextValue) => {
    input.value = nextValue;
    const selected = effectiveChoices.find((choice) => choice.value === nextValue);
    triggerValue.textContent = selected?.label || placeholder;
    trigger.classList.toggle("is-placeholder", !selected);
    trigger.title = selected?.title || selected?.value || "";
    trigger.removeAttribute("aria-invalid");
    root.querySelector("[data-web-choice-error]")?.remove();
    for (const option of menu.querySelectorAll("[data-choice-value]")) {
      const isSelected = option.dataset.choiceValue === nextValue;
      option.setAttribute("aria-selected", isSelected ? "true" : "false");
      option.classList.toggle("is-selected", isSelected);
      option.querySelector(".menu-check").hidden = !isSelected;
    }
    input.dispatchEvent(new Event("change", { bubbles: true }));
  };

  for (const choice of effectiveChoices) {
    const option = node("button", "menu-row menu-row-text-only web-combobox-option");
    option.type = "button";
    option.role = "option";
    option.dataset.choiceValue = choice.value;
    option.append(node("span", "ellipsis", choice.label), icon("check", "menu-check", "Selected"));
    option.addEventListener("click", () => {
      update(choice.value);
      closeWebCombobox({ restoreFocus: true });
    });
    menu.append(option);
  }

  const open = () => {
    closeWebCombobox();
    menu.hidden = false;
    trigger.setAttribute("aria-expanded", "true");
    const portal = mountWebOverlaySurface(trigger, menu);
    state.webCombobox = { root, trigger, menu, portal };
    portal.reposition();
    const selected = menu.querySelector("[aria-selected='true']");
    (selected || menu.querySelector(".web-combobox-option"))?.focus({ preventScroll: true });
  };
  trigger.addEventListener("click", () => {
    if (state.webCombobox?.root === root) closeWebCombobox({ restoreFocus: true });
    else open();
  });
  trigger.addEventListener("keydown", (event) => {
    if (!["ArrowDown", "ArrowUp", "Enter", " "].includes(event.key)) return;
    event.preventDefault();
    open();
  });
  menu.addEventListener("keydown", (event) => {
    const options = Array.from(menu.querySelectorAll(".web-combobox-option"));
    const current = options.indexOf(document.activeElement);
    let target = null;
    if (event.key === "ArrowDown") target = options[(current + 1 + options.length) % options.length];
    if (event.key === "ArrowUp") target = options[(current - 1 + options.length) % options.length];
    if (event.key === "Home") target = options[0];
    if (event.key === "End") target = options[options.length - 1];
    if (event.key === "Escape") {
      event.preventDefault();
      event.stopPropagation();
      closeWebCombobox({ restoreFocus: true });
      return;
    }
    if (!target) return;
    event.preventDefault();
    target.focus({ preventScroll: true });
  });

  root.append(input, trigger, menu);
  update(input.value);
  WEB_COMBOBOX_UPDATERS.set(input, update);
  return { root, input, trigger };
}

function reportWebFormValidity(form) {
  for (const input of form.querySelectorAll("input[type='hidden'][data-web-choice-input][required]")) {
    if (String(input.value || "").trim()) continue;
    const root = input.closest(".web-combobox");
    const trigger = root?.querySelector("[data-web-choice-trigger]");
    const label = input.dataset.webChoiceLabel || "This choice";
    trigger?.setAttribute("aria-invalid", "true");
    if (root && !root.querySelector("[data-web-choice-error]")) {
      const error = node("p", "form-error", `${label} is required.`);
      error.dataset.webChoiceError = "true";
      root.append(error);
    }
    trigger?.focus({ preventScroll: true });
    announce(`${label} is required.`);
    return false;
  }
  return form.reportValidity();
}

let fieldSequence = 0;

// Keep names and hints tied to the visible input. Never derive DOM IDs from
// provider or object metadata. A custom choice already names its button.
function connectFormField(wrap, input) {
  const control = input?.type === "hidden" ? wrap.querySelector(".web-combobox-trigger") : input;
  const title = wrap.querySelector(".field-label");
  if (!title || !control) return;
  const id = `generated-field-${++fieldSequence}`;
  const label = node("label", "field-label", title.textContent);
  control.id ||= id;
  label.htmlFor = control.id;
  title.replaceWith(label);
  const hint = wrap.querySelector(".field-hint") || wrap.querySelector(".boolean-field span");
  if (hint) {
    hint.id = `${id}-help`;
    control.setAttribute("aria-describedby", hint.id);
  }
  if (control.type === "checkbox") {
    label.id = `${id}-label`;
    control.setAttribute("aria-labelledby", label.id);
  }
}

function appendWorldField(form, descriptor) {
  const exactWorldScope = descriptor.scope.toLocaleLowerCase().includes("world");
  const alreadyDeclared = descriptor.fields.some((field) => isWorldFieldID(field.id));
  if (!exactWorldScope || alreadyDeclared) return;
  const wrap = node("div", "generated-field");
  const header = node("span", "generated-field-header");
  const lockedWorldID = isExactID(state.actionWorldLock) ? state.actionWorldLock : null;
  header.append(node("span", "field-label", "World"), node("span", "field-cardinality", lockedWorldID ? "Bound · action only" : "Required · action only"));
  wrap.append(header);
  if (lockedWorldID) {
    const locked = node("div", "action-world-lock");
    const name = state.knownWorlds.find((world) => world.id === lockedWorldID)?.name || "Bound World";
    const input = node("input");
    input.type = "hidden";
    input.name = "__worldID";
    input.value = lockedWorldID;
    input.required = true;
    locked.append(node("span", "", name), node("code", "", lockedWorldID), input);
    wrap.append(locked);
  } else if (state.knownWorlds.length) {
    const choices = state.knownWorlds.map((world) => ({
      value: world.id,
      label: world.name,
      title: `${world.name} · ${world.id}`,
    }));
    const choice = webChoiceControl({
      name: "__worldID",
      choices,
      value: choices.some((item) => item.value === state.snapshot?.selectedWorldID)
        ? state.snapshot.selectedWorldID
        : "",
      placeholder: "Choose World",
      label: "Choose the exact World for this action",
    });
    choice.input.required = true;
    wrap.append(choice.root);
  } else {
    const input = node("input", "web-input");
    input.name = "__worldID";
    input.required = true;
    input.autocomplete = "off";
    input.placeholder = "Exact 32-character World ID";
    wrap.append(input);
  }
  wrap.append(node("span", "field-hint", lockedWorldID
    ? "This source is bound to this exact World."
    : "This selection applies only to this action and does not change the World workspace."));
  connectFormField(wrap, wrap.querySelector("input"));
  form.append(wrap);
}

function appendGeneratedField(form, descriptor, field, profileAgentID) {
  const cardinality = cardinalityInfo(field);
  const kind = inputKind(field, descriptor);
  const wrap = node("div", "generated-field");
  wrap.dataset.fieldId = field.id;
  const header = node("span", "generated-field-header");
  header.append(
    node("span", "field-label", field.label),
    node("span", "field-cardinality", `${cardinality.required ? "Required" : "Optional"}${cardinality.repeated ? " · repeatable" : ""}`),
  );
  wrap.append(header);
  let control;
  if (field.id === "agent-id" && isExactID(profileAgentID)) {
    const locked = node("div", "action-world-lock");
    const agent = domainSnapshotFor("agentManager")?.agents.find((row) => row.id === profileAgentID);
    control = node("input");
    control.type = "hidden";
    control.value = profileAgentID;
    locked.append(node("span", "", agent?.name || "Selected agent"), node("code", "", profileAgentID), control);
    wrap.append(locked);
  } else if (isWorldFieldID(field.id)) {
    const lockedWorldID = isExactID(state.actionWorldLock) ? state.actionWorldLock : null;
    if (lockedWorldID) {
      const locked = node("div", "action-world-lock");
      const name = state.knownWorlds.find((world) => world.id === lockedWorldID)?.name || "Bound World";
      control = node("input");
      control.type = "hidden";
      control.value = lockedWorldID;
      locked.append(node("span", "", name), node("code", "", lockedWorldID), control);
      wrap.append(locked);
    } else {
      const choices = field.choices.length
      ? field.choices.map((value) => ({ value, label: value, title: value }))
      : state.knownWorlds.map((world) => ({ value: world.id, label: world.name, title: `${world.name} · ${world.id}` }));
      if (!cardinality.required) {
        choices.unshift({ value: "", label: "Not set", title: "" });
      }
      if (!choices.length) {
        control = node("input", "web-input");
        control.placeholder = "Exact 32-character World ID";
        control.value = fieldInitialValue(field);
        control.autocomplete = "off";
        wrap.append(control);
      } else {
        const choice = webChoiceControl({
          name: field.id,
          choices,
          value: choices.some((item) => item.value === fieldInitialValue(field))
            ? fieldInitialValue(field)
            : choices.some((item) => item.value === state.snapshot?.selectedWorldID)
              ? state.snapshot.selectedWorldID
              : "",
          placeholder: "Choose World",
          label: `Choose ${field.label}`,
        });
        control = choice.input;
        wrap.append(choice.root);
      }
    }
  } else if (kind === "boolean") {
    const toggle = node("label", "boolean-field");
    control = node("input");
    control.type = "checkbox";
    control.checked = ["true", "yes", "1"].includes(fieldInitialValue(field).toLocaleLowerCase());
    toggle.append(control, node("span", "", field.help || field.label));
    wrap.append(toggle);
  } else if (field.choices.length) {
    const choices = field.choices.map((value) => ({ value, label: value, title: value }));
    if (!cardinality.required) {
      choices.unshift({ value: "", label: "Not set", title: "" });
    }
    const choice = webChoiceControl({
      name: field.id,
      choices,
      value: choices.some((item) => item.value === fieldInitialValue(field))
        ? fieldInitialValue(field)
        : "",
      placeholder: `Choose ${field.label}`,
      label: `Choose ${field.label}`,
    });
    control = choice.input;
    wrap.append(choice.root);
  } else if (
    field.completion
    && !["none", "file-or-url"].includes(field.completion)
    && !cardinality.repeated
  ) {
    const autocomplete = webAutocompleteControl(form, descriptor, field);
    control = autocomplete.input;
    wrap.append(autocomplete.root);
  } else if (cardinality.repeated) {
    control = node("textarea", "web-textarea");
    control.placeholder = "One value per line";
    control.value = fieldInitialValue(field);
    wrap.append(control);
  } else {
    control = node("input", "web-input");
    control.type = kind === "secret" ? "password" : kind === "integer" ? "number" : kind === "url" ? "url" : kind === "file" ? "file" : "text";
    if (kind === "integer") control.step = "1";
    if (kind !== "file" && kind !== "secret") control.value = fieldInitialValue(field);
    control.autocomplete = kind === "secret" ? "new-password" : "off";
    control.spellcheck = false;
    wrap.append(control);
  }
  control.name = field.id;
  control.dataset.fieldId = field.id;
  control.dataset.fieldKind = kind;
  control.dataset.repeated = cardinality.repeated ? "true" : "false";
  // Keep an explicit edit distinguishable from an untouched optional field.
  // In particular, an empty repeated value is a valid clear operation and
  // an unchecked boolean is a valid `false`; neither may be lost merely
  // because their string representation is empty.
  control.dataset.webFieldDirty = "false";
  const markWebFieldDirty = () => {
    control.dataset.webFieldDirty = "true";
  };
  control.addEventListener("input", markWebFieldDirty);
  control.addEventListener("change", markWebFieldDirty);
  control.required = cardinality.required && kind !== "boolean";
  const visibleField = control.type !== "hidden" || control.dataset.webChoiceInput === "true";
  if (field.help && kind !== "boolean" && visibleField) {
    wrap.append(node("span", "field-hint", field.help));
  }
  connectFormField(wrap, control);
  form.append(wrap);
}

function collectWebPayload(form, descriptor) {
  const fields = {};
  let secret = null;
  let worldID = null;
  const worldControl = form.elements.namedItem("__worldID");
  if (worldControl) {
    const candidate = String(worldControl.value || "").trim();
    if (!isExactID(candidate)) throw new Error("Choose a valid exact World.");
    worldID = candidate;
  }
  for (const field of descriptor.fields) {
    const control = form.elements.namedItem(field.id);
    if (!control) continue;
    const kind = control.dataset.fieldKind;
    if (kind === "file") {
      if (control.files?.length) throw new Error("Browser file transport is not connected for this action yet.");
      continue;
    }
    let values = [];
    const info = cardinalityInfo(field);
    const dirty = control.dataset.webFieldDirty === "true";
    const hasInitialValue = field.valueSource !== undefined && field.valueSource !== null
      ? !["absent", "redacted"].includes(field.valueSource)
      : field.currentValue !== undefined && field.currentValue !== null
        || field.effectiveValue !== undefined && field.effectiveValue !== null;
    if (kind === "boolean") {
      // `false` is typed data, not the absence of a field.  Include it when
      // the descriptor has a saved/default value, the field is required, or
      // the user explicitly touched the toggle.
      if (control.checked || dirty || info.required || hasInitialValue) {
        values = [control.checked ? "true" : "false"];
      }
    } else if (control.dataset.repeated === "true") {
      values = String(control.value).split(/\r?\n/).map((value) => value.trim()).filter(Boolean);
      if (!values.length && (dirty || hasInitialValue)) values = [];
    } else {
      const value = String(control.value || "").trim();
      if (value || dirty || hasInitialValue) values = [value];
    }
    if (info.required && !values.length) throw new Error(`${field.label} is required.`);
    if (kind === "integer" && values.some((value) => !/^-?\d+$/.test(value))) throw new Error(`${field.label} must be an integer.`);
    if (kind === "url" && values.some((value) => {
      if (descriptor.id === "inventoryInstall" && /^builtin:[a-z0-9][a-z0-9-]*$/i.test(value)) return false;
      try {
        const url = new URL(value);
        return url.protocol !== "https:" || !url.hostname || Boolean(url.username || url.password);
      } catch { return true; }
    })) throw new Error(
      descriptor.id === "inventoryInstall"
        ? `${field.label} must be a trusted built-in object source or HTTPS URL.`
        : `${field.label} must be an HTTPS URL.`,
    );
    if (kind === "secret") {
      secret = values[0] || "";
      continue;
    }
    if (isWorldFieldID(field.id)) {
      const candidate = values[0] || "";
      if (candidate && !isExactID(candidate)) throw new Error(`${field.label} must be an exact World ID.`);
    }
    if (values.length || dirty || hasInitialValue) fields[field.id] = values;
  }
  return { operationID: descriptor.id, ...(worldID ? { worldID } : {}), fields, secret };
}

function webErrorMessage(status, code = null) {
  if (status === 401 || status === 403) return "The local Web request was rejected. Refresh and try again.";
  if (status === 409) return "The requested resource is busy or changed. Refresh the action context and try again.";
  if (status === 410) return "The prepared action expired, was already used, or its product state changed. Prepare it again.";
  if (status === 400 || status === 422) return "The form or action context is invalid. Review the fields and try again.";
  if (status === 413) return "The request is too large for the mikrokhoros Web boundary.";
  if (status === 415) return "This request body is not supported by mikrokhoros Web.";
  if (code === "product_busy") return "The local product is busy. Try again in a moment.";
  if (code === "projection_unavailable") return "This local view could not load. Try again.";
  if (code === "capability_unavailable") return "This action is temporarily unavailable. Refresh its context and try again.";
  if (code === "service_stopping") return "The local host is shutting down. Restart khoros web and open its newest complete link.";
  if (code === "contract_mismatch") return RESPONSE_INVALID_MESSAGE;
  if (status === 503) return "This local view could not load. Try again.";
  return "The action could not be completed. Refresh its context and try again.";
}

async function fetchWebCapability(path, body, signal, generation = state.webLifecycleGeneration) {
  requireWebAction();
  const response = await fetchWebMutation(path, {
    method: "POST",
    headers: { Accept: "application/json, application/octet-stream", "Content-Type": "application/json" },
    body: JSON.stringify(body),
    signal,
  }, { generation });
  requireWebGeneration(generation);
  if (!response.ok) throw await webResponseError(response, { generation });
  const disposition = response.headers.get("Content-Disposition") || "";
  if (/attachment/i.test(disposition)) {
    const download = await response.blob();
    requireWebGeneration(generation);
    return { download, disposition };
  }
  return webJSONResponse(response, { generation });
}

function safeDownloadName(disposition) {
  const match = disposition.match(/filename\*?=(?:UTF-8''|\")?([^\";]+)/i);
  let decoded = "mikrokhoros-download";
  if (match) {
    try { decoded = decodeURIComponent(match[1].replace(/\"$/, "")); }
    catch { decoded = "mikrokhoros-download"; }
  }
  return decoded.replace(/[^a-zA-Z0-9._-]/g, "_").slice(0, 128) || "mikrokhoros-download";
}

function beginDownload(result) {
  const url = URL.createObjectURL(result.download);
  const anchor = node("a");
  anchor.href = url;
  anchor.download = safeDownloadName(result.disposition);
  anchor.hidden = true;
  document.body.append(anchor);
  anchor.click();
  anchor.remove();
  window.setTimeout(() => URL.revokeObjectURL(url), 0);
}

async function submitWebOperation(event, descriptor) {
  event.preventDefault();
  if (!guardWebAction()) return;
  const generation = state.webLifecycleGeneration;
  const form = event.currentTarget;
  const status = form.querySelector(".inline-status");
  const primary = form.querySelector(".action-button");
  let controller = null;
  delete status.dataset.testid;
  status.classList.remove("is-error");
  try {
    const payload = collectWebPayload(form, descriptor);
    if (descriptor.mode === "privateViewer" && !state.privateRevealed) {
      state.privateRevealed = true;
      primary.textContent = "Reveal again";
    }
    if (descriptor.mode === "notificationStream" || descriptor.mode === "reportStream") {
      await startReportStream(form, descriptor, payload, status);
      return;
    }
    setWebActionBusy(primary, true);
    status.textContent = descriptor.mode === "confirmation" ? "Preparing consequences…" : "Running action…";
    state.webRequest?.abort();
    controller = new AbortController();
    state.webRequest = controller;
    let path = "/api/v1/web/execute";
    let body = { operationID: payload.operationID, ...(payload.worldID ? { worldID: payload.worldID } : {}), fields: payload.fields };
    if (descriptor.mode === "confirmation") path = "/api/v1/web/prepare";
    if (descriptor.mode === "secret") {
      path = "/api/v1/web/secret";
      body = { ...body, secret: payload.secret || "" };
    }
    if (descriptor.mode === "agentController") path = "/api/v1/web/agent-controller";
    const result = await fetchWebCapability(path, body, controller.signal, generation);
    requireWebGeneration(generation);
    if (state.webRequest === controller) state.webRequest = null;
    if (descriptor.mode === "confirmation") renderPreparedConfirmation(form, descriptor, result, status);
    else if (result.download) {
      beginDownload(result);
      status.textContent = "Download started.";
    } else {
      renderWebResult(descriptor, result, { secret: descriptor.mode === "secret" ? payload.secret : "" });
      if (result.accepted === false && descriptor.failureTestID) status.dataset.testid = descriptor.failureTestID;
      status.textContent = result.accepted === false ? "Action was not accepted." : "Action completed.";
      if (descriptor.mode === "agentController") appendControllerTranscript(result);
      await refreshWebTargets(descriptor, result);
    }
  } catch (error) {
    if (error?.name === "AbortError") return;
    status.textContent = error?.message || webErrorMessage(0);
    status.classList.add("is-error");
    if (descriptor.failureTestID) status.dataset.testid = descriptor.failureTestID;
  } finally {
    if (controller && state.webRequest === controller) state.webRequest = null;
    setWebActionBusy(primary, false);
    if (descriptor.mode === "secret") clearSensitiveFields();
  }
}

function appendControllerTranscript(result) {
  const entry = [result?.displayCommand, result?.standardOutput, result?.standardError].filter((value) => typeof value === "string" && value).join("\n");
  if (entry) state.controllerTranscript.push(entry.slice(0, 12_000));
  state.controllerTranscript = state.controllerTranscript.slice(-24);
  const transcript = elements.operationDetail.querySelector(".controller-transcript");
  if (transcript) transcript.textContent = state.controllerTranscript.length ? state.controllerTranscript.join("\n\n") : "No actions submitted.";
}

async function startReportStream(form, descriptor, payload, status) {
  requireWebAction();
  if (state.streamController) return;
  const start = form.querySelector(".action-button");
  const stop = form.querySelector("[data-stop-stream]");
  const controller = new AbortController();
  state.streamController = controller;
  setWebActionBusy(start, true);
  markWebAction(stop, { available: true, busy: false });
  setWebActionAvailable(stop, true);
  status.textContent = "Following notifications…";
  elements.operationDetail.querySelector(".result-viewer")?.remove();
  const viewer = node("section", "result-viewer");
  viewer.append(node("h3", "", "Notification stream"));
  const output = node("pre", "result-code", "Waiting for notifications…");
  viewer.append(output);
  elements.operationDetail.append(viewer);
  try {
    const response = await fetchWebMutation("/api/v1/web/notification-follow", {
      method: "POST",
      headers: { Accept: "text/plain", "Content-Type": "application/json" },
      body: JSON.stringify({ operationID: payload.operationID, ...(payload.worldID ? { worldID: payload.worldID } : {}), fields: payload.fields }),
      signal: controller.signal,
    });
    if (!response.ok) throw await webResponseError(response);
    const reader = response.body?.getReader();
    if (!reader) throw new Error("Streaming is not supported by this response.");
    const decoder = new TextDecoder();
    let text = "";
    while (true) {
      const chunk = await reader.read();
      if (chunk.done) break;
      text = `${text}${decoder.decode(chunk.value, { stream: true })}`.slice(-120_000);
      output.textContent = text || "Waiting for notifications…";
    }
    status.textContent = "Notification stream ended.";
  } catch (error) {
    if (error?.name === "AbortError") status.textContent = "Notification stream stopped.";
    else {
      status.textContent = error?.message || webErrorMessage(0);
      status.classList.add("is-error");
    }
  } finally {
    state.streamController = null;
    setWebActionBusy(start, false);
    setWebActionAvailable(stop, false);
  }
}

function stopReportStream(form, status) {
  if (!state.streamController) return;
  state.streamController.abort();
  form.querySelector("[data-stop-stream]").disabled = true;
  status.textContent = "Stopping notification stream…";
}

function openHelp({ focusSearch = true, query = "" } = {}) {
  closeActiveSurface({ restoreFocus: false });
  state.helpReturnFocus = document.activeElement instanceof HTMLElement ? document.activeElement : null;
  elements.helpBackdrop.hidden = false;
  elements.helpSearch.value = String(query || "").slice(0, 512);
  renderHelpResults();
  (focusSearch ? elements.helpSearch : elements.helpDialog).focus();
}

function closeHelp({ restoreFocus = true } = {}) {
  if (elements.helpBackdrop.hidden) return;
  elements.helpBackdrop.hidden = true;
  elements.helpSearch.value = "";
  const returnFocus = state.helpReturnFocus;
  state.helpReturnFocus = null;
  if (restoreFocus && returnFocus?.isConnected) returnFocus.focus({ preventScroll: true });
}

function setupBaseInteractions() {
  setupPrimaryNavigation();
  for (const button of elements.mapActions) {
    markWebAction(button, { available: false });
    button.addEventListener("click", () => applyViewAction(button.dataset.mapAction));
  }
  wireSurface(elements.appViewTrigger, elements.appViewMenu);
  wireSurface(elements.worldTrigger, elements.worldMenu);
  markWebAction(elements.worldTemplateChoiceTrigger);
  wireSurface(elements.worldTemplateChoiceTrigger, elements.worldTemplateChoiceMenu);
  wireSurface(elements.agentChoiceTrigger, elements.agentChoiceMenu);
  wireSurface(elements.notificationTrigger, elements.notificationPopover, { focusFirst: false, focusPanel: true });
  wireSurface(elements.viewTrigger, elements.viewMenu);
  elements.cellQuickMenu.addEventListener("keydown", menuKeyboard);
  elements.worldCreateForm.addEventListener("submit", submitWorldCreation);
  elements.worldCreateCancel.addEventListener("click", () => closeWorldCreateDialog());
  elements.worldCreateBackdrop.addEventListener("pointerdown", (event) => {
    if (event.target === elements.worldCreateBackdrop) closeWorldCreateDialog();
  });
  markWebAction(elements.templateCreateWorldTrigger);
  wireSurface(elements.templateCreateWorldTrigger, elements.templateCreateWorldMenu);
  elements.templateCreateForm.addEventListener("submit", submitTemplateCreate);
  elements.templateCreatePreviewButton.addEventListener("click", submitTemplateCreatePreview);
  elements.templateCreateCancel.addEventListener("click", () => closeTemplateCreateDialog());
  elements.templateCreateBackdrop.addEventListener("pointerdown", (event) => {
    if (event.target === elements.templateCreateBackdrop) closeTemplateCreateDialog();
  });
  for (const control of [
    elements.templateCreateID,
    elements.templateCreateVersion,
    elements.templateCreateName,
    elements.templateCreateSummary,
  ]) {
    control.addEventListener("input", clearTemplateCreatePreview);
  }
  elements.addAgentButton.addEventListener("click", openAgentAddDialog);
  elements.agentAddForm.addEventListener("submit", submitAgentAddition);
  elements.agentAddCancel.addEventListener("click", () => closeAgentAddDialog());
  elements.agentAddBackdrop.addEventListener("pointerdown", (event) => {
    if (event.target === elements.agentAddBackdrop) closeAgentAddDialog();
  });
  elements.agentAutoAdapt.addEventListener("click", () => {
    if (elements.agentAutoAdapt.disabled) return;
    state.agentAddAutoAdapt = !state.agentAddAutoAdapt;
    elements.agentAutoAdapt.setAttribute(
      "aria-pressed",
      state.agentAddAutoAdapt ? "true" : "false",
    );
    elements.agentAutoAdapt.querySelector("img").hidden = !state.agentAddAutoAdapt;
  });
  elements.allAgentsTrigger.addEventListener("click", () => {
    const worldID = state.snapshot?.selectedWorldID;
    if (!isExactID(worldID)) return;
    if (state.expandedAgentWorlds.has(worldID)) state.expandedAgentWorlds.delete(worldID);
    else state.expandedAgentWorlds.add(worldID);
    renderAgents(state.snapshot);
    elements.allAgentsTrigger.focus({ preventScroll: true });
  });

  elements.notificationTrigger.addEventListener("click", () => {
    if (!elements.notificationPopover.hidden) markLatestReportSeen();
  });

  const consoleTabs = [
    elements.consoleOutputTab,
    elements.consoleAgentTab,
    elements.consoleObjectTab,
  ];
  for (const tab of consoleTabs) {
    tab.addEventListener("click", () => selectConsoleTab(tab.dataset.consoleTab));
    tab.addEventListener("keydown", (event) => {
      const current = consoleTabs.indexOf(tab);
      let next = null;
      if (event.key === "ArrowRight") next = consoleTabs[(current + 1) % consoleTabs.length];
      if (event.key === "ArrowLeft") next = consoleTabs[(current - 1 + consoleTabs.length) % consoleTabs.length];
      if (event.key === "Home") next = consoleTabs[0];
      if (event.key === "End") next = consoleTabs[consoleTabs.length - 1];
      if (!next) return;
      event.preventDefault();
      selectConsoleTab(next.dataset.consoleTab, { focus: true });
    });
  }
  elements.consoleAgentContextMode.addEventListener("click", toggleConsoleContextFreeze);
  elements.consoleObjectContextMode.addEventListener("click", toggleConsoleContextFreeze);

  elements.consoleMinimize.addEventListener("click", () => {
    setConsoleMinimized(!state.consoleMinimized);
    if (state.consoleMinimized) closeCommandSuggestions();
  });
  elements.worldCommandForm.addEventListener("submit", submitWorldCommand);
  elements.worldCommandInput.addEventListener("input", () => {
    renderCommandHighlight();
    scheduleCommandCompletions();
  });
  elements.worldCommandInput.addEventListener("scroll", renderCommandHighlight);
  elements.worldCommandInput.addEventListener("focus", scheduleCommandCompletions);
  elements.worldCommandInput.addEventListener("keydown", (event) => {
    if (event.key === "ArrowDown" && state.consoleSuggestions.length) {
      event.preventDefault();
      setCommandSuggestionIndex(state.consoleSuggestionIndex + 1);
      return;
    }
    if (event.key === "ArrowUp" && state.consoleSuggestions.length) {
      event.preventDefault();
      setCommandSuggestionIndex(state.consoleSuggestionIndex - 1);
      return;
    }
    if (event.key === "Tab" && state.consoleSuggestions.length) {
      event.preventDefault();
      acceptCommandSuggestion();
      return;
    }
    if (event.key === "Escape" && !elements.commandSuggestions.hidden) {
      event.preventDefault();
      event.stopPropagation();
      closeCommandSuggestions();
    }
  });

  elements.consoleResizeHandle.addEventListener("pointerdown", (event) => {
    if (event.button !== 0 || state.consoleMinimized) return;
    event.preventDefault();
    state.consoleResizeGesture = {
      id: event.pointerId,
      originY: event.clientY,
      originHeight: state.consoleHeight,
    };
    try {
      elements.consoleResizeHandle.setPointerCapture(event.pointerId);
    } catch {
      state.consoleResizeGesture = null;
    }
  });
  elements.consoleResizeHandle.addEventListener("pointermove", (event) => {
    const gesture = state.consoleResizeGesture;
    if (!gesture || gesture.id !== event.pointerId) return;
    event.preventDefault();
    setConsoleHeight(gesture.originHeight + gesture.originY - event.clientY);
  });
  const finishConsoleResize = (event) => {
    const gesture = state.consoleResizeGesture;
    if (!gesture || gesture.id !== event.pointerId) return;
    state.consoleResizeGesture = null;
    try {
      elements.consoleResizeHandle.releasePointerCapture(event.pointerId);
    } catch {
      // The browser may already have released pointer capture.
    }
  };
  elements.consoleResizeHandle.addEventListener("pointerup", finishConsoleResize);
  elements.consoleResizeHandle.addEventListener("pointercancel", finishConsoleResize);
  elements.consoleResizeHandle.addEventListener("lostpointercapture", (event) => {
    if (state.consoleResizeGesture?.id === event.pointerId) state.consoleResizeGesture = null;
  });
  elements.consoleResizeHandle.addEventListener("keydown", (event) => {
    let next = null;
    if (event.key === "ArrowUp") next = state.consoleHeight + 12;
    if (event.key === "ArrowDown") next = state.consoleHeight - 12;
    if (event.key === "Home") next = CONSOLE_MIN_HEIGHT;
    if (event.key === "End") next = consoleMaximumHeight();
    if (next === null) return;
    event.preventDefault();
    setConsoleHeight(next);
  });

  elements.sidebarResizeHandle.addEventListener("pointerdown", (event) => {
    if (event.button !== 0 || !sidebarResizeEnabled()) return;
    event.preventDefault();
    event.stopPropagation();
    closeActiveSurface({ restoreFocus: false });
    state.sidebarResizeGesture = {
      id: event.pointerId,
      originX: event.clientX,
      originWidth: effectiveSidebarWidth(),
      originPreferredWidth: state.sidebarPreferredWidth,
    };
    elements.appShell.classList.add("is-resizing-sidebar");
    document.body.classList.add("is-resizing-sidebar");
    try {
      elements.sidebarResizeHandle.setPointerCapture(event.pointerId);
    } catch {
      finishSidebarResize({ pointerID: event.pointerId });
    }
  });
  elements.sidebarResizeHandle.addEventListener("pointermove", (event) => {
    const gesture = state.sidebarResizeGesture;
    if (!gesture || gesture.id !== event.pointerId) return;
    event.preventDefault();
    setSidebarPreferredWidth(gesture.originWidth + event.clientX - gesture.originX);
  });
  elements.sidebarResizeHandle.addEventListener("pointerup", (event) => {
    finishSidebarResize({ pointerID: event.pointerId, commit: true, releaseCapture: true });
  });
  elements.sidebarResizeHandle.addEventListener("pointercancel", (event) => {
    finishSidebarResize({ pointerID: event.pointerId, commit: false, releaseCapture: false });
  });
  elements.sidebarResizeHandle.addEventListener("lostpointercapture", (event) => {
    finishSidebarResize({ pointerID: event.pointerId, commit: false, releaseCapture: false });
  });
  elements.sidebarResizeHandle.addEventListener("keydown", (event) => {
    if (!sidebarResizeEnabled()) return;
    let next = null;
    const step = event.shiftKey ? SIDEBAR_LARGE_KEYBOARD_STEP : SIDEBAR_KEYBOARD_STEP;
    if (event.key === "ArrowLeft") next = effectiveSidebarWidth() - step;
    if (event.key === "ArrowRight") next = effectiveSidebarWidth() + step;
    if (event.key === "Home") next = SIDEBAR_MIN_WIDTH;
    if (event.key === "End") next = sidebarMaximumWidth();
    if (event.key === "0") next = SIDEBAR_DEFAULT_WIDTH;
    if (next === null) return;
    event.preventDefault();
    setSidebarPreferredWidth(next, { persist: true });
  });
  window.addEventListener("blur", () => finishSidebarResize());
  window.addEventListener("keydown", (event) => {
    if (event.key !== "Escape" || !state.sidebarResizeGesture) return;
    event.preventDefault();
    event.stopImmediatePropagation();
    finishSidebarResize();
  }, true);

  document.addEventListener("pointerdown", (event) => {
    if (
      !elements.commandSuggestions.hidden
      && !elements.worldCommandForm.contains(event.target)
      && !elements.commandSuggestions.contains(event.target)
    ) closeCommandSuggestions();
    if (
      state.webCombobox
      && !state.webCombobox.root.contains(event.target)
      && !state.webCombobox.menu.contains(event.target)
    ) closeWebCombobox();
    if (
      state.webAutocomplete
      && !state.webAutocomplete.root.contains(event.target)
      && !state.webAutocomplete.menu.contains(event.target)
    ) closeWebAutocomplete();
    if (!state.activeSurface) return;
    const { trigger, panel } = state.activeSurface;
    if (!panel.contains(event.target) && !trigger.contains(event.target)) {
      if (shouldConsumeEmptyCellDismissal(state.activeSurface, event.target)) {
        cancelPendingObjectActivation();
        state.consumeNextEmptyCellActivation = true;
        window.clearTimeout(state.emptyCellDismissalClearTimer);
      }
      closeActiveSurface({ restoreFocus: false });
    }
  });

  document.addEventListener("keydown", (event) => {
    if (!elements.helpBackdrop.hidden) {
      if (event.key === "Tab") trapModalFocus(event, elements.helpDialog);
      if (event.key === "Escape") {
        event.preventDefault();
        closeHelp();
      }
      return;
    }
    if (!elements.agentAddBackdrop.hidden) {
      if (event.key === "Escape" && state.activeSurface?.panel === elements.agentChoiceMenu) {
        event.preventDefault();
        closeActiveSurface();
        return;
      }
      if (event.key === "Tab") trapModalFocus(event, elements.agentAddDialog);
      if (event.key === "Escape") {
        event.preventDefault();
        closeAgentAddDialog();
      }
      return;
    }
    if (!elements.worldCreateBackdrop.hidden) {
      if (event.key === "Tab") trapModalFocus(event, elements.worldCreateDialog);
      if (event.key === "Escape") {
        event.preventDefault();
        closeWorldCreateDialog();
      }
      return;
    }
    if (!elements.templateCreateBackdrop.hidden) {
      if (event.key === "Escape" && state.activeSurface?.panel === elements.templateCreateWorldMenu) {
        event.preventDefault();
        closeActiveSurface();
        return;
      }
      if (event.key === "Tab") trapModalFocus(event, elements.templateCreateDialog);
      if (event.key === "Escape") {
        event.preventDefault();
        closeTemplateCreateDialog();
      }
      return;
    }
    if (!elements.inspectorBackdrop.hidden && event.key === "Tab") {
      trapModalFocus(event, elements.objectInspector);
      return;
    }
    const shortcutTarget = event.target;
    const shortcutIsEditing = shortcutTarget instanceof HTMLElement
      && (
        shortcutTarget.isContentEditable
        || shortcutTarget.matches("input, textarea, select")
      );
    const shortcutKey = event.key.toLowerCase();
    const shortcutTabs = { "1": "output", "2": "agent", "3": "object" };
    if (
      !event.defaultPrevented
      && !event.repeat
      && !event.isComposing
      && !event.altKey
      && !event.ctrlKey
      && !event.metaKey
      && !shortcutIsEditing
      && !state.activeSurface
      && elements.inspectorBackdrop.hidden
    ) {
      if (event.key === "/") {
        event.preventDefault();
        openHelp();
        return;
      }
      const consoleTab = shortcutTabs[shortcutKey];
      if (consoleTab && state.webView === "world") {
        event.preventDefault();
        if (state.consoleMinimized) setConsoleMinimized(false);
        selectConsoleTab(consoleTab);
        announce(`${formatKey(consoleTab)} information selected.`);
        return;
      }
      if (
        shortcutKey === "c"
        && state.webView === "world"
        && !state.consoleMinimized
        && (state.consoleTab === "agent" || state.consoleTab === "object")
      ) {
        event.preventDefault();
        toggleConsoleContextFreeze();
        return;
      }
    }
    if (event.key === "Escape") {
      if (!elements.inspectorBackdrop.hidden) closeInspector();
      else if (state.activeSurface) closeActiveSurface();
      else if (!elements.sidebarBackdrop.hidden) {
        setSidebarCollapsed(true);
        elements.sidebarToggle.focus({ preventScroll: true });
      }
    }
  });

  for (const row of elements.appViewMenu.querySelectorAll("[data-app-view]")) {
    row.addEventListener("click", () => {
      const view = row.dataset.appView;
      closeActiveSurface({ restoreFocus: false });
      switchWebView(view);
      elements.appViewTrigger.focus();
    });
  }

  for (const row of elements.viewMenu.querySelectorAll("[data-view-action]")) {
    row.addEventListener("click", () => {
      const action = row.dataset.viewAction;
      closeActiveSurface({ restoreFocus: false });
      applyViewAction(action);
      elements.viewTrigger.focus();
    });
  }

  elements.sidebarToggle.addEventListener("click", () => {
    finishSidebarResize();
    const collapsed = elements.appShell.dataset.sidebar !== "collapsed";
    setSidebarCollapsed(collapsed);
  });

  window.matchMedia("(max-width: 760px)").addEventListener("change", (event) => {
    if (event.matches) setSidebarCollapsed(true);
    else updateMobileSidebarSurface();
  });
  elements.sidebarBackdrop?.addEventListener("click", (event) => {
    if (event.target !== elements.sidebarBackdrop) return;
    setSidebarCollapsed(true);
    elements.sidebarToggle.focus({ preventScroll: true });
  });
  updateMobileSidebarSurface();

  elements.inventoryShortcut.addEventListener("click", () => {
    void openWorldObjectIndex(elements.inventoryShortcut);
  });
  elements.settingsButton.addEventListener("click", () => {
    switchWebView("settings");
  });
  elements.helpButton.addEventListener("click", () => openHelp());
  elements.helpClose.addEventListener("click", () => closeHelp());
  elements.helpBackdrop.addEventListener("pointerdown", (event) => {
    if (event.target === elements.helpBackdrop) closeHelp();
  });
  elements.helpSearch.addEventListener("input", renderHelpResults);

  elements.humanViewButton.addEventListener("click", () => {
    const returnFocus = revealMapFromSidebar() ? null : elements.humanViewButton;
    restoreHumanViewForWorld(state.snapshot?.selectedWorldID, { returnFocus });
  });

  elements.containerBack.addEventListener("click", async () => {
    const world = state.snapshot?.selectedWorldID;
    const parent = state.snapshot?.container?.parentContainerID;
    if (!isExactID(world)) return;
    leaveFollowForManualNavigation();
    const route = isExactID(parent) && parent !== world ? { world, container: parent } : { world };
    updateRoute(route);
    const opened = await loadWorld({ route, mode: "reset-human" });
    if (opened) saveHumanView();
  });

  elements.inspectorClose.addEventListener("click", closeInspector);
  elements.inspectorBackdrop.addEventListener("pointerdown", (event) => {
    if (event.target === elements.inspectorBackdrop) closeInspector();
  });
  elements.pinObjectButton.addEventListener("click", toggleSelectedPin);
  elements.openContainerButton.addEventListener("click", openSelectedContainer);

  window.addEventListener("popstate", () => {
    const route = currentRoute();
    if (route.view !== "world") {
      switchWebView(route.view, { historyMode: null });
      return;
    }
    if (state.webView !== "world") switchWebView("world", { historyMode: null });
    stopFollowPolling();
    state.following = false;
    state.followedAgentID = null;
    const humanRoute = { world: route.world, container: route.container };
    if (route.focus) updateRoute(humanRoute, "replace");
    loadWorld({ route: humanRoute, mode: "reset-human" });
  });
  document.addEventListener("visibilitychange", () => {
    if (document.hidden) pauseLiveMap();
    else scheduleLiveMap(0);
    if (!state.following) return;
    if (document.hidden) stopFollowPolling();
    else scheduleFollowPoll(state.followGeneration, 0);
  });
  setupWorldInput();
}

function setupWorldInput() {
  elements.worldViewport.addEventListener(
    "click",
    (event) => {
      if (state.consumeNextEmptyCellActivation) {
        const targetsEmptyCell = event.target instanceof Element
          && Boolean(event.target.closest(".world-cell.is-empty"));
        state.consumeNextEmptyCellActivation = false;
        window.clearTimeout(state.emptyCellDismissalClearTimer);
        if (targetsEmptyCell) {
          event.preventDefault();
          event.stopImmediatePropagation();
          return;
        }
      }
      if (!state.suppressNextMapClick) return;
      state.suppressNextMapClick = false;
      window.clearTimeout(state.suppressClearTimer);
      event.preventDefault();
      event.stopImmediatePropagation();
    },
    true,
  );

  elements.worldViewport.addEventListener("pointerdown", (event) => {
    if (
      event.button !== 0
      || state.pointerGesture
      || event.target.closest("#cellQuickMenu")
    ) return;
    state.consumeNextEmptyCellActivation = false;
    window.clearTimeout(state.emptyCellDismissalClearTimer);
    state.suppressNextMapClick = false;
    window.clearTimeout(state.suppressClearTimer);
    state.pointerGesture = {
      id: event.pointerId,
      originX: event.clientX,
      originY: event.clientY,
      lastX: event.clientX,
      lastY: event.clientY,
      dragging: false,
      captured: false,
    };
  });

  elements.worldViewport.addEventListener("pointermove", (event) => {
    const gesture = state.pointerGesture;
    if (gesture && gesture.id === event.pointerId) {
      const distance = Math.hypot(
        event.clientX - gesture.originX,
        event.clientY - gesture.originY,
      );
      if (!gesture.dragging && distance >= DRAG_THRESHOLD_PX) {
        gesture.dragging = true;
        setConsoleHover(null);
        state.consumeNextEmptyCellActivation = false;
        window.clearTimeout(state.emptyCellDismissalClearTimer);
        cancelPendingObjectActivation();
        closeActiveSurface({ restoreFocus: false });
        leaveFollowForManualNavigation();
        try {
          elements.worldViewport.setPointerCapture(event.pointerId);
          gesture.captured = true;
        } catch {
          gesture.captured = false;
        }
        elements.worldViewport.classList.add("is-panning");
      }
      if (!gesture.dragging) return;
      event.preventDefault();
      const baseCell = Number.parseFloat(getComputedStyle(document.documentElement).getPropertyValue("--cell-size"));
      const cell = baseCell * state.zoom;
      state.cameraX -= (event.clientX - gesture.lastX) / cell;
      state.cameraY -= (event.clientY - gesture.lastY) / cell;
      gesture.lastX = event.clientX;
      gesture.lastY = event.clientY;
      renderWorld();
      return;
    }
  });

  function finishGesture(event, { cancelled = false } = {}) {
    const gesture = state.pointerGesture;
    if (!gesture || gesture.id !== event.pointerId) return;
    state.pointerGesture = null;
    elements.worldViewport.classList.remove("is-panning");
    if (gesture.captured) {
      try {
        elements.worldViewport.releasePointerCapture(event.pointerId);
      } catch {
        // The browser may already have released the pointer capture.
      }
    }
    if (gesture.dragging && !cancelled) {
      state.suppressNextMapClick = true;
      window.clearTimeout(state.suppressClearTimer);
      state.suppressClearTimer = window.setTimeout(() => {
        state.suppressNextMapClick = false;
      }, 0);
      saveHumanView();
      announce("My view moved.");
    } else if (cancelled) {
      state.consumeNextEmptyCellActivation = false;
      window.clearTimeout(state.emptyCellDismissalClearTimer);
    } else if (state.consumeNextEmptyCellActivation) {
      window.clearTimeout(state.emptyCellDismissalClearTimer);
      state.emptyCellDismissalClearTimer = window.setTimeout(() => {
        state.consumeNextEmptyCellActivation = false;
      }, 0);
    }
  }
  elements.worldViewport.addEventListener("pointerup", (event) => finishGesture(event));
  elements.worldViewport.addEventListener("pointercancel", (event) => {
    finishGesture(event, { cancelled: true });
  });
  elements.worldViewport.addEventListener("lostpointercapture", (event) => {
    const gesture = state.pointerGesture;
    if (!gesture || gesture.id !== event.pointerId) return;
    if (gesture.dragging) saveHumanView();
    state.pointerGesture = null;
    state.consumeNextEmptyCellActivation = false;
    window.clearTimeout(state.emptyCellDismissalClearTimer);
    state.suppressNextMapClick = false;
    elements.worldViewport.classList.remove("is-panning");
  });
  elements.worldViewport.addEventListener(
    "wheel",
    (event) => {
      event.preventDefault();
      leaveFollowForManualNavigation();
      setZoom(state.zoom + (event.deltaY < 0 ? 0.1 : -0.1), { manual: false });
      saveHumanView();
    },
    { passive: false },
  );

  elements.worldViewport.addEventListener("keydown", (event) => {
    const movements = {
      ArrowLeft: [-1, 0],
      ArrowRight: [1, 0],
      ArrowUp: [0, -1],
      ArrowDown: [0, 1],
    };
    if (movements[event.key]) {
      event.preventDefault();
      leaveFollowForManualNavigation();
      state.keyboardCell.x += movements[event.key][0];
      state.keyboardCell.y += movements[event.key][1];
      state.cameraX = state.keyboardCell.x;
      state.cameraY = state.keyboardCell.y;
      renderWorld();
      setConsoleHover(state.keyboardCell);
      saveHumanView();
      return;
    }
    if (event.key === "+" || event.key === "=") {
      event.preventDefault();
      setZoom(state.zoom + 0.15);
    }
    if (event.key === "-") {
      event.preventDefault();
      setZoom(state.zoom - 0.15);
    }
    if (event.key === "0") {
      event.preventDefault();
      applyViewAction("recenter");
    }
    if (event.key === "Enter" || event.key === " ") {
      event.preventDefault();
      const coordinate = state.keyboardCell;
      setConsoleHover(coordinate);
      const occupants = occupantsAt(coordinate);
      const trigger = Array.from(elements.entityLayer.querySelectorAll(".world-cell")).find(
        (cell) => cell.dataset.x === String(coordinate.x) && cell.dataset.y === String(coordinate.y),
      );
      if (trigger) openCellQuickMenu(coordinate, occupants, trigger);
    }
  });

  const observer = new ResizeObserver(() => {
    setConsoleHeight(state.consoleHeight);
    updateSidebarResizeHandle();
    renderWorld();
  });
  observer.observe(elements.worldViewport);
  const sidebarObserver = new ResizeObserver(updateSidebarResizeHandle);
  sidebarObserver.observe(elements.appShell);
}

async function start() {
  if (window.location.hash) {
    // Normalize bookmarks from the retired fragment handoff contract without
    // reading, retaining, or exposing the fragment value.
    window.history.replaceState({}, "", `${window.location.pathname}${window.location.search}`);
  }
  restoreSidebarWidth();
  if (isCompactSidebarViewport()) setSidebarCollapsed(true);
  setConsoleHeight(CONSOLE_DEFAULT_HEIGHT);
  setConsoleMinimized(false);
  selectConsoleTab("output");
  renderCommandHighlight();
  renderConsoleContext();
  setWorldCommandAvailability(false);
  setupInteractions();
  renderGlobalWebState();
  const initial = currentRoute();
  try {
    const capabilitiesPromise = loadCapabilities({ preserveSelection: false });
    // Management views are direct product projections.  They do not depend
    // on a successful spatial World projection during startup; wait for the
    // shared capability catalog, then let the selected domain load itself.
    if (initial.view !== "world") {
      await capabilitiesPromise;
      updateRoute(initial, "replace");
      switchWebView(initial.view, { historyMode: null });
      return;
    }
    const humanRoute = { world: initial.world, container: initial.container };
    if (initial.focus && initial.view === "world") updateRoute(humanRoute, "replace");
    if (!initial.container && isExactID(initial.world) && storedHumanView(initial.world)) {
      await restoreHumanViewForWorld(initial.world, { historyMode: "replace" });
    } else {
      await loadWorld({ route: humanRoute, mode: "initial-human" });
    }
    await capabilitiesPromise;
    // A user can leave the map while the initial projection is in flight.
    // Only the active view owns the URL and focus after that point.
    if (state.webView !== "world") return;
    rememberWorldRoute();
    if (initial.view === "world") {
      switchWebView("world", { historyMode: null });
    } else {
      updateRoute(initial, "replace");
      switchWebView(initial.view, { historyMode: null });
    }
  } catch (error) {
    if (initial.view !== "world") {
      if (error?.code === "hostOffline" || isNetworkWebError(error)) {
        markHostOffline(error.requestID);
      }
      updateRoute(initial, "replace");
      switchWebView(initial.view, { historyMode: null });
      return;
    }
    if (error?.code === "hostOffline") {
      markHostOffline(error.requestID);
      if (state.webView === "world") renderUnavailable("The local mikrokhoros host is not running.");
      else renderDomainView();
    } else if (error?.code === RESPONSE_INVALID_ERROR_CODE || error?.publicCode === "contract_mismatch") {
      if (state.webView === "world") renderUnavailable(RESPONSE_INVALID_MESSAGE, error);
      else renderDomainView();
    } else {
      markHostOffline(error?.requestID);
      if (state.webView === "world") renderUnavailable("The local mikrokhoros host could not be reached. Retry after restarting khoros web.");
      else renderDomainView();
    }
  }
}

/*
 * mikrokhoros Web projections
 *
 * The World is intentionally the only spatial surface. These projections make
 * the desktop product legible as a set of human domains; capabilities remain a
 * bounded transport behind named controls and the Help reference.
 */

const DOMAIN_ENDPOINTS = Object.freeze({
  agentManager: "/api/v1/agents",
  inventory: "/api/v1/inventory",
  templates: "/api/v1/templates",
  settings: "/api/v1/settings",
});

const NATIVE_ACTION_LABELS = Object.freeze({
  agentCreate: "New agent",
  agentAdd: "Place in World",
  agentRemove: "Remove from World",
  agentConfigure: "Configure agent",
  agentProfileSet: "Edit profile",
  agentProfileClear: "Clear profile",
  agentRetry: "Retry unread notification",
  agentShell: "Open action session",
  inventoryCreate: "New source",
  inventoryConfigure: "Configure source",
  inventorySecretSet: "Set credential",
  inventorySecretClear: "Clear credential",
  inventoryCapabilityList: "Review capabilities",
  inventoryCapabilityGrant: "Grant capability",
  inventoryCapabilityRevoke: "Revoke capability",
  inventoryFork: "Duplicate to World",
  inventoryDeploy: "Install in World",
  inventoryCopiesDelete: "Delete object",
  inventoryListenList: "Listeners",
  inventoryReportsList: "Notifications",
  worldNotificationsFollow: "Follow notifications",
  inventoryRestockList: "Restocking",
  inventoryRestockCreate: "New restock rule",
  inventoryInstall: "Add object source",
  inventoryMove: "Move source",
  inventoryDelete: "Remove source",
  inventoryActionRun: "Run object action",
  inventoryViewShow: "Open object view",
  worldObjectActionRun: "Run object action",
  worldObjectViewShow: "Open object view",
  worldObjectMove: "Move object",
  worldTemplateStatus: "Check status in World",
  worldTemplateApply: "Apply to World",
  worldTemplateCreate: "Create template",
  worldCreate: "Create World",
  initialize: "Initialize product",
  status: "Product status",
  configShow: "Configuration summary",
  configKeys: "Configuration keys",
  configGet: "Read setting",
  configPath: "Configuration selection",
  configSet: "Edit setting",
  configReset: "Reset setting",
  configValidate: "Validate settings",
  adapters: "AI adapters",
  web: "Local host",
});

const NATIVE_ACTION_CANDIDATES = Object.freeze({
  newAgent: ["agentCreate"],
  configureAgent: ["agentConfigure"],
  profileAgent: ["agentProfileSet"],
  clearAgentProfile: ["agentProfileClear"],
  retryAgent: ["agentRetry"],
  agentSession: ["agentShell"],
  removeAgent: ["agentRemove"],
  newSource: ["inventoryInstall"],
  configureSource: ["inventoryConfigure"],
  credentialSource: ["inventorySecretSet"],
  clearCredentialSource: ["inventorySecretClear"],
  listCapabilities: ["inventoryCapabilityList"],
  grantCapability: ["inventoryCapabilityGrant"],
  revokeCapability: ["inventoryCapabilityRevoke"],
  forkSource: ["inventoryFork"],
  deploySource: ["inventoryDeploy"],
  deleteWorldObject: ["inventoryCopiesDelete"],
  listenersSource: ["inventoryListenList"],
  reportsSource: ["inventoryReportsList"],
  followReportsSource: ["worldNotificationsFollow"],
  restockSource: ["inventoryRestockList"],
  createRestockSource: ["inventoryRestockCreate"],
  moveSource: ["inventoryMove"],
  removeSource: ["inventoryDelete"],
  objectAction: ["inventoryActionRun"],
  objectView: ["inventoryViewShow"],
  worldObjectAction: ["worldObjectActionRun"],
  worldObjectView: ["worldObjectViewShow"],
  worldObjectMove: ["worldObjectMove"],
  templateStatus: ["worldTemplateStatus"],
  templateApply: ["worldTemplateApply"],
  templateCreate: ["worldTemplateCreate"],
  createWorld: ["worldCreate"],
  initializeProduct: ["initialize"],
  productStatus: ["status"],
  showConfiguration: ["configShow"],
  configurationKeys: ["configKeys"],
  readSetting: ["configGet"],
  configurationSelection: ["configPath"],
  editSetting: ["configSet"],
  resetSetting: ["configReset"],
  validateSettings: ["configValidate"],
  adapters: ["adapters"],
  hostStatus: ["web"],
});

// WebAssetStore deliberately serves a small vetted Phosphor subset. Native
// surfaces use semantic aliases rather than requesting an asset outside it.
const WEB_ICON_ALIAS = Object.freeze({
  "folder": "archive",
  "folder-plus": "plus",
  "pulse": "circle-notch",
  "users": "user-plus",
  "terminal-window": "arrow-square-out",
  "sparkle": "circle-notch",
  "warning-circle": "info",
  "key": "shield",
  "sliders-horizontal": "dots-three",
  "identification-card": "user-plus",
  "arrow-right": "arrow-square-out",
  "play": "arrow-square-out",
  "check-circle": "check",
  "stethoscope": "info",
  "pencil-simple": "dots-three",
  "trash": "x",
});

function icon(path, className = "menu-icon", alt = "") {
  const image = document.createElement("img");
  image.className = className;
  image.src = `/icons/phosphor/${WEB_ICON_ALIAS[path] || path}.svg`;
  image.alt = alt;
  return image;
}

function nativeState() {
  if (!state.domainSnapshots) state.domainSnapshots = new Map();
  if (!state.domainSelections) state.domainSelections = {};
  if (!state.domainStatuses) state.domainStatuses = new Map();
  if (!state.domainRequests) state.domainRequests = new Map();
  if (!state.domainGenerations) state.domainGenerations = new Map();
  if (!Object.prototype.hasOwnProperty.call(state, "actionReturnFocus")) state.actionReturnFocus = null;
  if (!Object.prototype.hasOwnProperty.call(state, "activeActionLabel")) state.activeActionLabel = null;
  return state;
}

function domainStatusFor(view) {
  const runtime = nativeState();
  return runtime.domainStatuses.get(view) || {
    generation: 0,
    loading: false,
    stale: false,
    snapshot: null,
    availability: { state: "ready", issues: [] },
    error: null,
    requestID: null,
    lastSuccessfulAt: null,
  };
}

function boundedRouteValue(value) {
  if (typeof value !== "string") return null;
  const trimmed = value.trim();
  return trimmed && trimmed.length <= 256 ? trimmed : null;
}

function currentRoute() {
  const parameters = new URLSearchParams(window.location.search);
  const requestedView = parameters.get("view");
  let needsCanonicalRoute = false;
  if (requestedView === "packages" || parameters.has("package") || parameters.has("version")) {
    // Packages was an intermediate implementation view.  Keep old bookmarks
    // useful, but make Inventory the only canonical human destination and
    // remove package selectors from the public URL.
    if (requestedView === "packages") parameters.set("view", "inventory");
    parameters.delete("package");
    parameters.delete("version");
    needsCanonicalRoute = true;
  }
  if (parameters.has("folder")) {
    // Folders belonged to the old Inventory navigation. The canonical
    // surface selects General or a World, so do not preserve a folder route
    // that can no longer be rendered or acted upon.
    parameters.delete("folder");
    needsCanonicalRoute = true;
  }
  if (needsCanonicalRoute) {
    const query = parameters.toString();
    window.history.replaceState({}, "", query ? `/?${query}` : "/");
  }
  const world = parameters.get("world");
  const container = parameters.get("container");
  const focus = parameters.get("focus");
  return {
    view: ROUTABLE_WEB_VIEWS.includes(parameters.get("view")) ? parameters.get("view") : "world",
    world: isExactID(world) ? world : null,
    container: isExactID(container) ? container : null,
    focus: isExactID(focus) ? focus : null,
    agent: boundedRouteValue(parameters.get("agent")),
    source: boundedRouteValue(parameters.get("source")),
    inventoryGroup: boundedRouteValue(parameters.get("inventoryGroup")),
    template: boundedRouteValue(parameters.get("template")),
    setting: boundedRouteValue(parameters.get("setting")),
  };
}

function updateRoute(next, mode = "push") {
  const parameters = new URLSearchParams();
  if (ROUTABLE_WEB_VIEWS.includes(next.view) && next.view !== "world") parameters.set("view", next.view);
  if (isExactID(next.world)) parameters.set("world", next.world);
  if (isExactID(next.container)) parameters.set("container", next.container);
  if (isExactID(next.focus)) parameters.set("focus", next.focus);
  for (const key of ["agent", "source", "inventoryGroup", "template", "setting"]) {
    const value = boundedRouteValue(next[key]);
    if (value) parameters.set(key, value);
  }
  const query = parameters.toString();
  const url = query ? `/?${query}` : "/";
  const method = mode === "replace" ? "replaceState" : "pushState";
  window.history[method]({}, "", url);
}

function setDomainRoute(selection, { mode = "push" } = {}) {
  const route = currentRoute();
  const next = { view: state.webView };
  Object.assign(next, route, selection);
  for (const key of ["agent", "source", "inventoryGroup", "template", "setting"]) {
    if (!(key in selection) && !(key in route)) next[key] = null;
  }
  updateRoute(next, mode);
}

function domainSelectionFromRoute(view, snapshot) {
  const route = currentRoute();
  const known = state.domainSelections?.[view] || {};
  if (view === "agentManager") {
    const agents = Array.isArray(snapshot?.agents) ? snapshot.agents : [];
    const id = route.agent || known.agent || agents[0]?.id || null;
    return { agent: agents.some((agent) => agent.id === id) ? id : agents[0]?.id || null };
  }
  if (view === "inventory") {
    const sources = Array.isArray(snapshot?.sources) ? snapshot.sources : [];
    const source = route.source || known.source;
    if (sources.some((item) => item.id === source)) {
      const selectedSource = sources.find((item) => item.id === source);
      return {
        source,
        group: inventorySourceGroupID(selectedSource),
      };
    }
    const groups = inventoryGroups(snapshot);
    const requestedGroup = route.inventoryGroup || known.group;
    const group = groups.find((item) => item.id === requestedGroup) || groups[0] || null;
    return { source: null, group: group?.id || "general" };
  }
  if (view === "templates") {
    const templates = Array.isArray(snapshot?.templates) ? snapshot.templates : [];
    const key = route.template || known.templateKey;
    const selected = templates.find((item) => templateSelectionKey(item) === key
      || `${item.id}@${item.version}` === key
      || item.id === key) || templates[0] || null;
    return { templateKey: selected ? templateSelectionKey(selected) : null };
  }
  if (view === "settings") {
    const groups = settingsSections(snapshot);
    const id = route.setting || known.setting || groups[0]?.id || null;
    return { setting: groups.some((group) => group.id === id) ? id : groups[0]?.id || null };
  }
  return {};
}

function domainSnapshotFor(view = state.webView) {
  return nativeState().domainSnapshots.get(view) || null;
}

function workspaceDetailScrollKey(view = state.webView) {
  const selection = nativeState().domainSelections[view] || {};
  if (view === "agentManager") return selection.agent || "none";
  if (view === "inventory") return selection.source ? `source:${selection.source}` : `group:${selection.group || "general"}`;
  if (view === "templates") return selection.templateKey || "none";
  if (view === "settings") return selection.setting || "none";
  return "root";
}

function workspaceScrollKey(view = state.webView) {
  return `${view}:${workspaceDetailScrollKey(view)}`;
}

function rememberWorkspaceScroll(view = state.webView, key = state.activeWorkspaceScrollKey) {
  if (view === "world" || !key || !elements.workspaceScrollRegion) return;
  state.workspaceScrollPositions.set(
    key,
    Math.max(0, elements.workspaceScrollRegion.scrollTop),
  );
  state.domainSidebarScrollPositions.set(
    view,
    Math.max(0, elements.domainSidebarContent.scrollTop),
  );
}

function restoreWorkspaceScroll(view = state.webView, key = workspaceScrollKey(view)) {
  if (view === "world") return;
  const workspacePosition = state.workspaceScrollPositions.get(key) || 0;
  const sidebarPosition = state.domainSidebarScrollPositions.get(view) || 0;
  window.requestAnimationFrame(() => {
    if (state.webView !== view || state.activeWorkspaceScrollKey !== key) return;
    elements.workspaceScrollRegion.scrollTop = workspacePosition;
    elements.domainSidebarContent.scrollTop = sidebarPosition;
  });
}

const catalogValidators = { isExactID, isVisualIdentity, strictWebObject, strictWebString };

function catalogFocus(view) {
  const route = currentRoute();
  const selection = state.domainSelections[view];
  if (view === "templates") return route.template || selection?.templateKey;
  const id = view === "inventory" ? route.source || selection?.source : route.agent || selection?.agent;
  return isExactID(id) ? id : null;
}

function setPageSelection(view, snapshot) {
  let selection = {};
  if (view === "agentManager") selection = { agent: snapshot.agents[0]?.id || null };
  if (view === "templates") selection = { templateKey: templateSelectionKey(snapshot.templates[0]) || null };
  if (view === "inventory") {
    selection = { source: null, group: snapshot.sources.length ? inventorySourceGroupID(snapshot.sources[0]) : "general" };
  }
  state.domainSelections[view] = selection;
  updateRoute({
    view,
    agent: selection.agent,
    template: selection.templateKey,
    source: selection.source,
    inventoryGroup: selection.group,
  }, "replace");
}

function searchCatalog() {
  const view = state.webView;
  const page = domainSnapshotFor(view)?.page;
  window.clearTimeout(state.catalogSearchTimer);
  if (!page || view === "settings" || (page.total <= page.limit && !domainStatusFor(view).query)) {
    renderDomainView();
    return;
  }
  // Invalidate before the debounce window so the previous query cannot win.
  cancelDomainRequests();
  state.catalogSearchTimer = window.setTimeout(() => {
    if (view === state.webView) void loadDomainSnapshot(view, { quiet: true, offset: 0 });
  }, 160);
}

function catalogPager(page, label, onPage, { busy = false } = {}) {
  if (!page || (!page.offset && page.nextOffset == null)) return null;
  const nav = node("nav", "catalog-pager");
  nav.setAttribute("aria-label", label);
  const from = page.offset + 1;
  const to = Math.min(page.total, page.offset + page.limit);
  const range = node("span", "catalog-range", `${from}–${to} of ${page.total}`);
  range.setAttribute("aria-live", "polite");
  const control = (text, offset) => {
    const button = node("button", "catalog-page-button");
    button.type = "button";
    button.setAttribute("aria-label", `${text} ${label.toLowerCase()}`);
    button.title = button.getAttribute("aria-label");
    button.append(icon("arrow-left", "control-icon"));
    markWebAction(button);
    button.disabled = busy || offset == null || !webActionsAllowed();
    button.addEventListener("click", () => {
      if (button.disabled || offset == null || !guardWebAction()) return;
      void onPage(offset);
    });
    return button;
  };
  nav.append(control("Previous", page.previousOffset), range, control("Next", page.nextOffset));
  return nav;
}

function appendMenuPager(menu, page, label, onPage) {
  const pager = catalogPager(page, label, onPage);
  if (!pager) return;
  pager.setAttribute("role", "group");
  for (const button of pager.querySelectorAll("button")) button.setAttribute("role", "menuitem");
  menu.append(pager);
}

function focusChoicePage(menu) {
  if (menu.hidden || state.activeSurface?.panel !== menu) return;
  menu.scrollTop = 0;
  menuItems(menu)[0]?.focus({ preventScroll: true });
}

function appendPartsPager(section, view, record, focus) {
  const pager = catalogPager(record.partPage, "Objects", async (partOffset) => {
    const snapshot = await loadDomainSnapshot(view, { quiet: true, focus, partOffset });
    if (snapshot && state.webView === view) {
      elements.workspaceContent.querySelector(".catalog-pager button:enabled")?.focus({ preventScroll: true });
    }
  }, { busy: domainStatusFor(view).loading });
  if (pager) section.append(pager);
}

async function loadDomainSnapshot(view = state.webView, { quiet = false, offset, focus, partOffset } = {}) {
  if (!DOMAIN_ENDPOINTS[view]) return null;
  const runtime = nativeState();
  if (state.webLifecycle === WEB_LIFECYCLE_STATES.hostOffline) {
    const previousSnapshot = runtime.domainSnapshots.get(view) || null;
    const requestID = boundedRequestID(state.webLifecycleRequestID);
    const error = webClientError(
      "hostOffline",
      "The local mikrokhoros host is not running. Restart khoros web, then reopen the newest complete launch link or retry this connection.",
      { requestID },
    );
    runtime.domainStatuses.set(view, {
      ...domainStatusFor(view),
      loading: false,
      stale: Boolean(previousSnapshot),
      snapshot: previousSnapshot,
      error,
      requestID,
    });
    if (state.webView === view) renderDomainView();
    return null;
  }
  const request = startCatalogRequest(runtime, view);
  const previous = domainStatusFor(view);
  const generation = request.generation;
  const active = view === state.webView && view !== "settings";
  const query = active ? elements.domainSearch.value.trim() : "";
  const identity = focus || (active && offset === undefined ? catalogFocus(view) : null);
  const path = catalogURL(DOMAIN_ENDPOINTS[view], {
    offset: offset ?? (active && !identity && query === previous.query ? previous.snapshot?.page?.offset : undefined),
    focus: identity, partOffset, query,
  });
  runtime.domainStatuses.set(view, {
    ...previous,
    generation,
    loading: true,
    stale: Boolean(runtime.domainSnapshots.get(view)),
    snapshot: runtime.domainSnapshots.get(view) || null,
    availability: runtime.domainSnapshots.get(view)?.availability || previous.availability,
    error: null,
    requestID: null,
  });
  if (state.webView === view) renderDomainView();
  try {
    const snapshot = normalizedDomainSnapshot(
      view,
      await requestJSON(path, { signal: request.signal }),
      catalogValidators,
    );
    if (!request.current()) return null;
    runtime.domainSnapshots.set(view, snapshot);
    if (offset !== undefined && state.webView === view) setPageSelection(view, snapshot);
    else runtime.domainSelections[view] = domainSelectionFromRoute(view, snapshot);
    runtime.domainStatuses.set(view, {
      ...domainStatusFor(view),
      generation,
      loading: false,
      stale: false,
      query,
      snapshot,
      availability: snapshot.availability,
      error: null,
      requestID: null,
      lastSuccessfulAt: Date.now(),
    });
    if (state.webView === view) {
      renderDomainView();
      if (!quiet) announce(`${WEB_VIEW_META[view].label} refreshed.`);
    }
    return snapshot;
  } catch (error) {
    if (error?.name === "AbortError") return null;
    if (
      !error?.code
      && typeof error?.message === "string"
      && error.message.startsWith("mikrokhoros Web returned")
    ) {
      error = responseInvalidError(error.requestID);
    }
    if (request.current()) {
      runtime.domainStatuses.set(view, {
        ...domainStatusFor(view),
        generation,
        loading: false,
        stale: Boolean(runtime.domainSnapshots.get(view)),
        snapshot: runtime.domainSnapshots.get(view) || null,
        availability: runtime.domainSnapshots.get(view)?.availability || domainStatusFor(view).availability,
        error,
        requestID: error?.requestID || null,
      });
      if (state.webView === view) renderDomainView();
    }
    return null;
  } finally {
    request.finish();
  }
}

function clearNode(target) {
  target?.replaceChildren();
  return target;
}

function domainIconMark(visual, className = "domain-identity-symbol") {
  const mark = node("span", className);
  applySymbol(mark, visual || { shapeIndex: 0, colorIndex: 0 });
  mark.setAttribute("aria-hidden", "true");
  return mark;
}

function compactDate(value) {
  if (typeof value !== "string") return "";
  const date = new Date(value);
  if (!Number.isFinite(date.valueOf())) return "";
  return new Intl.DateTimeFormat(undefined, { month: "short", day: "numeric", year: "numeric" }).format(date);
}

function domainButton(label, iconName, onClick, { selected = false, muted = false, title = "" } = {}) {
  const button = node("button", "domain-entity-row");
  button.type = "button";
  markWebAction(button);
  button.classList.toggle("is-selected", selected);
  if (selected) button.setAttribute("aria-current", "page");
  button.classList.toggle("is-muted", muted);
  if (title) button.title = title;
  if (iconName) button.append(icon(iconName, "domain-row-icon"));
  button.append(node("span", "domain-row-label", label));
  button.addEventListener("click", onClick);
  return button;
}

function sectionHeading(text) {
  return node("h2", "domain-sidebar-heading", text);
}

function noContent(title, copy, iconName = "sparkle", { state: stateKind = "empty" } = {}) {
  const semanticState = ["loading", "error", "empty"].includes(stateKind)
    ? stateKind
    : "empty";
  const empty = node("section", `native-empty-state native-state-${semanticState} is-${semanticState}`);
  empty.dataset.state = semanticState;
  empty.tabIndex = -1;
  empty.append(icon(iconName, "native-empty-icon"), node("h2", "", title), node("p", "", copy));
  return empty;
}

function contentSection(title, children, { className = "" } = {}) {
  const section = node("section", `native-detail-section ${className}`.trim());
  section.append(node("h2", "native-section-title", title));
  for (const child of Array.isArray(children) ? children : [children]) if (child) section.append(child);
  return section;
}

function valueLine(label, value, { mono = false, quiet = false } = {}) {
  const line = node("div", "native-value-line");
  line.append(node("dt", "", label));
  line.append(node("dd", `${mono ? "is-mono " : ""}${quiet ? "is-quiet" : ""}`.trim(), value || "—"));
  return line;
}

function identifierList(values, { empty = "None", label = "identifier" } = {}) {
  const list = node("div", "native-identifier-list");
  const identifiers = Array.isArray(values) ? values.map(String).filter(Boolean) : [];
  if (!identifiers.length) {
    list.append(node("span", "native-identifier-empty", empty));
    return list;
  }
  for (const value of identifiers) {
    const code = node("code", "native-identifier", value);
    code.title = `${label}: ${value}`;
    list.append(code);
  }
  return list;
}

function exactMetadataGrid(entries) {
  const grid = node("div", "native-exact-metadata-grid");
  for (const [label, values, options = {}] of entries.filter(Boolean)) {
    const item = node("section", "native-exact-metadata-item");
    item.append(node("h3", "", label));
    item.append(identifierList(values, options));
    grid.append(item);
  }
  return grid;
}

function sourceForkProvenance(source) {
  const value = source?.forkProvenance || source?.fork || source?.forkSource || null;
  if (!value || typeof value !== "object") return null;
  return {
    parentSourceID: value.parentSourceID || value.parentID || value.sourceID || null,
    parentRevision: value.parentRevision ?? value.revision ?? null,
    forkedAt: value.forkedAt || value.createdAt || value.timestamp || null,
  };
}

function sourceWorldActionPrefill(source) {
  const prefill = { sourceID: source.id };
  if (isExactID(source?.worldBindingID)) {
    prefill.worldID = source.worldBindingID;
    prefill.world = source.worldBindingID;
  }
  return prefill;
}

function inventorySourceWorldID(source) {
  if (!source || typeof source !== "object") return null;
  const worldID = source.worldID || source.worldBindingID;
  return isExactID(worldID) ? worldID : null;
}

function inventorySourceGroupID(source) {
  const worldID = inventorySourceWorldID(source);
  if (worldID) return `world:${worldID}`;
  // A malformed/degraded world-bound row must never leak into General. Keep
  // it in a bounded diagnostic group until the host can provide its binding.
  if (String(source?.scope || "").toLocaleLowerCase() === "world") return "world:unknown";
  return "general";
}

function inventoryGroups(snapshot) {
  const sources = Array.isArray(snapshot?.sources) ? snapshot.sources : [];
  const groups = new Map();
  groups.set("general", { id: "general", name: "General", sources: [] });
  const worldRows = Array.isArray(snapshot?.worlds) ? snapshot.worlds : [];
  for (const world of worldRows) {
    if (!isExactID(world?.id)) continue;
    groups.set(`world:${world.id}`, {
      id: `world:${world.id}`,
      name: world.name || world.id,
      worldID: world.id,
      sources: [],
    });
  }
  for (const source of sources) {
    const groupID = inventorySourceGroupID(source);
    if (!groups.has(groupID)) {
      const worldID = inventorySourceWorldID(source);
      groups.set(groupID, {
        id: groupID,
        name: worldID || "World",
        worldID,
        sources: [],
      });
    }
    groups.get(groupID).sources.push(source);
  }
  return Array.from(groups.values());
}

function nativeActionButton(label, iconName, candidates, prefill = {}, { primary = false, worldLock = null } = {}) {
  const button = node("button", primary ? "native-button native-button-primary glass-control" : "native-button");
  button.type = "button";
  markWebAction(button);
  if (iconName) button.append(icon(iconName, "control-icon"));
  button.append(node("span", "", label));
  button.addEventListener("click", () => openContextAction(candidates, {
    label,
    prefill,
    trigger: button,
    worldLock,
  }));
  return button;
}

function inventoryScopeMoveButton(source) {
  const button = node("button", "native-button");
  button.type = "button";
  markWebAction(button);
  button.append(icon("arrow-square-out", "control-icon"), node("span", "", "Move"));
  button.addEventListener("click", () => openInventoryScopeMoveDialog(source, button));
  return button;
}

function filterDomainItems(items, fields) {
  const query = String(elements.domainSearch?.value || "").trim().toLocaleLowerCase();
  if (!query) return items;
  return items.filter((item) => fields.map((field) => String(item?.[field] || "")).join(" ").toLocaleLowerCase().includes(query));
}

function agentManagerFilterState() {
  const runtime = nativeState();
  if (!runtime.agentManagerFilters) {
    runtime.agentManagerFilters = { assignment: "all", presence: "all" };
  }
  return runtime.agentManagerFilters;
}

function isAssignedAgent(agent) {
  return isExactID(agent?.worldAssignment?.worldID);
}

function isActiveAgent(agent) {
  return agent?.activePresence?.isActive === true;
}

function agentManagerProjectionAgents(agents) {
  const filters = agentManagerFilterState();
  return filterDomainItems(agents, ["name", "id"]).filter((agent) => {
    if (filters.assignment === "assigned" && !isAssignedAgent(agent)) return false;
    if (filters.assignment === "unassigned" && isAssignedAgent(agent)) return false;
    if (filters.presence === "active" && !isActiveAgent(agent)) return false;
    if (filters.presence === "inactive" && isActiveAgent(agent)) return false;
    return true;
  });
}

function compactProjectionFilterControl({ label, value, options, onChange }) {
  const anchor = node("div", "agent-filter-anchor");
  const trigger = node("button", "native-button");
  trigger.type = "button";
  markWebAction(trigger);
  trigger.setAttribute("aria-haspopup", "menu");
  trigger.setAttribute("aria-expanded", "false");
  trigger.setAttribute("aria-label", `${label}: ${value}`);
  trigger.append(node("span", "ellipsis", `${label}: ${value}`), icon("caret-down", "control-icon"));
  const menu = node("div", "floating-menu agent-filter-menu");
  menu.hidden = true;
  menu.setAttribute("role", "menu");
  menu.setAttribute("aria-label", `${label} filter`);
  for (const option of options) {
    const row = node("button", "menu-row menu-row-text-only");
    row.type = "button";
    markWebAction(row);
    row.setAttribute("role", "menuitemradio");
    const selected = option.value === value;
    row.setAttribute("aria-checked", selected ? "true" : "false");
    row.append(node("span", "row-title", option.label), icon("check", "menu-check", "Selected"));
    row.querySelector(".menu-check").hidden = !selected;
    row.addEventListener("click", () => {
      closeActiveSurface({ restoreFocus: false });
      onChange(option.value);
    });
    menu.append(row);
  }
  trigger.addEventListener("click", () => openSurface(trigger, menu));
  menu.addEventListener("keydown", menuKeyboard);
  anchor.append(trigger, menu);
  return anchor;
}

function settingsSections(snapshot) {
  const groups = new Map((snapshot?.groups || []).map((group) => [group.id, group]));
  const terminalSettings = [
    ...(groups.get("console")?.settings || []),
    ...(groups.get("presentation")?.settings || []),
  ];
  return [
    { id: "product", label: "Product", settings: [] },
    { id: "agents", label: "Agent defaults", settings: groups.get("agents")?.settings || [] },
    { id: "runtime", label: "Runtime limits", settings: groups.get("runtime")?.settings || [] },
    { id: "adapters", label: "AI adapters", settings: [] },
    { id: "terminal", label: "Terminal", settings: terminalSettings },
    { id: "advanced", label: "Advanced", settings: [] },
  ];
}

function renderDomainSidebar(view, snapshot) {
  clearNode(elements.domainSidebarContent);
  clearNode(elements.domainSidebarAction);
  const selected = nativeState().domainSelections[view] || {};
  if (!snapshot) return;
  const pager = catalogPager(snapshot.page, WEB_VIEW_META[view].label, async (offset) => {
    const updated = await loadDomainSnapshot(view, { offset, quiet: true });
    if (!updated || view !== state.webView) return;
    elements.domainSidebarContent.scrollTop = 0;
    elements.domainSidebarContent.querySelector(".catalog-pager button:enabled")?.focus({ preventScroll: true });
  }, { busy: domainStatusFor(view).loading });
  if (pager) elements.domainSidebarContent.append(pager);
  if (view === "agentManager") {
    const filters = agentManagerFilterState();
    const filterControls = node("div", "domain-sidebar-action-stack");
    filterControls.append(
      compactProjectionFilterControl({
        label: "Assignment",
        value: {
          all: "All",
          assigned: "Assigned",
          unassigned: "Unassigned",
        }[filters.assignment] || "All",
        options: [
          { value: "all", label: "All" },
          { value: "assigned", label: "Assigned" },
          { value: "unassigned", label: "Unassigned" },
        ],
        onChange: (assignment) => {
          filters.assignment = assignment;
          renderDomainSidebar("agentManager", snapshot);
        },
      }),
      compactProjectionFilterControl({
        label: "State",
        value: {
          all: "All states",
          active: "Active",
          inactive: "Inactive",
        }[filters.presence] || "All states",
        options: [
          { value: "all", label: "All states" },
          { value: "active", label: "Active" },
          { value: "inactive", label: "Inactive" },
        ],
        onChange: (presence) => {
          filters.presence = presence;
          renderDomainSidebar("agentManager", snapshot);
        },
      }),
    );
    elements.domainSidebarContent.append(filterControls);
    const agents = agentManagerProjectionAgents(snapshot.agents);
    elements.domainSidebarContent.append(sectionHeading("Agents"));
    const list = node("div", "domain-entity-list");
    for (const agent of agents) {
      const row = node("button", "domain-entity-row agent-domain-row");
      row.type = "button";
      row.classList.toggle("is-selected", selected.agent === agent.id);
      if (selected.agent === agent.id) row.setAttribute("aria-current", "page");
      row.append(domainIconMark(agent.visual), node("span", "domain-row-label", agent.name));
      if (agent.activePresence?.isActive) row.append(node("span", "domain-presence", "Active"));
      const unreadCount = Number(agent.notifications?.unreadCount ?? agent.activePresence?.notifications?.unreadCount ?? 0);
      if (Number.isFinite(unreadCount) && unreadCount > 0) {
        row.append(node("span", "domain-unread-count", `${Math.trunc(unreadCount)} unread`));
      }
      row.addEventListener("click", () => selectDomainEntity("agentManager", { agent: agent.id }));
      list.append(row);
    }
    if (!agents.length) list.append(node("p", "domain-sidebar-empty", snapshot.count ? "No matching agents on this page." : "No agents yet."));
    elements.domainSidebarContent.append(list);
    elements.domainSidebarAction.append(nativeActionButton("New agent", "user-plus", NATIVE_ACTION_CANDIDATES.newAgent, {}, { primary: true }));
    return;
  }
  if (view === "inventory") {
    const groups = inventoryGroups(snapshot);
    const query = String(elements.domainSearch?.value || "").trim().toLocaleLowerCase();
    const visibleGroups = query
      ? groups.filter((group) => (
        String(group.name || "").toLocaleLowerCase().includes(query)
        || group.sources.some((source) => `${source.name} ${source.id}`.toLocaleLowerCase().includes(query))
      ))
      : groups;
    elements.domainSidebarContent.append(sectionHeading("Source groups"));
    const list = node("div", "domain-entity-list inventory-group-list");
    for (const group of visibleGroups) {
      const row = node("button", "domain-entity-row inventory-group-row");
      row.type = "button";
      const isSelected = !selected.source && (selected.group || "general") === group.id;
      row.classList.toggle("is-selected", isSelected);
      if (isSelected) row.setAttribute("aria-current", "page");
      row.append(icon(group.id === "general" ? "archive" : "globe", "domain-row-icon"));
      const copy = node("span", "domain-row-copy");
      row.setAttribute("aria-label", `${group.name}, ${group.sources.length} source${group.sources.length === 1 ? "" : "s"}`);
      copy.append(node("span", "domain-row-label", group.name));
      copy.append(node("span", "domain-row-meta", `${group.sources.length} source${group.sources.length === 1 ? "" : "s"}`));
      row.append(copy);
      row.addEventListener("click", () => selectDomainEntity("inventory", {
        group: group.id,
        source: null,
      }));
      list.append(row);
    }
    if (!visibleGroups.length) list.append(node("p", "domain-sidebar-empty", "No matching Inventory group."));
    elements.domainSidebarContent.append(list);
    return;
  }
  if (view === "templates") {
    const templates = filterDomainItems(snapshot.templates, ["displayName", "id", "version"]);
    const builtIns = templates.filter(templateIsBuiltIn);
    const personal = templates.filter((template) => !templateIsBuiltIn(template));
    const appendTemplateGroup = (label, values, emptyCopy) => {
      elements.domainSidebarContent.append(sectionHeading(label));
      const list = node("div", "domain-entity-list template-domain-list");
      for (const template of values) {
        const key = templateSelectionKey(template);
        const row = domainButton(template.displayName || template.id, templateIsBuiltIn(template) ? "shield" : "file-text", () => selectDomainEntity("templates", { templateKey: key }), {
          selected: selected.templateKey === key,
          title: key,
        });
        row.append(node("code", "domain-row-meta", template.version));
        list.append(row);
      }
      if (!values.length) list.append(node("p", "domain-sidebar-empty", emptyCopy));
      elements.domainSidebarContent.append(list);
    };
    appendTemplateGroup("Built-in", builtIns, "No built-in templates are installed.");
    appendTemplateGroup("My templates", personal, "No personal templates yet.");
    const create = node("button", "domain-entity-row template-create-row");
    create.type = "button";
    markWebAction(create);
    create.append(icon("plus", "domain-row-icon"), node("span", "domain-row-label", "Create new template"));
    create.addEventListener("click", () => openTemplateCreateDialog({ trigger: create }));
    elements.domainSidebarContent.append(create);
    return;
  }
  if (view === "settings") {
    elements.domainSidebarContent.append(sectionHeading("Settings"));
    const list = node("div", "domain-entity-list");
    const sections = filterDomainItems(settingsSections(snapshot), ["label"]);
    for (const group of sections) {
      const row = domainButton(group.label, settingsIcon(group.id), () => selectDomainEntity("settings", { setting: group.id }), {
        selected: selected.setting === group.id,
      });
      list.append(row);
    }
    if (!sections.length) list.append(node("p", "domain-sidebar-empty", "No matching settings."));
    elements.domainSidebarContent.append(list);
    const actions = node("div", "domain-sidebar-action-stack");
    actions.append(
      nativeActionButton("Validate settings", "check-circle", NATIVE_ACTION_CANDIDATES.validateSettings),
    );
    elements.domainSidebarAction.append(actions);
  }
}

function folderPathDepth(folder, folders) {
  let current = folder;
  let depth = 0;
  const seen = new Set();
  while (current?.parentID && folders.has(current.parentID) && !seen.has(current.parentID)) {
    seen.add(current.parentID);
    current = folders.get(current.parentID);
    depth += 1;
  }
  return depth;
}

function settingsIcon(id) {
  const value = String(id || "").toLocaleLowerCase();
  if (/diagnostic|runtime/.test(value)) return "pulse";
  if (/agent/.test(value)) return "users";
  if (/terminal|console/.test(value)) return "terminal-window";
  if (/adapter|ai/.test(value)) return "sparkle";
  return "gear-six";
}

function webViewErrorDescription(view, error) {
  const label = WEB_VIEW_META[view]?.label || "This view";
  if (error?.code === "hostOffline") return "The local mikrokhoros host is not running.";
  if (error?.code === RESPONSE_INVALID_ERROR_CODE || error?.publicCode === "contract_mismatch") {
    return RESPONSE_INVALID_MESSAGE;
  }
  if (error?.publicCode === "product_busy") return `${label} is temporarily busy. Try again in a moment.`;
  if (error?.publicCode === "service_stopping") return "The local host is shutting down. Restart khoros web and open its newest complete link.";
  if (error?.publicCode === "capability_unavailable") return `${label} is temporarily unavailable. Try again.`;
  if (error?.publicCode === "projection_unavailable" || error?.status === 503) {
    return `${label} could not load. Try again.`;
  }
  if (error?.code === "contract") return RESPONSE_INVALID_MESSAGE;
  return `${label} could not load. Try again.`;
}

function webViewErrorTitle(view, error) {
  const label = WEB_VIEW_META[view]?.label || "This view";
  if (error?.code === "hostOffline") return "Local host unavailable";
  if (error?.publicCode === "product_busy") return "Product is busy";
  if (error?.code === RESPONSE_INVALID_ERROR_CODE || error?.publicCode === "contract_mismatch") return RESPONSE_INVALID_TITLE;
  return `${label} could not load`;
}

function retryDomainView(view) {
  if (!DOMAIN_ENDPOINTS[view]) return;
  if (!guardWebAction()) return;
  void loadDomainSnapshot(view, { quiet: true });
}

function lastSuccessfulLabel(timestamp) {
  if (!Number.isFinite(timestamp) || timestamp <= 0) return "";
  try {
    return new Intl.DateTimeFormat(undefined, {
      dateStyle: "medium",
      timeStyle: "short",
    }).format(new Date(timestamp));
  } catch {
    return new Date(timestamp).toLocaleString();
  }
}

function domainUnavailableContent(view, status) {
  const offline = status.error?.code === "hostOffline";
  const card = noContent(
    webViewErrorTitle(view, status.error),
    offline
      ? "The local mikrokhoros host is not running. Restart khoros web, then reopen the newest complete launch link or retry this connection."
      : webViewErrorDescription(view, status.error),
    offline ? "circle-notch" : "warning-circle",
    { state: "error" },
  );
  const actions = node("div", "native-empty-actions");
  const retry = node("button", "native-button", offline ? "Retry connection" : "Retry");
  retry.type = "button";
  retry.addEventListener("click", offline ? retryWebConnection : () => retryDomainView(view));
  actions.append(retry);
  if (status.requestID) {
    actions.append(node("code", "native-error-reference", `Request ${status.requestID}`));
  }
  if (actions.childElementCount) card.append(actions);
  return card;
}

function renderDomainStatus(view, snapshot, status) {
  const target = elements.workspaceState;
  target.replaceChildren();
  target.classList.remove("is-error", "is-stale", "is-loading", "is-empty", "is-degraded");
  for (const semanticState of ["loading", "error", "empty", "degraded"]) {
    target.classList.remove(`state-${semanticState}`);
  }
  delete target.dataset.state;
  const availability = snapshot?.availability || status.availability;
  const degraded = availability?.state === "degraded";
  const issueCount = Array.isArray(availability?.issues) ? availability.issues.length : 0;
  const showRefresh = Boolean(status.loading && snapshot);
  const showError = Boolean(status.error && snapshot);
  const showDegraded = Boolean(degraded && !status.error);
  target.hidden = !(showRefresh || showError || showDegraded);
  if (showError) {
    target.classList.add("is-stale", "is-error", "state-error");
    target.dataset.state = "error";
    const lastSuccessful = lastSuccessfulLabel(status.lastSuccessfulAt);
    const title = webViewErrorTitle(view, status.error);
    if (title === RESPONSE_INVALID_TITLE) target.append(node("strong", "workspace-state-title", title));
    target.append(node("span", "workspace-state-copy", `Showing the last successful ${WEB_VIEW_META[view].label} data. ${webViewErrorDescription(view, status.error)}${lastSuccessful ? ` Last successful: ${lastSuccessful}.` : ""}`));
    const retry = node("button", "workspace-state-action", status.error?.code === "hostOffline" ? "Retry connection" : "Retry");
    retry.type = "button";
    retry.addEventListener("click", status.error?.code === "hostOffline" ? retryWebConnection : () => retryDomainView(view));
    target.append(retry);
    if (status.requestID) target.append(node("code", "workspace-state-reference", `Request ${status.requestID}`));
    return;
  }
  if (showRefresh) {
    target.classList.add("is-loading", "state-loading");
    target.dataset.state = "loading";
    target.append(node("span", "workspace-state-copy", `Refreshing ${WEB_VIEW_META[view].label}…`));
    return;
  }
  if (showDegraded) {
    target.classList.add("is-stale", "is-degraded", "state-degraded");
    target.dataset.state = "degraded";
    target.append(node("span", "workspace-state-copy", `${WEB_VIEW_META[view].label} is partially available${issueCount ? ` · ${issueCount} issue${issueCount === 1 ? "" : "s"}` : ""}.`));
  }
}

function renderDomainView() {
  const view = state.webView;
  if (view === "world") return;
  if (state.activeWorkspaceScrollKey?.startsWith(`${view}:`)) {
    rememberWorkspaceScroll(view, state.activeWorkspaceScrollKey);
  }
  const scrollKey = workspaceScrollKey(view);
  const snapshot = domainSnapshotFor(view);
  const status = domainStatusFor(view);
  const meta = WEB_VIEW_META[view] || WEB_VIEW_META.agentManager;
  elements.workspaceEyebrow.textContent = "mikrokhoros Web";
  elements.workspaceTitle.textContent = meta.label;
  elements.workspaceDescription.textContent = meta.description;
  renderDomainStatus(view, snapshot, status);
  renderDomainSidebar(view, snapshot);
  clearNode(elements.webCapabilityContextActions);
  clearNode(elements.workspaceContent);
  if (status.loading && !snapshot) {
    elements.workspaceContent.append(noContent("Loading", `Reading ${meta.label.toLocaleLowerCase()} from the local product.`, "circle-notch", { state: "loading" }));
    state.activeWorkspaceScrollKey = scrollKey;
    restoreWorkspaceScroll(view, scrollKey);
    return;
  }
  if (status.error && !snapshot) {
    elements.workspaceContent.append(domainUnavailableContent(view, status));
    state.activeWorkspaceScrollKey = scrollKey;
    restoreWorkspaceScroll(view, scrollKey);
    return;
  }
  if (!snapshot) {
    elements.workspaceContent.append(noContent(
      "No view data",
      `Open ${meta.label.toLocaleLowerCase()} after the local product is ready.`,
      "info",
      { state: "empty" },
    ));
    state.activeWorkspaceScrollKey = scrollKey;
    restoreWorkspaceScroll(view, scrollKey);
    return;
  }
  if (view === "agentManager") renderAgentManager(snapshot);
  if (view === "inventory") renderDomainInventory(snapshot);
  if (view === "templates") renderTemplates(snapshot);
  if (view === "settings") renderSettings(snapshot);
  state.activeWorkspaceScrollKey = scrollKey;
  restoreWorkspaceScroll(view, scrollKey);
}

function renderDetailHeader({ visual, title, subtitle, meta = [], actions = [] }) {
  const header = node("header", "native-entity-header");
  header.tabIndex = -1;
  if (visual) header.append(domainIconMark(visual, "native-entity-symbol"));
  const copy = node("div", "native-entity-copy");
  copy.append(node("h2", "", title));
  if (subtitle) copy.append(node("p", "native-entity-subtitle", subtitle));
  if (meta.length) {
    const values = node("div", "native-entity-meta");
    for (const item of meta.filter(Boolean)) values.append(node("span", "", item));
    copy.append(values);
  }
  header.append(copy);
  if (actions.length) {
    const actionRow = node("div", "native-entity-actions");
    actionRow.append(...actions);
    header.append(actionRow);
  }
  return header;
}

function cancelProfileRequest() {
  state.profileRequest?.abort();
  state.profileRequest = null;
}

function profileEditorButton(agent) {
  const button = node("button", "native-button");
  button.type = "button";
  markWebAction(button);
  const label = node("span", "", "Edit profile");
  button.append(icon("identification-card", "control-icon"), label);
  button.addEventListener("click", async () => {
    if (!guardWebAction() || button.disabled) return;
    cancelProfileRequest();
    const open = (prefill) => openContextAction(NATIVE_ACTION_CANDIDATES.profileAgent, {
      label: "Edit profile", prefill, trigger: button,
    });
    if (!agent.hasProfile) {
      open({ agentID: agent.id });
      return;
    }
    const controller = new AbortController();
    state.profileRequest = controller;
    const current = () => state.profileRequest === controller && button.isConnected
      && state.webView === "agentManager" && state.domainSelections.agentManager?.agent === agent.id;
    button.disabled = true;
    button.setAttribute("aria-busy", "true");
    label.textContent = "Loading profile…";
    try {
      const result = await requestJSON(`${DOMAIN_ENDPOINTS.agentManager}?profile=${agent.id}`, { signal: controller.signal });
      if (current()) open(profileFields(result, agent.id));
    } catch (error) {
      if (error?.name !== "AbortError" && current()) {
        showToast("The selected profile could not be loaded. Refresh Agents and try again.");
        announce("The selected profile could not be loaded.");
      }
    } finally {
      if (state.profileRequest === controller) state.profileRequest = null;
      button.disabled = !webActionsAllowed();
      button.removeAttribute("aria-busy");
      label.textContent = "Edit profile";
    }
  });
  return button;
}

function renderAgentManager(snapshot) {
  const selected = nativeState().domainSelections.agentManager?.agent;
  const agent = snapshot.agents.find((item) => item.id === selected) || snapshot.agents[0];
  if (!agent) {
    elements.workspaceContent.append(noContent("No agents", "Create an identity to make it available to Worlds.", "user-plus"));
    return;
  }
  const presence = agent.activePresence || {};
  const notifications = agent.notifications || presence.notifications || {};
  const unreadCount = Number(notifications.unreadCount || 0);
  const location = presence.isActive
    ? [presence.worldName || "World", presence.coordinate ? `(${presence.coordinate.x},${presence.coordinate.y})` : ""].filter(Boolean).join(" · ")
    : "Not active in a World";
  const agentPrefill = {
    agentID: agent.id,
    maxActions: String(agent.maximumActionsPerResponse),
  };
  const identityActions = [
    nativeActionButton("Configure", "sliders-horizontal", NATIVE_ACTION_CANDIDATES.configureAgent, agentPrefill),
    profileEditorButton(agent),
  ];
  if (agent.hasProfile) {
    identityActions.push(nativeActionButton("Clear profile", "x", NATIVE_ACTION_CANDIDATES.clearAgentProfile, { agentID: agent.id }));
  }
  if (notifications.canRetry === true) {
    identityActions.push(nativeActionButton("Retry", "circle-notch", NATIVE_ACTION_CANDIDATES.retryAgent, { agentID: agent.id }));
  }
  if (presence.isActive) {
    identityActions.push(nativeActionButton("Leave World", "x", NATIVE_ACTION_CANDIDATES.removeAgent, {
      agentID: agent.id,
      worldID: presence.worldID,
    }));
  } else {
    identityActions.push(nativeActionButton("Place in World", "globe", ["agentAdd"], { agentID: agent.id }));
  }
  if (agent.worldAssignment?.worldID) {
    identityActions.push(nativeActionButton("Open action session", "terminal-window", NATIVE_ACTION_CANDIDATES.agentSession, { agentID: agent.id }, { primary: true }));
    const worldLink = node("button", "native-button");
    worldLink.type = "button";
    worldLink.append(icon("globe", "control-icon"), node("span", "", "Open assigned World"));
    worldLink.addEventListener("click", () => openNativeWorldEntity(agent.worldAssignment.worldID));
    identityActions.push(worldLink);
  }
  elements.workspaceContent.append(renderDetailHeader({
    visual: agent.visual,
    title: agent.name,
    subtitle: location,
    meta: [agent.hasProfile ? "Profile configured" : "No profile", `Created ${compactDate(agent.createdAt)}`],
    actions: identityActions,
  }));
  const overview = node("dl", "native-detail-grid");
  overview.append(
    valueLine("Agent ID", agent.id, { mono: true }),
    valueLine("Assignment", agent.worldAssignment?.worldName || (agent.worldAssignment ? "Assigned World" : "Unassigned")),
    valueLine("Action limit", `${agent.maximumActionsPerResponse} per response`),
    valueLine("Presence", presence.isActive ? "Active" : "Inactive"),
    valueLine("Unread notifications", Number.isFinite(unreadCount) ? String(Math.max(0, Math.trunc(unreadCount))) : "0"),
    valueLine("Container", presence.containerID || "Not placed", { mono: Boolean(presence.containerID) }),
    valueLine("Primary holding", presence.primaryHoldingID || "Empty", { mono: Boolean(presence.primaryHoldingID) }),
    valueLine("Updated", compactDate(agent.updatedAt)),
  );
  elements.workspaceContent.append(contentSection("Identity", overview));
  const holdings = Array.isArray(presence.holdings) ? presence.holdings : [];
  if (holdings.length) {
    const list = node("div", "native-chip-grid");
    for (const holding of holdings) {
      const item = holding.objectID && isExactID(presence.worldID)
        ? node("button", "native-holding native-linked-card")
        : node("div", "native-holding");
      if (item instanceof HTMLButtonElement) {
        item.type = "button";
        item.addEventListener("click", () => openNativeWorldEntity(presence.worldID, holding.objectID));
      }
      if (holding.visual) item.append(domainIconMark(holding.visual, "native-chip-symbol"));
      item.append(node("span", "native-holding-slot", holding.slot || "Slot"), node("span", "native-holding-name", holding.name || "Empty"));
      list.append(item);
    }
    elements.workspaceContent.append(contentSection("Holdings", list));
  }
  const lifecycle = Array.isArray(presence.lifecycle) ? presence.lifecycle : [];
  if (lifecycle.length) {
    const list = node("div", "native-lifecycle-grid");
    for (const item of lifecycle) {
      const card = item.id && isExactID(presence.worldID)
        ? node("button", "native-lifecycle-card native-linked-card")
        : node("article", "native-lifecycle-card");
      if (card instanceof HTMLButtonElement) {
        card.type = "button";
        card.addEventListener("click", () => openNativeWorldEntity(presence.worldID, item.id));
      }
      if (item.visual) card.append(domainIconMark(item.visual, "native-chip-symbol"));
      const label = item.label || item.role || "Equipment";
      const subtitle = objectSubtitle(item);
      card.append(node("h3", "", label));
      if (item.name && subtitle !== label.toLocaleLowerCase()) card.append(node("p", "", subtitle));
      list.append(card);
    }
    elements.workspaceContent.append(contentSection("Agent equipment", list));
  }
}

async function openNativeWorldEntity(worldID, objectID = null) {
  if (!guardWebAction({ notify: false })) return;
  const webGeneration = state.webLifecycleGeneration;
  if (!isExactID(worldID)) return;
  switchWebView("world", { historyMode: null });
  updateRoute({ world: worldID }, "push");
  const opened = await loadWorld({ route: { world: worldID }, mode: "reset-human" });
  if (!webGenerationCurrent(webGeneration)) return;
  if (opened && state.webView === "world" && isExactID(objectID)) {
    await openObject(objectID, elements.worldViewport);
  }
}

function renderInventorySourceGrid(sources, selectedID = null) {
  const values = Array.isArray(sources) ? sources : [];
  if (!values.length) return null;
  const grid = node("div", "native-chip-grid inventory-object-grid");
  for (const source of values) {
    const card = node("button", "native-linked-card inventory-object-card");
    card.type = "button";
    card.classList.toggle("is-selected", source.id === selectedID);
    const origin = source.origin === "forked_from_general"
      ? "Duplicate from General"
      : source.scope === "world" ? "Direct in World" : "General";
    card.setAttribute("aria-label", `Configure ${source.name}, ${objectSubtitle(source)}, ${origin}`);
    card.title = `${source.name} · ${origin}`;
    if (source.id === selectedID) card.setAttribute("aria-current", "page");
    const symbolFrame = node("span", "inventory-symbol-frame");
    symbolFrame.append(domainIconMark(source.visual, "native-chip-symbol"));
    card.append(symbolFrame);
    card.append(node("strong", "inventory-object-name", source.name));
    const readiness = node("span", "inventory-object-subtitle", source.readiness.isReady ? "Ready" : "Needs setup");
    readiness.classList.toggle("needs-setup", !source.readiness.isReady);
    card.append(readiness);
    card.addEventListener("click", () => selectDomainEntity("inventory", {
      source: source.id,
      group: inventorySourceGroupID(source),
    }));
    grid.append(card);
  }
  return grid;
}

function renderDomainInventory(snapshot) {
  const selected = nativeState().domainSelections.inventory || {};
  const groups = inventoryGroups(snapshot);
  const source = snapshot.sources.find((item) => item.id === selected.source) || null;
  if (!source) {
    const selectedGroupID = selected.group || "general";
    const group = groups.find((item) => item.id === selectedGroupID) || groups[0] || null;
    if (!group) {
      elements.workspaceContent.append(noContent("No Inventory groups", "Add an object source to begin.", "archive"));
      return;
    }
    if (group.id === "general") {
      elements.webCapabilityContextActions.append(
        nativeActionButton("Add object source", "plus", NATIVE_ACTION_CANDIDATES.newSource, {}, { primary: true }),
      );
    } else if (isExactID(group.worldID)) {
      elements.webCapabilityContextActions.append(
        nativeActionButton(
          "Install object…",
          "plus",
          NATIVE_ACTION_CANDIDATES.deploySource,
          { worldID: group.worldID, world: group.worldID },
          { primary: true, worldLock: group.worldID },
        ),
      );
    }
    const query = elements.domainSearch.value.trim().toLocaleLowerCase();
    const matches = group.name.toLocaleLowerCase().includes(query)
      ? group.sources : filterDomainItems(group.sources, ["name", "id"]);
    const count = group.sources.length;
    const total = `${count} source${count === 1 ? "" : "s"}`;
    elements.workspaceContent.append(renderDetailHeader({
      title: group.name,
      subtitle: group.id === "general"
        ? "Reusable object sources and their saved configuration."
        : "Objects installed in this World, including duplicates from General.",
      meta: [matches.length === count ? total : `${matches.length} of ${total}`],
    }));
    const grid = renderInventorySourceGrid(matches);
    if (grid) {
      elements.workspaceContent.append(contentSection(
        group.id === "general" ? "General sources" : "World sources",
        grid,
      ));
    } else if (count) {
      elements.workspaceContent.append(noContent(
        "No matching sources", "Try another source name or select a different group.", "magnifying-glass",
      ));
    } else {
      elements.workspaceContent.append(noContent(
        !snapshot.sources.length ? "No Inventory sources"
          : group.id === "general" ? "No General sources" : "No sources in this World",
        group.id === "general"
          ? "Add an object source, then configure it before duplicating it into a World."
          : "Install an object from General, or install a World-specific duplicate.",
        "archive",
      ));
    }
    return;
  }
  const readiness = source.readiness || {};
  const sourceMeta = [readiness.isReady ? "Ready" : "Needs setup"];
  const management = source.management || {};
  const inventoryManagement = {
    ...management,
    actions: (Array.isArray(management.actions) ? management.actions : [])
      .filter((entry) => managementScopeAccepts(entry, "inventory")),
    views: (Array.isArray(management.views) ? management.views : [])
      .filter((entry) => managementScopeAccepts(entry, "inventory")),
  };
  const sourceGroupID = inventorySourceGroupID(source);
  const group = groups.find((item) => item.id === sourceGroupID) || null;
  const sourceActions = [];
  // Selecting General installs in one step by creating or reusing the exact
  // World-specific source. Duplicate remains an explicit operation for a
  // separately configured variant; it is never an implicit second install.
  if (sourceGroupID === "general") {
    sourceActions.push(
      nativeActionButton(
        "Install in World…",
        "plus",
        NATIVE_ACTION_CANDIDATES.deploySource,
        { sourceID: source.id },
        { primary: true },
      ),
      nativeActionButton("Duplicate to World…", "globe", NATIVE_ACTION_CANDIDATES.forkSource, { sourceID: source.id }),
    );
  } else if (isExactID(source.worldBindingID)) {
    sourceActions.push(
      nativeActionButton(
        "Install in World",
        "plus",
        NATIVE_ACTION_CANDIDATES.deploySource,
        sourceWorldActionPrefill(source),
        { primary: true, worldLock: source.worldBindingID },
      ),
    );
  }
  sourceActions.push(
    inventoryScopeMoveButton(source),
    nativeActionButton("Remove", "trash", NATIVE_ACTION_CANDIDATES.removeSource, { sourceID: source.id }),
  );
  elements.workspaceContent.append(renderDetailHeader({
    visual: source.visual,
    title: source.name,
    subtitle: readiness.isReady ? "Ready to use" : "Complete setup before use",
    meta: sourceMeta,
    actions: sourceActions,
  }));
  const groupSources = group?.sources || [source];
  const sourceGrid = renderInventorySourceGrid(groupSources, source.id);
  if (sourceGrid) {
    elements.workspaceContent.append(contentSection(
      sourceGroupID === "general" ? "General sources" : "World sources",
      sourceGrid,
    ));
  }
  const summary = node("dl", "native-detail-grid");
  const sourceOrigin = source.origin === "forked_from_general"
    ? "Duplicate from General"
    : source.scope === "world" ? "Direct in World" : "General";
  summary.append(
    valueLine("Source ID", source.id, { mono: true }),
    valueLine("Revision", source.revision || "Current"),
    valueLine("Configuration", `${source.configurationFieldIDs?.length || 0} field${(source.configurationFieldIDs?.length || 0) === 1 ? "" : "s"}`),
    valueLine("Credentials", `${source.credentialFieldIDs?.length || 0} required`),
    valueLine("Capabilities", `${source.grantedCapabilityIDs?.length || 0} granted · ${source.requestedCapabilityIDs?.length || 0} requested`),
    valueLine("Inventory scope", sourceGroupID === "general" ? "General" : `World ${group?.name || sourceGroupID.slice(6)}`, { mono: sourceGroupID !== "general" }),
    valueLine("Origin", sourceOrigin),
    valueLine(
      "Configuration source",
      source.origin === "forked_from_general"
        ? (source.inheritsFromGeneral ? "General" : "General with local changes")
        : "Local values",
    ),
    valueLine("World binding", source.worldBindingID || "Reusable", { mono: Boolean(source.worldBindingID) }),
    valueLine("Template lineage", source.templateSource ? `${source.templateSource.templateID}@${source.templateSource.templateVersion}` : "Independent"),
    valueLine("Updated", compactDate(source.updatedAt)),
  );
  elements.workspaceContent.append(contentSection("Source", summary));
  const composition = renderInventoryComposition(source.composition);
  if (composition) {
    appendPartsPager(composition, "inventory", source, source.id);
    elements.workspaceContent.append(composition);
  }
  const sourceContract = exactMetadataGrid([
    ["Requested capabilities", source.requestedCapabilityIDs, { empty: "No requested capabilities", label: "capability" }],
    ["Granted capabilities", source.grantedCapabilityIDs, { empty: "No granted capabilities", label: "capability" }],
    ["Configured field IDs", source.configurationFieldIDs, { empty: "No configured fields", label: "field" }],
    ["Credential field IDs", source.credentialFieldIDs, { empty: "No credentials stored", label: "credential field" }],
  ]);
  elements.workspaceContent.append(contentSection("Exact source state", sourceContract));
  const fork = sourceForkProvenance(source);
  if (fork && (fork.parentSourceID || fork.parentRevision !== null || fork.forkedAt)) {
    const provenance = node("dl", "native-detail-grid");
    provenance.append(
      valueLine("Parent source", fork.parentSourceID || "—", { mono: Boolean(fork.parentSourceID) }),
      valueLine("Parent revision", fork.parentRevision === null || fork.parentRevision === undefined ? "—" : String(fork.parentRevision)),
      valueLine("Duplicated", compactDate(fork.forkedAt)),
    );
    elements.workspaceContent.append(contentSection("Duplicate origin", provenance));
  }
  if (!readiness.isReady) {
    const readinessContent = node("div", "native-readiness-detail");
    const needs = node("div", "native-notice native-notice-warning");
    needs.append(icon("warning-circle", "native-notice-icon"), node("p", "", "This source still needs the exact items below before use."));
    readinessContent.append(needs, exactMetadataGrid([
      ["Missing configuration", readiness.missingConfigurationFieldIDs, { empty: "No missing configuration", label: "field" }],
      ["Missing credentials", readiness.missingCredentialFieldIDs, { empty: "No missing credentials", label: "credential field" }],
      ["Missing capabilities", readiness.missingCapabilityIDs, { empty: "No missing capabilities", label: "capability" }],
    ]));
    elements.workspaceContent.append(contentSection("Readiness", readinessContent));
  }
  const accessActions = node("div", "settings-action-grid");
  accessActions.append(
    nativeActionButton("Review capabilities", "shield", NATIVE_ACTION_CANDIDATES.listCapabilities, { sourceID: source.id }),
    nativeActionButton("Grant", "plus", NATIVE_ACTION_CANDIDATES.grantCapability, { sourceID: source.id }),
    nativeActionButton("Revoke", "x", NATIVE_ACTION_CANDIDATES.revokeCapability, { sourceID: source.id }),
  );
  elements.workspaceContent.append(contentSection("Access", accessActions));

  const objectInterface = renderObjectInterface(source, inventoryManagement);
  if (objectInterface) elements.workspaceContent.append(objectInterface);
}

function renderInventoryComposition(entries) {
  const values = Array.isArray(entries) ? entries.slice(0, 256) : [];
  if (!values.length) return null;
  const list = node("div", "native-list-card inventory-composition-list");
  for (const entry of values) {
    if (!entry || typeof entry !== "object") continue;
    const row = node("article", "native-list-row inventory-composition-row");
    row.append(icon(entry.kind === "source" ? "archive" : "cube"));
    const copy = node("span", "row-copy");
    copy.append(node("strong", "row-title", entry.title || formatKey(entry.nodeKey || "Object")));
    const parent = entry.parentNodeKey ? `Inside ${formatKey(entry.parentNodeKey)}` : "Root source";
    copy.append(node("span", "row-subtitle", `${parent} · ${entry.nodeKey || "root"}`));
    if (entry.summary) copy.append(node("span", "native-list-row-summary", entry.summary));
    row.append(copy);
    list.append(row);
  }
  if (!list.children.length) return null;
  const section = contentSection("Definition composition", list);
  section.append(
    node(
      "p",
      "native-detail-copy",
      "Owned child objects remain part of this source and are not separate Inventory cards.",
    ),
  );
  return section;
}

function renderObjectInterface(source, management) {
  const fields = Array.isArray(management.fields) ? management.fields : [];
  // Inventory is the user configuration surface. Runtime actions, views, and
  // notifications belong to the World Using surface and are intentionally not
  // rendered in this detail view.
  if (!fields.length) return null;
  const root = node("div", "object-interface-inline");
  root.append(
    node(
      "p",
      "object-interface-copy",
      "These are the saved configuration values for this Inventory object. World actions and notifications appear in the selected World.",
    ),
    contentSection(
      "Configuration",
      renderManagementFields({ scope: "inventory", source, entries: fields }),
      { className: "object-interface-section" },
    ),
  );
  return contentSection("Configuration", root, { className: "native-object-interface" });
}

function managementScopeAccepts(entry, scope) {
  const value = String(entry?.scope || "inventory").toLocaleLowerCase();
  return value === "both" || value === scope;
}

function managementValue(source, ...keys) {
  for (const key of keys) {
    if (source && Object.prototype.hasOwnProperty.call(source, key)) return source[key];
  }
  return undefined;
}

function managementValueText(value) {
  if (value === null || value === undefined) return "";
  if (typeof value === "string") return value;
  if (typeof value === "number" || typeof value === "boolean") return String(value);
  return JSON.stringify(value);
}

function managementFieldStatus(source, field) {
  if (!source || !field) return field?.required ? "Required" : "Optional";
  if (field.kind === "secret") {
    const credentialSource = String(managementValue(field, "credentialSource") || "").toLocaleLowerCase();
    if (credentialSource === "local") return "Set locally";
    if (credentialSource === "general") return "Use from General";
    if (credentialSource === "cleared") return "Cleared here";
  }
  const valueSource = String(managementValue(field, "valueSource") || "").toLocaleLowerCase();
  if (valueSource === "stored" || valueSource === "redacted") return "Set";
  if (valueSource === "inherited_from_general") return "Use from General";
  if (valueSource === "default") return "Default";
  const configured = new Set(source.configurationFieldIDs || []);
  const credentials = new Set(source.credentialFieldIDs || []);
  const present = field.kind === "secret" ? credentials.has(field.id) : configured.has(field.id);
  if (present) return "Set";
  return field.required ? "Required" : "Optional";
}

function managementSchemaRows(schema, { empty = "No values declared." } = {}) {
  const entries = Object.entries(schema && typeof schema === "object" ? schema : {});
  const list = node("div", "management-schema-list");
  if (!entries.length) {
    list.append(node("span", "management-schema-empty", empty));
    return list;
  }
  for (const [id, kind] of entries) {
    const row = node("div", "management-schema-row");
    row.append(node("code", "management-schema-id", id), node("span", "management-schema-kind", formatKey(kind)));
    list.append(row);
  }
  return list;
}

function managementDefinition(items) {
  const list = node("dl", "management-definition");
  for (const item of items.filter(Boolean)) {
    const [label, value, options = {}] = item;
    const row = node("div", "management-definition-row");
    row.append(node("dt", "", label));
    const detail = node("dd", options.mono ? "is-mono" : "");
    if (value instanceof Node) detail.append(value);
    else detail.textContent = value === "" || value === undefined || value === null ? "—" : String(value);
    row.append(detail);
    list.append(row);
  }
  return list;
}

function managementChoiceText(values, empty = "No fixed choices") {
  const choices = Array.isArray(values) ? values.map(String).filter(Boolean) : [];
  return choices.length ? choices.join(" · ") : empty;
}

function managementActionFields(action) {
  const parameters = Array.isArray(action?.parameters) ? action.parameters : [];
  const types = managementValue(action, "inputTypes", "input_types") || {};
  const defaults = managementValue(action, "inputDefaults", "input_defaults") || {};
  const choices = managementValue(action, "inputChoices", "input_choices") || {};
  const typedFields = new Map(
    (Array.isArray(action?.inputFields) ? action.inputFields : [])
      .filter((field) => field && typeof field === "object" && parameters.includes(field.id))
      .map((field) => [field.id, field]),
  );
  return parameters.map((parameter) => {
    const typed = typedFields.get(parameter);
    if (typed) return typed;
    const hasDefault = Object.prototype.hasOwnProperty.call(defaults, parameter);
    const kind = types[parameter] || "text";
    return {
      id: parameter,
      label: formatKey(parameter),
      summary: "",
      kind,
      control: kind === "integer" || kind === "decimal" ? kind : undefined,
      valueShape: "scalar",
      optionSource: Array.isArray(choices[parameter]) && choices[parameter].length ? "static" : undefined,
      required: !hasDefault,
      deployable: true,
      defaultValue: hasDefault ? defaults[parameter] : undefined,
      currentValue: undefined,
      effectiveValue: hasDefault ? defaults[parameter] : undefined,
      valueSource: hasDefault ? "default" : "absent",
      choices: Array.isArray(choices[parameter]) ? choices[parameter] : [],
    };
  });
}

function managementInputSchema(action) {
  const list = node("div", "management-input-schema");
  const fields = managementActionFields(action);
  if (!fields.length) {
    list.append(node("span", "management-schema-empty", "No input required."));
    return list;
  }
  for (const field of fields) {
    const row = node("div", "management-input-schema-row");
    const identity = node("div", "management-input-schema-identity");
    identity.append(
      node("code", "management-schema-id", field.id),
      node("span", "management-schema-kind", formatKey(field.kind || "text")),
    );
    const constraints = [];
    const defaultValue = managementValue(field, "defaultValue", "default");
    if (defaultValue !== undefined && defaultValue !== null) {
      constraints.push(`Default: ${managementValueText(defaultValue)}`);
    }
    if (Array.isArray(field.choices) && field.choices.length) {
      constraints.push(`Choices: ${managementChoiceText(field.choices)}`);
    }
    if (field.control) constraints.push(`Control: ${formatKey(field.control)}`);
    if (field.required) constraints.push("Required");
    row.append(identity);
    if (constraints.length) row.append(node("span", "management-input-schema-detail", constraints.join(" · ")));
    list.append(row);
  }
  return list;
}

function managementFieldConstraints(field) {
  const constraints = [];
  const minimum = managementValue(field, "minimum");
  const maximum = managementValue(field, "maximum");
  const minimumCharacters = managementValue(field, "minimumCharacters", "minimum_characters");
  const maximumCharacters = managementValue(field, "maximumCharacters", "maximum_characters");
  const defaultValue = managementValue(field, "defaultValue", "default");
  if (Number.isFinite(minimum)) constraints.push(`Minimum: ${minimum}`);
  if (Number.isFinite(maximum)) constraints.push(`Maximum: ${maximum}`);
  if (Number.isInteger(minimumCharacters)) constraints.push(`Min length: ${minimumCharacters}`);
  if (Number.isInteger(maximumCharacters)) constraints.push(`Max length: ${maximumCharacters}`);
  if (Array.isArray(field.choices) && field.choices.length) constraints.push(`Choices: ${managementChoiceText(field.choices)}`);
  if (defaultValue !== null && defaultValue !== undefined) {
    constraints.push(`Declared default: ${managementValueText(defaultValue)}`);
  }
  return constraints;
}

function managementContractUsesHostPaths(management) {
  const kindMapUsesPath = (value) => strictWebObject(value)
    && Object.values(value).some((kind) => String(kind).toLocaleLowerCase() === "path");
  const fieldUsesPath = (field) => String(field?.kind || "").toLocaleLowerCase() === "path";
  const schemaUsesPath = (schema, depth = 0) => {
    if (!strictWebObject(schema) || depth > 8) return false;
    if (schema.type === "scalar") return String(schema.kind || "").toLocaleLowerCase() === "path";
    if (schema.type === "array") return schemaUsesPath(schema.element, depth + 1);
    if (schema.type === "object") {
      return Object.values(schema.fields || {}).some((field) => schemaUsesPath(field, depth + 1));
    }
    return false;
  };
  return (management?.fields || []).some(fieldUsesPath)
    || (management?.actions || []).some((action) => (
      (action.inputFields || []).some(fieldUsesPath)
      || kindMapUsesPath(managementValue(action, "inputTypes", "input_types"))
      || kindMapUsesPath(action.result)
    ))
    || (management?.views || []).some((view) => (
      kindMapUsesPath(view.result) || schemaUsesPath(view.resultSchema)
    ))
    || (management?.notifications || management?.reports || []).some((notification) => (
      kindMapUsesPath(notification.payload)
    ));
}

function managementViewIsCLIOnly(view, hostPathRestricted) {
  return hostPathRestricted
    || String(view?.source || "").toLocaleLowerCase() === "configuration";
}

function renderManagementFields({ scope, source, entries }) {
  const list = node("div", "native-interface-list");
  for (const field of Array.isArray(entries) ? entries : []) {
    const row = node("div", "native-interface-row management-contract-row");
    const copy = node("div", "management-contract-copy");
    copy.append(node("span", "native-interface-label", field.label || formatKey(field.id || "Field")));
    if (field.summary) copy.append(node("span", "management-contract-summary", field.summary));
    const metadata = node("div", "management-contract-meta");
    metadata.append(
      node("span", "native-chip", formatKey(field.kind || "text")),
      node("span", "native-interface-kind", managementFieldStatus(source, field)),
    );
    if (scope === "inventory") {
      const credentialSource = String(managementValue(field, "credentialSource") || "").toLocaleLowerCase();
      const isWorldDuplicate = source?.origin === "forked_from_general"
        && String(source?.scope || "").toLocaleLowerCase() === "world";
      const button = node("button", "native-button native-button-quiet");
      button.type = "button";
      markWebAction(button);
      button.append(
        icon(field.kind === "secret" ? "key" : "pencil-simple", "control-icon"),
        node("span", "", field.kind === "secret" ? "Set credential" : "Set value"),
      );
      button.addEventListener("click", () => openManagementFieldForm(source, field, button));
      metadata.append(button);
      if (field.kind === "secret" && isWorldDuplicate && credentialSource !== "general") {
        const useGeneral = node("button", "native-button native-button-quiet");
        useGeneral.type = "button";
        markWebAction(useGeneral);
        useGeneral.append(icon("arrow-square-out", "control-icon"), node("span", "", "Use from General"));
        useGeneral.addEventListener("click", () => {
          void useInventoryFieldFromGeneral(source, field, useGeneral);
        });
        metadata.append(useGeneral);
      }
      const hasEffectiveCredential = (source.credentialFieldIDs || []).includes(field.id);
      const canClearCredential = hasEffectiveCredential
        || credentialSource === "local"
        || credentialSource === "general";
      if (field.kind === "secret" && canClearCredential) {
        const clear = node("button", "native-button native-button-quiet");
        clear.type = "button";
        markWebAction(clear);
        clear.append(
          icon("x", "control-icon"),
          node("span", "", credentialSource === "general" ? "Clear here" : "Clear"),
        );
        clear.addEventListener("click", () => openContextAction(
          NATIVE_ACTION_CANDIDATES.clearCredentialSource,
          { label: `Clear ${field.label || formatKey(field.id)}`, prefill: { sourceID: source.id, field: field.id }, trigger: clear },
        ));
        metadata.append(clear);
      }
    }
    const details = managementDefinition([
      ["Field ID", field.id, { mono: true }],
      ["Scope", scope === "inventory" ? "Inventory configuration" : "World object"],
      ["Required", field.required ? "Yes" : "No"],
      ["Deployable", field.deployable ? "Yes" : "No"],
      ["Constraints", managementFieldConstraints(field).join(" · ") || "None declared"],
    ]);
    const body = node("div", "management-contract-body");
    body.append(copy, details);
    row.append(body, metadata);
    list.append(row);
  }
  return list;
}

function renderManagementActions({ scope, source, worldID = null, entries, hostPathRestricted = false }) {
  const list = node("div", "management-contract-list");
  const visibleEntries = (Array.isArray(entries) ? entries : [])
    .filter((entry) => managementScopeAccepts(entry, scope))
    .filter((entry) => !isBackpackForbiddenAction(entry, source));
  for (const action of visibleEntries) {
    const card = node("article", "management-contract-card");
    const copy = node("div", "management-contract-copy");
    copy.append(node("h3", "", action.summary || formatKey(action.id || "Action")));
    const parameters = Array.isArray(action.parameters) ? action.parameters : [];
    copy.append(node(
      "p",
      "management-contract-summary",
      parameters.length ? `${parameters.length} input${parameters.length === 1 ? "" : "s"}` : "No input required",
    ));
    const schemas = node("div", "management-contract-schemas");
    const inputs = node("section", "management-schema-group");
    inputs.append(node("h4", "", "Input schema"), managementInputSchema(action));
    const result = node("section", "management-schema-group");
    result.append(node("h4", "", "Result schema"), managementSchemaRows(action.result, { empty: "No structured result declared." }));
    schemas.append(inputs, result);
    copy.append(managementDefinition([
      ["Action ID", action.id, { mono: true }],
      ["Scope", formatKey(action.scope || scope)],
      ["State", action.mutating ? "Mutating" : "Read-only"],
      ["Required capabilities", managementChoiceText(
        managementValue(action, "requiredCapabilityIDs", "required_capabilities"),
        "None required",
      )],
    ]), schemas);
    const usesHostPath = hostPathRestricted;
    if (usesHostPath) {
      card.append(copy, node("span", "native-chip", "CLI only"));
    } else {
      const button = node("button", "native-button");
      button.type = "button";
      markWebAction(button);
      button.append(icon("arrow-right", "control-icon"), node("span", "", action.mutating ? "Run action" : "Open action"));
      button.addEventListener("click", () => openManagementActionForm({
        scope,
        source,
        worldID,
        action,
        hostPathRestricted,
        trigger: button,
      }));
      card.append(copy, button);
    }
    list.append(card);
  }
  if (!visibleEntries.length && isFixedBackpackAttachment(source)) {
    list.append(node("p", "empty-interface", "Backpack attachment actions are managed by the agent lifecycle."));
  }
  return list;
}

function renderManagementViews({ scope, source, worldID = null, entries, hostPathRestricted = false }) {
  const list = node("div", "management-contract-list");
  for (const view of (Array.isArray(entries) ? entries : []).filter((entry) => managementScopeAccepts(entry, scope))) {
    const card = node("article", "management-contract-card");
    const copy = node("div", "management-contract-copy");
    copy.append(node("h3", "", view.summary || formatKey(view.id || "View")));
    copy.append(node("p", "management-contract-summary", `Structured ${formatKey(view.source || "summary").toLocaleLowerCase()} view`));
    const result = node("section", "management-schema-group");
    result.append(node("h4", "", "Result schema"), managementSchemaRows(view.result, { empty: "No structured result declared." }));
    copy.append(managementDefinition([
      ["View ID", view.id, { mono: true }],
      ["Scope", formatKey(view.scope || scope)],
      ["Source", view.source || "—", { mono: true }],
    ]), result);
    if (managementViewIsCLIOnly(view, hostPathRestricted)) {
      card.append(copy, node("span", "native-chip", "CLI only"));
    } else {
      const button = node("button", "native-button");
      button.type = "button";
      markWebAction(button);
      button.append(icon("arrow-square-out", "control-icon"), node("span", "", "Open view"));
      button.addEventListener("click", () => openManagementView({
        scope,
        source,
        worldID,
        view,
        hostPathRestricted,
        trigger: button,
      }));
      card.append(copy, button);
    }
    list.append(card);
  }
  return list;
}

function renderManagementReports(entries) {
  const list = node("div", "native-interface-list");
  for (const report of Array.isArray(entries) ? entries : []) {
    const row = node("div", "native-interface-row management-contract-row");
    const copy = node("div", "management-contract-copy");
    copy.append(node("span", "native-interface-label", report.summary || formatKey(report.type || "Notification")));
    const maximumTitleCharacters = managementValue(report, "maximumTitleCharacters", "maximum_title_characters");
    const maximumBodyCharacters = managementValue(report, "maximumBodyCharacters", "maximum_body_characters");
    const maximumPayloadBytes = managementValue(report, "maximumPayloadBytes", "maximum_payload_bytes");
    copy.append(managementDefinition([
      ["Notification type", report.type, { mono: true }],
      ["Title limit", `${Number(maximumTitleCharacters) || 0} characters`],
      ["Body limit", `${Number(maximumBodyCharacters) || 0} characters`],
      ["Payload limit", maximumPayloadBytes === null || maximumPayloadBytes === undefined ? "No byte limit declared" : `${maximumPayloadBytes} bytes`],
    ]));
    const payload = node("section", "management-schema-group");
    payload.append(node("h4", "", "Payload schema"), managementSchemaRows(report.payload, { empty: "No payload fields declared." }));
    copy.append(payload);
    row.append(copy, node("span", "native-chip", "Declared"));
    list.append(row);
  }
  return list;
}

function managementControl(field, { form = null, descriptor = null } = {}) {
  const kind = String(field.kind || "text").toLocaleLowerCase();
  const declaredControl = String(field.control || "").toLocaleLowerCase();
  const isList = declaredControl === "list";
  const isLongText = ["long_text", "long-text", "textarea", "multiline"].includes(declaredControl)
    || ["longtext", "long-text", "multiline"].includes(kind);
  const choices = Array.isArray(field.choices) ? field.choices : [];
  // The SDK's control/source pair is the complete rendering contract. A
  // dynamic select, object selector, or navigation field still needs the
  // same resolver-backed combobox as an explicitly declared autocomplete;
  // otherwise the Web host silently falls back to an unhelpful free-text
  // input and never asks the object's host for options.
  const hasDynamicOptions = field.optionSource === "dynamic"
    || ["autocomplete", "object_selector", "navigation"].includes(declaredControl);
  const source = String(managementValue(field, "valueSource") || "").toLocaleLowerCase();
  const effective = source === "redacted"
    ? undefined
    : managementValue(field, "effectiveValue", "currentValue", "defaultValue", "default");
  const defaultText = isList && Array.isArray(effective)
    ? effective.map(managementValueText).join("\n")
    : managementValueText(effective);
  if (hasDynamicOptions && form && descriptor) {
    return webAutocompleteControl(form, descriptor, field);
  }
  // A list is a repeated value shape, not a select menu.  Render each item
  // on its own line so reopening a form preserves the complete current list.
  // The typed management contract remains authoritative for parsing when the
  // value is submitted.
  if (choices.length && !isList) {
    const choice = webChoiceControl({
      name: field.id,
      choices: choices.map((value) => ({ value: String(value), label: String(value), title: String(value) })),
      value: choices.some((value) => String(value) === defaultText) ? defaultText : "",
      placeholder: `Choose ${field.label || formatKey(field.id)}`,
      label: `Choose ${field.label || formatKey(field.id)}`,
    });
    return { root: choice.root, control: choice.input };
  }
  if (kind === "boolean" && !isList) {
    const root = node("label", "boolean-field management-boolean-field");
    const control = node("input");
    control.type = "checkbox";
    control.name = field.id;
    control.checked = defaultText.toLocaleLowerCase() === "true";
    root.append(control, node("span", "", field.summary || field.label || formatKey(field.id)));
    return { root, control };
  }
  const control = (isList || isLongText)
    ? node("textarea", "web-textarea")
    : node("input", "web-input");
  control.name = field.id;
  if (control.nodeName === "INPUT") {
    control.type = kind === "integer" || kind === "decimal" ? "number" : kind === "url" ? "url" : "text";
  }
  if (kind === "integer") control.step = "1";
  if (kind === "decimal") control.step = "any";
  if (Number.isFinite(field.minimum)) control.min = String(field.minimum);
  if (Number.isFinite(field.maximum)) control.max = String(field.maximum);
  if (Number.isInteger(field.minimumCharacters)) control.minLength = field.minimumCharacters;
  if (Number.isInteger(field.maximumCharacters)) control.maxLength = field.maximumCharacters;
  control.value = defaultText;
  if (isList) control.dataset.repeated = "true";
  control.autocomplete = "off";
  control.spellcheck = false;
  return { root: control, control };
}

function appendManagementFieldControl(form, field, { required = false, descriptor = null } = {}) {
  const wrap = node("div", "generated-field");
  const header = node("span", "generated-field-header");
  header.append(
    node("span", "field-label", field.label || formatKey(field.id)),
    node("span", "field-cardinality", required ? "Required" : "Optional"),
  );
  wrap.append(header);
  const rendered = managementControl(field, { form, descriptor });
  rendered.control.required = required && rendered.control.type !== "checkbox";
  rendered.control.dataset.managementField = field.id;
  rendered.control.dataset.managementDirty = "false";
  const markDirty = () => {
    if (rendered.control.dataset.managementHydrating !== "true") {
      rendered.control.dataset.managementDirty = "true";
    }
  };
  rendered.control.addEventListener("input", markDirty);
  rendered.control.addEventListener("change", markDirty);
  wrap.append(rendered.root);
  if (field.summary && field.kind !== "boolean") wrap.append(node("span", "field-hint", field.summary));
  connectFormField(wrap, rendered.control);
  form.append(wrap);
  return rendered.control;
}

function appendActionHeading(title, summary) {
  const heading = node("header", "operation-heading");
  const copy = node("div");
  const name = node("h2", "", title);
  name.id = "actionHeading";
  copy.append(name);
  if (summary) copy.append(node("p", "", summary));
  heading.append(copy);
  elements.operationDetail.append(heading);
}

function openManagementDialog({ title, summary, trigger }) {
  if (!guardWebAction()) return false;
  cancelWebActivity();
  state.actionReturnFocus = trigger || (document.activeElement instanceof HTMLElement ? document.activeElement : null);
  if (state.actionReturnFocus?.hasAttribute("aria-expanded")) {
    state.actionReturnFocus.setAttribute("aria-expanded", "true");
  }
  state.activeActionLabel = title;
  elements.actionBackdrop.hidden = false;
  elements.operationDetail.hidden = false;
  elements.operationDetail.replaceChildren();
  appendActionHeading(title, summary);
  elements.actionDialog.focus({ preventScroll: true });
  return true;
}

function managedCapabilityFields(descriptor, { scope, sourceID, operationID, inputs = [] }) {
  const fields = {};
  const identityField = scope === "world" ? "world-object-id" : "inventory-id";
  if (!descriptor.fields.some((field) => field.id === identityField)) throw new Error("The exact object context is unavailable.");
  fields[identityField] = [sourceID];
  if (operationID) {
    const operationField = descriptor.fields.some((field) => field.id === "action") ? "action" : "view";
    fields[operationField] = [operationID];
  }
  if (inputs.length) fields.input = inputs;
  return fields;
}

async function runManagedCapability(descriptor, { fields, worldID = null, secret = null }) {
  requireWebAction();
  const generation = state.webLifecycleGeneration;
  const controller = new AbortController();
  state.webRequest?.abort();
  state.webRequest = controller;
  let path = "/api/v1/web/execute";
  let body = { operationID: descriptor.id, ...(isExactID(worldID) ? { worldID } : {}), fields };
  if (descriptor.mode === "secret") {
    path = "/api/v1/web/secret";
    body = { ...body, secret: secret || "" };
  }
  try {
    return await fetchWebCapability(path, body, controller.signal, generation);
  } finally {
    if (state.webRequest === controller) state.webRequest = null;
  }
}

async function useInventoryFieldFromGeneral(source, field, trigger) {
  if (!guardWebAction()) return;
  const descriptor = capabilityFor(NATIVE_ACTION_CANDIDATES.configureSource);
  if (!descriptor) {
    showToast("Configuration is unavailable in this local product.");
    return;
  }
  setWebActionBusy(trigger, true);
  try {
    const result = await runManagedCapability(descriptor, {
      fields: { "inventory-id": [source.id], unset: [field.id] },
    });
    await refreshWebTargets(descriptor, result);
    const message = result.accepted === false
      ? "The General credential was not selected."
      : "This field now uses the General credential.";
    showToast(message);
    announce(message);
  } catch (error) {
    const message = error?.message || webErrorMessage(0);
    showToast(message);
    announce(message);
  } finally {
    setWebActionBusy(trigger, false);
  }
}

function openManagementFieldForm(source, field, trigger) {
  if (!guardWebAction()) return;
  if (field.kind === "secret") {
    openContextAction(
      NATIVE_ACTION_CANDIDATES.credentialSource,
      { label: `Set ${field.label || formatKey(field.id)}`, prefill: { sourceID: source.id, field: field.id }, trigger },
    );
    return;
  }
  const descriptor = capabilityFor(NATIVE_ACTION_CANDIDATES.configureSource);
  if (!descriptor) {
    showToast("Configuration is unavailable in this local product.");
    return;
  }
  openManagementDialog({
    title: `Set ${field.label || formatKey(field.id)}`,
    summary: field.summary || "Update this saved configuration value.",
    trigger,
  });
  const form = node("form", "operation-form management-operation-form");
  form.noValidate = true;
  const control = appendManagementFieldControl(form, field, { required: field.required, descriptor });
  const status = node("p", "inline-status");
  status.setAttribute("role", "status");
  status.setAttribute("aria-live", "polite");
  const actions = node("div", "operation-actions");
  const save = node("button", "action-button", "Save");
  save.type = "submit";
  markWebAction(save);
  actions.append(save);
  // A fork may inherit most fields while overriding this one. The source
  // summary's `inheritsFromGeneral` flag is true only when *no* overrides are
  // present, so it cannot be used to decide whether this field has a local
  // value to remove. Offer the explicit reset whenever this exact field is a
  // stored override on a World-bound duplicate.
  const canUseGeneral = source?.origin === "forked_from_general"
    && String(source?.scope || "").toLocaleLowerCase() === "world"
    && String(field?.valueSource || "").toLocaleLowerCase() === "stored";
  if (!field.required || canUseGeneral) {
    const unset = node("button", "secondary-button", canUseGeneral ? "Use from General" : "Unset");
    unset.type = "button";
    markWebAction(unset);
    unset.addEventListener("click", async () => {
      setWebActionBusy(unset, true);
      setWebActionBusy(save, true);
      status.textContent = canUseGeneral ? "Restoring General value…" : "Removing value…";
      try {
        const result = await runManagedCapability(descriptor, {
          fields: { "inventory-id": [source.id], unset: [field.id] },
        });
        renderWebResult(descriptor, result);
        await refreshWebTargets(descriptor, result);
        status.textContent = result.accepted === false
          ? (canUseGeneral ? "General value was not restored." : "Value was not removed.")
          : (canUseGeneral ? "Using the General value." : "Value removed.");
      } catch (error) {
        status.textContent = error?.message || webErrorMessage(0);
        status.classList.add("is-error");
      } finally {
        setWebActionBusy(unset, false);
        setWebActionBusy(save, false);
      }
    });
    actions.append(unset);
  }
  const cancel = node("button", "secondary-button", "Cancel");
  cancel.type = "button";
  cancel.addEventListener("click", () => closeActionSheet());
  actions.append(cancel);
  form.append(status, actions);
  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (!reportWebFormValidity(form)) return;
    setWebActionBusy(save, true);
    status.classList.remove("is-error");
    status.textContent = "Saving value…";
    const value = control.type === "checkbox" ? String(control.checked) : String(control.value);
    try {
      const result = await runManagedCapability(descriptor, {
        fields: { "inventory-id": [source.id], set: [`${field.id}=${value}`] },
      });
      renderWebResult(descriptor, result);
      await refreshWebTargets(descriptor, result);
      status.textContent = result.accepted === false ? "Value was not accepted." : "Value saved.";
    } catch (error) {
      status.textContent = error?.message || webErrorMessage(0);
      status.classList.add("is-error");
    } finally {
      setWebActionBusy(save, false);
    }
  });
  elements.operationDetail.append(form);
  control.focus({ preventScroll: true });
}

function openManagementActionForm({
  scope,
  source,
  worldID,
  action,
  hostPathRestricted = false,
  trigger,
}) {
  if (!guardWebAction()) return;
  const fields = managementActionFields(action);
  if (hostPathRestricted) {
    showToast("Host-path management is available only in the local CLI.");
    return;
  }
  const descriptor = capabilityFor(
    scope === "world" ? NATIVE_ACTION_CANDIDATES.worldObjectAction : NATIVE_ACTION_CANDIDATES.objectAction,
  );
  if (!descriptor || !isExactID(source?.id)) {
    showToast("This object action is unavailable in the current context.");
    return;
  }
  openManagementDialog({
    title: action.summary || formatKey(action.id),
    summary: `${source.name || "Object"} · ${action.mutating ? "Changes object state" : "Reads object state"}`,
    trigger,
  });
  const form = node("form", "operation-form management-operation-form");
  form.noValidate = true;
  // Dynamic ObjectSDK options are resolved by the selected World's generic
  // human-host boundary.  Keep the exact object/action context on this
  // ephemeral form so the autocomplete path does not infer it from labels or
  // invent a Marketplace-specific endpoint.
  form.dataset.managementObjectID = source.id;
  form.dataset.managementActionID = action.id;
  if (isExactID(worldID)) form.dataset.managementWorldID = worldID;
  const controls = new Map();
  for (const field of fields) {
    controls.set(field.id, appendManagementFieldControl(form, field, {
      required: field.required === true,
      descriptor,
    }));
  }
  const status = node("p", "inline-status");
  status.setAttribute("role", "status");
  status.setAttribute("aria-live", "polite");
  const actions = node("div", "operation-actions");
  const run = node("button", "action-button", action.mutating ? "Run action" : "Open action");
  run.type = "submit";
  markWebAction(run);
  const cancel = node("button", "secondary-button", "Cancel");
  cancel.type = "button";
  cancel.addEventListener("click", () => closeActionSheet());
  actions.append(run, cancel);
  form.append(status, actions);
  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (!reportWebFormValidity(form)) return;
    status.classList.remove("is-error");
    status.textContent = action.mutating ? "Running action…" : "Opening action…";
    setWebActionBusy(run, true);
    const inputs = [];
    for (const parameter of Array.isArray(action.parameters) ? action.parameters : []) {
      const control = controls.get(parameter);
      if (!control) continue;
      const value = control.type === "checkbox" ? String(control.checked) : String(control.value);
      inputs.push(`${parameter}=${value}`);
    }
    try {
      const fields = managedCapabilityFields(descriptor, {
        scope,
        sourceID: source.id,
        operationID: action.id,
        inputs,
      });
      const result = await runManagedCapability(descriptor, { fields, worldID });
      renderWebResult(descriptor, result);
      await refreshWebTargets(descriptor, result);
      status.textContent = result.accepted === false ? "Action was not accepted." : "Action completed.";
    } catch (error) {
      status.textContent = error?.message || webErrorMessage(0);
      status.classList.add("is-error");
    } finally {
      setWebActionBusy(run, false);
    }
  });
  elements.operationDetail.append(form);
  form.querySelector("input, button")?.focus({ preventScroll: true });
}

async function openManagementView({
  scope,
  source,
  worldID,
  view,
  hostPathRestricted = false,
  trigger,
}) {
  if (!guardWebAction()) return;
  if (managementViewIsCLIOnly(view, hostPathRestricted)) {
    showToast("Configuration and host-path views are available only in the local CLI.");
    return;
  }
  const descriptor = capabilityFor(
    scope === "world" ? NATIVE_ACTION_CANDIDATES.worldObjectView : NATIVE_ACTION_CANDIDATES.objectView,
  );
  if (!descriptor || !isExactID(source?.id)) {
    showToast("This object view is unavailable in the current context.");
    return;
  }
  openManagementDialog({
    title: view.summary || formatKey(view.id),
    summary: `${source.name || "Object"} · structured ${formatKey(view.source || "summary").toLocaleLowerCase()} view`,
    trigger,
  });
  const status = node("p", "inline-status", "Opening view…");
  status.setAttribute("role", "status");
  status.setAttribute("aria-live", "polite");
  elements.operationDetail.append(status);
  try {
    const fields = managedCapabilityFields(descriptor, {
      scope,
      sourceID: source.id,
      operationID: view.id,
    });
    const result = await runManagedCapability(descriptor, { fields, worldID });
    renderWebResult(descriptor, result);
    status.textContent = result.accepted === false ? "View was not available." : "View opened.";
  } catch (error) {
    status.textContent = error?.message || webErrorMessage(0);
    status.classList.add("is-error");
  }
}

function compactOverflowControl({ label, actions }) {
  const anchor = node("div", "template-overflow-anchor");
  const trigger = node("button", "native-button icon-control template-overflow-trigger");
  trigger.type = "button";
  trigger.setAttribute("aria-label", label);
  trigger.setAttribute("aria-haspopup", "menu");
  trigger.setAttribute("aria-expanded", "false");
  trigger.append(icon("dots-three", "control-icon"));
  const menu = node("div", "floating-menu template-overflow-menu");
  menu.hidden = true;
  menu.setAttribute("role", "menu");
  menu.setAttribute("aria-label", label);
  for (const action of actions) {
    const row = node("button", "menu-row");
    row.type = "button";
    row.setAttribute("role", "menuitem");
    row.append(icon(action.icon || "plus"), node("span", "row-title", action.label), node("span", "menu-meta", ""));
    row.addEventListener("click", () => {
      closeActiveSurface({ restoreFocus: false });
      if (typeof action.onSelect === "function") {
        action.onSelect({ trigger, row });
        return;
      }
      openContextAction(action.candidates, {
        label: action.label,
        prefill: action.prefill || {},
        trigger,
      });
    });
    menu.append(row);
  }
  trigger.addEventListener("click", () => openSurface(trigger, menu));
  menu.addEventListener("keydown", menuKeyboard);
  anchor.append(trigger, menu);
  return anchor;
}

function templateHelpQuery() {
  return "world template";
}

function templateIsBuiltIn(template) {
  return template?.isBuiltIn === true
    || template?.builtIn === true
    || template?.trusted === true
    || [template?.origin, template?.scope]
      .some((value) => ["built_in", "built-in", "builtin"].includes(
        String(value || "").toLocaleLowerCase(),
      ));
}

function templateSelectionKey(template) {
  if (!template || typeof template !== "object") return "";
  const id = String(template.id || "");
  const version = String(template.version || "");
  const hash = typeof template.contentHash === "string" && template.contentHash
    ? `#${template.contentHash}`
    : "";
  return `${id}@${version}${hash}`;
}

function templateCreateActions() {
  return [directWorldCreateButton("Create World…")];
}

function directWorldCreateButton(label, { templateSelection = null, primary = false } = {}) {
  const button = node("button", primary ? "native-button native-button-primary glass-control" : "native-button");
  button.type = "button";
  markWebAction(button);
  button.append(icon("globe", "control-icon"), node("span", "", label));
  button.addEventListener("click", () => {
    openWorldCreateDialog(templateSelection, { returnFocus: button });
  });
  return button;
}

function renderTemplates(snapshot) {
  const key = nativeState().domainSelections.templates?.templateKey;
  const template = snapshot.templates.find((item) => templateSelectionKey(item) === key
    || `${item.id}@${item.version}` === key) || snapshot.templates[0];
  if (!template) {
    elements.workspaceContent.append(
      noContent("No templates", "Create a template or install a built-in template to make it available when you create a World.", "file-text"),
    );
    return;
  }
  elements.webCapabilityContextActions.append(...templateCreateActions());
  const prefill = {
    templateID: template.id,
    template: template.id,
    version: template.version,
    contentHash: template.contentHash,
  };
  elements.webCapabilityContextActions.append(
    nativeActionButton("Apply to World…", "play", NATIVE_ACTION_CANDIDATES.templateApply, prefill, { primary: true }),
    compactOverflowControl({
      label: "More template actions",
      actions: [{
        label: "Check status in World…",
        icon: "globe",
        onSelect: ({ trigger }) => openContextAction(
          NATIVE_ACTION_CANDIDATES.templateStatus,
          { label: "Check status in World…", prefill, trigger },
        ),
      }, {
        label: "Create World with this template…",
        icon: "plus",
        onSelect: ({ trigger }) => openWorldCreateDialog(template, { returnFocus: trigger }),
      }, {
        label: "Template help",
        icon: "info",
        onSelect: () => openHelp({ query: templateHelpQuery() }),
      }],
    }),
  );
  const table = node("div", "template-components-table");
  table.setAttribute("role", "table");
  table.setAttribute("aria-label", `${template.displayName || template.id} object composition`);
  const head = node("div", "template-component-row template-component-head");
  head.setAttribute("role", "row");
  const objectHead = node("span", "", "Object");
  const definitionHead = node("span", "", "Definition");
  const placementHead = node("span", "", "Placement");
  for (const cell of [objectHead, definitionHead, placementHead]) cell.setAttribute("role", "columnheader");
  head.append(objectHead, definitionHead, placementHead);
  table.append(head);
  const placements = Array.isArray(template.placements) ? template.placements : [];
  const components = new Map((template.components || []).map((component) => [component.key, component]));
  const rows = placements.length ? placements : (template.components || []).map((component) => ({
    componentKey: component.key,
    kind: "source",
    displayName: component.inventoryName || component.key,
    requestedCoordinate: component.requestedCoordinate,
  }));
  const objectCount = template.partPage?.total ?? rows.length;
  const componentCount = template.componentCount ?? components.size;
  elements.workspaceContent.append(renderDetailHeader({
    title: template.displayName || template.id,
    subtitle: template.summary || (templateIsBuiltIn(template) ? "Built-in World template" : "Personal World template"),
    meta: [
      `${template.id}@${template.version}`,
      `${objectCount} object${objectCount === 1 ? "" : "s"}`,
      templateIsBuiltIn(template) ? "Built-in" : "My template",
    ],
  }));
  const placementByLocalID = new Map(rows.map((placement) => [
    `${placement.componentKey}:${placement.id || "root"}`,
    placement,
  ]));
  for (const placement of rows) {
    const component = components.get(placement.componentKey);
    const objectLabel = humanTemplateObjectLabel(
      placement.displayName || component?.inventoryName || placement.componentKey,
    );
    const row = node("div", "template-component-row");
    row.setAttribute("role", "row");
    const object = node("span", "template-object-name");
    object.setAttribute("role", "cell");
    object.append(
      icon("cube", "template-object-icon"),
      node("span", "", objectLabel),
    );
    // Package identity is retained in the bounded backend DTO for artifact
    // verification, but it is not a human-facing template-definition label.
    // Use the sanitized definition/object name so the detail view stays in
    // the same object vocabulary as Inventory and World.
    const definitionLabel = objectLabel;
    const definitionCell = node("span", "", definitionLabel);
    definitionCell.setAttribute("role", "cell");
    let parentSpace = "world";
    if (placement.kind === "owned") {
      parentSpace = placement.parentID && placement.parentID !== "root"
        ? humanTemplateObjectLabel(
          placementByLocalID.get(`${placement.componentKey}:${placement.parentID}`)?.displayName || placement.parentID,
        )
        : humanTemplateObjectLabel(component?.inventoryName || placement.componentKey);
    }
    const coordinate = placement.requestedCoordinate
      ? `(${placement.requestedCoordinate.x}, ${placement.requestedCoordinate.y})`
      : "—";
    const placementCell = node("code", "", `${parentSpace} · ${coordinate}`);
    placementCell.title = `${parentSpace} ${coordinate}`;
    placementCell.setAttribute("role", "cell");
    row.append(object, definitionCell, placementCell);
    table.append(row);
  }
  const objects = contentSection("Objects", table);
  appendPartsPager(objects, "templates", template, templateSelectionKey(template));
  elements.workspaceContent.append(objects);
  const placementNote = node(
    "p",
    "native-detail-copy",
    `This template declares ${componentCount} root component${componentCount === 1 ? "" : "s"} and ${objectCount} placement${objectCount === 1 ? "" : "s"}. Applying it creates those objects in the chosen World.`,
  );
  elements.workspaceContent.append(placementNote);
}

function resetDialogFrame(title, summary) {
  clearNode(elements.operationDetail);
  elements.operationDetail.hidden = false;
  elements.operationDetail.tabIndex = -1;
  appendActionHeading(title, summary);
}

function resetDialogCancel() {
  const cancel = node("button", "secondary-button", "Cancel");
  cancel.type = "button";
  cancel.addEventListener("click", () => closeActionSheet());
  return cancel;
}

function cancelProductDataResetChallenge() {
  const token = state.productDataResetToken;
  state.productDataResetToken = null;
  if (typeof token !== "string" || !token) return;
  // Cancellation is best effort during teardown (for example while the host
  // is going offline), but it is still sent through the dedicated reset route
  // whenever the challenge has been issued.
  void requestProductDataReset("cancel", token).catch(() => {});
}

function resetDialogStatus() {
  const status = node("p", "inline-status");
  status.setAttribute("role", "status");
  status.setAttribute("aria-live", "polite");
  return status;
}

function inventoryScopeMoveDestinationOptions(source, snapshot = domainSnapshotFor("inventory")) {
  const currentGroup = inventorySourceGroupID(source);
  const options = [
    {
      value: "general",
      label: "General",
      disabled: currentGroup === "general",
    },
  ];
  const worlds = Array.isArray(snapshot?.worlds) ? snapshot.worlds : [];
  const seen = new Set();
  for (const world of worlds
    .filter((item) => isExactID(item?.id))
    .sort((left, right) => (
      String(left.name || left.id).localeCompare(String(right.name || right.id))
      || left.id.localeCompare(right.id)
    ))) {
    if (seen.has(world.id)) continue;
    seen.add(world.id);
    options.push({
      value: world.id,
      label: world.name || world.id,
      disabled: currentGroup === `world:${world.id}`,
    });
  }
  return options;
}

function inventoryScopeMoveDetailValues(payload) {
  const values = [
    valueLine("Destination", payload?.to === "general" ? "General" : payload?.to || "—"),
    valueLine("Installed duplicates", String(Math.max(0, Number(payload?.dependent_duplicate_count) || 0))),
    valueLine("Worlds affected", String(Math.max(0, Number(payload?.affected_world_count) || 0))),
    valueLine("Concrete objects", String(Math.max(0, Number(payload?.concrete_object_count) || 0))),
  ];
  return values;
}

function inventoryScopeMoveDetails(payload, title = "Move impact") {
  const details = node("dl", "native-detail-grid");
  details.append(...inventoryScopeMoveDetailValues(payload));
  return contentSection(title, details);
}

function inventoryScopeMoveWarning(copy) {
  const warning = node("div", "native-notice native-notice-warning");
  warning.append(
    icon("warning-circle", "native-notice-icon"),
    node("p", "", copy),
  );
  return warning;
}

function cancelInventoryScopeMoveToken(token) {
  if (typeof token !== "string" || !token) return;
  // The host owns the challenge. A response that arrives after the dialog has
  // closed must still be cancelled, otherwise a browser navigation could leave
  // a valid destructive token waiting on the local host.
  void requestInventoryScopeMove("cancel", { token }).catch(() => {});
}

function cancelInventoryScopeMoveChallenge() {
  const token = state.inventoryScopeMoveToken;
  state.inventoryScopeMoveToken = null;
  window.clearInterval(state.inventoryScopeMoveTimer);
  state.inventoryScopeMoveTimer = null;
  cancelInventoryScopeMoveToken(token);
}

function inventoryScopeMoveCompleted(result) {
  return result?.state === "completed" && isExactID(result?.moved_object_id);
}

async function refreshAfterInventoryScopeMove() {
  await loadDomainSnapshot("inventory", { quiet: true });
  if (state.webView === "inventory") renderDomainView();
}

function renderInventoryScopeMoveCompleted(payload, sequence) {
  if (sequence !== state.inventoryScopeMoveSequence || elements.actionBackdrop.hidden) return;
  state.inventoryScopeMoveToken = null;
  window.clearInterval(state.inventoryScopeMoveTimer);
  state.inventoryScopeMoveTimer = null;
  closeActionSheet({ restoreFocus: false });
  showToast("Object moved.");
  void refreshAfterInventoryScopeMove();
}

function renderInventoryScopeMovePreview(preview, source, sequence) {
  if (sequence !== state.inventoryScopeMoveSequence || elements.actionBackdrop.hidden) return;
  resetDialogFrame(
    `Move ${source.name || "object"}`,
    "Review the affected World installations before the first confirmation.",
  );
  elements.operationDetail.append(inventoryScopeMoveDetails(preview));
  elements.operationDetail.append(
    inventoryScopeMoveWarning(
      "This move removes the dependent World duplicates shown above. The host will ask for two explicit confirmations.",
    ),
  );
  const form = node("form", "operation-form inventory-scope-move-form");
  form.noValidate = true;
  const status = resetDialogStatus();
  status.textContent = "Review the impact, then continue to the first confirmation.";
  const actions = node("div", "operation-actions");
  const continueButton = node("button", "action-button", "Continue to first confirmation");
  continueButton.type = "submit";
  markWebAction(continueButton);
  actions.append(continueButton, resetDialogCancel());
  form.append(status, actions);
  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (sequence !== state.inventoryScopeMoveSequence) return;
    setWebActionBusy(continueButton, true);
    status.classList.remove("is-error");
    status.textContent = "Preparing the first confirmation…";
    try {
      const challenge = await requestInventoryScopeMove("begin", {
        objectID: preview?.object_id || source.id,
        to: preview?.to,
      });
      if (sequence !== state.inventoryScopeMoveSequence || elements.actionBackdrop.hidden) {
        cancelInventoryScopeMoveToken(challenge?.token);
        return;
      }
      if (inventoryScopeMoveCompleted(challenge)) {
        renderInventoryScopeMoveCompleted(challenge, sequence);
        return;
      }
      if (challenge?.state !== "awaiting_first_confirmation" || !challenge.token) {
        throw responseInvalidError();
      }
      state.inventoryScopeMoveToken = challenge.token;
      renderInventoryScopeMoveFirstConfirmation(challenge, source, sequence);
    } catch (error) {
      if (sequence !== state.inventoryScopeMoveSequence) return;
      status.textContent = error?.message || "The move confirmation could not be started.";
      status.classList.add("is-error");
      setWebActionBusy(continueButton, false);
    }
  });
  elements.operationDetail.append(form);
  continueButton.focus({ preventScroll: true });
}

function renderInventoryScopeMoveFirstConfirmation(challenge, source, sequence) {
  if (sequence !== state.inventoryScopeMoveSequence || elements.actionBackdrop.hidden) return;
  resetDialogFrame(
    `Confirm moving ${source.name || "object"}`,
    "The move impact is recorded. Confirm once to start the safety countdown.",
  );
  elements.operationDetail.append(inventoryScopeMoveDetails(challenge, "Recorded move impact"));
  elements.operationDetail.append(
    inventoryScopeMoveWarning(
      "This is the first confirmation. A second confirmation becomes available only after the safety countdown.",
    ),
  );
  const form = node("form", "operation-form inventory-scope-move-form");
  form.noValidate = true;
  const status = resetDialogStatus();
  status.textContent = "Confirm once to begin the short safety countdown.";
  const actions = node("div", "operation-actions");
  const confirm = node("button", "action-button", "Confirm first");
  confirm.type = "submit";
  markWebAction(confirm);
  actions.append(confirm, resetDialogCancel());
  form.append(status, actions);
  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (sequence !== state.inventoryScopeMoveSequence || !state.inventoryScopeMoveToken) return;
    setWebActionBusy(confirm, true);
    status.classList.remove("is-error");
    status.textContent = "Recording the first confirmation…";
    try {
      const token = state.inventoryScopeMoveToken;
      const waiting = await requestInventoryScopeMove("confirm_first", { token });
      if (sequence !== state.inventoryScopeMoveSequence || elements.actionBackdrop.hidden) {
        cancelInventoryScopeMoveToken(waiting?.token || token);
        return;
      }
      if (waiting?.state !== "waiting_for_second_confirmation" || !waiting.token) {
        throw responseInvalidError();
      }
      state.inventoryScopeMoveToken = waiting.token;
      renderInventoryScopeMoveSecondStep(waiting, source, sequence);
    } catch (error) {
      if (sequence !== state.inventoryScopeMoveSequence) return;
      status.textContent = error?.message || "The first confirmation could not be recorded.";
      status.classList.add("is-error");
      setWebActionBusy(confirm, false);
    }
  });
  elements.operationDetail.append(form);
  confirm.focus({ preventScroll: true });
}

function renderInventoryScopeMoveSecondStep(challenge, source, sequence) {
  if (sequence !== state.inventoryScopeMoveSequence || elements.actionBackdrop.hidden) return;
  window.clearInterval(state.inventoryScopeMoveTimer);
  state.inventoryScopeMoveTimer = null;
  resetDialogFrame(
    `Confirm moving ${source.name || "object"}`,
    "The first confirmation is recorded. The final button unlocks after the safety countdown.",
  );
  elements.operationDetail.append(inventoryScopeMoveDetails(challenge, "Ready for final confirmation"));
  const form = node("form", "operation-form inventory-scope-move-form");
  form.noValidate = true;
  const status = resetDialogStatus();
  const actions = node("div", "operation-actions");
  const confirm = node("button", "action-button", "Confirm and move");
  confirm.type = "submit";
  markWebAction(confirm, { available: false });
  actions.append(confirm, resetDialogCancel());
  form.append(status, actions);
  elements.operationDetail.append(form);

  const initialRemaining = Math.max(0, Number(challenge?.seconds_until_unlock) || 0);
  const parsedUnlock = Date.parse(challenge?.unlocks_at || "");
  const unlockAt = Number.isFinite(parsedUnlock)
    ? parsedUnlock
    : Date.now() + initialRemaining * 1_000;
  const updateCountdown = () => {
    if (sequence !== state.inventoryScopeMoveSequence) return;
    const remaining = Math.max(0, Math.ceil((unlockAt - Date.now()) / 1_000));
    if (remaining > 0) {
      status.textContent = `Final confirmation unlocks in ${remaining} second${remaining === 1 ? "" : "s"}.`;
      markWebAction(confirm, { available: false });
    } else {
      status.textContent = "The final confirmation is ready.";
      markWebAction(confirm, { available: true });
      window.clearInterval(state.inventoryScopeMoveTimer);
      state.inventoryScopeMoveTimer = null;
    }
  };
  updateCountdown();
  if (unlockAt > Date.now()) state.inventoryScopeMoveTimer = window.setInterval(updateCountdown, 250);
  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (sequence !== state.inventoryScopeMoveSequence || confirm.disabled || !state.inventoryScopeMoveToken) return;
    setWebActionBusy(confirm, true);
    status.classList.remove("is-error");
    status.textContent = "Moving object…";
    try {
      const token = state.inventoryScopeMoveToken;
      const result = await requestInventoryScopeMove("confirm_second", { token });
      if (sequence !== state.inventoryScopeMoveSequence) return;
      if (!inventoryScopeMoveCompleted(result)) throw responseInvalidError();
      state.inventoryScopeMoveToken = null;
      renderInventoryScopeMoveCompleted(result, sequence);
    } catch (error) {
      if (sequence !== state.inventoryScopeMoveSequence) return;
      if (error?.code === "inventory.move_confirmation_expired") {
        state.inventoryScopeMoveToken = null;
      }
      status.textContent = error?.message || "The move could not be completed.";
      status.classList.add("is-error");
      setWebActionBusy(confirm, false);
    }
  });
  confirm.focus({ preventScroll: true });
}

async function openInventoryScopeMoveDialog(source, trigger) {
  if (!guardWebAction()) return;
  window.clearInterval(state.inventoryScopeMoveTimer);
  state.inventoryScopeMoveTimer = null;
  cancelInventoryScopeMoveChallenge();
  const sequence = ++state.inventoryScopeMoveSequence;
  const snapshot = domainSnapshotFor("inventory");
  const options = inventoryScopeMoveDestinationOptions(source, snapshot);
  if (!openManagementDialog({
    title: `Move ${source?.name || "object"}`,
    summary: "Choose where this object source should live.",
    trigger,
  })) return;
  resetDialogFrame(
    `Move ${source?.name || "object"}`,
    "Choose a destination. General is always listed first, followed by the current Worlds.",
  );
  const form = node("form", "operation-form inventory-scope-move-form");
  form.noValidate = true;
  const field = node("div", "generated-field");
  const header = node("span", "generated-field-header");
  header.append(node("span", "field-label", "Destination"), node("span", "field-cardinality", "Required"));
  const select = node("select", "web-input");
  select.name = "destination";
  select.required = true;
  for (const option of options) {
    const item = node("option", "", option.label);
    item.value = option.value;
    item.disabled = Boolean(option.disabled);
    if (option.disabled) item.textContent = `${option.label} (current)`;
    select.append(item);
  }
  const firstAvailable = options.find((option) => !option.disabled);
  if (firstAvailable) select.value = firstAvailable.value;
  field.append(header, select);
  const hint = node("span", "field-hint", "Select General or an exact World from the current Inventory list.");
  field.append(hint);
  form.append(field);
  const status = resetDialogStatus();
  status.textContent = firstAvailable
    ? "Choose a destination to preview the move."
    : "There is no other destination in the current Inventory list.";
  const actions = node("div", "operation-actions");
  const previewButton = node("button", "action-button", "Preview move");
  previewButton.type = "submit";
  markWebAction(previewButton, { available: Boolean(firstAvailable) });
  const cancel = resetDialogCancel();
  actions.append(previewButton, cancel);
  form.append(status, actions);
  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (sequence !== state.inventoryScopeMoveSequence || !firstAvailable || select.value === "") return;
    setWebActionBusy(previewButton, true);
    status.classList.remove("is-error");
    status.textContent = "Reading the move impact…";
    try {
      const preview = await requestInventoryScopeMove("preview", {
        objectID: source.id,
        to: select.value,
      });
      if (sequence !== state.inventoryScopeMoveSequence || elements.actionBackdrop.hidden) return;
      if (preview?.state !== "preview") throw responseInvalidError();
      if (!preview.requires_confirmation) {
        const completed = await requestInventoryScopeMove("begin", {
          objectID: source.id,
          to: select.value,
        });
        if (sequence !== state.inventoryScopeMoveSequence || elements.actionBackdrop.hidden) {
          cancelInventoryScopeMoveToken(completed?.token);
          return;
        }
        if (!inventoryScopeMoveCompleted(completed)) throw responseInvalidError();
        renderInventoryScopeMoveCompleted(completed, sequence);
        return;
      }
      renderInventoryScopeMovePreview(preview, source, sequence);
    } catch (error) {
      if (sequence !== state.inventoryScopeMoveSequence) return;
      status.textContent = error?.message || "The move preview is unavailable.";
      status.classList.add("is-error");
      setWebActionBusy(previewButton, false);
    }
  });
  elements.operationDetail.append(form);
  if (firstAvailable) select.focus({ preventScroll: true });
  else cancel.focus({ preventScroll: true });
}

function renderProductDataResetFirstStep(preview, sequence) {
  if (sequence !== state.productDataResetSequence || elements.actionBackdrop.hidden) return;
  resetDialogFrame(
    "Delete product data",
    "This permanently removes the local product data and returns mikrokhoros to its first-run empty state.",
  );
  const details = node("dl", "native-detail-grid");
  details.append(
    valueLine("Data entries", String(Math.max(0, Number(preview?.data_entry_count) || 0))),
    valueLine("Product root", preview?.root || "Local product data", { mono: true }),
  );
  elements.operationDetail.append(contentSection("What will be removed", details));
  const warning = node("div", "native-notice native-notice-warning");
  warning.append(
    icon("warning-circle", "native-notice-icon"),
    node("p", "", "This cannot be undone. You will confirm once now, then confirm again after a short safety countdown."),
  );
  elements.operationDetail.append(warning);
  const form = node("form", "operation-form product-data-reset-form");
  form.noValidate = true;
  const status = resetDialogStatus();
  const actions = node("div", "operation-actions");
  const confirm = node("button", "action-button", "Delete all product data…");
  confirm.type = "submit";
  markWebAction(confirm);
  actions.append(confirm, resetDialogCancel());
  form.append(status, actions);
  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (sequence !== state.productDataResetSequence) return;
    setWebActionBusy(confirm, true);
      status.classList.remove("is-error");
      status.textContent = "Preparing the second confirmation…";
      try {
        const challenge = await requestProductDataReset("confirm_first");
        // Closing the modal while this request is in flight increments the
        // sequence before the host can return its token.  Do not strand that
        // host challenge: consume the response only to send its cancellation.
        if (sequence !== state.productDataResetSequence || elements.actionBackdrop.hidden) {
          if (typeof challenge?.token === "string" && challenge.token) {
            void requestProductDataReset("cancel", challenge.token).catch(() => {});
          }
          return;
        }
      if (typeof challenge?.token !== "string" || !challenge.token
        || challenge.state !== "waiting_for_second_confirmation") {
        throw responseInvalidError();
      }
      state.productDataResetToken = challenge.token;
      renderProductDataResetSecondStep(challenge, sequence);
    } catch (error) {
      if (sequence !== state.productDataResetSequence) return;
      status.textContent = error?.message || "The reset confirmation could not be started.";
      status.classList.add("is-error");
      setWebActionBusy(confirm, false);
    }
  });
  elements.operationDetail.append(form);
  confirm.focus({ preventScroll: true });
}

function renderProductDataResetSecondStep(challenge, sequence) {
  if (sequence !== state.productDataResetSequence || elements.actionBackdrop.hidden) return;
  window.clearInterval(state.productDataResetTimer);
  state.productDataResetTimer = null;
  resetDialogFrame(
    "Confirm deletion",
    "The first confirmation is recorded. The final button unlocks after the safety countdown.",
  );
  const details = node("dl", "native-detail-grid");
  details.append(
    valueLine("Data entries", String(Math.max(0, Number(challenge?.data_entry_count) || 0))),
    valueLine("Confirmation", "Two-step deletion"),
  );
  elements.operationDetail.append(contentSection("Ready for final confirmation", details));
  const form = node("form", "operation-form product-data-reset-form");
  form.noValidate = true;
  const status = resetDialogStatus();
  const actions = node("div", "operation-actions");
  const confirm = node("button", "action-button", "Confirm and delete");
  confirm.type = "submit";
  const cancel = resetDialogCancel();
  actions.append(confirm, cancel);
  form.append(status, actions);
  elements.operationDetail.append(form);

  const initialRemaining = Math.max(0, Number(challenge?.seconds_until_unlock) || 0);
  const parsedUnlock = Date.parse(challenge?.unlocks_at || "");
  const unlockAt = Number.isFinite(parsedUnlock)
    ? parsedUnlock
    : Date.now() + initialRemaining * 1_000;
  const updateCountdown = () => {
    if (sequence !== state.productDataResetSequence) return;
    const remaining = Math.max(0, Math.ceil((unlockAt - Date.now()) / 1_000));
    if (remaining > 0) {
      status.textContent = `Final confirmation unlocks in ${remaining} second${remaining === 1 ? "" : "s"}.`;
      markWebAction(confirm, { available: false });
    } else {
      status.textContent = "The final confirmation is ready.";
      markWebAction(confirm, { available: true });
      window.clearInterval(state.productDataResetTimer);
      state.productDataResetTimer = null;
    }
  };
  updateCountdown();
  if (unlockAt > Date.now()) state.productDataResetTimer = window.setInterval(updateCountdown, 250);
  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (sequence !== state.productDataResetSequence || confirm.disabled) return;
    setWebActionBusy(confirm, true);
    status.classList.remove("is-error");
    status.textContent = "Deleting product data…";
    try {
      const result = await requestProductDataReset("confirm_second", challenge.token);
      if (sequence !== state.productDataResetSequence) return;
      if (result?.state !== "completed" || result?.empty_state !== "first_run_empty") {
        throw responseInvalidError();
      }
      window.clearInterval(state.productDataResetTimer);
      state.productDataResetTimer = null;
      // The challenge was consumed successfully; do not send a cancellation
      // when closeActionSheet tears down the completed dialog.
      state.productDataResetToken = null;
      closeActionSheet({ restoreFocus: false });
      showToast("Product data deleted. mikrokhoros is ready for first-run setup.");
      await refreshAfterProductDataReset();
    } catch (error) {
      if (sequence !== state.productDataResetSequence) return;
      status.textContent = error?.message || "Product data reset could not be completed.";
      status.classList.add("is-error");
      setWebActionBusy(confirm, false);
    }
  });
  confirm.focus({ preventScroll: true });
}

async function refreshAfterProductDataReset() {
  state.domainSnapshots.clear();
  state.domainSelections = {};
  state.domainStatuses.clear();
  state.knownWorlds = [];
  state.currentWorldID = null;
  try {
    await loadWorld({ route: {}, mode: "reset-human", quiet: true, synchronizeRoute: false });
  } catch {
    // The empty first-run World response is best effort; settings still
    // refreshes below and can show the product's empty state.
  }
  await loadDomainSnapshot("settings", { quiet: true });
  renderDomainView();
}

async function openProductDataResetDialog(trigger) {
  if (!guardWebAction()) return;
  window.clearInterval(state.productDataResetTimer);
  state.productDataResetTimer = null;
  state.productDataResetToken = null;
  const sequence = ++state.productDataResetSequence;
  if (!openManagementDialog({
    title: "Delete product data",
    summary: "Review the exact local data before the two-step confirmation.",
    trigger,
  })) return;
  resetDialogFrame("Delete product data", "Reading the local product data…");
  elements.operationDetail.append(node("p", "inline-status", "Preparing a safe preview…"));
  try {
    const preview = await requestProductDataReset("preview");
    if (sequence !== state.productDataResetSequence) return;
    renderProductDataResetFirstStep(preview, sequence);
  } catch (error) {
    if (sequence !== state.productDataResetSequence) return;
    resetDialogFrame("Delete product data", "The local product data could not be previewed.");
    const status = resetDialogStatus();
    status.textContent = error?.message || "The reset preview is unavailable.";
    status.classList.add("is-error");
    elements.operationDetail.append(status, resetDialogCancel());
  }
}

function renderSettings(snapshot) {
  const selected = nativeState().domainSelections.settings?.setting;
  const section = settingsSections(snapshot).find((item) => item.id === selected) || settingsSections(snapshot)[0];
  if (!section) {
    elements.workspaceContent.append(noContent("No settings", "mikrokhoros Web did not expose any configurable settings.", "gear-six"));
    return;
  }
  if (section.id === "advanced") {
    elements.webCapabilityContextActions.append(nativeActionButton("Validate settings", "check-circle", NATIVE_ACTION_CANDIDATES.validateSettings, {}, { primary: true }));
  }
  const sectionActions = [];
  if (section.id === "product") {
    sectionActions.push(
      nativeActionButton("Initialize", "plus", NATIVE_ACTION_CANDIDATES.initializeProduct),
      nativeActionButton("Product status", "info", NATIVE_ACTION_CANDIDATES.productStatus),
    );
  }
  if (section.id === "adapters") {
    sectionActions.push(nativeActionButton("Refresh adapters", "circle-notch", NATIVE_ACTION_CANDIDATES.adapters));
  }
  elements.workspaceContent.append(renderDetailHeader({
    title: section.label,
    subtitle: section.id === "product" ? "Local product identity and selected World" : "mikrokhoros Web settings",
    actions: sectionActions,
  }));

  if (section.id === "product") {
    const overview = node("dl", "native-detail-grid");
    overview.append(
      valueLine("State", formatKey(snapshot.status?.state || "ready")),
      valueLine("Current World", snapshot.currentWorld?.name || "No current World"),
      valueLine("Worlds", String(snapshot.counts?.worlds ?? 0)),
      valueLine("Agents", String(snapshot.counts?.agents ?? 0)),
      valueLine("Inventory sources", String(snapshot.counts?.inventorySources ?? 0)),
      valueLine("Templates", String(snapshot.counts?.templates ?? 0)),
    );
    elements.workspaceContent.append(contentSection("Local product", overview));
    const reset = node("div", "native-notice native-notice-warning product-data-reset-panel");
    reset.append(
      icon("warning-circle", "native-notice-icon"),
      node("div", "", "Delete all local product data and return to the empty first-run state."),
    );
    const resetButton = node("button", "native-button", "Delete product data…");
    resetButton.type = "button";
    markWebAction(resetButton);
    resetButton.addEventListener("click", () => openProductDataResetDialog(resetButton));
    reset.append(resetButton);
    elements.workspaceContent.append(contentSection("Product data", reset));
    return;
  }

  if (["agents", "runtime", "terminal"].includes(section.id)) {
    elements.workspaceContent.append(contentSection(section.label, renderSettingsValues(section.settings || [])));
    return;
  }

  if (section.id === "adapters") {
    const adapters = node("div", "native-adapter-list");
    for (const adapter of snapshot.adapters || []) {
      const row = node("div", "native-adapter-row");
      const details = [adapter.executable, adapter.version]
        .filter((value) => typeof value === "string" && value.length)
        .join(" · ");
      const identity = node("span", "", adapter.label);
      if (details) identity.title = details;
      row.append(identity);
      row.append(node(
        "span",
        adapter.detected ? "native-status is-ready" : "native-status",
        adapter.status || (adapter.detected ? "Available" : adapter.declared ? "Not detected" : "Not configured"),
      ));
      adapters.append(row);
    }
    elements.workspaceContent.append(contentSection("Available adapters", adapters.childElementCount ? adapters : noContent("No adapters", "No AI adapter is declared in this local product.", "info")));
    return;
  }

  const advanced = node("div", "settings-action-grid");
  const actions = [
    ["Configuration summary", "info", NATIVE_ACTION_CANDIDATES.showConfiguration],
    ["Configuration keys", "file-text", NATIVE_ACTION_CANDIDATES.configurationKeys],
    ["Read setting", "magnifying-glass", NATIVE_ACTION_CANDIDATES.readSetting],
    ["Configuration selection", "file-text", NATIVE_ACTION_CANDIDATES.configurationSelection],
    ["Validate configuration", "check-circle", NATIVE_ACTION_CANDIDATES.validateSettings],
    ["Reset configuration…", "circle-notch", NATIVE_ACTION_CANDIDATES.resetSetting],
    ["Local host", "globe", NATIVE_ACTION_CANDIDATES.hostStatus],
  ];
  for (const [label, iconName, candidates] of actions) advanced.append(nativeActionButton(label, iconName, candidates));
  elements.workspaceContent.append(contentSection("Advanced tools", advanced));
}

function renderSettingsValues(settings) {
  const values = node("dl", "native-settings-list");
  for (const setting of settings) {
    const row = node("div", "native-setting-row");
    row.append(valueLine(setting.label, setting.value, { mono: false }));
    const settingActions = node("div", "native-interface-actions");
    settingActions.append(
      nativeActionButton("Edit", "pencil-simple", NATIVE_ACTION_CANDIDATES.editSetting, { key: setting.key, setting: setting.key, value: setting.value }),
      nativeActionButton("Reset", "circle-notch", NATIVE_ACTION_CANDIDATES.resetSetting, { key: setting.key, setting: setting.key }),
    );
    row.append(settingActions);
    values.append(row);
  }
  return values;
}

function selectDomainEntity(view, selection) {
  if (!guardWebAction({ notify: false })) return;
  cancelProfileRequest();
  if (state.webView === view && state.activeWorkspaceScrollKey) {
    rememberWorkspaceScroll(view, state.activeWorkspaceScrollKey);
  }
  nativeState().domainSelections[view] = { ...nativeState().domainSelections[view], ...selection };
  const routeSelection = {};
  if (view === "agentManager") routeSelection.agent = selection.agent;
  if (view === "inventory") Object.assign(routeSelection, {
    source: selection.source,
    inventoryGroup: selection.group,
  });
  if (view === "templates") routeSelection.template = selection.templateKey;
  if (view === "settings") routeSelection.setting = selection.setting;
  setDomainRoute(routeSelection);
  if (isCompactSidebarViewport()) setSidebarCollapsed(true);
  renderDomainView();
  elements.workspaceContent.querySelector(".native-entity-header, .native-empty-state")?.focus?.({ preventScroll: true });
}

function capabilityFor(candidates) {
  const values = Array.isArray(candidates) ? candidates : [candidates];
  return values
    .map((id) => state.capabilities.find((capability) => capability.id === id && capability.enabled))
    .find(Boolean) || null;
}

function semanticActionLabel(descriptor) {
  return state.activeActionLabel || NATIVE_ACTION_LABELS[descriptor?.id] || "Continue";
}

function prefillActionFields(form, values) {
  if (!values || typeof values !== "object") return;
  const normalized = (value) => String(value || "").replace(/[^a-z0-9]/gi, "").toLocaleLowerCase();
  const aliasValues = new Map(Object.entries(values).map(([key, value]) => [normalized(key), value]));
  for (const control of form.querySelectorAll("input[data-field-id], select[data-field-id], textarea[data-field-id]")) {
    const id = normalized(control.dataset.fieldId || control.name);
    const candidates = [id];
    if (/agent/.test(id)) candidates.push("agentid");
    if (/source|inventory/.test(id)) candidates.push("sourceid");
    if (/template/.test(id)) candidates.push("templateid");
    if (/package/.test(id)) candidates.push("packageid");
    if (/version/.test(id)) candidates.push("version");
    if (/folder/.test(id)) candidates.push("folderid");
    if (/object/.test(id)) candidates.push("objectid");
    if (/setting|key/.test(id)) candidates.push("key");
    if (/path.*url|source/.test(id)) candidates.push("source", "pathorurl");
    const matched = candidates.map((candidate) => aliasValues.get(candidate)).find((value) => value !== undefined && value !== null);
    if (matched === undefined) continue;
    if (control.type === "checkbox") {
      control.checked = matched === true || matched === "true";
      control.dispatchEvent(new Event("change", { bubbles: true }));
    } else if (control.type !== "file" && control.type !== "password") {
      const updateChoice = WEB_COMBOBOX_UPDATERS.get(control);
      if (updateChoice) updateChoice(String(matched));
      else {
        control.value = String(matched);
        control.dispatchEvent(new Event("change", { bubbles: true }));
      }
    }
  }
}

function openContextAction(candidates, { label = "", prefill = {}, trigger = null, worldLock = null } = {}) {
  if (!guardWebAction()) return;
  if (Array.isArray(candidates) && candidates.includes("__object_interface__")) {
    const section = elements.workspaceContent.querySelector(".native-object-interface");
    section?.scrollIntoView({ behavior: "smooth", block: "start" });
    return;
  }
  const descriptor = capabilityFor(candidates);
  if (!descriptor) {
    showToast("This control is not available in the current local product.");
    announce("This control is not available in the current local product.");
    return;
  }
  cancelWebActivity();
  state.controllerTranscript = [];
  state.selectedOperationID = descriptor.id;
  state.activeActionLabel = label || NATIVE_ACTION_LABELS[descriptor.id] || "Continue";
  state.actionWorldLock = isExactID(worldLock) ? worldLock : null;
  state.actionReturnFocus = trigger || (document.activeElement instanceof HTMLElement ? document.activeElement : null);
  elements.actionBackdrop.hidden = false;
  renderOperation(descriptor, descriptor.id === "agentProfileSet" ? prefill.agentID : null);
  const form = elements.operationDetail.querySelector("form");
  if (form) prefillActionFields(form, prefill);
  elements.actionDialog.focus({ preventScroll: true });
}

function closeActionSheet({ restoreFocus = true } = {}) {
  if (!elements.actionBackdrop || elements.actionBackdrop.hidden) return;
  window.clearInterval(state.productDataResetTimer);
  state.productDataResetTimer = null;
  cancelProductDataResetChallenge();
  state.productDataResetSequence += 1;
  window.clearInterval(state.inventoryScopeMoveTimer);
  state.inventoryScopeMoveTimer = null;
  cancelInventoryScopeMoveChallenge();
  state.inventoryScopeMoveSequence += 1;
  window.clearInterval(state.worldCellMutationTimer);
  state.worldCellMutationTimer = null;
  cancelWorldCellMutationChallenge();
  state.worldCellMutationSequence += 1;
  state.worldObjectIndexSequence += 1;
  state.worldObjectIndexLoading = false;
  state.worldObjectIndexPage = null;
  cancelWebActivity();
  clearSensitiveFields();
  elements.actionBackdrop.hidden = true;
  clearNode(elements.operationDetail);
  elements.operationDetail.hidden = true;
  const returnFocus = state.actionReturnFocus;
  state.actionReturnFocus = null;
  if (returnFocus?.hasAttribute("aria-expanded")) {
    returnFocus.setAttribute("aria-expanded", "false");
  }
  state.activeActionLabel = null;
  state.actionWorldLock = null;
  if (restoreFocus && returnFocus?.isConnected) returnFocus.focus({ preventScroll: true });
}

function renderOperation(descriptor, profileAgentID = null) {
  elements.operationDetail.hidden = false;
  elements.operationDetail.tabIndex = -1;
  clearNode(elements.operationDetail);
  state.privateRevealed = false;
  appendActionHeading(semanticActionLabel(descriptor), descriptor.summary);
  if (descriptor.mode === "privateViewer" || descriptor.mode === "download") {
    const notice = node("section", "prepared-panel private-data-warning");
    notice.append(node("h3", "", "Private local data"), node("p", "", "Review and save this local information only where you intend to protect it."));
    elements.operationDetail.append(notice);
  }
  const form = node("form", "operation-form");
  form.noValidate = true;
  form.dataset.operationId = descriptor.id;
  appendWorldField(form, descriptor);
  for (const field of descriptor.fields) appendGeneratedField(form, descriptor, field, profileAgentID);
  const status = node("p", "inline-status");
  status.setAttribute("role", "status");
  status.setAttribute("aria-live", "polite");
  const actions = node("div", "operation-actions");
  const primary = node("button", "action-button", descriptor.mode === "confirmation" ? "Review" : "Continue");
  primary.type = "submit";
  markWebAction(primary);
  actions.append(primary);
  const cancel = node("button", "secondary-button", "Cancel");
  cancel.type = "button";
  cancel.addEventListener("click", () => closeActionSheet());
  actions.append(cancel);
  form.append(status, actions);
  form.addEventListener("submit", (event) => submitWebOperation(event, descriptor));
  elements.operationDetail.append(form);
}

function renderPreparedConfirmation(form, descriptor, plan, status) {
  form.querySelector(".prepared-panel")?.remove();
  if (!plan || typeof plan.planID !== "string" || plan.operationID !== descriptor.id) throw new Error("The prepared action response was invalid. Refresh and try again.");
  const panel = node("section", "prepared-panel");
  panel.append(node("h3", "", "Review changes"), node("p", "", typeof plan.summary === "string" ? plan.summary : "Review this action before confirming it."));
  if (typeof plan.expiresAt === "string") panel.append(node("p", "field-hint", `This review expires ${plan.expiresAt}.`));
  const actions = node("div", "operation-actions");
  const confirm = node("button", "action-button", "Confirm");
  confirm.type = "button";
  markWebAction(confirm);
  const cancel = node("button", "secondary-button", "Cancel");
  cancel.type = "button";
  cancel.addEventListener("click", () => { panel.remove(); status.textContent = "Review cancelled."; });
  confirm.addEventListener("click", async () => {
    if (!guardWebAction()) return;
    const generation = state.webLifecycleGeneration;
    setWebActionBusy(confirm, true);
    cancel.disabled = true;
    status.textContent = "Applying…";
    const controller = new AbortController();
    try {
      state.webRequest = controller;
      const result = await fetchWebCapability(
        "/api/v1/web/commit",
        { planID: plan.planID, confirmed: true },
        controller.signal,
        generation,
      );
      requireWebGeneration(generation);
      if (state.webRequest === controller) state.webRequest = null;
      panel.remove();
      if (result.download) beginDownload(result);
      else renderWebResult(descriptor, result);
      await refreshWebTargets(descriptor, result, { generation });
      requireWebGeneration(generation);
      status.textContent = "Changes applied.";
    } catch (error) {
      if (error?.name !== "AbortError") {
        status.textContent = error?.message || webErrorMessage(0);
        status.classList.add("is-error");
      }
      setWebActionBusy(confirm, false);
      cancel.disabled = false;
    } finally {
      if (state.webRequest === controller) state.webRequest = null;
    }
  });
  actions.append(confirm, cancel);
  panel.append(actions);
  form.append(panel);
  status.textContent = "Review the changes before confirming.";
  confirm.focus();
}

function renderWebResult(descriptor, result, { secret = "" } = {}) {
  elements.operationDetail.querySelector(".result-viewer")?.remove();
  const viewer = node("section", "result-viewer");
  const accepted = result?.accepted !== false;
  viewer.append(node("h3", "", accepted ? "Completed" : "Not completed"));
  const append = (label, value, className = "") => {
    if (typeof value !== "string" || !value) return;
    const safe = secret ? value.split(secret).join("[redacted]") : value;
    const block = node("div", "result-block");
    block.append(node("span", "result-block-label", label), node("pre", `result-code ${className}`.trim(), safe));
    viewer.append(block);
  };
  append("Output", result?.standardOutput);
  append("Details", result?.standardError, "result-error");
  if (viewer.children.length > 1) elements.operationDetail.append(viewer);
}

async function refreshWebTargets(descriptor, result) {
  if (result?.accepted === false) return;
  const targets = new Set((Array.isArray(result?.refreshTargets) ? result.refreshTargets : descriptor.refreshTargets || []).filter(Boolean));
  const nativeView = state.webView;
  if (DOMAIN_ENDPOINTS[nativeView]) await loadDomainSnapshot(nativeView, { quiet: true });
  if (targets.has("world")) {
    const route = state.webView === "world" ? currentRoute() : state.lastWorldRoute || {};
    await loadWorld({ route, mode: "preserve-camera", quiet: true, suppressUnavailable: true, synchronizeRoute: state.webView === "world" });
  }
}

async function loadCapabilities({ preserveSelection = true } = {}) {
  state.capabilitiesRequest?.abort?.();
  const controller = new AbortController();
  const lifecycleGeneration = state.webLifecycleGeneration;
  const generation = state.capabilitiesGeneration + 1;
  state.capabilitiesGeneration = generation;
  state.capabilitiesRequest = controller;
  state.capabilitiesError = null;
  state.capabilitiesErrorCode = null;
  state.capabilitiesErrorRequestID = null;
  try {
    const payload = await requestJSON("/api/v1/web/capabilities", {
      signal: controller.signal,
      generation: lifecycleGeneration,
    });
    requireWebGeneration(lifecycleGeneration);
    if (
      !strictWebObject(payload)
      || Object.keys(payload).sort().join(",") !== "capabilities"
      || !Array.isArray(payload.capabilities)
      || payload.capabilities.length > 512
    ) throw responseInvalidError();
    const unique = new Map();
    for (const raw of payload.capabilities) {
      const capability = normalizedCapability(raw);
      if (!capability) throw responseInvalidError();
      if (unique.has(capability.id)) throw responseInvalidError();
      unique.set(capability.id, capability);
    }
    if (state.capabilitiesGeneration !== generation || state.capabilitiesRequest !== controller) return;
    state.capabilities = Array.from(unique.values());
    state.capabilitiesLoaded = true;
    if (!preserveSelection && state.webView === "world") state.selectedOperationID = null;
  } catch (error) {
    if (error?.name === "AbortError" || error?.code === "stale") return;
    if (!webGenerationCurrent(lifecycleGeneration) || state.capabilitiesGeneration !== generation || state.capabilitiesRequest !== controller) return;
    state.capabilitiesLoaded = true;
    state.capabilitiesError = error?.code === "hostOffline"
      ? "hostOffline"
      : error?.code === RESPONSE_INVALID_ERROR_CODE
        ? RESPONSE_INVALID_ERROR_CODE
        : "unavailable";
    state.capabilitiesErrorCode = publicWebErrorCode(error?.publicCode)
      || publicWebErrorCode(error?.code)
      || (state.capabilitiesError === "unavailable" ? "projection_unavailable" : state.capabilitiesError);
    state.capabilitiesErrorRequestID = boundedRequestID(error?.requestID);
    state.capabilities = [];
  } finally {
    if (state.capabilitiesRequest === controller) state.capabilitiesRequest = null;
  }
  if (webGenerationCurrent(lifecycleGeneration) && state.capabilitiesGeneration === generation) renderHelpResults();
}

function switchWebView(view, { historyMode = "push", focusMain = false } = {}) {
  // A direct management projection can still explain the host-offline state
  // and offer a reopen/retry path. Only an actively bootstrapping host blocks
  // the view transition itself.
  if (!guardWebAction({ notify: false })
    && state.webLifecycle !== WEB_LIFECYCLE_STATES.hostOffline) return;
  if (view === "packages") view = "inventory";
  if (!ROUTABLE_WEB_VIEWS.includes(view)) view = "world";
  nativeState();
  const previousView = state.webView;
  if (previousView !== "world" && previousView !== view && state.activeWorkspaceScrollKey) {
    rememberWorkspaceScroll(previousView, state.activeWorkspaceScrollKey);
  }
  if (state.webView === "world" && view !== "world") {
    setLiveMap(null);
    stopFollowPolling();
    rememberWorldRoute();
  }
  cancelDomainRequests();
  closeActiveSurface({ restoreFocus: false });
  closeHelp({ restoreFocus: false });
  closeActionSheet({ restoreFocus: false });
  closeTemplateCreateDialog({ restoreFocus: false, force: true });
  cancelWebActivity();
  clearSensitiveFields();
  state.webView = view;
  const isWorld = view === "world";
  elements.workspaceMain.dataset.view = view;
  elements.workspaceMain.classList.toggle("is-template-view", view === "templates");
  elements.worldMain.hidden = !isWorld;
  elements.workspaceMain.hidden = isWorld;
  elements.worldContextPicker.hidden = !isWorld;
  elements.sidebarScroll.hidden = !isWorld;
  elements.domainSidebar.hidden = isWorld;
  if (previousView !== view) elements.domainSearch.value = "";
  const searchLabel = {
    agentManager: "Search agents",
    inventory: "Search inventory",
    templates: "Search templates",
    settings: "Search settings",
  }[view] || "Search";
  elements.domainSearch.placeholder = searchLabel;
  elements.domainSearch.setAttribute("aria-label", searchLabel);
  if (isCompactSidebarViewport()) setSidebarCollapsed(true);
  const meta = WEB_VIEW_META[view] || WEB_VIEW_META.world;
  const appTriggerLabel = elements.appViewTrigger.querySelector(".control-label");
  const appTriggerIcon = elements.appViewTrigger.querySelector(".control-icon");
  appTriggerLabel.textContent = meta.label;
  appTriggerIcon.src = `/icons/phosphor/${meta.icon}.svg`;
  elements.appViewTrigger.setAttribute("aria-label", `Choose mikrokhoros Web view. Current view: ${meta.label}`);
  document.title = `mikrokhoros · ${meta.label}`;
  for (const row of elements.appViewMenu.querySelectorAll("[data-app-view]")) {
    const selected = row.dataset.appView === view;
    row.classList.toggle("is-selected", selected);
    row.setAttribute("aria-checked", selected ? "true" : "false");
    row.querySelector(".menu-check")?.toggleAttribute("hidden", !selected);
  }
  for (const link of elements.primaryNavigation.children) {
    link.setAttribute("aria-current", link.dataset.view === view ? "page" : "false");
  }
  elements.settingsButton.setAttribute("aria-current", view === "settings" ? "page" : "false");
  if (historyMode) {
    if (isWorld) {
      const remembered = state.lastWorldRoute || {};
      updateRoute({ world: remembered.world, container: remembered.container }, historyMode);
    } else {
      const current = currentRoute();
      const nextRoute = current.view === view
        ? { ...current, view }
        : { view };
      updateRoute(nextRoute, historyMode);
    }
  }
  if (isWorld) {
    if (state.following && previousView !== "world") scheduleFollowPoll();
    state.selectedOperationID = null;
    // A direct management link has no World projection yet. History navigation
    // and explicit object links already load their own destination.
    if (historyMode && !state.snapshot && webActionsAllowed()) {
      void loadWorld({ route: currentRoute(), mode: "reset-human" });
    } else {
      window.setTimeout(renderWorld, 0);
    }
    return;
  }
  const snapshot = domainSnapshotFor(view);
  nativeState().domainSelections[view] = domainSelectionFromRoute(view, snapshot);
  renderDomainView();
  loadDomainSnapshot(view, { quiet: true });
  if (focusMain) elements.workspaceContent.focus?.({ preventScroll: true });
}

function openWorldActions(operationID = null) {
  if (!guardWebAction()) return;
  const descriptor = operationID ? capabilityFor([operationID]) : null;
  if (descriptor) {
    openContextAction([descriptor.id], { label: NATIVE_ACTION_LABELS[descriptor.id] || "Continue" });
    return;
  }
  const worldID = state.snapshot?.selectedWorldID;
  if (!isExactID(worldID)) {
    showToast("Choose a World first.");
    return;
  }
  openManagementDialog({
    title: "World details",
    summary: "Manage the exact selected World. Each action keeps its own review and privacy boundary.",
    trigger: elements.viewTrigger,
  });
  const list = node("div", "management-contract-list world-details-actions");
  const actions = [
    ["Make current", "globe", "worldUse"],
    ["Rename", "pencil-simple", "worldRename"],
    ["Inspect private state", "info", "worldInspect"],
    ["Export private journal", "arrow-square-out", "worldExport"],
    ["Delete", "trash", "worldDelete"],
  ];
  for (const [label, iconName, capabilityID] of actions) {
    const button = node("button", "management-contract-card world-detail-action");
    button.type = "button";
    markWebAction(button);
    button.append(icon(iconName, "control-icon"), node("span", "", label));
    button.addEventListener("click", () => openContextAction(
      [capabilityID],
      { label, prefill: { worldID }, trigger: button },
    ));
    list.append(button);
  }
  elements.operationDetail.append(list);
}

function capabilitiesUnavailableTopic() {
  if (!["unavailable", RESPONSE_INVALID_ERROR_CODE].includes(state.capabilitiesError)) return null;
  return {
    title: "Actions unavailable",
    summary: state.capabilitiesError === RESPONSE_INVALID_ERROR_CODE
      ? RESPONSE_INVALID_MESSAGE
      : "The local action catalog could not load. Retry to try again.",
    capabilityError: true,
    publicCode: state.capabilitiesError === RESPONSE_INVALID_ERROR_CODE
      ? "response_invalid"
      : publicWebErrorCode(state.capabilitiesErrorCode) || "projection_unavailable",
    requestID: boundedRequestID(state.capabilitiesErrorRequestID),
  };
}

function renderHelpResults() {
  if (!elements.helpResults) return;
  const query = elements.helpSearch.value.trim().toLocaleLowerCase();
  const capabilityFailure = capabilitiesUnavailableTopic();
  const topics = [
    { title: "Open help", summary: "Open this searchable reference from anywhere outside an editing field.", command: "/" },
    { title: "Close an overlay", summary: "Close Help, menus, dialogs, inspectors, and contextual actions.", command: "Escape" },
    { title: "Navigate the map", summary: "Drag or use the arrow keys to pan. Zoom with + and −. Press 0 to return to the origin at 100%.", command: "Arrow keys · + · − · 0" },
    { title: "Inspect a cell", summary: "Open the menu for the current map position.", command: "Enter · Space" },
    { title: "Inspect the last cell", summary: "Select Output, Agent or Object. Press C to keep or release the selected detail.", command: "1 · 2 · 3 · C" },
    ...(capabilityFailure ? [capabilityFailure] : []),
    ...state.capabilities.map((descriptor) => ({
      title: NATIVE_ACTION_LABELS[descriptor.id] || descriptor.command || formatKey(descriptor.id),
      summary: descriptor.summary || descriptor.fields.map((field) => field.help).filter(Boolean).join(" "),
      command: descriptor.command,
      descriptor,
    })),
  ].filter((topic) => {
    const fields = topic.descriptor?.fields.map((field) => `${field.label} ${field.help} ${field.syntax}`).join(" ") || "";
    return !query || `${topic.title} ${topic.summary} ${topic.command} ${fields}`.toLocaleLowerCase().includes(query);
  });
  clearNode(elements.helpResults);
  for (const topic of topics) {
    const actionable = Boolean(topic.descriptor?.enabled);
    const item = node(actionable ? "button" : "article", "help-topic");
    if (topic.capabilityError) item.classList.add("help-topic-status");
    if (actionable) {
      item.type = "button";
      markWebAction(item);
      item.addEventListener("click", () => {
        closeHelp({ restoreFocus: false });
        if (topic.descriptor.view !== "world" && topic.descriptor.view !== "help") switchWebView(topic.descriptor.view);
        openContextAction([topic.descriptor.id], { label: NATIVE_ACTION_LABELS[topic.descriptor.id] || "Continue", trigger: elements.helpButton });
      });
    }
    item.append(node("h2", "", topic.title));
    if (topic.summary) item.append(node("p", "", topic.summary));
    if (topic.capabilityError) {
      const actions = node("div", "help-topic-actions");
      const retry = node("button", "native-button", "Retry");
      retry.type = "button";
      markWebAction(retry);
      retry.addEventListener("click", async (event) => {
        event.stopPropagation();
        retry.disabled = true;
        try {
          await loadCapabilities();
        } finally {
          if (retry.isConnected) retry.disabled = false;
        }
      });
      actions.append(retry);
      if (topic.publicCode) actions.append(node("span", "help-topic-code", topic.publicCode));
      if (topic.requestID) actions.append(node("code", "help-topic-reference", `Request ${topic.requestID}`));
      item.append(actions);
    }
    if (topic.descriptor && !topic.descriptor.enabled) {
      item.append(node("span", "native-chip", "CLI only"));
    }
    if (topic.command) item.append(node("code", "", topic.command));
    elements.helpResults.append(item);
  }
  elements.helpEmpty.hidden = Boolean(topics.length);
}

function setupInteractions() {
  setupBaseInteractions();
  for (const control of [
    elements.addAgentButton,
    elements.worldCreateSubmit,
    elements.agentChoiceTrigger,
    elements.agentAutoAdapt,
    elements.agentAddSubmit,
    elements.workspaceRefresh,
  ]) markWebAction(control);
  elements.domainSearch.addEventListener("input", searchCatalog);
  elements.actionDialogClose.addEventListener("click", () => closeActionSheet());
  elements.actionBackdrop.addEventListener("pointerdown", (event) => {
    if (event.target === elements.actionBackdrop) closeActionSheet();
  });
  elements.workspaceRefresh.addEventListener("click", async () => {
    if (!guardWebAction()) return;
    if (!DOMAIN_ENDPOINTS[state.webView]) return;
    const generation = state.webLifecycleGeneration;
    elements.workspaceRefresh.disabled = true;
    try {
      await Promise.all([loadCapabilities(), loadDomainSnapshot(state.webView)]);
      if (!webGenerationCurrent(generation)) return;
    } finally {
      if (webGenerationCurrent(generation)) elements.workspaceRefresh.disabled = false;
    }
  });
  document.addEventListener("keydown", (event) => {
    if (elements.actionBackdrop.hidden) return;
    // A portaled SDK menu lives outside the dialog DOM tree but still belongs
    // to its focused field. Escape dismisses that topmost surface first;
    // only a second Escape may close the containing action dialog.
    if (event.key === "Escape" && state.activeSurface
      && elements.actionDialog.contains(state.activeSurface.trigger)) {
      event.preventDefault();
      event.stopImmediatePropagation();
      closeActiveSurface();
      return;
    }
    if (event.key === "Escape" && state.webCombobox) {
      event.preventDefault();
      event.stopImmediatePropagation();
      closeWebCombobox({ restoreFocus: true });
      return;
    }
    if (event.key === "Escape" && state.webAutocomplete) {
      event.preventDefault();
      event.stopImmediatePropagation();
      closeWebAutocomplete({ restoreFocus: true });
      return;
    }
    if (event.key === "Tab") {
      trapModalFocus(event, elements.actionDialog);
      return;
    }
    if (event.key === "Escape") {
      event.preventDefault();
      event.stopImmediatePropagation();
      closeActionSheet();
    }
  }, true);
}

start();
