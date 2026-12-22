# mikrokhoros runtime and Object SDK design

This document is the canonical engineering contract for the implemented product,
including its CLI and mikrokhoros Web browser interface. Security invariants are
specified in [`security.md`](security.md).

## 1. Product boundary

mikrokhoros contains worlds. A world contains agents and objects. The human creates
and manages agents, chooses AI profiles, adds object sources to Inventory, configures
their General or World scope, installs a source into a selected World, and reads
administrative state. The concrete object in a World is runtime world state; it is
not an Inventory source or a human ownership claim.

An attached LLM is one agent’s cognition. The world has already been selected by the
human. HTTP message providers receive a role-separated request; local coding CLIs
receive a bounded prompt envelope because their command interfaces do not provide an
equivalent provider-level system role. In both cases, the provider returns final
assistant text containing one or more raw world action lines. Runtime code authorizes
and executes each action against current state.

The first-party executable is `khoros`. Its human CLI and the agent action language
are separate interfaces:

- the human CLI manages product state;
- the agent action language manipulates only the agent and accessible world objects;
- an object’s human-management interface is one structured runtime contract exposed
  through the Inventory source or the exact world-object Using surface; and
- an object’s agent-facing functions belong to concrete world instances.

## 2. Canonical object layers

```text
ObjectDefinition
  immutable graph, capabilities, Config/Using schema, and presentation contract
                          ↓ source registration
InventorySource
  human-managed General/World source and Config state
                          ↓ materialization operation
ObjectInstance
  exact concrete root/child node with captured source and definition lineage
                          ↓ current graph resolution
ObjectLocation
  WorldSpace, container space, holding, or fixed agent attachment
                          ↘ World-local Using state
```

The Object SDK is the developer contract. It declares one typed schema for Config,
Using, fields, controls, actions, views, navigation, notifications, and results;
the CLI and Web render that same schema. It does not create concrete instances or
write a store. An `ObjectDefinition` is an immutable, content-addressed definition
graph. Root and owned-child nodes have stable node keys. A child such as Merchant
belongs to its Marketplace definition composition unless it is independently
installed as a source; it is never an accidental second General card.

An `InventorySource` is the human-managed source/configuration record in General or
one exact World. A World source may be moved from General, duplicated from General,
or created directly in that World; a direct World source has no General inheritance.
A materialization operation resolves a source snapshot plus a
verified definition artifact and creates fresh concrete IDs for every graph node.
An `ObjectInstance` is not a user-ownership claim: it is World state with its own
lineage, private state, revision, and current location. An `ObjectLocation` is
mutable state, not identity; pickup, drop, stow, attachment, and relocation update
it while preserving the instance ID and lineage. `WorldSpace` is the host space,
not a fake `world.object` instance. A container is an ordinary object that may own
a local space. An agent is an actor with custody and equipment references, not a
separate object ontology.

Using state belongs to the exact World instance. It is never Inventory Config. A
World object index includes every concrete instance—placed, nested, held, attached,
and owned children—while Inventory projections list sources. Every visible instance
must resolve to all of the following: source ID/revision, immutable definition and
content hash, definition node key, materialization operation/reason, and one current
location. Implementation package IDs, versions, and hashes remain host metadata
needed for verification and replay, not the human information architecture.

These identities remain distinct:

- package ID and semantic version;
- package content hash;
- Inventory object ID and revision;
- ObjectDefinition ID and node key;
- materialization operation ID;
- deployment ID;
- concrete world-object ID; and
- current ObjectLocation; and
- invocation ID.

### 2.1 Module dependency boundary

The following arrows show direct product target dependencies. `Runtime` is
the production library under `Sources/MikroKhoros/`. Other nodes use their
target suffixes. The [dependency manifest](module-dependencies.json) includes
test targets, platform imports and external products. `make check-dependencies`
checks the SwiftPM graph. The architecture tests check imports recursively,
including attributed imports and imports of individual declarations.

```mermaid
flowchart TD
    ObjectSDK --> Domain
    Artifacts --> Domain & ObjectSDK
    Inventory --> Domain & ObjectSDK
    World --> Domain & ObjectSDK
    Templates --> Domain & ObjectSDK
    Application --> Artifacts & Domain & Inventory & ObjectSDK & Templates & World
    Persistence --> Artifacts & Domain & Inventory & Templates & World
    Presentation --> Application & Domain & ObjectSDK
    Runtime --> Application
    Services --> Runtime & Application & Domain & ObjectSDK & Templates
    Web --> Runtime & Application & Services & Templates
    CLIKit --> Runtime & Application & Domain & Services & Templates
    CLI --> CLIKit & Web
```

**Installed product.** The executable supplies CLIKit and Web. Both use
Services and the production runtime. CLIKit owns parsing, human confirmation,
adapter dispatch and command output. Web owns the loopback listener and the
browser protocol. The capability gateway routes commands back through the same
catalog. Services coordinates locked reads, bootstrap, migration, world creation,
agent presence, assignment, source installation and durable mutation scopes.
Some command bodies still call runtime operations inside those scopes.

| Operation | Owner and durable scope |
| --- | --- |
| Select, rename or delete a world | `WorldCatalogMutations` checks the catalog entry against the exact file. Selection writes the index. Rename enrolls the index and document. Deletion includes affected assignment and Inventory references. |
| Place an agent or create a world | `WorldAgentPresenceService` and `WorldCreationService` use a recovered lock and current stores. `ProductWorldWriter` saves the exact world and synchronized artifact references in the same transaction as the assignment or catalog update. |
| Run an action or consume a provider reply | `PersistentWorldActions` and `PendingAgentTurns` use the world runtime transaction. The selected world and its Inventory references recover together. |
| Edit loaded stores | `ProductApplicationTransactionCoordinator.runLoaded` verifies the product paths, captures rollback state and delegates to the typed mutation. `ProductAgentCatalog` stages initialization inside the enclosing transaction. |
| Use or move a concrete object | World management uses its existing runtime transaction. Exact cell and Inventory scope moves use their dedicated application services. Each owner controls its own durable boundary. |

**Persisted formats.** `WorldDocument`, `WorldRuntime` and `WorldEvent` define
the installed journal, its replay and the CLI/Web export. The modular
`WorldAggregate` and `WorldReducer` work with `WorldEnvelopeRepository` for
library hosts. The two formats have separate decoders and no interchange
contract. A modular replay test covers that library path. The
[production contract tests](../Tests/MikroKhorosTests/ProductionWorldContractTests.swift)
exercise real materialization, movement, custody, rejection and reopening.

**Library hosts.** Domain and ObjectSDK supply exact values and declarative
definitions. Artifacts, Inventory, World and Templates own their respective
models. Application coordinates these models. Persistence supplies repository
and transaction abstractions. Presentation supplies read models. The modular
transaction coordinator tracks phases in memory. An embedding host must implement
and test its own durable commit, recovery and rollback. CLI and Web rely on
`ProductStateTransaction` for those guarantees.

## 3. Installed-product state

The default root is `~/.mikrokhoros`:

| State | Default location | Scope |
| --- | --- | --- |
| Runtime configuration | `config.json` | user-global |
| Agent identities, profiles, and world assignments | `agents.json` | user-global |
| Internal implementation catalog, Inventory folders, and source objects | `inventory.json` | user-global |
| Guided-console history | `console-history.json` | user-global |
| Pending provider exclusion | `provider-requests/<agent-and-reset-generation>/command.lock` | temporary per agent |
| Retained implementation bytes | `packages/<sha256>.json` | user-global |
| Credential versions | `credentials/<handle>` | user-global |
| Root treasury authority | `treasury-authority.json` | user-global key pin, world-local use |
| Root treasury private credential | `treasury-credentials/<handle>` | user-global signing authority |
| World catalog and current selection | `worlds/index.json` | user-global |
| World document or journal head, model histories and recent events | `worlds/<world-id>.json` | exact world |
| Immutable history pages for a segmented world | `worlds/<world-id>.journal/<sha256>.json` | exact world |

`MIKROKHOROS_HOME` selects another complete product root. `--config` overrides only
the configuration document. Inventory General, agent identities, configuration, and
template discovery are product-scope data. World-scoped Using, concrete membership,
copy, listener, notification, merchant, stock, and template operations use the
current World or the exact World selected temporarily by `--world`. Implementation
package records and bytes are retained for runtime validation and replay but are not
a separate canonical human surface.

The current shell directory is never a persistence selector. `world use` changes the
catalog’s persistent current-world pointer; `--world` never changes it. Agent-targeted
commands resolve the agent’s exact assignment first and reject a conflicting world
selection. Runtime authorization, lineage, and retention records contain exact world
IDs rather than file paths.

Inventory schema 5 stores the source/definition identity, General/World scope,
field-level inheritance and duplicate provenance, credentials, canonical
template-source provenance, and artifact retention keyed by exact World ID. World
schema 9 stores the WorldSpace graph, exact ObjectInstance locations and lineage,
template applications and repairs, runtime-adapter identity/state, instance
revisions, instance movement and management mutations, projected topology,
four-slot holdings, fixed agent attachments, World-local Using, credit snapshots,
signed credit records, operation envelopes, bounded nested-invocation receipts,
bounded external-effect receipts, model histories, and native provider
continuations keyed by exact agent ID.
The AgentStore is schema 3 and the administrative world snapshot is schema 2. The
world catalog schema stores exact IDs, names, timestamps, and the current selection.

Persistent documents are versioned and size-bounded. Mutating CLI processes are
serialized through a product-state lock. Writes use a temporary file, storage
synchronization, and atomic replacement. Template setup uses a cross-document
recovery journal so an interrupted product mutation resolves to its complete prior or
committed state before the next command loads files. Each journal records the exact
affected world IDs; credential collection is deferred until a world-deletion
transaction commits, so rollback can restore every retained artifact.

A prepared manifest restores the previous targets on recovery. Writing the
committed manifest fixes the decision. Recovery checks committed bytes before
retiring the marker. An interrupted cleanup after retirement leaves only
unreferenced backups for later removal. A marker that cannot be validated or
retired blocks subsequent writes. Cleanup cannot roll back a committed result.

**World storage.** The public document, legacy reader and portable export
share the schema-9 field model. The writer checks the remaining byte budget
as it emits compact JSON, with sorted keys, ISO 8601 dates and array slices of
up to 32 elements. Earlier indented JSON remains readable. Only a managed
`<world-id>.json` can address a journal directory. Short histories stay in
one file. A successful save at 1,024 events switches to journal version 1.
An earlier switch is possible from 64 events if a single file would exceed
the configured budget. The current head stores the ordered page digests,
logical counts and a recent schema-9 tail. A normal turn avoids rewriting
unchanged Inventory and sealed history.

Each page binds its world ID, ordinal and predecessor digest. New pages are
synchronized before the writer replaces the head. Only the head is a mutable
world target for a product transaction. An old head keeps its original pages
until the recovery decision. Restoring or validating a segmented target
requires its complete page chain. Retention that removes an old report rebuilds
the affected history in order. Collection after rollback, commit or deletion
operates only on pages belonging to the corresponding world.

Writers stage each replacement beside the destination using a short random
filename independent of the destination name. On Windows the per-file lock
also stages its process ID beside the lock directory, then moves the complete
marker inside. This keeps temporary paths short even for a 64-digit journal
page name. The final paths, lock names and on-disk format stay unchanged.

Template preflight and application compare the sealed page digests and
the complete mutable part of a segmented world. Edits to older reports
also bind the revised event positions. An unchanged `init` can check the
world without encoding its entire portable history in memory.

**Replay.** A compact entry reproduces a successful single command and its
operation envelope, or a standalone rejection. Packing requires equality
with the original events, down to activity fields and the identity tape.
Object invocations can carry one additional runtime ID. A partial response,
an extra entropy value, a signed transition or a richer envelope retains its
ordinary representation. Structural events and receipts stay in sequence.
The ordered envelope events supply the operation index and signed chain
after the source indexes have been checked. Replay indexes identities and
action positions, rejects duplicates and executes the original commands.
A compact turn must preserve the bearer of every registered wallet. Signed
custody changes retain full location and chain verification. The last
10,000 activities form a derived display window, independent of historical
operation counts. A sealed object invocation reserves its identity along
with the operation ID. Both are checked across pages and against the
unsealed history.

The CLI streams long exports in groups of up to 64 events or envelopes after
the validated read releases the product lock. The exported JSON has ordinary
schema-9 arrays. Accessing `WorldDocument.events`, `.operations` or generic
Codable explicitly can materialize the full arrays. Prefer `eventCount` and
`operationCount` for metrics. See [long experiments](long-experiments.md)
for recovery, costs and reproducible measurements.

