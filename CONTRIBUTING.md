# Contributing to Corta

Thanks for taking the time to contribute! This document describes the
conventions this repository follows. They apply to every contributor —
human or AI assistant.

## Start here

Small, focused contributions are welcome: improve a confusing instruction,
reduce a terminal bug to a byte sequence, review a translation in context,
or add a regression test. For substantial work, discuss the scope on an issue
first so contributors do not duplicate effort.

1. Fork and clone the repository, then create a branch for your change.
2. Use an Apple silicon Mac running macOS 26.0 or later, and install a
   released Xcode with Swift 6.2 or later (D21).
   Only stable Xcode toolchains are supported. The project's
   `SWIFT_VERSION = 6.0` is the *language mode* (Swift 6), not the
   toolchain: a 6.2 compiler builds in Swift 6 mode, so the two numbers do
   not disagree.
3. Run `swift test --package-path CortaTerminal` for a first core check.
   It builds and tests the terminal core without launching an app.
4. Open `Corta.xcodeproj` to work on the app. It resolves Sparkle on the
   first build. From the command line:

   ```sh
   # The release app, as users get it.
   xcodebuild -project Corta.xcodeproj -scheme Corta build
   # The development app — a separate application with its own
   # configuration and state, which runs beside an installed Corta (D22).
   xcodebuild -project Corta.xcodeproj -scheme 'Corta (Dev)' build
   ```

   For builds without a developer account, use the ad-hoc signing flags in
   [Testing](docs/TESTING.md).
5. Run the checks relevant to the change and open a pull request against
   `main`, including results and anything you could not verify.

## Repository map

