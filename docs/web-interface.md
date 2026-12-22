# mikrokhoros Web interface

Use the World map to answer three questions. Who is here? What can each
agent reach? What changed after an action? Start with
[the local setup](../README.md#start-a-local-world) and open `khoros web`.

This is the current visual and interaction contract for the browser. The
[runtime design](design.md#20-mikrokhoros-web), [security boundaries](security.md)
and [command catalog](cli-reference.md) govern the operations it can offer.

## Observe a world

1. Choose a world in the sidebar. Select an agent to follow it or **My view** to
   return to your own camera. The title and structural path identify the space
   being shown. Entering an indexed container uses its exact instance name.
2. Read coordinates along the top and left edges. Dashed axes cross at the
   origin. Labels start visible. **View** can hide them without changing the
   accessible name of a cell. A cell can contain more than one entity.
3. Move over a position or navigate with the arrow keys. **Agent** and
   **Object** retain the last cell when you move to the command dock.
   Press `C` in either tab to hold that coordinate while exploring another.
   Each tab has its own selection. A change of world or container clears it.
4. Open a cell with Enter or Space. Open the exact object for **Overview** or
   **Using**. Overview groups identity, location, lineage, capabilities and
   functions before additional fields. Arrays retain their recorded order.
   Empty lists, empty records, unavailable values and false are distinct.
5. Run `world show` to inspect the selected world. The command field offers
   bounded completions from the human command catalog. **Output** holds the
   current transcript. The persisted journal is the record for replay.

### Watch from above or play a turn

Open **View → Live map** while looking at a world. Keep the tab visible beside
your terminal. The green dot on **View** means the overview is on. As you
play turns or run a host program, the agents move on the map. Panning, zooming
and selecting a square with the keyboard keep the camera where you put it.

Select an agent to follow them. **My view** returns you to your own camera.
Try [walking Mira to the library](../README.md#take-miras-turn). To watch
your own move, keep Web running and use a second terminal with the same
`MIKROKHOROS_HOME`. Only one program needs to serve the map.

Updates pause while a menu or inspector is open or the tab is hidden.
They normally arrive about every two seconds. A large world can take longer
to read. Switching worlds, reloading or leaving World turns off Live map.
Opening the map never gives anyone a turn.

### Choose the right object

| Entry | Records shown | Action |
| --- | --- | --- |
| **In this space** | First eight placed objects in projection order, with coordinates | Open an instance in the current space |
| **All world objects** | Paginated index for one world, including nested, held and attached instances | Find an exact instance across spaces |
| **Inventory** | General sources and their per-world copies | Edit source configuration and inspect whether setup is complete |

A short list in the sidebar says how many entries it shows when more are
available in the projection. Counts beside the map describe the returned
space. The map's **Add agent** and **Add object** menus show at most 256
choices at once. When more choices exist, the menu keeps its current range
and page buttons visible. Moving between pages keeps the selected identity
until the user chooses a replacement. Escape closes the menu before its dialog.

## Manage an experiment

The header provides World, Agent Manager, Inventory and Templates from one
list. **Settings** and **Help** remain at the right edge. A management link
can open directly. A delayed World response must preserve a newer selection
and its browser history.

- **Agent Manager** separates identity, assignment and profile from equipment.
  A present agent can still have no model profile. Equipment opens the exact
  world object. **Edit profile** loads fields only for the selected identity.
  A reply for a previous identity cannot populate the next editor. Working
  directories and environment variable names stay in the CLI.
- **Inventory** groups General and world sources. Each source shows its name,
  visual identity and readiness. Search covers source names and IDs across
  pages. Large source compositions have independent page controls.
- **Templates** separates built-in templates from user templates. Components
  describe intended placements. Both the template list and its placement
  list expose totals and continuation. The creation menu pages independently.
- **Settings** groups product status, defaults, limits, adapters, terminal
  and advanced options. Product deletion has a distinct warning area and
  retains the existing confirmation flow.
- **Help** makes shortcuts and the host's capability descriptions searchable.
  An unavailable host or an incompatible response must be distinguishable
  from an empty result. Failed mutations require an explicit user decision.

Server search covers names and IDs before paging. Templates also match
versions. The range reflects the matches. Clearing a search restores the full
catalog. Following a link to a later entry requests the page containing that
exact ID. An old response cannot replace the newly selected page.

## Layout and input

The navy header pairs an open cube with the lowercase wordmark. A mint
underline marks the active view. Light work areas use thin dividers, teal
selection fills and a blue keyboard focus outline. The map has a quiet
coordinate grid with a distinct origin, a fixed ruler and a resizable dock.
Status has text as well as color. The bundled Google Sans Flex family carries
the interface. Coordinates, structural paths, IDs and command input use the
system monospace stack. Existing identity shapes and colors belong to the
data. The page loads its fonts and icons from the local host.

The map, coordinate controls and command dock have separate layout rows.
Only the measured map rectangle contributes to cell positions, ruler ticks
and hit testing. The dock can shrink to its command field. Management lists
and details scroll independently. At 760 CSS pixels and below the navigation
uses a compact menu and a drawer. Opening the drawer makes the workspace
inert. Closing a detail restores its list item. Navigating into a space from
the drawer reveals the map. The profile editor pairs related fields at
680 CSS pixels and above. Narrow dialogs keep the same field order in one
column. Labels and hints refer to the visible input or choice button.

| Task | Keyboard or button alternative |
| --- | --- |
| Navigate and inspect | Arrow keys, then Enter or Space on the map |
| Zoom or recenter the current space | Zoom buttons or `+` / `-`, **Recenter** or `0` for 100% at the origin |
| Switch dock tabs | `1` Output, `2` Agent, `3` Object outside editors and overlays |
| Keep or release a coordinate | `C` on Agent or Object, or its context control |
| Resize the sidebar | Left / Right on the separator, Home / End for bounds, `0` for 240 px |
| Resize the dock | Up / Down on its separator, Home / End for bounds |
| Search commands or leave an overlay | `/` outside editors, Escape to close |

## Design references

- [NetLogo's Interface Tab](https://docs.netlogo.org/interfacetab) places a
  spatial view alongside controls and monitors. Here the map stays visible
  while a reader compares a position with its occupants.
- [Mesa's visualization components](https://github.com/mesa/mesa/blob/main/mesa/visualization/solara_viz.py)
  separate model execution from drawing a space. Camera controls here change
  only the view. They cannot advance or rewind a model.
- [Inspect's log viewer](https://inspect.aisi.org.uk/log-viewer.html) lets a
  reader descend from a result to the corresponding messages and events.
  Here selection opens exact instance details. The command transcript covers
  a different scope from persisted world events.
- W3C guidance on [reflow](https://www.w3.org/WAI/WCAG22/Understanding/reflow.html),
  [dragging alternatives](https://www.w3.org/WAI/WCAG22/Understanding/dragging-movements.html)
  and [target size](https://www.w3.org/WAI/WCAG22/Understanding/target-size-minimum.html)
  informed the narrow layout, keyboard controls and checks on primary controls.
  These references informed a design review. No user study or accessibility
  certification is claimed.

## Verification

[Browser tests](../Tests/WebBrowser/lab-interface.spec.mjs) cover direct entry,
delayed responses, alignment and resizing, keyboard navigation, scope separation,
search, field order, and the compact drawer. The other browser suites exercise
protocol errors, offline transitions, action handling and long labels. They
use a fixture host in Chromium and WebKit. Run `make test-web-browser` with
the browsers installed. Use `make test-web-process` for the release host.

[Catalog and form tests](../Tests/WebBrowser/catalog.spec.mjs) cover cross-page
selection, malformed responses, slow editors, keyboard focus and both map
placement menus. The [repair record](architecture-review.md) reports local
browser and release-process results separately. Linux and Windows results belong to the CI matrix.
