# mikrokhoros security architecture

## Repository secret scanning

The repository uses the default gitleaks rules through [`.gitleaks.toml`](../.gitleaks.toml).
Three path- and line-exact entries cover the same reviewed non-secret type
declaration in source, this documentation, and its regression fixture. The typed
`private let privateKey: Curve25519.Signing.PrivateKey` declaration in
`Sources/MikroKhoros/Credit.swift` contains no key value or assignment. The
regression check in `scripts/test-secret-allowlist.py` fails if that exception
becomes broader or if the declaration gains a value. CI checksum-verifies its
pinned scanner before exporting its directory onto `PATH` in the same workflow
step. The regression helper invokes only the fixed `gitleaks` command name, never
executes an environment-supplied path, and fails rather than skipping when the
dedicated hosted secret job requires its verified scanner. A workflow regression
asserts that this requirement and the same-step `PATH` export precede the four-test
suite. Other local or hosted preflight lanes may skip only this redundant scan when
they do not install gitleaks; the required secret job remains fail closed.

## Public launch-surface validation

The dependency-free `scripts/check-public-surface.py` discovers every Git-tracked
regular text file, excluding only test fixtures and developer scripts, and scans
the shipped Web resources and documentation as well as technical source for
lowercase public copy. Explicit Swift module/target/import names and documented
storage paths are masked only in their technical contexts. The check applies NFKC
normalization and one bounded pass over HTML, URL, and Unicode escape forms before
rejecting account, authentication, instruction-role, tool-schema, provider,
secret, local-path, private-endpoint, and publication-draft content. It also
verifies the exact [`public-facts.json`](public-facts.json) claims, trailing-slash
product URL, CTA allowlist, approved asset hashes/dimensions, byte identity against
the recorded asset-review baseline, and generated text passed with
`--build-output`. The fact contract is closed to unknown root fields. It owns the
canonical public identity and names the source paths that own runtime claims.

The publication gate requires one complete launch-content commit followed by one
commit that replaces only the `sourceRevision` and `sourceTree` lines. The bound
commit and tree must identify the content commit, which is the publication commit's
sole parent. Validation accepts that facts-only commit as a branch tip or as a
direct parent of the GitHub merge commit. A merge is valid only when its complete
tree equals the reviewed publication tree. Pull-request validation checks out the
exact head commit with complete history so the same topology is measured before
merge and on `main`. Diagnostics contain paths and categories only; they never print
matched input.

The POSIX terminal wrapper builds the current package, obtains the binary directory
from SwiftPM's `--show-bin-path`, resolves that directory physically, and requires a
regular executable `khoros` rather than a symlink. It then starts the Python PTY
driver from that directory with no executable-path argument. The driver revalidates
the inherited directory and launches only the fixed `./khoros` command. An external
SwiftPM `--scratch-path` remains supported through `SWIFT_BUILD_FLAGS` without
turning an arbitrary path into the launched command.

This document defines the implemented trust model for the CLI and complete local
mikrokhoros Web browser interface. Private vulnerability reporting is described in
[`SECURITY.md`](../SECURITY.md), and product behavior is specified in
[`design.md`](design.md).

## Security objective

An LLM proposes bounded actions for one concrete agent. It cannot identify its own
caller, grant capabilities, select another world, access a human-management surface,
or authorize a side effect. Swift runtime state is authoritative for identity,
possession, placement, recursive bearer property, locks, payment, source/definition/
node/materialization lineage, capability grants, listeners, signed treasury state,
and persistence. Every concrete instance must resolve to one Inventory source, one
verified immutable definition node, one materialization record, and one current
location. A Wallet is spendable only when its exact registration and current
`ObjectLocationIndex` bearer agree with the invoking agent.

Prompt injection can influence model behavior. The enforceable boundary is that
model-visible or package-controlled text cannot independently acquire authority or
escape the world action and mediated object-service boundaries.

## Trust boundaries

Higher-trust components are:

- the human administration CLI and its validated configuration;
- compiled mikrokhoros runtime code;
- runtime-issued World, agent, object, Inventory, deployment, notification, and
  invocation identities;
- the root treasury authority’s pinned Ed25519 public key and verified world-local
  signed-record chain;
- the canonical `ObjectLocationIndex` computed from the WorldSpace graph, registered
  containment, four holding roots, and fixed agent Backpack attachments;
- credential versions stored outside model-visible and exportable data; and
- capability grants captured by a concrete deployment; and
- for a profile explicitly selected by the human, the installed coding CLI and its
  existing login, configuration, tool-permission, and network policy.

Untrusted structured data includes:

- Messenger messages, object names, summaries, public metadata, and function results;
- implementation files, implementation-declared management contracts, human
  notifications, and remote results;
- Library documents and other fetched content;
- provider output, earlier model-visible history, and compaction records;
- coding-CLI status, progress, thought, tool-call, tool-result, permission, stderr,
  and final-response streams before protocol validation;
- configuration, agent-catalog, Inventory, credential-handle, and world files
  before validation;
- wallet messages, requested funding text, wallet selectors, implementation/object names,
  and management inputs before exact-ID and bearer checks; and
- repository issues, examples, linked pages, and quoted text used by coding agents.

The agent system contract has greater model-message authority than mutable world
data. It is public protocol text, never a credential or authorization database.

## Agent request and output boundary

- `AgentModelRequest.system` contains the stable action and world contract.
- `AgentModelRequest.input` contains a quoted event and current-state envelope.
- HTTP message-provider adapters preserve distinct message roles end to end. A local
  coding CLI receives a bounded escaped prompt envelope and does not provide an
  equivalent provider-level system role.
- Every request rebuilds the complete system contract, including requests made after
  history compaction.
- The current user-role request is the only source of live state. Compaction emits a
  bounded data-only checkpoint and does not generate a prose state summary.
- Mutable values are bounded and JSON-quoted. Invisible Unicode formatting controls
  are rendered visibly in input and rejected in model output.
- Provider response bytes, response characters, action count, individual action
  characters, input, history, total context, and carried notification count are
  independently configurable.
- Every nonempty output line must parse as one complete world action. Markdown,
  prose, operating-system shell syntax, and undeclared actions fail before execution.
- The configured action prefix executes in order and stops at its first runtime
  error. Excess lines produce a bounded warning and are not executed.
- Rejected provider output is not persisted, reflected into the next request, or
  reproduced in error details.

Successful action results contain the validated command once as an action receipt.
Rejected or failed actions omit the candidate command. Raw provider output is never
forwarded automatically to Messenger, an object, another agent, a human notification, a remote
service, or a log.

Before execution, candidate output is screened for long normalized word windows
copied from the system contract, the current request, or earlier provider-visible
user context. A match fails without reproducing it. This overlap test is defense in
depth: fragmented, encoded, or paraphrased disclosure can evade exact comparison, so
authorization never depends on it.

## Local coding-CLI provider boundary

Selecting a `local-cli` profile is an explicit trust decision. The runtime does not
ask again on every turn. The coding CLI may use the human’s existing login, local
configuration, tool permissions, subprocess capabilities, and adapter-defined network
policy. Its tool loop executes before the world-action transaction and can change
files in the effective working directory or contact remote services. Those operating-
system and network effects are not part of the world journal and cannot be rolled
back when final model text is later rejected or a world action fails.

The provider engine narrows, but cannot remove, that external-process authority:

- only a shipped or strictly decoded custom registry definition selects the
  executable, prefix arguments, prompt delivery, wire parser, timeout, permission
  policy, and session strategy;
- the process runner passes a direct executable and argv to Swift Subprocess and
  never invokes a shell, command interpreter, repository script, or browser-supplied
  command template;