| Path | Responsibility |
| :--- | :--- |
| `Corta/` | AppKit shell, input, configuration, fonts and Metal renderer; [source layout](docs/DESIGN.md#source-layout) lists the feature subdirectories |
| `CortaTerminal/Sources/CortaTerminal/` | `Parsing`, `Screen`, `Session`, `Text`, `Graphics`, `Input`, `ShellIntegration` and `Support` within the core target |
| `CortaTerminal/Sources/CortaSFTP/` | SFTP protocol, transport and transfer engine; an independent sibling of the terminal core |
| `CortaTerminal/Sources/CortaPOSIX/` | Descriptor, spawn and exit-status code the core and the SFTP client share |
| `CortaTerminal/Tests/` | Core, SFTP and release-rule tests, golden fixtures and fuzz corpus |
| `CortaTerminal/Sources/corta-*` | `corta-exec` and `corta-image-decoder`, the helpers the app embeds, and the repository's tools: `corta-release-check` (the one packaging check), `corta-license`, `corta-fuzz`, `corta-bench`, `corta-dump` |
| `CortaTests/` | App-hosted tests grouped by source area; shared helpers and repository/fixture paths in `Support/` |
| `CortaUITests/`, `CortaPerformanceTests/` | Interactive UI tests and the Release measurements |
| `docs/` | User guides, configuration, architecture, decisions and the numbers that measure them; dated evidence goes in pull requests |
| `website/` | The website, https://corta.noahqin.dev: a static Next.js export built with Bun that renders the documents above (D31) |
| `TestPlans/` | `Unit` (the default), `UI` (interactive sessions only) and `Release` (the Release measurements) |
| `scripts/` | Every helper: `build-and-run.sh`, the Metal capability and update-feed checks, the isolated-sshd fixture, release preparation, `disk-image/` and `brand/`, and the Python CI glue with its tests (D28) |
| `.xcode-version` | The one Xcode version every workflow selects, through `.github/actions/select-xcode` |
| `.github/` | Issue and discussion forms, community files, Dependabot, the `select-xcode` action and eight workflows: `ci.yml`, `codeql.yml`, `nightly.yml`, `render.yml`, `release.yml`, `appcast.yml`, `pr-title.yml`, `website.yml` |

## Tests and documentation

[Testing](docs/TESTING.md) maps each change to its checks. Documentation-only
changes need documentation checks and a rendered review; they do not require
launching the app. App-layer changes do. Changes to the render loop also need
a frame-CPU baseline measured under Release
(`-testPlan Release -configuration Benchmark`, [Performance](docs/PERFORMANCE.md) §5.8).

For terminal changes, compare the same workload on both builds. Report
how many runs completed and where the timer stopped. A key reaching the
grid and a frame reaching the screen are different measurements.
The [V2 results](docs/PERFORMANCE.md#533-terminal-v2-measurements) show
how to record memory after compression and background pane progress
alongside input latency.

A change to what a window looks like also refreshes the images in
`docs/brand/` that show it; [the brand guide](docs/brand/README.md) has the
recipe, which never touches your own shell or configuration.

Write public guides in English and use relative links within the repository.
The English documents are the source of truth; the translations below follow
them.
Document defaults, units, prerequisites and limitations alongside examples.
Keep release snapshots dated; do not present planned behaviour as shipped.
Records from before 1.2.0 are preserved [at a commit](https://github.com/noah-qin/Corta/tree/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs) with their original findings; new evidence goes in the pull request.

Use `///` comments for API contracts: units, coordinate systems, ownership,
threading and failure behaviour. Use `//` for a non-obvious implementation
reason or invariant. Avoid narrating the code or using a milestone number as
the only explanation. Test names should describe observable behaviour and
fixture comments should identify the rule being checked.

Before opening a pull request that touches Swift, run SwiftLint from the
repository root; it reports nothing, and a finding is fixed rather than
suppressed (`docs/TESTING.md`, [Lint](docs/TESTING.md#lint)):

```sh
swiftlint lint --quiet
```

Before opening any documentation pull request, run the lightweight link check:

```sh
python3 -B scripts/check-doc-links.py
```

For `docs/CONFIGURATION.md` changes, also run the compiled checks for scalar
keys/defaults, the complete example, and command names/default shortcuts:

```sh
xcodebuild test -project Corta.xcodeproj -scheme Corta \
  -only-testing:CortaTests/DocumentationDriftTests
```

## Developing Corta in Corta

Corta is the terminal its own development happens in. Two applications
make that safe (`docs/DECISIONS.md` D22):

| | Daily driver | Development build |
| --- | --- | --- |
| Bundle | `/Applications/Corta.app` | `CortaDev.app` ("Corta Dev" in Finder), from the `Corta (Dev)` scheme |
| Default icon | Blue | Blue with a **DEV** badge |
| Identifier | `dev.noahqin.Corta` | `dev.noahqin.Corta.dev` |
| Configuration | `~/.config/corta/config` | `~/Library/Application Support/Corta Dev/config` |
| State | `~/Library/Application Support/Corta/` | the same stage directory |
| Updater | Sparkle | none |

The daily driver is the installed, signed and notarised **Release**
build — never a build from `main` HEAD. A bug written today should not
be able to eat tomorrow's work, and secure input, the hardened runtime
and Gatekeeper only behave as they do for a user when the build is the
one a user would have. Keep the previous release's installation package so a bad daily driver
can be rolled back by reinstalling that version.

Turn *automatic* update installation off on the daily driver. An
automatic update relaunches the application, which takes the session
you are working in with it; leave the check on and pick the moment
yourself.

The fast inner loop is `swift test --package-path CortaTerminal`, which
launches no application at all. App-hosted tests run under the `Unit`
test plan and launch the development build, not the daily driver.
`CortaUITests` — the `UI` test plan — and the flood benchmarks never run
against the daily driver: a UI test drives the keyboard, and a `yes`
flood saturates the pane it runs in. `corta-bench` is headless and is
the right tool for a throughput number.

`SecureInput.disengage()` runs from `applicationWillTerminate`, which a
crash or `kill -9` skips. If a development build dies with Secure
Keyboard Entry engaged, that is the explanation.

## Commit messages

Corta follows [Conventional Commits 1.0.0](https://www.conventionalcommits.org/en/v1.0.0/).
Every commit message MUST be written in **English**.

### Format

```
<type>(<optional scope>): <description>

<optional body>

<optional footer(s)>
```

### Types

| Type       | When to use it                                                        |
| ---------- | --------------------------------------------------------------------- |
| `feat`     | A new user-facing feature                                             |
| `fix`      | A bug fix                                                             |
| `docs`     | Documentation only                                                    |
| `style`    | Formatting, whitespace, no change in behaviour                        |
| `refactor` | Code change that neither fixes a bug nor adds a feature               |
| `perf`     | A change that improves performance                                    |
| `test`     | Adding or correcting tests                                            |
| `build`    | Build system, Xcode project settings, dependencies, signing           |
| `ci`       | CI configuration and scripts                                          |
| `chore`    | Housekeeping that does not fit above (scaffolding, tooling, cleanup)  |
| `revert`   | Reverts a previous commit                                             |

### Scopes

The scope is optional and names the affected area. Prefer an existing one:

`app`, `ui`, `tests`, `assets`, `project`, `docs`

Example: `fix(ui): keep the window title in sync after a document rename`

### Rules

1. **Subject line**
   - Imperative mood: "add", not "added" or "adds".
   - Lowercase first letter, no trailing period.
   - 72 characters or fewer, including the `type(scope): ` prefix.
   - Describe *what changed*, not the file you touched.
2. **Body** (optional, but expected for anything non-trivial)
   - Separated from the subject by one blank line.
   - Wrapped at 72 characters.
   - Explains *why* the change was made, and any consequence a reviewer
     would not infer from the diff. Bullet lists with `-` are fine.
3. **Footers** (optional)
   - `Refs: #123`, `Closes: #123`.
   - Breaking changes: append `!` after the type/scope **and** add a
     `BREAKING CHANGE: <explanation>` footer.
4. **One logical change per commit.** Do not mix a refactor with a
   feature, or a dependency bump with a bug fix.
5. No emoji, no ticket ID in the subject line, no `WIP` on `main`.
6. **No tool or session identifiers in a commit message.** No
   `Claude-Session:`, no assistant URLs, no "generated with" footer. This
   repository is public: a session link is a private URL that never stops
   being one, and a commit message is the one place it can never be
   deleted from. It also says nothing a reader of the history needs.

### Examples

```
feat(ui): add a preferences window with a theme picker
```

```
build: adopt Swift 6 and disable the app sandbox

Bump SWIFT_VERSION to 6.0 across all targets so the project builds
under the Swift 6 language mode.

Disable ENABLE_APP_SANDBOX and drop the read-only user-selected files
entitlement; the app needs unrestricted filesystem access during early
development.
```

```
fix!: store window frames per screen instead of globally

BREAKING CHANGE: previously saved window positions are discarded on
first launch after this change.
```

## For AI assistants

Before writing a commit, work through this checklist:

- [ ] Read the staged diff (`git diff --cached`) — describe what it does,
      not what you were asked to do.
- [ ] Pick exactly one `type` from the table above.
- [ ] Subject is English, imperative, lowercase, no period, ≤ 72 chars.
- [ ] Body explains *why*, wrapped at 72 chars, if the change is not
      self-evident.
- [ ] The commit contains one logical change; split it otherwise.
- [ ] Do not add advertising footers or emoji.
- [ ] No tool or session identifiers anywhere in the message (rule 6).
- [ ] Never rewrite published history without explicit instruction.

## Localization

User-facing strings live in `Corta/Localizable.xcstrings`. English is the
source language; the other locales are zh-Hans, zh-Hant, ja, ko, de, fr, es
and pt-BR.

For a new string, provide the English source, preserve format specifiers in
translations, and mark unreviewed non-English entries `needs_review`. This
state is an editorial marker: the translation still ships at runtime.

A string with a count takes plural forms where a language has them ("1
item", "2 items"): a plural *variation* when the count is the only argument,
a plural *substitution* (`%#@files@`) when there are others — a language
may put the plural on a different argument, as French does. Chinese,
Japanese and Korean keep a single form. The catalog compiler refuses a
string whose specifiers differ between languages, and
`LocalizationCoverageTests` checks every plural form and renders a few
through the same calls `L10n.format` makes.

Prefer a native speaker's review in the running app before marking a
translation `translated`. The zh-Hans catalog is an explicit exception: its
strings were marked `translated` after an assistant review on 2026-09-18,
not a native-speaker sign-off, and strings added since are `needs_review`
until reviewed. That record is in
[the 1.0.0 release checks](https://github.com/noah-qin/Corta/blob/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs/test-results/2026-09-18-release-checks.md).
Do not infer native-speaker verification from catalog state alone; describe
the reviewer and scope in the PR, and record any human-only gaps.

Three documents are translated into the same eight languages:
`README.md`, `docs/USER-GUIDE.md` and `docs/TROUBLESHOOTING.md`. Each
language's three sit together in `docs/i18n/<language>/` under the source's
own name (`docs/i18n/ja/README.md`, `docs/i18n/zh-CN/USER-GUIDE.md`;
`zh-CN` is Simplified and `zh-Hant` Traditional Chinese), with relative
links rewritten for that folder. A translation uses the app's own localized names for menus
and settings, and keeps each section's English anchor as an
`<a id="…"></a>` so links between the documents work in every language. Its
header names the English commit it was translated from; a change to the
English text does not have to update the translations, but whoever
refreshes one moves that commit forward. The first translations were made by
an assistant on 2026-10-22, without a native-speaker review.

## Branches

- `main` is always buildable.
- Work on `<type>/<short-description>`, e.g. `feat/preferences-window`.

## Pull requests

- The PR title follows the same Conventional Commits format as a subject
  line.
- Describe the motivation and how you verified the change.
- Run the applicable checks in [Testing](docs/TESTING.md) before requesting review;
  list skipped or unavailable checks explicitly.
- A template is filled in for you when you open the PR. The three
  conditional sections are not decoration: app-layer changes are verified
  by launching the app, render-loop changes report a re-measured frame-CPU
  baseline, and parser changes replay the fuzz corpus.
- `main` is protected. Changes land by squash merge, and the branch is
  deleted afterwards.

## Reporting problems

- **Usage questions** — [Discussions → Q&A](https://github.com/noah-qin/Corta/discussions/categories/q-a).
- **Chat** — the [Discord](https://discord.gg/QNdWfdwr7j), for real-time conversation and quick questions. Anything that needs a record goes to an issue or Discussions.
- **Early ideas and preferences** — [Discussions → Ideas](https://github.com/noah-qin/Corta/discussions/categories/ideas).
- **Concrete feature requests** — the [feature request form](https://github.com/noah-qin/Corta/issues/new?template=feature_request.yml).
- **Bugs** — the [bug report form](https://github.com/noah-qin/Corta/issues/new?template=bug_report.yml). Include a reproducer when possible.
- **Installation blockers** — the [Installation blocker form](https://github.com/noah-qin/Corta/issues/new?template=install_blocker.yml). Check [Troubleshooting](docs/TROUBLESHOOTING.md) first.
- **Tried Corta and went back** — the [Went back form](https://github.com/noah-qin/Corta/issues/new?template=went_back.yml). No reproduction needed.
- **Security vulnerabilities** — report privately through [SECURITY.md](SECURITY.md).
- **Conduct** — [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).

One problem per issue.
An accepted idea becomes an issue in the outcome/scope/acceptance/dependencies
shape, written by the maintainer.

## Labels

Every new issue carries one *kind* label — `bug`, `enhancement` or
`documentation` — and as many of the others as apply, so a `roadmap` issue
is also, say, an `enhancement`. The bug and feature forms set the kind;
an issue from the installation-blocker or *Went back* form carries `install`
or `retention` and gets its kind when it is triaged.

| Label | Means |
| :--- | :--- |
| `bug` | Corta does something wrong. *Kind.* |
| `enhancement` | Corta should do something new or better. *Kind.* |
| `documentation` | The documents, forms or community files are wrong or missing. *Kind.* |
| `roadmap` | Planned work in the outcome/scope/acceptance/dependencies shape. |
| `batch` | A `roadmap` issue worked as one coherent batch. |
| `help wanted` | The maintainer would welcome outside help: often a question only someone with other hardware or knowledge can answer. |
| `good first issue` | Small, well-bounded, and needs no prior knowledge of the code. |
| `install` | Filed with the installation-blocker form. |
| `retention` | Filed with the *Went back* form. |

## Releases

Record technical changes and contributor credits once in CHANGELOG under
Unreleased. For each stable version from 1.9.0, include a reviewed
[release copy file](docs/releases/README.md) before dispatch.

The maintainer opens **Actions → Release → Run workflow** on **main**.
That one request prepares the version and CHANGELOG, runs tests, builds,
signs and notarises the app, creates the tag, publishes the release and
updates the signed Sparkle feed. Merging to main runs CI without publishing.
[Releasing](docs/RELEASING.md) describes the pipeline and recovery steps.

Contributors never need certificates or keys. Signing and update keys are
secrets of the `release` environment, which admits only `main` and has no
required reviewer; the manual workflow request is the approval (D20,
amended 2026-10-06). Before changing signing, rehearse on `main` with the
Release workflow's `dry_run`. A rehearsal that did not sign is a failure.

## License headers

Every source file starts with the Apache-2.0 header, and every other file
is covered by `REUSE.toml`. [Licensing](docs/LICENSING.md) has the exact
header, the year rule (the year a file was created, never a range) and which
files take one. You do not have to paste it by hand:

```sh
swift run --package-path CortaTerminal corta-license fix    # add what is missing
swift run --package-path CortaTerminal corta-license check  # what CI enforces
```

## Licence of contributions

Corta is licensed under the Apache License 2.0. Under Section 5 of that
licence, anything you deliberately submit for inclusion is licensed the
same way. There is no separate CLA to sign.

See `NOTICE` for the separate terms covering the Corta name and app icons.
