# mikrokhoros Web design QA

Archived August 2026 QA. See the [current Web interface](web-interface.md)
for the December design and verification scope.

Date: 2026-08-30

This record captures the browser contract and the verification surface for the
current implementation. The verification platform is macOS; the GitHub Actions
matrix remains the authority for Linux and native Windows execution.

## Application structure

The custom mikrokhoros Web menu contains four human destinations, in order:

1. World
2. Agent Manager
3. Inventory
4. Templates

Settings and searchable Help remain fixed global controls. Only World owns a
persistent World picker. Other views collect an exact World inside the action that
needs it. There is no Packages destination. SDK/package artifacts are internal
runtime/compatibility material; human management appears through the exact selected
Inventory source or exact selected World object's structured `ObjectManagementInterface`.
Inventory starts with General and then World scopes, each rendered as a grid of
object sources. Config belongs to Inventory; Using belongs to World objects.

## Shared visual contract

- Chrome uses Google Sans Flex with `ROND` 100. Reading content uses the native
  system sans-serif stack. Structural identifiers, paths, coordinates, and command
  text use the native system monospace stack.
- Routine buttons, dropdown triggers, tabs, and clickable rows are 32px high. Every
  standalone action, pressed toggle, modal or dialog control, icon control, and closed selector is a
  complete capsule; list rows, menu options, cards, console tab segments, and World
  cells retain their local row, card, segmented, or map geometry.
- Clipped 32px glass controls use a 20px text line box, preserving full glyph
  ascenders and descenders with 6px of vertical clearance.
- Capsule controls use a complete pill silhouette, clipped backdrop blur, and a
  light-only directional rim treatment. Menus, popovers, dialogs, and object
  inspectors have no dark border.
- The sidebar and work surface meet through a warm translucent fade and blur rather
  than a full-height divider. Its desktop-only resize separator is a quiet soft grip,
  never a hard divider or a sidebar-row overlay.
- Major overlays use a 32px smooth radius. Rows and ordinary editable inputs use
  the smaller local 12px surface radius; the `--pill-radius` capsule is reserved
  for standalone controls and closed selectors, including domain search.
- Every non-circular `border-radius` uses
  `--smooth-corner: superellipse(1.78)`, including `--pill-radius` capsules,
  menus, overlays, cards, rows, fields, and clipped Project Genie layers. The three
  semantic circle/dot selectors use `round`; Identity Shape SVGs and
  masks keep their authored geometry.
- Every non-World web page resolves its title/action header, transient
  state, and scrollable content to one frame: `--workspace-column-max: 1080px`
  with `--workspace-inline-gutter: clamp(18px, 2.4vw, 36px)`. Compact pages use
  the same frame with exact matching left and right edges. Shared detail sections
  use a 16px section cadence, 8px paired-field/control gap, and 6px label-to-content
  gap without ad-hoc horizontal offsets.
- Phosphor supplies every web control icon. mikrokhoros agent and object
  identities use the original single-body filled shapes.
- The eight deterministic identity shapes and twelve deterministic identity colors
  are independent axes. World zoom scales cells, dots, fills, outlines, held-object
  silhouettes, counts, and labels together.

## World interaction contract

- The World is a continuous warm canvas. Adjacent 48px rounded-square cell targets
  touch without gaps. Empty cells show only a quiet 3px dot; occupied cells suppress
  it.
- Empty-hand agents use their identity-color inner outline. Holding agents use the
  identity-color fill with one high-contrast held-object silhouette. No separate
  agent icon is drawn over the map cell.
- Clicking an agent starts live follow. My view restores its saved container,
  camera, and zoom without changing the stable roster order.
- The direct roster shows every active agent and collapses only when more than three
  are present. Add agent opens the exact-world form.
- Single click, Enter, or Space opens a custom cell menu. Dragging begins only after
  the movement threshold. Double-clicking a container opens that exact container.
- While an object menu is open, the next empty-cell click dismisses the menu and
  consumes the activation. A later click can open the empty-cell menu.
- Selecting an object opens the generic host-owned interface. Its last selected page
  is remembered per exact World and exact object.
- Notifications sit immediately left of View and open recent human Notifications from
  the exact World. Notification detail preserves World, object, Inventory, artifact,
  and stored lineage; legacy report records are compatibility data only.