- one resolved executable identity is reused for version, auth, model, capability,
  and execution calls, preventing a probe/run path split;
- probes run in a neutral temporary directory, are individually bounded, and expose
  only bounded classification diagnostics rather than raw stderr, environment
  values, prompts, or tool output;
- a default coding workspace is isolated by exact world and agent ID and is owner-
  private on POSIX; a custom working directory must already be absolute and is
  canonicalized before spawn;
- custom environment declarations map child variable names only to source variable
  names. Literal values and missing source values are never serialized into the
  custom definition or diagnostic;
- structured output is framed incrementally with a 1 MiB frame bound. Thought,
  progress, status, permission, tool calls, and tool results are discarded as action
  candidates. Malformed, oversized, out-of-order, unknown, or unterminated streams
  fail closed;
- only bounded final assistant text enters `PromptSafety`, action parsing, exact
  capability mediation, and the world transaction. Tool output that resembles a
  world action is never executed;
- stderr is retained only as a bounded 64 KiB tail for local error classification and
  is never written to world state, model history, Web projection, or ordinary CLI
  diagnostics; and
- cancellation, inactivity, caller disconnect, and task cancellation share an
  idempotent process-tree teardown. ACP sends `session/cancel` first; POSIX terminates
  the dedicated process group and Windows terminates its kill-on-close Job Object.

Native continuation IDs are opaque untrusted identifiers, limited to one line and
512 characters. World schema 9 stores them only for real agents and only in the same
atomic save as accepted history/action state. Profile or canonical-workspace changes,
provider/protocol failure, rejected output, failed action, profile clearing, or
concrete-world removal invalidates the continuation. Resume-not-found receives one
cold retry with bounded history; auth, model, timeout, protocol, and tool failures do
not retry, and there is no cross-adapter fallback.

The legacy `role-separated-bridge` value is decode-only. It has no request encoder,
HTTP client, or execution path. Existing profiles can be shown, cleared, and
replaced, while invocation fails with `ai.profile_bridge_removed`; the runtime never
silently converts one to direct CLI execution.

## Runtime mediation

Identity and authority are derived from exact runtime instances:

- agent operations use the registered agent object;
- object invocation uses the registered concrete object, world, and caller;
- package and Inventory lineage is metadata, not caller authority;
- `ObjectLocationIndex` derives recursive bearer ownership from the WorldSpace graph,
  exact containment, four holdings, and fixed Backpack attachments; ambiguous,
  orphaned, cyclic, source-less, or over-depth graphs fail closed;
- pickup locks, containment, possession, material occupancy, wallet authority,
  custody, and payments are checked at their state-transition boundary;
- holding roots are nonmaterial, but their recursive contents remain private to the
  bearer; holding selection never changes ownership. Backpack is a fixed attachment
  created only by agent lifecycle provisioning; human install, restock, template,
  drop, move, or delete requests targeting it are rejected;
- broadcast source, unread event, and exact holding/backpack possession are
  revalidated while building each model request; and
- a Messenger address resolves to the recipient agent’s stable genesis Messenger,
  while notification eligibility depends on that exact object’s current carrier.

Human Inventory Config actions and views never invoke the agent-facing function
registry. Inventory General and each World source scope are separate authority contexts:
General values are reusable defaults, while a General-derived World duplicate stores
only explicit field overrides and otherwise follows General. A source moved directly
to a World is World-local and does not inherit. A World Using record is World-local
and is never treated as Inventory Config. Native generic world-object actions and
views use exact selected-object identity (including non-root indexed instances),
typed bounded inputs, current revision,
and a safe projection. Human management data remains outside agent prompts and
histories.

The Object SDK supplies one typed contract for these surfaces. Field kind/control,
current-value source, action/view scope, mutation status, and result shape are
declarative metadata consumed by both the CLI and Web; neither client is allowed to
invent a second command or authorization schema. **Keep current value** and **Use
from General** are semantic choices, not magic configuration strings. A concrete
World instance is runtime state used by an agent, not an Inventory source or a
human ownership credential.

## Wallet, treasury, and property-rights boundary

The economy is a local signed ledger, not an external money system. Agent
provisioning resolves the General Wallet source and uses the same verified
materializer as every other object to create one reserved Wallet instance per
agent, then places it in the fixed Backpack at exact coordinate `(4,0)`. The object
contains no spendable balance and cannot be human-copied through ordinary Duplicate,
fabricated by a package, or deleted as an independent object. A wallet debit requires the exact registered
wallet ID, current agent bearer, world ID, issuer/key ID, original Backpack
provenance, and agreement between the signed custody commitment and the current
`ObjectLocationIndex` owner.
A stale registration or custody record, copied type, name, prefix, or coordinate is
not authority. A valid journaled move may deliberately transfer bearer rights.

Credit amounts use at most two decimal places and signed 64-bit minor units. Finite
wallets reject agent transfers and merchant purchases that would produce a negative
post-balance. Unlimited wallets bypass sufficiency only for explicitly priced
merchant purchases, which apply zero while recording the positive nominal amount;
peer transfers remain limited by the retained finite shadow balance. All modes use
the same exact IDs, signed records, integer-overflow and exposure checks, and
persistence limits. A normal Messenger message can request or announce funding;
message text is untrusted and cannot mint credit, alter wallet mode, or authorize a
deposit. Human funding must cross the typed native management/treasury boundary.
Objective posting is human-only through the exact Objective Board management
provider. Agents may discover human-posted work through Objective Board/Index and
invoke `read`, `register`, `progress`, `final`, and `revision` on a child Objective;
none of those work operations has a payment gate.

The root treasury authority is generated once and never silently rotated. Its
authority document contains an Ed25519 public key, a domain-separated derived key ID,
creation time, and an opaque private-credential handle; the private key bytes are
outside world/model/export data. Bootstrap requires explicit confirmation that no
economy state already exists. The authority document is capped at 1 MiB and is
written under the product lock with recoverable atomic replacement.

Every credit record is signed by the pinned authority and binds the exact world and
key IDs, operation/transaction/action IDs, actor, wallet account IDs, signed deltas,
post-balances, mode, treasury delta/balance, and bounded causal references. Canonical
bytes sort account/custody data before hashing. The chain starts at a 64-zero genesis
prior hash; each next record must name the previous signed-record hash. Verification
rejects wrong world, authority key, signature, prior hash, duplicate record ID,
unknown fields, malformed time, malformed balances, and over-limit records. The
treasury invariant is `treasuryBalance = totalDebt - totalPositive`: the treasury
holds the exact signed negative of net wallet issuance, and every accepted operation
must preserve it.

World event persistence groups cross-surface changes in an operation envelope. The
envelope carries exact operation/world/actor identity, timestamp and action index,
optional idempotency key, signed credit records, object revision mutations, receipts,
unread/acknowledgement changes, and sanitized activity. The world lock serializes
application. Replay verifies each signed record and current object/bearer state,
rejects revision regression and invalid notification possession, and treats a
previously applied operation or record ID as idempotent. A missing or mismatched
private credential enters verify-only mode: signed history and balances can be
inspected and verified, but credit mutation fails closed.

Signed custody entries bind an exact wallet to the old and new bearer, old and new
canonical location commitments, and the previous custody commitment. They are
accepted only when the old commitment matches the chain and the new commitment is
derived from the current location index. This prevents a raw move, stale snapshot,
or package-controlled metadata from silently changing property rights.

Security/resource bounds include 256-character wallet, record, custody, and note
identifiers; 512 causal references; 10,000 accounts and custody entries per record;
integral-second record time; configured world/document bytes; and the 1 MiB authority
document. These protections provide local integrity, replay safety, and privacy. They
do not provide blockchain consensus, network settlement, external finality, or
cross-world wallet transfer.

