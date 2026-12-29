# Corta brand assets

The Corta name and icons have separate terms in [NOTICE](../../NOTICE).

| Corta | Corta Dev |
| --- | --- |
| <img src="app-icon.png" width="128" alt="Blue terminal panes"> | <img src="app-icon-dev.png" width="128" alt="Blue terminal panes with a DEV badge"> |
| Release | Debug and Benchmark |

Both builds share the same blue terminal panes and prompt. Only Corta Dev
shows a **DEV** badge in the lower-right corner in every appearance.
The Icon Composer bundles hold the source SVGs and appearance settings.
In clear and tinted modes, the panes and their shadows have lower opacity
so the prompt and badge stay legible. Use the blue export for the website and
README in every language.

## Files

| File                        | What it is                                                      |
| --------------------------- | --------------------------------------------------------------- |
| `../../AppIcon.icon` | Production Icon Composer bundle |
| `../../AppIconDev.icon` | Development Icon Composer bundle |
| `app-icon.png`, `app-icon-dev.png` | Default macOS appearances, 512 × 512 |
| `session-ended.png` | Ended session: the centered glass status panel over dimmed, retained output, from an isolated local-zsh UI fixture |
| `remote-projects.png` | A saved host alias and a remote folder, captured in an isolated development build using synthetic test data |
| `workspace-switcher.png` | Open and closed workspaces with saved folder suffixes, from a staged development build |
| `recent-failures.png` | Two same-named tabs in different workspaces, from an isolated development build with synthetic command records |
| `quick-jump.png` | Quick Jump showing two local worktrees and their branch names |
| `agent-draft.png` | Local draft preview with a synthetic credential masked and source included |
| `native-tab-icon.png` | The tab strip in the titlebar row, with single-pane and split-pane program icons, from an isolated development build |
| `screenshot.png` | Three-pane still from `interaction-demo@2x.gif`, 1920 × 1176 PNG |
| `interaction-demo@2x.gif` | Optional interaction loop, 1920 × 1176, 10 seconds; not embedded in READMEs |
| `interaction-demo.mp4` | Website interaction loop, H.264, 1968 × 1076, 30 fps, 16 seconds, no audio |
| `interaction-demo-poster.png` | Website video poster, 1968 × 1076 PNG |
| `input-source-indicator.png` | Independent Chinese input-source badge, separated from toolbar action buttons, from an isolated demo shell |
| `input-source-long-command.png` | Right-edge badge moved below a long command, without changing the grid |
| `history-suggestions.png` | Local zsh history suffix, from the isolated history-suggestions UI fixture |
| `directory-suggestions.png` | Local zsh candidate glass capsule and command-status marks from an isolated UI-test demo shell |
| `about.png`                 | About view rendered offscreen with the development icon                   |
| `social-preview.png`        | GitHub social preview card, 1280 × 640                            |

The scripts that make these images live in `scripts/brand/`:
`compose-screenshot.swift` clips a window capture to the window's continuous
corner, then adds the shadow and margin on a transparent canvas, and
`social-preview.swift` renders the social preview card.