- The command dock separates a monospace input capsule from the resizable,
  minimizable Output, Agent, and Object information panel. The `1`, `2`, `3`, and
  `C` shortcuts preserve tab selection and frozen context.

## Domain-view contract

- World sidebar middle, domain sidebar content, and the web workspace each
  have exactly one scroll owner. Local headers, search/filter controls, contextual
  actions, and the Settings footer stay fixed; selected view/entity scroll position
  is page memory only.
- The desktop expanded sidebar starts at 240px and resizes from 208px to a dynamic
  352px maximum while preserving a 480px workspace minimum. Its focusable separator
  supports pointer capture/cancel, Arrow keys, Home, End, and `0`; it is disabled
  for the collapsed rail and at 760px or less.

- Agent Manager lists user-owned identities, assignment, concrete presence,
  holdings, and lifecycle equipment. Retry appears only for an active profiled agent
  with projected pending work.
- Inventory lists General followed by managed World scopes. Each scope is a grid of
  object sources with readiness, capability, artifact/template lineage, and binding.
  A World scope may contain a source moved from General or a source created through
  Duplicate; both are ordinary sources in the grid.
  Exact source interfaces render Config with typed declared fields, current stored
  values, and safe current-value semantics without exposing credential values. The
  first autocomplete choice is Keep current value; blank input never silently resets
  a stored value.
  “Duplicate” is the human operation; fork is internal provenance. There is no human
  folder tree.
- World object interfaces render Using. Marketplace begins empty; stock entries carry
  price, target stock, and lifetime total cap in the selected World, with immediate
  refill to the target when possible. Exhaustion is surfaced as one human
  Notification per episode.
- Install in World and World Using mutations that touch both Inventory and a World
  commit atomically or surface recoverable failure; a half-created internal source
  or stock rule is never presented as success.
- Templates renders every root and owned object with its SDK/artifact lineage,
  requested parent space, and coordinate. Artifact identity is internal lineage
  metadata, not a package destination. Definition rows use the neutral Phosphor Cube because a
  declaration has no runtime object identity. Status and application are
  action-local exact-world work; Create World remains a compact overflow action.
- Template migration keeps fresh `default-khoros@1.1.0` and Marketplace 1.1.0
  separate from exact legacy
  `default-khoros@1.0.0` lineage. The trusted legacy template hash is
  `49b2abe3c8bd7337cfcd3c4593495a3c8115a87cab3122b227db9984e3b87adc` and the
  retained Marketplace 1.0 artifact hash is
  `7a0109fc0c7a207c113f0edc13693b16fd08f617e55791602c2472d5ef14c8d5`.
  Missing legacy bytes surface `world_template.migration_artifact_missing`; current
  1.1 bytes are never substituted for the old lineage.
- Settings exposes bounded non-secret product, diagnostic, adapter, terminal, and
  runtime information. Help is the exhaustive searchable command reference, not an
  additional workspace.

## Browser security boundary

- Typed domain DTOs and typed exact-object interfaces are the source of browser
  content. Raw Inventory configuration and administrative object-snapshot commands
  are disabled reference entries.
- A management contract that declares any filesystem-path field or path-typed action
  input keeps its metadata visible while all actions and views are `CLI only`.
  Configuration-backed views are also `CLI only`. The gateway rejects crafted set,
  unset, action, and view requests, and browser mutation results expose only
  configuration-key presence.
- Secrets are write-only. Private reveal and download paths are explicit. Bounded
  output, strict exact-world context, and confirmation-plan revalidation remain
  enforced by the host. Confirmation plan IDs and authority checks prevent replay;
  they are not Web access credentials.
- One server instance owns one atomic listener lifecycle. A concurrent start is
  rejected without replacing the active listener or its resources. Overlapping
  stops join one completion through the idle transition, and stop-before-launch does
  not emit a stale callback.
- The plain endpoint printed by `khoros web` supports direct root-document reloads,
  bookmarks, deep links, additional tabs, and separate browser profiles without a
  launch token or cookie. It accepts only the bounded canonical route hints `view`,
  `world`, `container`, `focus`, `agent`, `source`, `folder`, `package`, `version`,
  `template`, and `setting`. The server validates the exact loopback Host and
  same-origin Origin; it never proxies, forwards, or exposes the listener. `folder`,
  `package`, and `version` query keys, if accepted for old links, are compatibility
  hints only and do not create human navigation or package/folder views.
  Other static assets and API routes retain their fail-closed query rules.

