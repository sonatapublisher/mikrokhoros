# Design QA

## Visual target

The implementation preserves the existing mikrokhoros visual language: warm
canvas, translucent white surfaces, compact rounded menus and dialogs,
Phosphor-style controls, the World dot grid, the floating command console, and
the two dropdown triggers in World. No replacement token, radius, typography,
or shadow system was introduced.

Reference captures supplied by the user:

- `Screenshot 2026-08-27 at 22.30.45.png` (user reference capture)
- `Screenshot 2026-08-27 at 22.34.17.png` (user reference capture)
- `Screenshot 2026-08-27 at 22.36.18.png` (user reference capture)
- `Screenshot 2026-08-27 at 22.36.22.png` (user reference capture)

Final installed-product captures:

- `installed-web-world-final.png` (installed-product QA artifact)
- `installed-web-inventory-final.png` (installed-product QA artifact)
- `installed-web-templates.png` (installed-product QA artifact)
- `installed-web-messenger-final.png` (installed-product QA artifact)

## Verification environment

- Installed executable: `khoros` resolved from the active local PATH
- Installed Web endpoint: local loopback Web service on port `47567`
- Browser viewport: 1512 × 898 CSS pixels
- Device pixel ratio: 1.8
- Browser surface: in-app browser
- Product state: one `default-khoros` World, one agent, 15 General sources,
  15 exact concrete World objects

## Comparison history

1. The supplied World references established that both the app view and World
   selector remain dropdowns, not a static navigation tree. The implementation
   keeps both triggers and retains the dot-grid map and floating console.
2. The supplied Inventory reference exposed default browser-button styling,
   concatenated card text, and only five facility sources. The final grid uses
   the existing translucent card geometry, separates title and lowercase
   subtitle, and shows all 15 public built-ins without owned-child cards.
3. The first installed-product pass still leaked retained template sources into
   the human count. The final projection filters internal template sources and
   reports exactly 15 General sources.
4. The first Messenger pass rendered the declared three-region layout but the
   Web gateway converted typed view JSON into human CLI text, and dynamic fields
   did not satisfy the shared management-control contract. The final pass keeps
   canonical JSON at the Web boundary and renders Agents, Threads, Conversation,
   and the composer without object-specific frontend dispatch.

Reference and implementation screenshots were inspected together at matched
desktop aspect ratio. The final screens preserve the original density,
alignment, visual hierarchy, spacing rhythm, and control language while adding
the requested product surfaces.

## Interaction and accessibility checks

- App-view dropdown: World, Agent Manager, Inventory, Templates; checked state,
  Arrow/Enter/Escape behavior, and outside-click close remain available.
- World picker remains a second dropdown in World.
- Inventory sidebar exposes General first and the selected World after it.
- Inventory cards expose canonical titles and authored lowercase subtitles,
  including `Eye / eye` and `Messenger / messenger`.
- World object index resolves placed, nested, held, and attached exact objects;
  Messenger is pinnable by exact object ID.
- Empty World cell opens `Add object…`; an occupied cell exposes exact-object
  Open, Pin/Unpin, and Delete actions without treating an Agent as an object.
- Templates exposes Built-in, My templates, and Create new template; Create
  World exposes explicit `default-khoros` and `Empty` choices.
- Messenger Using uses the declared context/navigation/detail regions. Selecting
  Sol hydrates the Threads view; selecting Messages hydrates the Conversation
  region. The send mutation was intentionally not submitted during QA.
- Modal focus, close controls, tab roles, pressed/selected states, combobox
  labels, required/optional states, and busy-state mutation controls are present.

## Diagnostics

The previous installed asset produced one Messenger composer error before the
fix. After reinstall, server restart, page reload, agent selection, and thread
selection, the browser produced no new warning or error entries. The three
declared views returned structured values; no `invalid structured result` state
remained.

## Final result

**Pass.** The installed build matches the supplied design language and the
locked information architecture at the verified viewport. The core World,
Inventory, Templates, exact-object, cell-action, and Messenger journeys are
interactive. No visual or functional blocker remains in this QA pass.