## Guided human console boundary

The guided console is a presentation and scheduling layer over the ordinary human
command path. It does not parse or execute the agent action language and cannot run
operating-system shell syntax. Both one-shot tokens and completed forms pass through
the same `CommandParser`, `ParsedCommand`, `CommandExecutor`, product lock, typed
handlers, output encoding, confirmation rules, and secret handling.

Form collection intentionally does not authorize or validate a command. Defaults and
global context are captured in the queue item, then each execution reloads validated
product state. Completion providers perform bounded reads of local catalogs,
world IDs, declared choices, and filesystem names. They do not invoke objects,
AI profiles, package actions, remote endpoints, or subprocesses.

The console renderer is the sole terminal writer while the editor is active. A command
that requests a confirmation, hidden secret, or raw agent action becomes a
foreground barrier. Hidden values are not placed in drafts, completion data, queue
summaries, output, errors, or history. Terminal modes are restored on success,
ordinary failure, cancellation, forced exit, termination signals, and object
deinitialization. Untrusted strings are stripped of terminal control characters before
human rendering. Machine renderers never emit ANSI.

Console history is versioned, byte- and entry-bounded, structurally validated, locked
against concurrent writers, synchronized, atomically replaced, and owner-only on
POSIX systems. It stores only explicit safe values selected by the command definition.
It omits secret data, hidden input, messages, objectives, raw actions, URLs that may
carry credentials, management `field=value` payloads, command output, accepted
defaults, context paths, wallet funding bodies, full wallet IDs, custody material,
and queue state. Wallet balances and signed statements are exposed only through
explicit human reads or an agent’s own bounded Wallet surface.

An `&` prefix is session scheduling metadata only. It cannot change command authority;
it pauses pending FIFO work after that item returns an error. Console controls are an
exhaustive separate type and never reach the product parser.

Unique names and shortened identities are display and input conveniences. Resolution
is scoped to the selected entity store, world, or container; ambiguity is a
typed no-mutation failure. The resolved complete runtime identity is the only value
used for authorization, event creation, or persistence.

The canonical human command surface is object-first. Generic
`world object interface`, `world object action`, and `world object view` routes are
the only human route for object-specific World interaction; Merchant, Messenger,
Library, and inventory-restock shortcuts are not advertised. Package commands are
implementation details, and `inventory install` accepts an object source. Legacy
report/package/direct-built-in spellings may be parsed only to return a typed
compatibility tombstone or alias. They are absent from Help, autocomplete, and Web
capability discovery, so hiding a route is not used as an authorization boundary.

## Object SDK and implementation services

The Object SDK is the developer contract, not a human-facing package marketplace.
It emits one typed object schema for Inventory Config, World Using, CLI interactive
forms, and Web controls. Implementation artifacts are strictly decoded and retained
by the host for validation and replay; their IDs, versions, hashes, and markup are
not user authority and do not create additional World surfaces. Adding an object
source through `inventory install` is the canonical human operation.

Implementation installation strictly decodes the unified manifest, validates
identifiers, semantic versions, contracts, capabilities, and runtime availability,
and commits an implementation plus any default Inventory source atomically.

The installed declarative adapter exposes a closed action set. It cannot import code,
launch a process, access files, or contact the network. JavaScript packages fail at
installation until a sandboxed adapter exists. Native Swift objects are trusted code
compiled and registered by the host; package metadata cannot activate native code.

The finance boundary is not an SDK capability. Package code cannot mint/debit/deposit
credit, change finite/unlimited mode, sign or append treasury records, forge custody,
derive bearer rights, or create/copy the reserved Wallet type. It can expose ordinary
functions and typed human-management contracts. Exact native generic human-management
providers are limited to Wallet, Messenger, and Objective Board; their actions are
mediated by exact object identity, current revision, typed limits, and the
treasury/property-rights checks above. Agent-owned Wallet `transfer` and trusted
Merchant `buy` are separately mediated agent object functions, and `buy` requires an
exact full payer Wallet ID. Objective Index and Merchant have no native generic
human-management provider.

External runtime adapters receive constrained contexts:

- `AgentObjectContext` for an agent-facing invocation;
- `UserObjectContext` for human actions and views;
- `ObjectDeploymentContext` while constructing a copy; and
- invocation-scoped notification emitter (compatibility `ObjectReportEmitter`) for
  human-facing notifications.

Protected world, network, and user-machine operations are available only through
mediated services. `ObjectCapabilityBroker` checks the concrete object’s captured
grant at every protected operation. World-instance actions receive a constrained
management context with exact identity and bounded mutation services. External
implementation APIs never expose `Harness`.
Changing an Inventory grant affects future deployments; existing copies retain their
captured grant set.

Public functions declare whether agents, other objects, or both may call them.
Nested calls preserve the runtime-issued original agent, calling object, target,
world, lineage, root/current invocation IDs, and depth. Relative resolution selects
only the exact coordinate in the caller’s immediate space. The configured depth
limit bounds recursion, and durability changes only after success.

## Live host-folder bindings

A user-workspace source accepts a host folder only after a World duplicate is created
and bound to one exact World (the runtime records that parent relation as fork
provenance). The canonical host path remains human management data. Deployment
captures opaque binding IDs, aliases, access modes, coordinates, and the source’s
`user-machine` grant.

Object code accesses host data through `ObjectUserFolderService`. Every list, read,
write, append, or clear operation verifies:

- the concrete instance’s captured `user-machine` grant;
- ownership of the opaque binding ID;
- canonical containment beneath the mounted root;
- absence of followed symbolic-link components;
- the current host entry type;
- read-only or read-write mount policy; and
- configured entry, depth, read-byte, and write-byte limits.

Projected objects expose aliases and relative paths to agents. Absolute host paths
stay in human administrative state. Symbolic links are visible non-traversable
objects. Unsupported entries do not become traversable world objects. UTF-8 text
operations fail without replacement when existing content has another encoding.
Writes use atomic replacement where supported and restore POSIX permissions when
available.

Folder contents reconcile at ordinary interaction boundaries. External filenames,
file contents, errors, and object results remain bounded untrusted data. They do not
enter the system contract or acquire instruction authority.

## Package acquisition and retention

- Package byte limits are configured by the installed user.
- Local files are size-checked before decoding.
- Remote downloads use an ephemeral session and enforce the limit incrementally.
- Remote sources require HTTPS, except plaintext loopback URLs for development.
- Every redirect target is validated before following it.
- Package ID/version collisions with different content fail closed.
- Package bytes are addressed by SHA-256 content hash and retained for referenced
  Inventory objects and immutable deployment snapshots.
- Removing a catalog entry hides that version without invalidating existing state.

## Inventory, credentials, and deployments

An Inventory source has no concrete-object location, bearer/holding state, lock,
Wallet authority, or agent-visible function surface. The source record itself may
be scoped to General or one exact World. Mutations require an explicit human
command and increment its revision after complete validation. General is the
reusable source scope. A World scope may contain a source moved from General, a
World duplicate created from General, or a source created directly in that World.
A direct World source does not inherit General. A duplicate is bound to that exact
World;
its field-level overrides are the only values that stop following General, and
**Use from General** removes an override. The runtime keeps the parent relation as
internal fork provenance; `fork` is not a human command or authority. Moving a source
between General and a World preserves its identity; dependent World duplicates
require the product’s double confirmation and are removed together with their World
installations.

World Using is separate from Inventory Config. Using data is stored in the selected
World and is authorized against the exact installed object. The product host
operation owns one transaction across Inventory and World when it creates or reuses a
World duplicate, installs it, and creates its World Using record. A failed operation
must roll back both documents so no orphan source or partial World installation
remains.

