# mikrokhoros Web UX decisions

Archived August rationale. See the [current Web interface](web-interface.md).
Reviewed: 2026-08-30

This document records why mikrokhoros Web is organized as it is. Product
behavior remains authoritative in `design.md`, security boundaries in `security.md`,
visual rules in `ui-design.md`, and live operations in the exhaustive command
catalog. The products below are interaction references, not mikrokhoros domain or
visual-design dependencies.

## Plain local endpoint

`khoros web` prints one exact `127.0.0.1:<port>/` endpoint. The browser opens
that endpoint directly; reload, deep-link, additional-tab, and separate-profile
behavior are ordinary browser navigation and require no launch token, browser
session, or cookie. The server validates the exact loopback Host and same-origin
Origin, but this is a trusted local boundary: any process that can reach the
listener is trusted. The listener must never be proxied, forwarded, tunneled, or
exposed beyond the local machine. Internal one-shot plan IDs and authority checks
exist only to prevent mutation replay; they are not Web access credentials.

## Association model

| Reference pattern | mikrokhoros relationship | Adopted rule |
| --- | --- | --- |
| VS Code keeps a dominant editor, a primary sidebar, a searchable Command Palette, and a movable bottom Panel for Output and Terminal content. | A world is the dominant spatial work surface; human commands and their output are supporting tools. | World retains the canvas, the catalog-derived command field floats at its bottom edge, and Output, Agent, and Object context share one resizable and minimizable panel. Commands stay searchable and keyboard reachable. |
| Blender divides task work into Areas and gives each editor a prominent main Region with contextual Regions around it. | World, Agent Manager, Inventory, and Templates are different kinds of work, while selected objects and command output are contextual. | Each primary view has one dominant work region. Contextual information uses bounded panels and overlays instead of permanently subdividing every view. |
| Godot's Inspector follows the selected object and renders the properties that object exposes, with search and grouped sections. | mikrokhoros Object SDK artifacts declare `ObjectManagementInterface`; their identity supplies data and behavior rather than host-authored product screens. | Selecting an object opens one host-owned, schema-rendered interface. The host owns controls, validation, focus, confirmation, and encoding; artifact-specific screens are not hard-coded. |
| Home Assistant distinguishes devices from their entities and organizes large user-owned collections with explicit areas, labels, filters, and selectors. | Agent identities, Inventory sources, SDK artifacts, templates, deployed objects, and exact worlds have different ownership and lifecycle scopes. | Agent Manager remains a user-global identity catalog. Inventory remains a user-global source catalog with explicit General and World scopes. World presence never replaces either global catalog. |
| Backstage presents a centralized catalog of typed entities and their relationships, while a template describes both parameters and steps. | SDK artifacts and trusted templates are global definitions; applying or deploying them creates or changes exact-world state. | Templates is the human-facing global catalog. Package artifacts remain internal runtime material and are not a Web destination. A world selector appears inside an action only when that action needs an exact target. Neither view owns a persistent world picker. |
| Grafana alert history combines a scoped event list, filters, expandable detail, and a live operational view. | Runtime events belong to one exact world and can be listed, inspected, or followed. | Human Notifications are a quick exact-world preview. The World interface exposes notification history and an explicit follow mode with bounded output and clear start/stop state; legacy report records are storage compatibility only. |
| A property inspector distinguishes declared affordances from live private state. | Object SDK artifacts declare field/action/view/notification metadata while Inventory holds source configuration, credential references, readiness, and capability grants. | The generic interface appears only after selecting one exact source or World object. Inventory exposes Config; World exposes Using. Host controls render only bounded declared types, bounds, choices, browser-safe ordered action inputs, recursively typed result schemas, and Notification contracts; source values and credentials remain absent. A path-bearing contract keeps metadata visible while its actions and views are CLI-only. |
| Operational dashboards expose a safe retry only when the system can prove work is pending. | Agent notifications and provider state are private runtime data. | Agent Manager receives only a bounded content-free pending-work count and a derived retry availability flag. The Retry control appears only for an active profiled agent with pending work. |

## Shared web workspace frame