An edit to either public history array materializes a portable copy and
retains the source head revision. A direct save to that same managed path
checks the revision inside the writer lock even if the replacement is small
enough for a plain document. An unrelated export path remains independent.
Aggregate capacity failures use `world.journal_limit` and preserve the
previous product commit.

**Read lifetime.** Status, agent and Inventory list/show, world list/show,
inspection, export, notifications and template list/show bypass mutation bootstrap. A read
recovers interrupted work under the product lock, validates shared configuration
and Inventory schema, then loads the requested stores. Direct world reads check
the selected document. A failed sibling does not invalidate an independent read.
A store obtained from `ProductReadContext` cannot persist edits, even when the
caller later acquires another product lock. A mutation must open fresh stores.
Opening a host may seed missing built-ins. Explicit migration validates the entire
registered graph and retains only documents needing a write. If a selected World
requires migration, a read stops without rewriting it. Selecting it with
`world use` verifies its identity and completes the validated migration before
changing the current selection. A malformed sibling blocks a migration that
depends on the full graph.

`world notifications follow` and the compatibility spelling `inventory reports
follow` bind to the exact World ID and product generation. Every poll opens a
fresh read, then releases the lock before the half-second delay. A product reset
ends the earlier follow session.

**Turn lifetime.** An idle agent prompt holds no product lock. A submitted line
reloads the exact world and assignment, executes and commits before rendering
the result. The shell stays bound to the original IDs. Multiple `--action` flags
in one command still supply a single batch. Replaying a recorded outcome does
not request another provider response or repeat an external effect.

**Piped experiments.** `shell <agent> --batch-size N` accepts one independent
turn per UTF-8 line from local redirected input. Each group of 1 to 512 turns
shares a recovered product transaction. EOF commits a final short group.
The session releases the lock while waiting for input and delivering each
JSON progress line. Before reusing the live graph it checks the reset
generation, configuration, mutable product documents, signing availability,
active package data and previously verified page metadata under the lock.
An interleaved edit ends the session. `--expect-operations` checks the absolute
initial world operation count. Every input line passes through the agent
action runtime. The progress stream omits per-turn presentation and reports
the number of rejected lines. Interactive and one-shot behavior is unchanged.

**Wait lifetime.** A package download retains its byte budget and reset
generation. The installer reacquires the lock, recovers, checks the host's
precondition and source policy, and publishes against the current limits and
Inventory. An overload receiving a caller-owned lock accepts local data only.
A pending agent request holds a separate per-agent lease. Its directory name
is the agent ID or, after a reset, the agent ID joined to the reset generation
with a hyphen. Each part preserves the original 32 ASCII hex digits. The host
checks the path through the owner file for links before it acquires the lease.
The provider receives one immutable invocation outside the product lock.
After reacquiring the product lock, the
service checks the reset generation, configuration, exact invocation and
revisions of the agent, Inventory, treasury and world documents. A stale answer
is discarded before acknowledgement. A matching answer runs through the normal
bounded response and persistence path.

Inventory schema 4 and World schema 8 are upgraded under the product lock and a
recoverable product transaction to schemas 5 and 9. Migration adds compatibility
source/definition/node/location/materialization lineage to legacy concrete objects,
preserves exact object, agent, custody, private-state, Using, and event IDs, and
does not create replacement equipment or duplicate facilities. Schema 7 receives
the earlier continuation-map migration as part of the World path. Coin/single-hand
formats and schemas older than those registered compatibility versions, AgentStore
schemas other than 3, and administrative snapshots other than 2 are rejected. The
retired `--workspace` spelling is rejected before product mutation.

When a read requires a schema upgrade, the CLI reports
`product.migration_required`. Run `khoros init` on a private copy after
taking a full backup. For the published 0.1.0 alphas the loader recognizes
the exact retained artifacts and decoded contracts for Athena, the
Objective Board, the Library and the Warehouse. The Marketplace continues
through ordinary validation. An existing installation keeps its facility
IDs, template lineage and history. Repeating `init` verifies the setup.

### 3.1 Human command architecture

`khoros version`, `khoros --version` and `khoros -V` report the build
without opening a world. `khoros --output json version` includes the World,
Inventory, AgentStore and journal format versions. A source archive
created with `git archive` can include its commit ID. With no archive
stamp the revision reads `unrecorded`. A study using a working checkout
should also record its commit and any local edits.

The executable target is a thin adapter over `MikroKhorosCLIKit`. Every executable
leaf is represented exactly once by `CommandKind` and one `CommandDefinition`.
Definitions supply the canonical path, help summary, ordered positional and option
fields, cardinality, semantic field kind/control, completion provider, current-value
resolver, foreground-input declaration, and history policy.

Both entry paths converge on the same named execution flow:

```text
one-shot tokens ────────→ CommandParser ─→ ParsedCommand ─→ CommandExecutor
console tokens or form ──→ CommandParser ─→ ParsedCommand ─→ CommandExecutor
```

`CommandCatalog.definition(for:)` and runtime dispatch use exhaustive switches.
Adding a `CommandKind` without catalog metadata or execution routing therefore fails
the Swift build. Domain handlers remain named functions so source-graph tools can
trace one-shot and console calls to the same mutation boundary.

The canonical catalog is the only advertised human vocabulary. It contains the
generic `world object interface`, `world object action`, and `world object view`
routes plus `world notifications list|show|follow`; package, direct Library,
Merchant, Messenger, and inventory-restock shortcuts are not advertised. Legacy
definitions may remain in the compatibility parser so old scripts receive a typed
tombstone or alias, but they do not appear in Help, autocomplete, interactive
discovery, or Web capability discovery.

`khoros` starts the guided console when stdin and stdout are terminals. `khoros
console` requests it explicitly. Bare noninteractive execution prints generated help;
explicit noninteractive console use fails with `console.tty_required`.

The console is an inline editor rather than a full-screen interface. A dependency-free
terminal abstraction has termios and WinSDK backends plus a deterministic fake. It
owns terminal mode, logical line endings, physical-row clearing, resize detection,
bracketed paste, cursor visibility, and restoration. Editing operates on extended
grapheme clusters while terminal-cell measurement handles combining sequences, CJK
width, emoji, and horizontal input scrolling.

The empty prompt renders a compact context header rather than the catalog. Typing or
Tab opens a height- and width-bounded palette. A complete quoted command line enters
the normal parser directly; a leaf command path without fields runs directly, while a
path with fields opens its catalog-generated form.

Known command paths open a form containing every declared field. Collection is
permissive: the host resolves the persisted/effective current value when the form
opens, while a declaration default remains only a fallback for a genuinely absent
value. Omission remains omission, and the ordinary parser and handler validate only
when the queued item executes. Completion reads bounded local state and never invokes
an object, model provider, remote endpoint, or operating-system shell. The first
choice for an existing value is **Keep current value**; selecting it is a semantic
form action, not the literal text of a configuration value. A World duplicate can also
choose **Use from General** for a field and remove that World-only override.

Inventory duplicate forms capture an explicit world selection. Management-action forms
resolve the selected source or exact concrete object, list its declared actions, and
ask for the selected action’s typed inputs. They still materialize ordinary tokens
and use the shared parser and executor.

Submitted commands enter a session-local FIFO. Each item captures its configuration
override, exact selected world, resolved values, and a queue ID. State locks and documents are acquired anew
for each item, so later items observe committed earlier mutations. Ordinary failures
do not stop later work. A leading `&` marks an error barrier; its failure pauses before
the next item while preserving FIFO order until `:resume`. Console controls are a
separate exhaustive enum and never enter `CommandParser`.

Ctrl-C clears a nonempty draft, cancels a form or foreground prompt, requests
cooperative cancellation of running work, and exits from an empty idle root prompt.
Paused pending work requires a second consecutive Ctrl-C before it is discarded.
Ctrl-D exits only while idle. Escape cancels the current editor/form interaction and
is not interpreted as Ctrl-C.

`CommandIO` serializes output and grants execution-time foreground ownership to
confirmation, hidden secret, and manual agent-action prompts. The renderer
restores the human draft, cursor, completion choice, and form position afterward.

Handlers produce one presentation-neutral structured result. Human terminals receive
headings, tables, complete detail identities, semantic ANSI status, and trusted
runtime-authored next actions. Redirected output defaults to canonical YAML; explicit
JSON is pretty-printed for finite results and newline-delimited for streams. YAML
streams use document separators. Machine modes never contain ANSI and multiline
values use YAML block scalars.

Human selectors resolve within the command's selected entity and world scope in this
order: complete runtime ID, unique ID prefix of at least four characters, then unique
case-insensitive exact name. The executor receives the complete resolved identity.
Package IDs and semantic versions retain their package identity syntax.

`khoros shell` uses the same terminal and line editor with its own exhaustive action
catalog, state header, help, history, and completion. Its typed rendering does not
modify `AgentTurn.text` or the model-visible action/result protocol. A submitted turn
containing an action failure is persisted and displayed once, then returns nonzero.

Successfully submitted forms are stored in a versioned, bounded, atomically replaced,
user-private history document. Only explicitly entered fields whose definition permits
history are retained. Secret material, hidden input, message/objective bodies, raw
actions, credential-bearing URLs, arbitrary management assignments, command output,
defaults not entered by the user, global context, and queue state are absent.

## 4. Unified Object SDK schema

`ObjectDefinition` is the immutable definition graph produced and validated from
the Object SDK. `ObjectPackageManifest` remains the compatibility wire/storage
encoding for that definition; it is not a second human-facing object model.
Unknown fields fail decoding. The same SDK declarations feed the Inventory Config
form, the exact World Using form, the CLI interactive console, and mikrokhoros Web;
clients do not copy or reinterpret the object contract. A definition contains:

- schema version;
- stable package ID and `major.minor.patch` version;
- display name and runtime;
- requested capabilities;
- package-selected installation behavior;
- initial object type, name, summary, public data, private state, durability,
  containment capability, invocation access, and functions;
- a validated root and owned-object graph with stable node keys, local parent IDs,
  and container-local coordinates;
- typed human configuration fields;
- typed management actions and result contracts;
- management views and optional listened-world-object scope; and
- human-notification title, body, payload, and byte contracts.

Implementation installation is content-addressed by SHA-256. Package ID, semantic
version, and content hash are internal validation/replay identities rather than
canonical navigation labels. Content for an existing ID/version is immutable. A
version removed from the internal catalog remains retained while Inventory records
and deployment snapshots reference its content.

Owned-object IDs are package-local construction identifiers. The package validator
rejects duplicate IDs, missing or non-container parents, cycles, and coordinate
collisions. Deployment replaces every local ID with a fresh concrete runtime ID.

### 4.1 Installation policy

```yaml
installation:
  on_install: create_inventory_object
  additional_inventory_objects: allow
```

or:

```yaml
installation:
  on_install: register_only
  additional_inventory_objects: deny
```

`create_inventory_object` registers the implementation and creates one default
Inventory source in the same Inventory transaction. `register_only` creates only the
internal implementation record. `additional_inventory_objects` is an implementation
policy; the human-facing install operation remains `inventory install` with an
object source.

Package versions coexist. Installing a new version leaves older packages, Inventory
objects, and world copies unchanged.

### 4.2 Runtime adapters

The installed CLI registers the closed declarative adapter and exact native adapters
for the first-party user-workspace, pencil, printer, and paper packages. Declarative
actions operate on bounded JSON state through a fixed interpreter:

- return;
- get;
- set;
- append;
- increment;
- toggle; and
- emit one declared human notification.

The manifest cannot create execution authority. Declarative packages do not import
code or directly call a shell, filesystem, network, or user machine.

Native Swift objects are trusted host implementations compiled into the embedding
process and selected through an exact package-to-adapter registration. A manifest
cannot register or activate native code. Portable JavaScript packages are rejected with
`object_package.runtime_unavailable` until a sandboxed cross-platform adapter
exists.

Finance is a runtime-owned authority domain, not an Object SDK capability. No
declarative or native package may mint credit, change a wallet balance or mode, sign
treasury records, forge custody, infer property ownership, or create/copy the
reserved `wallet.object` type. Packages can provide ordinary object functions and
human-management contracts. The runtime’s exact native generic human-management
providers are limited to Wallet, Messenger, and Objective Board. Agent-owned Wallet
`transfer` and trusted Merchant `buy` remain agent object functions mediated by the
runtime; Objective Index is a discovery surface, not a native generic management
provider. Funding requests travel as ordinary Messenger messages, and a message does
not itself authorize a deposit.

## 5. Inventory objects

An `InventoryObjectRecord` is a human-managed object source in the Inventory
document. Its scope is either General or one exact World. It stores the source
configuration and lineage used to create or install concrete objects; it is not the
concrete World instance an agent uses. It stores:

