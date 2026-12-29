# Corta documentation

These documents describe Corta as it is — what a setting does, why a
decision was made, how a subsystem is built, and the numbers that measure
it — and change with the code. How a change was verified lives with the
change: in its pull request, and in the release notes.

[Project overview](../README.md) · [Contribute](../CONTRIBUTING.md) · [Testing](TESTING.md)

## For users

[Restore a v1.9.2 window layout](USER-GUIDE.md#restore-a-v192-layout) before removing any app data.

**V2 is in development.** These pages describe the development branch.
Check [GitHub Releases](https://github.com/noah-qin/Corta/releases/latest)
for the latest published build. The [website](https://corta.noahqin.dev)
separates the development guide from manuals found in a release tag.
The app’s Help and About links open the English development guide.
For a 1.9.2 installation use the [1.9.2 guide](https://github.com/noah-qin/Corta/blob/v1.9.2/docs/USER-GUIDE.md).

| Document | Read it when |
| :--- | :--- |
| [User guide](USER-GUIDE.md) | You want to learn every feature, where it lives and how to use it. |
| [Workspaces](USER-GUIDE.md#workspaces) | Save a window layout, switch projects, reuse folders or recover an unavailable start. |
| [Search retained output](USER-GUIDE.md#search-output-across-windows) | Find a line in live panes or limit the results to completed commands. |
| [Mobile simulators](USER-GUIDE.md#mobile-simulators) | Set up an iPhone, iPad or Android virtual device, fold a Duo, [automate a test](CONFIGURATION.md#simulator-testing), or compare [Android memory settings](PERFORMANCE.md#android-emulator-measurements). |
| [Quick Jump and Git worktrees](USER-GUIDE.md#quick-jump-and-git-worktrees) | You want to switch to a pane, reopen a workspace or start a shell in another checkout. |
| [Failed commands](USER-GUIDE.md#inspect-a-failed-command) · [Keyboard copy mode](USER-GUIDE.md#keyboard-copy-mode) · [Recent arguments](USER-GUIDE.md#reuse-a-recent-argument) | You want to jump to a source line, copy a block of output or reuse a path in a draft. |
| [Private sessions and sharing](USER-GUIDE.md#private-sessions-and-sharing) · [Production and staging hosts](USER-GUIDE.md#mark-a-production-or-staging-server) | You want to know what Corta keeps, how to review text before sharing it, or when a paste needs confirmation. |
| [Features](FEATURES.md) | You want an overview of what the development tree does and its known limits. |
| [Configuration](CONFIGURATION.md) | You want to change a setting, define a theme, rebind a key, add a preset, or find out when a change takes effect. Every key in `~/.config/corta/config`, in one table each. |
| [Installed apps](USER-GUIDE.md#simulators) | Identify the target before installing or removing an app and [diagnose a missing preview or failed export](TROUBLESHOOTING.md#mobile-simulators). |
| [Coding agents](USER-GUIDE.md#coding-agent-state-and-program-notifications) | Check the destination and masked draft, distinguish task state from notifications and review [optional simulator permissions](USER-GUIDE.md#simulator-cli-permissions). |
| [Settings](USER-GUIDE.md#settings-and-the-config-file) | Find a control, [change the app language](USER-GUIDE.md#language) or check [which files hold saved layouts and recovery copies](CONFIGURATION.md#8-config-file-vs-app-owned-state). |
| [Troubleshooting](TROUBLESHOOTING.md) | Corta will not install, will not start, or does something your last terminal did not. Ends with how to uninstall cleanly. |
| [Translations](i18n/) | The project overview, the user guide and troubleshooting in Simplified and Traditional Chinese, Japanese, Korean, German, French, Spanish and Brazilian Portuguese, one folder per language — the language bar at the top of each links them. Each names the English commit it was translated from; the English documents remain the reference. |
| [Changelog](../CHANGELOG.md) | You want to see what shipped in a release and which changes are still in development. |

Coding-agent state was developed against **Claude Code** (checked reference
version 2.1.310), and Codex 0.166.0 was checked to report its own state through
the same general parser. Other tools have generic protocol support/process
detection, not dedicated task-state adapters.
See [scope and verification limits](CONFORMANCE.md#cli-signal-compatibility).

Start with the [personalization tutorial](USER-GUIDE.md#personalizing-the-terminal)
for cursor defaults, the optional system bar, host details and graphical themes.

## For contributors

| Document | Covers |
| :--- | :--- |
| [Contributing](../CONTRIBUTING.md) | Commit convention, branches, pull requests, what a change must carry. Start here. |
| [Testing](TESTING.md) | Local setup, focused suites, golden fixtures, fuzzing and reporting results. |
| [Decisions](DECISIONS.md) | The settled decisions, one record each: what, why, and what reopening costs. Read before proposing an architecture change. |
| [Design](DESIGN.md) | Goals, the architecture, every module and its boundaries, the non-goals. |
| [Program icons](PROGRAM-ICONS.md) | Program identity, process names and sources for tab icon artwork. |
| [Design system](DESIGN-SYSTEM.md) | Corta's unified macOS 26 Liquid Glass colors and color spaces, spacing, corners, button sizes, keyboard behavior and accessibility labels. |
| [Conformance](CONFORMANCE.md) | Feature priorities (P0/P1/P2), the daily-driver checklist, the test strategy — esctest, the fuzz harness, and the launched-app check every app-layer change gets. |
| [Performance](PERFORMANCE.md) | Targets, hot paths, measurement methods and results, including [Terminal V2 (§5.33)](PERFORMANCE.md#533-terminal-v2-measurements) and [rendering and PTY trade-offs (§5.34)](PERFORMANCE.md#534-large-pane-updates-and-pty-throughput). |
| [Security](SECURITY.md) | The threat model, escape-sequence injection, resource caps, process safety and the four trust boundaries. A change's security reasoning lives in its pull request; the earlier S-series log is linked from §8. |
| [Website](../website/README.md) | The website at https://corta.noahqin.dev: how it renders these documents, its checks, and how Pages deploys it (D31). |
| [Release copy](releases/README.md) | Prepare and preview the version file required for stable releases from 1.9.0 onward. |
| [Releasing](RELEASING.md) | The maintainer's one-click release pipeline: one manual run on main versions, tests, signs, notarises, publishes and updates the signed feed. |
| [Licensing](LICENSING.md) | The license header every source file carries, which files are covered by `REUSE.toml` instead, and the tool that checks and adds headers. |

The code is documented in place. Four DocC catalogs hold the landing
pages: [`CortaTerminal.docc`](../CortaTerminal/Sources/CortaTerminal/CortaTerminal.docc/CortaTerminal.md)
for the core, with one article on [where a byte goes](../CortaTerminal/Sources/CortaTerminal/CortaTerminal.docc/Pipeline.md);
[`Corta.docc`](../Corta/Corta.docc/Corta.md) for the app; and one each for
the two helpers with catalogs,
[`corta-exec`](../CortaTerminal/Sources/corta-exec/corta-exec.docc/corta-exec.md) and
[`corta-image-decoder`](../CortaTerminal/Sources/corta-image-decoder/corta-image-decoder.docc/corta-image-decoder.md).
The app also bundles the [simulator CLI](../CortaTerminal/Sources/corta/)
and the [iOS inspection helper](../CortaTerminal/Sources/corta-sim-ax/).
Their [shared protocol](../CortaTerminal/Sources/CortaIPC/) and
[app router](../Corta/IPC/) are covered in [Design](DESIGN.md#simulator-sidebar).

`xcodebuild docbuild -project Corta.xcodeproj -scheme Corta` (or
Product ▸ Build Documentation in Xcode) renders them with the symbol
documentation, without warnings. Generated documentation is not a goal in
itself; the catalogs exist so that a contributor can find where a byte goes.

Tools live in [`scripts/`](../scripts/):

| Task | Tool |
| :--- | :--- |
| Check local Markdown links without building the app | `python3 -B scripts/check-doc-links.py` |
| Inspect local test plans and evidence | [Local V2 test tool](../scripts/v2test/README.md), `python3 -B scripts/v2test plan release` |
| Select CI checks and verify CodeQL coverage | `scripts/ci-routing.py`, `scripts/ci-docs-only.py`, `scripts/codeql-extract.py`, `scripts/codeql-gate.py` |
| Verify draft notes and round-trip the DMG and checksum before publication | `scripts/publish-draft.sh` |
| Prepare a release and report automation checks | `scripts/prepare-release.py`, `scripts/prepare-release.sh`, `scripts/report-ci-statuses.sh` |
| Check GPU capability and the signed update feed | `scripts/metal-capability.swift`, `scripts/verify-appcast.swift` |
| Build the development app or verify real SSH/SFTP | `scripts/build-and-run.sh`, `scripts/verify-ssh-integration.py` |
| Render the brand images | `scripts/brand/compose-screenshot.swift`, `scripts/brand/social-preview.swift` |

Python helper tests live in `scripts/tests/`. The release artifact check is
`corta-release-check` in `CortaTerminal` ([packaging](TESTING.md#packaging));
app measurements use `MeasurementUITests` in the `Release` test plan and
`xctrace` ([measuring the app](TESTING.md#measuring-the-app)).

## Earlier records

Dated test passes, benchmark runs and audit notes are not kept in the tree.
Those up to 1.2.0 are preserved, unchanged, at
[this commit](https://github.com/noah-qin/Corta/tree/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs): the
0.1 roadmap and the 0.1.1 audit under `history/`, every release's benchmark
run and check, and the esctest result files. The documents above quote the
figures from them that still matter, with a link to each.

The completed v1 implementation plan is recorded in the
[v1.0.0 milestone](https://github.com/noah-qin/Corta/milestone/1).
[Open issues](https://github.com/noah-qin/Corta/issues) track follow-up work;
release availability is recorded on [GitHub Releases](https://github.com/noah-qin/Corta/releases).
