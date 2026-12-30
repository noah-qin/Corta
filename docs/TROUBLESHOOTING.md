# Troubleshooting

[Documentation index](README.md) · [Project overview](../README.md)

🇺🇸 [English](TROUBLESHOOTING.md) · 🇨🇳 [简体中文](i18n/zh-CN/TROUBLESHOOTING.md) · 🇭🇰 [繁體中文](i18n/zh-Hant/TROUBLESHOOTING.md) · 🇯🇵 [日本語](i18n/ja/TROUBLESHOOTING.md) · 🇰🇷 [한국어](i18n/ko/TROUBLESHOOTING.md) · 🇩🇪 [Deutsch](i18n/de/TROUBLESHOOTING.md) · 🇫🇷 [Français](i18n/fr/TROUBLESHOOTING.md) · 🇪🇸 [Español](i18n/es/TROUBLESHOOTING.md) · 🇧🇷 [Português](i18n/pt-BR/TROUBLESHOOTING.md)

What to do when Corta will not install, will not start, or does something
your previous terminal did not. Each entry says what you will see, why,
and the fix — and the last section says how to go back to your old
terminal cleanly if none of it helps, because a report that says "I went
back, and here is why" is one of the most useful things you can file.

If an entry here is wrong or missing, open an issue with the
**Installation blocker** or **Went back to my old terminal** template:
<https://github.com/noah-qin/Corta/issues/new/choose>.

---

## Installing

### "Corta can't be opened because Apple cannot check it for malicious software"

Official releases are Developer ID signed and notarised. A source build
may not be. For a downloaded release, verify its checksum and the image
and app checks below, then report the exact message with the version.

### "Corta is damaged and can't be opened"

The disk image may be incomplete, altered or rejected by macOS signature
validation. First check it against the
`.sha256` file published beside it. Keep both files in the download folder
and replace `x.y.z` with the version you downloaded:

```sh
shasum -a 256 -c Corta-x.y.z.dmg.sha256
```

A mismatch means download again. Every release package is checked against
its sidecar before it is published (`corta-release-check`), so a
mismatch is a reason to stop and download again. If the checksum matches,
check the image and copied app. Replace `x.y.z` with the downloaded
version in all commands, and run them from the download folder:

```sh
spctl -a -t open --context context:primary-signature -v Corta-x.y.z.dmg
xcrun stapler validate Corta-x.y.z.dmg
spctl --assess --type exec /Applications/Corta.app
xcrun stapler validate /Applications/Corta.app
```

Include the release version, macOS error and these results in your report.
Do not bypass Gatekeeper to test a release. Versions through 1.1.8 retain
their original ZIP checksums; use the filename from that release.

### Corta offers to move itself to /Applications

Corta was launched from `~/Downloads` or another folder. It works from
anywhere; `/Applications` is where Sparkle updates and Spotlight expect it.
Say no and it stops asking — or set `suggest-applications-folder = false`
in `~/.config/corta/config`.

Opened straight from the disk image, macOS runs Corta from a
temporary read-only location, so it cannot move itself; it asks you to drag
it into Applications instead. If a newer Corta is already there, it offers
to open that one rather than replace it with the older copy.

### There are two Corta icons in the Dock

Both builds use the same blue icon by default. Only the development build
has a **DEV** badge in the lower-right corner, even with clear or tinted
icons. Finder calls the development build **Corta Dev** and the
menu bar calls it **CortaDev**. Its bundle identifier
is `dev.noahqin.Corta.dev`. It keeps its configuration and state in
`~/Library/Application Support/Corta Dev/`, never in `~/.config/corta/config`
or `~/Library/Application Support/Corta/`, and has no "Check for Updates…"
menu item. Quitting or deleting either leaves the other alone.
Only someone building Corta from source
has one (`CONTRIBUTING.md`, "Developing Corta in Corta").

### "This version of Corta requires macOS 26.0 or later"

Corta's deployment target is macOS 26.0 and it uses Metal 4 and Core Text
APIs from that release. There is no build for
earlier systems, and the project does not plan one (`DESIGN.md` §6).

### "You can't open the application "Corta" because it is not supported on this type of Mac"