- runtime-issued source ID and user-facing name;
- package ID, version, and content hash;
- monotonically increasing revision;
- validated non-secret configuration and field-level inheritance/override state;
- opaque immutable credential-version handles and secret inheritance modes;
- requested and granted capabilities;
- object-defined management state;
- timestamps; and
- logical deletion state preserving lineage.

It is absent from `Harness`. It has no coordinate, bearer, holding or backpack state,
durability consumption, pickup lock, agent functions, or model-visible surface.

### 5.1 Human management contract

`ObjectManagementInterface` supplies one structured metadata contract for the CLI
interactive console and local mikrokhoros Web:

- `ManagementField`: short/long text, integer, decimal, Boolean, choice,
  autocomplete/object selection, navigation, URL, filesystem path, or secret;
- `ManagementAction`: stable ID, typed input names, capability requirements,
  mutating/read-only behavior, closed action, and structured result declaration;
- `ManagementView`: stable ID, structured source, result declaration, and optional
  listened-world-object scope; and
- `HumanNotificationDefinition` (legacy `ObjectReportDefinition` encoding): stable
  notification type and bounded title, body, and typed payload contract.

The runtime adds the standard human base interface: identity, implementation
provenance, readiness, missing fields/credentials/grants, revision, selected-world
deployment counts, stock/Using dependencies, listener status, notification summaries,
and generic configure/deploy/inspect/delete controls.

`WorldRuntime.managementInterface(for:)` returns the combined base and
object-defined description as structured data. The CLI renders that value directly;
mikrokhoros Web consumes the same service for its selected exact object panel.

Configuration updates are atomic. Every submitted field is declared, non-secret
values match their type, URL values use HTTP(S), paths are structurally valid, and
secret fields use the dedicated secret interface. Successful mutating
configuration, credential, capability, or management operations increment the
Inventory revision. Read-only actions and views preserve it.

Management state and human notifications stay outside agent prompts and model
histories.

### 5.2 Readiness

An Inventory source is ready to create a world copy when:

- every required non-secret field has a valid value;
- every required secret field references an available credential version; and
- every requested capability has been granted to that source.

Readiness is evaluated immediately before deployment or World Using installation.

### 5.3 Inventory scopes, internal folders, and duplicate provenance

The permanent Inventory root folder and `InventoryFolderRecord` hierarchy remain an
internal storage/provenance structure. They preserve source identity and legacy
organization metadata, but General and exact World scopes—not folders—are the human
navigation model. Folder names are unique among siblings and paths resolve through
the hierarchy for compatibility; exact runtime IDs remain authoritative for mutation.
An Inventory folder has no coordinate and never deploys as a World container.

Every Inventory source may retain one folder ID for that internal structure. Moving a
source between General and a World changes its scope and timestamps while preserving
its source revision, implementation state, credentials, grants, and World descendants
until the explicit scope-move cleanup completes.

`inventory duplicate` creates an independent World source from a General source,
with the same implementation content, configuration snapshot, management state, and
grants. The runtime records this relationship as fork provenance. The duplicate omits
credential handles, starts at revision 1, records its parent source and parent
revision, and is permanently bound to the exact selected World. A fresh duplicate
has no field overrides, so it follows General changes. Editing one field stores only
that World’s override; **Use from General** removes that override and resumes
inheritance. Legacy fork documents without an override map are decoded as fully
overridden for compatibility.

General and each World are shown as separate Inventory navigation scopes. General
lists reusable sources. A World scope lists only sources installed or moved into
that World; it has no Using tab. A World source may be a source moved from General,
a duplicate made from General, or one created directly in that World. A source can
be moved between General and a World,
preserving its identity. If other World duplicates depend on a General source, the
move requires the product’s explicit double confirmation and removes those dependent
duplicates and their World installations as one product-level cleanup.

World Using is deliberately outside Inventory. It is the world-local configuration
of an exact installed object: for example, Marketplace stock entries, prices,
targets, and caps. A product host operation may select a General source, create or
reuse its one World duplicate, install it into the selected World, and create its
Using record in the same product transaction. If that transaction fails, both the
Inventory source change and World change are rolled back. No object-specific CLI
command is required for that operation.

## 6. Credentials

`CredentialStore` is a cross-platform abstraction. The CLI implementation stores
each assignment as an immutable opaque version:

- interactive entry disables terminal echo;
- `--stdin` accepts automation input;
- `--from-env <name>` reads that environment variable at command execution;
- Inventory and world documents store only the version handle; and
- deployment captures the currently selected handles.

Updating or clearing a source credential changes future copies. Existing world
copies keep their captured handles. Secret values stay outside CLI output,
administrative snapshots, world exports, human notifications, errors, prompts, model
history, and package metadata.

Inventory persistence tracks artifact retention by exact world ID. After a
successful state save, credential versions with no live Inventory, managed-world, or
in-process runtime reference are collected.

## 7. SDK authority contexts

Authority is separated by call site:

- `AgentObjectContext` identifies one agent invocation;
- `UserObjectContext` identifies one human management operation;
- `ObjectDeploymentContext` identifies one world-copy creation;
- notification emitter (compatibility `ObjectReportEmitter`) emits structured human
  notifications during its bound invocation;
  retained emitters expire when that invocation returns; and
- trusted built-in Swift objects use an internal complete runtime context.

`ObjectInvocationIdentity` is constructed by mikrokhoros from registered runtime
objects. It binds invocation, concrete object, agent, world, and optional lineage.
Caller-provided names and arguments cannot replace these values.

`ObjectCapabilityBroker` and mediated service objects enforce grants at every
protected operation:

- world read;
- world write;
- world system;
- network; and
- opaque user-folder access.

Each world copy receives the grant snapshot captured by its deployment. Revoking a
grant from its Inventory source changes future copies and preserves existing copies.
External package APIs do not expose `Harness`.

`ObjectRuntimeAdapter` separates runtime-specific package behavior from Inventory,
deployment, and replay. It validates its exact package contract, creates default
management state, captures deployment state, instantiates concrete graphs, restores
bounded adapter state, and handles scoped human actions and views. Exact world
actions receive `WorldObjectManagementContext`, which carries trusted identity,
lineage, revision, grants, the selected instance, and mediated services without a
public full-runtime handle.

Public functions declare an `agent`, `object`, or `both` audience. Direct agent
actions can call agent/both functions. A nested call can call object/both functions.
Nested identity retains the root invocation and original agent while recording each
calling and target object, current invocation, lineage, world, and depth.

Relative reads and calls resolve one exact delta in the caller’s immediate space. A
placed caller uses its own coordinate; a held caller uses its carrier’s coordinate.
No compatible-target search occurs. The configured call-depth limit terminates
recursive chains. Source and target durability are deducted only after each
successful function completion.

## 8. Deployment, snapshots, and lineage

`khoros inventory deploy` resolves one ready Inventory source and one destination.
Destinations are:

- the WorldSpace; or
- an ordinary container object’s local space, including the local space inside an
  agent’s fixed Backpack.

The Backpack instance itself is never a deployment destination for relocation: it
is a fixed agent attachment and cannot be dropped, moved, or deleted. Only an
ordinary object may be materialized into or relocated within its local space.

Root-world `(0,0)` is the default. Exact occupancy returns
`placement.occupied`. Explicit `--auto-adapt` uses deterministic diamond-order
nearest-free placement.

Every deployment generates:

- one deployment ID;
- one concrete root object ID and one concrete ID for every owned object; and
- `ObjectLineage` containing source ID/revision, immutable definition ID/content
  hash, stable definition node key, materialization operation/reason, package
  ID/version/hash, deployment ID, and optional restock-rule ID.

`ObjectDeploymentSnapshot` stores the package manifest, deployable configuration,
credential handles, root and owned-object private state, current and maximum
durability, locks, captured grants, concrete IDs, parent relationships, coordinates,
and lineage. Replay reconstructs the complete graph from the snapshot and recorded
destination. It never reads the current Inventory source.

Existing world objects remain unchanged across source configuration, credential,
grant, and management updates; package catalog changes; package version installs;
package removal from the visible catalog; and Inventory-source deletion.

All normal production materialization—agent equipment, ordinary World install,
explicit Duplicate, restock, template application, and generated owned children—
goes through one verified materializer. The materializer validates the exact
definition artifact, captures effective Config and credentials, reserves the full
batch of locations, assigns lineage to every root/child node, emits deterministic
events, and rolls back the batch if any node fails. `freshCopy()` is an internal
adapter primitive only; it is not a public authority path and cannot bypass the
source, definition, reason, or product transaction.

The General Backpack source is reserved for agent lifecycle provisioning. A human
World install, explicit Duplicate, restock rule, or template application cannot
materialize a Backpack as an ordinary World instance; the fixed attachment is
created only by the agent-provisioning use case.

Adapter-backed snapshots additionally record runtime-adapter ID/version, source
adapter state, concrete instance revision, and any captured external-resource
bindings required to restore the graph without consulting the current source.

## 9. Copy discovery and deletion

The selected world indexes concrete objects by Inventory source and deployment.
Deletion requires one scope family:

- explicit world-object IDs;
- explicit deployment IDs; or
- every descendant of one Inventory source in the selected world.

A preview resolves exact IDs and containment consequences. Non-empty containers
require recursive deletion. Recursive scope includes every contained object,
including children with other lineage. Runtime targets are revalidated immediately
before commit. The operation removes only the resolved world objects and their exact
listeners. Stored notifications remain historical records.

The fixed agent Backpack is an explicit deletion boundary: a request targeting the
Backpack, or treating it as a movable/deletable subtree root, is rejected before
mutation. Ordinary objects inside its local space are still exact instances and may
be acted on under their own custody, lock, and subtree rules.

Inventory Config never invokes copy deletion. Inventory-source deletion and
World Using stock-rule deletion leave existing World objects in place.

Agent-attached equipment is ordinary `ObjectInstance` state with ordinary source,
definition-node, materialization, and location lineage. Agent provisioning uses the
same verified materializer as every other object, so each agent receives independent
Backpack, Wallet, Eye, Scratchpad, Messenger, and Calculator instances. Their
agent-specific placement is the difference: Backpack is a fixed attachment, Eye is
holding slot 1, and the remaining equipment is in Backpack local space. Wallet
authority still has its separate signed custody checks, and no package may fabricate
or copy the reserved Wallet type.

The Backpack is never a movable World object. It cannot be human-installed,
restocked, dropped, relocated, deleted, or captured as a template root.
`backpack open|close` only navigates the active Backpack space; ordinary contents
can be picked up, dropped, stowed, or relocated under normal custody rules.
Removing an agent from a World preserves its identity,
equipment instances, holdings, and wallet history for same-World re-entry. Deleting
the World removes that World-local concrete state and its signed ledger; user-global
agent identity and Inventory sources remain. Any custody-changing operation must
produce a signed custody record and update the canonical location commitment; a raw
object move cannot silently transfer wallet authority.

## 10. Human listeners and notifications

A listener is keyed by one exact concrete world-object ID in one world. Enabling
it does not mutate the object or notify an agent.

When an object emits a human notification, `WorldRuntime` validates:

- the object is still registered;
- exact listener enablement;
- Inventory/implementation/World lineage;
- declared notification type;
- title and body limits;
- typed payload fields;
- implementation payload limit; and
- global encoded notification limit.

The stored compatibility type `ObjectReport` contains the notification ID/time,
World ID, concrete object ID, Inventory source ID/revision, internal implementation
lineage, notification type, title, body, and structured payload. Configured
notification retention prunes older notification events from the World journal.

Notifications are human management data. Messenger broadcasts are agent-facing
notification data. These paths remain independent: a human notification does not
become an agent message, and an agent broadcast does not become a human notification.
The canonical human commands are `world notifications list`, `show`, and `follow`;
the former `inventory reports` spelling is compatibility-only.

## 11. Marketplace World Using and stock

When `default-khoros@1.1.0` is applied, its Marketplace is a `shop.object` requested at
`(0,2)@world`. Its Merchant child is anchored at shop-local `(0,0)`. A bare World
has neither object, and a newly installed Merchant has no stock by default.

Stock is not object Config and is not an implementation-level setting. It is World
Using data owned by the selected Marketplace/Merchant instance. The human opens the
Marketplace’s generic World Using surface, selects a source from Inventory General,
and submits one stock entry. The product host validates the exact Marketplace root
and Merchant, creates or reuses the one World duplicate, installs it into this World,
and creates the stock entry in the same product transaction. A World source moved
from General or a World duplicate may be selected directly; a General source is never
used as an unbound stock source.

A `RestockRule` stores:

