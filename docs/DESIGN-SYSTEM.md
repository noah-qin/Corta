# Corta — Design System

[Documentation index](README.md) · [Architecture design](DESIGN.md)

Corta adopts a single **macOS 26 Tahoe Liquid Glass** design language aligned
with Apple's Human Interface Guidelines (Materials, Buttons, and Color) across
every sheet, popover, toolbar, sidebar, and settings view. The canonical Swift
tokens and reusable components live in
[`CortaDesignSystem.swift`](../Corta/DesignSystem/CortaDesignSystem.swift).

---

## 1. Layer Separation & No Glass on Glass

Following Apple's Liquid Glass guidelines:

1. **Navigation / Controls Layer (Liquid Glass):** Reserve Liquid Glass for
   floating controls, toolbars, sidebars, detached action pills, and modal
   chrome (`GlassEffectContainer`, `.glass`, `.glassProminent`,
   `CortaCircularGlassButton`, `.cortaInteractiveGlass`).
2. **Content Layer (Standard Adaptive Fills):** Do **not** place Liquid Glass
   inside scrolling lists, tables, or form cards (`CortaGlassFormCard`). Use
   standard adaptive fills (`surfaceFill`) and plain hover-highlighted buttons
   (`CortaContentIconButton`) so glass is never stacked on top of glass.
3. **Material Variants (`.regular` vs. `.clear`):** Corta standardizes on
   `.regular`, which adapts blur and luminosity automatically for legibility
   against any background. The `.clear` variant is reserved only for
   media-rich backdrops and is never mixed with `.regular` in the same
   hierarchy.

---

## 2. Color Tokens & Tinting Restraint (`CortaDesign.Colors`)

| Token | Value | Usage |
| :--- | :--- | :--- |
| `accent` | `Color.accentColor` (`AccentColor`: Display P3 `#006EED` in light mode, sRGB `#0091FF` in dark mode, sRGB `#006ADC` / `#47A8FF` with Increase Contrast) | Primary CTA, active toggle/control, selected row, focus ring, slider |
| `statusRunning` | `Color.green` | Booted simulator/emulator dot and running pill |
| `statusBusy` | `Color.orange` | Booting state and warning states |
| `statusError` | `Color.red` | Destructive icon/text semantics and inline error text |
| `surfaceFill` | `Color.primary.opacity(0.045)` | Grouped content cards inside sheets and popovers |
| `surfaceBorder` | `Color.primary.opacity(0.09)` | Hairline borders for cards and fallback surfaces |

The [accent asset](../Corta/Assets.xcassets/AccentColor.colorset/Contents.json)
defines the input to the system material. Compare rendered samples in the same
color space, appearance, window state and surroundings. A prominent action can
look gray in an inactive window. Check its enabled state independently.

`CortaActionInk` chooses black or white for primary button labels, selected
segments and active symbols. Convert the resolved fill to linear sRGB and
clamp each channel before computing relative luminance. Extended sRGB
can represent a Display P3 blue with a negative red component. Including
that negative value can incorrectly favor white text.

SwiftUI applies the foreground to the label inside the native prominent
style. In AppKit, use `CortaGlassButton` for primary pane actions. It applies
a dynamic title color while its window is key and removes the override
when focus moves away or the action becomes secondary. The inactive glass
bezel no longer has the accent fill. Let macOS handle inactive and disabled
text and secondary actions.