For the V2 Quick Jump, Recent Failures and draft panels, use the
[offscreen test fixtures](../TESTING.md#running-app-suites-without-a-window).
Their `jump.png`, `failures.png` and `agent-true-false.png` attachments
provide the three images above. The fixtures use synthetic project names
and command output. A hidden window has no desktop behind its glass, so
these captures show the system background and inactive window controls.

## Exporting the app icons

From the repository root, use Icon Composer in Xcode 27.3 to export the default
macOS renditions. After changing the blue icon, regenerate the social preview
too. Check both bundles in light, dark, clear and tinted appearances.

```sh
ictool="$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool"
for name in AppIcon AppIconDev; do
  file=app-icon
  if [ "$name" = AppIconDev ]; then file=app-icon-dev; fi
  "$ictool" "$PWD/$name.icon" --export-image --platform macOS \
    --rendition Default --width 512 --height 512 --scale 1 --design-generation 27 \
    --output-file "$PWD/docs/brand/$file.png"
done
```

## The social preview card

Rendered by a script rather than checked in from a design tool, so the wording
can change without reopening an editor. Pure AppKit and Core Text — nothing to
install. Run it from the repository root so it can load `docs/brand/app-icon.png`.

```sh
swift scripts/brand/social-preview.swift docs/brand/social-preview.png light
swift scripts/brand/social-preview.swift /tmp/dark.png dark
```

The card is uploaded by hand: repository **Settings** ▸ **General** ▸
**Social preview**.

## Taking the screenshot

For published UI captures, preserve the original color profile and record
the appearance, build and window state. Use synthetic content without
personal paths, credentials or real host names. Keep offscreen review
captures with their [test evidence](../TESTING.md). An inactive window can
mute a prominent button and a view-only snapshot can omit the Metal layer.

Never point the app at the machine's real shell or configuration for this —
a prompt carries a username and a hostname, and `launchctl setenv SHELL`
would change the shell for every application the user launches afterwards
(`CLAUDE.md`). For a new live capture, keep the following settings local to the
process you launch.

- **The development build** (`CortaDev`, D22), so the installed Corta and
  its configuration are never involved.
- **`CORTA_STAGE_DIR`** pointing at a scratch directory whose `config`
  sets `appearance = light`, `font-size = 14`, the window's `columns` and
  `rows`, and turns off `restore-windows` and `suggest-applications-folder`.
- **`ZDOTDIR`** pointing at a scratch `.zshrc` that sets a neutral prompt
  (`%1~ ❯`, green or red by exit status), sources the shell integration
  script, and feeds queued commands to the prompt from a `zle-line-init`
  widget, so every command on screen ran for real.
- **Public content only** — a checkout of this repository for `git log`,
  sample code in Vim and a Python session with example calculations.
- **`screencapture -o -l <window id>`** for the window without its shadow,
  found by the process id. The capture is rectangular, so the desktop
  stays in the square corners. `compose-screenshot.swift plain` clips
  those to the window's continuous 16 pt corner — the file's pixel scale
  supplies the points — and paints the shadow on a transparent canvas, so
  every image matches and none sits on a white card. A popover and an
  attached sheet are child windows and come with their window; the command
  palette is a window of its own, laid on with `compose-screenshot.swift overlay`.
- **The SFTP browser** connects through `CORTA_SFTP_SSH` to a stand-in
  `ssh` that runs `/usr/libexec/sftp-server -d <scratch tree>`, so the
  listing and the upload are real and no server is involved. Move the
  window to the right edge of the screen before opening the transfers
  popover: macOS keeps a popover on screen, not inside its window, and
  one that hangs past the window shows the desktop through its glass.
- **A short stage path.** Settings prints the config file's path in its
  footer; a symbolic link such as `/tmp/corta-demo` to the scratch stage
  keeps the scratch directory's name out of the picture. Remove it after.
- **Keys by code.** Synthetic typing goes through the active input
  method — Pinyin turns `[` into `【` — so shortcuts are sent as key codes
  (`key code 33 using command down`), and text goes in by pasting.

```sh
swiftc -O scripts/brand/compose-screenshot.swift -o /tmp/compose
/tmp/compose plain window.png docs/brand/screenshot.png
/tmp/compose overlay window.png palette.png 350 184 with-palette.png
/tmp/compose poster with-palette.png card.png "Every command, one search away" "⇧⌘P opens the command palette"
```

## README screenshot and website demo

All nine READMEs use the same PNG showing Git history, Swift code in Vim and a Python session in three panes. Each screenshot links directly to that locale's homepage `#demo` section. Only the display width is specified, so GitHub can scale the image proportionally within its article column.

To extract the README still from the existing GIF without opening a window, run this from the repository root.

```sh
ffmpeg -i docs/brand/interaction-demo@2x.gif -ss 2.35 -frames:v 1 docs/brand/screenshot.png
```

The homepage uses a separate 16-second silent H.264 recording of Corta’s
light appearance. Keep the built-in `corta` theme in both the poster and the
video, even when the site follows a dark system appearance. ScreenCaptureKit
captured a single isolated CortaDev window directly at its native 2× pixel
size, 1968 × 1076. The MP4 runs at 30 fps. Keep its PNG poster at the same
dimensions. The movie and poster use the original window controls from
a clean capture of the same window in place of the recording indicator.
Check the exported video for duration, frame size and an absent
audio track before replacing the pair.

The earlier `render-interaction-demo.swift` compositing workflow and
`website/scripts/encode-interaction-gif.mjs` produced the GIF used for the
README still. Neither script produced this homepage recording. Replacing
the homepage video leaves the GIF and README screenshot independent.

The homepage initially renders a responsive poster and loads the muted video when visible. It includes a pause/play button and respects reduced motion by default.