- the world-bound Inventory source ID;
- the exact Merchant ID and World-local rule ID;
- price and enablement;
- the target stock level;
- the lifetime total cap;
- requested shop-local placement and adaptation policy; and
- every concrete object ID and creation-time price produced by the rule.

**Target stock** is the saleable level to maintain, not an initial or one-shot
quantity. **Total cap** is the total supply ceiling across the rule’s lifetime:
initial fill, manual fills, purchase-triggered replacements, and objects later sold,
picked up, or removed all count. Rule creation fills up to the target while the cap
allows it. A sale or claim computes the post-sale deficit and immediately fills as
many items as possible, including more than one item when required. Raising a cap or
target can fill a current deficit immediately; lowering a target never deletes excess
stock. A cap cannot be lowered below the number already created.

Every concrete stock item remains physically placed in the Merchant’s shop at the
nearest deterministic free coordinate. A purchase validates exact stock lineage,
shop placement, saleable lock, full payer Wallet ID, bearer rights, payment mode, and
replacement readiness before moving value. The purchased item receives an allow-only
buyer claim and stays in place until the agent picks it up. Existing stock and
purchased instances retain their own price, state, and lineage; future replacements
capture the current World-bound source revision.

The live interpreter and the purchase journal parse the same object invocation.
A buy requires a nonempty, unambiguous item selector and the exact payer Wallet ID.
A successful action captures the signed record, receipt, notification, buyer claim
and replacement evidence before the next action can move the item. During replay
the indexed purchase is validated and applied at that action. The later envelope
event checks the journal without reinstating a claim cleared by a subsequent pickup.
This also applies to batches returned by a model. The document format is unchanged.

When a lifetime cap prevents a rule from restoring its target, the host emits one
persisted human `Notification` per exhaustion episode. Repeated checks do not spam
the human; the episode resets after the deficit is resolved or the cap/target change
allows recovery. This notification is World-local and distinct from an agent
Messenger broadcast. The Merchant’s agent-facing `catalog` and `buy` functions
remain separate from the human Using surface; no Merchant-specific human CLI command
is required.

## 12. World and containment

`WorldSpace` is the root host space; it is not a fake `world.object` instance. A
container is an ordinary object with a `Space`. Each space is an infinite sparse
map:

```text
Coordinate(Int x, Int y) -> zero or one MikroObject
```

Negative and distant coordinates are valid. Coordinates are local to their
container. Containment cycles and duplicate runtime identities are invalid.

Structural paths combine coordinates, names, and IDs:

```text
(0,0)@world/(0,1)["Workshop"#w]/(3,-2)["Chest"#c]
```

Names are display data. IDs authorize identity-sensitive operations.

The ordinary human `world object list` is the exact World object index, not a
root-only installation list. It lists every concrete instance in the selected
World: direct WorldSpace occupants, nested container members, held objects,
attached equipment, owned definition children, and concrete Marketplace stock.
Each row carries the exact object ID and derived location/path plus source,
definition-node, and materialization lineage. Inventory remains the source catalog;
the index may therefore contain many instances for one source without creating
extra Inventory cards. A bounded World map can show direct occupants, while exact
object inspection, pinning, delete, and Using resolve any indexed instance.

### 12.1 Exact-instance management and live user workspaces

The human can list, inspect, render the management interface for, act on, view, and
relocate one exact concrete World object. Actions and views declare Inventory,
World, or both scope. A mutating World action increments only the selected instance
revision. An ordinary movable object can change containers or coordinates
atomically; the fixed agent Backpack returns `object.fixed_agent_attachment` and
offers only its dedicated `backpack open|close` operation; filesystem-projected
descendants return `object.anchored`.

The same generic World-object management contract covers every verified native or
implementation-backed object. Inventory exposes Config for a source; World
exposes Using for the exact installed instance. Its interface exposes declared
actions, views, navigation, input kinds, scope, mutation status, and structured
result shape. Wallet may declare `deposit`, `deduct`, and `setMode` plus balance
and statement views; Messenger declares bounded thread/message navigation and
composition; Objective Board declares human-only post/ack and objective views.
These are examples of the shared contract, not special frontend architectures. The
CLI uses `world object interface`, `world object action list|run`, and
`world object view list|show`; it does not maintain a parallel coin, message,
Merchant, or objective command vocabulary.

Messenger’s human Using surface is therefore an ordinary exact-object surface.
Its SDK presentation keeps three semantic roles, but they are not three competing
content panes. On wide Web layouts, the `.context` Contact dropdown, the
`.navigation` Conversation dropdown, and the declared New Thread action form one
compact three-up selector strip; at narrow widths the same controls stack in that
order. The `.detail` role owns one full-width conversation/history surface below
the strip. A message composer is conditional on a valid contact and selected
thread and is rendered from the declared action rather than from a Messenger-
specific frontend. The CLI and Web render the same declared roles, views, actions,
and exact IDs in dependency order. Changing the contact clears the downstream
thread and history selection before loading the new scope; a contact such as
Athena can never appear as a thread for Sol. Read and delivery receipts are
displayed only from authoritative message state, never inferred from list order or
timestamps. There is no global Messenger hub or special `messager` command. The
exact Messenger instance may be pinned and opened after relocation; whether the
agent can send is derived from that instance’s current custody and authority.

Agent-facing functions are a distinct authority surface. An agent may invoke
`transfer` only on the exact Wallet it currently owns. Objective Board `view` and
Objective Index `list` discover human-posted objectives; the child Objective exposes
`read`, `register`, `progress`, `final`, and `revision`. The trusted Merchant exposes
agent `catalog` and `buy`, and `buy` requires the exact full payer Wallet ID.
Objective Index and Merchant are not native generic human-management providers.

Native management receives the exact registered object and the selected world under
the product lock. Before each operation it revalidates registration, current
instance revision, object lineage/lock, bearer property rights where applicable,
capabilities, full wallet IDs, and typed bounded inputs. Results are safe structured
projections: private wallet records, credential bytes, hidden host paths, and another
bearer’s private subtree never become a generic view or an agent prompt.

The first-party `user-workspace.object` is a deployed container backed by one or
more named folder bindings captured from a world-bound Inventory duplicate. Each mount
records an opaque binding ID, human-only canonical path, requested local coordinate,
and read-only/read-write mode. The world surface contains:

- `user-folder.object` containers for directories;
- `user-file.object` objects for regular files; and
- non-traversable `filesystem-link.object` objects for symbolic links.

Projected IDs derive from deployment seed, binding ID, and relative path. Existing
paths retain IDs and coordinates across refresh and restart. New entries use the
ordinary deterministic diamond-order placement around local origin. Relevant look,
inspect, entry, list, read, write, and human-management boundaries reconcile the
affected directory. No watcher or daemon is required.

Agent-visible state contains mount aliases and relative paths. Host paths remain on
the human management surface. Projected text functions return bounded structured
untrusted data. Text operations reject non-UTF-8 content; symbolic links are visible
but never followed.

`pencil.object` is a held 100-durability tool that addresses one of eight neighboring
cells and calls `write`, `append`, or `clear`. `printer.object` is a 100-durability
surface machine that calls `write` at its configured output delta, initially
`(0,-1)`. `paper.object` is an ordinary movable implementation of the same writable
function interface. Compatibility comes from function audience and signature, not
target type.

## 13. Agents and occupancy

Agent identity, world membership, and AI profile attachment are independent. A
user-level `UserAgentRecord` owns the runtime-issued identity, display name, action
preference, exact equipment references, AI profile, and optional
`AgentWorldAssignment`. It has no coordinate or concrete possession state.

`agent create` changes only the user-level catalog. `agent add` uses the current
world or a temporary `--world` selection, records the first exact world assignment,
registers a concrete agent snapshot in that world, and performs placement. An
assigned identity cannot be registered in another world. Removing it from the world
surface keeps its assignment and concrete world state, allowing later re-entry into
the same world. `agent add` never creates a new identity. The World browser action
does not change focus or follow state and does not run provider processing; provider
follow-up remains a separate CLI workflow.

Concrete registration resolves the six equipment sources from Inventory General and
materializes one independent set per agent: Backpack, Wallet, Eye, Scratchpad,
Messenger, and Calculator. The Backpack is attached to the exact agent and owns a
local space; Eye starts in holding 1; Wallet, Scratchpad, Messenger, and Calculator
start in Backpack local coordinates (Wallet at `(4,0)`). Every instance receives
source, immutable definition/node, materialization, and location lineage. Later
entry preserves the exact equipment IDs, all four holdings, and wallet history.
World replay uses the concrete snapshots and journal; it never creates a second
equipment set or resolves lineage from a type/name heuristic.

Profile mutation for an assigned agent follows its exact world assignment. A
conflicting explicit world selection fails. The runtime updates the user record and concrete agent together, then immediately
processes the latest eligible unread carried notification. An unassigned agent may
receive a profile in the user catalog before its first world placement.

An agent has exactly four independent holding positions. The primary position is a
small integer (`1...4`) and selecting it is O(1); the runtime never searches for a
held object by type, name, or coordinate. `pickup` and `drop` operate on ordinary
held objects in the primary position, while the other occupied positions remain
carried and participate in ownership and broadcast eligibility. Backpack is not a
holding item: it is a fixed attachment and cannot be dropped, moved, or deleted.
`backpack open|close` changes the active Backpack space; only ordinary contents
relocate. Holding roots are nonmaterial: they do not block a World coordinate or
turn the bearer/object pair into a material occupant. A standing object remains a
separate WorldSpace surface.

Property rights are universal and recursive. `ObjectLocationIndex` traverses every
world root, every holding root, and every backpack subtree, including inactive
agents, and assigns each concrete object a canonical path and optional bearer. A
nested child has the same bearer as its root. World-owned objects have no bearer;
agent-owned objects are accessible only to that exact agent. Duplicate placement,
ambiguous bearer, cycle, orphan, and depth-limit states fail closed. Names, object
types, coordinates, package lineage, and human selectors are never ownership
authority.

World mutations use a ticketed first-come-first-served queue. Competing pickups
resolve in queue order, and the first successful removal owns that concrete object.

## 14. Perception and object surfaces

Automatic self-state contains agent identity, structural path, all four holding
surfaces with the primary slot, standing surface, and the exact Wallet ID, balance,
mode, and debt projection. A model sees only its own bearer subtree; private wallet
records, treasury credentials, custody commitments, and another agent’s holdings are
not projected.

The genesis eye’s `look` function returns a 5×5 area centered on the agent. The eye
is a normal object with possession, durability, lock, sale, storage, and replacement
semantics.

Object surfaces include ID, type, name, summary, condition, current/full durability,
container capability, origin, and small public data. `inspect` adds pickup-lock,
lineage, captured grants, invocation access, and exact public function signatures.

## 15. Agent request and action protocol

The agent system field defines world-action syntax and safety boundaries. The input
field contains current quoted notifications and self-state. HTTP message adapters
preserve provider-level role separation. A local coding CLI instead receives one
length-bounded and escaped prompt envelope; this is a transport constraint and is
not represented as a provider system role.

After model-history compaction, the runtime adds a data-only checkpoint and rebuilds
the complete system field for the next request. Mutable world data is not promoted
into the system role.

The action grammar is:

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

A model response is split into nonempty lines. The accepted prefix is bounded by the
smaller of the agent preference and runtime ceiling. Excess lines produce a warning.
Accepted actions execute in order and stop at the first error. Successful commands
are quoted in their result receipt. Failed or rejected action text is omitted.

Results and interleaved notifications form one ordered YAML-compatible event stream.
Stable error codes carry bounded details and concrete generic recovery hints.

### 15.1 Provider core and local coding CLIs

`AIAdapterRegistry` is created for the command/runtime lifecycle. It combines shipped
HTTP definitions, 27 shipped local-CLI definitions, and strict declarative custom
definitions from `<MIKROKHOROS_HOME>/adapters.local.json`. Shipped duplicate IDs are
a programmer error. A duplicate, malformed, unknown-key, over-limit, or incompatible
custom definition rejects the complete custom file while leaving shipped definitions
available. A custom definition must inherit exactly one shipped local adapter; it
cannot inherit another custom adapter or introduce a parser, closure, command
template, shell expansion, literal environment value, or executable code.

Public adapter metadata is separate from the internal runtime definition. A local
definition declares executable candidates and an optional environment override,
version/help/auth/model probes, fallback model metadata, prompt delivery, one of the
eight closed wire formats, one closed event parser, session strategy, permission
policy, environment-name references, and bounded timeouts. All 27 adapters share one
process engine and argument-builder surface. A new adapter needs a new parser only if
it introduces a wire format that none of the closed parsers can interpret.

