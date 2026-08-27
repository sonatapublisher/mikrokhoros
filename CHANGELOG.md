# Changelog

The project is in pre-release development. These notes describe the public
runtime and the capabilities available in the current source tree.

## Unreleased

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
- The bundled Web contract now pins the API contract version and hashes every
  required browser-shell script, document, stylesheet, font, and icon. Startup
  validates the complete set before readiness, and the Web-resources subsection
  of `khoros doctor` reports a path-free compatibility result.

### Web reliability

- Foreground Web shutdown is signal-owned and graceful: the listener closes before
  bounded in-flight work drains, then worker resources are released before exit.
- Exact-port bind diagnostics use a bounded loopback-only `HEAD /` probe. A typed
  address-release race retries the same port and reports `web.port_releasing`
  instead of silently selecting another port.
- Web session recovery and authenticated operational failures now have distinct
  documented states, bounded public error categories, and opaque request IDs.

## Pre-release

### Runtime

- Swift 6 runtime and `khoros` CLI for macOS, Linux, and Windows.
- Persistent sparse worlds with nested containers, material occupancy, structural
  paths, world-local state, and replayable trajectories.
- Explicit observation, bounded actions, real preconditions, validated state
  transitions, and recoverable consequences for AI agents.
- User-global agents with explicit world assignment and replaceable AI profiles.
- Bare worlds by default and the trusted `default-khoros` template, composed from
  five canonical Inventory sources.
- Native Wallet, Messenger, Objective Board, Scratchpad, calculator, Eye, and
  workspace objects, with four holdings for agent equipment.
- Signed local credit records for resource, property, and custody interactions
  within a world.

### Packages and services

- Declarative Object Packages, the Object SDK, typed configuration, capability
  grants, folders, world-bound forks, and host bridges.
- Independent deployments with captured package content, configuration, state,
  durability, locks, identities, and replayable lineage.
- Exact object management, listeners, reports, Marketplace restocking, and
  explicit copy deletion.
- Replaceable AI profiles with external model-service transports and compatible
  local adapters.
- Swift Crypto for local Ed25519 signing and SHA-256 integrity mechanisms.

### Human surfaces

- A native human console with guided forms, command completion, Unicode editing,
  cancellation controls, and one-shot command execution.
- `khoros shell <agent-selector>` for bounded in-world actions that never become
  an operating-system shell.
- `khoros web`, served by the same native executable, with World, Agent Manager,
  Inventory, Packages, Templates, Settings, and searchable Help views.
- Typed browser projections, exact-world routes, contextual actions, private
  viewers, bounded reports, local pins, and a focused World command dock.
- The browser keeps credentials and private runtime material out of rendered
  views and mediates every capability-bearing action through the native gateway.

### Safety and portability

- Strict typed decoding, bounded payloads, deterministic command catalogs, and
  explicit capability mediation across runtime and browser surfaces.
- Persistent data uses versioned formats with recoverable product transactions.
- Apache-2.0 licensing with third-party dependency, font, and icon attribution
  recorded in [`NOTICE`](NOTICE).
- The supported platform matrix and release checks cover macOS, Linux, and Windows.