Domain pages carry different data densities, but they share one browser surface.
After the sidebar, every non-World view shares a workspace column bounded by
`--workspace-column-max: 1080px` and an inline gutter of
`clamp(18px, 2.4vw, 36px)`. Its title/action header, transient state, and scrollable
content therefore align on the same left and right edges. Compact pages use this
frame without adding a narrower nested column.

Detail hierarchy is established with a 16px section cadence, 8px between paired
fields or controls, and 6px from a label to its immediate supporting content. This
keeps selection, status, and typography legible without per-view horizontal nudges.

The shape system has one smooth non-circular construction:
`--smooth-corner: superellipse(1.78)`. It applies to every non-circular
`border-radius`, including `--pill-radius` capsules and their clipped transparent
Project Genie layers. The three semantic circle/dot selectors use `round`; original
Identity Shape SVGs and masks preserve their project-owned
silhouettes.

The interaction references are the official [VS Code user-interface guide](https://code.visualstudio.com/docs/editing/userinterface), [VS Code custom-layout guide](https://code.visualstudio.com/docs/configure/custom-layout), [Command Palette guidance](https://code.visualstudio.com/api/ux-guidelines/command-palette), [Blender Areas](https://docs.blender.org/manual/en/4.5/interface/window_system/areas.html) and [Regions](https://docs.blender.org/manual/en/4.5/interface/window_system/regions.html), [Godot Inspector](https://docs.godotengine.org/en/stable/tutorials/editor/inspector_dock.html), [Home Assistant organization](https://www.home-assistant.io/docs/organizing/) and [entity model](https://www.home-assistant.io/docs/configuration/entities_domains/), [Grafana alert history](https://grafana.com/docs/grafana/latest/alerting/monitor-status/view-alert-state-history/), the [Backstage catalog](https://backstage.io/docs/features/software-catalog/) and [system model](https://backstage.io/docs/features/software-catalog/system-model/), [Unity Scene view](https://docs.unity3d.com/Manual/UsingTheSceneView.html), [Unreal Editor modes](https://dev.epicgames.com/documentation/en-us/unreal-engine/level-editor-modes-in-unreal-engine), [Raycast menu bar commands](https://developers.raycast.com/api-reference/user-interface), [Kubernetes Dashboard](https://kubernetes.io/docs/tasks/access-application-cluster/web-ui-dashboard/), and [Headlamp plugins](https://headlamp.dev/docs/latest/development/plugins/). These sources were reviewed on 2026-08-30. They provide association patterns for spatial work, persistent context, typed inspection, scoped status, catalog-versus-instance separation, and bounded extension surfaces; mikrokhoros adopts the interaction relationships while retaining its own object protocol and visual language.

## Product information architecture

The mikrokhoros Web menu contains exactly four human destinations, in this order:

1. World
2. Agent Manager
3. Inventory
4. Templates

Settings is fixed in the sidebar footer. Help is a global overlay generated from the
same command contract as contextual execution. It is the searchable full command
reference. Only World owns a persistent world picker.

World is a spatial editor. Its sidebar shows My view, the stable active-agent roster,
Inventory, and pinned exact objects. The map remains the primary region. Agent and
object selection changes contextual information without creating parallel domain
models. The command field uses the same catalog, parser, defaults, validation, and
execution path as the CLI, while the browser supplies trusted product and exact-world
context. The bounded dock is immediate exact-world tooling. World management and
object operations stay with their selected context while Help remains the complete
command reference.

Each primary view owns a single scrolling workspace, while the World sidebar middle
and each domain sidebar content region scroll independently beneath fixed local
chrome. This preserves stable navigation and a dominant work region without nested
competing scroll areas. Scroll restoration is page memory keyed to the open view and
selected entity, keeping revisit continuity without turning reading position into
product state. On desktop, a restrained edge separator resizes the expanded sidebar
as a presentation-only hint; its soft blurred boundary preserves one continuous warm
field between navigation and work surface.

Agent Manager is the user-global identity catalog. It distinguishes a user-owned
identity, its optional one-world assignment, and the presence of its concrete agent
inside that world. Exact-world placement is collected only for operations that need
it. Lifecycle equipment is read-only linking to the exact object interface; Wallet,
Messenger, and object management remain with the selected object. Retry is a compact
contextual action only when the projection reports both a profile and safe pending
work; no notification content is displayed here.

Inventory is the user-global source catalog. Its sidebar starts with General and then
the managed Worlds; each scope presents a grid of object sources. A World scope may
contain a source moved directly from General or a source created through Duplicate.
Source Config, credentials, capabilities, actions, and views remain attached to the
selected source.
An untouched World source inherits from General; an explicit override is local and
“Use from General” restores inheritance. The human operation is Duplicate; fork is
internal provenance. A selected source makes its readiness gaps, template lineage,
world binding, requested/granted capabilities, and declared contract legible without
revealing configuration values or credential material. World-local Using is never
shown as an Inventory tab.

World object interfaces own Using. A Marketplace instance starts with no stock
entries; a human adds a source and sets its price, target stock, and lifetime total
cap in that World's Using surface. Stock is world-local and refill is immediate when
the saleable level falls below the target. Human-facing status and follow-up are
Notifications; legacy report records, if present in storage, are compatibility data
and are not a second Web concept.

Install in World and World Using changes that span Inventory and a World are
host-mediated product transactions: both sides commit together or the action returns
a recoverable error. The browser does not present an internal source or stock rule as
successful before that transaction commits.

Templates is the global human catalog. Its composition table makes every root or
owned object and requested placement visible; SDK/package identifiers are internal
lineage/compatibility metadata, not a separate browser destination. Definition rows
use the neutral Phosphor Cube because canonical identity belongs to an instantiated
object. Status,
application, and repair are exact-world actions and therefore contain their target
selector in the action form; Create World is compact overflow work. Package and
restock commands, when retained for migration or compatibility, remain internal
paths and do not become Web navigation.

Settings owns product status, configuration, validation, diagnostics, adapters, and
the running local-host projection. Running `web` from within mikrokhoros Web is
represented as current host status rather than recursive host creation.

Each non-World destination reads a purpose-built bounded projection at
`/api/v1/agents`, `/api/v1/inventory`, `/api/v1/templates`, or
`/api/v1/settings`. These projections make the domain hierarchy and detail visible before
an action is chosen. They contain only renderable summaries; command results are not
reused as the browser’s source of truth.

Each route initializes its own projection and remains usable when another domain is
loading or unavailable. A failed World refresh retains the last usable exact-world
snapshot, marks that World scope as stale, and offers retry without clearing
unrelated catalogs. This keeps the user's durable context tuple—World, container,
camera, focus, inspector tab, and panel state—stable while new authoritative data is
requested.

## Contextual actions and command reference

Every live `CommandKind` has one explicit browser policy and one Help reference.
Descriptors retain canonical paths, summaries, field cardinality, safe defaults,
completion kind, history policy, world scope, confirmation mode, and refresh targets.
The browser uses them behind named contextual controls. Typed domain projections
define browser navigation and selected content. The browser sends a capability
identifier and typed field values; it never sends raw process arguments, product
paths, output/color globals, or an executable shell command.

`inventory show` and commands whose terminal output contains a raw administrative
object snapshot are disabled reference entries. Their browser workflows use bounded
domain and exact-object projections instead. If any part of a selected management
contract carries a filesystem path—field, action input or result, view result
schema, or Notification payload—its metadata remains visible while all actions and
views are CLI-only. Configuration-backed views are always CLI-only. Browser mutation
results expose only configuration-key presence, while path-free typed actions and
non-configuration views remain operational. `usingOperationID` is optional opaque
transport metadata and is not a rendered field or browser authority.

The host accepts only bounded field descriptors, ordered typed action inputs, view
metadata, Notification metadata/payloads, and recursively typed result schemas.
Unsupported or oversized keys, collections, secret-bearing scalar results, and
over-deep schemas are omitted atomically. The host supplies all markup, controls,
validation, and encoding, so an object can port its protocol to the CLI and Web
without supplying HTML, CSS, scripts, or browser-specific layout.

Every typed form opens with the persisted or effective current value. `Keep current
value` is the first completion choice, so leaving a field unchanged does not clear or
replace stored data. The same typed autocomplete, dropdown, short/long text, list,
navigation, and object-selector controls are shared with the interactive CLI.

Ordinary finite operations execute in-process against the exact product layout.
Destructive or consequence-bearing operations use prepare and commit so the visible
plan, exact world, normalized values, and persistent product fingerprint are bound to
a short-lived single-use plan and revalidated inside the product lock.
Secret values use a write-only request path and never appear in descriptors,
transcript, history, browser storage, URLs, or returned output. The agent controller accepts only
bounded in-world actions. Notification follow is an explicit cancellable bounded stream
with a visible stop control. Private inspection and export use deliberate
reveal/download modes and a data-sensitivity warning. The Web endpoint itself is
plain loopback access: no launch token, browser session, or cookie is required.

## Accessible interaction rules

Custom comboboxes follow the WAI-ARIA [Combobox Pattern](https://www.w3.org/WAI/ARIA/apg/patterns/combobox/): the trigger has an accessible name and value, the popup is collapsed by default, arrow keys navigate options, Enter commits, and Escape closes without changing the previous value.

Required custom choices use visible trigger-level validation. A missing value keeps
the action surface open, exposes its message, and returns focus to the trigger; the
browser never relies on an inaccessible hidden control to enforce the requirement.

Modal surfaces follow the [Modal Dialog Pattern](https://www.w3.org/WAI/ARIA/apg/patterns/dialog-modal/): background content is inert and visually receded, focus enters the dialog, Tab and Shift-Tab remain contained, Escape closes where safe, a visible close or cancel action is present, and focus returns to the invoking control.

Portaled menus, dialogs, inspectors, and the mobile drawer share the same ownership
and cleanup lifecycle as their invoking surface. Detached portal nodes are removed,
focusable controls stay within the active modal scope, and dismissal restores focus
without leaving an orphaned overlay.

Output, Agent, and Object follow the WAI-ARIA [Tabs Pattern](https://www.w3.org/WAI/ARIA/apg/patterns/tabs/): one tab is active, its panel is labelled, arrow keys move within the tab list, and a keyboard shortcut can select each tab. Context can be frozen so pointer movement does not erase information needed for reading or keyboard operation.

## Validation implications

- Verify each contextual control uses the declared safe execution policy and Help
  presents every command through its searchable reference.
- Verify the typed Agent Manager, Inventory, Templates, and Settings
  projections render domain data without parsing action output or revealing omitted
  private fields.
- Verify every non-World route initializes independently, a failed World refresh
  retains usable scoped data, and unrelated catalogs remain interactive.
- Verify generic object surfaces accept only bounded fields, ordered typed actions,
  declared views/Notifications, and recursive result schemas; path-bearing values
  anywhere in a contract force CLI-only actions and views.
- Verify keyboard-only app navigation, comboboxes, dialogs, tabs, command completion,
  confirmation, notification-follow start/stop, panel/sidebar resizing, minimization, and
  focus restoration.
- Verify each view, selected entity detail, World sidebar middle, and domain sidebar
  content has one independent scroll owner; headers, search/filter controls,
  contextual actions, and Settings remain fixed within their regions.
- Verify sidebar pointer capture/cancel, Arrow keys, Home, End, and `0` honor the
  bounded desktop width, preserve a 480px workspace minimum, and disable resize for
  the collapsed rail and narrow viewports.
- Verify the layout at the reference desktop viewport and a narrow viewport without
  clipping World controls, contextual action sheets, or the fixed Settings
  destination.
- Verify exact-world operations cannot inherit a conflicting route, assignment, or
  browser-supplied global option.
- Verify destructive plans are single-use, expire, and bind to their exact authority,
  fields, target worlds, and persistent-state fingerprint; their opaque IDs are
  replay controls, not Web access credentials.
- Verify credentials are write-only and absent from output, diagnostics, HTML, URLs,
  local storage, history, generated help, and error responses.
- Verify untrusted object data, Notifications, command output, and completion labels render
  only as inert text.