Executable resolution uses an exact configured path or adapter environment override,
`PATH` with Windows `PATHEXT`, common user toolchain locations, declared fallback
names, and then the packaged macOS Codex location. The selected path is reused for
version, capability, authentication, model, and execution calls. Probes run by direct
argv in a neutral temporary directory. At most eight adapters are diagnosed at once;
within one adapter the version/compatibility gate runs before concurrent help, auth,
and model probes. A failure is isolated to that probe or adapter, and output remains
in deterministic registry order. The default probe timeout is five seconds with a
60-second hard cap.

Dynamic model metadata takes precedence over fallback metadata, but `default` is
always present and the runtime never silently substitutes another model. Codex uses
`codex login status` and `codex debug models --bundled`, falling back to
`codex debug models`. Coding CLIs consume their own installed login and configuration;
`local-cli` profiles reject provider endpoints. Profile fields such as reasoning,
service tier, temperature, output-token limit, credential reference, and working
directory are accepted only when the selected adapter definition supports them.

`ProviderProcessRunner` launches the selected executable and argv directly through
Swift Subprocess. It never invokes a shell, platform command interpreter, or
repository script. Standard input, output, and error streams use Swift concurrency.
Frames are parsed incrementally, are limited to 1 MiB, and feed only final assistant
text to world-output validation. Thought, progress, status, permission, tool call,
and tool result events never become action text. Malformed JSON, invalid ordering,
unknown protocol frames, an oversized frame, or a successful exit without a terminal
assistant result fails closed. Final text remains bounded by
`maximumProviderResponseBytes`; only a 64 KiB path-free error tail may be retained for
classification and it is never stored in world history.

Activity resets an adapter-defined inactivity watchdog; there is no total-duration
deadline while valid activity continues. Cancellation, inactivity, caller
disconnect, and task cancellation converge on one idempotent process-tree teardown.
POSIX launches a dedicated process group and sends TERM before KILL after three
seconds. Windows uses a process group and kill-on-close Job Object. ACP sends
`session/cancel` before process teardown. ACP execution performs `initialize`,
`session/new` or `session/load`, optional model configuration, `session/prompt`,
permission handling, updates, and the terminal response in protocol order.

Cold local invocations receive the immutable action protocol, bounded prior history,
and current observation in an escaped envelope. Warm native-session invocations send
only the new observation. Claude and CodeBuddy use generated CLI session IDs; Codex
and OpenCode capture their structured-stream IDs; DeepSeek Harness keeps its profile
stdio continuation; AMR uses ACP `session/load`; other shipped adapters are
stateless. A recognized resume-not-found response clears the continuation and makes
exactly one cold retry. Authentication, model, protocol, timeout, and tool failures
are not retried, and no error ever causes cross-adapter fallback.

World schema 9 stores at most one single-line 512-character opaque continuation per
real agent. The continuation is written in the same atomic world save as accepted
model history and the action journal. Profile identity, model/options, or canonical
working-directory changes; profile clearing; provider/protocol failure; rejected
output; any failed world action; and concrete-world removal invalidate it. Each agent
defaults to a lazily created owner-private directory under
`agent-workspaces/<world-id>/<agent-id>/`. A custom working directory must already be
an absolute directory and is canonicalized before launch. Default workspaces are not
deleted with the agent or world because they may contain files created by the CLI.

Selecting a local coding CLI is the human’s consent for that trusted CLI to use its
existing login, configuration, tool permissions, and adapter-defined network policy.
Its coding tool loop runs outside the world-action transaction and may change files
or contact the network before final text is accepted; those effects cannot be rolled
back by mikrokhoros. The final assistant text still passes output safety, action
parsing, exact capability mediation, and the world transaction. A legacy
`role-separated-bridge` profile remains decodable, inspectable, clearable, and
replaceable, but has no request encoder, HTTP client, or execution path and returns
`ai.profile_bridge_removed` when invoked.

## 16. Messenger and broadcasts

Each agent receives one exact Messenger `ObjectInstance` materialized from the
General Messenger source. The human opens the exact Messenger Using surface by
object ID. The surface is a single vertical flow: **Contact** is a dropdown for
one exact Agent or exact World Object; **Conversation** is a dependent dropdown
whose options are only persistent threads for that selected contact; and the
conversation history occupies the main surface below them. The SDK still declares
the corresponding `.context`, `.navigation`, and `.detail` roles, so the same
renderer can be used by other objects without a Messenger-specific layout. A
**New conversation** action opens its title field only when invoked. The message
composer appears only after a conversation is selected. Changing Contact clears
the selected Conversation and history before the new contact is resolved. System
broadcasts such as Athena notices remain durable broadcast input and never appear
as contact conversations; in particular, Athena must not appear in Sol’s
Conversation options. A Messenger with no persistent conversation shows an empty
state and the New conversation action, but emits no synthetic `Messages` thread.
Each message’s sent, delivered, read, or failed state and timestamp are rendered
from authoritative persisted read-receipt state. Agent-side thread reads retain
Python-style indices and ranges, and reads create receipts.

In World, **In this space** lists up to eight placed objects from the selected
container projection. **All world objects** opens the paginated index of exact
instances across the selected World, including nested, held and attached objects.
**Inventory** in the top bar opens source configuration. An object shortcut
retains its exact ID and is valid only in its original world and container.

A Broadcastable object has a listener interface. Notification eligibility requires
the exact source object to be in one of the recipient’s four holdings or recursively
inside that recipient’s backpack. Putting the source back into possession, entering
the world with it, or attaching an AI profile queues a bounded oldest-first
enumeration of unread events. Every event is durable world state: it survives
provider failure, profile detachment, restart, and replay, and remains pending until
the bearer can receive it. Delivery acknowledges an exact event ID only after
accepted model output is persisted. Every delivery revalidates the source’s current
bearer through `ObjectLocationIndex` and projects only bounded public preview data.

Messenger priority markers are labels: `!`, `!!`, and `!!!`. Ordinary messages
may omit priority. The agent decides how to respond. A human funding request or
announcement uses this ordinary Messenger surface; message text never mints credit,
changes wallet mode, or bypasses the signed treasury operation. The recipient and
any wallet named in a subsequent transfer are resolved to complete runtime IDs.

### 16.1 Wallet economy, treasury, and custody

The wallet is a bearer capability represented by an exact Wallet instance
materialized from the General Wallet source and attached to one agent’s fixed
Backpack at `(4,0)`. Its object data contains no balance and cannot be human-copied
through ordinary Duplicate, fabricated by a package, or materialized outside the
agent-provisioning authority.
Spend authority is valid only when all of these agree:

1. the wallet registration names the exact wallet, agent, world, issuer, and backpack;
2. `ObjectLocationIndex` currently resolves that wallet beneath one of the agent’s
   four holdings or backpack attachment root (not a name, type, coordinate, or stale
   registration); and
3. the invoking agent is the exact registered bearer.

Credit uses strict decimal parsing (at most two fractional digits) and signed 64-bit
minor units. A finite wallet rejects agent transfers and merchant purchases that
would make its balance negative. Unlimited mode bypasses sufficiency only for an
explicitly priced merchant purchase, whose nominal amount remains positive but whose
applied amount is zero. An unlimited wallet’s peer transfers still consume its
retained finite shadow balance. Both modes remain bounded by integer overflow, exact
wallet identity, exposure caps, and record validation. Human funding is an ordinary
authorized deposit operation reached through the Messenger/object-management
workflow, not an agent-controlled mint.

One root treasury authority is stored outside the world file. Its public key is
Ed25519, its key ID is domain-separated and derived from that key, and its private key
is retained only through an opaque credential handle. The authority is bootstrapped
once only with explicit confirmation that no economy state already exists; loading
never rotates or reseeds it. The default authority document is limited to 1 MiB.

Every world-local credit record is signed by that authority and binds the exact world
ID, key ID, operation ID, transaction ID, action index, actor, mode, account IDs,
amounts, post-balances, treasury delta/balance, and causal object/function/merchant/
item IDs. Records hash their canonical signed bytes and form a strict chain from the
64-zero genesis prior hash. Verification rejects a wrong world, key, signature,
prior hash, duplicate record ID, unknown field, malformed time, or over-limit payload.
The ledger invariant is explicit: the signed treasury balance equals
`totalDebt - totalPositive`, the negative of net wallet issuance. A transfer/purchase
or funding operation is committed only if the wallet balances, treasury contribution,
object mutation, and durable notifications agree with that invariant.

World event persistence carries a `WorldOperationEnvelope` containing the exact
operation ID, world, actor, timestamp, action index, optional idempotency key, signed
credit records, object revision mutations, receipts, unread/acknowledgement changes,
and sanitized activity. The product lock serializes application. Replaying an
envelope verifies the world and each signed record, rejects revision regression and
invalid bearer notifications, and treats an already-seen operation or record as a
no-op. A missing or mismatched private credential loads the authority and signed
history in verify-only mode; inspection and verification remain available, while all
mutations fail closed.

Custody entries are signed in the same chain. Each entry names the exact wallet, old
and new bearer, old and new canonical location commitments, and the prior custody
commitment. A custody change is valid only when the old commitment matches the
recorded chain and the new commitment comes from the current `ObjectLocationIndex`.
This is local tamper evidence and replay protection; it is not a blockchain, network
consensus protocol, or external settlement/finality layer.

The economy enforces bounded identifiers and notes (256 characters), at most 512
causal IDs, at most 10,000 accounts/custody entries per record, integral-second
timestamps, and the configured world/document limits. These caps protect parsing,
canonicalization, persistence, and model projection; they do not create a second
authority or a package finance API.

## 17. Bare worlds and `default-khoros`

The root `WorldSpace` is an empty infinite sparse container when created. Core
constructors, missing-world reads, `status`, `doctor`, and template discovery do
not synthesize facilities. `world create` without a template selection persists a
bare world named `world` unless the human supplies another name. The Web Create
World dialog explicitly offers a selector defaulting to `default-khoros@1.1.0`
plus an `Empty` choice; scripts and APIs that omit the selection retain the
compatibility Empty behavior. The selector describes the five facilities
supplied by the built-in template. Neither creation path adds an agent on its
own. The starter agent belongs to the initial product setup performed by
`khoros init`. Creating an agent identity and placing it at a world coordinate
are separate operations.

`WorldCatalogStore` owns the user-global `worlds/index.json` document. World file
locations are derived only from runtime-issued IDs. The catalog’s current-world ID
is a human interface selection, never agent or model authority. Creation selects the
new world, `world use` changes the saved selection, and `--world` captures a temporary
exact selection for one command or console queue item. World deletion removes only
the chosen concrete world, clears affected agent assignments and artifact-retention
references, and leaves user-global sources and identities intact. With one remaining
world it becomes current; with zero or multiple worlds the pointer is empty.

`WorldTemplateCatalog` exposes two human groups: Built-in and My templates. The
security layer still marks built-in definitions as trusted host-registered
artifacts, but “Trusted templates” is not a primary human label. The Templates
view provides **Create new template** for immutable, versioned user definitions.
`WorldTemplateService` performs read-only preflight and atomic application. The
installed CLI registers the current definition, `default-khoros@1.1.0`, composed
from five ordinary first-party object sources. The Marketplace component uses its
1.1.0 implementation contract, including the human World Using stock surface:

| Component | Requested root coordinate | Package-owned child |
| --- | ---: | --- |
| Athena | `(0,-2)` | none |
| Objective Board | `(1,-2)` | Objective Index at local `(0,0)` |
| Library | `(-2,2)` | Library Catalog at local `(0,0)` |
| Warehouse | `(2,2)` | Warehouse Directory at local `(1,0)` |
| Marketplace | `(0,2)` | Merchant at local `(0,0)` |

Applying the current template verifies only its exact trusted implementation
artifacts, resolves the five active public General sources, and creates or reuses
one ordinary World duplicate per component in the destination World. It does not
manufacture a hidden `/Templates/default-khoros` source hierarchy. The retained
`InventoryTemplateSourceProvenance` path exists only for exact legacy applications
and repairs whose persisted lineage already names those canonical sources. Names,
folder paths, compatible user sources, and package types do not confer a legacy
template role. Moving or renaming a legacy source keeps its role; deleting it leaves
concrete facilities unchanged and makes that exact compatibility source eligible
for explicit recreation.

The Marketplace component is installed with an empty Merchant stock. Stock entries,
prices, target levels, total caps, and exhaustion notifications are World Using data;
template application does not invent merchandise or a default restock rule.

### 17.1 User templates

The human Templates view has the groups **Built-in** and **My templates**, plus a
visible **Create new template** action. “Trusted” describes internal artifact
verification only; it is not a primary human group. A user template is immutable
and versioned. Editing means creating a new template version or Duplicate, never
mutating a definition already referenced by a World.

