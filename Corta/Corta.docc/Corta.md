# ``Corta``

The macOS application: windows, panes, input, the Metal renderer and the
font stack around the terminal core.

## Overview

The app owns everything a person sees and touches. Each pane is a
`TerminalPaneViewController` with collaborators for focus, pointer, search, shell
integration and appearance; a `TerminalRenderer` turns the core's grid
into Metal 4 draws; settings come from the config file alone (D10). The
terminal itself — PTY, parser, grid — is `CortaTerminal`, and SFTP is
`CortaSFTP`. `docs/DESIGN.md` is the architecture; `docs/DECISIONS.md`
holds the settled choices.

## Working across panes

Quick Jump and Find in Workspace collect results from eligible windows.
Their actions resolve the original session again before focusing a pane,
opening a location or preparing a draft. Private windows stay out of these
shared lists. A private split inherits its window's policy.

The focused pane gets interactive reader priority. Visible neighbours
can keep parsing output while their displays update less often. Typing
or scrolling restores the interactive refresh request, subject to thermal
limits. See `docs/PERFORMANCE.md` §5.33 for the separate PTY and frame
measurements.

## Source layout

`DesignSystem/` provides the shared control styles, spacing, corner radii
and semantic colors. The hosted find bar in `Pane/` shares its AppKit
field factory with the Settings preview. `Simulator/` owns the sidebar,
device creation, app management and optional local control.

`Window/` groups splits, tabs, navigation, command palette, command history and status
bar files by feature. `Remote/` groups connection, authentication, browser,
transfers and editing. `Settings/` separates configuration, pages, shared
components, previews, themes and shortcuts. Each type stays with its
extensions; these directories all remain in the app target.