## Verification requirements

The final verification pass must record evidence for each requirement below. A
requirement is complete only when the test or review names its route, viewport,
input, and observed result.

- Root-document `GET` and `HEAD` accept canonical route hints while unknown,
  duplicate, malformed, and non-document asset queries reject.
- Agent Manager, Inventory, Templates, and Settings initialize independently of
  World. A failed World refresh retains usable scoped data, marks the scope as
  recoverable, and leaves unrelated catalogs interactive.
- Scroll contracts keep one owner per designated region, preserve fixed chrome,
  and restore page-memory only for the open view or entity. Sidebar resize clamps
  pointer and keyboard changes, honors cancellation, preserves the workspace
  minimum, and disables resize for the collapsed or narrow rail.
- At desktop and narrow viewports, every domain header, transient state, and
  scrollable body shares the 1080px frame and responsive gutter with no clipping or
  local horizontal offset. Detail sections retain the 16/8/6 rhythm.
- Static styling checks enforce `--smooth-corner: superellipse(1.78)` for every
  non-circular rounded surface, preserve the three intentional `round` selectors,
  and leave Identity Shape SVG and mask geometry authored by the project.
- Object surfaces accept only bounded fields, ordered typed action inputs, declared
  views/Notifications, and recursive result schemas. A filesystem path anywhere in
  a contract keeps metadata visible but makes actions and views CLI-only. Required
  custom choices show visible trigger-level validation. Portaled overlays clean up
  with their owner, retain modal focus scope, and use unique presentation IDs.
  Boolean and file-selection controls retain native checkbox and file-picker
  behavior while labels and layout follow the shared visual contract.
- World cells, empty/occupied menus, explicit agent follow, My-view restoration,
  Notifications, command dock tabs, `C` context retention, and `1`/`2`/`3` tab
  shortcuts are covered at pointer and keyboard boundaries.
- Typed projections, in-process command execution, lock/transaction/confirmation,
  capability, secret, listener, Host/Origin, and exact-world boundaries retain the
  CLI and security contracts. No browser path accepts an operating-system shell,
  host filesystem value, credential value, raw snapshot, or executable markup.

## Current verification results

The 2026-08-30 macOS pass produced the following evidence:

- Focused Swift projection tests: 22 of 22 `WebCurrentValueTests` passed from an
  external SwiftPM scratch directory and passed again by directly executing the
  built test bundle after the final browser-contract refinement.
- Static browser resources: `app.js`, the browser mock host, and the refinement
  browser specification passed JavaScript syntax validation. The live mock host
  also confirmed independent Agent/Object command contexts, frozen-context
  fallback, shared control height, smooth-corner tokens, and generic protocol
  projection.
- Responsive in-app browser review: World, Inventory, Templates, the mobile
  sidebar, and the object protocol inspector passed at 1280x720, 390x844, and
  856x969. No horizontal workspace overflow was observed. The mobile backdrop
  begins outside the drawer, dismisses it, and restores focus to the sidebar
  trigger. The object inspector retained its last selected page.
- Direct XCTest execution: 601 tests ran, with 3 skips. Six static Web resource
  assertions identified stale expectations; their source checks were updated and
  the corrected resource contracts were revalidated directly. A targeted XCTest
  rebuild remains outstanding because the File Provider evicted the package
  manifest during the verification pass.
- `make preflight`: format lint, license headers, generated CLI-reference
  consistency, and the public-surface source check passed. The runtime
  public-surface scan stopped when the File Provider could not materialize an
  ordinary repository file.
- `make test`, `make release`, and
  `make test-terminal SWIFT_BUILD_FLAGS="-c release"`: the Swift build service
  stopped making progress while the File Provider was materializing repository
  content. These gates require a fresh run after the workspace is fully local.
- `git diff --check`: passed before the final static-test alignment. The final
  rerun is outstanding because `.git/HEAD` was evicted and could not be
  materialized during this pass.
- Browser automation specification: eight focused scenarios are present in
  `Tests/WebBrowser/web-refinement.spec.mjs`; execution remains outstanding in
  the selected interactive-browser workflow.

The verification platform for this record is macOS. Linux and native Windows
results come from the repository CI matrix and are recorded separately.