Creating a template takes a deterministic snapshot of the selected WorldSpace and
its ordinary nested object graph. The snapshot preserves exact definition/source
references, sanitized non-secret Config, owned-child composition, and relative
placement; it strips concrete IDs, agent IDs, deployment/event IDs, credentials,
Using state, wallet balances, messages, listeners, notifications, runtime locks,
and other live World state. Agent actors, holdings, attachments, and every object
inside an agent-custodied Backpack are excluded and reported in the preview. The
Backpack itself is a fixed attachment and can never be human-installed, restocked,
dropped, moved, deleted, or captured from the WorldSpace. If an ordinary placed
object lacks a verified source,
definition node, or materialization evidence, preview fails with its exact object
ID and reason instead of silently omitting it.

Applying a user template materializes the sanitized graph topologically through the
same verified materializer and product transaction as an ordinary install. A
template may intentionally materialize multiple nodes from one source; this is
explicit template composition, not an ordinary-install duplicate. Missing artifacts,
placement conflicts, and rollback failures are surfaced before a partial World is
committed.

The catalog also retains one exact compatibility definition,
`default-khoros@1.0.0`, whose template content hash is
`49b2abe3c8bd7337cfcd3c4593495a3c8115a87cab3122b227db9984e3b87adc`. A persisted
world with that identity continues to use its original application, facility roots,
children, coordinates, and deployment lineage. Its legacy Marketplace 1.0.0
implementation is accepted only when its retained bytes have the trusted content
hash
`7a0109fc0c7a207c113f0edc13693b16fd08f617e55791602c2472d5ef14c8d5`.
The migration to 1.1.0 is a canonical management overlay: it exposes the current
Marketplace World Using actions and status without installing 1.1.0 bytes, changing
physical identity, or creating a duplicate facility. If the exact hidden legacy
artifact is absent or its hash does not match, preflight fails with
`world_template.migration_artifact_missing`; it never substitutes the current
artifact under the old lineage.

Every facility deployment has distinct package, Inventory, deployment, concrete,
and template-component lineage. Top-level facilities use ordinary package locks.
Their declared service children belong to the package graph and are not separate
Inventory sources. Objective, Library, and Athena events record exact facility IDs,
so replay never resolves authority by name or coordinate.

Preflight reserves placements in manifest order. An unrelated occupant causes
`world_template.placement_conflict`. Explicit `--auto-adapt` assigns only missing
conflicting components to deterministic nearest-free coordinates and records both
requested and actual positions. Healthy components retain their identities,
coordinates, state, listeners, notifications, and descendants. Reapplication is a
zero-mutation success; repair deploys only missing components from the canonical
source’s current revision.

Template setup spans implementation-artifact visibility, Inventory, world, configuration, and
agent documents. A product transaction records exact targets, prior existence,
validated backups, staged hashes, and commit state. The next locked CLI invocation
rolls back an interrupted prepared transaction or completes cleanup of a committed
transaction before loading product state.

`khoros init` is the no-prompt composition of configuration creation, canonical
implementation/source setup, idempotent seeding of every public General source,
a world named `default-khoros`, template application, and one unprofiled `agent`
at root origin when the world has no registered agent. It makes no provider call,
never auto-adapts, and is idempotent. The General seed includes human-facing
equipment sources (Backpack, Wallet, Eye, Scratchpad, Messenger, and Calculator)
as well as the public facility roots; the agent lifecycle then materializes its own
independent equipment instances from those sources. Backpack is a fixed attachment,
not a template or World drop target.

The current line is Inventory schema 5, World schema 9, AgentStore schema 3, and
administrative snapshot schema 2. Inventory 4 and World 8 receive the transactional
migrations described in section 3. The migration preserves legacy concrete IDs,
locations, agent custody, Using state, private state, and event order while adding
compatibility source/definition/node/materialization lineage. It does not create
replacement equipment or duplicate facility roots. Coin/single-hand world
documents, schemas older than registered compatibility versions, older agent
catalogs, and older administrative snapshots fail closed. No other automatic
migration or compatibility conversion is part of this runtime.

Built-in object families also include portals/keys, summoners, containers,
merchants, objectives, Library catalogs/documents, and Warehouse directories.

## 18. Configuration and diagnostics

`RuntimeLimits` and the console configuration own the configurable runtime limits.

- action and response characters/count;
- provider response bytes;
- model field/input/history/context characters and messages;
- notifications per request;
- protected verbatim overlap window;
- implementation, agent-catalog, Inventory, World, and notification bytes; and
- Inventory folders, nested object calls, mounted folders, projected entries/tree
  depth, and projected file read/write bytes; and
- retained notification count;
- console-history bytes; and
- console input characters, queue depth, history entries, and suggestions.

The economy adds fixed structural limits for two-decimal minor-unit amounts,
256-character wallet/record/custody identifiers and notes, 512 causal references,
10,000 accounts/custody entries per signed record, integral-second timestamps, and
the 1 MiB treasury-authority document. The world-byte limit applies to each
physical world file, including the head and every page. The fixed journal
limits are 1,024 logical events per page, 16,384 pages, 512 MiB of page bytes,
4,000,000 logical events and 1,000,000 events outside compact runs. The
experiment reader also bounds an input line at 64 KiB and a group at 8 MiB.
A limit failure aborts publication of the affected group.

The configurable limits are positive settings exposed by
`config keys/get/set/reset`. Cross-field relationships are validated before save.

The destructive `data reset` operation is a separate product-level control. It
targets the exact product root (by default `~/.mikrokhoros`), presents a bounded
entry count, requires an explicit first confirmation, waits approximately five
seconds, and requires a second confirmation before deleting the root. The CLI uses
`khoros data reset --delete-data`; non-interactive callers must also provide
`--confirm-delete-data`. Web Settings uses the same host-owned challenge and
countdown rather than implementing a second reset mechanism. A successful reset
recreates the empty product root, then idempotently seeds every public General
source exactly once so the process can continue. It does not silently create a
World; World creation still chooses `default-khoros` or explicit `Empty` through
the appropriate Create World request.

`khoros doctor` validates runtime configuration, the user-level agent catalog and
assignments, World replay, implementation-cache hashes and manifests, Inventory
lineage, credential-handle availability, deployment snapshots, template hashes and
event order, canonical source provenance, component placement and lineage,
listeners, notifications, World Using stock rules, and pending product-transaction
recovery.

## 19. Security posture

The human is the ultimate authority. Runtime-issued identity, exact possession,
containment, `ObjectLocationIndex` bearer rights, locks, captured grants, signed
treasury records, and capability-mediated services authorize operations. Model text,
object metadata, implementation metadata, notifications, remote results, wallet
messages, and persisted files before validation are untrusted data. Full wallet IDs are resolved
before authorization, and safe projections omit private records, credential handles,
and other bearers’ recursive subtrees.

The system contract contains no credential or authority secret. Prompt-context
overlap screening is defense in depth around outbound model actions; complete
mediation at runtime services remains the authorization boundary.

See [`security.md`](security.md) for the full threat model and verification matrix.

## 20. mikrokhoros Web

`khoros web` serves a native macOS, Linux, or Windows loopback host from the same
`khoros` executable as the CLI. Its built-in browser interface exposes World,
Agent Manager, Inventory and Templates through a single view list. The top bar
shows these destinations directly on desktop and as a menu at 760px or below.
Settings and searchable Help stay in the top bar. A direct management route
loads independently of World. Opening World from such a route loads its first
projection on demand. A delayed World response cannot replace a newer
management view or its URL.
One server instance owns at most one listener lifecycle; listener startup is reserved
atomically, a repeated start fails explicitly, and shutdown releases only the
resources owned by that lifecycle. Overlapping stop callers join one completion
signal that resolves only after the lifecycle is idle, so an immediate restart is
well-defined. A start stopped before endpoint delivery never announces a stale
endpoint.
The web adapter never opens an operating-system shell, accepts a browser-selected
executable/argv/environment/product root, parses presentation output as state, or
edits JSON files as an alternate runtime. Agent profile and retry capabilities call
the same canonical provider core as the CLI, so selecting a local coding-CLI profile
may spawn that registry-owned executable. Ordinary projections expose only its safe
basename, status, version, and bounded model metadata—not canonical paths, working
directories, environment-reference names, continuation IDs, or error streams.

World is the spatial default and the only view with a persistent world picker.
Choosing a world changes the browser route without mutating the persisted
current-world pointer; `world use` remains the explicit state-changing operation.
The picker always ends with `Create new world`, including with an empty catalog or an
unavailable projection. Create World offers an explicit template selector whose
default is `default-khoros@1.1.0` and whose `Empty` option creates a bare World;
omitting the selection in a script retains the compatibility Empty behavior.
Creation registers the issued exact world as current and opens its exact route.
Agent Manager and Inventory General remain product-scope
catalogs; World inventory scopes and World Using records are local to their exact
World. Templates are grouped as Built-in and My templates; trust and content hashes
remain internal security metadata. An operation that needs a World
collects or inherits one exact target inside the operation and never acquires a hidden
persistent World context.

### 20.1 Capability catalog and execution

`CLIWebCapabilityRegistry` projects every canonical human `CommandKind` exactly once
into a presentation-neutral descriptor. A descriptor supplies its canonical command
path, scope, interaction mode, fields, history policy, completion provider, refresh
targets, enabled state, and stable test references. The registry is execution and
Help infrastructure. Typed domain projections define browser navigation. Adding
a command to `CommandKind` is a compile-time exhaustiveness obligation for safe
execution and Help coverage. Compatibility-only package, direct built-in, and
inventory-restock definitions are not discovery descriptors; a disabled descriptor
remains searchable reference material only when explicitly retained for compatibility
and cannot be executed through the browser gateway.

mikrokhoros Web is built from five typed domain projections:

- `GET /api/v1/agents` supplies user-global identity, assignment,
  active-presence, visual, exact-equipment-link, and content-free pending-work
  availability data for Agent Manager. Retry is available only when the exact active
  agent has a profile and a positive bounded pending-work count; queue contents,
  sender, priority, and profile data remain absent.
  Opening the editor issues a separate `GET /api/v1/agents?profile=<exact-id>`.
  It returns that agent ID and optional editable metadata. The response may
  include a validated HTTP(S) endpoint without user information, a query or
  fragment. Credential environment references, local working directories and
  provider continuation state remain host-only.
- `GET /api/v1/inventory` supplies General sources and the selected World’s source
  scope, readiness, field-presence metadata, bounded typed management fields,
  actions, views, notifications, lineage, and bounded identity data for Inventory.
  Each field carries its label, summary, semantic kind/control,
  required/deployable state, safe declared default, choices, current-value source,
  and numeric or text limits. Each action carries ordered parameters, input kinds,
  safe defaults and choices, mutability, required capabilities, scope, and a result
  schema. Views carry their source, scope, and result schema; notifications carry
  their type, summary, title/body/payload bounds, and payload schema. Package-
  declared defaults are omitted for secret and path fields. The selected Inventory
  source may expose its persisted/effective non-secret current values so Config
  reopens faithfully; secret fields expose only presence and inherited/local/
  cleared state. World Using records are not placed in the Inventory projection.
- Internal implementation metadata may be retained for validation, source readiness,
  and replay, but it is not a primary Web view or canonical human navigation area.
- World projections supply the selected World’s complete concrete-object index and
  World-local Using state. The index includes direct occupants, nested objects,
  held objects, fixed agent attachments, owned definition children, and concrete
  Marketplace stock. Marketplace stock status is read from the Merchant Using
  record, including source, price, target stock, total cap, saleable count, created
  count, exhaustion, and notification state; it is never inferred from a default
  package value.
- `GET /api/v1/templates` supplies Built-in and My template definitions and every
  requested root and owned-object placement, including the requested parent space
  and coordinate for every row. It exposes the bounded **Create new template**
  action. Definitions have no runtime object identity, so the browser uses the
  neutral Phosphor Cube rather than synthesizing an identity silhouette.
- `GET /api/v1/settings` supplies semantic setting groups, typed
  non-secret values, product counts, a ready/current-world status summary, the
  current-world summary, and adapter declared/detected status.

The three catalog routes accept `offset` and `limit`, or an exact `focus`
instead of an offset. `q` searches matching names and IDs before slicing.
Templates also match versions. `page` reports the actual offset, limit, total
matches and optional `previousOffset` and `nextOffset`. The top-level count is
the size of the unfiltered catalog. Default caps per response are 256 agents,
512 sources, 64 templates and 128 components per source or template. A focused
source or template accepts `partOffset` for its own `partPage`. The server
rejects duplicates, unknown keys, conflicting selectors and queries longer
than 128 characters or 512 UTF-8 bytes. A page is a read snapshot. A later
request resolves the selected identity again. The client drops stale replies
after another selection, navigation or disconnection.

