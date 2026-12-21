# Design QA — compact object-inspector header

This historical QA note covers the earlier inspector. See the [current Web
interface](docs/web-interface.md) for the redesigned workspaces.

## Comparison target

- Reference capture from August 28, 2026 at 22:28.
- Explicit target overrides: place `Overview` and `Using` in the object title bar;
  show description, exact ID, and path only on Overview; put Contact,
  Conversation, and New Thread in one compact desktop row; keep one full-width
  conversation surface below; align the inspector gutters.
- The comparison used the original capture on the left and the local
  implementation on the right. The temporary images were not distributed.

## Capture and normalization

- Browser: installed local mikrokhoros Web in the in-app browser.
- Surface: installed local mikrokhoros Web launch.
- CSS viewport: `1280 × 720`; browser device pixel ratio: `2`.
- Implementation screenshot pixels: `1280 × 720`. The browser capture is
  normalized to CSS-pixel dimensions.
- Source screenshot pixels: `1520 × 182`. Because the supplied source is a
  focused header crop rather than a whole-dialog capture, it was proportionally
  scaled to `1040 × 125` and centered on a `1040 × 182` warm-canvas panel.
- Implementation focus crop: `1040 × 182` from the installed dialog at
  `x=120`, `y=58`.
- State: exact pinned Messenger, `Using` selected, Contact `Sol`, no Conversation
  selected, New Thread collapsed.

## Full-view evidence

`04-using-final.png` shows the complete installed dialog. The title, centered
tabs, and actions share one 68-pixel header. The selector strip begins at the
same 20-pixel horizontal gutter as the header title and the Overview identity
surface. Contact, Conversation, and New Thread occupy three equal
`321.3`-pixel tracks; the single conversation surface remains below them.

The source visual is only a header crop, so the rest of the full dialog has no
direct visual source for pixel-level comparison. It was reviewed for internal
composition, clipping, hierarchy, and consistency with the existing
mikrokhoros warm/glass design language rather than compared against invented
geometry.

## Focused comparison evidence

`07-comparison.png` combines both artifacts in one image. It confirms that the
separate tab row and permanently repeated identity strip in the source defect
state are gone. The installed result keeps Messenger identity on the left,
centers Overview/Using in the same title row, keeps actions on the right, and
uses the reclaimed vertical space for the three compact controls.

## Required fidelity surfaces

- **Fonts and typography:** existing Google Sans Flex/interface and mono styles,
  weights, truncation, and hierarchy are unchanged. Contact and Conversation
  helper copy truncates within its own track instead of wrapping the row.
- **Spacing and layout rhythm:** header padding is symmetric at `20px`; content
  padding is `8px 20px 20px`; the selector gap is `8px`; all three desktop
  controls use equal tracks. The earlier nested `12px + 24px` content offset is
  removed.
- **Colors and visual tokens:** existing warm canvas, translucent white surfaces,
  accent selection, radius, and glass tokens are reused. No new palette or
  elevation system was introduced.
- **Image and icon fidelity:** the shipped Messenger symbol and Phosphor
  `info`/`cube`/pin/close assets are used. No placeholder, CSS-drawn, emoji, or
  approximate icon was introduced.
- **Copy and content:** the redundant Using heading, generic explanatory copy,
  and persistent description/ID/path strip are absent on Using. Overview retains
  the authoritative description, exact object ID, and location path.

## Interaction and accessibility checks

- Header DOM and reading order are `heading → tablist → actions`.
- Tabs retain `role=tablist`, `role=tab`, roving `tabindex`, `aria-selected`,
  Arrow Left/Right, Home/End, and labelled tabpanel behavior.
- Overview check: identity is visible and contains the Messenger description,
  exact ID, and path.
- Using check: `#inspectorIdentity.hidden == true` and the identity strip is
  absent from the accessibility tree.
- Desktop selector grid resolves to three equal columns:
  `321.328px 321.336px 321.336px`.
- The New Thread form stays hidden while its compact trigger reports
  `aria-expanded=false`.
- Narrow CSS at `max-width: 760px` changes the selector strip to one column and
  preserves the same dependency order.
- Conversation dropdown is mounted under the body-level overlay portal. Its live
  rectangle was `x=489`, `y=216`, `320 × 180`, `bottom=396`, inside the
  `1280 × 720` viewport; it is not clipped by the inspector.
- Browser diagnostic log after reload and the checked interactions was empty.

## Comparison history

1. **P1 — tabs consumed a second permanent row.** The source defect state placed
   Overview/Using below the title bar. The tablist was moved into the header's
   centered grid track and rechecked at the installed URL.
2. **P1 — task controls were vertically wasteful.** The generic renderer placed
   the declared navigation action below the Threads card. It now hosts selector
   actions in the same generic selector grid, producing three equal desktop
   controls without a Messenger-specific frontend branch.
3. **P2 — description and exact identity repeated on Using.** The entire identity
   strip is now Overview-only; Using begins directly with the SDK-declared
   controls.
4. **P2 — horizontal rhythm was inconsistent.** Header padding was made
   symmetric and content no longer adds a second outer margin. Installed geometry
   now centers the tabs at `639.996` against the dialog center `640`.
5. Post-fix comparison `07-comparison.png` and full capture
   `04-using-final.png` show no remaining actionable P0, P1, or P2 issue in the
   requested desktop state.

## Follow-up polish

- The keyboard focus ring around the active tab is intentionally retained for
  accessibility. It is a browser focus state, not a layout border.

## Final result

passed
