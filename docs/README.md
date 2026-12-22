# mikrokhoros documentation

## Start by goal

| I want to | Start here |
| --- | --- |
| Host a world and post a job | [Your first world](../README.md#start-a-local-world) |
| Add residents, place tools and play both sides of an exchange | [Build a workshop](../README.md#make-a-world-from-scratch) |
| Stock a market and take a resident’s turn | [Build your own town](../README.md#build-your-own-town) |
| Install, upgrade or remove the CLI | [Installation](install.md) · [Upgrade from alpha](human-guide.md#compatibility-boundary) |
| Run a study and recover after a stop | [Long experiments](long-experiments.md) · [Operating guide](human-guide.md) |
| Inspect a world or connect a model | [Local Web interface](web-interface.md) · [Runtime guide](runtime-guide.md) |
| Try the CLI or look up a command | [Hands-on tours](tours/README.md) · [Command reference](cli-reference.md) |
| Build an object | [Object SDK](object-sdk.md) · [Lamp example](../examples/lamp.package.json) |
| Compare one resident’s view with the map | [Optional observation exercise](../README.md#what-mira-can-see) |
| Review or change the code | [Design](design.md) · [Security](security.md) · [Contributing](../CONTRIBUTING.md) |

## Active documentation

| Document | Status | Purpose |
| --- | --- | --- |
| [`install.md`](install.md) | Setup | Platform instructions and resource layout |
| [`runtime-guide.md`](runtime-guide.md) | User guide | Object custody, local worlds and agent providers |
| [`long-experiments.md`](long-experiments.md) | Research guide | Batch input, replay, recovery, capacity and measured runs |
| [`human-guide.md`](human-guide.md) | User guide | Human operating model, installation, administration, and routes to focused material |
| [`tours/`](tours/README.md) | Hands-on | Isolated progressive exercises for worlds, objects, tools, and the live user workspace |
| [`cli-reference.md`](cli-reference.md) | Reference | Complete command catalog and global CLI syntax |
| [`object-sdk.md`](object-sdk.md) | Canonical | SDK artifact, adapter, management, composition, and capability API guide |
| [`design.md`](design.md) | Canonical | Implemented runtime, CLI, mikrokhoros Web, and future boundaries |
| [`security.md`](security.md) | Canonical | Threat model, controls, validation, and known limitations |
| [`architecture-review.md`](architecture-review.md) | December 2026 review | Original findings, repairs, cost measurements and validation scope |
| [`public-facts.json`](public-facts.json) | Machine-readable contract | Canonical public name, slug, executable, category, primary statement, description, license, lifecycle, URLs, and launch-source identity |
| [`shipped-resource-inventory.json`](shipped-resource-inventory.json) | Asset inventory | Hashes and roles for every shipped font, SVG icon/identity shape, and bundled license |

## Browser interface artifacts

| Document | Status | Purpose |
| --- | --- | --- |
| [`web-interface.md`](web-interface.md) | Current | Research, visual hierarchy, keyboard controls, responsive layout and verification |
| [`ui-design.md`](ui-design.md) and [`design-v2.txt`](design-v2.txt) | Archived | Previous visual contract and product brief |
| [`web-ux-decisions.md`](web-ux-decisions.md) and [`web-design-qa.md`](web-design-qa.md) | Archived | August design decisions and verification record |

## Active state

The repository README, this active documentation set, tests, and runtime define the
current product. Ordinary worlds are bare; the built-in `default-khoros` template,
when applied, composes five Inventory-backed facilities, while agent equipment
follows a separate lifecycle. The `khoros web` header opens World, Agent Manager,
Inventory, and Templates. A compact menu contains the same destinations at narrow
widths. Settings and searchable Help stay in the header. Inventory is organized as
General followed by Worlds, with object sources shown in a grid. Config belongs
only to Inventory. A selected
World object exposes its Using interface, including world-local Marketplace stock,
target, cap, and human Notifications. “Duplicate” is the human operation; “fork”
describes internal provenance only. The World’s bounded command dock remains a
focused exact-world surface. Fresh template setup uses `default-khoros@1.1.0` with
Marketplace 1.1.0; exact legacy template/artifact lineage is migrated only through
the trusted compatibility overlay and returns `world_template.migration_artifact_missing`
when its retained artifact is absent. The CLI remains an equal interface over the same
native services. The [human guide](human-guide.md) describes mikrokhoros Web
workflow; [runtime design](design.md) defines the typed projection, exact-object,
template-placement, and loopback contracts; [security architecture](security.md)
defines the safe browser execution boundary.

The documentation index covers public product behavior, operating guidance, and
contribution material. The repository contributor guide records the conventions
for maintaining those sources.