All projection arrays are bounded and built under the canonical product lock after
pending-transaction recovery. The projections are read-only, do not parse CLI
presentation output, and omit credential handles and values outside the selected
Config surface, profile history, private world state, treasury/admin
material, local executable paths, raw persistence documents, and capability
closures. A selected source’s safe non-secret current values are presentation data,
not authority; Settings presents only its own current non-secret configuration.

The generic object panel is reached only from one selected exact Inventory source or
one selected exact World object from the concrete-object index. It consumes the same bounded management
contract above, filtering declarations by their exact Inventory, World, or shared
scope. Host-owned controls render types and choices, enforce declared local bounds,
resolve persisted current values, collect browser-safe ordered action inputs, and
route the exact IDs and typed values through the capability gateway. If the selected
contract declares any filesystem-path field or path-typed action input, its
declaration remains visible but every action and view in that contract is CLI-only.
A configuration-backed view is CLI-only even when the remaining contract is path-free.
The gateway applies the same rule after resolving the exact contract, rejects both
setting and unsetting declared path fields, and keeps path-free typed actions and
non-configuration views available. Implementation labels, schemas, and results are
inert data; implementation HTML, JavaScript, and source-configured values do not
become part of the interface.

The exact World-object projection covers placed, directly held, nested, and
agent-attached objects without inventing spatial placement. A coordinate is present
only when the object is actually placed in a `Space`; every result carries its
canonical structural path and a runtime-derived `canMove` flag. The endpoint rebuilds
the base summary from a bounded allowlist and projects the declared interface through
the same redacted management contract used by Inventory. Raw declarative action
implementations, private object state, configured values, credentials, and unsafe
path or secret defaults never enter the response.

Contextual interactions are finite forms, read-only projections, prepare/confirm
operations, write-only credential entry, explicit agent action submission, human
notification following, private reveal/close viewers, downloads, host status, and
Help. Exact-ID fields use bounded dynamic completion from the same completion
resolvers as the CLI. Filesystem completion is never exposed. Object-source
installation accepts a trusted built-in source or a browser-safe HTTPS source. Its
visible field label is **Trusted object source**; valid values are an exact trusted
`builtin:<catalog-name>` source or an HTTPS URL with a host and no user information.
Every redirect target is revalidated under that same browser policy before it is
followed. Secret set forces
noninteractive standard input inside the trusted adapter; environment sourcing and
raw secret command options are unavailable to the browser. Confirmation forms omit
`--yes`; commit injects it only after an internal single-use plan ID is explicitly
confirmed.

The neutral web capability protocol receives a trusted `ProductLayout` and host
lifecycle state out of band. `CLIWebCapabilityGateway`
converts typed values into one `InteractiveCommandSubmission`, supplies trusted
configuration/world/output/color globals, and invokes `CommandExecutor` in process.
It serializes finite execution, bounds values and captured output, never retries, and
returns inert stdout/stderr separately. Display commands include only fields whose
catalog history policy permits storage. Mutating successes identify the authoritative
views that must be refreshed.

Prepared plans expire after 90 seconds, bind to normalized targets and the
persistent-product SHA-256 fingerprint, and are consumed exactly once. Commit
revalidates that fingerprint inside the canonical product lock. The gateway caps
pending and consumed plan state. An opaque plan ID plus its authority and fingerprint
checks are replay controls for one mutation; they are not Web access credentials and
do not gate opening the local endpoint. Credential bytes are capped at 16 KiB, passed
once through bounded in-memory standard input, cleared by the client after every
outcome, omitted from display commands and persistence, and never returned by the
transport. Notification following is a cancellable chunked text stream of canonical
exact-World notification projections. It has a global concurrency cap, a newest-snapshot
buffer, and one awaited transport write at a time. Agent control remains an in-world
action channel and cannot expand into an operating-system shell.

Named controls in a selected domain view open only a compact contextual action
surface. Agent Manager covers identity, profile, assignment, and active presence;
equipment links open the exact object interface, where Wallet, Messenger, and
object-management interaction lives. Inventory exposes General/World Config and
duplicate controls. World exposes the generic `ObjectManagementInterface` renderer
for any selected exact object from the complete object index; its concrete children
and stock are not hidden from the index. Templates collect an exact target World
within status/application actions and never own persistent World chrome. Template
composition lists each root and owned object by definition and requested
parent-space coordinate; **Create new template** is a visible page action, while
status and application remain visible action-local forms. Create World visibly
offers `default-khoros` (the default) and `Empty`.
Each definition row uses the neutral Phosphor Cube until application creates a
concrete object with canonical identity.
Settings uses fixed semantic sections.

The Help command is represented by the searchable canonical command reference: topic
search and the advertised catalog present command documentation. Compatibility-only
definitions remain available to the parser where needed but are not listed. `web` is represented
by finite Local host status, and `config path`
reports selection without returning a host filesystem path. World retains its
spatial map and bounded immediate console; World management and object actions remain
in their selected context. Raw `inventory show` configuration output is disabled in
the browser. Raw `inventory copies show` and `world object show` administrative
output is also disabled; bounded domain and exact-object projections are the browser
representation for those targets. When an allowed browser mutation prints an
Inventory object, its configuration map contains only a presence boolean per key;
the local terminal retains the full human-management presentation.

### 20.2 World projection and interaction

For each data request the projection service acquires the canonical product lock,
recovers any pending product transaction, loads configuration, catalog, Inventory,
and the exact persisted world, then constructs a verify-only `WorldRuntime` with no
treasury signer or credential store. The bounded projection contains the World
catalog, selected container and structural path, exact-World active agents in stable
order, the complete concrete-object index, World-local Using state,
human-notification summaries, and the global Inventory source count. Direct
occupants, nested children, agent equipment, fixed Backpack attachments, and
Marketplace merchandise are all exact indexed instances, not hidden or collapsed
into a root-only installation count. One response
retains at most 128 world-picker entries, 128 other-agent rows, and 256 objects from
the selected space. Retained notifications form the newest-first prefix that
fits both the configured count limit and one aggregate 256 KiB encoded budget.
Missing or invalid signed world material fails closed and is never repaired by the
browser.

Every retained notification summary is exact-World data: it includes the notification
ID and timestamp, World and concrete-object IDs, Inventory source and revision,
internal implementation lineage, declared notification type, title, body, and
structured payload. The notifications popover is a quick human entry point; opening
its object uses the exact concrete-object ID rather than a name, coordinate, or
inferred lineage.

The sidebar keeps My view separate from the active-agent roster. The collapsed roster
shows the first three agents in stable per-world order. At three or more active agents,
`All X agents` expands the complete roster inline with the same row treatment and no
trailing count badge. Explicit agent selection starts scoped follow without changing
the saved My-view container, camera, zoom, or roster order. Selecting My view restores
that saved state. Adding an agent is a separate exact-world action and never starts
focus, follow, or provider processing.

**View → Live map** enables read-only updates for My view in one tab and one
World. The user chooses the camera. Selecting an agent temporarily hands
camera control to Follow. Returning to My view resumes the live overview.
An unopened World and a saved camera never enable polling on their own.
The first successful read restores the camera for that World. A saved
nested container may require another read. An explicit container takes
precedence over the saved location.

The client allows one live read at a time. It pins the World and container,
rejects a mismatched response and leaves the last valid map visible. It waits
at least 1.8 seconds between completed reads, longer for slow projections.
It pauses for a hidden tab, a menu or an inspector. Switching Worlds or leaving
World ends the live overview. A stale response cannot supersede a new camera,
new selection or foreground request. Neither mode submits an action.

World projects its grid, rulers and occupied cells from the same camera and
cell size. Labels start visible and can be hidden from **View**. The map controls
show a pointer or keyboard coordinate, counts from the current space projection
when space permits, and the zoom percentage. Recenter and `0` leave follow and
reset the current container’s camera, keyboard position and zoom to (0, 0) at
100%. **My view** restores the saved human view. The page also supports nested
containers, local pins, notifications and menus for both empty and occupied cells.
When an object-bearing cell dropdown is open, the next primary click on an empty
cell closes that dropdown and is consumed; a later activation opens the empty-cell
dropdown normally. Crossing the drag threshold continues into ordinary World
panning.
Pointer and keyboard-cell context updates the Agent/Object information tabs;
`C` keeps the current or most recently pointed-to coordinate after pointer exit and
releases it back to live pointer/keyboard context. `1`, `2`, and `3` select Output,
Agent, and Object outside editable, modal, inspector, and menu surfaces. Activation
opens a cell menu or inspector. A selected object opens one generic
inspector sourced from its exact `WorldRuntime.worldManagementInterface`. Package
values are rendered as inert text through host-owned components; package HTML and
JavaScript are never accepted. Consequential object operations execute only through
catalog-derived typed forms and ordinary runtime authorization.

Cell context menus preserve exact-object semantics. An empty cell offers
`Add object…` and `Center view here`; the selector lists existing World sources
before General sources, and selecting General atomically duplicates/installs the
source into that World with one informational line rather than a redundant prompt.
An occupied cell lists each exact instance separately with Open, Pin/Unpin, and
`Delete object` where the instance’s authority permits it. A Backpack attachment
never appears with Drop, Move, or Delete: only its dedicated `backpack open|close`
navigation is available. Deleting an ordinary subtree previews exact descendants,
custody, Using, listener, and notification impact before the appropriate
confirmation.

The client may retain bounded presentation preferences for exact-world pins, the
latest-seen notification ID, My-view container/camera/zoom/keyboard state, and the last
inspector tab for an exact world/object pair. These are validated route and rendering
hints. They are not product persistence, current-world selection, identity,
authorization, or command history.

The World sidebar list, each management sidebar list and the main workspace
scroll independently. The top bar and sidebar search remain accessible.
Search filters the current management view and clears on a view change.
Each view and selected entity keeps its scroll position while the page remains
open. Scroll positions stay out of persistent preferences.
On desktop the sidebar may be resized through its focusable vertical
separator. The expanded width is a clamped presentation hint with a 208px minimum,
240px default, and a dynamic maximum of 352px that always leaves at least 480px for
the main workspace. Pointer dragging uses capture and cancellation; Arrow keys,
Home, End, and `0` provide an equivalent keyboard resize/reset path. The separator is
disabled when the sidebar is collapsed or the viewport is at most 760px wide.

### 20.3 World command console

The map, coordinate controls and command dock occupy separate rows. The map uses
its own measured bounds for projection and hit testing. The command input remains
available when the information panel is minimized. The panel starts at 140px.
Its horizontal separator supports dragging, Up, Down, Home and End within the
bounded range. Each selected panel scrolls internally.

Output holds the bounded transcript. Agent and Object show the most recent
pointed-to or keyboard-selected cell, including when the pointer moves to a tab.
`C` or the corresponding control independently keeps or releases a coordinate
in each tab. Cell menus and inspectors require activation. The tabs expose
`1`, `2`, and `3` shortcuts for Output, Agent, and Object.
These shortcuts do not run inside editable fields, dialogs, inspectors, or open
menus. Kept context is page-memory presentation state and clears when the World or
shown container changes.

The input is a bounded exact-world catalog editor rather than a general shell. Its
autocomplete returns at most eight complete suggestions from the allowlisted
`CommandCatalog` definitions and their bounded completion providers. Syntax styling
is likewise a bounded rendering of the command line; it does not interpret or execute
arbitrary markup. The browser keeps at most 60 output entries and inserts returned
output and errors as inert text in memory. The transcript is not console history,
local storage, or a persistence document.

Each submitted line follows the same `CommandLineTokenizer`, `CommandParser`, and
`CommandExecutor` path as the terminal CLI. The host invokes the executor in process,
with no operating-system shell or subprocess. The exhaustive deny-by-default World
allowlist contains only:

- `help`;
- `world show`;
- `world template status`;
- `world object list`;
- `world object view list`; and
- `world object move`.

No other command becomes callable through this immediate console when added to the
catalog; the complete typed web capability catalog is a separate boundary. The console
supplies configuration, output, color, and the exact selected World as
trusted execution context; user input cannot provide alternate global options. Every
request carries the selected World ID, which is validated against the catalog and
world file before execution. `world show` must resolve its selector to that same ID,
and no command can cross the selected-world boundary.

The client keeps submissions in a bounded FIFO queue and never retries a failed or
busy request. The service permits one in-flight command; a concurrent request is
rejected as busy. Source, request, suggestion, output, and transcript bounds are
enforced independently. A successful `world object move` marks the result for
refresh, after which the browser reloads the authoritative projection for the same
selected World; read-only commands do not mutate the projection.

