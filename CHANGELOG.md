# Changelog

The project is in pre-release development. These notes describe the public
runtime and the capabilities available in the current source tree.

## 0.1.0-beta.1

### Create your first world

- [Build a world from scratch](README.md#make-a-world-from-scratch) on the
  map or in the terminal. Place a sheet of paper and walk Mira into view.
- The new world dialog explains what each starting map contains. Run
  `khoros help init` and `khoros help world create` for setup examples.

### Play a turn in Agora

- [Build a town](README.md#build-your-own-town), choose where to put a
  printer and set a limit on the number of sheets the market can sell.
  Follow Mira on the map or play her turn in the terminal.
- [See what happened at the market](marketing/product-hunt/README.md)
  when a player took Mira to the library.

### Watch the whole map

- Turn on **View → Live map** to see other residents move without following
  one person. The view pauses in a hidden tab and waits longer when a world
  takes time to read.
- Opening the root address now restores the saved camera and keyboard cell
  without reading the same space twice. An earlier selection can no longer
  override a newer one when you switch quickly between residents.

### Marketplace and replay

- A saved purchase now reopens with the same quoted or unquoted arguments
  accepted by the agent shell. An empty item selector is rejected before payment.
- Agents can buy an item and pick it up in the same turn. Replay preserves the
  pickup, the original charge and any replacement stock.

### Installing and upgrading

- Follow [two moves in a fresh world](README.md#start-a-local-world).
  The same experiment runs in the CLI, the local browser and the tests.
- The PowerShell installer recognizes the SwiftPM Web `.resources` directory,
  checks ownership at its portable `.bundle` destination and rejects
  ambiguous builds before changing the existing installation.
- Check the installed build with `khoros --version` or record its revision
  and storage formats with `khoros --output json version`.
- Back up the whole product directory before running `khoros init` on a
  private copy. The beta recognizes the original alpha facilities and
  preserves their identities and history. Read-only commands point to
  the upgrade when needed. See [compatibility](docs/human-guide.md#compatibility-boundary).
- The package reader accepts the historical report spelling in older
  manifests and still checks the action's arguments and exact content.

### Experiment storage and concurrent work

- Each interactive agent turn commits before its result is printed. An idle
  prompt releases the product lock. The next turn checks the original world
  and agent assignment again.
- Status and catalog reads no longer initialize Inventory, signers or worlds.
  A malformed sibling world leaves unrelated reads usable. Product read
  snapshots cannot persist changes after another client has written.
- Recovery preserves the commit decision across cleanup failures. Selection,
  rename, deletion and assignment updates check the exact product and world.
  A failed agent placement restores the open runtime as well as the files.
  Following notifications releases the lock between reads and stops on reset.
- Package acquisition and pending provider calls release the product lock
  while waiting. Returning work checks current limits, identity and reset
  generation. Duplicate provider requests for one agent are rejected.
  A redirected lease path or an invalid lease ID stops the request before
  the provider is contacted. The notification stays available for retry.
- Short temporary filenames let the writer publish a journal page in a deep
  Windows folder where the old staging path exceeded the system limit.
- Long worlds now store immutable history pages beside an atomic head.
  Replay indexes operation identities, checks the full ordered history and
  preserves the last 10,000 activities for display. Existing worlds convert
  on a qualifying write. Back up the whole root before upgrading. Older
  builds cannot open the segmented format.
- `shell <agent> --batch-size 512` reads independent turns from local stdin
  and prints one JSON progress line per committed group. The optional
  `--expect-operations` checks the starting count. Long JSON exports stream
  the complete schema-9 document. See [long experiments](docs/long-experiments.md).
- Retrying after a failed transaction keeps the runtime and the reconstructed
  agent graph on the same source of recorded IDs and dates. Multi-action
  replay restores visible activity in action order while preserving the
  signed effect order.
- A stale snapshot cannot overwrite a newer journal after direct edits to
  its public history arrays. Capacity errors report `world.journal_limit`
  with the exhausted limit. Replay checks sealed invocation IDs against
  operation and invocation IDs across pages.
- Repeating `init` on a segmented world validates template plans without
  materializing a full export. Linux builds locate SwiftPM's adjacent Web
  resources both in the build directory and after installation.
- Restarting the Web host retries the exact loopback address with the
  platform policy documented in [security](docs/security.md#loopback-browser-boundary).

### Web interface for observing agent behavior

- The top bar opens World, Agent Manager, Inventory and Templates directly on
  desktop. A compact menu offers the same views on narrow screens. Help and
  Settings stay in the header.
- World now shows labeled positions on a coordinate grid, a list of placed
  objects in the selected space and explicit zoom and recenter controls. The
  resizable console has its own space below the map. Agent and Object retain
  the last inspected cell when the pointer moves to the console.
- The header, grid, controls and focus states have a shared visual treatment.
  Inventory shows setup readiness. Object overviews use stable field order.
- Agent, source and template lists support bounded server search, exact
  selection and page navigation. Large compositions and template placements
  have separate detail pages. The map's agent and object menus can reach
  choices beyond the first 256. Escape dismisses the focused menu first.
- An agent list omits profile values. **Edit profile** requests a single
  record. Working directories and credential environment references are
  configured through the CLI only.
- A direct management link can open World on demand. A delayed initial World
  response preserves newer navigation. Incompatible responses are identified
  within the affected view.

### Human object surfaces and World Using

- The runtime now presents one object chain: immutable definition graph, human
  Inventory source, materialization operation, exact World instance, and current
  location. Inventory lists sources and Config; the World object index and
  `world object list` list every concrete instance, including placed, nested,
  held, attached, owned-child, and Marketplace-stock instances. A concrete
  instance is not an Inventory source or an automatic human-ownership claim.
- The human object model is now organized as Inventory General plus per-World
  sources. General holds shared Config; a World duplicate inherits each field until
  that World overrides it, and **Use from General** resumes inheritance. Using is
  World-local and is not an Inventory tab. The same Object SDK schema supplies
  typed fields, autocomplete/current-value choices, actions, views, navigation, and
  results to both the interactive CLI and Web.
- The agent Backpack is a fixed attachment created by agent lifecycle provisioning.
  It is never a human-installed or restocked World instance and cannot be dropped,
  moved, or deleted. `backpack open|close` only navigates its active local space;
  ordinary contents remain independent exact objects and follow normal custody and
  relocation rules. Backpack and its agent-custodied contents are excluded from
  user-template capture.
- Empty World cells offer `Add object…`, while occupied cells list exact instances
  with contextual Open, Pin/Unpin, and `Delete object` actions. General selection
  atomically duplicates/installs the source into the World; the human is not asked
  for a redundant confirmation. The universal pin points to the exact instance ID.
- **All world objects** opens the selected World’s concrete-object index,
  including placed, nested, held and attached instances. **Inventory** opens
  reusable sources and their saved configuration.
- Exact Messenger Using now presents a compact three-up desktop selector strip:
  a **Contact** dropdown for one exact Agent or World Object, a dependent
  **Conversation** dropdown with only that contact’s persistent threads, and the
  declared **New conversation** action. The authoritative conversation history
  and conditional message composer remain one full-width surface below; narrow
  clients stack the same controls in dependency order rather than creating three
  competing panes. Changing contacts clears downstream selections; empty
  Messengers no longer invent a `Messages` thread, durable Athena broadcasts never
  appear as Sol conversations, and message sent/delivered/read state is shown only
  from authoritative persisted receipts.
- Marketplace starts with an empty Merchant stock. World Using stock entries define
  price, target stock (the replenishment level), and total cap (the lifetime number
  of concrete instances). Initial fill and purchase-triggered deficits are bounded
  by the cap, and cap exhaustion emits one human Notification per exhaustion
  episode.
- Fresh `default-khoros@1.1.0` uses the Marketplace 1.1.0 implementation. Persisted
  `default-khoros@1.0.0` applications keep their exact legacy template and hidden
  Marketplace artifact; the trusted current Using surface is exposed through a
  canonical overlay without changing facility IDs or installing a second facility.
  The legacy template hash is
  `49b2abe3c8bd7337cfcd3c4593495a3c8115a87cab3122b227db9984e3b87adc` and the
  Marketplace 1.0 artifact hash is
  `7a0109fc0c7a207c113f0edc13693b16fd08f617e55791602c2472d5ef14c8d5`.
  Missing or altered legacy bytes fail with `world_template.migration_artifact_missing`.
- The canonical human event vocabulary is `world notifications list|show|follow`.
  Direct Library, Merchant, Messenger, package, and inventory-restock command
  spellings are hidden from Help/discovery and retained only as compatibility
  tombstones or aliases where applicable.
- Moving an Inventory source now means moving it between General and an exact World.
  Harmless moves commit atomically. A move that would remove dependent World
  duplicates previews every affected concrete object and Using record, requires two
  confirmations separated by an approximately five-second lock, and remains
  replayable after later moves or deletion. CLI and Web use the same host service.
- `khoros data reset --delete-data` and Web Settings now share a guarded product
  reset flow: exact-root preview, first confirmation, approximately five-second
  delay, and second confirmation. Non-interactive CLI callers must also provide
  `--confirm-delete-data`; successful reset recreates the empty first-run state and
  continues without silently creating a default World.
- Templates are presented as **Built-in** and **My templates**, with a visible
  **Create new template** action. Create World exposes an explicit template
  selector; Web defaults it to `default-khoros`, while `Empty` remains available
  and omitted selections retain the compatibility Empty behavior.

### AI provider core

- Coding-agent profiles now run through the native `local-cli` transport rather
  than an HTTP bridge. One data-driven Swift engine owns executable resolution,
  bounded concurrent diagnostics, direct-argv process execution, stream parsing,
  cancellation, final-text extraction, and adapter-native continuation.
- The shipped registry now contains 27 coding CLIs across Claude JSONL, generic JSON
  event stream, Copilot JSONL, Qoder JSONL, ACP JSON-RPC, Pi RPC, DeepSeek Harness
  profile JSONL, and plain-text protocols. Binary names and fallbacks include
  `vela`, `traecli`, `qodercli`, `dsh`, `agy`, `openclaude`, `cbc`, `codewhale`,
  `dsnix`, and `opencode-cli`.
- `khoros adapters` now reports `not-installed`, `installed`, `ready`,
  `auth-required`, `incompatible`, or `probe-failed` together with bounded safe
  version/auth/model metadata. Codex uses its installed `login status` and
  `debug models` commands, supports `gpt-5.6-luna` with `max`, and no longer asks for
  a provider endpoint.
- Agent profile forms are adapter-aware. Local CLIs default model selection to
  `default`, reject inapplicable HTTP options, support an optional canonical working
  directory, and expose reasoning or service tier only when declared by the adapter.
- Strict custom adapters can be declared in `adapters.local.json` by inheriting one
  shipped local adapter. They cannot contain shell templates, executable code, or
  literal environment values; an invalid file is rejected atomically.
- Legacy `role-separated-bridge` profiles remain readable, showable, clearable, and
  replaceable, but invocation now fails with `ai.profile_bridge_removed` and never
  silently converts or falls back to another adapter.

### Provider persistence and safety

- Inventory schema 5 and World schema 9 store source/definition lineage, exact
  concrete locations, World-local Using, and bounded provider continuations by
  exact agent ID. Inventory schema 4 and World schema 8 migrate under the product
  lock and recoverable transaction with all prior agent, journal, history, credit,
  and operation state preserved.
- Accepted continuation, model history, and action journal state are saved together.
  Provider/protocol failure, rejected output, failed actions, profile or working-
  directory changes, profile clearing, and concrete-world removal invalidate the
  continuation while unread work remains retryable.
- Local coding CLIs run without a shell in private per-world/per-agent workspaces by
  default. Structured parsers discard thought, progress, status, permission, and tool
  output; only bounded final assistant text reaches world-action validation.
- Agent profile and retry operations in mikrokhoros Web use the same provider runtime
  while ordinary projections redact canonical executable paths, working directories,
  environment references, continuation IDs, and stderr.

### Installation

- The installer now places SwiftPM runtime resource bundles beside `khoros`, so
  the native Web host can load its bundled browser assets after installation.
- Release installation now stages the executable, all adjacent runtime bundles,
  and a `.khoros-install-manifest` ownership record together. Replacement rolls
  back the previous owned set when staging fails; uninstall removes only manifest
  entries and preserves unrelated files and product data. Manifest-free legacy
  upgrades refuse to overwrite an existing same-named bundle when ownership cannot
  be proven, and provide bounded recovery guidance.
- Windows now has matching PowerShell install and uninstall automation using the
  same ownership manifest format.
- The local Web host now reads allowlisted static files normally on each request.
  Source builds can serve the repository Web directory live, installed releases use
  the adjacent SwiftPM bundle, and `khoros doctor` reports simple file availability
  without coupling frontend bytes to the executable through a hash manifest.

### Web reliability

- Invalid or unfamiliar JSON now fails only the requesting World/domain view and is
  retryable. It no longer disables the entire application or presents the unrelated
  instruction to reinstall Web assets.
- Foreground Web shutdown is signal-owned and graceful: the listener closes before
  bounded in-flight work drains, then worker resources are released before exit.
- Exact-port bind diagnostics use a bounded loopback-only `HEAD /` probe. A typed
  address-release race retries the same port and reports `web.port_releasing`
  instead of silently selecting another port.
- Web opens from the plain loopback endpoint printed by `khoros web`; bootstrap tokens,
  launch fragments, browser sessions, and cookies are not required. The exact Host and
  same-origin Origin remain enforced, and the trusted-loopback boundary is documented:
  any local process that can reach the listener is trusted, so the listener must not be
  proxied, forwarded, or exposed beyond the local machine.
- Web operational failures retain bounded public categories and opaque request IDs.
  One-shot confirmation plan IDs and authority/fingerprint checks are replay controls
  for mutations, not Web access credentials.

## Pre-release

### Runtime

- Swift 6 runtime and `khoros` CLI for macOS, Linux, and Windows.
- Persistent sparse worlds with nested containers, material occupancy, structural
  paths, world-local state, and replayable trajectories.
- Explicit observation, bounded actions, real preconditions, validated state
  transitions, and recoverable consequences for AI agents.
- User-global agents with explicit world assignment and replaceable AI profiles.
- Bare worlds can be created explicitly; Web’s Create World dialog defaults to the
  built-in `default-khoros` template, composed from five facility sources, while
  `Empty` creates a bare World. General is idempotently seeded with every public
  built-in source, including Backpack, Wallet, Eye, Scratchpad, Messenger, and
  Calculator for agent lifecycle provisioning. Backpack itself remains a fixed
  attachment rather than a human World instance.
- Native Wallet, Messenger, Objective Board, Scratchpad, calculator, Eye, and
  workspace objects, with four holdings for agent equipment.
- Signed local credit records for resource, property, and custody interactions
  within a world.

### Object SDK and services

- Declarative Object SDK implementations, one typed Config/Using schema, capability
  grants, General/World sources with duplicate provenance, and host bridges. Implementation
  packages remain internal runtime artifacts.
- Independent deployments with captured implementation content, configuration,
  state, durability, locks, identities, and replayable lineage.
- Exact object management, listeners, human notifications, Marketplace World Using
  stock, and explicit copy deletion.
- Replaceable AI profiles with external model-service transports and compatible
  local adapters.
- Swift Crypto for local Ed25519 signing and SHA-256 integrity mechanisms.

### Human surfaces

- A native human console with guided forms, command completion, Unicode editing,
  cancellation controls, and one-shot command execution.
- `khoros shell <agent-selector>` for bounded in-world actions that never become
  an operating-system shell.
- `khoros web`, served by the same native executable, with World, Agent Manager,
  Inventory, Templates, Settings, and searchable Help views.
- Typed browser projections, exact-world routes, contextual actions, private
  viewers, bounded human notifications, local pins, and a focused World command dock.
- The browser keeps credentials and private runtime material out of rendered
  views and mediates every capability-bearing action through the native gateway.

### Safety and portability

- Strict typed decoding, bounded payloads, deterministic command catalogs, and
  explicit capability mediation across runtime and browser surfaces.
- Persistent data uses versioned formats with recoverable product transactions.
- Apache-2.0 licensing with third-party dependency, font, and icon attribution
  recorded in [`NOTICE`](NOTICE).
- The documented platform matrix targets macOS, Linux, and Windows; platform-specific
  CI is the authority for those targets, and a local macOS run is not a Linux or
  Windows verification claim.
