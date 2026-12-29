# Corta — Design

[Documentation index](README.md) · [Project overview](../README.md)

A native macOS terminal emulator written in Swift, with an AppKit shell,
Metal rendering and an independent terminal core.

This document describes the development tree on `main`; published releases
may trail it. [The changelog](../CHANGELOG.md) separates released work from
`[Unreleased]`, and [the README](../README.md#install) links the download. Historical milestone plans live in
[history/](https://github.com/noah-qin/Corta/tree/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs/history), and current limitations are listed in
[Features](FEATURES.md#known-limits).

---

## 1. Goals and Constraints

Every trade-off in this repository derives from this table. If a proposal
conflicts with a row here, the row wins.

| Dimension    | Decision                          | Rationale                                                        |
| ------------ | --------------------------------- | ---------------------------------------------------------------- |
| Platform     | **macOS only**                    | A single target lets us use the fastest native API directly       |
| Performance  | **First priority**                | The bottleneck is the GPU pipeline design, not the language       |
| Complexity   | **Small, not heavy**              | Anything the OS or tmux can do, we do not reimplement             |
| Language     | **Swift terminal core**           | Direct control of parser and grid memory layout |
| Rendering    | **Metal** (no wgpu/abstraction)   | One platform needs no portability layer                           |
| Text shaping | **Core Text**                     | Best CJK fallback, emoji and ligature quality on macOS            |
| Shell / IME  | **AppKit** (SwiftUI optional)     | CJK input, clipboard and key handling come for free               |

**The accepted core trade-off:** we write the VT parser ourselves. In
exchange the parser and grid share Swift’s memory model and have no
third-party dependencies. The app uses Metal shaders and a small
[Darwin ABI wrapper](DECISIONS.md#d02--pure-swift-no-ffi) for `shm_open`. The cost is maintaining protocol correctness,
resource limits and a regression suite alongside the parser.

---

## 2. Settled Decisions

The decisions that constrain the data structures — changing one later
means a rewrite, not a patch — are argued once, in
[DECISIONS.md](DECISIONS.md), one record each:

| Record | Decision |
| --- | --- |
| D03 | Lines carry a `wrapped` flag from the first commit |
| D04 | The terminal core is not `@MainActor`; it is a SwiftPM package of its own |
| D05 | Cells are 16 bytes and full; complex graphemes spill to a side table; rows are variable-length |
| D06 | Selection lives in the core and is document-anchored (§3.1) |
| D07 | Multi-viewport from day one; no singletons in the core |
| D08 | `$TERM` is `xterm-256color` |

One more property is not a data-structure decision but outranks every
feature: **reading the PTY is never blocked by rendering.** If the terminal
stops draining the PTY, the child blocks on `write`, and the terminal
becomes the reason a training job is slow. `PERFORMANCE.md` §2.1 has how.

---

## 3. Architecture

```
┌───────────────────────────────────────────────────────────────┐
│  MAIN THREAD — AppKit shell                                   │
│  NSWindow / tabs / split layout tree / key bindings           │
│  NSTextInputClient (CJK IME, marked text)                     │
└──────────┬──────────────────────────────────┬─────────────────┘
           │ key, mouse, paste                │ CADisplayLink (vsync), echo now
           │                                  │
           ▼                                  ▼
┌──────────────────────┐         ┌──────────────────────────────┐
│  PTY layer           │         │  Metal renderer              │
│  posix_spawn + pty   │         │  glyph atlas (Core Text)     │
│  TIOCSWINSZ, SIGCHLD │         │  instanced quads, one pass   │
└──────────┬───────────┘         │  renders into a given rect   │
           │ bytes               └──────────────▲───────────────┘
           │                                    │ snapshot
           ▼                                    │
┌───────────────────────────────────────────────┴───────────────┐
│  READER THREAD — terminal core (CortaTerminal)                │
│  Parser (VT500 state machine) → Performer → Grid              │
│  Scrollback (ring buffer) · AltScreen · ScrollRegion          │
└───────────────────────────────────────────────────────────────┘
```

Data flows one way: **bytes in → grid → pixels**. Input flows the other
way: **key/IME → PTY → child**. Nothing else crosses those arrows.

Windows are cheap composition: each window is a `SplitViewController`
owning a binary split tree whose leaves are `TerminalPaneViewController` +
`TerminalSession` pairs (⌘N builds another `TerminalWindowController`;
`AppDelegate` retains the window controllers until their windows close).
Each window owns its split tree and sessions. Shared navigation resolves a
target back to its owner at the point of use (§7.7).

The two thread boundaries are the interesting part of this diagram:

- **PTY/parse → render** is a snapshot taken at vsync, not a push. The
  parser runs as fast as data arrives; the renderer runs at most once per
  frame and always reads a consistent grid.
- **Main thread → PTY** goes through the session's admission check. If
  the writer is idle a key up to 64 bytes can take a single nonblocking
  write. The same lock puts an unwritten suffix ahead of later input.
  Pastes, protocol replies and focus reports keep their queued ordering.
  The reader waits on a condition during reflow and wakes on completion
  or shutdown. It can drain output independently of the refresh rate.

### 3.1 Document coordinates

Selection coordinates are document coordinates
(`CortaTerminal/Sources/CortaTerminal/Text/Selection.swift`):
row ≥ 0 is a live-screen row, row < 0 addresses the scrollback counting
backwards from the screen boundary (row −1 is the newest history line).
A selection therefore survives the user scrolling, and when output pushes
lines into the scrollback the stored rows shift by the growth — the
highlight follows its text. The rules that consult the grid live in the
core, not the shell:

- **Copying a soft-wrapped line yields one line** with no inserted
  newline, and trailing blanks are trimmed from every other copied line.
- **Word selection** covers letters, digits and `_ - . /` — a path
  selects as one word. Triple-click selects the logical line, following
  `wrapped` in both directions.

The anchoring shift is computed from `Scrollback.totalPushed`, a
monotonic count of every line ever pushed. `scrollback.count`
cannot do that job: it saturates at the ring's limit, so once the ring is
full every push evicts a row while the count reports no growth, and a
selection anchored on it would drift onto whatever text arrived
underneath it. The counter keeps rising, so the shift is right whether the ring is
filling or flooding.

Output that *rewrites* a selected row in place is the other case, and it
drops the selection instead: a printed character, an erase, an insert or
delete, a region scroll or the alternate screen leaves the highlight
naming text it no longer covers — Claude Code's redraw (cursor up,
`CSI 2K`, write again) left a bar across whatever came next (#341).
`Selection.content(of:in:)` records the selected text and its rows'
revisions as the selection is made; the pane compares once a frame and
before a copy or an export (`PanePointer.dropSelectionIfRewritten`). An
unchanged revision is unchanged text — revisions travel with their lines
through a full-screen scroll — and only a changed one reads the cells, so
a row rewritten with the same text (Ink redraws every line it owns), a
write in columns the selection does not cover, and output filling
selected blank space (a select-all over empty rows) all keep it. Clearing
the history under it (`CSI 3J`) drops it. Alacritty, xterm and URxvt drop
a selection an erase overlaps; Corta also drops one whose text a write
changes, which is what a redraw does.

Reflow and search must preserve these invariants: reflow
rewrites document rows wholesale and must invalidate or re-anchor any
live selection, and search matches must be reported in the same document
coordinates so a match can be selected verbatim.

Keyboard copy mode uses the same anchors. A rectangular selection takes
the column interval on each physical row, including soft wraps. Highlight,
copy and accessibility use the same per-row spans.

**Every consumer shifts by `totalPushed`, through one mapping.**
`ScrollbackCoordinates` (core) is the single translation between a stored
document row and the live grid for viewport anchoring, selection, search,
command navigation and image placement — both ends of a copied selection
included. With two mappings — the render path shifting by
`scrollback.count` while `⌘C` shifts by `totalPushed` — a saturated ring
would put the highlight and an image placement on the wrong row while
the copied text stayed right, and the two would silently disagree.
The render cache's invalidation key is `totalPushed` for the same reason —
a `.count` comparison stops noticing that scrollback changed once the ring
is full. Pinned by `ScrollbackCoordinatesTests` and
`SelectionRendererTests.selectionTracksItsLineAfterTheRingSaturates`.

**A column change clears the selection and the scroll offset.** Only a
column change reflows (`Grid.resize` rebuilds `Scrollback`, resetting
`totalPushed`), so `resizeSessionToFitView` clears both when the new column
count differs from the last requested one; a row-only resize is ordinary
scrollback growth and is left alone. The path is gated on the pane's
`didSizeWindow`, which only a window prepared by `TerminalWindowController`
sets, so it is verified by launching the app and narrowing a window
(`CONFORMANCE.md` §4.4).

**`scrollOffset` is a document position, not a row count.**
`TerminalPaneViewController.scrollAnchorTotalPushed` records `totalPushed` whenever the
offset changes while off the bottom, and `prepareFrame` shifts the offset by
the growth in that total on every output batch, so the text a person
scrolled to stays under the pointer as output arrives; ring eviction still
clamps an offset whose rows are gone. Typing and pasting
(`returnToBottomOnInput`) return the viewport to the bottom, because input
is the user's request to talk to the live screen, whereas output arriving
while they read is deliberately left alone. Pinned by
`ScrollIndicatorIntegrationTests` (`scrolledOffsetStaysAnchoredAsOutputArrives`,
`typingWhileScrolledReturnsToTheBottom`, `returnToBottomOnInputOnlyActsWhenScrolled`).

**A drag ends when the window loses key status mid-gesture** (⌘-Tab, a
global shortcut opening a window, Mission Control) rather than
`nextEvent(matching:)` blocking on drag events for a window nobody is
looking at — the same early return the pane-closed-mid-drag case uses.
Like the rest of `handleSelectionMouseDown` it runs inside a real window's
blocking event loop, which the offscreen target cannot drive, so it is
verified by parity with the tested pane-close guard rather than by its own
regression case.

**A TUI that owns the mouse owns the gesture.** Mouse event subscriptions
(`?1000`, `?1002`, `?1003`) are tracked separately from SGR encoding
(`?1006`): normal tracking sends press, release and wheel; button-event
tracking adds held-button motion; any-event tracking adds motion with no
button, coalesced to cell changes. While tracking and SGR encoding are both
on, a plain drag goes to the program; holding `mouse-override-modifier`
(Option by default) at mouse-down selects terminal text for that whole
gesture even if the modifier is released before mouse-up, and a pane-local
first-use hint says so (`MouseReportingTests` in the app, `PrivateModeTests`
in the core).

**Selection stays hand-rolled.** `NSTextView`/TextKit was prototyped
against these invariants and not adopted — `DECISIONS.md` D19 has the
four reasons and what it would have bought.

---

## 4. Modules

| Module              | Where                                | Isolation   | Responsibility                                       |
| ------------------- | ------------------------------------ | ----------- | ---------------------------------------------------- |
| `Parser`            | `CortaTerminal`                      | nonisolated | UTF-8 decode + VT500 state machine, no screen knowledge |
| `Performer`         | `CortaTerminal`                      | nonisolated | Applies parsed actions to the grid; decides every reply |
| `Grid`              | `CortaTerminal`                      | nonisolated | Cells, cursor, attributes, scroll region, alt screen |
| `Scrollback`        | `CortaTerminal`                      | nonisolated | Bounded history in 256-row arenas; cold arenas compressed in memory |
| `TerminalSession`   | `CortaTerminal`                      | nonisolated | Owns PTY + Parser + Grid; the unit a split renders   |
| `PTY`, `corta-exec` | `CortaTerminal`                      | nonisolated | Spawn, read/write, winsize, child lifecycle          |
| `corta-image-decoder` | `CortaTerminal/Sources/corta-image-decoder/` | own process | Decodes a Kitty PNG under the independent App Sandbox; spawned by `ImageDecoderProcess` |
| `CortaSFTP`         | `CortaTerminal/Sources/CortaSFTP/`   | nonisolated | The SFTP protocol over the system `ssh`, no SSH library (§7.9); a sibling library, not part of the core |
| `CortaPOSIX`        | `CortaTerminal/Sources/CortaPOSIX/`  | nonisolated | Process plumbing both libraries and the app's image decoder share: `GuardedDescriptor`, `ProcessExit`, a spawn's signal reset |
| Renderer            | `Corta/Renderer/`                    | nonisolated | `TerminalRenderer`, `Metal4Backend` (the only GPU backend: one render pass per frame, D21), `QuadPipelineCache`, `GlyphAtlas`, `KittyImageRenderer`; draws a session into a rect, driven from the display link |
| Font stack          | `Corta/Renderer/`                    | nonisolated | `TerminalFont`, `MonospacedFontCatalog`, `CellMetrics`: Core Text shaping, fallback, verification, the ASCII fast path |
| Shell               | `Corta/`: `App`, `Window`, `Pane`, `TerminalView`, `Settings`, `Remote`, `Shell` | MainActor   | The app and its menus; windows, tabs and the split tree; a pane and its collaborators; the terminal view's input, IME and frame pacing; settings, themes and key bindings; SFTP, remote editing and ssh sign-in; shell integration |

`CortaTerminal` is the terminal core — PTY, parser, grid, selection,
search, shell integration — and nothing else. `CortaSFTP` sits beside it
in the same package: the app imports the two separately, and neither
imports the other. A dependency either way would put the core into the app
through two products, which Xcode resolves by linking it twice over. What
both need lives in `CortaPOSIX`, a third target each depends on: Xcode
links it once, statically, and its descriptor and argv helpers are
`package` API, so neither library re-exports them. The ssh child's
environment is passed in by the app (the core's `ChildEnvironment`). Neither library may import AppKit or Metal
(`PackageIsolationTests` and `ModuleBoundaryTests` hold those lines).

### Source layout

Directories within an app or SwiftPM target group related files; they do not
introduce a module, change access control or change actor isolation. Keep a
type and its extensions in the same directory. The app and test targets use
Xcode filesystem-synchronized groups; SwiftPM discovers sources recursively.

| Directory | Contents |
| --- | --- |
| `Corta/DesignSystem/` | Shared colors, shapes, spacing, action styles and adaptive content surfaces. See the [design system](DESIGN-SYSTEM.md). |
| `Corta/Simulator/` | Device discovery, sidebar, display, installed apps and local simulator control. Setup lives in Settings. |
| `Corta/Simulator/Android/` | SDK and AVD discovery, emulator lifecycle, display streams, input and recording. |
| `Corta/IPC/` | Local socket server, per-pane authorization, simulator routing and inspection queries. |
| `Corta/Integrations/` | Optional simulator instructions for external coding agents. |
| `CortaTerminal/Sources/CortaIPC/`, `corta/`, `corta-sim-ax/` | Shared request types, argument parser, CLI client and separate iOS accessibility helper. |
| `Corta/Window/Splits/` | Split tree, split controller, pane dragging and drop planning |
| `Corta/Window/Tabs/` | Tabs, tab strip, tab icons and waiting-pane queue |
| `Corta/Window/CommandPalette/`, `CommandHistory/`, `Navigation/`, `StatusBar/` | Palette and agent directory, history UI, Quick Jump and worktrees, system metrics and status UI |
| `Corta/Window/Workspaces/` | Live auto-saving workspace records (`WorkspaceLiveSync`), store (`WorkspaceStore.replace` / `updateRecord`), and pane start slots. Disk I/O belongs off the main thread |
| `Corta/Window/` | Window controller, content composition, restore and shared window UI |
| `Corta/Remote/Connection/`, `Authentication/` | Host selection, connection consent, SSH targets and askpass |
| `Corta/Remote/Browser/`, `Transfers/`, `Editing/` | SFTP browser, transfer queue and managed remote-file editing |
| `Corta/Remote/Projects/` | SSH destination and folder associations, project review and offline inspection. |
| `Corta/Settings/Import/` | Translate supported iTerm2 and Ghostty settings for review. |
| `Corta/Settings/Configuration/` | Configuration values, keys, store, bell mode and presets |
| `Corta/Settings/Pages/`, `Components/`, `Previews/` | Settings pages and model, shared controls and visual previews |
| `Corta/Settings/Themes/`, `Shortcuts/` | Theme values and editor; keybindings, command metadata and shortcut UI |
| `CortaTerminal/Sources/CortaTerminal/Parsing/` | VT and UTF-8 parsing, performer and dispatch extensions |
| `CortaTerminal/Sources/CortaTerminal/Screen/` | Grid, cells, lines, scrollback, colours and screen side tables |
| `CortaTerminal/Sources/CortaTerminal/Session/` | PTY, spawn, environment, session lifecycle and I/O |
| `CortaTerminal/Sources/CortaTerminal/Text/`, `Graphics/` | Width tables, text lookup, selection and search; image protocols and budgets |
| `CortaTerminal/Sources/CortaTerminal/Input/`, `ShellIntegration/`, `Support/` | Keyboard protocol; command records, history and remote context; duration and version helpers |
| `CortaTests/` | `App`, `Window`, `Pane`, `TerminalView`, `Renderer`, `Remote`, `Settings`, `Shell` and `Simulator` tests; shared helpers in `Support` |

`TerminalPaneViewController.swift` is in `Corta/Pane/`, next to the pane's
collaborators. Renderer reference PNGs live beside their tests in
`CortaTests/Renderer/RenderReferences/`. `Support/TestPaths.swift` is the app
tests' single locator for repository files and those source-tree fixtures.

### 4.1 A pane and its collaborators

A pane is a `TerminalPaneViewController` that composes collaborators, each owning one
concern with its own state and tests; new behaviour is added as a
collaborator, never as another `TerminalPaneViewController+X.swift` — there are
none. The controller stays in one file and keeps the session, the
view, the renderer, sizing, teardown, the viewport's offset and the
selection, and the wiring between its collaborators. Each reaches the pane
through its own `Pane…Host` protocol, so its tests drive it with a stand-in
host rather than a `TerminalPaneViewController`.

| Collaborator      | Owns                                                                 |
| ----------------- | -------------------------------------------------------------------- |
| `PaneFrameLoop`   | When a frame is owed (the output wake, forced redraws, `?2026`), the diff into the renderer and the draw. The pane supplies the frame's content and an `onOutputBatch` stage — title, notifications, accessibility, history — run once per frame that saw output |
| `PaneSessionEnd`  | The session having ended: its centered glass status panel, new-session action and close action. Reaches the pane through `PaneSessionEndHost` |
| `PaneWindowTitle` | The window title and proxy icon: their composition and sanitising, the interval-cached process facts behind them, the off-main directory probe |
| `PaneSearch`      | Scrollback search: the bar and its placement, key routing (Esc, ⌘G), the debounced off-main sweeps and their generations, the matches the renderer highlights, the pre-search viewport it restores. Reaches the pane only through `PaneSearchHost` |
| `PaneRemote`      | Whether the pane talks to another machine (`PaneRemoteState`, with the report tracker both the title and one-off questions read through), Reconnect and its wording, `path:line` references resolved on the remote host and opened as managed copies, and the SFTP browser's entry and its menu gate. Reaches the pane through `PaneRemoteHost` |
| `PaneCommands`    | The menu and context-menu commands: font size and pinch zoom, copy, paste and export (one cancellable large-text task between copy and export), drops, Services and Look Up, the Finder actions, app-initiated `cd` with its safety gate, and Clear Screen, Clear History and Reset Terminal |
| `PaneComposer`    | The compose field: a native `NSTextView` on glass over the pane, its ⌘Return/Esc keys (an input method's composition keeps Esc), the in-memory draft, and the send through `PaneCommands.insertAsPaste`. Reaches the pane through `PaneComposerHost` |
| `PanePointer`     | Scrolling — wheel, keys and the scroll-position pill — mouse selection and its auto-scroll, link hover and opening, local `path:line` references, and the cell geometry the cursor rect, accessibility and the IME ask for |
| `PaneShellIntegration` | What OSC 133 marks make possible: command jumps, the effective command and its output, history fill and run, the running command's snapshot, the status marks and directory completion; and the OSC 52 drain |
| `PaneFocus`       | The dim, ring and highlight that show which pane has the keyboard, focus reporting (`?1004`) and the window observers behind it, and the cursor's blink |
| `PaneAppearance`  | Following the configuration file and the live appearance, and applying a font size, family or backing scale: the cell metrics, the window minimum and fit, and the grid |
| `PaneSpawn`       | Not an instance: the fallback ladder that starts a pane's child, and the exact respawn behind Reconnect |

A collaborator that owns menu actions implements them as `@objc`
methods, and the pane answers for them through the Objective-C runtime:
`responds(to:)` says yes for a selector a collaborator's class implements,
and `forwardingTarget(for:)` hands the message on, so menu items, the
palette, key bindings and AppKit's own items reach the owner whether they
target the first responder or the pane by name. The pane's
`validateMenuItem` asks the owners the same way. Not
`supplementalTarget(forAction:sender:)`: an item whose target is the pane
by name never consults it.

---

Clear Screen is a terminal-state operation under the session lock, never a
PTY input write. For a ready OSC 133 prompt, `Terminal` retains the complete
`Line` range from prompt start through screen bottom, moves it to row zero,
and translates the cursor and live command record. Copying lines retains
wrap flags, wide-cell continuations and side-table IDs; it avoids guessing
prompt text or relying on shell keybindings. Scrollback stays untouched.
Without a ready prompt the main screen retains erase-and-home behavior;
alternate-screen programs and editors with a prompt already in history are
left intact. Clear History and Reset Terminal remain independent operations.

Dragging a pane's header (`PaneDragSession`) rearranges nothing until the
drop: only a preview view and, after a dwell on a tab, which tab shows. So a
cancel owes no child a winsize. `PaneDropPlan` decides the landing, from frames
and a point alone. The drop goes through the same surgery the keyboard commands
use (`rearrangeFocusedPane`, `detach`, `receive`). `TerminalWindowController`
keeps tab and window drags, `PaneSplitView` its dividers; the header's press never
reaches the terminal view, so selection and mouse reporting do not see it.

The header exists only while a tab holds more than one pane (#527).
`SplitViewController` sets each pane's `showsHeader` from its own child count,
in `insertChild` and `removeChild`, the one place every split, restore, reopen,
move and close passes through; the pane's `topInset` follows it. A new pane is
added before its view loads, so it spawns with its final header, and a split
predicts the halves' grid with the header they are about to have: the child
of a new window receives exactly one winsize, and a split or a close back to
one pane resizes each pane once.

### Simulator sidebar

`SimulatorSidebarViewController` owns the device selection, live stream,
input and capture lifecycle. The iOS stream observes IOSurfaces, while
the Android client reads the local emulator stream. Both feed a Metal
preview. Android artwork is resolved against the active panel dimensions
and cached independently from live frames.

On Duo, `devicectl device info displays` identifies the active built-in
screen and its rotation. Physical pose, screen orientation and digitizer
coordinates have separate roles. `SimulatorDeviceKitPreview` hosts Apple's
device model. When the installed DeviceKit build matches, its pose control
provider supplies the SwiftUI controls as well. A native click goes directly
to the provider. Guest orientation changes never trigger corrective turns.
The viewport keeps its scale and sidebar width through a turn.
On supported builds, an optional adapter prepares Apple's existing
vendor input channel with a barrier. It sends no orientation or angle.
The native canvas consumes the latest valid hinge angle. A closed
device gets up to 24% extra magnification, easing back to the diagonal
fit by 107°. A button press alone cannot resize it. This subscription
has no role in selecting a display, mapping touches or routing capture.
Screen only uses Corta's Metal preview and gesture mapping. A screenshot
or recording reads guest pixels directly. See [the switching checks](TESTING.md#simulator-presentation-and-cli-verification).

Device discovery is shared. Selection, zoom and presentation belong to
each window. A `SimulatorActionTarget` holds the device ID, platform,
selection epoch and sidebar session. The UI checks that identity before applying
delayed actions and results. Closing a sidebar invalidates its outstanding
UI work even if the same device stays selected. A boot already in progress
can continue. `SimulatorRecordings` coordinates recording ownership and
panel changes across windows and CLI panes.

The bundled `corta` client parses a fixed set of commands. The local
socket server associates a request with the originating regular pane.
`SimulatorAuthorization` intersects that pane’s temporary grants with
the enabled settings. `CortaIPCRouter` resolves the owning window and
applies optional selection guards. On iOS, `corta-sim-ax` runs separately
for native accessibility queries and supported text insertion. The
[optional XCUI companion](../scripts/simulator-runner/README.md) runs
in the simulator’s test session. See [CLI usage](CONFIGURATION.md#simulator-testing)
and [IPC boundaries](SECURITY.md#410-local-simulator-ipc-simulator-cli).

## 5. Milestones

The original M1–M10 plan and its measurements are preserved in
[the 0.1 roadmap](https://github.com/noah-qin/Corta/blob/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs/history/ROADMAP-0.1.md). The completed B01–B16 implementation
batches are in the [v1 milestone](https://github.com/noah-qin/Corta/milestone/1).
Neither is a list of remaining work; consult open issues for follow-up tasks.

---

## 6. Non-Goals

Explicitly out of scope. Each has been considered and rejected.

| Not doing                                     | Why                                                        |
| --------------------------------------------- | ---------------------------------------------------------- |
| Built-in multiplexer (daemon, attach/detach)  | tmux exists and is better; heaviest possible feature        |
| Cross-platform                                | Forfeits Metal and Core Text, the entire premise            |
| tmux control mode (`-CC`)                     | A second protocol *and* a second window model; same cost class as building a multiplexer |
| Built-in AI, command blocks, cloud sync | Coding agents run as external terminal programs. Draft previews, terminal status signals and opt-in simulator instructions are described in the [user guide](USER-GUIDE.md#coding-agent-state-and-program-notifications). |
| Automation that runs commands (a "run this" intent or URL) | An external input reaching a child's stdin; `SECURITY.md` §4.6. Opening a window in a folder ships; execution does not |
| Implementing SSH or git                       | They are programs running on a PTY; rendering correctly is the whole job |
| Bidirectional text (RTL)                      | Large complexity, and a security footgun (see `SECURITY.md`) |
| Terminal title *query* responses              | Command injection vector; see `SECURITY.md` §2.2            |

The native Settings window edits the same text configuration file as a
manual edit; it is not a separate settings store. It is an AppKit split
view — a system sidebar item listing the categories, and SwiftUI grouped
forms beside it — because SwiftUI's own split view inside a hosting
controller drew neither the system sidebar nor steady sidebar icons.

### Deferred, not rejected

- **Kitty graphics:** direct RGB, RGBA and PNG transmission and placement
  are implemented. Animation and Unicode-placeholder placement remain out
  of scope. File-based transmission is rejected because terminal output must
  not cause arbitrary local files to be read; see [Security](SECURITY.md).
- **Shell integration:** OSC 133 command boundaries, with installable hooks
  for zsh, bash and fish — the login shell's, chosen from `$SHELL`.
- **Kitty keyboard:** implemented; see [Conformance](CONFORMANCE.md).

The original ordering decision for Kitty graphics is recorded in
[the roadmap](https://github.com/noah-qin/Corta/blob/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs/history/ROADMAP-0.1.md). The implementation uses `ImagePlacementTable` and the
existing colour-quad pipeline. Column resize discards live image placements
rather than reflowing image geometry; clients can place retained images again.

---

## 7. Known Hard Parts

Ordered by how badly they are usually underestimated.

### 7.1 CJK IME is not free

`NSTextInputClient` provides marked text, but
`firstRectForCharacterRange:` must return correct *screen* coordinates
or the candidate window lands in the wrong place; preedit text must be
drawn into the grid as an overlay without being committed to it; and
`interpretKeyEvents:` swallows control keys the terminal needs.

As implemented (M3.1–M3.4, `TerminalView+IME.swift`,
`TerminalView+Keyboard.swift`):

- The conformance must be **declared** on the view — `NSView` does not
  conform by default, and its `inputContext` is nil until it does.
- Routing: an event carrying ⌘ or ⌃ bypasses the IME entirely; every
  other event is offered to `inputContext.handleEvent(_:)` first and
  falls through to direct byte translation only when unconsumed. Terminal
  keys are offered too: an IME composing in its own panel, where
  `hasMarkedText()` cannot see it, needs Return, Delete and the arrows to
  pick and commit. Outside a composition the input context consumes every
  terminal key — for any input source, ABC included — and answers with a
  text-editing command through `doCommand(by:)`: `insertNewline:`,
  `moveLeft:`, `moveWordLeft:` for ⌥←, `scrollToBeginningOfDocument:` for
  Home, `deleteForward:`, `complete:` for F5, `noop:` for F1. Forwarding
  those is load-bearing, and a selector map was not enough: it covered ten
  and dropped the rest, so ⌥←, Home, End, Page Up/Down, forward delete and
  the function keys never reached the child, and the arrows it did map
  lost DECCKM. So `keyDown` records the event it hands the context
  (`keyEventInInputContext`), and a command answered while that is set is
  encoded from the key itself by `deliverBytes` — the same bytes, LNM,
  DECCKM, modifiers and kitty flags as the direct path. The map remains
  for commands with no key in hand: a candidate UI — a shell completion
  menu, an IME — resolving Tab or Shift-Tab as `insertTab(_:)` /
  `insertBacktab(_:)` (B02), which forward `0x09` and `CSI Z`.
- Committed text arrives via `insertText(_:replacementRange:)` and is
  written to the PTY there. Marked text is app-layer only — never the
  grid, never the PTY — drawn by `MarkedTextOverlayView` over the cells
  at the cursor with the IME's underline styling intact. The overlay
  must be layer-backed (`wantsLayer`); the terminal view is
  layer-hosting, and a subview without a backing layer never composites
  over the Metal layer — the preedit is silently invisible.
- `firstRect` converts the cursor cell to screen coordinates on demand,
  so it stays correct after the window moves.
- Verification caveat: synthetic key events — `NSEvent.keyEvent(with:)`
  in tests, or `CGEvent`s with `keyboardSetUnicodeString` — carry baked
  characters, which an IME treats as already-translated text;
  composition never opens for them. Live IME verification needs
  character-less HID-level events; see `CONFORMANCE.md` §4.4.

### 7.2 `fork` in a Cocoa process

Between `fork` and `exec` only
async-signal-safe functions are legal, and the Swift runtime is not —
touching `String`, allocating, or retaining can deadlock. Resolved by
not calling `fork()` at all: `Spawn.swift` in the core `posix_spawn`s
a small helper executable (`corta-exec`, its own SwiftPM product) onto
the pty replica, with `POSIX_SPAWN_SETSID` and file actions dup'ing the
replica to fds 0/1/2 and changing to the working directory.
`posix_spawn_file_actions_t` cannot express
`ioctl(TIOCSCTTY)` — required on Darwin because a session leader does
not acquire a controlling terminal merely by having the tty on fd 0 —
so `corta-exec` does that one call and then `execve`s over itself into
the real shell. Because `corta-exec` is a freshly `execve`'d image
rather than a forked one, there is no fork-in-a-multithreaded-process
hazard to mitigate: ordinary Swift throughout, no C helper, no FFI.
This replaced an earlier `fork`-based implementation that pre-marshalled
every argument into C buffers before forking and still `SIGKILL`ed the
child roughly 8% of the time under test — a hazard serializing this
process's own `fork()` calls could not remove, because it came from
locks other threads held at the moment of the call, not from this
process's own concurrency.

### 7.3 Ligatures conflict with a one-glyph-per-cell atlas

A Fira Code
ligature spans cells and does not align to the grid, and a cursor
inside a ligature must break it. Treat as P2, or accept the
simplification that the cursor row disables ligatures.

### 7.4 Glyph atlas eviction

The atlas has a 2048×2048 virtual ceiling at its normal allocation size
and separate ASCII, shaped-text and colour pages. Physical textures grow
on demand; an empty colour atlas starts at one pixel, so each pane need
not reserve its maximum GPU storage at a prompt. Integer atlas rectangles
and an index table let growth retain placement identities. A full-size
atlas holds roughly 2,000 glyphs
at typical sizes. A CJK session exceeds that easily. Resolved at M3 with
the strategy Alacritty uses: shelf packing cannot reclaim individual
slots without fragmenting, so a full page is *reset* — caches cleared,
allocator rewound — and glyphs re-rasterise on demand. A `generation`
counter on `GlyphAtlas` lets the renderer detect a mid-build reset and
rebuild once, since every UV issued before the reset is stale. A screen
whose live content alone exceeds one page cannot be served by any
eviction policy; those cells draw blank.

### 7.5 Text rendering weight

The division of labour, which every typography change keeps: the font
decides how a glyph looks, Unicode's width rules decide how many columns a
character takes, and the grid decides where it goes. Every language shares
one size, one line height, one cell and one baseline; a fallback face may
only move its glyph within the cells the width rules gave it — centred
horizontally, a standalone symbol centred on the primary's capital height
— never change the layout.

macOS has had no subpixel antialiasing
since Mojave. Naively alpha-blending grayscale-AA glyphs makes light
text on a dark background look visibly thinner than Terminal.app, which
AppKit's own text avoids with stem darkening.

As implemented: colours and the atlas blend in sRGB space (a `.bgra8Unorm`
target, as xterm, Alacritty and Ghostty do), and the glyph fragment shader
raises atlas coverage to the power 1/1.45 before blending, which restores
the edge density at 12 pt (`Shaders.metal`). Linear-space blending would
need real stem darkening to look right and is not done
(`QuadPipelineCache`).

Each device shares compiled pipelines across panes. Normal installed
releases also use a binary archive between launches. Development builds,
test hosts and launches with an explicit `CORTA_STAGE_DIR` keep the
in-process cache and skip disk archives. This avoids registering new paths
for disposable stages after a startup crash in Metal archive serialization.
Only the archive integration tests opt back in under a stage.

### 7.6 Ownership and synchronization

Every mutable-state owner on the input/output path, and what makes each
one safe to touch from more than one thread:

| Owner | Isolation | Mechanism |
|---|---|---|
| `Parser`, `Performer`, `Grid`, `Scrollback` | `nonisolated` | Pure value types / state machines; mutated only while `TerminalSession.state`'s lock is held. |
| `TerminalSession` | `nonisolated`, `@unchecked Sendable` | `Synchronization.Mutex` around every mutable field (`State`, `Callbacks`, `PendingWrites`, `stopped`, `started`, `requestedResize`); no `@unchecked` is load-bearing on its own. |
| `PTY` | `nonisolated`, `@unchecked Sendable` | A `Mutex<State>` around the exit/reaping/closed flags a descriptor's use depends on. |
| AppKit shell (`TerminalPaneViewController`, `SplitViewController`, `AppDelegate`, `TaskNotifier`) | `@MainActor` (project default) | The Xcode target's `SWIFT_DEFAULT_ACTOR_ISOLATION`; see `DECISIONS.md` D04 for why the core opts out instead. |

The PTY reader is a dedicated `Thread`, not a `Task` (`DECISIONS.md`
D04, `PERFORMANCE.md` §2.1). It
calls `onOutput`/`onChildExit` directly, and the shell hops to
`@MainActor` — never the other way around. Output hops at most once a
frame: a per-session `OutputWakeGate` lets a batch through only when the
last frame has taken the previous one (`PERFORMANCE.md` §5.10). Each hop
checks two things:
that the controller is still alive (`[weak self]`) and that it is still
the controller *for this session* (`sessionGeneration`, bumped by every
`setUpPane()`), so a callback from a replaced session is a no-op.
`onChildExit` is installed: an exited shell leaves its output readable and
selectable with a session-ended card and explicit New Session/Reconnect
and Close Pane actions. Closing a pane tears it down; a child exit alone
does not discard its terminal contents.

The record of the audit that established this table is
[history/2026-09-10-B03-OWNERSHIP-AUDIT.md](https://github.com/noah-qin/Corta/blob/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs/history/2026-09-10-B03-OWNERSHIP-AUDIT.md).

### 7.7 Search state is pane-local, all the way

Find in Workspace and Quick Jump are separate from the pane find bars.
They exclude private windows. A cross-window search collects bounded
pages and can filter by host, directory, foreground program or command
output. A match keeps its originating session and document position.
Before revealing or copying it, the app checks for a replaced session
or rewritten document. A change of scope invalidates the selection.
Quick Jump also reads linked worktree metadata from confirmed local
directories without invoking Git. See [Security §4.11](SECURITY.md#411-navigation-and-production-hosts).

Two panes searching at once must not affect each other, and an app-wide
event monitor makes that easy to get wrong:

- **Per-pane flags.** `search-case-sensitive` and `search-regex` seed a
  bar's own copy when it opens; sweeps and the button tint use only that
  copy, and the config file only supplies the default for the next bar.
- **Esc belongs to one bar.** `NSEvent.addLocalMonitorForEvents` fires
  app-wide, so the handler checks the event's window *and* that the
  window's field-editor delegate is this pane's own search field — a
  split puts two bars in one window.
- **No refresh is lost.** An output-triggered refresh that arrives while
  a sweep is in flight sets `search.needsRefresh` instead of being
  dropped; the tail of a burst is searched once the sweep lands.
- **Running out of time is a pause, not a verdict.** A regex sweep's time
  budget ends it between lines, or — when nothing was read before it — counts
  as unsearched a line one whole budget cannot finish. The pane keeps the
  sweep's place: the matches so far, the line to resume at, and the
  `Scrollback.totalPushed` those rows belong to. The bar says the search
  covered part of the document instead of No Results, and Search Older Lines
  resumes it in one more bounded detached sweep, re-anchored to the grid as
  it is then (rows shifted by the output's growth, evicted matches dropped). A
  typed query, a toggle, a new grid or closing the bar drops the place, as it
  drops any other sweep. Lines that arrived since are swept in the same
  pass, and while the continued results are shown output starts no refresh,
  which would re-sweep from the newest line and drop the older hits.
- **The bar keeps off what it searches.** It sits top-right and moves to
  the bottom-right while the cursor or the current match would be under it
  (`PaneSearch.placeClearOfContent`, on output, scroll, layout and match
  changes — a few rect tests, only while a bar is open); its field narrows
  with a split pane instead of the bar covering the pane.
- **Closing restores the text, not the row count.**
  `search.previousScrollOffset` is shifted by the growth in
  `Scrollback.totalPushed` since `search.previousTotalPushed`, recorded
  when the bar opened (§3.1).
- **Large copy and export leave the main actor.** `Selection.text` is
  O(the range) and export is O(scrollback), so both build on
  `Task.detached`, under a generation-guarded `largeTextTask`. Cancelling
  discards a build's result; it does not stop the row walk. The file
  write is atomic (`Data.write(options: .atomic)`).
- **A stale result never reaches the bar.** A sweep's outcome checks the
  search generation before it touches any status, as the directory proxy's
  off-main validation checks its own before it shows an icon.

The record: [history/2026-09-11-B05-SEARCH-STATE.md](https://github.com/noah-qin/Corta/blob/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs/history/2026-09-11-B05-SEARCH-STATE.md).

### 7.8 Colour and cursor conformance that has to reach the renderer

- **SCOSC / SCORC.** Bare `CSI s` / `CSI u` alias DECSC/DECRC, as xterm
  treats them without DECLRMM. The kitty keyboard protocol's `CSI u`
  forms are dispatched earlier and never reach the alias.
- **OSC 4 / 104.** `IndexedPalette` holds themed `defaults` (ANSI 0–15
  from the active theme, then xterm's 6×6×6 cube and greyscale ramp) and
  sparse `overrides`. An override changes what an index *resolves to*,
  not what any `Cell` stores, so the per-row revision check cannot see
  it: `IndexedPalette.overridesGeneration` invalidates the render cache
  instead. The renderer receives `IndexedColorOverrides`, empty when a
  session has none; an empty dictionary costs nothing measurable under
  Release (`PERFORMANCE.md` §5.8).
- **OSC 5 / 105.** `SpecialColors` holds the five special colours
  (xterm's `ctlseqs.txt` `Pc` values); a query of an unset slot answers
  black. They are query/set state only — they do not yet change how bold,
  underline, blink, reverse or italic text paints.
- **Reverse wraparound (`?45`).** Off by default, as in xterm (not DECBKM,
  which is `?67`). When on, `BS`/`CUB` continue onto the previous row's
  last column only across a `wrapped` boundary (D03), never across a
  hard newline.
- **Private modes survive the alternate screen.** Leaving it restores
  the parked main screen wholesale, so terminal-wide modes
  (`cursorStyle`, `reverseWraparoundEnabled`) are carried across
  explicitly.

The record: [history/2026-09-11-B06-CONFORMANCE-GAPS.md](https://github.com/noah-qin/Corta/blob/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs/history/2026-09-11-B06-CONFORMANCE-GAPS.md).

### 7.9 SFTP without an SSH library

A file-transfer feature wants
libssh2 or a Swift SSH stack; Corta has neither and adds no dependency.
The engine speaks the SFTPv3 wire protocol itself
(`CortaTerminal/Sources/CortaSFTP/`) over a channel that is
simply the system's `ssh -s -- <host> sftp` subprocess with **plain
pipes** — a PTY would corrupt binary frames — so authentication, host
keys, `ProxyJump` and every `~/.ssh/config` behavior stay with OpenSSH,
where they belong — except what a file channel must not inherit: like
`sftp(1)` and `scp(1)`, the channel passes `ForwardAgent=no`,
`ForwardX11=no`, `ClearAllForwardings=yes`, `PermitLocalCommand=no`,
`RemoteCommand=none`, `RequestTTY=no` and `ControlMaster=no`. Two
consequences are owned rather than hidden. The channel has no terminal (it is spawned into its own
session), so ssh can ask only through `SSH_ASKPASS`: Corta's own
executable is that program, and carries each question — a password, a
key passphrase, a one-time code, a new host key — to a dialog in the app
over a socket only that ssh's children are answered on (D27,
`SECURITY.md` §4.8). And the host a
pane names is the remote shell's OSC 7 report — child output — so it
is never connected to on the far end's say-so: the first connection
to a host per run is asked with the name in front of the user,
editable (`RemoteHostConsent`), whether from the browser or a ⌘-click.
The browser prepares names, filters and sort order off the main actor.
It checks the connection and directory generations before publishing the
path and rows together. The table uses fixed-height rows and copies just
the visible page into an array so SwiftUI cannot retain an entire directory
through an array slice. When the previous listing exceeds one page, a utility
queue takes ownership of the old buffers during replacement. The
[large-directory benchmark](TESTING.md#sftp-browser-large-directory-benchmark)
measures the return to a smaller directory separately from first display.

The hard parts this creates are all
owned deliberately: the codec treats the peer as hostile (bounded frame
and field lengths, checked counts before allocation, every truncation a
typed error rather than a trap — the same discipline as the escape
parser); a cancelled request's id is tombstoned until its late reply
lands so it is never mistaken for a protocol violation; and destination
writes go to a `<name>.corta-part` partial that is renamed over
the target only on completion, so an interrupted transfer can never
leave a silently-accepted partial file. Resume validates both endpoints
— the partial's own mtime carries the source's mtime stamp, and any
drift restarts from zero rather than appending to a file that no longer
matches. Where the server cannot answer (`statvfs@openssh.com`
unadvertised), the capability reports unavailable instead of guessing.
A directory is a walk plus one such file transfer per regular file —
nothing re-implemented — with two rules of its own: directories merge
(the policy is asked about files, as it would be for each alone), and
only regular files and directories move; a symbolic link at either end
is skipped and reported, since following one is how "download this
folder" walks off into `/etc`.

A session is single-use: it reserves its connection lifecycle before
starting its one reader, cancelling the handshake closes the transport,
and the connection wrapper refuses a second connect, tracks the pending
session so `close` can cancel a handshake, and refuses an engine installed
after close. Remote editing keeps a SHA-256 baseline of what it downloaded,
validates the content before uploading, and sends the approved private
snapshot rather than the live editor file (`SECURITY.md` §5).

A row dragged out of the browser is an `NSItemProvider` with one file
representation, not a `Transferable`. A `FileRepresentation` also advertises
`public.file-url`, and that URL can only be answered by downloading the file;
Finder reads file URLs on a timer while the pointer is over it, so merely
hovering started the download, twice, and held Finder's main thread on Corta's
answer. The provider advertises the file promise alone, its handler returns at
once, and only a drop asks for the file. The folder and connection are captured
as the drag starts: the browser may have moved on by the drop, and a promise
from a connection that has ended fails rather than downloads. The staging folder goes
as soon as the provider's completion returns: checked with real drops onto Finder on
APFS and exFAT, the receiver has its own copy by then.

### 7.10 The status bar and the theme editor

`SystemMetrics` reads public Mach, `getloadavg`, `getifaddrs`, volume and
thermal APIs; one main-actor `SystemMetricsStore` owns the visible bars and
a two-second timer, samples off the main thread and discards a result whose
generation is stale. A window's bar is a sibling of the split tree, so
toggling it rebuilds no session, and nothing is collected for an SSH host.

`ThemeEditorModel` edits a draft copied from the active theme, validates
names and hex colours and detects a concurrent change; Save writes through
`ConfigurationStore`, Cancel drops the draft. The cursor preference supplies
block, bar or underline and blinking; an explicit DECSCUSR style wins until
reset. Once a blinking cursor is idle, `PaneFocus` hands it to a Core
Animation opacity animation through the `CursorHandoffMailbox`, so blinking
draws no Metal frame every half second; new output or input takes it back
before the next frame, and it does not blink in a hidden pane or a viewport
scrolled into history.

The input-source badge reads macOS input-source metadata, never typed text.
By default it sits in a fixed toolbar slot beside a window-owned spacer;
turning it off, or placing it at the prompt's right edge, removes both. The
prompt placement keeps clear of the live command without touching the grid
or sending a byte. A private IME mode that cannot be identified gets
neutral styling.

### 7.11 History in arenas, rows shifted rather than rebuilt

History rows live in 256-row arenas. The newest stay mutable; sealed cold
arenas are compressed off the terminal lock and installed only if their
identity and generation still match. Snapshot readers share the immutable
storage, with bounded decoded caches for search, reflow and copy. The
history line cap still drops the oldest rows; compression is in memory,
not on disk (`PERFORMANCE.md` §5.15).

On a width change, `Grid.ReflowDocument` can retain the original packed
rows when their line boundaries and widths still fit. It resets the
query cache and remaps the screen. When rows must wrap, the pass packs
completed rows incrementally while keeping the current logical line
and the unresolved screen tail. Each wrapped row records the meaningful
text boundary so that typed spaces survive compression and padding for
a wide character stays out of search and copy. See
[the resize measurements](PERFORMANCE.md#533-terminal-v2-measurements).

The renderer's instances are 24-byte quads with integer atlas rectangles
and a rectangle table uploaded only when it changes. For large glyph
buffers, each Metal slot tracks its own pending range across frames.
Stable one- or two-row edits update only that range. Moving rows or
changing their glyph counts invalidates every slot. A scroll journal
shifts the retained rows for region and history scrolling and for inserted
or deleted lines; a missing or incompatible journal falls back to
rebuilding rows. Renderer mutation, encoding and submission run on the main
thread, paced by the pane's display link. A full-screen window with one
pane presents by copy and drops its canvas corner mask; windowed and split
panes keep the ordinary Metal 4 path, and an overlay can still make the
window server composite a frame (`PERFORMANCE.md` §5.17).

---

## 8. What "Done" Looks Like

The honest success criterion is **not** feature parity with Ghostty or
iTerm2. Those have years of work and thousands of bug reports behind
them, and the gap is long-tail volume that cannot be designed away.

The criterion is: **for this repository's own workload — zsh, tmux,
Neovim, git, SSH, Python/Node REPLs, dev servers, and high-volume
training logs — a full day of use produces no reason to switch back.**

That is a finite, reachable target. Section 3 of `CONFORMANCE.md` states
it as a checklist.

### Native controls and scheduling

A weak target connects each view to its display link. Split transitions
defer PTY resizing until the final layout. Deadlines settle hidden
transitions. Tab and pane drags use AppKit dragging sessions. Search
fields let the field editor finish composition before dispatching
commands.

The Android stream reads rotation and the folded region from ImageFormat.
Pixels have already been rotated. The skin follows the panel while input
uses the inverse transform and adds the active region offset. Network
framework handles loopback transport. HTTP/2 framing, authentication
and protobuf messages stay in the emulator client.

The SFTP listing owns its table, row selection, hover target and file
promises. The transfer queue retains one Foundation Progress per job
attempt. Remote snapshot reads use file coordination. Workspace saves
schedule local bookmark updates separately so directory probes hold
neither the library lock nor the save queue.