`WorldCreationService` accepts Empty, built-in and exact user-template selections
from CLI and Web. It validates the name, takes the product lock, recovers pending
work and opens the configuration, catalogs and Inventory from the same
`ProductLayout`. It can bootstrap missing treasury authority only when both
agent and world catalogs are empty. Treasury bootstrap commits independently
and survives a later failure creating the world.

After template preflight, `runLoaded` enrolls the new world, Inventory and world
catalog in a single transaction. The service materializes the selection,
synchronizes artifact references, writes schema 9, registers the world as
current and commits. A failure restores the prior catalog and Inventory and
removes the new world. User templates record concrete deployments with their
own lineage. A host facility requires trusted built-in lineage.

For agent placement the transaction covers the exact existing world, Inventory
and agent store. When a caller supplies a live runtime under its lock, a failed
commit also restores its journal, reconstructed objects, agent presence and
credit state. Retrying in the same runtime after a failed assignment write
has the same starting point as reopening the product.

### 20.4 Loopback transport

The default host binds exactly `127.0.0.1:47567`. `--port <1...65535>` selects one
other exact port with no fallback, while `--available-port` is the only mode that
atomically asks the operating system for an available port. The options are mutually
exclusive. After binding, the host prints one plain endpoint such as
`127.0.0.1:47567/`. The browser opens that endpoint directly; no bootstrap
token, launch fragment, browser session, or cookie is exchanged or required. The
endpoint can be reloaded, bookmarked, deep-linked, or opened in another tab, window,
or browser profile. Every request still validates the exact Host and same-origin
Origin, serves a fixed resource allowlist, applies restrictive browser security
headers, and keeps `/api/v1/world` and `/api/v1/object` GET/HEAD-only. The printed
`127.0.0.1:<bound-port>` authority is exact: `localhost`, a different port,
comma-joined Hosts, and forwarded-host aliases are rejected with the same bounded
generic error.

This is a trusted loopback interface, not a remote authentication boundary. Any local
process that can reach the loopback listener can make the same requests as the
browser. Never proxy, forward, tunnel, or expose the listener beyond the local
machine. The exact Host and Origin checks protect against accidental alternate
authorities and cross-origin browser requests; they do not turn the endpoint into a
secret.

Stable and explicit-port startup never retries on another port. After a bind
collision, a bounded loopback-only `HEAD /` probe may classify a reachable listener
as mikrokhoros Web through `x-mikrokhoros-listener: khoros-web/1` or as another local
service so the CLI can give useful recovery guidance. The marker is advisory only:
it grants no authority or Web access, and never causes the new process to
attach to an existing listener. The probe has a 250 ms deadline and reads response
headers only. When the bind error is the platform's address-in-use condition but no
listener can be confirmed, startup retries the same exact address after 50, 100, 200,
400, and 800 ms, with a two-second overall bound. A still-unreachable address returns
`web.port_releasing`; permission, descriptor, invalid-address, and resource-exhaustion
errors do not enter this retry path. A bind failure without a confirmed reachable
listener remains bounded and does not disclose platform error details.
The [platform policy](security.md#loopback-browser-boundary) permits address
reuse for a released socket on Linux and on a macOS retry. The host never
requests port sharing or changes the selected fixed port.

`GET` and `HEAD` of the root document accept a bounded, non-authorizing route-hint
query only: `view`, `world`, `container`, `focus`, `agent`, `source`, `folder`,
`package`, `version`, `template`, and `setting`. Each key appears at most once and
the normal route-value bounds apply. This serves the fixed shell for a direct
same-origin deep link or reload without treating the query as authority. Every
non-document static asset and every API route retains its endpoint-specific
fail-closed query policy.

The browser uses these placement and command routes.

- `GET /api/v1/world-agents?world=<exact-world-id>` returns up to 256 user-owned
  agent identities and their availability in that world, in exact ID order.
  An optional nonnegative `offset` selects a page. Profiles, genesis equipment,
  credentials and private runtime state remain outside the response.
- `POST /api/v1/world/cell` with `action = source_options`, `world_id` and
  optional integer `offset` lists up to 256 eligible sources, World first
  and General second. Both placement menus receive `page` when more results
  exist or a positive offset was requested. A single page at zero retains
  the earlier response shape. Only the options request accepts this offset.
- `POST /api/v1/worlds` accepts a name and a template selection. Omitting the
  selection or passing a null `templateID` creates a bare world. The browser
  sends its visible choice. Version and content hash can bind an exact
  template definition.
- `POST /api/v1/world-agents`: accepts one exact bounded JSON object with only
  `{worldID, agentID, x, y, autoAdapt}` and places an existing identity at a target
  coordinate in the selected world.
- `POST /api/v1/world-command/completions`: accepts one exact bounded JSON object
  `{worldID, source}` and returns at most eight catalog-derived suggestions for the
  selected World.
- `POST /api/v1/world-command/execute`: accepts the same exact body and executes one
  allowlisted command against the selected World, returning bounded standard output,
  standard error, status, and a refresh flag.
- `GET /api/v1/agents`: returns bounded user-global identity,
  assignment, active-presence, visual, and exact equipment-link summaries for Agent
  Manager, plus a content-free bounded pending-work count and safe retry availability.
  It excludes profile details, messages, balances, and private object data.
- `GET /api/v1/inventory`: returns bounded General and selected World source
  scopes, readiness, field-presence, complete declared management metadata,
  lineage, and visual data for Inventory. The selected source may return safe
  persisted/effective non-secret current values for Config reopening; secret
  fields return only presence and inherited/local/cleared state. It excludes
  credential handles/values, unrelated management state, and World Using records.
- Internal implementation metadata needed for validation and replay is bounded and
  not a human navigation surface.
- `GET /api/v1/templates`: returns bounded Built-in and My template definitions,
  components, and root/owned-object placement summaries with requested parent spaces
  and coordinates, plus the **Create new template** action metadata.
- `GET /api/v1/settings`: returns bounded semantic setting groups with
  current non-secret runtime values, product counts, ready/current-world status,
  current-world summary, and adapter declared/detected state.
- `GET /api/v1/web/capabilities`: returns the canonical bounded descriptor
  catalog as execution and Help infrastructure; compatibility-only package, direct
  built-in, and inventory-restock definitions are not advertised.
- `POST /api/v1/web/completions`: returns bounded catalog values for one
  declared field and trusted product/world context.
- `POST /api/v1/web/execute`: runs finite form, projection, private-view,
  download, or host-status operations. A complete accepted download is an
  attachment; command failures and outputs that exceed the finite browser transfer
  budget are ordinary rejected JSON execution results.
- `POST /api/v1/web/prepare` and `/api/v1/web/commit`: create and
  consume one explicit single-use confirmation plan. Its opaque plan ID and
  authority/fingerprint checks prevent replay; they are not Web access credentials.
- `POST /api/v1/web/secret`: submits one write-only credential value.
- `POST /api/v1/web/agent-controller`: submits one explicit bounded in-world
  action.
- `POST /api/v1/web/notification-follow`: returns a cancellable chunked exact-World
  human-notification stream. The former report-follow spelling may remain a
  non-discoverable compatibility alias.
- `POST /api/v1/inventory/scope-move`: previews or drives the exact Inventory
  General/World move state machine. Moves that would delete dependent World
  duplicates require a first confirmation, an approximately five-second lock, and
  a second confirmation; cancellation invalidates the retained host challenge.
- `POST /api/v1/settings/data-reset`: drives the same exact-root, two-confirmation
  product reset used by the CLI. The first confirmation returns a short-lived
  challenge with an approximately five-second countdown; the second confirmation
  clears the root, reseeds General with every public built-in source exactly once,
  and returns the empty-World first-run state.

All Web data POST endpoints enforce exact same-origin checks,
content type, query/body bounds, recursive duplicate-key rejection, exact top-level
keys, bounded string arrays, and typed bodies before mutation or execution. Unknown
fields and browser-supplied globals fail closed. The world-agent endpoint has a 1 KiB
payload ceiling. Command bodies have an 8 KiB ceiling and source has a
4,096-character ceiling; web capability bodies have a 64 KiB ceiling; captured web
capability stdout and stderr share one aggregate 256 KiB cap. Malformed, expired, or
invalid requests retain the bounded generic `{"error":"request_rejected"}` body.
Operational failures return a stable public error category and opaque request ID;
they never disclose paths, persisted values, browser credentials, or platform error
details. `agent add` remains distinct from
`agent create`: it does not create identities, alter focus/follow state, or run
provider processing. Successful mutations refresh only the relevant authoritative
projections.

### 20.5 Installed Web assets and lifecycle diagnostics

The release installer treats the executable and SwiftPM runtime resource bundles as
one owned installation set. It stages the set on the destination filesystem, writes
`.khoros-install-manifest` beside `khoros`, and replaces the prior executable and
owned bundles only after every new bundle has been copied. A failed replacement rolls
back the previous owned set. The manifest contains only the v1 header, the platform
executable name, and validated single-component `*.bundle` names. Uninstall reads the
manifest and removes only those entries; arbitrary files and unmanifested bundles in
the same directory remain untouched. Product data selected by `MIKROKHOROS_HOME` is
never part of installation ownership.

On Linux and Windows, the runtime recognizes SwiftPM's adjacent
`MikroKhoros_MikroKhorosWeb.resources` directory. Both installers stage
this exact payload as `MikroKhoros_MikroKhorosWeb.bundle` and reject
ambiguous output containing both formats. The manifest grammar stays
the same.

A manifest-free legacy installation has no ownership evidence for adjacent
resource bundles. If a bundle emitted by the current release already exists beside
the legacy executable, the installer refuses to replace it and tells the operator
to move it aside only after verifying ownership, then rerun the installer (or use a
new installation prefix). It upgrades a manifest-free installation only when the
current bundle destinations are absent.

The manifest is UTF-8 text. Its parser accepts one optional UTF-8 BOM only at the
start of the file, empty lines, and LF or CRLF line endings. Each non-empty record
uses exactly one ASCII space between fields with no surrounding whitespace, and
keywords and names are matched ordinally (case-sensitively). The POSIX and
PowerShell installers apply this same grammar.

Each owned file move is atomic and ordinary installer failures use the retained backup
to roll the complete set back. No cross-platform filesystem primitive can atomically
commit several adjacent files while also preserving unrelated files in that directory;
a force-killed installer can therefore leave a mixed set. Rerunning the installer is
the recovery action.

The PowerShell installer on Windows uses the same manifest format and ownership
rules as the POSIX installer. The installed executable must remain adjacent to every
resource bundle so the executable can locate the native Web shell without invoking
SwiftPM's fatal missing-bundle accessor.
The installation manifest prevents accidental executable/bundle ownership skew during
replacement. Static Web files are served through a fixed route allowlist and read from
disk for each request. Debug/source launches prefer
`Sources/MikroKhorosWeb/Resources`, with an explicit development root available for
local tooling; installed releases use the adjacent SwiftPM bundle. The host performs a
startup availability check for `index.html`, `styles.css`, `app.js` and
`catalog.js`. It checks readability. A missing shell file fails with
`web.resources_missing`. The Web subsection of `khoros doctor` reports only
`available` or `unavailable` without exposing the selected resource path.

Strict browser response validation is independent from static-file availability. A
malformed or unfamiliar JSON payload fails only the request or domain view that read
it, retains an opaque request ID when available, and remains retryable. It never claims
that the executable or Web assets need reinstalling and never disables unrelated Web
views. Only loss of the loopback listener enters the global host-offline lifecycle.

The foreground CLI owns process termination signals. The reusable Web server owns its
listener, accepted channels, and request tasks, and exposes idempotent stop semantics
without installing process-global handlers. The first Ctrl-C or graceful termination
signal closes the listener, cancels streams, drains finite work for a bounded interval,
then releases the thread pool and event loops before returning. A second signal is
the explicit force-exit path. A successful graceful stop therefore makes an immediate
same-port restart deterministic; a process killed before cleanup may still require
the bounded `web.port_releasing` retry described above.

The [Web interface guide](web-interface.md) records the visual contract,
navigation, keyboard behavior and design rationale.
World-required forms retain the temporary exact-target semantics of `--world` and
canonical confirmation, capability, transaction, and revalidation boundaries.

The Hall and cross-world network require authenticated peer identity, message
integrity, replay protection, explicit cross-world authorization, and isolation.

The bearer-wallet slice deliberately does not provide network wallets, blockchain
consensus, external settlement or finality, cross-world credit transfer, custodial
key export, package-controlled finance, or a payment gate on Objective Board work.
Those are non-goals, not hidden guarantees. Any future Hall or cross-world economy
would need a separately authenticated protocol and a new versioned contract; it
cannot reinterpret this world-local signed chain as external money.
