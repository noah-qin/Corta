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
| `accent` | `Color.accentColor` (`AccentColor`: `#0088FF` Light / `#0091FF` Dark; `#006ADC` / `#47A8FF` High Contrast) | Primary CTA, active toggle/control, selected row, focus ring, slider |
| `statusRunning` | `Color.green` | Booted simulator/emulator dot and running pill |
| `statusBusy` | `Color.orange` | Booting state and warning states |
| `statusError` | `Color.red` | Destructive icon/text semantics and inline error text |
| `surfaceFill` | `Color.primary.opacity(0.045)` | Grouped content cards inside sheets and popovers |
| `surfaceBorder` | `Color.primary.opacity(0.09)` | Hairline borders for cards and fallback surfaces |

**HIG tinting rules:**

- Use tinting sparingly: *"When every element is tinted, nothing stands out."*
  Reserve `CortaDesign.Colors.accent` (`.glassProminent` or tinted interactive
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
| `sheet` | `20 pt` | Modal sheets |
| `Capsule` | Full pill | Labeled action buttons, segmented controls, floating control bars |
| `Circle` | Full circle | Standalone icon buttons (`26 pt` compact, `32 pt` floating) |

All rounded rectangles use `style: .continuous` so inner controls sit
concentrically inside parent cards, popovers, and sheets.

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
| Icon-only control | `CortaCircularGlassButton` (`.regular.interactive()` glass) | Controls — Circle (`26 pt` / `32 pt`) |
| Destructive control | `.buttonStyle(.glass)` or `CortaCircularGlassButton` with `role: .destructive` | Controls — Capsule / Circle (monochromatic glass, red foreground) |
| Segmented choice | `CortaGlassSegmentedControl` (`NSGlassEffectView` sliding pill) | Controls — Capsule |
| Content-row icon | `CortaContentIconButton` (`.plain` + subtle hover fill) | Content — Circle (`24 pt`, no glass) |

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

## 6. Status Indicators

Use `CortaStatusDot` (`7 pt` core dot with a subtle halo for `.running` and
`.booting`) everywhere a running/booting/idle state is shown. Never use raw
Unicode bullets such as `●` in menus, headers, or list rows.
