# Features and limitations

[Documentation index](README.md) · [Project overview](../README.md)

This reference describes the development tree. See [Unreleased](../CHANGELOG.md#unreleased) for
changes since the last published release.
Configuration keys and defaults are maintained in [Configuration](CONFIGURATION.md);
the [user guide](USER-GUIDE.md) says where each feature lives and how to use it.

## Terminal and text

- Keyboard copy mode supports character, word, line and rectangular
  selection, plus jumps between completed command outputs. Recent
  arguments go into a draft for review.
- Import selected iTerm2 and Ghostty settings with a preview and one
  in-memory undo. Configure each Option key and two-stroke shortcuts.
  Font diagnostics show fallback and missing glyphs. Cross-cell
  programming ligatures remain unsupported.
- A Swift VT parser with true colour, alternate screens, scrollback, query
  responses, synchronized output and bracketed paste.
- Unicode text, East Asian widths, combining marks and emoji, with Core Text
  font fallback. AppKit IME composition is drawn outside the terminal grid.
- Metal 4 rendering — one render pass per frame — with a glyph atlas, instanced quads and line damage tracking. Needs a GPU with Metal 4: every Apple silicon Mac; not a virtual machine's paravirtual GPU.
- OSC 8 hyperlinks, focus reporting and the Kitty keyboard protocol.

## Speed and efficiency

- V2 reuses packed history when rows still fit and compresses finished
  rows as they wrap. Widening 100,000 lines from 120 to 140 columns took
  the benchmark process from 277.0 to 10.7 MiB of physical footprint
  five seconds after compression. Narrowing to 80 columns went from
  169.6 to 14.8 MiB. These are medians of four runs per build.
  [Performance §5.33](PERFORMANCE.md#533-terminal-v2-measurements) separates
  resize, search, text processing, PTY echo and frame CPU costs.
  [Large-pane tests](PERFORMANCE.md#534-large-pane-updates-and-pty-throughput)
  found smaller uploads on single-row edits, with mixed results on full
  redraws, small panes and scrolling. These tests did not time the display.
- Short keys can reach an idle PTY in one nonblocking write. The ordered
  queue handles any remaining bytes. A reader paused for resize sleeps
  until signalled.
- Scroll regions, history scrolling and inserted or deleted lines shift the
  rendered rows instead of rebuilding them; scrolling allocates no screen rows.
- Cold scrollback compressed in memory as it arrives: 100,000 lines of 120
  columns added about 11 MiB of resident memory in the measured workload.
  Search, reflow and copy read history in place; other text and workloads
  can compress differently. After heavy output the process holds more than
  the history: three 64 MiB floods (ASCII, CJK, dense colour codes) left a
  full 100,000-line pane about 40 MB above a fresh one in the core, of which
  the history itself was 3 to 10 MB, the rest memory the allocator keeps
  after it is freed ([Performance](PERFORMANCE.md#527-what-a-panes-memory-is-made-of-after-heavy-output-526-2026-11-12)).
- Typing and scrolling request the panel's full refresh rate, up to
  120 Hz on ProMotion. A quiet, unfocused split requests at most 30 Hz.
  Thermal limits still apply. The display determines the delivered rate.
- An idle blinking cursor is animated by Core Animation; an idle shell causes
  no periodic wakeups; a hidden pane's reader runs at background priority
  after two seconds; an occluded window, or a tab behind another, does not
  draw, even under steady output, and draws what it missed when shown.
- Glyph atlases and GPU instance buffers sized to what is on screen: a
  24-byte quad, atlases that grow on demand. Large panes can reuse
  unchanged glyphs in the GPU buffer when a local edit keeps row
  lengths stable.
- iTerm2 `imgcat` inline PNG and animated GIF's first frame (OSC 1337),
  including multipart transmission, cell/pixel/percent/auto sizing and aspect
  preservation. The same sandboxed decoder, placement table, erase/scroll
  semantics and image budgets as kitty graphics; downloads are refused.
- iTerm2 cwd/host reports, marks, clear history, cursor shape, background Dock
  attention, numeric cell-size reports and permission-gated clipboard copy;
  VS Code OSC 633 command boundaries/cwd and ConEmu OSC 9;12 prompt marks.
- Kitty OSC 21 colours, OSC 22 mouse shapes with a bounded per-screen stack,
  and OSC 5522 text clipboard writes under the OSC 52 permission and size cap.
  See [the OSC verdict table](CONFORMANCE.md#osc-verdict-table) for deliberate
  limitations, accepted no-ops and refusals.
- Kitty graphics with direct RGB, RGBA and PNG transmission and placement,
  zlib-compressed or not (`o=z`, what `kitten icat` sends for an image it
  scales to fit). Erasing
  the main screen (`clear`, ⌃L, Clear Screen) removes the images on it; erasing the
  scrollback (`clear`'s `ED 3`, Clear History) removes the ones in history — as
  kitty does. An image wholly inside a scroll region moves with it and is
  cropped at its margins; one straddling a margin stays put, as kitty's page
  rule says. Up to 8192 pixels a side and 16 million pixels an image.

Protocol coverage and dated verification results are in [Conformance](CONFORMANCE.md).
Rendering measurements and their conditions are in [Performance](PERFORMANCE.md).

## Windows and navigation

- Quick Jump (⇧⌘J) finds active panes, agent state, failed commands, saved
  layouts, recent folders and Git worktrees. Worktree discovery uses
  local metadata and runs no Git commands.
- An optional global shortcut recalls the last eligible regular terminal
  window. Press it again there to return to the previous app.
- Private windows (⇧⌘N) keep tabs and splits out of restoration, shared
  searches, recent hosts and automatic copying. Shell scripts, remote
  services and deliberate exports can still retain data.

- [Workspaces](USER-GUIDE.md#workspaces) save named window layouts locally.
  Review tab names, pane arrangements, start folders and initial focus.
  Switch to a running project with ⌥⌘P, alternate between open ones with
  ⌥⌘B, or search by name or folder from ⇧⌘P. Open a closed layout to
  start fresh shells. Unavailable folders, SSH connections and presets
  wait for an explicit choice in their own panes.
- [Reuse a saved layout](USER-GUIDE.md#reuse-a-layout-in-another-folder)
  in a different folder or existing Git worktree. Review path changes
  before opening a temporary window, saving a new workspace or relocating
  start folders after a move.
- Drag tabs between projects or merge windows while keeping their tasks
  running. Open workspaces auto-save live changes (tabs, splits, window
  size, divider positions, tab titles, selection, focus and confirmed
  local directories). Manage layouts in **Settings ▸ Workspaces** or
  clear them in **Privacy & Security ▸ Local Data**. If the last save
  fails or times out, you can cancel quitting.
- Split panes, pane zoom, font zoom and restoration of window arrangements
  and working directories. Reopening a closed pane restores its arrangement,
  not the terminated process.
- Opening a workspace checks every tab against the current display first. A
  missing folder, remote slot or custom preset waits in its own pane for
  Retry, a folder, Connect, a preset or a local terminal. Those choices do
  not rewrite the saved layout. A layout that cannot fit is refused before
  any shell starts.
- Moving and swapping a running pane within its tab, and moving it to a new or
  existing tab of the same window, from the keyboard, the Shell menu and the
  command palette. Dragging a pane's header does the same, with a
  preview of where it lands, including onto another tab; not to another window.
- A pane header (name, split, zoom and close) only while a tab holds more
  than one pane; a lone pane gives that row to the terminal, since its tab
  already names it.
- Tabs that show the same title carry their position number before it, the
  number ⌘1–⌘8 select them by; ⌘9 selects the last tab, so a number of 9 or
  more has no shortcut of its own.
- Optional, off by default: equal pane sizes that keep dividers you placed,
  focus that follows the mouse, and a split along the pane's longer side.
- On macOS 27 or newer, a single pane in full screen can present directly
  to the display. A split or an AppKit overlay brings the compositor back.
  macOS 26 uses the [compatibility path](USER-GUIDE.md#speed-and-battery).
- Scrollback search with case-sensitive and regular-expression modes, in a
  find bar that narrows with a split pane and moves to the bottom while the
  cursor or the current match is under it; text selection, copy and export. Clear Screen, Clear History and Reset Terminal
  are separate commands with different effects. At a ready integrated prompt,
  Clear Screen keeps the complete editor display and input cursor at the top
  without sending input to the shell. Alternate-screen programs and editors
  whose prompt has scrolled into history are left intact.
- A command palette (⇧⌘P), configurable shortcuts, themes and a native
  Settings window — a sidebar of ten categories, System Settings style —
  backed by `~/.config/corta/config`. Search by configuration key, shortcut
  name or label in English or Simplified Chinese. Choose a match to reveal
  the control or filter the shortcut list. In General, choose a separate app
  language or follow macOS. Quit and reopen Corta to switch languages.
- Rounded glass surfaces for the command palette, connection form, command
  history, directory candidates and centered stopped/failed pane panels.
  Only the host list scrolls in Connect to Host. About and Command History
  open centered over the invoking window, within its display's usable bounds.
- Working-directory commands (reveal, copy, `cd` to the parent or project
  root, open a pane there), shell/directory/environment presets, and local
  `path:line:column` references that can open in an editor.

## Simulators

- [Open the sidebar](USER-GUIDE.md#simulators) to choose or create a local iOS
  simulator or Android emulator. Android image labels include the API level,
  architecture and variant. The full name is available on hover and to
  assistive technology.
- Filter installed apps by name or identifier. Refresh Apps updates this list
  separately from device discovery. Check the app name, identifier
  and target device before confirming uninstall. App data is removed too.
- Use Inspector to change appearance, text size or a simulated location.
  Check the result on the device and retry a failed change if needed.
- [Simulator settings](CONFIGURATION.md#simulator-testing) cover display options,
  recordings and optional local CLI access. The sidebar works with the CLI off.

## Coding-agent state and generic program notifications

- Add a terminal selection or a completed command’s output to the compose
  draft of an agent running in the same window, including another tab. The
  source can be an SSH pane. Preview the text and choose the destination.
  **Body only** removes the generated source header. Paths and commands
  in the text remain visible. Return appends to the draft, ⌘Return pastes
  into the agent’s input and the agent handles submission.

- Task state was developed against Claude Code. Development and real
  acceptance used Claude Code 2.1.310; other versions need independent
  verification. Its OSC 7501 reports distinguish working, waiting, done, idle
  and failure on tabs, the Dock and the Agents list, which leads with the panes
  waiting for you.
- Agent entries include the workspace when bound, the tab and the pane.
  Each jump targets the original pane even when project names change.
- The Agents list shows how long each verified agent has waited in the Window
  menu and command palette. Select a waiting agent in the palette to preview
  the latest visible screen text before focusing its pane.
- Codex 0.166.0 sends OSC 7501 by itself, with no hook, and Corta's general
  parser shows its idle, working, done and permission-waiting states on the tab
  (checked 2026-11-05). Corta has no Codex-specific state handling; Codex
  appears only in the built-in process-name and icon lists. Its permission wait
  shows in the Agents list (checked 2026-11-06). The Dock and notifications have
  not been checked against Codex, nor have other Codex versions.
- Generic OSC 9/777/99 notifications and OSC 9;4 progress are available to
  any program. They do not establish completion or permission state.
  Claude's own message channels require explicit selection in Claude's
  settings; Corta's default identity does not enable Claude's OSC 9;4 progress. OSC 21337 is
  generic metadata; Claude 2.1.310 leaves its sender disabled.
- Other coding CLIs have no dedicated task-state adapter, and a CLI that does
  not send OSC 7501 has no reported task state. A recognised
  foreground process can be listed as State unknown; process detection
  does not mean its turns, failures or permission requests are integrated.
  Corta does not install hooks or tool configuration automatically.

See the [user guide](USER-GUIDE.md#coding-agent-state-and-program-notifications)
and [verification limits](CONFORMANCE.md#cli-signal-compatibility).

## Shell and remote work

- Find in Workspace searches the current window or all active non-private
  windows, with host, program and directory filters. Limit results to
  failed or last command output. Matching lines link to their original positions,
  including text that wraps across rows.
- Mark staging and production aliases. Production and unverified remote sessions require paste confirmation when a production rule exists.
  See [which actions get a production warning](USER-GUIDE.md#mark-a-production-or-staging-server).
- Inspect errors from a failed command, group diagnostics, jump to a file or add a reviewed excerpt to a local agent draft.
- Recent Failures lists the newest reported errors across live panes
  and jumps to the matching command. Interrupted commands and missing
  exit statuses are counted separately. Details explains coverage, and the
  footer links to Shell Integration when history is missing from an empty list.
  Waiting agents retain their own order and shortcut.
- OSC 133 shell integration: prompt marks (an empty Return draws none),
  command history, command-output
  copy/export, navigation between commands and long-task notifications.
  When available, the notification includes the foreground program name
  without its arguments.
  Standard local zsh sessions load the bundled hooks automatically with
  `directory-completion = true` or `history-suggestions = true`. For explicit startup-file installation in
  zsh, bash or fish, use **Settings ▸ Terminal ▸ Shell Integration**.
- Built-in directory suggestions for standard local zsh sessions, with
  faint alternatives and inline previews, Left/Right selection and Tab
  acceptance, including consecutive subdirectory levels. Up/Down keep command history navigation; Shift+Tab passes
  through. Disable the optional feature in Settings or with
  `directory-completion = false` ([usage](USER-GUIDE.md#directory-suggestions-zsh)).
  Local hooks load without changing the user's startup files.
- Built-in local zsh history suggestions: the most recent prefix match
  appears as a faint suffix. Right/End accepts without executing, Esc
  dismisses, and Tab and history navigation keep native bindings. No
  history-file reads or startup-file edits; zsh-autosuggestions takes
  precedence. Disable with `history-suggestions = false`
  ([usage](USER-GUIDE.md#history-suggestions-zsh)).
- Optional command-status rules in the prompt margin, with textual tooltips
  and gray interrupted marks for exit status 130.
- Remote context reported by shell integration, a host indicator, a reconnect
  action, and a confirmed Kill and Reconnect for a connection that hangs instead
  of ending. SSH connections use system OpenSSH, including its configuration,
  agent and `ProxyJump`; Corta does not provide its own SSH implementation.
- One connect sheet for a terminal (SSH) and for files (SFTP), behind one
  toolbar button. SSH connects in the focused terminal pane of the window
  that opened the sheet, replacing its session and clearing its previous
  output. Select **Connect in a new window** for a separate
  window; without an available terminal window, a new window opens.
  Host, user, port and private-key fields are each passed
  to OpenSSH as its own argument; empty ones fall to `~/.ssh/config`. It
  suggests recent connections, with the fields they used and when, and the
  `Host` names in `~/.ssh/config` (read, never executed), leaving out hosts
  that only take git. A terminal connection is remembered once established —
  ssh has a terminal on the server — not when Connect is pressed. From a
  remote pane it offers that host's files first. A pane opened from it names
  that destination in its title until the remote shell reports its own.
- A session that ends, a connection that drops and a pane that fails show
  one panel over the dimmed, still-readable output (selectable once the
  session has ended): what ended, how, the
  raw reason under Details, and Reconnect, New Session or Try Again — which
  start at the pane's size and font size.
- Remote Projects links a saved workspace to a manually chosen SSH
  destination and remote folder. Open the folder via SFTP or start an
  interactive SSH session after reviewing the destination. An offline
  review distinguishes local changes, skipped uploads, conflicts,
  activity and copies with no reliable baseline.
- An SFTP browser for listing, transferring, renaming and deleting remote files
  and directories, with managed local copies for editing: Back and Forward, a
  breadcrumb path, sortable columns, hidden files on request, a row menu, drag
  and drop to upload (the listing or folder row outlined, naming the
  destination) and to Finder, and transfers in a toolbar popover with
  speed and time left. Filter names with ⌘F across the loaded directory.
  Selection stays on the current page. Folder transfers count transferred,
  existing and skipped files separately and show sample reasons for skips.
  The first connection to a host in a run requires
  confirmation; a remote report alone cannot open it. Passwords, key
  passphrases, one-time codes and new host keys are asked in a dialog
  through OpenSSH's `SSH_ASKPASS` and never saved; cancelling a password
  ends the connection attempt, cancelling a key's passphrase skips the key. A failed connection says why in a sentence,
  ssh's diagnostics under Details.
- Temporary copies of files dropped from other apps, removed with their pane or at
  quit, and at the next launch after a crash, with their size and Clean Now in
  Settings ▸ Privacy & Security ▸ Local Data. Files dropped from Finder are used
  where they are. Local Data also lists remote edits awaiting review and
  previews unused copies that still match the last transfer. Cleaning these
  copies leaves the server untouched.
- Automatic selection copies stay on this Mac by default with
  `copy-on-select-local-only = true`. Manual Copy and OSC 52 writes are
  independent.
- Agent drafts preview likely credentials and home paths with masking
  enabled. Review the preview for missed secrets before confirming.
- The optional simulator CLI starts with discovery. Screen access, input,
  installation and shutdown require revocable per-pane grants that expire
  after 15 minutes. Installation also requires control.
- Optional OSC 52 clipboard writes, disabled by default. Clipboard reads from
  terminal output are not implemented.

See [Security](SECURITY.md) for the boundaries between terminal output, local
files, remote connections and child-process input.

## Mobile simulators

- The [sidebar](USER-GUIDE.md#mobile-simulators) supports local iPhone
  and iPad simulators and Android AVDs, touch and keyboard input, package
  installation, launch, PNG capture and MP4 recording.
- Duo has a native Device frame option on compatible Xcode installations,
  Fold and Unfold controls, and a screen-only fallback. Android uses
  matching local SDK artwork or an offline frame. AVDs with a hinge
  expose posture and angle controls. Physical rotation leaves the
  Android rotation lock alone.
- Option-drag sends two mirrored Android contacts. Right-click and wheel
  input use the emulator controller on AVDs that expose those devices.
  Pinch to zoom and scroll to pan. The Metal preview and Android stream
  follow the zoomed size, capped at the active panel's native detail.
- [`corta sim`](CONFIGURATION.md#simulator-testing) is opt-in. A script
  can fold and unfold compatible devices, wait for UI elements,
  assert text or identifiers and export evidence.
  OCR can match text when accessibility is unavailable. Identifiers
  require native inspection. A recording stays on its starting panel.
  [Troubleshooting](TROUBLESHOOTING.md#mobile-simulators) covers interrupted
  Duo previews, new bounds after rotation and retrying an export.
- [Low memory](PERFORMANCE.md#android-emulator-measurements) preserves
  the Android display settings and requests 2 GiB of guest RAM on boot.
  Use Standard when testing memory-sensitive behaviour.

## macOS integration

- Open a folder in a new window: Finder's **New Corta Window Here** service,
  `open -a Corta <folder>`, or a folder dropped on the Dock icon. The folder
  is the shell's working directory and nothing else; a file, a missing or an
  unreadable path opens nothing and Corta says why.
- Secure Keyboard Entry under **Shell**, with an indicator of engaged state.
- **Edit ▸ Compose Text…** (⇧⌘E): a native text field over the focused pane
  for writing a prompt with the system's input methods, undo, spelling and
  dictation. ⌘Return sends it to that pane as a paste — sanitised, bracketed
  when asked for, subject to the paste warning — without pressing Return; the
  unsent draft stays in memory with the pane. If the paste cannot be queued,
  reopen **Compose Text…** to recover it. **Append Unsent Text** keeps a
  newer draft intact and adds the earlier text after it on request.
  A program may collapse a long paste (Claude Code shows
  `[Pasted text #1 +N lines]`), and its own `@` and `/` completions do not run
  inside the field.
- Persistent input-source status (`A`, `中`, `あ`, `한` and other language codes)
  in an independent upper-right toolbar group. Automatic display follows enabled
  non-Latin keyboard layouts and IMEs; Latin-only setups hide it. Settings also
  offer prompt-right placement with long-command avoidance, custom colors and
  always/off modes. The toolbar badge stays while a program runs — Claude Code,
  an editor on the alternate screen; shell integration hides only the
  prompt-placed badge during execution. Private IME modes that macOS does not expose use neutral styling.
- Sparkle updates through **Corta ▸ Check for Updates…**, plus an optional
  daily background check.

## Appearance and system status

- A bottom status bar, off by default, with individually selectable local CPU,
  load, memory, network rates, home-volume free space and four thermal levels.
  Click for host, macOS version, chip, core count and total memory. Windows
  share one sampler; hidden bars stop polling. SSH panes still show local data.
- A graphical theme editor in Themes settings, with separate light/dark
  previews, color pickers and HEX fields, save/cancel and source-color reset.
  It saves through the existing configuration file; manual editing remains
  supported. Built-ins are copied, while custom themes can be edited.
- View → Local host details and Appearance settings expose host configuration
  even with the bar disabled. View → Theme editor opens color editing directly.
- System Monospaced is the default font; Settings ▸ Appearance also lists
  every installed monospaced family whose four faces keep one width (D12),
  grouped as Apple's or the user's and labelled when it carries CJK,
  in Light, Regular or Medium, at 10–24 pt (13 by default) and a line
  spacing of 1.0–1.4 (1.18). A CJK font of the user's choice can lead the
  fallback (`font-family-cjk`), monospaced or not; otherwise CJK fallback
  follows the system language
  (PingFang SC / TC, Hiragino Sans, Apple SD Gothic Neo; kana and Hangul
  always their own face), wide fallback glyphs are centred in their cells,
  emoji can draw monochrome where a text face has the glyph, fallback can
  be switched off, and East Asian Ambiguous characters can be two cells,
  with configurable size and fixed fallback for missing characters. A
  configured family that is missing or uneven draws as System Monospaced,
  and the Font Status row says why.
- Cursor shapes are block, bar and underline, with independent blinking; the
  default is a nonblinking block. Programs retain temporary DECSCUSR control.

## How Corta compares

All three offer native macOS interfaces and GPU rendering. Corta combines
a Swift terminal core, one shared configuration for text and GUI editing,
and an integrated SSH, SFTP and remote-editing workflow. Here is how their
implementation and integration choices compare.

| | Corta | iTerm2 | Ghostty |
| :--- | :--- | :--- | :--- |
| Main implementation | Swift | Objective-C and Swift | Zig core; Swift on macOS, GTK on Linux |
| App platforms | macOS | macOS | macOS and Linux |
| Native UI | AppKit with SwiftUI panels and settings | Native macOS app | AppKit and SwiftUI on macOS, GTK4 on Linux |
| Rendering | Metal 4, with Core Text shaping and font fallback | Metal GPU renderer, configurable | Metal on macOS; OpenGL on Linux |
| Settings | One text file, native Settings and selective iTerm2/Ghostty import | Settings UI, profiles and dynamic profiles | Text configuration with support for multiple files |
| Integration examples | Worktree navigation, command diagnostics, OpenSSH, SFTP and managed remote editing | tmux control-mode integration, Python API and triggers | macOS Shortcuts, AppleScript and embeddable `libghostty` libraries |

**Feature references checked 2026-12-26.** For the separately dated
three-way performance measurements see [Performance §5.5](PERFORMANCE.md#55-cross-terminal-comparison).
The competitor rows were checked against the official
[iTerm2 repository](https://github.com/gnachman/iTerm2),
[settings documentation](https://iterm2.com/documentation-preferences-general.html),
[dynamic profiles](https://iterm2.com/documentation-dynamic-profiles.html),
[dedicated hotkey windows](https://iterm2.com/documentation-hotkey.html),
[triggers](https://iterm2.com/documentation-triggers.html),
[GPU rendering FAQ](https://iterm2.com/faq.html),
[tmux integration](https://iterm2.com/documentation-tmux-integration.html),
[Python API](https://iterm2.com/python-api/) and
[features](https://iterm2.com/features.html), and the official
[Ghostty repository](https://github.com/ghostty-org/ghostty),
[platform architecture](https://ghostty.org/docs/about),
[features](https://ghostty.org/docs/features),
[keybindings](https://ghostty.org/docs/config/keybind),
[configuration](https://ghostty.org/docs/config) and
[AppleScript guide](https://ghostty.org/docs/features/applescript).

Importing settings preserves selected preferences. Dynamic profiles,
triggers and advanced font features still depend on the source terminal.
Corta's global shortcut recalls an existing window. iTerm2 also offers
dedicated hotkey windows.

For native `tmux -CC` integration or a Python scripting API, consider
[iTerm2](https://iterm2.com/documentation-tmux-integration.html). For a
terminal app that also runs on Linux, consider
[Ghostty](https://ghostty.org/docs/features); its macOS app also offers
[AppleScript automation](https://ghostty.org/docs/features/applescript)
from 1.3.0. Corta's macOS-only scope and exclusion of tmux control mode,
built-in AI and a scripting engine are
[settled decisions](DECISIONS.md). Ordinary tmux sessions run inside
Corta as terminal programs.

## Known limits

- **VT conformance is incomplete.** The 2026-10-07 esctest2 run recorded
  131 passed, 334 known bugs and 102 failed out of 567. The historical 82.0%
  figure combines passes and known bugs; it is not a pass rate.
  [Raw results](https://github.com/noah-qin/Corta/blob/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs/esctest/2026-10-07-results.txt) retain the failing names.
- **V2 display latency still needs an interactive measurement.** The
  V2 PTY test stops at the grid. In an earlier test, full screen with one pane
  measured 49.1–50.8 ms p50 and 82.9–84.2 ms p99 for a person typing
  on one M5 MacBook Air with a 60 Hz panel (2026-10-13). Windowed panes
  use the compositor; the full-screen improvement is a measured comparison
  on that setup, not a guaranteed difference on every Mac.
  See [Performance](PERFORMANCE.md) §5.17 for the method and hardware.
- **Bundled shell integration covers zsh, bash and fish.** Other shells need
  their own OSC 133 hooks for command boundaries; without them notifications
  use a heuristic.
- **VoiceOver output announcements need shell integration.** A command's
  output is announced when its OSC 133 mark says it finished. Without those
  marks Corta cannot tell prompt echo from program output, so nothing is
  announced in a shell with no integration.
- **Emoji presentation sequences take two columns.** Standardized text-default
  characters with VS16 (⚠️, ✍️, 🖼️) occupy a wide pair, including at a
  line boundary. Programs must count the full sequence, not each scalar.
- **Kitty graphics support direct transmission only.** File-based transmission
  is rejected by design. Animation and Unicode-placeholder placement are absent.
- **Prompt marks are not nested.** Inside `ssh` to a host whose shell marks
  its own prompts (OSC 133), the remote commands are recorded as commands of
  their own, the `ssh` command itself is never recorded as finished, and its
  exit status marks the last remote prompt.
- **Remote editing uses managed local copies**, not general directory sync.
  Preserve any local edits before removing Corta's application data.
- **Input and accessibility reports remain open.** A Settings shortcut failure
  has not been reproduced; VoiceOver selection reading needs a follow-up listening
  pass. See [Conformance](CONFORMANCE.md) and [the changelog](../CHANGELOG.md).

Built-in multiplexing, cross-platform support, tmux control mode, built-in AI,
RTL text and terminal title queries are outside the current scope. The rationale
is maintained in [Design](DESIGN.md#6-non-goals) and [Decisions](DECISIONS.md).

Remote-edit uploads check the remote content as well as size and modification
time. Each upload sends the version approved in the prompt. If the local copy
changes after that prompt, Corta asks for a new decision; further saves during
an upload remain pending edits. Once connected, a remote-edit operation that
runs past 120 seconds is stopped and its upload offered again. Managed copies remain on disk with private
file modes. Restored sessions retain arrangement and directory metadata,
with `restore-windows = true` by default, and start fresh processes without
restoring terminal text. A pane the connect sheet opened over SSH restores as
an ended connection with Reconnect and New Session if
`restore-ssh-destinations` is on. With it off, a local shell opens.
Corta never connects on launch; a hand-typed `ssh` restores as a local shell with a note
that the pane was remote, because a reported host cannot be trusted for a
reconnection. An ordinary restored pane opened from a configured preset still runs
that preset. A pending workspace action stays pending.
See [data-at-rest policy](SECURITY.md#5-data-at-rest).