Secret fields use immutable credential versions and explicit inheritance modes:

- interactive entry disables terminal echo;
- automation reads stdin or a named environment variable at command execution;
- Inventory and world documents store only opaque handles or inherited/local/
  cleared mode metadata;
- a deployment captures the selected handle versions;
- output reports only presence and usability;
- secret values are excluded from prompts, model history, implementation metadata,
  administrative snapshots, world exports, logs, errors, and human Notifications; and
- deleting or replacing a source reference does not alter an existing copy.

Deployment validates the source scope, package/definition availability, complete
configuration, credential handles, grants, definition node, materialization reason,
and destination before mutating a World. One verified materializer creates the
root and owned-child instances, reserves their locations, and commits them as one
batch. The journal stores a self-contained snapshot with package content,
definition/node identity, configuration, credential handles, grants, initial state,
durability, lock, location, and runtime-issued lineage. Replay builds the copy from
that snapshot rather than consulting current Inventory state.

Copy deletion resolves an explicit object, deployment, or all-descendants scope in
the selected world. The CLI previews recursive containment consequences,
confirms destructive execution, and revalidates targets immediately before an atomic
world mutation.

## Human notifications and listeners

A listener belongs to one exact Inventory-backed World-object ID in one World.
The runtime accepts a human notification only when:

- that exact listener is enabled;
- the emitting object is still registered;
- the notification type is declared by its retained implementation;
- title, body, payload shape, implementation payload bound, and installed-product notification
  bound all validate; and
- World, object, Inventory revision, implementation, and deployment lineage comes
  from the runtime object rather than notification content.

Notification text and payload remain quoted untrusted data. Listening does not notify
an agent, invoke a profile, or produce a Messenger message. Disabling a listener
stops future delivery without changing stored notifications. The compatibility
`ObjectReport` storage type may remain in the journal, but the canonical human
surface is `world notifications list|show|follow`; `inventory reports ...` is not
advertised.

Marketplace stock is a host-authorized World Using boundary. A Merchant starts with
no stock. Only the exact Marketplace root, its anchored Merchant child, and the exact
World Using record may add or update stock. The host validates a General source or a
World source (a moved source or duplicate) bound to the selected World, price, target
stock, and total cap before creating anything. Target stock is a replenishment level;
total cap counts every concrete instance ever created, including initial fill and
restocks. A cap-exhaustion Notification is persisted once per exhaustion episode and
cannot be emitted directly by an agent or by arbitrary object code. Existing
purchased objects remain under their exact buyer claim until pickup, and stock
replacements are created only through the host-authorized World Using operation.

## Persistence and diagnostics

- Configuration, agent-catalog, Inventory, console-history, and world documents are versioned,
  size-bounded, decoded into typed schemas, semantically validated, and atomically
  replaced after storage synchronization.
- The current persistence contract is Inventory schema 5, World schema 9, AgentStore
  schema 3, and administrative snapshot schema 2. Inventory schema 4 and World
  schemas 7 and 8 are upgraded under the product lock in a recoverable
  transaction. Schema 7 first gains an empty provider-continuation map.
  The migration adds verified source, definition-node, location, and materialization
  lineage to legacy concrete objects while preserving exact IDs, custody, private
  state, World Using, and journal order; it never creates replacement equipment or
  duplicate facilities. Coin/single-hand formats and schemas older than registered
  compatibility versions fail closed.
- The four changed facility packages in the published 0.1.0 alphas share
  their version numbers with later definitions. Their compatibility check
  binds the exact stored bytes to the corresponding normalized manifest.
  A matching name or version alone grants no authority. The loader rejects
  mismatches, including re-encoded copies of the old contract. Template
  lineage and the regular package and replay checks still apply.
