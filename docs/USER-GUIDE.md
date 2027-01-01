# User guide

[Documentation index](README.md) · [Project overview](../README.md)

🇺🇸 [English](USER-GUIDE.md) · 🇨🇳 [简体中文](i18n/zh-CN/USER-GUIDE.md) · 🇭🇰 [繁體中文](i18n/zh-Hant/USER-GUIDE.md) · 🇯🇵 [日本語](i18n/ja/USER-GUIDE.md) · 🇰🇷 [한국어](i18n/ko/USER-GUIDE.md) · 🇩🇪 [Deutsch](i18n/de/USER-GUIDE.md) · 🇫🇷 [Français](i18n/fr/USER-GUIDE.md) · 🇪🇸 [Español](i18n/es/USER-GUIDE.md) · 🇧🇷 [Português](i18n/pt-BR/USER-GUIDE.md)

Everything Corta does, and how to reach it. Each section says where the
feature lives — a menu, a shortcut, a setting — and links to the reference
that holds the details. Shortcuts are the defaults, and all but Find Next
and Find Previous can be changed ([Keyboard shortcuts](#keyboard-shortcuts)).

- [Install and update](#install-and-update)
- [Coming from another terminal](#coming-from-another-terminal)
- [Windows, tabs and panes](#windows-tabs-and-panes)
  - [Quick Jump and Git worktrees](#quick-jump-and-git-worktrees)
- [Workspaces](#workspaces)
- [Mobile simulators](#mobile-simulators)
- [Text, fonts and themes](#text-fonts-and-themes)
- [Private sessions and sharing](#private-sessions-and-sharing)
- [Personalizing the terminal](#personalizing-the-terminal)
- [When a session ends](#when-a-session-ends)
- [Scrollback, search and selection](#scrollback-search-and-selection)
  - [Inspect a failed command](#inspect-a-failed-command)
  - [Keyboard copy mode](#keyboard-copy-mode)
  - [Reuse a recent argument](#reuse-a-recent-argument)
- [Links and file references](#links-and-file-references)
- [Shell integration](#shell-integration)
- [The working directory](#the-working-directory)
- [Directory suggestions (zsh)](#directory-suggestions-zsh)
- [History suggestions (zsh)](#history-suggestions-zsh)
- [Remote work: SSH and SFTP](#remote-work-ssh-and-sftp)
  - [Mark a production or staging server](#mark-a-production-or-staging-server)
- [Images in the terminal](#images-in-the-terminal)
- [Create a device and find apps](#simulators)
- [The command palette](#the-command-palette)
- [macOS integration](#macos-integration)
- [Speed and battery](#speed-and-battery)
- [Settings and the config file](#settings-and-the-config-file)
- [Keyboard shortcuts](#keyboard-shortcuts)
- [When something goes wrong](#when-something-goes-wrong)
- [Coding-agent state and program notifications](#coding-agent-state-and-program-notifications)
- [Programs using OSC extensions](#programs-using-osc-extensions)

## Install and update

Before trying V2, quit Corta and back up `~/.config/corta/config` and `~/Library/Application Support/Corta/`, including unuploaded edits. Explicit bindings take precedence over new defaults. An existing `copy-on-select-local-only = false` is preserved.

To [restore the v1.9.2 window layout](#restore-a-v192-layout), keep both state files.
Deleting application data during uninstall removes the recovery copy too.

Corta needs **macOS 26.0 or later**, **Apple silicon** and a **Metal 4-capable
GPU**. A virtual machine with a paravirtual GPU cannot render the terminal.
Download the `.dmg` and its `.sha256` file from
[GitHub Releases](https://github.com/noah-qin/Corta/releases/latest), keep
both in the same folder, and check the checksum there before opening the
image (replace `x.y.z` with the downloaded version):

```sh
shasum -a 256 -c Corta-x.y.z.dmg.sha256
open Corta-x.y.z.dmg
```

Drag Corta into Applications, then eject the image. Releases since 1.1.9
are disk images; 1.1.8 and earlier keep their original ZIPs.

Official releases are Developer ID-signed and notarised. If macOS rejects
a download, follow [Troubleshooting](TROUBLESHOOTING.md#installing). Launched from anywhere else, Corta offers to
move itself into `/Applications` (`suggest-applications-folder`).

**Updates.** **Corta ▸ Check for Updates…** checks now; a background check
runs once a day unless `update-auto-check = false`. An update is only
installed when you say so.

## Coming from another terminal

Choose **Corta ▸ Import Terminal Settings…** or use **Settings ▸ General
▸ Configuration File**. Select an iTerm2 profile,
palette or preferences file, or a Ghostty config. Review the proposed
changes, conflicts and skipped items. Only the settings you confirm are
written to `~/.config/corta/config`. Corta never runs commands from the
source file. Choose **Corta ▸ Undo Terminal Settings Import** or find it in
the command palette (⇧⌘P) before editing the configuration or quitting Corta.
The [importer](CONFIGURATION.md#importing-terminal-settings) keeps one
in-memory backup. Files can be up to 1 MiB. For an iTerm2 file with
multiple profiles, choose one. Review fonts, colours, cursor, clipboard
behaviour and supported shortcuts. Commands, includes and environment
variables are skipped.

You can also edit the same file by hand. The table below maps common
habits to Corta settings. See [Configuration](CONFIGURATION.md) for values
and when changes take effect.

| If you relied on… | In Corta |
| :--- | :--- |
| ⌥ as Meta / Alt (iTerm2's *Left Option key: Esc+*, Ghostty's `macos-option-as-alt`) | `option-as-meta = true`. Off by default, so ⌥ types `é`, `ø` and `–` as macOS does. |
| Copy on select | `copy-on-select` and `copy-on-select-local-only` default to **on**. Private windows require a manual copy. |
| Programs copying to the clipboard over `ssh` or from `tmux` (OSC 52) | `allow-clipboard-write = true`. Off by default; reading the clipboard is not possible under any setting. |
| Being asked before closing a busy window | `confirm-close`, on by default. |
| Windows reopening where you left them | `restore-windows`, on by default. Layouts, tabs and working directories come back; processes and terminal text do not. A pane that was on a connect-sheet SSH session comes back as an ended connection with Reconnect and New Session, not a new connection. |
| Your own colour scheme | A theme defined in the file (`theme.<name>.*`), or **View ▸ Theme editor…**. [Creating and editing themes](#creating-and-editing-themes). |
| Your own key bindings | `bind.<command> = <shortcut>`. The command names are in [Keyboard shortcuts](#keyboard-shortcuts). |
| A font of your choice | **Settings ▸ Appearance ▸ Font**, or `font-family`. Only monospaced families Corta can lay out on its grid are offered. |
| Ligatures, transparency or per-profile settings | Not available; they are [not shipped](CONFIGURATION.md#6-what-is-deliberately-not-configurable), and each needs a decision first. Presets cover a shell, a directory and an environment ([Presets](CONFIGURATION.md#4a-presets)). |
| `tmux -CC` control mode | Not supported (D09). Ordinary `tmux` runs inside Corta as any program does. |

**Shell integration.** Standard local zsh sessions load Corta's hooks
without touching your startup files. If your `~/.zshrc`, `~/.bashrc` or
`config.fish` still sources another terminal's integration — iTerm2's,
WezTerm's, Visual Studio Code's — **Settings ▸ Terminal ▸ Shell Integration**
says it may conflict; the two can both emit prompt marks. See
[Shell integration](#shell-integration).

**`TERM`.** Corta announces `xterm-256color` (D08). A remote host that
already works with iTerm2 or Terminal.app needs nothing new; one set up for
`xterm-ghostty` or `xterm-kitty` gets the common value instead.

Behaviour that differs in smaller ways — copying, closing, remote badges — is collected in
[Troubleshooting → Behaviour that differs](TROUBLESHOOTING.md#behaviour-that-differs-from-other-terminals).

## Windows, tabs and panes

To recall a terminal from another app, record a **Global terminal shortcut**
in **Settings ▸ Keyboard & Mouse**. Use ⌘ or ⌃ in the combination, or try
⌥Space (`recall-hotkey = alt+space`). It is off by default. Corta must be
running. It reuses the most recent eligible regular window, even if minimised.
It skips private windows and open sheets. If none qualifies, nothing opens.
Press again in that window to return to the original app while it is running.
See [Global terminal shortcut](CONFIGURATION.md#global-terminal-shortcut)
if the key is unavailable.

Tabs sit in the titlebar row, beside the window's close, minimise and zoom
buttons. Each shows the program its focused pane runs — a dark prompt tile for
a shell, the program's own colours otherwise — then its name and directory,
left-aligned. A program gets its icon once it takes the terminal — a REPL, an
editor, an agent, a connected `ssh`; a command that only runs and prints, such
as `java -version` or `git status`, keeps the prompt tile. A tab with split panes stacks the other panes' icons behind the
front one, turned away; clicking a pane brings its program to the front. Hover
a tab for its close button, drag it to reorder, double-click it to rename, and
right-click it for New Tab, Rename Tab…, Close Tab and Close Other Tabs. When
there are more tabs than fit, the row scrolls sideways — swipe on it, or turn
the mouse wheel over it — and follows the tab you select.

Tabs that show the same title — three shells in the same folder all read
`zsh ~` — carry their position before it: `1  zsh ~`, `2  zsh ~`. The number is
the tab's place in the row, the one ⌘1–⌘8 select it by, and it follows the
tabs as you reorder, open and close them; a tab whose title no other tab shows
has no number. ⌘9 always shows the last tab, so a tab numbered 9 or more has no
shortcut of its own. VoiceOver reads the number with the title ("zsh ~, tab 2").

A tab with one pane shows no pane header: the tab already names what runs, so
the row goes to the terminal. Split the pane and every pane in the tab gets a
header, with its name and its split, zoom and close buttons; close back to one
and the header goes again. A lone pane still splits with ⌘D and ⇧⌘D, from the
**Shell** menu or the command palette, and closes with ⌘W; to move it, drag
its tab.

![Tabs in the titlebar row with their program icons](brand/native-tab-icon.png)

| To… | Use |
| --- | --- |
| Open a window / a tab | ⌘N / ⌘T |
| Open a private window | ⇧⌘N |
| Quick Jump | ⇧⌘J |
| Previous / next tab | ⇧⌘[ / ⇧⌘], or ⇧⌃Tab / ⌃Tab |
| Show tab 1–8 / the last tab | ⌘1–⌘8 / ⌘9 |
| Rename the current tab | Double-click the tab title, or right-click ▸ Rename Tab… |
| Split the pane to the right / downwards | ⌘D / ⇧⌘D |
| Move focus between panes | ⌥⌘ + arrow key |
| Resize the focused pane | ⌃⌘ + arrow key |
| Fill the window with one pane, and back | ⇧⌘↩ (Zoom Pane) |
| Make every pane the same size | Equalize Panes (command palette) |
| Move the focused pane | ⇧⌥⌘ + arrow key |
| Swap with the neighbouring pane | Swap Pane Left, Right, Up, Down (command palette) |
| Move the pane to a new or existing tab | **Shell ▸ Move Pane**, **Shell ▸ Move Pane to Tab** |
| Rearrange panes with the mouse | Drag a pane's header (a lone pane: drag its tab) |
| Close the pane, tab or window | ⌘W |
| Put back the pane you just closed | ⇧⌘T |

- Rename a tab directly in its title: double-click, or choose Rename Tab…
  from its right-click menu. Return saves, Esc cancels, and an empty name
  restores the automatic title. Custom names survive shell output and session
  restoration. The tab and terminal right-click menus also offer New Tab, and
  the toolbar's **+** button opens one; the strip has no **+** of its own.
- **Tabs between windows.** Drag a tab down off the strip and let go to give
  it a window of its own, or onto another window's strip to move it there;
  its panes keep running. **Window ▸ Move Tab to New Window** and the tab's
  right-click menu do the first. **Window ▸ Merge All Windows** gathers the
  eligible windows' tabs into the front one, with a
  [review for workspaces](#move-tabs-and-manage-saved-layouts). Dragging a tab to either end of a strip
  that scrolls carries the row along with it.
- **Workspace layouts.** A saved layout reopens its tabs and splits at the
  saved size when every tab fits the current display. If a tab needs more
  room, Corta names the tabs and waits: Retry after a larger display or a
  smaller font, or Cancel. No window or shell starts from a refused layout.
  A pane whose saved folder is missing shows the path and offers Retry,
  Choose Folder or Use Home Once. A remote or preset slot does not connect
  or run a preset until you choose Connect or Choose Preset; Open Local
  Terminal starts a local shell for this window only. Expanding the path
  shows the full folder. These choices do not change the saved layout.
- **Zoom Pane** is temporary: nothing closes and no process is disturbed.
- **Moving a pane** keeps it running: the same process, scrollback and search,
  and the keyboard stays with it. Move Pane steps it one place: out of a stack
  to stand beside it, past a neighbour, or to the tab's edge if nothing lies
  that way; with nothing further to go, Corta beeps and nothing changes. Swap
  Pane exchanges it with the neighbour that way, each keeping the other's size.
  Moving it to another tab makes it a split of that tab's focused pane and
  shows that tab; the last pane moved out of a tab closes the tab. A zoomed pane
  unzooms first. A pane whose width in columns changes loses its selection, as
  it does in any resize that rewraps the text.
- **Dragging a pane.** Drag a pane by its header, the row with its name, anywhere
  but its buttons. A pane alone in its tab has no header; drag the tab instead. Over another pane, a highlight shows where it would land: an edge
  puts it on that side, the middle changes places with that pane. Hold it over
  another tab for a moment to show that tab and do the same there, or drop it on the
  tab to move it in. Esc, or letting go anywhere else, puts everything back: nothing
  moves until you let go, so the programs in the panes notice nothing. The keyboard
  stays with the pane you dragged. A zoomed pane's own tab offers no other pane to land
  on, only other tabs, and a zoomed pane in another tab can only be swapped with. Between windows, drag the tab instead. A pane whose width in
  columns changes loses its selection, as in any resize that rewraps the text.
- **Optional split behaviours**, all off by default. In **Settings ▸ General ▸
  Panes**: *Keep panes equal in size* shares the room equally as panes open and
  close, except where you have placed a divider; Equalize Panes makes it forget
  those. *Split along the longer side* turns on **Split Pane Along Longer Side**,
  in **Shell ▸ Pane Layout** and the command palette; ⌘D and ⇧⌘D stay as they
  are. In **Settings ▸ Keyboard & Mouse**: *Focus follows the mouse* focuses a
  pane when the pointer enters it, but not during a drag, in an inactive window,
  with a menu or dialog open, while a search field holds the keyboard or while
  an input method is composing.
- **Reopen Closed Pane** restores the pane's place, size and working
  directory — not the program that was running in it.
- Closing a pane with a command still running asks first
  (`confirm-close`).
- **Restoring windows.** Quit and relaunch, and every window comes back
  with its tabs, splits, divider positions and each pane's working directory
  (`restore-windows`, on by default). Each pane starts a fresh process;
  terminal text and running jobs are not restored. A pane the connect sheet
  opened over SSH comes back as an ended connection naming the host only
  if `restore-ssh-destinations` is on. Use **Reconnect** or **New Session**.
  With the setting off, that pane starts a local shell. A pane
  where you typed `ssh` yourself comes back as a local shell in that
  directory, with a note that it was remote: the destination in its output
  is not something Corta reconnects from.
- **Presets.** A preset is a named shell, directory and environment,
  defined in the config file. **Shell ▸ New Pane with Preset** opens one;
  hold ⌥ to open it in a window of its own
  ([Presets](CONFIGURATION.md#4a-presets)).
- New windows open at `columns` × `rows` cells (120 × 30 by default).

### Quick Jump and Git worktrees

Press ⇧⌘J or choose **Window ▸ Quick Jump…**. Type any combination of a
project name, branch, current program, directory or SSH host. The action
on the right tells you whether Return focuses a live pane, reveals a
failed command, opens a saved workspace or starts a shell in a folder.
The arrow keys move the selection. Esc closes the list.

**Git worktrees** narrows the list to checkouts discovered from live,
confirmed local working directories. For a linked checkout, both Git
pointers must agree. A detached HEAD shows a short commit ID. Corta
reads bounded metadata in the background and runs no Git commands.
An existing layout can be [reused in another folder](#reuse-a-layout-in-another-folder).
Recently visited folders appear only with directory history enabled.

![Quick Jump listing the main and fix/login Git worktrees](brand/quick-jump.png)

## Workspaces

When a local folder moves, the mapping sheet may suggest the new
location. Select the suggestion or an ancestor in the path control,
review the affected panes and confirm the mapping. Moving a directory
does not edit saved workspaces automatically. Use Undo for a workspace
rename or a change made in Settings while the same value is current.

Arrange a project in one window, then choose **File ▸ Save Current Window as
Workspace…**. Choose a visible name. Names are unique regardless of case.
Check the numbered pane diagrams and review the starting folder or manual
action for each pane. The selected tab and the
focused pane in each tab determine where you start. Corta remembers your
custom tab names, split proportions and preferred window size. You can keep
ordinary windows alongside workspaces.

### Switch projects

Click the workspace button next to Connect, press **⌥⌘P**, or open **Window ▸
Workspaces**. The default toolbar includes this button even before your first save. The full
name stays in the button's tooltip and in the Window menu even at narrow
widths. You can open the switcher from the Window menu with no terminal open.

![The switcher with two open windows and three saved layouts ready to open](brand/workspace-switcher.png)

- **Open** lists other windows by most recent use, then the current one. A
  switch returns you to the running session, including its selected tab,
  keyboard focus, draft, selection and scroll position. **⌥⌘B** goes back to
  the previous open workspace. Use it again to alternate between two
  projects. From an ordinary window it returns to the last active workspace.
- **Closed** lists saved layouts by name. Opening one starts fresh local
  shells. Closing a project still asks about running jobs according to
  `confirm-close`. A project awaiting confirmation takes you back to that
  question.
- Search by name or by a folder in the saved path. The list uses as much of
  each path as needed to distinguish similar folders. **+3** means three
  other start folders. An exact name match is selected first. Use ↑ and ↓
  to move the highlight and Return to choose. With an empty search and no
  open workspaces, Return waits for you to choose a layout.
- Esc cancels input-method composition first, clears a search next and
  finally closes the switcher. Clicking outside dismisses it without
  clicking into the terminal. **⇧⌘P** also finds workspaces as you type.

### Live saving and reopening

Windows linked to a saved workspace update that layout automatically (after a short debounce, and
immediately when closing the window or quitting). New tabs, splits, divider
proportions, window size, custom tab names, selected tab, focused pane and
confirmed local working directories (`cd`) stay with the workspace — no
manual update step is required.

If a final workspace save fails or takes too long, choose **Cancel** to
stay in Corta and retry, or **Quit Corta** to leave without saving the
latest changes. A failed write leaves the last saved layout intact.

- Close an individual tab or pane with **⌘W** to remove it from the
  workspace. Closing the last pane closes the window while keeping that
  pane in the workspace.
- Close the window (**⇧⌘W** or the red close button) to put the whole
  workspace away with all its open tabs intact, ready to reopen from the
  switcher (**⌥⌘P**).
- Remote connection and preset panes stay manual across reopens, and
  offline recovery cards or one-time local overrides keep their saved
  starts intact.
- Use **File ▸ Save Current Layout As…** to keep a separate copy and
  associate the current window with the new workspace.

When opening a closed workspace, Corta checks that all tabs fit the current
display. If a tab needs more space, check its number, name and minimum
size in points. Scroll through longer lists. Reduce the font size or
use a larger display and retry.
Each unavailable folder gets its own controls to retry, choose a folder or
use Home once. Connections and presets wait for an explicit choice. A fallback
folder opens a local shell. These one-time choices leave the saved starts
intact. Use **Tab** or **Shift-Tab** to move between a card's actions and
**Return** to confirm one. Panes still awaiting a choice keep waiting across
window restoration.

### Reuse a layout in another folder

Choose **… ▸ Reuse Layout in Another Folder…** on a workspace with saved
folders. The preview starts from the workspace’s saved layout.

Select a **Source folder** and an existing **Target folder**. For example,
pick the Corta project in one checkout and the Corta project in a second
checkout. Choose **Preview Changes**. The table shows which folder replaces
each saved start, including any local alternatives for manual sessions.
A shared folder appears once with the number of panes it affects.

- **Open Temporarily** opens an ordinary window. If you leave it open
  when quitting, it follows the usual window restoration setting.
- Select **Save as New Workspace** and give the copy a distinct name
  to add a closed layout. Both the original and any running windows
  stay as they were.
- If the project moved, choose **… ▸ Relocate Workspace Paths…** instead.
  Use the clock menu to find saved paths, or type the old full path
  even if that folder has gone. Confirm each unverifiable suggestion
  individually, then choose **Update Start Directories**. This edits
  the existing layout for future opens. Cancel to keep it unchanged.

Check folders outside the source and links that lead outside either
tree. The preview shows the resolved destination. Keep the original
where offered, choose an existing replacement, or **Leave Pending**.
A missing destination needs a replacement or a pending choice. A pending
local pane waits for a folder every time the layout opens. That card
offers **Choose Folder…** only: it does not start in Home, and it does
not keep the unconfirmed destination. A remote or preset slot still
requires manual action and loses its local alternative if left pending.
Corta creates no Git worktrees and moves no project files.

### Move tabs and manage saved layouts

Tear a tab out of a multi-tab window to give it an ordinary window. Dragging
the only tab into empty space moves the window. Drop a tab into another
workspace to move its running sessions there; both workspaces save their
updated tabs automatically. If the last tab leaves, its old workspace
closes with its previous tab intact.

**Window ▸ Merge All Windows** keeps the current tab selected and skips
windows with open sheets. Ordinary windows merge immediately. When a
workspace is involved, check the destination and the list of workspaces
that will close. In a mixed group, an ordinary window offers **Merge Ordinary
Windows Only** first. Tasks keep running in the destination; imported tabs
are saved automatically into a destination workspace, and closed source
workspaces keep their own layouts.

Open the **…** menu on a row or choose **Window ▸ Workspaces ▸ Manage
Workspaces…**. Inspect the saved layout and full paths (⌘I), rename (⌘R) or
remove (⌘Delete) the highlighted workspace. **Settings ▸ Privacy & Security ▸
Local Data** shows the saved count and lets you review all layouts before
clearing them. Check the list of names in the confirmation. With multiple
layouts the title also shows the count. Escape cancels, and pressing Return
alone never chooses **Clear**. Removal leaves running windows open as ordinary windows.
Project files, automatic window restoration, history and remote edits stay
intact. Choose names and paths with care, since both are stored locally in
[plaintext metadata](SECURITY.md#5-data-at-rest).

Before replacing a readable, nonempty legacy window layout, Corta keeps
`state.pre-v2.json`. Clearing workspaces removes layouts and their folder
bookmarks. Clearing workspaces and disabling restoration both leave
`state.pre-v2.json`, `state.failed-restore.json` and `state.unread.json`
in place. These [recovery files](SECURITY.md#5-data-at-rest) have no automatic expiry.

<a id="restore-a-v192-layout"></a>

**Returning to v1.9.2.** It skips windows saved in formats 3 and 4.
Quit Corta and look in `~/Library/Application Support/Corta/`. If there
is no `state.pre-v2.json`, use your own pre-upgrade layout backup if available.
Without either backup, leave the current state in place. With a backup,
save separate copies of the legacy file and the current `state.json`.
Move the current file aside, then copy the legacy file to `state.json`. Start v1.9.2 with `restore-windows`
enabled. This recovers only the earlier window layout. It cannot convert
V2 workspaces or resume processes. On upgrade, a backup that differs
from the legacy state blocks replacement of that state. Corta keeps both
files. See [app-owned state](CONFIGURATION.md#8-config-file-vs-app-owned-state).

## Mobile simulators

[Create a device and find apps](#simulators) · [Simulator CLI permissions](#simulator-cli-permissions)

Click the phone in the toolbar. Select an existing device or choose
**New Simulator…**. For iOS, the selected Xcode needs a compatible device
type and runtime. For Android, install the SDK emulator, platform tools
and a system image. You can use an existing Android Virtual Device (AVD).
An SDK skin is optional.

You can select another device while a simulator starts or restarts.
The picker shows a spinner on each pending device. Return to it to
see progress or use the running device when it is ready.

Corta keeps the last frame when you briefly switch Spaces. A short pause
can resume without a new connection. Closing a sidebar leaves a simulator
booted by another tool running. A device still attached to another Corta
window also stays running.

For resizable Android devices, start the AVD from Corta to use the hidden
display controller. The display menu offers sizes reported by the guest
and declared by the AVD. Older or externally started emulators may require
a restart in Corta before a change takes effect. The menu does not use
Android's persistent resolution overrides. Hold Space and drag to pan a
magnified preview. Android keeps its resolution while scrolling. Power
saver and high system temperatures reduce preview sampling. Screenshots
still use the guest's full resolution.

1. Boot the device and wait for the preview. Use the [app list](#simulators) to install or launch an app.
2. In **Display options**, use **Slim frame** for extra screen space or
   **Screen only** to hide the border. **Device frame** follows the device
   profile. **Device Hub (native frame)** uses the frame provided by Xcode.
   Command-double-click to zoom, or pinch to choose a magnification.
   Scroll to pan. Click the magnification in the header to fit again,
   or use the fit command in the More menu on a narrow sidebar.
   Android requests extra pixels up to the active screen's resolution.
   Screenshots keep the device resolution at any zoom. To type with your
   Mac keyboard, focus an editable field in the guest and enable keyboard
   capture. Control-Escape or clicking back in the terminal releases it.
   Use Delete for backspace and Fn-Delete for forward delete. Return
   and keypad Enter go to the focused field. The app on the device
   decides whether to submit the text or insert a new line.
   Click Rotate for clockwise rotation or
   Option-click for the other direction. Apps can lock orientation.
   Android rotation lock changes the system setting. A checkmark shows
   the confirmed setting, even when an app requests a different orientation.
   Inspector shows the last location set in Corta for this selection.
   It cannot read live GPS coordinates.
   When you return from Device Hub, Corta checks the iOS display again.
   On Android, the frame and live display turn together. Enable Reduce
   Motion in macOS to skip the preview animation.
3. On **iPhone Duo**, use the three controls below the native preview
   to close the hinge, hold it partly open or open it flat. Rotate turns
   the model. All four icons stay upright and have the same size. The
   highlighted pose follows the hinge. On first connection a small
   spinner replaces the controls until the screen and hinge input are
   ready. If the hinge stays still after you click, Corta retries the
   selected pose once. If native input is unavailable, Corta offers the fallback
   controls. Compatible versions enlarge the folded phone without
   changing screenshot size. On iOS 27.3 the
   new screen may go black during a switch. The app can rotate again
   or remain sideways. Check the [Duo troubleshooting steps](TROUBLESHOOTING.md#mobile-simulators)
   before tapping or capturing if this happens. On other Xcode builds or in **Screen only**,
   use **Fold** and **Unfold**.
4. Use the capture controls to save a screenshot or recording to the
   Desktop. Filenames include the device name. The files contain the
   guest display without the surrounding frame or hinge animation.
   Stop recording before switching panels,
   then start a new recording on the other screen.
5. After rotating or folding, use the new screenshot or control bounds
   for CLI taps and swipes. Coordinates start at the top left of the
   visible display.

Hiding the sidebar and shutting down a device have different effects.
**Shut Down** stops the device for all windows and apps. Finish exporting
recordings before you restart, erase or delete a device. If the selected
device changes while you are deciding, refresh the list and check the
target again. Corta leaves Android disk images alone when it cannot
confirm shutdown or match the index, directory and device ID. Manage
custom AVD locations in Android Studio.

For repeatable tests, enable only the [simulator permissions](SECURITY.md#410-local-simulator-ipc-simulator-cli)
you need. Open a new pane, run `corta sim status --json` and follow the
[CLI walkthrough](CONFIGURATION.md#simulator-testing). A coding agent
started in that pane inherits those permissions. Use disposable accounts
and avoid real secrets in commands, logs and recordings.

The status response identifies this window, pane and selected device.
Use `data.selectedDevice.udid` and `data.selectedDevice.selectionEpoch`
with `--expect-udid` and `--selection-epoch` to guard a command against
a change of selection. On `DEVICE_CHANGED`, check status again. Use
`corta sim list --booted --json` to see all running devices and their
`attachedToCurrentWindow` flags. You can install the optional Antigravity
CLI (agy) rule under **Settings ▸ Simulators**.

On a Duo, `orientation` refers to the physical pose. The active screen's
pixel dimensions can change when you fold it. The native controls work
without a test session. For an intermediate angle such as
`corta sim hinge 130`, see the [optional iOS 27.3+ test runner](../scripts/simulator-runner/README.md).

When `corta sim capabilities` lists `pinch`, use `corta sim pinch out`
to spread two fingers in an iOS app or `corta sim pinch in` to bring
them together. A trackpad pinch on the sidebar zooms the preview itself.

See [troubleshooting](TROUBLESHOOTING.md#mobile-simulators) if a device,
button or frame is missing.

### Test a folding Android app

Select a running AVD with a hinge sensor. In **Display options** choose
**Fold**, **Half open** or **Unfold**, or choose a preset under **Hinge
angle**. Wait for the app to finish resizing. An AVD can simulate a hinge
without switching panels at every angle.

Rotate changes the virtual device's physical orientation. To test a
fixed orientation, use **Lock screen rotation** and choose a quarter
turn. Choose **Use auto-rotate** to release the lock. A guest app can
restrict rotation. Option-drag sends a second, mirrored finger. At the
default zoom, the wheel scrolls in Android. Pinch to enlarge the preview
and scroll to pan it.

Hover over the device name for its status. Orange means the device is
starting or the preview is waiting for its first frame. On supported
Pixel and Launcher3 home screens, flick down inside the open app drawer
at normal zoom to close it. Corta checks the focused launcher before
extending a short flick. Scrolling inside an app is unaffected.

The preview samples extra pixels for small text when space permits.
Power saver requests a stream close to the visible pixel size. Screenshots
use the active device resolution in either mode.

## Text, fonts and themes

- **Font.** Settings ▸ Appearance ▸ Font lists System Monospaced (the
  default) and every installed monospaced family Corta can lay out on its
  grid, in two groups: Apple Fonts (shipped with macOS, or Apple's
  on-demand fonts once downloaded in Font Book) and Installed by You. The
  line under the menu says where the chosen font comes from and whether
  it brings its own CJK characters — such a family draws letters and
  symbols in its CJK design too, a raised `~` for example. `font-family`
  in the config file is the same setting. `font-size` is 13 pt by default,
  10–24 pt in whole points. The preview places Latin letters, Chinese,
  Japanese, Korean and emoji on the terminal grid. Change the font, weight,
  line spacing, fallback or emoji setting to see how they fit together.
  The theme editor uses the same text settings with its draft colors.
  Appearance also previews the cursor shape and blinking.
- **Weight and line spacing.** Weight is Light, Regular (the default) or
  Medium; a font without that weight uses its Regular, and bold text is
  always the font's own bold. Line spacing is 1.0–1.4 times the font size,
  1.18 by default; a font that needs a taller line keeps it, so nothing is
  clipped. Every character in every language shares one cell size and one
  baseline.
- **Characters the font lacks.** Chinese, Japanese and Korean come from
  macOS's own fonts: Han from PingFang SC, PingFang TC, Hiragino Sans or
  Apple SD Gothic Neo by your system language, kana from Hiragino Sans and
  Hangul from Apple SD Gothic Neo whatever the language. To draw them in
  a font of your own — Menlo for letters and Sarasa Gothic or LXGW WenKai
  for Chinese, say — choose it under **CJK font** (`font-family-cjk`). Any
  installed font with Chinese, Japanese or Korean characters is listed,
  monospaced or not: it draws only those characters, centred in their two
  cells, and the main font keeps the cell size. Emoji come from
  Apple Color Emoji — or, with Emoji set to Monochrome Where Possible, as a
  text glyph where Apple Symbols or Menlo has one. A wide character is
  centred in its two cells. Turn off **Use other fonts for missing
  characters** to see only the chosen font, with a box where it has no
  glyph.
- **Ambiguous-width characters.** Settings ▸ Terminal ▸ Ambiguous-Width
  Characters makes `±`, `§`, Greek, Cyrillic and the other East Asian
  Ambiguous characters two cells wide, for software written for CJK
  terminals. It applies to output written afterwards; a shell or editor
  that measures text itself may still count them as one.
- **Underlines.** Programs can draw single, double (`SGR 21` or `4:2`) and
  curly (`SGR 4:3`, Neovim's diagnostics) underlines; dotted and dashed draw
  single. Blinking text (`SGR 5`) is kept but not animated.
- **Zoom.** ⌘= / ⌘− / ⌘0 or a pinch make the text bigger, smaller or
  the configured size again, in every tab of the current window only. Zoom never
  changes the config file. Font changes never move or resize the window: the visible rows and
  columns refit to it, and what is left of a cell shows as background under the last row.
- **Theme.** Three built-in themes, `corta`, `solarized` and `mono`, each with light and dark variants;
  `appearance = auto` follows macOS as it switches. Light and dark mode
  choose their themes separately in Settings → Themes — a light Solarized
  beside a dark Corta is `theme = light:solarized,dark:corta`. A switch
  blends the window into its new colours. You can define your
  own theme through **View ▸ Theme editor…** or in the config file, or inherit
  from one and change a few
  colours ([Themes](CONFIGURATION.md#4-themes)).
- **Button labels.** Primary actions follow the macOS accent color. Corta chooses dark or light text to keep each label legible. Changing the terminal theme leaves the button accent alone. An inactive window can show a gray button even when the action is available. Selected segments and symbols follow the window’s appearance when the glass loses its tint.
- **Unicode.** Chinese, Japanese and Korean text takes two columns and
  lines up with everything else; emoji, combining marks, flags and emoji
  sequences are one cluster each. Characters the font lacks come from the
  system's fallback fonts. Standardized emoji presentation sequences (a text character followed
  by VS16, like ⚠️ or ✍️) take two columns; text presentation stays narrow.
- **Input methods.** Pinyin, Kana, Hangul and every other macOS input
  method compose in place, with the candidate window beside the cursor.
- **True colour.** 24-bit colour, the 256-colour palette, bold, italic,
  underline, strikethrough, dim and reverse.
- **⌥ as Meta.** Off by default, so ⌥ types the layout's characters.
  In **Settings ▸ Keyboard & Mouse**, set `left-option = meta` and
  `right-option = text` to send an Esc prefix on the left and type accents
  on the right. Both default to `inherit`, following `option-as-meta`.
- **View ▸ Font Diagnostics…** shows the focused pane’s font, cell size
  and the actual fonts used for Latin, Han, kana, Hangul, emoji and three
  Nerd Font symbols. A missing sample flags a gap in coverage. The report
  checks only those eight samples. Cross-cell ligatures remain unsupported.
- **Bell.** A flash of the pane (`bell = visual`), or a sound
  (`bell = audible`).

## Private sessions and sharing

**Private windows.** Choose **File ▸ New Private Window** (⇧⌘N). Tabs
and splits inherit the window’s privacy. Corta excludes them from session
restore, saved layouts, reopening closed panes, shared search, recent
failures and agent transfers. It skips recent directory and SSH host
records, program notifications and simulator CLI credentials. Automatic
copying and terminal clipboard writes are disabled. Use ⌘C for a local
copy. Other apps on this Mac may still read it.

Private panes ask the shell to skip on-disk history. Custom scripts and
remote services can still keep records. Managed remote editing is disabled.
Files you explicitly export or download remain on disk.

When you open Remote Projects from a private window or its workspace
browser, Corta uses a separate panel. SSH and SFTP connections stay private. Explicitly
saving or deleting a project still changes the shared project list.

**Clipboard.** Automatic copies in regular windows stay on this Mac by
default. Use `copy-on-select = false` to copy manually, or
`copy-on-select-local-only = false` to allow Universal Clipboard for
automatic copies. In a private window, even
`allow-clipboard-write = true` leaves terminal clipboard writes disabled.

**Sharing with an agent.** In **Shell ▸ Commands and Output**, choose
**Send Selection to Agent Pane** or **Send Last Command Output to Agent Pane**.
Choose an eligible local agent in the same window. In the preview, you can
omit the source header, mask an additional literal path or turn masking off
for this transfer. Corta masks common passwords, tokens, credential URLs,
private keys and home paths locally by default. Unusual or partial secrets
can escape detection. Check the entire preview before adding it to the
destination draft. Adding a draft never submits it.

![Agent draft preview masking a sample token](brand/agent-draft.png)

<a id="simulator-cli-permissions"></a>

**Simulator CLI permissions**

The sidebar works with the CLI off (the default). In **Settings ▸
Simulators**, choose the access limits and select **Enable & Continue**.
Capture, control and installation are available to grant by default. Shutdown
is off. Skip optional AI rules to leave tool files untouched. In a new regular
pane, check discovery and limited status with `corta sim status --json`. For
`run --app`, grant both control and installation.
Use an absolute path to an existing iOS simulator `.app` or Android `.apk`.

Focus the pane running your tool,
choose **Shell ▸ Terminal and Connection ▸ Simulator Permissions…**, select the access it needs and
choose **Allow for 15 Minutes**. Return
to the same command to check time left or revoke access. All processes
with the pane’s credential share the grant. A replacement shell starts
without it. [Simulator settings](CONFIGURATION.md#simulator-testing)
limit which permissions you can grant. If you installed Corta’s optional
agent instructions, choose Update there to refresh them.

## Personalizing the terminal

### Cursor appearance

Open Settings (⌘,) → Appearance → Cursor. Choose Block, Bar or Underline,
then enable Blink cursor if desired. The default is **Block, blinking off**.
The three shapes and independent switch provide six combinations. These are also `cursor-shape` and
`cursor-blink` in the configuration file. Changes apply to open panes.
Terminal programs can temporarily choose their own shape and blinking through
DECSCUSR; parameter 0 or a terminal reset returns to your configured defaults.
Blinking pauses when a pane is inactive, hidden or showing scrollback.

### Input-source indicator

The focused terminal shows a small badge in the window’s upper-right toolbar:
`A` for confirmed direct input, `中` for Chinese, `あ` for Japanese and `한`
for Korean. Other sources use their language code. Hover for the full source
name. A neutral badge identifies sources whose internal input mode is not
reported by macOS, including third-party IMEs with private English toggles.
Corta never guesses that mode from typed text and never changes the input source.

Settings ▸ Keyboard & Mouse ▸ Input Source Indicator chooses **Automatically**
(default), **Always in focused pane**, or **Off**. The default only
enables the indicator for users with an enabled non-Latin keyboard layout or
an IME; Latin-only keyboard setups remain uncluttered. Switching back to a Latin
layout keeps a quiet `A` on a faint background — gray in the toolbar, the
theme's own text colour beside the prompt. Beside the prompt, non-Latin
layouts and built-in IME modes use a soft indigo tint; in the toolbar every
source is gray, the glyph itself telling them apart. Beside the prompt,
colours follow the terminal theme's darkness rather than macOS's. In the
toolbar the badge stays while a program runs — Claude Code, an editor — since
it covers no output. At the right edge of the command line, shell integration
hides it during command execution in **Automatically** mode. **Always**
can keep it during command output. Both prompt modes hide it while reading
scrollback or using an alternate-screen program.

The **Position** setting chooses **Window toolbar** (default) or **Right edge
of command line**. The toolbar badge sits independently of the Connect and
New Tab buttons and stays fixed as commands grow or wrap. Turning it off or
choosing command-line placement removes its toolbar slot and separating space.
With command-line placement, long commands move the badge down to free space,
keeping it at the right edge;
it hides when no safe row remains and never inserts a line or scrolls the child.
Direct-input and IME colors accept hex values; clear a field for the subtle default styling.

[Chinese input-source badge](brand/input-source-indicator.png) ·
[Long-command avoidance](brand/input-source-long-command.png)

### Optional local system status

Open Settings (⌘,) → Appearance, enable Show system status under Bottom Status Bar, then select the
metrics you want to see: CPU usage, system load,
memory usage, network rates, disk free space and thermal state. It is off
by default; each metric has its own toggle. Click the bar to see the local
host's name, macOS version, chip, core count and total memory. The bar says
Local even in an SSH pane; it does not monitor a remote server. In narrow
windows, click for the full selected metrics.

The network interface defaults to auto. It measures one primary interface,
so VPN traffic is not added to physical traffic. Enter a specific interface
name in Settings to measure it instead. Sampling stops while every enabled
bar is hidden. Thermal state is a four-level macOS report, not degrees.

The readings are centered together in the space below the terminal. The
gaps widen with the window up to 32 points. Download and upload have separate
columns so a change in one rate leaves the other in place. CPU and memory
meters are neutral below 75%, orange from 75% and red from 90%. The bar
shows one-minute load and omits Normal thermal state. Serious appears in
orange and Critical in red.

As the window narrows, the bar hides load first because CPU already shows
activity, then free space because it changes slowly. The two network rates
disappear together, followed by memory, CPU and finally thermal state.
Local stays visible. The tooltip, VoiceOver and the host-details popover
keep every selected reading, including all three load averages and the
network interface.

### Creating and editing themes

Settings → Themes → New, beside Light Mode or Dark Mode, opens a graphical
editor; what you save becomes that mode's theme. Name your
copy, switch between dark and light variants, and change colors using color
pickers or HEX values. The preview updates without changing terminal windows.
Save theme activates and persists it; Cancel keeps your previous theme.
Custom themes offer Edit theme. Restore source colors resets the current
variant. You can still edit the same config file by hand. If that custom theme
changes outside the editor, reopen the editor before saving.

View → Theme editor opens graphical color editing directly. View → Local host details
shows host configuration without requiring the optional status bar. The same
host-details button is available in Settings → Appearance. Appearance previews
follow explicit mode changes immediately and show the selected cursor shape
and blink state. Terminal programs can still temporarily override cursor style.

### Compact Tab indentation (zsh)

Standard local zsh sessions load the bundled hooks automatically when
Directory suggestions or History suggestions is enabled (both default to on). You do not need to modify
your startup files. If you use custom zsh arguments or have turned off that
automatic bootstrap, install or update Shell Integration in Settings →
Terminal, then open a new shell. With those hooks loaded, Tab on a
whitespace-only command line inserts four spaces. Tab after command text retains the existing
completion binding. This is a ZLE widget; terminal output tab stops remain eight
columns, and full-screen programs continue receiving the Tab key. Without the
integration, the shell retains its own input-tab behavior.

### Language

Help and About open the English guide on `main`. Choose a translation at the top of the page. The website links the release guide separately when the tagged file is available.

In **Settings ▸ General ▸ App Language**, choose English, Simplified or Traditional Chinese,
Japanese, Korean, German, French, Spanish or Brazilian Portuguese. **Follow System** uses
the language macOS chooses for Corta. Quit and reopen Corta to apply your choice.
Changing the app language leaves your macOS region and shell locale unchanged.

## When a session ends

A pane keeps its output after the shell exits: the output is dimmed a
little and a panel says what ended and how — the exit code, or the signal
that stopped it, in a sentence. The cursor disappears, but scrolling,
selection, copying and ⌘F search still work around the panel. **New
Session** starts the shell or preset again in the pane; **Close Pane**
closes it. A directly connected SSH session says which host it was
connected to and offers **Reconnect** to start a new connection; ssh's exit
code 255 is explained as the network dropping or the host not answering.
Either button clears the output above — the panel says so — and the new
session starts at the pane's size and font size. Exiting Python or another
program back to a live shell does not end the terminal session.

When a session's input or output fails, or a pane stops drawing, the same
panel offers **Try Again** or, for a connection, **Reconnect**; the system's
own error text is under **Details**.

![Ended session retaining its final output and recovery actions](brand/session-ended.png)

## Scrollback, search and selection

- **Scrolling.** The trackpad or wheel, or ⇧PageUp / ⇧PageDown, ⇧Home /
  ⇧End. Each session keeps `scrollback-lines` of history (10,000).
- **Search.** ⌘F opens the search bar over the scrollback; ⌘G and ⇧⌘G go
  to the next and previous match. A new query selects the newest match.
  As output arrives, the highlight stays on the same occurrence, even
  when a line contains several matches. If that occurrence disappears,
  search selects the nearest remaining match without scrolling.
  **Match Case** and **`*`** (regular
  expression) toggle there, and remember their state in the config file
  (`search-case-sensitive`, `search-regex`). The bar sits at the top right
  of the pane and moves to the bottom while the cursor or the current match
  would be under it; in a narrow split it narrows rather than covering the
  pane. Each pane has its own bar. Over a very long scrollback a regular
  expression finishes only the most recent lines within its time budget: the
  bar then says the search was partial instead of **No Results**, and the
  arrow button beside the count, **Search Older Lines**, continues from where
  it stopped. **No Results** appears only once the whole scrollback has been
  searched.
  Typing with an input method composes in
  the bar as it does in any text field: Esc cancels the composition and
  leaves the bar open, and the scrollback is searched once for the committed
  text.
- **Selecting.** Drag to select, double-click for a word, triple-click for
  a line. In regular windows a finished selection is copied at once (`copy-on-select`). ⌘C
  copies too. In **Settings ▸ Privacy & Security**, **Keep automatic
  copies on this Mac only** defaults to on. Corta preserves an explicit
  preference. Local apps may still read the clipboard. In regular windows,
  ⌘C and the Copy menu item use the normal clipboard.
  Terminal programs need separate permission to write via OSC 52.
  A copy is confirmed by a band of light sweeping once along the
  copied text (a single soft flash with Reduce Motion), or a toast when the
  text is scrolled out of view. Inside a program that uses the mouse — `vim`, `htop` — hold
  ⌥ while you start dragging to select text anyway
  (`mouse-override-modifier`).
- **Paste.** ⌘V. Pasted text is marked as a paste (bracketed paste), so a
  shell that supports it — zsh, fish, bash 5.1 or later — inserts a pasted
  command without running it until you press Return. A program can claim
  that mode without anything behind it treating the markers as data, so Corta
  warns before pasting text that contains a line break either way. It also warns
  for a pipe into a shell (or `bash <(curl …)` and its kin), sudo, recursive forced deletion, a backslash
  continuation, or invisible/bidirectional characters, even with bracketed
  paste enabled. Review the risk sentences and text preview before choosing
  **Paste** or **Cancel**; hidden characters appear as `⟦U+202E⟧` codes.
  **Don’t warn again for this pane** lasts until that pane closes.
  **Settings ▸ Keyboard & Mouse ▸ Paste warning** defaults to
  **Multiline or high-risk text (recommended)**. The default
  `paste-warning = dangerous` and the legacy value `always` both select
  it. With `off`, commands may run without warning.
  [Production safeguards](#mark-a-production-or-staging-server) still apply
  even if you turn warnings off or suppress them for one pane.
  These are conservative patterns, not a shell
  parser or a guarantee that other text is safe. A large
  paste the shell is still working through can be cancelled with ⌃C: the
  part not yet sent is dropped and the interrupt goes straight through. A
  paste over 64 KiB is checked in the background, so the window stays usable;
  paste again and the new text replaces it. Over 4 MiB, nothing is pasted and
  Corta says so.
- **Composing a prompt.** **Edit ▸ Compose Text…** (⇧⌘E, or the command
  palette) opens a text field over the focused pane — for a long prompt to a
  coding agent, or anything typed with an input method such as Pinyin. It is
  a native macOS text field, so the input method's candidates, undo, spelling
  and dictation work as in any app. Return starts a new line and **⌘Return**
  sends, so an input method that commits on Return never sends by accident.
  Esc closes the field; while an input method is composing, Esc cancels the
  composition first. Closed without sending, the text waits for the next time
  you open the field in that pane, until the pane closes; it is never written
  to disk. The field opens only when you choose it, and typing into the pane
  is unchanged while it is closed.

  If you cancel the paste warning or the session cannot queue the paste,
  reopen **Edit ▸ Compose Text…** in the same pane to recover the text and
  selection. If you started a new draft meanwhile, choose **Append Unsent
  Text** to add the earlier text after it. Check the destination and press
  **⌘Return** yourself to retry. Corta never retries automatically, even if
  the session changes. Once the paste is queued, Corta clears the draft.
  The program may still exit or stop reading before it receives the text.

  Sending is a paste into that pane and nothing more: the same sanitising,
  bracketed paste and paste warning as ⌘V, and no Return after it — you
  submit in the program. What a paste means is the program's choice. Claude
  Code shows a paste of a few lines in full but collapses a longer one to
  `[Pasted text #1 +4 lines]`; the text is all there and is sent when you press
  Return. A program's own completions, such as Claude Code's `@` file mentions
  and `/` commands, do not run while you write in the field; a slash command
  sent from it still runs once you press Return in the program. Claude Code
  also offers ⌃G to edit its input in `$EDITOR`.
- **Dropping files.** Drop files or promised files from another app on a pane
  to fill their quoted paths through the paste channel, without pressing Return.
  Hovering never starts a download. Receiving happens asynchronously and stops
  waiting after 120 seconds; failures are shown in the pane. If the session or
  foreground process group changes while receiving, Corta discards the drop;
  try again at the intended prompt. Dragging a row from Corta's SFTP browser
  onto a pane is not supported.

  **A file from Finder is used where it is, and Corta never removes it. A file
  only another app can supply, such as a Photos or Mail attachment, arrives as a
  temporary copy:** save it elsewhere if you want to keep it. The copy goes when
  its pane closes, with its tab or window, or when Corta quits, so a program still
  running after that can no longer read it, and neither can anything you copied
  the path to. Old paths in the scrollback and in your shell history stop working
  too, and ⇧⌘T brings a pane back without its copies. Moving the pane to another
  tab or window keeps them. Another program holding a file open, or a system
  snapshot, can keep the space in use for a while after. **Settings ▸ Privacy &
  Security ▸ Local Data** shows the space and offers **Clean Now…**.
- **Right-click.** The clicked pane offers Find… and Copy Command Output
  for the completed command whose output contains the clicked row; the copy
  item is disabled on prompts, on the alternate screen (full-screen programs)
  and without shell integration. On a link it
  offers Open Link and Copy Link; on a `path:line:column` reference it offers
  Open Path and Copy Path. Opening uses the same link checks, configured
  editor and remote confirmation as clicking. Programs with mouse reporting
  still receive right-clicks.
- **Export Text…** (⇧⌘S) saves the selection — or, with nothing selected,
  the whole scrollback and screen — to a file.
- **Clearing.** Three commands, because they discard different things:

  | Command | Screen | Scrollback | Modes and colours |
  | --- | --- | --- | --- |
  | Clear Screen (⌘K) | erased; ready shell prompt and input kept | kept | kept |
  | Clear History | kept | discarded | kept |
  | Reset Terminal | erased | discarded | reset |

  With shell integration, Clear Screen moves the ready prompt and its
  complete input to the top, keeping the editing cursor, wraps, colours and
  wide characters. It sends no keystrokes and never executes the input.
  A prompt still being printed, a running command, or a shell without ready
  prompt markers keeps the ordinary erase-and-home behavior. Alternate-screen
  programs such as vim are left intact; an editor whose prompt has scrolled
  into history is also left intact to avoid erasing part of its input.

  Clear History and Reset Terminal ask first and say how many lines they
  would discard — unless the scrollback is empty, or `confirm-close = false`
  turns the question off.

### Inspect a failed command

In Recent Failures, use the arrow keys to select a command and press ⌘I (Inspect Errors). Return still jumps to the command. The list excludes private panes and reads only command metadata. Inspect focuses the original pane and scans the selected command’s output in the background. It groups repeated diagnostics by file and shows line and column numbers where available. Recognised forms include Swift, Clang and Rust file references, TypeScript coordinates, Python tracebacks and common errors without a file.

Open in Editor uses the configured `open-file-command`. Use a template such as `/opt/homebrew/bin/code --goto {file}:{line}:{column}` to jump to a column. Verify the displayed destination first. Relative paths use the original local working directory. Remote jumps require an absolute path and the same live host, and follow Corta’s managed remote editing flow. Copy Context copies the preview to the local Mac only. Automatic redaction is best effort. Review the surrounding lines before sharing.

Add to AI Draft… passes just the masked excerpt, pane label and exit status to the existing agent preview. Choose a local AI pane in the same window if several are available. Check the preview before confirming. Only the approved text reaches that pane’s Compose Text draft. There is no automatic send. Private panes are excluded from both sides.

### Keyboard copy mode

Choose **Edit ▸ Toggle Keyboard Copy Mode** or use the command palette.
Finish any input-method composition and close Compose Text first. The
highlight follows a local cursor. Exit restores the previous scroll
position and any selection still present.

| Keys | Action |
| --- | --- |
| h j k l or arrows | Move by cell or row |
| w b, 0 $, g G, Page Up or Page Down | Move by word, row edge, document edge or page |
| v or Space, Shift-V, Control-V | Extend a character, logical line or rectangular selection |
| t | Select the current URL, file reference or word |
| [ ] or o | Select previous, next or current completed command output |
| y or Return | Copy and exit |
| Escape or q | Exit without copying |

### Reuse a recent argument

Choose **Edit ▸ Reuse Recent Argument…** to find paths, Git hashes and
branches, container or pod names, ports, and request or trace IDs in the
current pane. Filter the list, review the quoted text, then choose **Add
to Draft**. This appends one word to that pane’s Compose Text draft.
The action sends no input to the session. It keeps no separate history
and skips lines with common credential markers.

Both reviews scan at most 2,048 recent physical rows and 384,000 cells on request. They omit partial logical lines and lines over 4,096 UTF-8 bytes. The results include up to 100 diagnostic entries or 80 distinct arguments. Restarting a session, losing a command mark or rewriting the source text invalidates the affected action.

## Links and file references

- **URLs** show their target and the ⌘-click instruction on hover, and open with ⌘-click; set `link-activation = click` to open them
  with a plain click instead. Hold ⌘ over a link — including one a program
  marks explicitly (OSC 8, as `ls --hyperlink` prints) — to underline it
  and see its real target as a tooltip before you click; the click itself
  opens it at once. A click opens only what the tooltip names: if output has
  changed the text under the pointer, the tooltip updates and the click does
  nothing, so click again.
- **File references.** A `path:line:column` in program output — a compiler
  error, a test failure — opens in your editor with ⌘-click, under either
  `link-activation` setting. Tell Corta
  which editor with `open-file-command`, starting with the editor's full
  path, for example
  `open-file-command = /usr/local/bin/code --goto {file}:{line}:{column}`
  ([Following a file reference](CONFIGURATION.md#following-a-file-reference)).

Opening any file reference requires a configured `open-file-command`. Corta
never opens output-derived files in their system default application: some
file types run code when opened.

## Shell integration

Shell integration lets Corta see where each command starts and ends. Install
it from **Settings ▸ Terminal ▸ Shell Integration**: it adds one marked block
to your shell's startup file — `~/.zshrc`; for bash both `~/.bashrc` and
`~/.bash_profile` (or whichever login file bash reads); or
`~/.config/fish/config.fish` — and **Remove** takes out exactly that block.
The startup-file block is only installed when you press the button. Standard
local zsh sessions also load Corta's bundled hooks automatically, without
editing your startup files, when **Directory suggestions (zsh)** or **History suggestions (zsh)** is enabled
(the default). Custom zsh arguments, bash, fish and remote shells do not
use this automatic bootstrap. Install compatible hooks in those shells to
enable command boundaries there.

When Settings reports an outdated integration, choose **Update** and open a
new shell. Updating the app alone does not replace a previously installed
startup-file block.

With the hooks loaded, automatically or through startup-file installation:

- **Prompt marks.** A thin rule at the left of each prompt, green when the
  command succeeded and red when it failed. An empty Return draws no rule
  and creates no completed command-history entry.
- **Jumping.** ⌘↑ / ⌘↓ move between commands, and also stop at marks a
  program sets with iTerm2's `OSC 1337;SetMark`; ⇧⌘↑ / ⇧⌘↓ move between
  the ones that failed. Exit status 130 is interrupted, not failed.
- **A command's output.** From the command palette: **Copy Last Command
  Output**, **Snapshot Running Command's Output** (what a build has printed
  so far), **Export Command Output…** to a file, and **Open File Reference
  in Command Output**, which opens the last `path:line` it printed. Choose
  **Send Last Command Output to Agent Pane** to add the copied range to an
  agent’s compose draft. Right-click an earlier command’s output and choose
  **Send Command Output to Agent Pane** to use that command instead.

### Search output across windows

Quick Jump finds panes and projects. Command History searches commands. ⌘F searches this pane’s scrollback.

- **Find in Workspace.** In a terminal window, choose **Window ▸ Find
  in Workspace…**. A saved workspace searches that workspace’s live
  panes; an ordinary window searches its own tabs. Type a literal phrase
  and press Return. The search ignores case and follows soft wraps. It
  works even when the shell did not report an exit status. The row number
  distinguishes identical lines in one pane. Each matching line appears
  once. Click it or use ↑, ↓ and Return to select its last match. Esc
  closes the panel.

  Select **All windows** to include other live workspaces. Private panes
  are always excluded. Enter a host, folder or foreground program to filter
  the current pane metadata. The words can match different fields. Choose
  **Failed commands** or **Last command** to restrict the search to completed
  output with retained prompt, output-start and completion marks. A status
  of 130 counts as interrupted. If the shell omits the output boundary,
  the text stays searchable in **All output** without a whole-output copy button.
  Hits appear as each pane returns. Use the copy button next to a marked
  hit to copy the associated output to this Mac. Replacing a session or
  changing the clipboard during the copy cancels the write.

  Each page shows up to 100 lines. **Search Older** replaces the current
  page with the next older matches. Click **Find** to start over. A pane
  waiting to start is skipped. A pane on the alternate screen stays
  pending, and **Search Older** tries it again after the shell returns.
  The panel also reports skipped long lines. If the original text has
  changed or expired, search again. No search history is saved.

- **Recent Failures.** Choose **Window ▸ Recent Failures…** or search
  for the action in the command palette. A row shows the workspace (if
  any), tab, pane, reported exit status and time. When two tabs share
  a title in one window, the tab number tells them apart. Click a row
  or use ↑, ↓ and Return to reveal the command in its current tab. The
  command stays in the scrollback. Corta sends no text or Return to the
  shell. Press ⌘R to refresh or Esc to close the list.

  This view checks the latest 512 retained records per live pane, up
  to the configured history limit, and lists the newest 100 failures.
  Exit status 130 counts as interrupted. A missing status is unknown.
  The summary counts the most recent running commands separately and
  flags panes without history. An empty list can mean that the shell
  reported no statuses. Open the info button for coverage details. If the
  footer offers **Shell Integration**, use it to review the settings for
  command reporting. Entries can expire after a clear, a session
  restart or a scrollback eviction. An alternate screen must be closed
  before you can return to a prompt behind it. ⌥⌘J still goes to the
  next waiting pane.

  ![Two failed commands in separate workspaces with tabs called Build](brand/recent-failures.png)

- **Command History.** **Search Command History…** lists every command
  with its time, exit status and directory; **Fill** puts one back at the
  prompt and **Run** runs it again (`command-history-limit`). A command the
  list cannot show whole — more than one line, cut off at the row's edge, or
  holding a tab — or one whose text changed since the list showed it is
  filled rather than run, so all of it is at the prompt and runs on your
  Return.
- **History and About windows.** Command History opens centered over the
  invoking window, kept within its display's usable area; **Corta ▸ About
  Corta** opens in the middle of that display, as other apps' About windows
  do. An already open window stays where you moved it. Command History's
  fixed size keeps the search and directory/project/status/host filters
  visible; an empty result shows **No Commands** and the result count.
- **Long-task notifications.** With `notify-on-long-task = true`, a command
  that runs for at least `notification-threshold` seconds (30 by default)
  can notify you when it finishes in a background tab or window. The
  notification shows the result and duration, plus the foreground program's
  name when available. For example, `make test` appears as `make`. A script
  may show its interpreter instead. Arguments are never included. Enable
  notifications in Settings ▸ General and check macOS permission there.
  Click the notification to jump to the command.

Without shell integration these commands are disabled rather than silently
doing nothing, and notifications fall back to a guess based on typing and
output.

## The working directory

Corta knows the directory your shell is in when the shell reports it (shell
integration does). From the command palette:

- **Reveal Working Directory in Finder** and **Copy Working Directory Path**.
- **Change Directory to Parent** and **Change Directory to Project Root**
  (the nearest folder with `.git`) type the `cd` for you — only when no
  command is running and the prompt is empty.
- **Open Parent Directory in New Pane** and **Open Project Root in New
  Pane** split the pane with a shell started there.

The folder icon in the title bar is the directory too: drag it, or ⌘-click
it to see the path. With `directory-history` on (the default), Corta records
the local directories your commands ran in. Press ⇧⌘J to find recent folders.
**Settings ▸ Privacy & Security ▸ History** shows how many there are
and clears them.

## Directory suggestions (zsh)

Corta includes directory suggestions, enabled by default in standard local
zsh sessions. Type `cd ` to see folders in the current directory in a
compact panel beside your input. It appears below the input when there is
room, or above it near the bottom of the pane. A rounded glass capsule with
a tinted background and border distinguishes it from earlier output;
it can temporarily cover a small part of that output and reserves no
terminal rows. Keep typing to filter the folders; a faint suffix
appears beside the cursor. For example, `cd De` can suggest `Developer/`.
Suggestions are previews: they are not part of your command until accepted.

![Directory candidate panel beside cd, with success, failure and interrupted command marks](brand/directory-suggestions.png)

While a suggestion is visible:

| Key | Action |
| --- | --- |
| Left / Right | Select the previous / next folder instead of moving the input cursor. |
| Tab | Fill the selected directory into the input; do not execute it. This replaces native Tab completion while suggestions are visible. |
| Esc | Dismiss suggestions for the current input. Press Esc before using Left / Right to edit the command, or again for the shell's own Esc action. With `bindkey -v` the same press also enters command mode. |
| Up / Down | Keep the shell's normal command-history navigation. |
| Shift+Tab | Pass through to the shell's configured binding. |
| Return | Execute only the actual input; never automatically accept a faint suggestion. |

You can filter relative paths, subdirectories and `~/` paths. After Tab
fills a folder ending in `/`, its subdirectories become the next candidates;
repeat to build a deeper path, then press Return when you want to run `cd`.
Only folders are offered, so a folder containing only files has no further
directory candidates. Hidden folders
appear when you type a dot prefix. Complex shell expressions keep native
completion. Bash and fish retain their own completion; suggestions appear
only in a shell Corta started with its automatic zsh hooks, never on remote
machines or in custom shell commands, even with Shell Integration installed.

**Optional: turn it off.** In **Settings ▸ Terminal ▸ Shell**, turn off
**Directory suggestions (zsh)**, or set this in your config file:

```ini
directory-completion = false
```

This immediately disables Corta's suggestions and key interception, leaving
the shell's native editing and completion available. Reopen the shell after
enabling it again. There is no startup-file block to delete for the automatic
local hooks. If you also installed shell integration manually, its **Remove**
button removes that separate startup-file block; removal is not needed to
turn off directory suggestions.

## History suggestions (zsh)

In a standard local zsh session, typing the start of a previous command
shows its remaining text faintly after the cursor. The most recent matching
single-line command wins. For example, after running `git status`, typing
`git st` suggests `atus`. The hint is only a preview until you accept it.

![A local zsh history suffix shown faintly after the cursor](brand/history-suggestions.png)

| Key | Action while the hint is visible |
| --- | --- |
| Right / End | Append the suggested suffix at the end of the input, without executing. |
| Esc | Dismiss the hint until the input changes. With `bindkey -v` the same press also enters command mode. |
| Tab / Shift+Tab / Up / Down | Keep the shell's normal completion and history bindings. |
| Return | Execute only the actual input. |

Empty input, a cursor in the middle of the line and multiline history entries
show no history hint. `cd ` keeps directory suggestions while they are on,
and gets history hints when they are off. Input-method composition hides
hints, leaving the IME's own candidates available.
If zsh-autosuggestions is loaded, Corta leaves history suggestions to it.
Bash, fish, remote shells and custom startup commands keep their own editing.

The default is on. Disable **Settings ▸ Terminal ▸ Shell ▸ History suggestions
(zsh)** or set `history-suggestions = false` to hide hints and restore native
keys immediately. Reopen the shell after enabling. Directory suggestions
have their own toggle. Both use temporary startup wrappers and leave your
startup files unchanged. Corta uses zsh's in-memory history, never reads
`HISTFILE`, and never logs or saves suggested text. Suffixes longer than 128
Unicode characters are omitted.

## Remote work: SSH and SFTP

### Mark a production or staging server

Enter `production:api, staging:preview` in **Shell ▸ Terminal and Connection ▸ Server Environments…**
or set `server-environments` in the configuration file (default `none`).
Use exact hostnames or SSH aliases,
one rule per host. Matching ignores case, the SSH username and port.
Use `none` to remove the rules. Local sessions keep their usual title.
Connections Corta started can show a red **PRODUCTION** or orange
**STAGING** label. When any production rule exists, unverified remote
destinations also ask before pasting. An SSH command typed into a shell
may only be identifiable as an unverified remote session.

Confirm each paste to production after reviewing the preview. A change
of protected destination or foreground process group cancels the paste.
The managed remote editor also flags production uploads and defaults
to dismissal. Running a command from history, overwriting a file in the
SFTP browser or deleting it there adds no production-specific warning.
Check the destination yourself.
These checks do not control text typed directly into a shell or commands
run by scripts.

Corta uses the system's OpenSSH — your `~/.ssh/config`, keys, agent and
`ProxyJump` all apply — and has no SSH implementation of its own.

- [Link a remote project](#link-a-remote-project)

### Preview or share an SFTP file

Select one regular file and press Space for Quick Look. Use its context
menu to share a copy with a macOS service. Both actions download the
file through the transfer queue. Check the size first. Cancel an active
transfer in the transfers list. Close Quick Look when done. Cancelling
the share picker releases that download. A sharing service can finish
reading a selected file after the browser closes and may retain its own copy.

The icon comes from the filename extension. Hovering over a file does
not fetch its contents. Drop local files on a directory row to upload
there, or on empty space to upload into the current directory. Drag a
remote file to Finder to start a download when the drop is accepted.

### Link a remote project

1. Choose **Window ▸ Remote Projects…** or use the menu beside a saved
   workspace. Check the workspace name. **Start folders on this Mac**
   shows the local paths in its saved layout.
2. Enter a host or choose an SSH alias. A typed name that is still in
   your SSH configuration is treated as that alias. Leave the user and
   port empty to use your SSH configuration. Enter an absolute **Remote
   folder**, such as `/srv/My Project`. **Save Link** stores these details
   on this Mac. Reopening the workspace still leaves connections manual.
3. Choose **Open SFTP…** or **Open SSH…**, then check the destination.
   Cancel to edit the fields or choose a different host. You can try
   another destination without saving it. If an alias has been renamed,
   reload the list and select its replacement.
4. SFTP opens the requested folder and can reuse an existing connection.
   Check the displayed path if a folder moved or access was denied.
   Choose **Edit Destination…** on the failure screen to correct the
   folder and try again. SSH opens a separate terminal. Sign in and
   change directories yourself.

![A local workspace linked to a remote project folder](brand/remote-projects.png)

**Review Copies** compares local files with their last known remote
versions. It works offline, so it cannot detect a newer server edit.
Each review shares a 256 MiB read budget across the project. A copy
larger than the remaining budget may show as unverified.
A skipped upload may still contain local changes. A file in use may
already match the last download. The list identifies unverified copies,
conflicts and transfers separately. Use the normal remote editor
prompts to decide what to upload. Recheck after making changes.

**Remove Link…** forgets only this association. Links are independent
of saved layouts, so you can still remove one after deleting its
workspace. You can reach them from **Settings ▸ Workspaces ▸
Remote Projects…** or **Window ▸ Remote Projects…**.

### Connect from a terminal

- **The host badge.** A pane connected to another machine shows
  *Remote:* at the front of the window title. It names the host and folder
  when the remote shell reports them (shell integration installed there),
  and the destination you typed when the connection came from the connect
  sheet; otherwise it says the pane is remote without knowing which host.
- **Reconnect.** When an `ssh` or `mosh` session ends, **Reconnect to Host**
  runs the same command again, as a new connection.
- **A connection that hangs.** An `ssh` waiting on a network that went away
  has not ended, so there is nothing yet to reconnect. **Shell ▸ Terminal and
  Connection ▸ Kill and Reconnect to Host…** (also in the command palette) asks
  first, since a hung connection and an idle one look the same from here, then
  ends it and runs the same command again. What it was running on the other
  machine may stop, and the output above is cleared.
- **Connecting.** The toolbar's globe button opens **Connect to Host**, a
  sheet with a **Terminal / Files (SFTP)** switch: a terminal over SSH, or
  the file browser. Type the host — a name, an address, `user@host` or an
  SSH alias. The host field, mode switch, suggestions and buttons use rounded
  glass surfaces. Only the host list scrolls. In a small window it gets
  shorter when you expand **Advanced** to enter a user, port or private key.
  Leave these fields empty to use your `~/.ssh/config` and OpenSSH's
  defaults. A chosen key is offered first, and other keys in `ssh-agent` are
  not tried. The sheet lists recent connections and the `Host` names in
  your `~/.ssh/config`. Each recent shows the destination, including any
  user and port you entered, with the key name and last use when available.
  Hover over a row to see the defaults. The list identifies and leaves out
  hosts that only take git (`github.com` or a `Host` with `User git`). Type to narrow
  the list, click one (or use ↑ and ↓ from the host field) to fill the
  fields, double-click or press Return to connect. A terminal connection
  joins the recent list once it is established — a host that refuses you,
  or has no shell, does not. Hover over a recent host and click ✕, or
  right-click it, to forget it; Settings ▸ Privacy & Security ▸ Recent
  Hosts clears them all.
  SSH connects in the focused terminal pane of the window that opened the
  sheet, replacing that pane’s session and clearing its previous output.
  With close confirmation enabled, Corta asks before replacing a session
  with a running job or a live SSH connection.
  Select **Connect in a new window** for a separate
  window; without an available terminal window, a new window opens.
- **This pane's files.** Opened from a pane connected to another machine,
  the sheet offers that host's files first; press Return or **Browse
  Files** to open them.
- **Browse Remote Files…** opens an SFTP browser for the pane's host: list,
  upload, download, rename and delete. The first connection to a host asks
  you to confirm the host name. Transfers resume after an interruption and
  never overwrite a file without asking.
  A folder download stops if a name conflicts with a `.corta-part` staging
  file, preserving the existing file. Choose a separate destination or resolve
  that file individually; a folder-wide overwrite cannot consume a partial.
- **In the browser**, as in Finder: ⌘[ and ⌘] go back and forward, ⌘↑ to
  the enclosing folder, ⌘R refreshes, ⇧⌘G (or a click on the path) types a
  path, ⇧⌘N makes a folder and ⇧⌘. shows hidden files. Click a column title
  to sort. Right-click a row for its actions; double-click a folder to open
  it. Drop files or promised files from another app on the listing — or on a
  folder row — to upload them; while you drag, the listing (or the row) is
  outlined and says where
  the files will go. Incoming promises are received before upload; failed
  receptions are reported in the listing. Corta removes its private incoming
  copies after successful uploads; failed copies remain for Retry until the
  browser closes. Drag a file out to Finder to download it; the download starts
  when you drop, not while you hover, with a row under Transfers. Transfers are under
  the toolbar's arrows button, with speed, time left and Show in Finder.
  For folder transfers, expand the row to see why items were skipped or
  left in place. Counts cover the whole folder, with up to three examples
  per group. Results stay in Transfers through refreshes until you clear
  finished transfers or close the browser.
  Directories with more than 2,000 visible items are split into pages. Use
  the arrows or the page number at the bottom to jump between pages. A
  refresh keeps your page and any selected items still visible on it.
  Choose **⋯ ▸ Filter this directory** (⌘F) to match part of a name,
  ignoring case. Corta filters the whole loaded directory before sorting
  and paging, without contacting the server. Hidden files follow ⇧⌘.
  The status line counts all matches. Selection and Select All apply to
  the current page. Clear the text or press Escape in the field to return
  to your previous page. Opening another folder resets the filter.
- **Editing a remote file.** **Edit** in the browser — or ⌘-clicking a
  `path:line` in a remote pane — downloads a copy and opens it in your
  editor. Set **Settings ▸ Terminal ▸ Open File Command** first, using an
  absolute editor executable and `{file}`, `{line}`, `{column}` placeholders
  ([examples](CONFIGURATION.md#following-a-file-reference)). Corta checks
  that setting, and that its executable exists, **before** it connects or
  downloads anything: with no editor configured the message says so and its
  **Open Settings** button opens that page, and a command whose executable
  is missing names the path. Corta never hands a remote copy to the system
  default application. Uploading your
  changes is a separate, explicit step, and Corta
  checks first whether the remote file changed meanwhile. Files over 64 MiB
  are not copied this way; download them from the browser, which shows
  progress and can cancel. Edit restarts an interrupted managed download
  from the beginning.
- **Review local copies.** Open **Privacy & Security ▸ Local Data** in Settings.
  **Refresh** (⌘R) counts temporary drops and tracked remote edit copies.
  **Show in Finder** locates each kind. Drop usage counts staging folders
  and allocated bytes. Remote usage counts local file sizes. A failed
  measurement shows **Unknown**. Pending review includes changed files,
  dismissed edits that still differ, conflicts and unverified content.
  Expand the pending count to see the hosts and paths.
  **Clean up safe copies** previews the remote edit copies eligible for
  local removal, their estimated size and how many are excluded. Confirm
  to recheck them and see how many were removed or skipped. Only unused
  copies matching the last download or upload qualify. Corta protects
  copies launched in an editor for the rest of this run. Cleanup makes
  no connection and leaves the server untouched. Background cleanup uses
  the same checks after 30 days without an open or change, subject to
  [work limits](SECURITY.md).
- **Names.** A remote name holding control, right-to-left or zero-width
  characters shows them as `�`, and a download saves them as `_`, so a name
  cannot pass for another one.

When the server asks for a password, a key passphrase or a one-time code,
or when a host is new and its key needs your decision, the browser asks in
a dialog on its window and hands your answer to OpenSSH; nothing is saved,
so a reconnect asks again. **Cancel Connection** in the password dialog
ends only that window's connection attempt and returns to the host field.
Other windows connecting to the same host keep their own prompts. **Cancel** on a key's passphrase skips that key,
and ssh goes on to the next way of signing in. The host-key dialog shows
the fingerprint and defaults to Cancel. A key held by `ssh-agent` or the
keychain, or an existing `ControlMaster` connection from your terminal,
signs in without asking.

Through a `ProxyJump` or `ProxyCommand`, a question can come from a machine on
the way rather than the destination. Its dialog says so in its title, and its
host-key advice says the fingerprint is not the destination's: check who is
asking before typing the destination's password there.

A connection that fails says why in a sentence — the password or key was
not accepted, the host did not answer, its host key is unknown or changed,
the server offers no SFTP — with ssh's own words under **Details**, and
offers **Try Again** or **Edit Connection**. A host that says nothing is given
up on after 30 seconds per step of connecting; the time a sign-in dialog is on
screen does not count. After connecting, directory loads and capacity checks
also time out and offer a fresh connection when the server stops answering.

A transfer's row can be cancelled at any point, including while it is still
looking at the destination. Cancelling a resumed transfer keeps its partial
file. Before appending to it, **Retry** compares the saved bytes with the
source. This can take time for a large file and may require reading a
remote partial upload. If the comparison finds different bytes, keep both
files by choosing a new name or explicitly replace the partial to restart.
If a replacement and its rollback both fail, check the reported locations
of the old and new copies before trying again. A row whose local disk does
not answer within five seconds fails with **Retry**, and the window stays usable.
Closing the browser while transfers are active asks whether to cancel them.

Remote-edit uploads compare remote content as well as size and modification
time and send the private snapshot you approved. If you save another local
edit after the approval prompt, Corta asks for a new decision; saves during
an upload remain pending. After a connection failure, the next edit or
upload connects again, and a failed upload keeps its pending decision. A
re-download that fails says so and asks about the conflict again, with the copy
untouched; a save made while one runs is kept instead of the download, and is
offered as a new edit.
Once connected, an operation that has not finished after 120 seconds is
stopped and the upload offered again, so a stalled connection cannot hold
an edit forever.
Preserve undecided local edits before deleting application data. See
[data-at-rest policy](SECURITY.md#5-data-at-rest).

## Images in the terminal

Programs that speak the **kitty graphics protocol** can show images inline:

```sh
kitten icat --transfer-mode=stream picture.png
```

Images scroll with the text, stay in the scrollback, and are removed by
Clear Screen or Clear History along with the text around them. Inside a
program's scroll region — a full-screen program's pane, say — an image moves
with the region's text and is cropped where it scrolls past the region's edge.
An image may be up to 8192 pixels on a side and 16 million pixels in all. Other tools
that support the protocol, such as `timg` or `chafa`, can use it too, as
long as they send the image itself: Corta refuses by design to read a file
path a program names, and animation is not supported. A picture larger than the
pane is scaled to fit it.

<a id="simulators"></a>

## Create a device and find apps

**Check the target.** Each window selects its own device. Changing the selection leaves a pending boot running. Drop a simulator `.app` or an Android `.apk` on the matching preview to install it and attempt launch. Check the app name, identifier and device before confirming removal. Uninstalling deletes the app’s data too.

Use **Inspector** to test appearance, text size or a simulated location. Wait for the change to finish and verify the result in the guest. A failed request can be retried.

For an iPad, the selected Xcode must offer an installed iOS runtime and a compatible iPad model.

In View, choose **Toggle Simulator Sidebar**. Select a device or use **New Simulator**. For Android, check the API level, architecture and image variant before creating the device.

Open **Installed Apps** on a running device and type part of a name or identifier. Clearing the search keeps the field ready for typing. Use **Refresh Apps** after installing an app.

## The command palette

⇧⌘P opens the command palette: every command Corta has, searchable by
name, with its shortcut beside it. Type a few letters and press Return.
Letters match in order, not necessarily together (`spr` finds Split Pane
Right); a group's name (`panes`) or a command's configuration name
(`new-tab`) finds it too. Commands you ran recently are listed first.
A search also matches saved workspace names and folder segments. Choose
a project to return to its live window or reopen its saved layout.
Clicking another window closes the palette and leaves that window in front.
It is the quickest way to reach the commands that have no default shortcut.

Group headings label the results. When an arrow key changes the selection, Corta asks VoiceOver to announce the new result and any assigned shortcut. Keyboard focus stays in the search field.

## macOS integration

- **Open a folder in Corta.** Control-click a folder in Finder and choose
  **Services ▸ New Corta Window Here** (the development build's is **New
  Corta Dev Window Here**). `open -a Corta ~/project` from another terminal,
  or dropping a folder on Corta's Dock icon, does the same, whether Corta is
  running or not. Each folder opens a window of its own whose shell starts
  there, up to ten at once. A file, a missing folder or one you cannot read
  opens nothing, and Corta says why. Opening a folder never runs a command.
  If the item is not in Finder's menu, turn it on in **System Settings ▸
  Keyboard ▸ Keyboard Shortcuts ▸ Services ▸ Files and Folders**.
- **Services.** Selected terminal text is offered to the **Services** menu.
- **Secure Keyboard Entry.** **Shell ▸ Secure Keyboard Entry** stops other
  applications from reading your keystrokes while Corta is in front — for
  typing passwords. A lock in the title bar shows when it is actually on.
- **VoiceOver and other accessibility clients** read the terminal's text and
  follow the focused pane. Text and selection changes are announced to
  whichever client is listening — VoiceOver, Voice Control, Switch Control, a
  braille display, a third-party screen reader or the Accessibility
  Inspector — and the text is then read on request, not pushed.
  With shell integration, a finished command's output is announced once:
  short output in full, long output as a one-line summary, and a failure
  with its exit status. Typing at the prompt is not announced again, and
  a pane scrolled into history or running a full-screen program stays
  silent.
- **Clipboard from programs.** Off by default. With
  `allow-clipboard-write = true`, a program — including one inside `tmux`
  or over `ssh` — may put text on your clipboard (OSC 52). Nothing may read
  it back.

## Speed and battery

Corta does the fast thing on its own; nothing here needs a setting. This is
what it does, so you know what to expect.

- **Typing requests the panel’s full refresh rate.** While you type, paste or
  compose with an input method, Corta asks for the display's maximum frame
  rate — 120 Hz on a ProMotion panel — and lets it settle a second after the
  last key. Low Power Mode, an inactive window and thermal pressure lower the
  ceiling again when you are not typing; critical thermal pressure always
  does.
- **Full screen with one pane can reduce latency on macOS 27 or later.** Corta
  then presents its frames straight to the display, skipping the window
  server's compositor: about one frame less from keypress to glass on the
  measured Mac. A split, the find bar or anything else drawn over the text
  brings the compositor back while it shows. On macOS 26, every window uses
  the classic-queue copy path as a compatibility measure for a WindowServer
  crash (#380); the latency figures above were not
  measured on that OS. (`CORTA_DIRECT_FULLSCREEN=0` in the launch
  environment disables the full-screen changes, but not the macOS 26
  compatibility path.)
- **Output reading and display have separate paces.** The PTY reader
  continues parsing while the screen presents the latest state at the
  display's pace. [Performance §5.33](PERFORMANCE.md#533-terminal-v2-measurements)
  gives separate V2 measurements for parsing, PTY input and rendering.
- **Scrolling and full-screen programs redraw only what changed.** vim, less,
  tmux and a status line scroll by shifting what is already drawn.
- **Scrollback is compressed in memory.** With 100,000 lines resized from
  120 to 140 columns, the median physical footprint of the benchmark
  process five seconds after recompression fell from 277.0 MiB to 10.7 MiB
  in V2. Actual memory use depends on the text and window size.
- **Idle means idle.** A blinking cursor is animated by macOS rather than
  redrawn by Corta, an idle shell causes no periodic wakeups, and a window
  that is covered or minimized stops drawing entirely.
- **Hidden panes yield.** Two seconds after a pane is hidden — another tab,
  a minimized window — its output is read at background priority, so it
  does not compete with what you are looking at. Nothing is lost, and
  typing or pasting into it restores full priority at once.

[Performance](PERFORMANCE.md) has the measurements and how they were made.

## Settings and the config file

All settings live in one text file, `~/.config/corta/config`. **Corta ▸
Settings…** (⌘,) edits the same file, and editing the file by hand is just
as supported:

Settings is a sidebar of categories, the way System Settings is laid out:

- **General** — [App Language](#language) (`app-language`), the new-window size, restoring windows, confirming close,
  panes (*Keep panes equal in size*, *Split along the longer side*),
  notifications and agents (program notices, agent status, more agent
  programs, long-task notifications) and updates.
- **Appearance** — light or dark, the font, size and a live preview,
  cursor shape and blinking, the optional bottom status bar and local host
  details.
- **Themes** — each mode's theme, and graphical theme editing.
- **Terminal** — scrollback, the command-history limit, ambiguous-width
  characters, the bell, search defaults, shell suggestions and marks, the
  open-file command and shell integration.
- **Keyboard & Mouse** — input-source indicator modes and colours, Option as
  Meta, the paste warning, how links open, the modifier that selects text
  while a program owns the mouse, copy on select and focus following the mouse.
- **Shortcuts** — every command's key; a reset arrow appears beside one you
  have changed.
- **Connections** — Connect to Host, server environments and saved presets.
- **Workspaces** — saved layouts and remote projects.
- **Simulators** — Android resource profile, CLI permission limits and optional agent instructions.
- **Privacy & Security** — clipboard writes from programs (OSC 52), Secure
  Keyboard Entry, the directory history, recent hosts and the space dropped-file
  copies take.

These controls edit the same config file. Custom theme colors can be edited
graphically or through the file.

The window toolbar's globe button connects to a host, for a terminal or
for its files: a sheet on the window with the host — it may be a config
alias — and the user, port and private key under Advanced, suggesting
recent and configured hosts; an empty user, port or key respects OpenSSH
configuration. From a remote pane it offers that host's files first
([Remote work](#remote-work-ssh-and-sftp)).

```ini
theme = corta
appearance = auto
font-size = 14
scrollback-lines = 20000
notify-on-long-task = true
bind.equalize-panes = ctrl+cmd+e
```

Most settings apply at once; a few (window size, scrollback length) apply
to the next window or session. [Configuration](CONFIGURATION.md) lists
every key, its default and when it takes effect.

## Keyboard shortcuts

Change any shortcut with `bind.<command>` in the config file; an empty value
removes it, and the keystroke then reaches the program in the terminal:

```ini
bind.equalize-panes = ctrl+cmd+e
bind.close =
```

**Help ▸ Keyboard Shortcuts** shows the ones in effect in aligned columns;
commands without a binding are labelled **Not Set**. The terminal context
menu shows the same configured shortcuts.

For a [two-stroke shortcut](CONFIGURATION.md#two-stroke-terminal-shortcuts),
add `sequence.split-right = ctrl+cmd+k > r`. With the terminal focused,
press ⌃⌘K then R within 1.25 seconds. Esc cancels. The first stroke needs
⌘ and must be free of existing shortcuts. The ordinary ⌘D still works.
Input-method composition and keyboard copy mode take precedence.

The **Shell** menu keeps splitting, reopening and Clear Screen directly
available. Other tools are grouped under **Move Focus**, **Commands and
Output**, **Working Directory**, **Pane Layout**, and **Terminal and
Connection**.

The defaults, as of this version — [Keyboard shortcuts](CONFIGURATION.md#5-keyboard-shortcuts)
is the authoritative list:

| Command | Shortcut |
| --- | --- |
| New Window / New Tab | ⌘N / ⌘T |
| New Private Window | ⇧⌘N |
| Quick Jump… / Jump to Next Waiting Pane | ⇧⌘J / ⌥⌘J |
| Close | ⌘W |
| Split Pane Right / Down | ⌘D / ⇧⌘D |
| Move Focus | ⌥⌘ + arrow |
| Resize Pane | ⌃⌘ + arrow |
| Move Pane | ⇧⌥⌘ + arrow |
| Zoom Pane | ⇧⌘↩ |
| Reopen Closed Pane | ⇧⌘T |
| Bigger / Smaller / Actual Size | ⌘= / ⌘− / ⌘0 |
| Find… / Find Next / Find Previous | ⌘F / ⌘G / ⇧⌘G (Find Next and Previous are fixed) |
| Copy / Paste / Select All | ⌘C / ⌘V / ⌘A |
| Compose Text… | ⇧⌘E |
| Scroll a page / to the top or bottom | ⇧PageUp, ⇧PageDown / ⇧Home, ⇧End |
| Previous / Next Command | ⌘↑ / ⌘↓ |
| Previous / Next Failed Command | ⇧⌘↑ / ⇧⌘↓ |
| Export Text… | ⇧⌘S |
| Clear Screen | ⌘K |
| Settings… | ⌘, |
| Switch Workspace… | ⌥⌘P |
| Switch to Previous Workspace | ⌥⌘B |
| Command Palette… | ⇧⌘P |

Other commands such as Equalize Panes, Clear History, Reset Terminal,
Browse Remote Files… and the working-directory commands
have no default key and are one search away in the command palette.
[Keyboard shortcuts](CONFIGURATION.md#5-keyboard-shortcuts) has the full
table with each command's `bind.` name.

## When something goes wrong

[Troubleshooting](TROUBLESHOOTING.md) covers what you see when something
fails and how to fix it — a download macOS will not open, a font that is
refused, a shortcut that does nothing. [Features and limitations](FEATURES.md)
lists what Corta does not do yet. Report anything else on
[GitHub Issues](https://github.com/noah-qin/Corta/issues/new/choose).
For usage questions, go to [Discussions → Q&A](https://github.com/noah-qin/Corta/discussions/categories/q-a),
or ask in `#help` on the [Discord](https://discord.gg/QNdWfdwr7j).

## Coding-agent state and program notifications

Use **Shell ▸ Commands and Output ▸ Send Selection to Agent Pane** or
**Send Last Command Output to Agent Pane** to share terminal text, including
from an SSH pane. Both commands also appear in the command palette. Corta
finds agents by their foreground process in the current window, including
other tabs, and asks which pane to use when several are running.

Review the text before adding it, even when there is only one agent.
**Include source** is selected each time. Its header names the source pane
and shows the host, directory, command and exit status when available.
Choose **Body only** to remove that header. Anything already in the output,
including paths and commands, stays in the preview. Both options keep the
code fence and mark omissions in long output, retaining up to the first
8 KiB and last 24 KiB at line boundaries.

Press **Esc** to cancel or **Return** to **Add to Draft**. The agent pane’s
compose field opens with the text appended after any existing draft.
Review or edit the draft, then press **⌘Return**
to paste it into the agent’s input. Submit it from the agent’s own prompt.

**Claude Code is the CLI Corta's task-state support was developed against.**
It was acceptance-tested with the installed **Claude Code 2.1.310** on macOS
arm64; this is not a compatibility guarantee for all Claude versions.

**Codex 0.166.0 was checked reporting its own task state, through the same
general parser.** Corta has no Codex-specific state handling; Codex appears
only in the built-in process-name and icon lists. Checked on 2026-11-05, hooks
turned off: Codex sends OSC 7501 by itself, labelled `app=codex`, and does not
wait for a probe. Corta recorded idle, working and done, and Waiting for you
(kind `permission`) at an approval prompt; the tab showed the Codex icon and the
matching status dots. That is one version and those states, not a guarantee for
other Codex versions. Its permission wait also showed in the Agents list, and
the jump to the next waiting pane worked. The Dock count and notifications have
not been checked against Codex.

Gemini CLI, Antigravity CLI, pi, Kimi, Grok Build, Qwen Code, OpenCode and Aider have no
dedicated task-state adapter in Corta. Generic notification/progress protocols
remain available to any program; process detection is not a full agent
integration. See the
[compatibility scope and verification limits](CONFORMANCE.md#cli-signal-compatibility).

By default, agent panes distinguish Working (accent colour), Waiting for you (orange),
Done (green), Failed (red), Idle (grey), and State unknown (a hollow grey dot)
on their tab. Idle means no active turn is reported, including before
work starts or after it stops; only an explicit `done` means completion.
A progress ring follows OSC 7501 or OSC 9;4 reports. The Dock counts waiting
panes and shows aggregate progress. Open the command palette or Window →
Agents to find every agent pane across windows; choosing an entry focuses it,
including hidden tabs and panes hidden by another pane's zoom. Labels show
the workspace, tab and pane in order, such as **Dev › Build › Pane 2**.
Ordinary windows start with the tab. Panes waiting for
you lead the list, in the order they began waiting, and the rest follow by
urgency: failed, working, unknown, done, idle. Each waiting entry includes the
time since the pane joined the queue. The label updates when the list is built
or agent status changes, and starts over when the pane joins again.

In the command palette, move to a waiting entry with the arrow keys to see
a read-only preview below its title. It shows up to the last ten non-blank
rows of the pane's current screen, with up to 100 terminal columns per row.
Press Return to focus that pane and answer there.

Window ▸ Jump to Next Waiting Pane (⌥⌘J), also in the command palette,
cycles through blocked panes in arrival order and wraps at the end.
A pane with several blocked subtasks counts once. Leaving blocked or closing
removes it; entering again puts it last. If your pane is outside the queue,
the command goes to its first pane; if yours is the only waiter, it stays put.
An empty queue or `agent-status = false` disables the command. The queue lives
only for this run, and status changes never move focus automatically.
In the palette the agents are listed first while browsing and after matching
commands while searching, and Return still runs the highlighted command:
move to an agent with the arrow keys to jump to it.
Several agents in one pane are shown by their most urgent state. Status and
application names are reported by the program, not verified identities.

**Waiting for you comes only from an agent.** Any bytes a pane prints can carry
a wait report: a file shown with `cat`, a remote host, the body of a `curl`.
Corta raises Waiting for you (the orange tab, the Dock count, the attention
notice and the ⌥⌘J queue) only while the pane's foreground program is an agent:
one of the built-in names below, or one you add with `agent-processes`, when
the wait arrived. An agent started through a wrapper (`caffeinate`, `npx`,
`op run`) counts, and so does one installed with npm and run by `node`; a
script that is merely named after an agent does not. Any other
program's wait shows as State unknown, labelled Unverified in the Agents list,
and raises nothing. Answering the status probe is not proof: the same bytes
can send it. A pane running `ssh` cannot name the program on the far end, so a
wait reported over SSH shows as Unverified too, Claude Code's included, and so
does one from inside tmux, screen, `docker exec` or mosh; their other states
still show. Adding `tmux` or `docker` to `agent-processes` would make every
program run there count as an agent, so it is not a fix.
Generic OSC 21337 metadata can decorate the current state with an indicator
colour and a status label when its task title is empty. Without a task state,
its label remains State unknown. `status-color` is retained metadata; native
tab and menu text use the system colour. Claude Code 2.1.310 does not enable
this metadata channel.

Claude Code's OSC 7501 status probe needs no setting in an ordinary interactive
session. It requires Claude Code 2.1.295 or later; Corta's checked reference
is 2.1.310, not that entire version range. Status does not pass through tmux
by enabling `allow-passthrough`: Claude probes tmux itself. Claude's background
sessions do not report OSC 7501 even while attached; these differ from a
hidden Corta pane running an interactive session. Unset
`CLAUDE_CODE_DISABLE_TERMINAL_TITLE` to allow probing and reporting. See
[Anthropic's terminal requirements](https://code.claude.com/docs/en/terminal-config#see-session-status-in-your-terminal).
When a hidden Corta pane
asks permission, asks a question or needs sign-in, Corta posts a fixed message.
For Claude Code's own message text, set its `preferredNotifChannel` to
`ghostty` (OSC 777), `iterm2` (OSC 9), or `kitty` (OSC 99) in Claude's
`settings.json` or `/config` → Local notifications. `auto` does not select a
message channel for Corta. `terminal_bell` sends BEL, `iterm2_with_bell` adds
BEL to OSC 9, and `notifications_disabled` disables Claude's own notification
channel; it does not disable Corta's 7501 attention notices. Corta still
identifies itself as Corta. These Claude-specific protocol details are
based on the checked reference version; availability can depend on the
installed Claude version. Claude's explicit permission notices usually wait
about six seconds without typing; completion reminders usually wait about
60 seconds and require no running background agent. These are separate from
the immediate state reports. See [notification timing](https://code.claude.com/docs/en/hooks#notification).
OSC 9;4 parsing does not mean Claude emits progress in Corta: 2.1.310's
progress channel requires `terminalProgressBarEnabled` and a terminal it
recognises as supporting progress; Corta's normal identity is not selected.

Programs without status support are detected by foreground process name
(claude, claude-code, codex, gemini, aider, opencode, agy, antigravity); add names with
`agent-processes = my-agent,another-agent`. The same list decides whose wait
counts. These panes show State unknown
while the process is active: output and prompt redraws do not prove a task
is working. A return to the shell or a clean process exit means Idle, not
Done; a known failed exit is Failed. Notifications and BEL request attention
without changing the task state. Silence alone does not mean completion.
BEL's existing audible/visual/muted setting is unchanged. A reported shell
command boundary also ends stale status and progress when a crashed CLI
cannot send clear, and a new prompt alone ends Working and Waiting for you, while
Done and Failed stay until the next command. Exit status 130 (or a directly launched session ended by SIGINT) means
interrupted/Idle, not Done; other
known nonzero exits mean Failed. A new reported command clears the old
summary. Without a shell boundary or a session exit, Corta cannot detect a
silent crash from output alone.

`agent-status = false` hides state indicators and the list.
`notify-from-programs = false` disables program and agent-attention notices.
All three of these keys, `agent-processes` included, are in **Settings ▸ General
▸ Notifications & Agents**.
Program messages are labelled as pane messages under Corta's pane name,
limited and cleaned, and coalesced to at most one delivery per five seconds
per pane. While a pane remains in a reported blocked state, a delayed program
notice does not re-alert an already announced wait. A notice arriving before
the first delivery can supply its message instead. macOS notification permission
is required; enable **Badge application
icon** in the app's notification settings for the Dock count. Notification Center may
retain message text and show it on the lock screen. Clicking focuses the pane;
closing or restarting the pane cancels pending program notices. Leaving a
blocked episode cancels its fixed attention notice, while independent
program messages keep their own lifetime. BEL cannot replace pending program
text or re-alert an announced wait. Visibility is checked again before
submission; system delivery after submission remains under macOS control.

## Programs using OSC extensions

Use iTerm2's `imgcat picture.png` (or an animated GIF) to display an inline
image; GIFs show their first frame. Cell, pixel, percent and automatic sizes
are accepted, with aspect ratio preserved by default. Images scroll with the
text; Clear History removes those in history. File downloads are refused.

VS Code's shell integration uses the same prompt and command records as
Corta's hooks. iTerm2 host/cwd reports remain informational for remote hosts.
Kitty programs can set colours and pointer shapes; link hover still shows a
hand. Clipboard writes using OSC 52, iTerm2 Copy or kitty's text-only OSC 5522
subset all require `allow-clipboard-write = true`; reads are always refused.

`printf '\e]1337;RequestAttention=once\a'` requests a Dock bounce when Corta
is inactive. `yes` keeps requesting attention until activated, `no` cancels,
and `fireworks` behaves like `once`. Programs cannot bring the window forward.
The [OSC verdict table](CONFORMANCE.md#osc-verdict-table) records every supported,
ignored and refused family.