For selected segments and circular buttons, set `usesGlass` only on the
tinted glass path. When the window loses focus, those selections use
`.primary` against neutral glass. The solid backgrounds used with Reduce
Transparency keep their accent, so their foreground still follows the fill.
Check the [foreground samples](TESTING.md#primary-button-contrast) after
changing any of these styles.

**Tinting rules**

- Reserve `CortaDesign.Colors.accent` (`.glassProminent` or tinted interactive
  glass) for one primary action or active toggle per control group.
- Keep secondary and destructive glass controls monochromatic/translucent. For
  destructive icon buttons, tint only the foreground symbol with
  `statusError`, never the glass material itself.
- Never hardcode `.blue` or `.teal` on interactive controls.
- Pair status colors with icons or text so hue is never the sole signal.

---

## 3. Concentricity & Corner Radius Scale (`CortaDesign.Radius`)

| Token | Radius | Usage |
| :--- | :--- | :--- |
| `control` | `10 pt` | List rows, compact inputs, code/prompt preview blocks |
| `card` | `14 pt` | Grouped form cards, search bars, drop overlays |
| `panel` | `18 pt` | Floating popovers, command composer, history cards |
| `previewMat` / `previewRing` | `16.5 pt` / `19 pt` | Nested preview outlines, each inset by `2.5 pt` |
| `Capsule` | Full pill | Labeled action buttons, segmented controls, floating control bars |
| `Circle` | Full circle | Standalone icon buttons (`28 pt` small, `32 pt` regular) |

Use continuous corners on custom rectangles. macOS owns native sheet corners.
The `Spacing` scale is `tight` 4, `item` 8, `row` 12, `section` 16,
`compactSheet` 20 and `sheet` 24 pt. The last two are padding values.

Keep empty states readable in small panels. Use a 32 pt symbol, wrap text
within 360 pt and scroll the body independently of the footer. Check Recent
Failures at 490 × 240 pt and at its 410 × 190 pt minimum.

---

## 4. Button Hierarchy

**Simulator preview.** Keep the Fold or Unfold label beside Rotate below
the device. The icon and localized label describe the next action.
Disable repeated changes while waiting for the active panel. Test both
canvas brightnesses at the narrow sidebar width. Device artwork supplies
its own edge shading. Leave the full-device SwiftUI shadow off so the
scroll view cannot clip a second halo. Keep the controls outside the
display hit area and outside exported media.

| Kind | Implementation | Layer & Shape |
| :--- | :--- | :--- |
| Primary action | `.cortaPrimaryGlassButton()` (`.buttonStyle(.glassProminent)`) | Controls — Capsule |
| Secondary action | `.cortaSecondaryGlassButton()` (`.buttonStyle(.glass)`) | Controls — Capsule |
| Icon-only control | `CortaCircularGlassButton` (`.regular.interactive()` glass) | Controls — Circle (`28 pt` / `32 pt`) |
| Destructive control | `.buttonStyle(.glass)` or `CortaCircularGlassButton` with `role: .destructive` | Controls — Capsule / Circle (monochromatic glass, red foreground) |
| Segmented choice | `CortaGlassSegmentedControl` (`NSGlassEffectView` sliding pill) | Controls — Capsule |
| Content-row icon | `CortaContentIconButton` (`.plain` + subtle hover fill) | Content — Circle (`28 pt` default, `20 pt` compact, no glass) |

Measure the target independently of the glyph. Reserve compact controls for
dense rows such as tab close and find actions. Use a 28 pt minimum for
standard icon actions and 32 pt circles in the simulator control strip.
Separate Fill and Run in history and keep the play symbol on Run.

Avoid `.buttonStyle(.bordered)` and `.buttonStyle(.borderedProminent)` in app
chrome.

---

## 5. Surfaces, Containers & Accessibility Parity

- Group neighboring glass controls inside `GlassEffectContainer(spacing:)` so
  their sampling region is shared and neighboring shapes blend smoothly.
- Use `.cortaGlass(in:opaque:)` (defined in
  [`SearchBarView.swift`](../Corta/Pane/SearchBarView.swift)) for static
  floating glass surfaces and `.cortaInteractiveGlass(in:opaque:increaseContrast:)`
  for clickable pills.
- **Accessibility parity is mandatory:**
  - **Reduce Transparency:** fall back to opaque `.windowBackgroundColor` (or
    solid accent fill when active) with a hairline border.
  - **Increase Contrast:** draw a stronger `1 pt` primary-tinted border around
    glass surfaces and form cards.
  - **Reduce Motion:** skip spring animations on sliding glass pills.
- Use `CortaGlassFormCard` inside `NSHostingController` sheets and popovers
  instead of `Form { ... }.formStyle(.grouped)`, which can collapse to a single
  visible row.

---

### Keyboard and assistive technology

- Give a search field a persistent localized name, even with a query. AppKit
  exposes the editable cell inside the hosted find bar. Create the pane and
  preview fields with `SearchBarView.makeField()` to label both objects.
- Expose group titles as headings. Only command rows have an action. Reflect
  selection and availability separately. Skip disabled rows during navigation.
  If a search field retains keyboard focus, announce the new item when an
  arrow key changes selection. Use its accessible name, including any shortcut.
  Speak modifier names such as Command and Shift explicitly, since VoiceOver
  can skip their symbols. Keep silent when the list refreshes or the selection
  stays on the same row.
- Label icon buttons by their action and scope. In the app list, clearing
  restores search focus and Refresh Apps reloads that list. Hide decorative
  symbols next to a named field or heading.
- Preserve the native cancel path for sensitive decisions. Check keyboard
  equivalents and default buttons independently of their visual emphasis.

## 6. Status Indicators

Use `CortaStatusDot` (`7 pt` core dot with a subtle halo for `.running` and
`.booting`) everywhere a running/booting/idle state is shown. Never use raw
Unicode bullets such as `●` in menus, headers, or list rows.

Terminal environment labels carry the words for staging or production
alongside their visual style. Keep those names readable without colour.
In Quick Jump and workspace search, the field keeps its accessible name
as the query changes. Results expose selection through accessibility
traits as well as the visual highlight.