From 1.1.0, Corta is built for Apple silicon only — a Mac with an M1 or
later chip (`DECISIONS.md` D21). An Intel Mac cannot run it. **1.0.1** is
the last version for Intel Macs, and it stays available on the
[1.0.1 release page](https://github.com/noah-qin/Corta/releases/tag/v1.0.1):
download `Corta-1.0.1.zip`, verify it and replace the copy in
`/Applications`. An Intel Mac already running 1.0.x is not offered 1.1.0
by **Check for Updates…**, so it keeps working where it is; this message
appears only when a newer archive was downloaded and opened by hand.

To check which chip a Mac has, choose Apple menu ▸ About This Mac: the *Chip* line
names an Apple chip (M1, M2, …) on Apple silicon, and a *Processor* line
names an Intel one.

---

## Simulators

### Creation is unavailable or an app is missing

Check that Xcode has a compatible iOS runtime or the Android SDK has a matching system image. If the device is running, clear the app search, include system apps if needed and choose **Refresh Apps**. **Refresh Devices** reloads the device list.

## Starting

### The window opens blank, or opens and closes

Launch from Terminal.app to see why:

```sh
/Applications/Corta.app/Contents/MacOS/Corta
```

A pane that cannot spawn its shell shows a failure view with a **Retry**
button rather than a blank canvas; if you see a blank canvas with no
failure view, that is a rendering bug worth a report with the console
output.

### The shell is not the one I expected, or has no PATH

Corta spawns `$SHELL` from the environment it was launched with (else
`/bin/zsh`) as a login shell (`-l`), so `~/.zprofile` and `~/.zshrc` both
run. A `$SHELL` that no longer exists falls back to `/bin/zsh`, then
`/bin/sh`, with a notice in the pane saying which rung was taken. If
commands that work in Terminal.app are "not found" in Corta, check what
`SHELL` is in the environment *GUI applications* are launched with
(`launchctl getenv SHELL`): a value set there applies to every app and
outlives the session that set it. `launchctl unsetenv SHELL` and relaunch.

A **preset** (Shell ▸ New Pane with Preset) or `preset.<name>.shell` in
the config file overrides this per pane.

### Corta restored yesterday's windows and I did not want them

`restore-windows = false` in `~/.config/corta/config`, or uncheck it in
Settings ▸ General. A restore that crashed the app is not retried: the
saved arrangement is dropped and one fresh window opens.

### Settings says the configuration file did not answer in time

The file, or the folder it is linked into, is on a disk that has stopped
responding, often a network mount. Corta waits at most a second, keeps the
settings it already has, refuses to save rather than write over a file it could
not read, and tries again every few seconds; a menu change says it could not be
saved. Once the disk answers, this clears by itself.

### Settings says it can't read the config file

`~/.config/corta/config` exists but is not UTF-8 text — usually a byte
saved by an editor in another encoding — is larger than 1 MiB, or you
cannot read it. Corta keeps
the settings it has and refuses to write the file, because writing would
replace everything in it. Re-save the file as UTF-8 (or remove the bad
line); Corta picks it up as soon as it reads again. Shell integration does
the same for an rc file it cannot read: it reports it and leaves it alone.

---

## File drops

### A drop waits, reports failure, or fills no paths

Corta only checks types while you hover. Releasing the drop requests the files;
cloud files and promises from apps such as Photos or Mail may take time. A
120-second deadline stops waiting and shows a warning. A partial reception uses
only completed files; late results never fill additional paths. Retry missing
files separately. No drop presses Return for you. A new drop on a pane replaces
one still arriving there, and a warning says the earlier one was cancelled; drop
it again once the new one has filled its paths.

If the session or foreground process group changed during reception, Corta
refuses to fill any paths. Wait for the intended prompt and drop again. Corta's
own SFTP rows are deliberately refused by panes; download a file to Finder
first. The SFTP upload target accepts only drags from outside Corta.

### A path I dropped earlier no longer exists

Files only another app can supply, such as a Photos or Mail attachment, arrive as
temporary copies. A copy goes when its pane closes, with its tab or window, when
Corta quits, or automatically after 24 hours once released (checked at launch,
hourly in the background, and on new drops). Empty staging folders are removed
automatically, and the first launch after an update removes copies older versions
kept. Its path then stops working everywhere: in a program still running, wherever
you copied the path, in the scrollback and in your shell history. ⇧⌘T brings a pane
back without its copies. To keep such a file, copy it elsewhere first. A file
dropped from Finder is used where it is and is never removed.

### Dropped-file copies take disk space

**Settings ▸ Privacy & Security ▸ Local Data** shows the space and offers **Clean
Now…**, which keeps only what is being received or uploaded. Space may not come
back at once while another program has a file open or a system snapshot holds it.

If Corta crashed or was uninstalled and will not be opened again, nothing will
clean up, and these folders can be deleted by hand once Corta has quit:
`~/Library/Application Support/Corta/DroppedFiles/` and
`~/Library/Application Support/Corta/SFTPDragStaging/`. Development builds use
`~/Library/Application Support/Corta Dev/ApplicationSupport/` in place of the
`Corta` folder, and a launch with `CORTA_STAGE_DIR` uses
`<stage>/ApplicationSupport/`.

SFTP upload copies are removed after a successful upload. Failed ones stay for
Retry until the browser closes, then are removed (or expire after 24 hours once
released). Empty `DroppedFiles/` and `SFTPDragStaging/` folders are removed
automatically once the last copy is gone.

## Typing and rendering

### Clear Screen leaves only a cursor, without a prompt

Update Corta if ⌘K erases a waiting prompt. With shell integration and a
ready prompt-end marker, Clear Screen now keeps the displayed prompt and
unsubmitted input, including its editing cursor. It does not send Return,
Control-L or any other input. Enable shell integration for a shell without
prompt markers; standard local zsh sessions load it automatically with the
bundled suggestions. The shell's own Control-L redraw remains an alternative
when configured by that shell. An alternate-screen program or a multiline
editor whose prompt is already in history is deliberately left intact.

### Directory suggestions stop after a folder ending in `/`

Only subdirectories are candidates; a directory containing only files has no
next directory suggestion. Type part of a child folder name or press Tab
again when candidates are visible. Tab fills the path without executing it;
Return runs `cd`. Hidden folders need a dot prefix. If a known child folder
is missing, check access to that directory and compare with native shell
completion after disabling `directory-completion`. Report the exact path
shape and shell if the difference persists.

### Command History opens away from the terminal

Close and reopen it in the current Corta build. It opens centered over the
window that invoked it and is constrained to that display's usable area; it
is not positioned at the center of the whole screen. About Corta is the
exception on purpose: it opens in the middle of the display, as other apps'
About windows do. An already open window keeps the position you chose.


### Tab does nothing in Claude Code's slash-command menu

Fixed in 1.0.0 (B02); v0.1.1 has the bug. If it recurs
on a newer build, report it with the Claude Code version: the fix is in how
`insertTab(_:)` from a candidate window reaches the child, and a new
candidate UI could route it differently.

### ⌥ types `é`, `ø`, `–` instead of acting as Meta

That is the macOS default and Corta keeps it. Set `option-as-meta = true`
to make ⌥ send `ESC` + key, the way a PC keyboard's Alt does. Special
keys (arrows, function keys) carry ⌥ as the xterm modifier either way.

Set `left-option = meta` and `right-option = text` to keep one ⌥ for
accents. A side set to `inherit` or an unidentified key follows
`option-as-meta`.

### A shortcut does nothing

Global recall is off by default. Try an unused shortcut such as
`recall-hotkey = alt+space` with an ordinary window open and its dialogs
closed. For a two-stroke shortcut, focus the terminal, finish any input
method composition and press the second key within 1.25 seconds. Check both
strokes for conflicts.

### Some iTerm2 or Ghostty settings are missing

Press ⇧⌘P, choose **Import Terminal Settings…** and open a regular file
of at most 1 MiB. The preview lists skipped settings and conflicts. Corta ignores
shell commands and includes. **Undo Terminal Settings Import** works for the
latest import until you quit or edit the file. For missing glyphs, run
**Font Diagnostics…** in the affected pane.

### Colours or `TERM` look wrong over ssh

Corta announces `TERM=xterm-256color` deliberately (`docs/DECISIONS.md`
D08). Sharing that TERM value does not imply full xterm compatibility. Check
the remote environment with `printf '%s\n' "$TERM"` and compare a minimal
reproducer; [Conformance](CONFORMANCE.md#42-external-suites) records supported
sequences and the remaining failures.

### A glyph is drawn smaller than its neighbours

A character the chosen font lacks comes from PingFang SC or Apple Color
Emoji. A fallback glyph can be scaled to stay inside its terminal cells, so
its visible size can differ from neighbouring glyphs. Adjust the font size
in **Settings ▸ Appearance** and compare the preview. If a glyph is clipped
or misaligned, report its text, font, font size, display scale and a
screenshot.

### The font I set is not the one drawn

`font-family` names a family, not a face (`JetBrains Mono`, not
`JetBrainsMono-Regular`). Corta uses it only if it is installed and its
regular, bold and italic faces advance the same width across printable
ASCII; otherwise it draws System Monospaced and **Settings ▸ Appearance**
shows a Font Status row saying which check failed. A font installed while
Corta runs appears in the list straight away; Retry re-checks the
configured one.

Chinese, Japanese or Korean drawn in a different font from the one under
**CJK font** (`font-family-cjk`) means that family is not installed or has
no CJK characters; the line under the menu says so, and the system
language's font draws instead. A character the chosen font lacks also
comes from the system language's font. The CJK font is unused while **Use
other fonts for missing characters** is off.

### Images from `kitten icat` do not show, or show in the wrong place

Corta implements the Kitty graphics protocol's direct (in-band)
transmission in RGB, RGBA and PNG. File-based transmission (`t=f`, `t=t`,
`t=s`), animation frames and Unicode-placeholder placement are not
implemented, and the file-based ones will not be: a remote stream naming
a local file to read is exactly what the threat model rejects
(`SECURITY.md` §1). Try `kitten icat --transfer-mode=stream picture.png`
to request direct transmission explicitly. An image must fit the 8192-pixel
per-side and 16-million-pixel limits; invalid or oversized images are refused.

### Empty Return draws a green or red command marker

An empty Return is not a command, and current integration hooks record
none. A startup-file block installed by an older Corta can still report
one: open **Settings ▸ Terminal ▸ Shell Integration**, choose **Update**,
then open a new shell. Existing shells keep the old functions until they
restart, and markers already drawn stay. Only the marked Corta block in the
startup file is updated. Standard local zsh sessions using the automatic
hooks get the bundled version when a new shell starts.

---

## Behaviour that differs from other terminals

### Clicking a link did nothing

Output changed the text under the pointer after the tooltip appeared. A click
opens only what the tooltip names, so the tooltip was brought up to date
instead. Read it and click again.

### My draft did not reach the agent

If you cancelled the warning or the session rejected the paste, reopen
**Edit ▸ Compose Text…** in the same pane. Use **Append Unsent Text** if
you already started another draft. Check the destination and text before
pressing ⌘Return again. Once the paste enters the queue, Corta clears
the draft. Check the agent’s input before retrying to avoid duplicates.

### A paste says "Not pasted — that's more than 4 MiB"

The limit is fixed, and nothing was sent. Write the text to a file and have the
program read that, or paste it in parts. A paste this size through a terminal
takes seconds even when it is allowed.

### A private window was not restored

⇧⌘N opens a private window. It stays out of restoration, shared search and
agent transfers. Managed remote editing requires a persistent local copy and
is disabled here. Explicit downloads, shell history managed by other tools
and server logs can persist.

### A checkout, command or output is missing

Open a regular pane in the local checkout and wait for the shell to report
its directory before pressing ⇧⌘J again. Linked Git worktrees need matching
pointers. In **Find in Workspace…**, select **All windows** and clear
filters.

For ⌘I in **Recent Failures…** or `[`, `]` and `o` in keyboard copy mode,
check shell integration. These actions need retained prompt, output-start
and completion marks (OSC 133). Esc exits copy mode without copying.

### Adding a draft did not send anything

Choose a local agent pane in the same window. **Body only** drops only the
source header. Compare the masked preview with the original, hide another
path if needed and check for missed secrets. **Reuse Recent Argument…** adds
a quoted word to the current pane’s draft and skips common credential lines.
Review the draft before pressing ⌘Return to paste.

### Pasting still asks for confirmation

Check **Shell ▸ Terminal and Connection ▸ Server Environments…**. With any production rule, matching
and unverified remote sessions require confirmation even with
`paste-warning = off`. If the destination or foreground job changes, check
the target again before retrying. The managed editor also warns before
uploading to production.

### An SFTP folder download stops at a `.corta-part` conflict

Check for an earlier partial download or two remote names such as `app` and
`app.corta-part`. Overwriting the folder cannot resolve this safely. Keep
the partial and download the affected file separately to a fresh
destination.

### `corta sim list` works but capture fails

After enabling `simulator-cli`, start a new regular shell. In its pane, use
**Shell ▸ Terminal and Connection ▸ Simulator Permissions…** to grant or revoke access. Settings limit
the available choices. Installation also needs control. Processes sharing
the pane’s credential share its 15-minute grant. Restarting the shell ends
it.
For a screenshot, select **Inspect and capture screens**.

### Copying happens as soon as I finish selecting

`copy-on-select` and `copy-on-select-local-only` both default to `true`. Set
the first to `false` to copy manually, or the second to `false` to allow
Universal Clipboard for automatic copies. In regular windows ⌘C uses the
usual clipboard. Private windows disable automatic copies and keep terminal
copies on this Mac. Local apps can still read them.

### A program said it copied to my clipboard, and nothing was copied

Any terminal output could replace your clipboard, so OSC 52 writes are off
by default. Enable `allow-clipboard-write = true` only for trusted programs
such as a remote editor. Private windows always refuse these writes. OSC 52
reads are always disabled.

### Closing a window asks whether I am sure

Something in that window still has a foreground job. `confirm-close =
false` turns the question off everywhere.

### A remote pane's badge says "Remote: host unknown", or a local `tmux` says "Remote?"

The badge names a host from the remote shell's own `OSC 7` report, or —
for a connection opened from the connect sheet — from the destination you
typed there. It never reads one from an `ssh` command line typed at a
prompt (aliases, `~/.ssh/config` names and jump-host chains all read back
wrong) or from the prompt text. Without either, an `ssh` pane says *host
unknown*, which is the truth. To get the host, put the shell integration block from Settings ▸
Terminal into the remote machine's `~/.zshrc` too; it emits the `OSC 7`
the badge reads. A `tmux` or `screen` in the foreground reads *Remote?*
because the session it is attached to may itself be on another machine
and nothing here can tell — it is uncertainty, not an accusation.

### An `ssh` pane stopped responding and Reconnect is greyed out

`ssh` is still running, waiting on a network that went away, so it has not
ended and there is nothing yet to reconnect. Its own `~.` escape ends it if it
is still reading keys. Otherwise **Shell ▸ Terminal and Connection ▸ Kill and
Reconnect to Host…** ends it and runs the same command again, once you confirm.
Corta asks because a hung connection and an idle one look the same from here:
what the old connection was running on the other machine may stop, and the
output above is cleared.

### Browse Remote Files… stays on Connecting, then says it could not reach the host

A connection gets 30 seconds for each step of connecting to answer: ssh's own
connection and sign-in, then the first directory. Past that the window says it
could not reach the host and offers Retry; **Cancel** stops it sooner. The time
a sign-in dialog is on screen does not count, so a slow password is not the
cause. A host that takes longer than that needs a look at the network or VPN:
`ssh -v` with the same user and port in a terminal shows where it stops.
If a directory load stops answering after connection, the browser retires
that connection and shows **Try Again**. Ordinary server errors such as a
directory that was removed stay in the browser as an inline message.

### A transfer failed saying the disk did not answer

Before a transfer starts, Corta reads the local file's details on a thread of
its own and waits five seconds. This means the file is on a volume that did not
answer in that time, usually a network share whose server has gone. The window
stays usable. Reconnect the volume, then use the row's Retry button.
If earlier filesystem calls are all still blocked, a new check may be
skipped until a slot frees up. The row explains that the disk could not be
checked.

### Browse Remote Files… says authentication failed, but `ssh` works in the pane

The SFTP connection asks for a password or a key passphrase in a dialog
on its window; a refused or cancelled dialog ends as this error. Check the
user and port in the form — an alias's own `User` and `Port` apply only
when those fields are empty — and the key, if you chose one: a chosen key
is the only one offered. If no dialog appeared, the server refused every
method ssh could try; `ssh -v` with the same user, port and key in a
terminal shows which.

### Browse Remote Files… says a host key could not be verified

A host seen for the first time asks you to trust its key, in a dialog
that shows the fingerprint. This error means the key *changed* since you
trusted it — a reinstalled server, or someone in between. ssh refuses
that until its old line is removed from `~/.ssh/known_hosts`
(`ssh-keygen -R <host>`); ask the server's administrator first.

### Command History shows "(command text no longer in scrollback)"

The command's text is recovered from the grid, not stored: once its
prompt line has scrolled past `scrollback-lines`, the record keeps its
time, status and directory but the text is gone, and Fill and Run are
not offered for it. Raise `scrollback-lines` if that happens often.

### I cannot scroll back to the beginning of a long run

`scrollback-lines` (default 10,000) is a per-session cap, and it counts
*physical* rows — a 200-column line wrapped at 100 columns is two. Output
older than the cap is discarded as it arrives; the pill at the top says
how far back the viewport is. Raise the cap (up to 100,000; memory is
compressed cold history depends on the text and workload). A stored cell
is 16 bytes before compression, not a resident-memory estimate. A measured
100,000-line, 120-column workload added about 11 MiB of resident memory;
see [Performance](PERFORMANCE.md#56-numbers-by-release). Export output you
need to keep beyond the configured cap.

### Secure Keyboard Entry is on but my macro tool still works

The lock in the titlebar shows when it is *engaged*, which is only while a
Corta terminal window is key and Corta is the active application. In any
other application, and while Settings is key, keystrokes are delivered
normally — that is the point, and it is why the indicator follows the
engaged state rather than the setting.

### A directory proxy icon is missing on a network mount

Corta checks the reported local directory in the background. If the mount is
slow or two checks are already waiting, it leaves the proxy icon absent so
output and keyboard interaction can continue. Check the mount independently;
changing directory after it recovers requests a new check.

### A pane opens in the home folder instead of a network directory

A new pane, or a window restored at launch, starts in the directory it was
asked for only if that directory answers within a short limit. A network
volume that has stopped answering counts as missing, so the pane opens in
the home folder rather than freezing Corta. The same limit applies to
⌘-clicking or hovering a `path:line` reference there: it is not offered as
a link. Reconnect the volume, then `cd` to it or open a new pane there.

### A remote edit copy remains after cleanup

In **Settings ▸ Privacy & Security ▸ Local Data**, press ⌘R and expand the
pending count to check the host and path. Review changes or conflicts before
removing anything. Corta protects files opened in an editor until you quit
Corta, even if you already closed the editor. After relaunching, preview
cleanup again. Only unused copies matching the last transfer qualify.
[Review local copies](USER-GUIDE.md#remote-work-ssh-and-sftp) explains the checks.

### An SFTP preview is missing

Select one regular file. Check that the transfer completed on the same
connection and that macOS has a Quick Look preview for its type. Reconnecting
invalidates old requests.

### An SFTP file seems to be missing

Press Esc in the name filter to restore the previous page. Check ⇧⌘. for
hidden files and press ⌘R to fetch a fresh listing. Filtering searches the
loaded directory across pages, while Select All covers only the visible page.
For a folder transfer, expand its row to check skipped paths and reasons.

### Remote editing asks again after an upload prompt

The local file changed after the version shown by the original prompt.
Approve the new edit explicitly. An older managed entry without a remote
content digest also needs a conflict decision once. A content comparison
can identify remote changes even when file size and timestamp are unchanged.

### Edit says no editor is configured

**Edit** in Browse Remote Files…, and ⌘-clicking a `path:line` in a remote
pane, need `open-file-command`. Corta checks it before connecting or
downloading, so with none set nothing is fetched and no connection is made;
the message's **Open Settings** button opens **Settings ▸ Terminal ▸ Open
File Command**. Enter the editor executable's absolute path with `{file}`,
`{line}` and `{column}` placeholders — for example
`/usr/local/bin/code --goto {file}:{line}:{column}` — then try again. A
command whose executable does not exist is stopped the same way, and the
message names the path. Corta never falls back to the system default
application for a remote copy.

### A remote-edit upload asks again after a long wait

The connection stalled. Once connected, each remote-edit operation has 120
seconds to finish; after that Corta closes the connection and offers the
upload again. Approve it to retry over a new connection. A very large file
on a slow link can reach the limit too: copy it with the SFTP browser
instead.

---

## Appearance and the status bar

### The cursor does not blink

Blinking is off by default: turn on **Blink cursor** in Settings ▸
Appearance ▸ Cursor. It pauses while the pane is inactive, hidden or
scrolled back. A terminal program can change the shape or blinking for
itself with DECSCUSR; Reset Terminal returns to the configured style.

### The status bar shows no network rate, or the wrong one

Rates need two samples, so allow a few seconds after enabling the bar.
`auto` measures one primary interface; when a VPN or several adapters make
that the wrong one, enter the interface name in Settings ▸ Appearance. An
explicit interface that does not exist shows no rate. The bar always
reports the local Mac, also in an SSH pane, and thermal levels are macOS's
classifications, not degrees. A narrow window may truncate the bar; click
it for every selected value.

### The theme editor will not save

An invalid HEX colour disables Save. If the custom theme was changed in
the config file while the editor was open, close and reopen the editor
before saving, so it does not overwrite that edit.

### The interface is in the wrong language

Open Settings (⌘,) and search for `app-language`. Each language appears in its own
language. Select one and quit and reopen Corta. With **Follow System**, check
System Settings ▸ General ▸ Language & Region ▸ Applications.

---

## Mobile simulators

**The preview is blank or input is offset.** On Duo, wait for the new display and check its orientation. If an iPhone Air stays blank after switching to **Slim frame**, try **Screen only**. On iPad, check the corners after rotating. Refresh the bounds before sending taps.

**Did the install finish?** If you changed devices or Android could not identify the installed package, return to the original device and use **Refresh Apps**. Check the identifier before trying again. A request already delivered can take effect.

If a sidebar recording failed to export, click the warning to see its
recovery path. Keep the original device running and use **Retry Recording
Export**. An empty file contains no video. Android can retry an incomplete
transfer if the original device file is available. To start a new recording,
choose **End retry** in the warning details. This keeps the recovery files
but ends the sidebar retry for that recording. Copy any needed files out of
temporary storage before restarting. For a CLI recording, use the original
pane. Play back the file and check the duration, especially the first Android
clip.

**The device indicator is orange.** Hover over the device picker. The
tooltip distinguishes a device still starting up from a running device
waiting for an image. If the CLI reports `SIMCTL_MIGRATION_FAILED`,
Xcode reported a data migration failure, even if the boot process exited
with code zero. Check the Home Screen and retry the action once the
device is ready. Launching an app later does not prove migration succeeded.

**A short Android swipe does not dismiss the app drawer.** The gesture
helper is limited to a focused Pixel or Launcher3 app drawer at 1× zoom.
It checks for a fast downward drag inside the drawer. It does not issue a
Back command. Other launchers, a long press, a reversal, or a failed
launcher check leave the gesture under Android's control.

**The Duo screen goes black or turns again during a fold.** On iOS
27.3 the target screen can still be blank after the hinge stops moving.
In landscape the cover can also show inverted app content before the
system rotates it. Wait for the label to become readable before tapping
or taking a screenshot. An active display ID alone cannot confirm this.
A second consecutive turn followed by a fold can also leave the cover
sideways. This also occurred with the embedded native controls.
If the issue persists, include the starting orientation, hinge position
and runtime build when reporting it.

**Duo is missing from the list.** The picker shows created devices.
Choose **New Simulator…** and select a compatible iOS runtime. Check
`xcode-select -p`, `xcrun simctl list devicetypes` and
`xcrun simctl list runtimes`. The active Xcode must provide the Duo
profile and a compatible runtime. Renaming a regular iPhone cannot add
a second display.

**Fold or Unfold is missing, or the screen looks sideways.** On
compatible Xcode builds, look beside Rotate for Apple's closed, partly
open and open positions. In **Screen only**, the button describes the
next action. Stop recording before changing displays.

The device pose, the panel's axes and an app's supported orientations
can differ. Check the rotation lock and compare the active integrated
display with `result.orientation` in the JSON from
`xcrun devicectl device info displays --device "$DEVICE" --json-output - --quiet`.
On a fresh boot both device orientation fields may read `unknown`.
The panel angle alone cannot tell you which way the phone faces.
On iOS 27.3 we observed a black interval of more than two seconds on
unfold. The app can also turn again after the hinge has closed.
Check the text and camera position before capturing. If the model stays blank after an Xcode update,
try **Screen only**. When display discovery fails, retry after the
simulator finishes booting. Corta does not guess which display to record.

**Android does not fold or rotate.** Check the selected AVD's hinge
sensor and the local emulator controller. A hardware profile without
that sensor has no fold menu. Rotate respects the guest's lock. Choose
**Display options → Lock screen rotation → Use auto-rotate** if you
want to release it. Test in a resizable app.

**Android has no camera hole or uses too much memory.** Check the AVD's
skin and display dimensions. Without matching artwork the offline frame
only draws a camera hole for a recognised circular cutout. An already
running emulator keeps its launch settings. Save your work and stop the
AVD before starting it from Corta with a different [memory setting](CONFIGURATION.md#simulator-testing).
QEMU's host footprint includes graphics and device state.

**The CLI cannot capture or the video shows the old panel.** Check
`simulator-cli` and `simulator-cli-capture`, open a new pane and use the
exact ID from `corta sim list --json`. Stop recording before folding.
Check `corta sim record status --udid "$DEVICE" --json` and use
`record retry` with a fresh output path if export failed. A retry belongs
to the pane that started the capture. Keep that pane open.

**The preview looks soft when enlarged.** Wait for the pinch gesture or
window resize to finish. Android switches to a larger stream when the
panel has more detail. Compare a PNG capture with the enlarged view.
The original resolution of a small AVD limits how far you can zoom.

**A control is missing after launch.** Wait for the first screen to
settle. Check the `source` returned by `inspect`. OCR can misread button
labels and does not expose identifiers. Prefer `find --id` on Android
or when the iOS accessibility helper is available.

## Updating

To [restore the v1.9.2 window layout](USER-GUIDE.md#restore-a-v192-layout), keep both state files.
Deleting application data during uninstall removes the recovery copy too.

### Check for Updates… finds nothing

Corta compares **build numbers**, not version strings, against
`appcast.xml` on the `main` branch. A release that is tagged and drafted
but not yet published is not in the feed; once it is published, the
release pipeline signs and verifies the feed, opens a pull request, waits
for CI and squash-merges it or enables auto-merge. A failed or blocked feed
check can delay delivery, so allow a little while after the release appears
on GitHub. `update-auto-check = false` disables only the daily background
check; the menu item always works.

---

## Going back to your old terminal

[Restore the v1.9.2 window layout](USER-GUIDE.md#restore-a-v192-layout)

Quit Corta before removing its files. Review managed remote-edit copies
for unsaved work before deleting application data:

1. **Shell integration**, if you installed it from Settings ▸ Terminal:
   remove it there, or delete the block between
   `# >>> Corta shell integration >>>` and
   `# <<< Corta shell integration <<<` in your shell's startup file —
   `~/.zshrc`; for bash in `~/.bashrc` and `~/.bash_profile` (or
   `~/.bash_login` / `~/.profile`); or `~/.config/fish/config.fish`. Nothing else
   in that file is Corta's.
2. **Secure Keyboard Entry** releases itself when Corta quits. If Corta
   was force-quit while a window was key and typing elsewhere seems to be
   blocked, launch and quit Corta once; the counter is balanced on the way
   out.
3. **Settings and state**: `~/.config/corta/` (the config file) and
   `~/Library/Application Support/Corta/` (window arrangement, directory
   history and managed remote-edit copies). Delete these only after keeping
   any local edits you still need. The renderer also keeps disposable cache
   files under `~/Library/Caches/dev.noahqin.Corta/`; these can be removed.
4. Move `Corta.app` to the Trash.

Then, if you are willing, open an issue with the
[**Went back to my old terminal**](https://github.com/noah-qin/Corta/issues/new?template=went_back.yml)
form and say what sent you back. It needs no reproduction. A missing feature, a
rendering bug and "it just felt slower" are all answers the project can
act on.