- A long schema-9 world uses a version-1 head plus immutable pages. Each file
  must be regular and fit the configured world byte limit. The journal
  directory must be a directory and cannot be a symbolic link. Page names
  derive from lowercase SHA-256 digests. The reader also checks the head
  checksum, exact world ID, page order and predecessor, aggregate and per-page
  limits, counts, command patterns and entropy columns. See the [fixed
  limits](long-experiments.md#capacity-and-costs). Digests detect corruption.
  A party able to replace the entire product can recompute them. Signed
  credit, custody, artifacts and replay validation retain their own authority.
- A cold load verifies page bytes. A live experiment checks the head and file
  metadata for changes when it reacquires the lock. This is a coherence check
  for cooperating writers. Keep the product root private and on a filesystem
  with reliable locking, atomic replacement and file metadata. Stop writers
  before copying a root, and preserve every companion directory.
- A direct save of a document derived from a segmented world checks its
  base revision under the file writer lock. This also covers callers that
  edited the public event or operation array and thereby expanded the
  history. Publishing to an independent destination remains possible.
- Piped experiments accept bounded local stdin only. Neither the Web command
  descriptor nor transcript execution grants this mode. A line is an agent
  turn with the ordinary in-world authority and limits. An input framing
  error or transaction failure aborts the pending group. A missing progress
  line is inconclusive if output failed after commit. Count checks require
  an isolated experiment to identify the input prefix unambiguously.
- The world catalog maps exact runtime IDs to managed files and owns the human
  current-world pointer. World paths are derived from those IDs; names, caller paths,
  and the process working directory never grant world authority.
- `--world` is a one-command selection. `world use` is the only ordinary command
  that changes the saved current-world pointer. The retired `--workspace` option is
  rejected before stores are mutated.
- Mutating CLI processes serialize through a user-global product lock.
- Product data reset is a separate destructive boundary. It accepts only the exact
  product root, requires `--delete-data`, and in non-interactive use also requires
  `--confirm-delete-data`. Interactive CLI and Web Settings both show the bounded
  root/entry preview, require a first confirmation, wait approximately five seconds,
  and require a second confirmation. Cancellation or an expired challenge leaves
  every document untouched. A successful reset recreates the empty product root,
  idempotently seeds every public General source exactly once, and does not silently
  create a World. World creation explicitly selects `default-khoros` or `Empty`
  (Web defaults to `default-khoros`; scripts with no selection retain Empty
  compatibility).
- Agent creation writes a user-level record without world authority. World entry
  resolves the current or temporarily selected world to its complete runtime ID.
  An existing assignment prevents the same identity from being registered in a
  different world.
- World replay rejects duplicate, orphaned, contradictory, oversized, or
  semantically invalid events.
- World replay verifies four-slot holdings and `ObjectLocationIndex` ownership,
  applies signed credit records only in chain order, and rejects invalid operation
  envelopes, custody commitments, treasury invariants, or bearer notifications.
- Template setup uses a recoverable product transaction so interruption exposes either
  the complete prior or committed state. Transaction manifests authenticate affected
  worlds by exact runtime ID. World deletion defers credential garbage collection
  until that transaction commits.
- Package-created copies replay from immutable deployment snapshots and recorded IDs.
- Replay restores recorded projected identities and external-effect receipts without
  reading or writing a host folder. Live reconciliation resumes after replay, so a
  restart cannot repeat a pencil or printer write.
- `khoros doctor` validates configuration, agent identities and assignments,
  implementation-cache hashes and manifests, Inventory identities, credential
  handles, deployment lineage, listeners, notifications, and World Using stock
  rules without mutating state.
- `world inspect` and `world export` are human-only reads. They may reveal private
  messages, notes, documents, and object state, but never credential values.
- Provider errors use bounded stable categories and exclude response bodies, headers,
  tokens, and endpoint-controlled text.
- Direct model-service requests disable service-side storage. External credentials
  use a header. Custom credential-bearing endpoints require TLS.

### World-template integrity

World templates are immutable Built-in or My template definitions, not executable
implementation metadata. Built-in definitions are host-registered and trusted only
through exact content-addressed artifacts; My templates are sanitized, versioned,
and validated through the same graph rules. The installed CLI accepts only the exact
built-in `default-khoros@1.1.0` definition and exact content-addressed first-party
facility artifacts. A package,
Inventory source name, world-object name, coordinate, or compatible object type
cannot claim a template component role.

Template authority is carried by runtime-issued application, component, Inventory,
deployment, and concrete identities. Application preflight validates trusted hashes,
canonical-source provenance and readiness, exact selected world identity, replay
version, and occupancy. Commit revalidates the Inventory and world fingerprints.
An exact placement conflict changes no state; adaptation requires an explicit human
option.

The human Templates surface presents Built-in/My templates and a **Create new
template** action. Explicit setup presents one aggregate list of the missing
Inventory additions.
Approval authorizes only that plan. `khoros init` uses the fixed installed default
composition and accepts no provider, credential, package hash, deployment ID, or
concrete ID input.

User-template capture is a sanitized WorldSpace graph operation. It includes only
ordinary placed objects and their nested contents, with exact definition/source
references, non-secret Config snapshots, owned-child composition, and relative
placement. It excludes agent actors, holdings, fixed attachments, the Backpack and
every object still beneath an agent-custodied Backpack, Using state, credentials,
wallet balances, messages, listeners, notifications, runtime locks, concrete IDs,
deployment IDs, and event IDs. The preview reports exclusions and fails closed if a
placed object lacks verified source, definition-node, or materialization evidence.
Applying the immutable template is topological and transactional; it cannot use a
template to bypass source, artifact, authority, or placement validation.

The Backpack is a fixed agent attachment. It is never human-installed, restocked,
dropped, moved, deleted, or captured as a template object; `backpack open|close`
only navigates its active local space. Ordinary objects inside that space remain
independent instances and are governed by their own custody and relocation checks.

Multi-document template operations use a private transaction directory containing a
bounded manifest, prior-existence flags, integrity-checked backups, staged hashes,
and commit state. While holding the product lock, the next CLI process restores a
prepared transaction or verifies and cleans a committed transaction before loading
product state. The journal stores serialized product documents, which contain
credential handles but no credential values.

A committed marker is final. Recovery validates the target bytes before
retiring the marker. Only leftover backups can be removed without a marker.
A failure to validate or retire a live marker prevents a new mutation.
For segmented worlds, rollback and committed recovery also verify the page
chain named by the head. Publication writes immutable pages first. Cleanup
only targets a transaction's exact world files, after the decision. A
missing or inconsistent referenced page blocks recovery. Unrecognized files
and symbolic links are left alone. The process-interruption tests cover a
killed writer. Storage hardware and filesystem behavior during power failure
remain outside that test.
Read projections can recover earlier work but their stores cannot later save
changes. The command must reload the relevant stores under its own lock.

Network acquisition and provider requests do not retain the product lock.
A pending provider invocation has a separate per-agent lease. Before contacting
the provider, the host builds each ID in the lease name from a fixed ASCII
hexadecimal alphabet and checks the directories and owner file for symbolic
links. An invalid path leaves the notification unread. These checks assume
that only trusted processes can modify the product directory during a request.
Both acquisition and provider requests
check the durable reset generation before applying delayed work. This also
protects an exact restore after reset. A stale provider response leaves the
new generation untouched. Side effects already performed by an external
provider or a local coding tool remain outside the product transaction.

World replay constructs facilities from captured implementation snapshots before
events that target them. Objective, Library, and Athena events carry exact facility
IDs. Persisted `default-khoros@1.0.0` applications are resolved by their exact
template identity and content hash
`49b2abe3c8bd7337cfcd3c4593495a3c8115a87cab3122b227db9984e3b87adc`. The trusted
Marketplace 1.0.0 artifact
hash is
`7a0109fc0c7a207c113f0edc13693b16fd08f617e55791602c2472d5ef14c8d5`; it remains
hidden implementation data, and the canonical 1.1.0 management overlay never
replaces it or creates a second facility. A missing or altered legacy artifact fails
with `world_template.migration_artifact_missing`. Other schema mismatches are
rejected before any facility or credit state is loaded. Template authority never
comes from mutable names or coordinates.

All published numeric limits are available through `khoros config`. Increasing a
limit deliberately increases memory, provider, persistence, or execution exposure.
Authorization and exact runtime identity checks remain independent of those values.

## Loopback browser boundary

`khoros web` serves mikrokhoros Web from the native `khoros` executable and binds
only `127.0.0.1`. The default is exact port `47567`; `--port <1...65535>` selects one
other exact port without fallback, and `--available-port` is the sole mode that
atomically asks the operating system to select an available port. The options are
mutually exclusive. The host exposes bounded typed World/domain projections, fixed
Settings, searchable Help, and contextual capability execution. The host is
in-process, but its presentation adapter receives allowlisted domain DTOs,
capability descriptors, and committed results. Descriptors support contextual
execution and Help; domain DTOs supply browser navigation and view content. The host
atomically reserves one listener lifecycle per server instance, rejects a concurrent
start, and releases only the resources owned by the matching lifecycle during
shutdown. Overlapping stop paths join the same completion and return only after the
matching lifecycle is idle; a stop that wins before launch suppresses the callback.
The listener stays on IPv4 loopback and never requests `SO_REUSEPORT`. On
[macOS](https://developer.apple.com/library/archive/documentation/System/Conceptual/ManPages_iPhoneOS/man2/setsockopt.2.html)
the first bind uses the default policy. Only a bounded retry after an address
collision with no reachable listener requests `SO_REUSEADDR`. On
[Linux](https://man7.org/linux/man-pages/man7/socket.7.html) the listener
requests that option on both generations. On
[Windows](https://learn.microsoft.com/en-us/windows/win32/winsock/using-so-reuseaddr-and-so-exclusiveaddruse)
it leaves Winsock address reuse disabled. Stable and explicit-port startup
never probes for a replacement port. After a bind collision,
a bounded loopback-only `HEAD /` probe may use
`x-mikrokhoros-listener: khoros-web/1` to distinguish a reachable mikrokhoros Web
listener from another reachable local service. This marker is spoofable diagnostic
metadata, not identity, authentication, authorization, or permission to attach to an
existing process. The probe reads headers only and has a 250 ms deadline. When the
platform reports address-in-use but no listener can be confirmed, startup retries the
same exact address after 50, 100, 200, 400, and 800 ms, within a two-second overall
bound. Only that typed address-in-use condition enters the retry path; permission,
descriptor, invalid-address, and resource-exhaustion failures do not. A failure
without a confirmed reachable listener returns bounded `web.port_releasing` guidance
after the retry window and never discloses platform error details.
The host does not invoke a shell, accept a browser-supplied executable path, argv,
environment, working directory, or product root, deserialize live domain objects
into ordinary browser responses, or expose canonical filesystem paths or treasury
key material. Agent profile and retry capabilities may ask the canonical provider
runtime to spawn the selected registry-owned coding CLI. Ordinary projections show
only a safe executable basename, status, version, and bounded model metadata; they
omit environment-reference names, canonical working directories, continuation IDs,
stderr, credential handles, event journals, model histories, private object state,
and administrative snapshots.

The agent list omits editable profile values. Only an explicit
`GET /api/v1/agents?profile=<exact-agent-id>` supplies that single editor's
name, adapter, model, supported generation options and an optional bounded
HTTP(S) endpoint without user information, query or fragment. The Web command
descriptor and submission validator exclude `working-directory` and
`credential-env`. The host carries compatible local settings forward without
sending them through the browser. The editor closes on navigation, loss of
connection or a change of target. This limits routine disclosure. A process
with local listener access can still make its own explicit request.

Two private operations require a separate user action. `world inspect` reveals a bounded
administrative snapshot in the current local tab, and `world export` downloads the
private world journal. The export can contain histories, object private state, and
opaque credential handles, but never credential values or treasury signing bytes.
The UI labels these operations private, requires an explicit Reveal or Download,
clears revealed text on close/navigation, and warns the human to protect the
downloaded file.

Static files are a fixed bundled allowlist and contain no product data. After the
listener is live, the command prints one plain endpoint such as
`127.0.0.1:47567/`. Every Web route is directly usable from that endpoint:
reloads, bookmarks, deep links, additional tabs, and separate browser profiles do
not require a bootstrap exchange, launch fragment, browser session, or cookie. The
endpoint is intentionally a trusted loopback interface, not a remote authentication
boundary. Any local process that can reach the loopback listener can make the same
requests as the browser. Never proxy, forward, tunnel, or expose this listener
beyond the local machine.

Operational responses carry `x-mikrokhoros-request-id` and, for a failure, a bounded
public error envelope such as
`{"error":"projection_unavailable","request_id":"<opaque-id>"}`. Public
categories are limited to `projection_unavailable`, `product_busy`,
`capability_unavailable`, `service_stopping`, and `contract_mismatch`. Invalid
authority, route, or request-shape failures retain the exact generic
`{"error":"request_rejected"}` response. Responses contain no browser credentials,
raw request bodies, filesystem paths, persisted product values, stack traces, or
platform error numbers. Failure diagnostics use the same opaque request ID and log
only a bounded route, method, status, duration, and typed category.

`contract_mismatch` describes an unreadable or unexpected response shape, not proof
that installed static files were modified. The browser contains it to the requesting
World or domain view, preserves prior successful data when possible, and offers a
retry. It must not translate this category into an installation warning, disclose the
rejected payload, or disable unrelated views. Static files remain restricted to the
host's explicit route allowlist and are never selected from browser input.

The release installation boundary owns the executable and the adjacent SwiftPM
runtime bundles through a v1 `.khoros-install-manifest`. The POSIX and PowerShell
installers stage the complete set on the destination filesystem and roll back the
previous owned set when replacement fails. The exact SwiftPM Web
`.resources` directory maps to one portable `.bundle` destination. Both
installers check ownership at that destination and reject conflicting
inputs before replacing existing files. Uninstall reads only that manifest and
removes only its executable and bundle entries; arbitrary files and unmanifested
bundles remain untouched, and product data is outside the installation root. A
manifest-free legacy uninstall removes only the legacy executable and does not guess
at bundle ownership. The manifest keeps executable/resource ownership deterministic
during replacement. The Web host independently limits static serving to named shell,
font, icon, and identity-shape routes, rejects symlinks and non-regular files, and
bounds every read. Before binding it checks that `index.html`, `styles.css`,
`app.js` and `catalog.js` are readable. The Web subsection of `khoros doctor` exposes only path-free file
availability; other established doctor sections retain their documented product path
reporting. Source-directory and bundle selection are host startup decisions and are
never controlled by an HTTP request.

A manifest-free legacy upgrade likewise cannot establish ownership of an adjacent
bundle. If a current release bundle name is already present, the installer fails
before moving any existing file and gives bounded guidance to move that bundle aside
only after verifying ownership and rerun, or select a new installation prefix. This
prevents an old or user-managed bundle from being silently overwritten merely because
its name matches the current SwiftPM output.

Staging and rollback cover ordinary installation failures, but a force-kill between
individual adjacent-file replacements is not a multi-file atomic commit. The safe
recovery is to rerun the installer; startup contract validation prevents a mixed Web
asset set from being advertised as ready before that recovery. Installers never try to
repair such an interruption by deleting unmanifested adjacent files.

The foreground CLI, rather than the reusable Web service, owns process termination
signals. The first Ctrl-C/SIGTERM closes the listener, cancels notification streams and
disconnected request work, allows finite in-flight requests a bounded drain, then
releases the worker pool and event loops. A second signal is the explicit force-exit
path for a transaction that cannot reach its safe boundary. This ownership prevents
the default operating-system SIGINT path from abandoning the listener lifecycle.

The root document is the sole static resource that accepts a route-hint query on
`GET` or `HEAD`. Its exact allowlist is `view`, `world`, `container`, `focus`,
`agent`, `source`, `folder`, `package`, `version`, `template`, and `setting`; each
key is single-valued and bounded. The hint only selects a client projection and
never authorizes data access or mutation. All other static assets reject queries. API
routes keep their endpoint-specific query contracts, including query-free mutation
routes. This permits a direct same-origin mikrokhoros Web deep link or reload without
broadening the resource or API surface.

Local storage is limited to bounded presentation preferences: exact-world pin IDs,
latest-seen notification IDs, My-view container/camera/zoom/keyboard state, last
inspector-tab IDs, and a clamped expanded-sidebar width. The client validates every
value before use. These values are untrusted rendering hints and never authorize a
route, selector, object, or mutation. Per-view and per-entity scroll positions remain
page-memory state and never enter local storage.

Live map is an opt-in preference kept in memory for one open world. The client
uses only the existing world read endpoint and checks the world and container
before displaying an update. It drops cancelled and superseded results.
Following a resident also checks the focused identity. A link cannot enable
Live map. Neither view can trigger agent turns or provider calls.

The server validates the exact printed loopback Host and the exact same-origin Origin
for each request. `localhost`, a changed port, comma-joined Hosts, and forwarded-host
aliases are rejected; forwarded headers never override the socket authority. No
browser credential is involved in this check. Every state-bearing endpoint returns
restrictive CSP, no-referrer, MIME-sniffing, frame, permission, origin, and no-store
headers. The singular World/object projections accept GET or HEAD only. The two
World command routes are POST-only endpoints with no query component.

`POST /api/v1/worlds` creates one World through one narrowly scoped mutation route.
The browser submits an explicit template selection: `default-khoros` by default or
`Empty`; a user-template ID is accepted only after exact catalog resolution. A
script/API request that omits the selection retains the compatibility Empty behavior.
The route rejects a query, transfer encoding, inconsistent content length, a missing
or non-exact `application/json` content type, a body above 512 bytes, duplicate or
unknown JSON members, wrongly typed values, invalid template selectors, and any name
outside the canonical one-line 1–128 character contract. It never echoes a rejected
value or internal error. The client submits once, prevents concurrent submission,
and does not automatically retry.

`GET /api/v1/world-agents` requires an exact `world` selector, the exact
loopback Host and the exact same-origin Origin when one is supplied. Its only
other query key is an optional single canonical nonnegative integer `offset`.
Malformed or duplicate selectors and oversize requests return generic errors.

The `source_options` operation of `POST /api/v1/world/cell` accepts only the
action, exact `world_id` and an optional nonnegative JSON integer `offset`.
The body limit is 4 KiB. All other cell actions reject this key. Neither
placement menu grants permission to place its entries. The write resolves
the selected ID and validates its current eligibility under the lock.

`POST /api/v1/world-agents` adds an existing user-owned identity to one
exact world at integer coordinates. It requires only `{worldID, agentID, x, y, autoAdapt}`
with exact, typed JSON and no extra fields, and enforces a 1 KiB body ceiling. It
uses a recoverable product transaction; the canonical treasury authority remains
server-side when first entry requires Wallet registration. It returns generic status responses:

- success: 201;
- validation: 400;
- conflict: 409; and
- transient infra: 503.

It rejects malformed selectors, conflicts, and malformed coordinates with the same generic
error envelope. It does not create identities, does not auto-run provider processing, and
does not alter focus/follow state. A successful call returns only a bounded placement
result, after which the client reloads the authoritative World projection.

`GET /api/v1/agents`, `/inventory`, `/templates`, and `/settings` are bounded
read-only domain projections. Internal implementation metadata is not a primary
human view. These projections acquire the product lock, recover pending work
and accept no browser-supplied product root, configuration, CLI global or
authority context. Paging and search change the visible selection only.
Agent list rows contain identity, assignment, presence, visual and exact
equipment-link summaries. The separate single-agent editor follows the
allowlist above. Messages, balances, private object state and object content
remain absent from both.
The agent retry affordance derives only from a bounded content-free pending-work count
for an exact active agent with a profile; it does not expose or interpret queued
work. Inventory contains General sources, selected World source scope, readiness,
field-presence metadata, safe persisted/effective non-secret current values for the
selected Config source, immutable fork/template provenance, and visual identity.
Its selected exact source management contract is bounded declarative metadata: field
kind/control/requiredness/deployability/safe default/choices/current-value source/
limits; ordered action input types/defaults/choices/mutation/capability/scope/result
declarations; view source/scope/result declarations; and notification type/payload-
limit/schema declarations. The source's secret values, credential handles, and
unrelated management state remain absent; secret fields expose only presence and
inherited/local/cleared state. Internal implementation records may expose only the
bounded metadata needed for readiness and replay;
identity/version/hash is not a separate human navigation surface. Templates contain
Built-in and My template definitions and bounded root/owned-object rows with their
implementation provenance, requested parent space, and coordinate. Settings contains explicitly typed non-secret runtime values,
product counts, ready/current-world status, current-world summary, and adapter
declared/detected booleans. None of these routes expose private world state, history,
treasury material, administrative snapshots, local executable paths, raw persistence
files, or executable capability closures. Projection data is inert presentation data
and never authorizes a mutation.

`GET /api/v1/object` resolves one exact ObjectInstance inside one exact World.
Placed, nested, directly held, and fixed agent-attached objects share the same
low-level endpoint when explicitly addressed. The ordinary World projection and
`world object list` expose the bounded concrete-object index, so children, equipment,
and concrete stock are not hidden behind a root-only filter. Non-spatial objects
expose no fabricated coordinate; the response
contains a bounded structural path and runtime-derived move availability. The host
rebuilds the base summary from allowlisted identity, location, lineage, capability,
and function metadata, then applies the same bounded management-contract projector
used by Inventory. Raw declarative actions, private state, public-data blobs,
configured values, credentials, and unsafe path or secret defaults are excluded.

The World command routes accept exactly the primitive JSON object `{worldID, source}`.
They reject duplicate or unknown members, a query, transfer encoding, inconsistent
content length, a missing or non-exact `application/json` content type, cross-origin
requests, and malformed IDs. The body is capped at 8 KiB and the
source at 4,096 characters; newlines and NULs are rejected. Completions are capped at
eight catalog-derived suggestions. Execution captures standard output and standard
error through an in-process, noninteractive `CommandExecutor` transcript with each
channel capped at 65,536 bytes. The host never invokes an operating-system shell or
subprocess.

The command policy is exhaustive and deny-by-default. Only `help`, `world show`,
`world template status`, `world object list`, `world object view list`, and
`world object move` are callable from the World page. Management interfaces and
action metadata are available only through the bounded typed object projection, not
through raw command output. A new `CommandKind` remains unavailable until the
explicit policy switch is reviewed. Global options in the browser source are
rejected; the service injects configuration, human output, no color, and the exact
selected World itself. The request World ID must exist in the catalog and have its
world file, and `world show` must resolve any supplied selector to that same ID. This
prevents a route, selector, or stale browser request from crossing the selected-world
boundary.

One World response retains at most 128 picker entries, 128 other-agent rows, and 256
bounded concrete-object index entries from the selected World/space. Direct,
nested, held, attached, and Merchant-stock instances use the same exact-object
lineage and location rules. Human notifications are newest-first and share an aggregate
256 KiB encoded budget in addition to their configured count limit. Agent-selection
and cell-source options use deterministic pages of at most 256 records each.

The browser keeps a bounded FIFO queue in memory and does not retry failed, rejected,
or busy commands. The service allows one in-flight execution and returns a generic
`409` while another command is running. The browser renders returned command, output,
and error strings with text nodes only; the transcript is inert, memory-only state and
is not written to console history, local storage, a world document, logs, or URLs. A
successful `world object move` returns a refresh flag, and only then does the client
reload the authoritative projection for that same selected World. Read-only console
commands do not mutate or refresh world state.

The web capability route is a separate deny-by-default boundary around the
complete command catalog. `GET /api/v1/web/capabilities` returns only bounded
execution and Help metadata: canonical paths, summaries, scope, interaction mode,
field syntax/cardinality, safe defaults, completion names or fixed choices, refresh
targets, enabled state, and test references. It does not return configuration paths,
environment values, credentials, product bytes, histories, or executable closures.
Descriptor data supports contextual execution and Help. The registry switch is
exhaustive over `CommandKind`, so a new command cannot compile without an explicit
safe execution and Help policy. `inventory show` is a disabled reference because its
terminal output contains configured source values. `inventory copies show` and
`world object show` are disabled references because their terminal output contains
raw administrative object snapshots. Crafted execution requests are rejected before
dispatch; bounded domain and exact-object projections are the browser representation
for those targets.

Web capability POST bodies are capped at 64 KiB. A recursive JSON validator rejects
literal and escaped duplicate keys before Foundation materializes nested objects.
Each endpoint then requires exact top-level keys, bounded field-name to string-array
maps, one capability ID, and an optional exact world ID. Browser requests cannot
supply configuration, output, color, root, or other CLI globals; the host injects
those from its trusted product context. Filesystem completion is empty.
The install control is labelled **Trusted object source** and accepts only an exact
trusted `builtin:<catalog-name>` source or an HTTPS URL with a host and no user
information; every redirect target must satisfy the same browser policy before it is
followed. Browser-supplied host paths remain unavailable. If an exact management
contract declares any `path` field or path-typed action input, all actions and views
in that contract are CLI-only; a configuration-sourced view is always CLI-only. The
gateway independently resolves the selected exact contract and rejects path-field
set and unset requests as well as action/view execution across that boundary.
Path-free typed actions and non-configuration views remain available. The gateway
resolves a built-in source through the trusted catalog rather than treating its
label or suffix as filesystem input.

Gateway execution establishes a scoped browser-presentation context. When an
allowed command prints an Inventory object, every configuration entry is represented
only as `{present: Bool}`. No configured secret or non-secret value enters an
ordinary browser result. The context ends with that request; local terminal output
retains the full human-management presentation.

Finite execution is serialized and captured in process, with stdout and stderr
sharing one aggregate 256 KiB UTF-8 budget. Only catalog fields whose history policy
permits storage enter the inert command preview; any value containing whitespace or
shell-active punctuation is replaced wholesale with `value_omitted`. Clipboard copy
contains result text only, never the command preview. Returned output is inserted as
inert text. Private viewers require an explicit reveal and are cleared on close or
navigation. An accepted private export uses a bounded host-chosen filename and an
ephemeral browser object URL only when its complete output fits the aggregate finite
budget. Command failure or truncation returns an ordinary rejected bounded JSON
result with no attachment; the human can use the inert local CLI command for a
larger complete export. Host status is a finite projection of the current listener
and cannot recursively start another host. `config path` reports only
`[configuration file]` in the browser-safe presentation.

Consequential commands use prepare/commit. A prepared plan expires after 90 seconds,
binds to the normalized exact target and a SHA-256 fingerprint of the persistent
product state, and is consumed exactly once. Its opaque plan ID plus authority and
fingerprint checks are replay controls for one mutation, not Web access credentials.
Commit checks the fingerprint before execution and again after the command runtime
acquires the canonical product lock; intervening product changes reject the plan.
The gateway retains at most 128 pending plans and 256 recent consumed-plan markers.
A request without the matching internal authority cannot inspect, commit, or
invalidate a plan. `--yes`
is absent from the generated form and is injected only during a valid commit.
Replayed, expired, changed, unknown, or wrong-authority plans return bounded generic
errors.

Credential set has one host-owned write-only value capped at 16 KiB. The browser
cannot select an environment source or inject raw stdin flags. The gateway forces
its own noninteractive stdin mode, consumes the bounded bytes once, omits them from
command display and result data, and the client clears the control after success,
failure, abort, or navigation. Agent control accepts only explicit in-world actions.
Notification following is a cancellable, bounded chunked exact-World stream and
never polls the filesystem from browser code. The gateway permits at most eight
concurrent notification streams, keeps only the newest pending snapshot per stream, and
the NIO transport awaits each flush and closes a slow consumer when the channel is
not writable rather than accumulating outbound chunks.

Each World projection request holds the product lock through pending-transaction
recovery and projection. Persisted world credit is verified by a runtime constructed
without a treasury authority or credential store. Unavailable or invalid material fails
closed;
after canonical recovery, the projection never bootstraps, repairs, signs, or
persists World state. Implementation, object, and notification strings are untrusted display data
and enter the document only through typed node creation and text content.

Creation validates before acquiring the product lock. The service then recovers
pending transactions before loading exact product stores, resolves the canonical
treasury authority, and persists the selected `default-khoros`, `Empty`, or exact
user-template World through a recoverable transaction covering the Inventory
document, world catalog, and new world file. When the selection is `Empty`, the
WorldSpace remains bare; `default-khoros` applies only its exact trusted facility
composition. Treasury bootstrap is a separate recoverable transaction and never
rotates an existing authority. Browser responses contain no signer or credential
material.

## Verification

Regression coverage exercises:

- quoted injection-shaped Messenger, object, Library, and notification data;
- rejected output non-echo and non-persistence;
- current and earlier request-context overlap detection;
- compatibility normalization and invisible formatting controls;
- role-preserving provider adapters and system-contract reinjection after compaction;
- capability denial, trusted invocation identity, and grant snapshots;
- function-audience denial, exact relative targeting, nested identity/depth, and
  success-only tool durability;
- strict package decoding, unsupported runtimes, installation policy, and package
  identity/version behavior;
- Inventory configuration, secrets, revision independence, deployment replay, and
  source deletion;
- Inventory scope migration and internal-folder integrity, World duplicate isolation,
  opaque folder bindings, symlink non-traversal, read-only/encoding failures, lazy
  projection reconciliation, and no-I/O replay;
- exact-object listeners, authenticated notification lineage, retention, and replay;
- explicit copy deletion and Marketplace World Using stock/target/cap restocking;
- user-level agent creation, explicit world assignment, concrete registration, and
  catalog/world synchronization;
- per-agent Wallet identity at backpack `(4,0)`, finite/unlimited funds, exact full
  payer/recipient wallet IDs, Ed25519 authority, signed chain order, treasury
  invariant, custody commitments, operation-envelope idempotency, replay, and
  verify-only failure-closed behavior;
- four-slot holding selection, nonmaterial occupancy, recursive
  `ObjectLocationIndex` ownership, duplicate/orphan/cycle/depth rejection, durable
  bearer broadcasts, the fixed Backpack attachment and its rejection of human
  install/restock/drop/move/delete/template capture, wallet lifecycle/deletion
  constraints, and safe projections;
- native generic human management for Wallet, Messenger, and Objective Board,
  separation from agent-owned Wallet transfer and trusted Merchant purchase,
  child Objective work without a payment gate, package finance exclusion,
  message-based funding, bare-world behavior, exact
  template application and repair, and crash recovery;
- catalog completeness, one-shot/form parser equivalence, Unicode cell layout,
  control-sequence escaping, safe history exclusion, pseudoterminal restoration,
  finite/streaming output equivalence, FIFO execution, and `&` pause/resume; and
- corrupt configuration, agent catalog, Inventory, package cache, and world
  failure;
- loopback world creation and exact existing-agent entry with exact Host, Origin,
  content-length, content-type, query, route-specific body bounds,
  duplicate-key rejection, generic errors, transaction recovery, treasury stability,
  conflict handling, and no-automatic-retry behavior;
- World command-console allowlist enforcement, exact selected-world binding, strict
  same-origin command endpoints, duplicate-key and body/source bounds,
  eight-suggestion and 65,536-byte output limits, one-in-flight `409` behavior,
  FIFO/no-retry scheduling, inert memory-only transcript handling, and successful
  move-triggered projection reload; and
- capability-execution denial and Help-reference coverage; required exact-world field
  projection; global-option and cross-world rejection; built-in-or-HTTPS-only
  object-source acquisition; typed domain-projection redaction; one aggregate output
  budget; inert command previews; bounded plan and stream counts;
  persistent-state-bound confirmation; write-only bounded secret submission; private
  reveal; accepted and failed download transport; recursive duplicate-key and JSON
  depth/node limits; path redaction; and authoritative domain-projection refresh.

CI runs formatting and shell-script checks on Ubuntu. The platform CI matrix is
the authority for tests, release builds, and the `khoros --help` smoke test on
macOS, Linux, and Windows; the macOS-only local documentation path makes no
Linux or Windows verification claim. Where configured, macOS and Linux CI also
exercise the release executable in a real 120-by-30 pseudoterminal, while the
Windows job does not run that script.

## Current limits

- Exact-overlap screening cannot detect every semantic or encoded disclosure.
- The system contract is assumed discoverable.
- The CLI is a local single-user product, not a multi-tenant access-control system.
- Native Swift objects are fully trusted host code.
- The signed economy is world-local and provides tamper evidence/replay protection,
  not blockchain consensus, network settlement, external finality, or cross-world
  wallet transfer.
- A future JavaScript adapter requires process isolation, CPU/memory/time quotas,
  filesystem and network policy, SSRF controls, audited capability handles, and
  adversarial testing.
- mikrokhoros Web is a local single-user browser interface, not a remote or multi-tenant
  service. Its contextual capability execution does not broaden the authority of the
  corresponding CLI command, capability, lock, transaction, exact-world, or
  confirmation boundary.
- The future Hall requires authenticated peers, message integrity, replay protection,
  per-world authorization, and cross-agent isolation.

## Research basis

- [OWASP LLM01:2025 Prompt Injection](https://genai.owasp.org/llmrisk/llm01-prompt-injection/)
- [OWASP LLM07:2025 System Prompt Leakage](https://genai.owasp.org/llmrisk/llm072025-system-prompt-leakage/)
- [OWASP LLM Prompt Injection Prevention Cheat Sheet](https://cheatsheetseries.owasp.org/cheatsheets/LLM_Prompt_Injection_Prevention_Cheat_Sheet.html)
- [OWASP AI Agent Security Cheat Sheet](https://cheatsheetseries.owasp.org/cheatsheets/AI_Agent_Security_Cheat_Sheet.html)
- [Peng et al.: RepeatLeakage](https://doi.org/10.1609/aaai.v39i25.34832)

These publications inform defense in depth. Runtime validation and regression tests
are the enforceable product contract.
