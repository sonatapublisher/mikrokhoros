# Operating mikrokhoros

mikrokhoros is operated by a human through the local `khoros` CLI or the native
mikrokhoros Web interface. This guide explains the durable operating model, the
safety boundaries around it, and where to find the right kind of detail. It is not a
replacement for the generated command reference or the hands-on tours.

## Purpose and reading paths

Use this guide when you need to understand what a human can administer, how the
different product layers relate, or which surface is appropriate for a task.

| Need | Best document |
| --- | --- |
| A product overview and current scope | [Repository README](../README.md) |
| A repeatable first-world, object-source, tool, or host-folder exercise | [Hands-on tours](tours/README.md) |
| Exact command paths, arguments, and options | [Generated CLI reference](cli-reference.md) |
| Object-package and adapter development | [Object SDK guide](object-sdk.md) |
| Normative runtime behavior and persistence rules | [Canonical design](design.md) |
| Threat model, authority checks, and security limits | [Security architecture](security.md) |
| Repository setup and contribution checks | [Contributing guide](../CONTRIBUTING.md) |

The CLI and `khoros web` are complete local human interfaces over the same native
service and runtime layers. The browser groups work into World, Agent Manager,
Inventory, Templates and Settings.
Searchable Help contains the full command reference, while contextual action sheets
run the exact operation selected from a domain view. The Hall, cross-world
networking, network Wallets, external settlement, and blockchain consensus are
outside both local interfaces.

## Operating model

mikrokhoros keeps the human administrative surface separate from the world-facing
agent surface:

- A human administers user-global agents, Inventory object sources, credentials,
  configuration, worlds, Notifications, and template setup.
- A world is an independent persistence boundary containing concrete agents and
  objects. Ordinary worlds are bare infinite containers.
- An attached LLM supplies the cognition of one registered agent. It proposes only
  bounded in-world actions; it cannot select another world, grant a capability, use
  the human-management surface, or authorize an external effect.
- An Object SDK produces a versioned object implementation. Installing an object
  adds its source to Inventory General. General sources can be used in a World,
  which creates one world-scoped duplicate when needed; an explicit **Duplicate**
  action is the only ordinary way to create another independently configurable
  source for that World.

An Inventory source is outside every world. It has configuration, credential-version
handles, capability grants, management actions and views, a revision, and either
General or exact-World scope. It does not have a coordinate, possession state,
durability use, pickup lock, listener, or agent-facing function surface. Those belong
only to concrete world objects.

Every deployment captures immutable implementation content, the source revision, deployable
configuration, credential-version handles, capability grants, initial state,
durability, locks, and runtime-issued identities for the root and implementation-owned
children. Changing an Inventory source affects future copies; existing world objects
retain their captured state.

### Exact identity and scope

Names are convenient input, not authority. Human selectors resolve to a complete
runtime ID before authorization or persistence. A command accepts a complete ID, a
unique runtime-ID prefix of at least four characters, or a unique case-insensitive
exact name within its selected scope. Ambiguity returns bounded candidates and does
not mutate state.

Agents, installed object implementations, Inventory sources, credential versions, and the saved
current-world pointer are user-global. A `--world` selection lasts for a single
command; changing the saved pointer is an explicit world-management operation.
World objects, their containment, occupancy, Notifications, Wallet records, and model
histories remain world-local.

### Human administration and agent action

The guided human console schedules administrative commands. `khoros shell
<agent-selector>` is a different interface: it submits a bounded action batch to one
agent inside that agent's assigned world. Neither surface expands into an
operating-system shell.

The human can inspect exact world objects and use their declared administrative
interfaces. Agent-facing functions are separately mediated. Implementation lineage, a type
name, a coordinate, or a selector prefix never confers authority by itself.

## Installation and first path

mikrokhoros is a Swift 6.1 package for macOS 13+, Linux with Swift 6.1+, and Windows
with Swift 6.1+. The repository [README installation section](../README.md#install-khoros)
is the canonical home for the current macOS/Linux and Windows instructions. Return
here after `khoros` is available to choose a first path and understand the operating
model.

### Start with an isolated exercise

Once the executable is available, begin with
[Tour 1: Your first world](tours/01-first-world.md). The tour index creates an
isolated `MIKROKHOROS_HOME` for its examples, so it does not alter your ordinary
product data. Keep that environment value for all four tours.

For a normal local setup, `khoros init` creates a complete `default-khoros@1.1.0` setup
without a wizard, confirmation, provider request, credential prompt, or AI profile.
It creates configuration when absent, retains the five trusted facility
implementations internally, creates their canonical Inventory sources, creates a world named
`default-khoros`, applies the template, and adds an unprofiled `agent` at root
`(0,0)`. Repeating the command repairs recognized missing template pieces and
otherwise makes no change.

Use the generated [CLI reference](cli-reference.md) for the explicit bare-world,
templated-world, template-status, and world-selection command forms.

### Use mikrokhoros Web

Run `khoros web` with or without an existing world. The native `khoros` executable
serves mikrokhoros Web in the foreground; there is no separate `.app` or Node
process. By default it binds exactly `127.0.0.1:47567`. Use `--port <1...65535>` for
one exact custom port or `--available-port` to let the operating system select an
available port atomically. The two port options are mutually exclusive, and an exact
port never falls back silently.

The command prints one plain local endpoint such as
`127.0.0.1:47567/`; open that exact endpoint in a browser and keep the
command running. Use `khoros --world <selector> web` to choose an initial world
without changing the saved current-world pointer. `web` accepts `--config` and
`--world`, but not `--output` or `--color`; mikrokhoros Web owns its browser
presentation. There is no bootstrap token, launch fragment, browser session, or
cookie: reload the endpoint, bookmark a deep link, or open it in another tab,
window, or browser profile whenever needed. Do not replace `127.0.0.1` with
`localhost`, change the bound port, or use a forwarded authority; the host requires
the exact printed Host and same-origin Origin. Ctrl-C requests a graceful stop: the
listener closes, active finite work is drained for a bounded interval, and the
command exits after owned resources are released. Wait for the command to exit
before starting the same exact port again.

When an exact port is occupied, a listener that identifies as mikrokhoros Web means
another local process already owns that address; do not attach to it or treat its
marker as permission. Start a separate host with `--port` or `--available-port`.
An unknown local listener likewise requires a different port. The marker is bounded
diagnostic guidance only.

A restart retries the same port for a bounded interval. If a listener answers,
`web.port_unavailable` means it is already in use. If the address is still being
released and no listener can be confirmed, the host reports `web.port_releasing`.
Wait briefly and retry, or use `--available-port` when a different port is
acceptable. The [bind policy](security.md#loopback-browser-boundary) accounts
for platform differences. The fixed-port command never chooses another port.

The Web boundary is intentionally trusted for local development and single-user
operation: any local process that can reach the loopback listener can make the same
requests as the browser. Never proxy, forward, tunnel, or expose it beyond the local
machine. Exact Host and same-origin Origin checks prevent accidental alternate
authorities and cross-origin browser requests, but they are not a secret or a remote
authentication boundary. One-shot confirmation plan IDs and authority/fingerprint
checks protect individual mutations against replay; they are internal command
controls, not Web access credentials.

Web failures are intentionally separated. A host-offline message means the local
command is no longer running and should be restarted. A view-specific “could not
load” message means that one response could not be read or that the projection
returned a bounded operational error; use that view's Retry action and include its
request ID if you report the issue. It does not disable the rest of the application
or imply that Web files must be reinstalled. The browser never displays raw paths,
persisted product values, browser credentials, or platform error details.

`khoros doctor` reports whether the small required Web shell is `available` or
`unavailable`. During development the host reads the allowlisted HTML, CSS,
JavaScript, font, and icon files from the repository on each request. An installed
host reads the same files from its installed resource bundle. The diagnostic is
path-free and does not inspect or print browser credentials or product values; the
command's established product-health sections may still print the configured paths
they diagnose. A host with missing required shell files fails before it reports
readiness.

The World page reads the same canonical product state as the CLI. It can switch the
route-local world, focus and follow agents, pan or zoom the map, inspect cells, open
nested containers, review human Notifications, keep local pinned shortcuts, and
render the selected exact world object's `ObjectManagementInterface`. The World menu
always ends with `Create new world`. Pick a template or choose **Empty** for a
bare world. The default is `default-khoros`. Add agent places an existing identity
at explicit integer coordinates without starting follow. On an empty cell, choose
**Add object** to place a source. Both selectors show page controls for long
lists. Browsing leaves your choice unchanged until you select a row. Press
Escape to close the list and return to the field. Press it again to cancel.

Use **In this space** to inspect a placed object by name and coordinates.
**All world objects** opens the selected world’s paginated index, including
nested and held items. The command field below the map offers only the commands
allowed for the selected world. Press `1`, `2` or `3` for Output, Agent or
Object. Move to a cell and press `C` on a detail tab to keep that coordinate
while inspecting another. Use `0` on the map to recenter. Press `/` outside an
editable field to search Help.

The top bar opens the following views. At narrow widths, use the current view
menu for Agent Manager, Inventory and Templates. Settings stays in the top bar.

Long lists show a range, a total and page controls. Search by name or ID across
pages. Clearing search restores the unfiltered catalog. A selected source or
template can have additional pages of components.

- **Agent Manager** creates and inspects identities, configuration, profiles,
  assignment, presence, and lifecycle equipment. Equipment links open each exact
  held or agent-attached object's bounded interface rather than duplicating object
  controls in this view. Non-spatial equipment keeps its canonical structural path
  without receiving a fabricated world coordinate. Retry is shown only when an
  active agent with a profile has a positive safe pending-work count; the page never
  exposes the content of that queued work. **Edit profile** fetches the selected
  agent's editable fields. Local working directories and environment variable
  names remain in the CLI. Changing the provider or endpoint may require setting
  those host options again with `khoros agent profile set`.
- **Inventory** has a **General** section followed by one section for each World.
  Its content area is a grid of object sources. Selecting a source opens its typed
  **Config** interface: declared fields, actions, views, and Notification contracts.
  Saved or effective values are loaded into every field when the form opens. General
  values remain live for untouched fields in a World duplicate; a locally changed
  field stays local until **Use from General** is selected. Its host controls show
  field type, requirements, deployability, current value, choices, and limits;
  action inputs retain declared order, type, choices, capability requirements,
  scope, and structured result shape.
  If the selected contract declares a filesystem-path field or path-typed action
  input, its actions and views remain visible as `CLI only` contract metadata;
  configuration-backed views are also CLI-only. The browser cannot set or unset a
  host path, and browser mutation results show configuration-key presence rather
  than values.
  Capabilities and credentials remain source-level Config actions. **Using** is not
  an Inventory tab: it appears only on the installed object in its World. Choosing a
  General source from a World Using action installs/reuses its exact world duplicate
  automatically and shows an informational line instead of another confirmation.
  The source detail shows readiness requirements, source origin, and exact World
  scope without revealing secret values.
- **Templates** shows the object, definition and requested placement for each
  listed root or owned object. The built-in `default-khoros` has nine placements.
  **Create World** opens the creation form. Status and application collect an
  exact world inside their action.
- **Settings** handles setup, status, configuration, adapters, the finite web-host
  status projection, and the destructive product-data reset. Reset names the exact
  product root, requires two confirmations, and keeps the second confirmation locked
  for about five seconds before it can run.

The browser uses native domain projections and contextual action sheets. A generic
mapping is reserved for a selected exact Inventory source or selected exact world
object through its declared `ObjectManagementInterface`; it is not a replacement for
mikrokhoros Web domain pages. Exact-ID inputs offer bounded completion.
Consequential actions require a prepare/review/confirm step; prepared plans expire
and can be used once. Credential values are write-only and cleared after submission.
Private world inspection requires explicit reveal, export is a download, and
Notification follow has explicit Start/Stop. Output is inert text and remains in page memory unless
the selected action itself persists canonical product state.

## Worlds, templates, and agents

### Bare worlds and the trusted template

Creating a world produces a bare infinite world unless the exact trusted
`default-khoros@1.1.0` template is selected. The template is a host-owned composition of
five independent canonical Inventory sources. Its Templates view shows every
concrete definition directly:

| Object | Placement |
| --- | --- |
| Athena | world `(0,-2)` |
| Objective Board | world `(1,-2)` |
| Objective Index | Objective Board `(0,0)` |
| Library | world `(-2,2)` |
| Library Catalog | Library `(0,0)` |
| Warehouse | world `(2,2)` |
| Warehouse Directory | Warehouse `(1,0)` |
| Marketplace | world `(0,2)` |
| Merchant | Marketplace `(0,0)` |

The facilities are authorized by exact template lineage, never by mutable names,
coordinates, types, or implementation metadata. Applying the same healthy template is
idempotent. An explicit template application can present one aggregate confirmation
when it needs internal implementation artifacts, the template folder, or canonical
sources; its dry-run mode
shows the planned changes. Required locations are exact unless a supported
`--auto-adapt` option is selected.

Existing `default-khoros@1.0.0` worlds keep their exact legacy template and
Marketplace implementation. The host may expose the current Marketplace Using
controls through a trusted overlay without replacing the old artifact or creating
another facility. If that hidden legacy artifact is missing, the operation stops
with `world_template.migration_artifact_missing` instead of silently installing the
current implementation under the old identity.

Template facilities are independent from agent equipment. Removing or re-entering an
agent does not turn the agent's backpack, Wallet, or holdings into template state.
For the normative template, repair, and lineage contract, read
[design `17`](design.md#17-bare-worlds-and-default-khoros).

### World and agent lifecycle

Worlds are independent storage boundaries. Creating one makes it current. A temporary
`--world` selection applies to one command; a world-management command changes the
saved current-world pointer. Deleting a world removes only its concrete state:
retained implementation artifacts, Inventory sources, credentials, and agent
identities remain user-global.

Creating an agent identity, placing it in a world, and attaching an AI profile are
separate operations. An agent identity initially lives in the user-level agent
catalog. Its first placement assigns it to one exact world. Removing it from a world
surface preserves that assignment and its concrete equipment so that it can re-enter
the same world. A conflicting world selection for an assigned agent fails without
mutation. Browser-side world entry is not an identity-creation operation and does not
auto-run provider processing.

Profiles can use supported external model services, compatible local servers, or
direct local coding-CLI adapters. HTTP providers keep their endpoint and credential-
reference fields. A local CLI uses its installed login/configuration and must not be
given a provider endpoint. Adapter and model selection do not change the agent's
world authority, but selecting a coding CLI permits its adapter-owned tool loop to
use the effective working directory and network policy before final action text is
accepted.

Inspect local availability before configuring a profile:

```bash
khoros adapters
khoros agent profile set Sol --adapter codex --model gpt-5.6-luna \
  --name Sol --reasoning max
```

The guided form asks only fields supported by the selected adapter. For Codex it does
not ask for an endpoint or credential variable; model defaults to `default`, and
reasoning/service-tier choices come from the installed model catalog when available.
An omitted working directory creates a private per-world/per-agent workspace lazily.
`--working-directory` accepts only an existing absolute directory and stores its
canonical identity. Profile selection is the consent step; there is no repeated
confirmation before each provider turn.

### Messages, objectives, and facilities

Messenger is an ordinary native world object. A human resolves its exact object ID
from the selected agent's administrative surface, inspects its declared interface,
and submits a message through the generic world-object path. A profiled active agent
processes an eligible notification immediately. A provider failure, restart, or
temporarily absent profile leaves a durable unread event for later delivery when the
Messenger is again carried by its bearer.

Objective Board exposes human-only posting and acknowledgement through its exact
native management provider. Agents discover posted work through the Objective Board
and Objective Index, then use the child Objective's bounded read, registration,
progress, final, and revision functions. Objective work has no payment gate.

## Human console and agent shell

### Guided human console

Run `khoros` from an interactive terminal, or request the console explicitly:

```bash
khoros
khoros console
khoros --world default-khoros console
```

Enter a complete command, or enter only a command path to open its guided form. The
one-shot parser, form, completion palette, help, safe-history policy, and command
execution are driven by the same exhaustive command catalog. A displayed default is
a real default; a completion remains a candidate until the command is submitted and
validated.

The editor remains available while commands execute in FIFO order. Prefix a command
with `&` to make a failure pause pending work. `:resume` continues it after review.
`:queue`, `:pause`, `:cancel <queue-id>`, `:clear`, `:context`, `:help`, `:quit`,
and `:quit!` manage the console session. Confirmation, hidden-secret, and
agent-action prompts receive exclusive foreground input and restore the unfinished
human command afterward.

Ctrl-C clears a nonempty draft, cancels a form or running command, and exits from an
empty idle prompt. Ctrl-D exits only when no work remains. The console preserves
scrollback, adapts to terminal size, edits extended Unicode grapheme clusters, and
restores terminal flags and cursor state on exit.

With redirected input, bare `khoros` prints help and exits successfully. Explicit
`khoros console` requires interactive stdin and stdout. The console does not parse or
run operating-system shell syntax.

### Output and selectors

Interactive terminals receive concise human output; redirected stdout receives
canonical YAML. Choose `--output human`, `--output yaml`, or `--output json` when a
script or data consumer needs a stable representation. ANSI colour has a separate
`--color auto|always|never` policy. YAML and JSON never contain ANSI; `NO_COLOR`,
`FORCE_COLOR`, and `TERM=dumb` affect automatic presentation. The
`presentation.unicode` setting selects automatic, Unicode, or ASCII-only human
glyphs. Streaming event output emits one YAML document per event or NDJSON with JSON
output.

Use complete IDs whenever a particular object, Wallet, deployment, or Notification matters.
Unique names and bounded prefixes are convenience selectors only; exact resolution
happens before authority or persistence checks. Consult the
[CLI reference](cli-reference.md) for each command's selected scope and options.

### Bounded agent shell

`khoros shell <agent-id>` is the direct human testing surface for an agent's
in-world action language. An LLM can propose the same bounded action lines:

```text
move <direction> [steps]
container in
container out
pickup
drop [<direction>|(<dx>,<dy>)]
backpack open
backpack close
holding select <1|2|3|4>
object (<function> (<argument>) ...)
inspect [here|held]
```

Each submitted interactive line is saved before you see its result. You can
leave the prompt open while another client works. The shell keeps the exact
agent and world IDs and reloads their current information before each turn.
If the agent has left the world, reopen the shell with its current assignment.
A single invocation with several `--action` options submits one action batch.
Replaying a saved journal reconstructs recorded outcomes. Asking a model for
another answer can yield different actions.

The first world entry places an `eye.object` in holding 1. Each agent has four
independent holding roots; holding 1 begins as primary, and `holding select` changes
which root ordinary `pickup`, `drop`, `inspect held`, and `object` actions use. The
Eye's `look` function renders the fixed 5×5 area around the agent. It is a normal
object that can be carried, stored, dropped, locked, sold, or replaced.

An action batch runs in first-come-first-served order, accepts the configured action
prefix, warns about excess lines, stops at its first error, and returns an ordered
YAML-compatible event stream. This language is intentionally not a general purpose
command shell. Its full protocol is [design `15`](design.md#15-agent-request-and-action-protocol).

## Inventory object sources and world objects

### One implementation, one human interface

`ObjectPackageManifest` is the one portable implementation format. It records an
implementation ID and version, install policy, supported runtime, initial object
data, optional implementation-owned child graph, agent-facing functions, requested
capabilities, typed human fields and action inputs, views, and bounded Notification
contracts.

The installed CLI supports the closed declarative runtime. Declarative actions can
read and mutate bounded JSON state, return values, and emit declared Notifications. They
cannot import code or directly access the operating-system shell, filesystem, or
network. Trusted native Swift objects are compiled and registered by a host.
JavaScript implementations remain unavailable until a sandboxed adapter exists.

The implementation format is a developer/runtime detail. The normal human lifecycle is:

1. Add an object source to Inventory General from an available built-in source or an
   HTTPS source. The implementation record and bytes are retained internally; there
   is no Packages page or package-management step in the normal interface.
2. Open **Config** in Inventory, configure typed fields, create credential versions
   through a write-only input, and grant only the requested capabilities you intend
   to allow. Reopening a form shows its saved or effective current values.
3. Use the object in one exact World. The normal action reuses the existing
   General-derived source for that World or creates it once. Choose **Duplicate** only
   when you deliberately need another independently configurable variant.
4. Open **Using** from the installed World object for world-local work. Its fields,
   actions, navigation, lists, autocomplete choices, and views come from the same
   typed Object SDK declaration used by the CLI.

For a complete, reproducible version of this workflow, take
[Tour 2: Add and use an object source](tours/02-object-package.md). The
generated [CLI reference](cli-reference.md) owns the exact install, configure,
secret, capability, action, view, deploy, copy-listing, and copy-inspection syntax.

### Credentials, capabilities, and General inheritance

Credentials are immutable version handles. The human supplies secret values through
hidden input, stdin, or an explicitly selected environment variable; the runtime
stores only the opaque reference in Inventory and keeps secret values out of ordinary
human output. Source configuration, credential changes, and capability grants affect
future deployments by incrementing the source revision; existing copies retain their
captured revision.

The Inventory sidebar organizes sources only as General and exact Worlds. A World
source may have been moved from General or created as a General-derived duplicate.
Only the General-derived duplicate records parent provenance and can inherit values;
it creates concrete objects only inside that World. Untouched configuration and
secret fields use the current General value; locally overridden fields remain
independent. **Use from General** removes the local override for one field and resumes
inheritance. The source detail independently
reports every missing required configuration field, credential field, and requested
capability; readiness is checked again immediately before world use. Moving a source
between General and a World preserves its identity and effective data. If a General
source still has dependent World duplicates, the move previews all affected World
objects and Using data, then requires two confirmations before deleting those
duplicates and completing the move.

### Live host folders and composable objects

The `builtin:user-workspace` object source projects selected human host folders into
a world through a world-bound Inventory duplicate and an explicitly granted user-machine
capability. The deployed workspace remains an ordinary movable container. Mounted
folders and files become anchored objects, symbolic links are visible but
non-traversable, and contents reconcile lazily when the relevant object surface is
used. Agents see the mount alias and relative path; absolute host paths stay on the
human management surface.

Grant only the host-resource capability and access mode that a particular source
needs. A projected write remains subject to the selected mount, read-only policy,
symlink/path checks, encoding and size limits, and replay-safe external-effect
receipts. Follow [Tour 4: Expose a live host folder](tours/04-live-user-workspace.md)
for the complete setup.

The `builtin:pencil`, `builtin:printer`, and `builtin:paper` object sources demonstrate
ordinary object-to-object composition. A held pencil calls compatible neighboring
objects; a printer writes to its configured relative output coordinate; Paper and
projected text files implement the same callable contract. Direct agent calls cannot
invoke object-only functions, and a failed target call consumes no durability. See
[Tour 3: Compose printer, paper, and pencil](tours/03-composable-tools.md).

For authoring details, capability contexts, function audiences, and native-adapter
rules, use the [Object SDK guide](object-sdk.md).

## Advanced administration

### Inspecting and managing exact world objects

Use `status` and `doctor` to orient and validate installed-product state. World
administration can inspect the selected world, examine an exact agent or object,
export a world, list or show objects, and run declared object actions or views.
The [CLI reference](cli-reference.md) owns the exact command forms.

`world inspect` is a complete human-only live view of agents, containment, placement,
  locks, durability, implementation and Inventory lineage, listener state, public functions,
Wallet IDs, Wallet modes and balances, four holdings, bearer ownership, and
non-secret private state. `world export` includes the world journal, signed Wallet
records, operation envelopes, and model histories. Both can expose private messages,
notes, documents, activity, and exact IDs, so treat their output as private user
data.

Generic world-object administration always resolves an exact object ID, its current
revision, and a typed declared interface. The exact trusted native generic
human-management providers are Wallet, Messenger, and Objective Board. Implementation
metadata cannot turn another object into one of those providers or bypass the
runtime's authority checks.

### Listeners and Notifications

A human listener is enabled for one exact world-object ID. Only declared
Notifications emitted while that listener is enabled enter the human Notification
store. Notifications carry an exact Notification ID and time, authenticated World,
concrete-object, Inventory-source,
  revision, implementation/version, declared type, title, body, and structured payload.
Lineage is runtime-issued rather than supplied by the Notification body. Notifications remain
separate from Messenger notifications and agent requests.

World-scoped management views can select an exact copy without a listener. Use the
listener, `world notifications`, and view command families in the
[CLI reference](cli-reference.md) for exact selectors and streaming options.

### Marketplace and restocking

The current `default-khoros@1.1.0` Marketplace is requested at `(0,2)@world`. Its Merchant is a
child at local `(0,0)`; bare worlds have no Marketplace. Agents at the
exact Merchant use its `catalog` and `buy` functions. `buy` names the concrete item
and requires an exact full payer Wallet ID. Merchant is not a native generic
human-management provider.

A newly installed Merchant has no stock. The human opens Marketplace **Using** in
one exact World and adds stock by selecting an object source, price, target stock,
and lifetime total cap. Selecting a General source automatically reuses or creates
its one World duplicate and installs it; the form shows this as information and does not
add another confirmation. Each stock item is a concrete object physically placed in
the Merchant shop near the Merchant, not a virtual counter.

Target stock is the saleable level the rule tries to maintain. Initial fill and every
replacement count toward the lifetime total cap. A purchase first reserves the exact
concrete item for the buyer, leaves it in place until pickup, and immediately fills
the resulting deficit while capacity remains. Lowering the target never deletes
excess stock; raising the cap fills an existing deficit immediately. When the cap is
exhausted below target, the human receives one persisted Notification for that
exhaustion episode. Existing stock and purchased objects preserve their captured
revision and state; future replacements use the current effective World-source
revision and configuration.

### Explicit copy deletion

Copy deletion is intentionally separate from Inventory configuration. Start with a
dry run for the exact selected object, deployment, or all-descendants scope, then use
the required confirmation form only after reviewing the result. A nonempty container
requires explicit recursion; its preview lists every contained object, including
objects with different lineage.

Deleting an Inventory source does not delete its world descendants. Active restock
rules must be removed before deleting their source. See the generated
[CLI reference](cli-reference.md) for the exact dry-run, `--yes`, `--recursive`, and
scope options.

## Wallets, holdings, and property

The economy is world-local and bearer-based. Every registered agent receives one
native `wallet.object` at exact backpack coordinate `(4,0)` and four independent
carrying positions numbered 1 through 4. A Wallet object is a public surface; its
balance, mode, and signed history live in the world credit service.

Holding roots do not occupy material world cells. Their recursive contents remain
property of the bearer. The canonical `ObjectLocationIndex` derives ownership from
registered containment, four holding roots, and agent backpacks, including inactive
  agents. Names, types, coordinates, implementation metadata, a copied object, or a Wallet
prefix never confer property authority.

Wallet IDs must be complete runtime IDs whenever a transfer or purchase names a
payer or recipient. The exact current bearer must match the Wallet registration,
original backpack provenance, signed custody commitment, and location index before a
Wallet can spend. A valid journaled move can transfer bearer rights; raw moves,
stale snapshots, and implementation-controlled metadata cannot.

### Human and agent financial boundaries

The human uses the exact Wallet management surface for deposit, deduction, mode,
balance, bounded statement, and local-chain verification. Messenger exposes bounded
human message/thread operations, and Objective Board exposes human-only objective
posting and acknowledgement. These trusted native generic management providers are
limited to Wallet, Messenger, and Objective Board.

An agent can transfer credit only by invoking `transfer` on the exact Wallet it
currently owns. Merchant `buy` requires an exact full payer Wallet ID. A normal
Messenger message can request or announce funding, but message text cannot mint
credit, alter Wallet mode, or authorize a deposit. Objective work does not require
payment.

Amounts use at most two decimal places and signed 64-bit minor units. A finite Wallet
must have enough value for a transfer or merchant purchase. Unlimited mode bypasses
that sufficiency check only for an explicitly priced Merchant purchase; it records
the positive nominal price and applies zero. Peer transfers still use the retained
finite shadow balance, so unlimited mode does not create transferable value.

The root treasury authority is locally generated and pinned by an Ed25519 public key.
Its private key is available only through an opaque credential handle. Signed records
bind the exact world and authority key, prior record hash, accounts, custody, and
operation information. A missing or mismatched private credential permits
verify-only inspection but makes credit mutation fail closed. This provides local
integrity and replay protection, not external consensus, settlement, or finality.

Read [design `16.1`](design.md#161-wallet-economy-treasury-and-custody) and the
[Wallet, treasury, and property-rights boundary](security.md#wallet-treasury-and-property-rights-boundary)
before making financial or custody-related changes.

## Local data, configuration, and recovery

### Product data and privacy

The default product root is `~/.mikrokhoros`:

```text
~/.mikrokhoros/
├── config.json
├── agents.json
├── inventory.json
├── console-history.json
├── packages/
│   └── <sha256>.json
├── credentials/
│   └── <opaque-version-handle>
├── treasury-authority.json
├── treasury-credentials/
│   └── <opaque-private-key-handle>
└── worlds/
    ├── index.json
    ├── <world-id>.json
    └── <world-id>.journal/    (when history is paged)
```

- `config.json` contains human-owned limits and defaults.
- `agents.json` contains user-owned agent identities, profiles, defaults, and world
  assignments. It is AgentStore schema 3 and has no concrete world-object state or
  initial Coin balance.
- `inventory.json` contains internal implementation records, redacted Inventory
  sources, General/World origin and override state, and exact World bindings.
- `console-history.json` contains bounded command paths and explicitly entered safe
  fields. It excludes secrets, message/objective bodies, raw agent actions,
  credential-bearing URLs, arbitrary management assignments, output, Wallet funding
  bodies, full Wallet IDs, custody material, and queue state.
- `packages/` retains content-addressed package bytes. `credentials/` stores
  write-only credential versions and is owner-restricted on POSIX systems.
- `treasury-authority.json` contains the root authority's public key, key ID,
  creation time, and opaque private-credential handle. Private key bytes remain in
  `treasury-credentials/`.
- `worlds/index.json` holds the bounded world catalog and current-world pointer.
  Each `worlds/<world-id>.json` stores either a schema 9 world or the head of
  a segmented world. Keep the matching `<world-id>.journal/` directory with
  its head. Together they hold the history, agent snapshots, holdings,
  deployments, listeners, Notifications, Merchant stock rules, Wallet records
  and model histories. Those histories can include provider continuations.
  See [long experiments](long-experiments.md) for storage limits and recovery.

`MIKROKHOROS_HOME` selects another complete product root for isolated development and
automation. `--config <file>` overrides configuration for one command. Product data
is independent of the current shell directory.

Persistent mutations use the product lock, atomic replacement, and recoverable
transactions where multiple stores must change together. Implementation downloads are
streamed beneath configured limits; remote sources require HTTPS except loopback
development. Credential versions remain while a live Inventory source or world copy
references them, then are collected after their final persisted reference is removed.
World deletion commits catalog, assignment, retention, and world-file changes before
credential collection.

### Configuration and recovery

All published numeric limits are user-owned configuration: model/action/request
limits, implementation and document sizes, Notifications, Inventory objects, object invocation,
host mounts, projected directory/file exposure, and console input/queue/history
limits. Use the `config` command family to inspect effective values, enumerate keys,
read or set one key, reset defaults, and validate the complete configuration. The
generated [CLI reference](cli-reference.md) lists the exact forms.

`agents.maximumActionsPerResponse` is copied into newly created agents; individual
agents remain configurable, subject to the runtime-wide ceiling. Increasing a limit
deliberately increases persistence, memory, provider, or execution exposure. Consult
[design `18`](design.md#18-configuration-and-diagnostics) and
[security `Verification`](security.md#verification) before widening a security-relevant
boundary.

To remove all local product data, use the exact destructive command below or **Reset
product data** in Web Settings:

```bash
khoros data reset --delete-data
```

The preview names the exact product root and bounded entry count. Confirm once, wait
for the approximately five-second lock to finish, then confirm a second time. A
non-interactive CLI invocation must also supply `--confirm-delete-data`. mikrokhoros
moves only entries inside that exact root through a recoverable reset transaction,
recreates an empty first-run state, and continues running. An interrupted reset is
recovered before normal stores are read again.

Use `status` to orient, `doctor` to validate local state, and the relevant list or
inspect surface to resume an interrupted operation. Successful persisted work remains
durable. For an isolated tour, repeat the first missing step after checking its
result; the tour index includes focused recovery guidance.

### Compatibility boundary

This version writes World schema 9, Inventory schema 5, AgentStore schema 3
and administrative snapshot schema 2.

Stop writers and back up the entire product root before upgrading. Keep the
old executable. Point `MIKROKHOROS_HOME` at a private copy of the backup.
Run `khoros init` and then `khoros doctor`. Check the selected world and
its operation count. A read that returns `product.migration_required` leaves
the old files in place until you run the upgrade.

The upgrade accepts Inventory 4 and World 7 or 8. World 7 first gains an
empty provider-continuation map. The runtime preserves the exact supported
alpha facilities, IDs, custody and history. It rejects Coin, single-hand
and unrecognized formats. The retired `--workspace` option leaves data
untouched. An older executable cannot read a segmented world. To roll
back, use the original backup and the matching executable.

## Further reading

- [Hands-on tours](tours/README.md) for isolated, progressive exercises.
- [Generated CLI reference](cli-reference.md) for every command path and option.
- [Object SDK guide](object-sdk.md) for package and adapter development.
- [Canonical design](design.md) for runtime behavior, persistence, and future
  boundaries.
- [Security architecture](security.md) for trust boundaries, validation controls,
  and known limits.
- [Contributing guide](../CONTRIBUTING.md) for repository changes and required
  verification.
