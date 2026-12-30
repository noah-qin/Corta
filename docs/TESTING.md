# Testing Corta

[Documentation index](README.md) · [Contributor guide](../CONTRIBUTING.md)

See [simulator display checks](../scripts/simulator-runner/README.md)
for opt-in live tests, the isolated XCUI runner and Metal timing traces.
The rotation tests use a visible, nonactivating test panel. Pixel checks
both diagonals to distinguish a real turn from a resize.

Run commands from the repository root. Use macOS 26.0 or later and an Xcode
toolchain with Swift 6.2 or later. Only released Xcode toolchains are supported.
Every workflow builds with the stable release `.xcode-version` names,
selected by `.github/actions/select-xcode`. A failed build is not a failed
test run.

## Choose a check

| Change | Automated verification | Additional evidence |
| :--- | :--- | :--- |
| Documentation or GitHub templates | `python3 -B scripts/check-doc-links.py`; for configuration-reference changes, also `DocumentationDriftTests` | Review rendered Markdown, heading fragments and examples |
| Parser, grid, search or session | Core suite, focused regression test, fuzz replay for PTY input changes | Specification or minimal reproducer |
| AppKit, input, settings or windows | Relevant `CortaTests`, then app suite | Launch the app; record the launched-app check (`CONFORMANCE.md` §4.4) |
| Rendering or hot path | Relevant rendering tests and app suite | Before/after frame CPU under Release (`-testPlan Release`), same machine |
| Localization or accessibility | Relevant app tests | In-context language or VoiceOver review |
| Packaging or release | `corta-release-check` against the artifact ([below](#packaging)) | Signing and notarization evidence |
| Removing code or narrowing access | Build every test plan, then the suites the code touched | Both Periphery scans read together ([below](#dead-code)) |
| Any Swift source, test or script | `swiftlint lint --quiet` reports nothing ([below](#lint)) | A rule changed in `.swiftlint.yml` says why |

The [conformance guide](CONFORMANCE.md) defines manual checks and protocol
coverage. [Performance](PERFORMANCE.md) defines benchmark workloads. Record
what you could not verify; an unchecked item is not a passing result.

## CI scope and extraction

Run `python3 -B scripts/v2test plan release` to preview the local test groups
and their prerequisites. `python3 -B scripts/v2test inventory` writes a
method inventory. The runner's guide in `scripts/v2test/README.md` explains
how to compare results and review skipped methods. Keep hardware and
interactive acceptance separate from hosted test results.

PRs validate source changes. Metadata edits run the title checker in
`pr-title.yml`. Reopen a PR or push a commit after changing its base branch
to validate the new merge base. Only a newer run for the same PR cancels
an earlier run. Each push to main tests what the merge changed.

`scripts/ci-routing.py` compares the test selection against the existing
classifier over the complete Git diff. The job summary shows both selections
and the checks that will run. Mixed categories, unknown paths, an empty or
unavailable diff, or any lost check select the full test set. CodeQL makes
its language decisions separately. For a single category, expect these checks.

| Changes | CI checks beyond the common checks |
| :--- | :--- |
| Root contributor Markdown or Markdown under `docs/` and `.github/` | No app/core test build |
| Recognized website sources | The website workflow builds and checks the site |
| `docs/CONFIGURATION.md` | App tests, including the compiled configuration/command/default checks |
| App sources, resources, icons or app tests | App tests; CodeQL for affected production languages |
| Swift test files directly under known SwiftPM test targets | Full Debug package tests and SSH integration. Main retains the Release lane. |
| Other `CortaTerminal/` changes | Core and app tests, SSH integration and fuzz; CodeQL for affected production languages |
| Recognized Python helpers under `scripts/` | Python tests and Python CodeQL |
| SSH integration fixture | Core tests and real-SSH integration, plus Python CodeQL |
| `appcast.xml` or its verifier/fixtures | Offline feed validation and signed ZIP/DMG fixtures, without app tests |
| Build settings, dependencies, workflows, routing/extraction helpers or unknown paths | All checks |

PRs check local Markdown links, Python helpers and repository license headers.
The license checker builds only its small SwiftPM
product on macOS when the full core suite is unnecessary. PR title and
dependency review retain their existing check names. Run the link check with
`python3 -B scripts/check-doc-links.py`. Empty or unavailable diffs, manual
CI dispatches (including release preparation), and standalone scheduled/manual
CodeQL scans always run in full. The feed bot explicitly selects `scope=changed`,
which compares its branch against actual `origin/main`, so it validates the feed
without recompiling the app. Empty/missing diffs still fall back to full checks.

When core work is required on main or a manual dispatch, the Debug tests
and isolated SSH fixture run alongside a separate Release build, optimized
tests and any selected fuzz replay. PRs keep the combined core job and use the
fixed seed when fuzzing is selected. App builds cache package repositories,
resolve the pinned dependencies and build fresh products. CI and Nightly
report stage duration and exit status.

CodeQL checks Swift, C/C++, Python and Actions. PRs scan changed production
inputs before merge, including Swift and C/C++ on macOS. The selector
compares each language's inputs with its latest main analysis. A missing,
failed or unrelated baseline requires a fresh scan. Build settings, project
files, package pins and extraction scripts also affect this decision.
For unchanged inputs a PR revalidates the baseline and submits its report
under the corresponding language category for the tested revision.

A PR limited to docs, website files or known SwiftPM tests may start
while its base revision is still being scanned. A Linux job checks
for that exact revision's Swift result in parallel with the tests for up
to 25 minutes. The same ancestry, input diff, report and upload checks
apply. Without a matching analysis, CI keeps the fresh Swift scan.

CI verifies compiled sources before upload and checks GitHub's processed
analysis against the uploaded report. The final CodeQL gate requires all
four languages to succeed. On PRs it checks for open CodeQL alerts at every
severity. An incomplete analysis and an alert both require attention.

The C shim is compiled directly with the project's
GNU17/debug/arm64/macOS 26 settings. A changed native source inventory falls
back to the Xcode build. Swift extraction builds the app and embedded helpers
once, then compiles the remaining SwiftPM targets using those freshly built
modules. New production targets, unfamiliar package settings or missing modules
fall back to the full SwiftPM build. SwiftPM handles the license/release
tools; the three core-dependent tools reuse the newly compiled Xcode modules.
Compiled-source archives are checked against every production Swift and C/C++
source, so an optimization cannot silently remove extraction coverage.
The app extraction build uses one job with at most eight primary files per
Swift batch. When the staging archive lacks up-to-date copies of up to 16
app sources, the build recompiles each one once under tracing using the
original Xcode input list and modules. Larger gaps go directly to the final
coverage check. The 180-minute Swift scan still requires a byte-for-byte
match in the finalized archive, including the embedded pose adapter.
The build prints a timing summary and
keeps compiler caching disabled. Ordinary app tests still compile Metal shaders.

Release reuses preparation tests only when that CI run succeeded and both
core/app test steps actually ran, the tested source tree equals the release
commit's tree, the working tree is clean, and the Xcode pins match. Rehearsals
and missing/mismatched evidence run the tests. Signed Release builds,
notarization, packaging and archive/feed checks always remain required.

The repository also requires CodeQL scanning results separately from job
status checks. Verify both the PR's checks and merge eligibility when changing
language routing; successful placeholder jobs alone do not prove eligibility.

## Terminal core

```sh
swift test --package-path CortaTerminal

# Narrow a failure before rerunning the whole suite.
swift test --package-path CortaTerminal --filter ParserTests
swift test --package-path CortaTerminal --filter GoldenTests
```

Tests use Swift Testing in
[`CortaTerminal/Tests/CortaTerminalTests`](../CortaTerminal/Tests/CortaTerminalTests/);
the SFTP client's, with their in-memory server (`SFTPTestSupport`), are in
[`CortaTerminal/Tests/CortaSFTPTests`](../CortaTerminal/Tests/CortaSFTPTests/).
`swift test` runs both.
Keep regressions beside the subsystem they exercise. Name a test after the
observable behaviour, derive expected results from the specification or a
reproducer, and keep inputs as small as possible. Preserve the original
failing bytes when reducing a parser case.

### Clear Screen and shell editing

`ShellIntegrationTests` checks visible prompt/input cells and cursor state,
not only command markers: empty input, typed input, a mid-input cursor,
multiline prompts, hard and soft wraps, wide/combining characters, deferred
wrap, scrollback, oversized editors and alternate screens.
`ShellIntegrationSessionTests` continues editing after Clear Screen in real
installed shells; only explicit test Return keystrokes execute fixture
commands. `DirectoryCompletionSessionTests` accepts three nested levels
before executing `cd`. `TerminalRecoveryUITests` verifies ⌘K through the live
app and checks About/Command History placement relative to the invoking
window. Prepare UI fixtures as described below before running those tests.

### Golden fixtures

[`GoldenTests.swift`](../CortaTerminal/Tests/CortaTerminalTests/GoldenTests.swift)
registers each fixture and its grid dimensions. Each case has an escape-encoded
`.in` file and a hand-reviewed `.txt` grid dump in `Golden/`.

1. Add the smallest input that demonstrates the behaviour; cite the rule in
   a leading `#` comment.
2. Write the expected grid independently, then register the case.
3. Run `GoldenTests` and inspect the row-level difference.

Literal newlines format the fixture and are ignored. Write `\n` for a line
feed, `\r` for carriage return, `\e` for ESC, `\xNN` for a byte, and `\\`
for a backslash. Only lines beginning with `#` are comments.

`CORTA_UPDATE_GOLDEN=1` rewrites expected files from the current implementation.
Use it only for an intentional dump-format migration, inspect every diff,
and rerun with the variable unset. It must not be used to make a regression
pass by replacing the expected behaviour.

#### Recorded CLI sessions

Build the recorder and its PTY helper from the repository root. Use a scratch
directory and a clean Corta pane for each capture. The recorder takes the
pane's size, relays keyboard input and terminal replies, and records the
child's output and resizes in their original order. It creates the output with
owner-only permissions and requires a new filename.

```sh
swift build --package-path CortaTerminal
swift build --package-path CortaTerminal --show-bin-path
```

In the scratch pane, set `bin` to that absolute bin directory and `commit` to
the source commit of the running Corta app. Check `claude --version` and
`codex --version` and use those exact versions in the headers. These commands
show the options used to select the three renderers.

```sh
CLAUDE_CODE_NO_FLICKER=1 DISABLE_AUTOUPDATER=1 "$bin/corta-record" \
  claude-fullscreen.in "Claude Code" 2.1.332 fullscreen "$commit" -- \
  claude --safe-mode --strict-mcp-config --permission-mode default --tools Bash \
    --settings '{"permissions":{"ask":["Bash"]}}'

CLAUDE_CODE_NO_FLICKER=0 DISABLE_AUTOUPDATER=1 "$bin/corta-record" \
  claude-classic.in "Claude Code" 2.1.332 classic "$commit" -- \
  claude --safe-mode --strict-mcp-config --permission-mode default --tools Bash \
    --settings '{"permissions":{"ask":["Bash"]}}'

"$bin/corta-record" codex-fullscreen.in Codex 0.171.0 fullscreen "$commit" -- \
  codex --disable hooks --no-daemon -a on-request -s read-only
```

Use an already authenticated CLI when recording against a live service. Use
command-line options and child environment variables for the run (D13).
Keep the shell files, CLI configuration, and launch defaults intact. Submit
a public prompt, for example a request to run `printf ready` and then stream
32 one-sentence facts about clouds. In Codex, request a one-time approval for
`printf ready > marker.txt` in the scratch directory under the read-only
sandbox. Approve the sample command once. Grow the pane vertically with
the result still visible, wait for its redraw, then use `/exit`. Keep the
post-resize screen around for review, especially when the CLI restores its
main screen on exit.

The stream uses the golden escapes above. `@size <rows> <columns>` precedes
the first byte and `@resize <rows> <columns>` marks where the child received a
new size. Use `\x23` and `\x40` for literal lines starting with `#`
and `@`. Inspect the recording as text before staging it. Review the welcome
banner, paths in screen text and OSC titles, exit and resume commands, and the
decoded base64 `title=` and `msg=` fields of OSC 7501. Replace private text
with the same number of terminal cells and re-encode any changed OSC fields.
Keep credentials, account names, addresses, home paths and session identifiers
out of the input and the expectations. Name the reviewer for each input in
the pull request.

Register the versioned input in
[`RecordedSessionTests.swift`](../CortaTerminal/Tests/CortaTerminalTests/RecordedSessionTests.swift).
A `# Grid checkpoint` comment in a fixture pins the visible redraw before
an alternate-screen exit restores the main screen. Generate the `.txt` grids
and `.states` list with the following command.

```sh
CORTA_UPDATE_RECORDINGS=1 swift test --package-path CortaTerminal --filter RecordedSessionTests
swift test --package-path CortaTerminal
```

The generated expectations are regression pins. A person accepting them
reads the dumps against the actual pane and checks the status transitions
against the wire. After acceptance, record the reason for any expectation
change in the commit. Add newer CLI versions alongside their predecessors.
Classic Claude and Codex replay to the same final visible grid when fed only
the post-resize suffix in a fresh terminal. Fullscreen Claude restores the
main grid parked before that suffix, so its resized alternate grid has its
own checkpoint.

| Recording | Checked-in input bytes |
| :--- | ---: |
| Claude Code 2.1.332 fullscreen | 65,318 |
| Claude Code 2.1.332 classic | 39,104 |
| Codex 0.171.0 fullscreen | 142,677 |
| **Inputs total** | **247,099** |

The suite occupies 290,197 bytes including expectations. Each input is
capped at 512 KiB and the suite at 2 MiB. Both Claude recordings used the
real CLI against a local Messages endpoint streaming public fixture
content. The Codex recording used its signed-in service. The replay and
fuzz-corpus pass require only the checked-in files.

### Fuzzing and sanitizers

```sh
swift build --package-path CortaTerminal -c release --product corta-fuzz
CortaTerminal/.build/release/corta-fuzz CortaTerminal/Tests/Fuzz/corpus/*
CortaTerminal/.build/release/corta-fuzz --fuzz 200000 --seed 1 \
  CortaTerminal/Tests/Fuzz/corpus

# The other targets: OSC and Kitty payloads framed as their sequences
# (Kitty's o=z inflate included), and SFTP frames from a hostile server.
for target in osc kitty sftp; do
  CortaTerminal/.build/release/corta-fuzz --target "$target" --fuzz 100000 --seed 1 \
    CortaTerminal/Tests/Fuzz/"$target"
done

CORTA_TEST_TIMEOUT_SCALE=10 swift test --package-path CortaTerminal --sanitize=thread
CORTA_TEST_TIMEOUT_SCALE=10 swift test --package-path CortaTerminal --sanitize=address
```

CI uses a fixed mutation seed for reproducibility. Nightly runs rotate it and
retain failing inputs. Include the seed, command, toolchain and crashing input
when reporting a failure. The timeout scale accommodates instrumented runs;
it does not change assertions. Every ceiling a test waits on goes through
`testTimeout` / `testTimeoutInterval` (`PTYTestSupport.swift`) so the scale
reaches it — the SFTP rig's idle-read deadline included. See
[conformance §4.3](CONFORMANCE.md#43-fuzzing) for invariants and harness
details.

A test that passes on a fast machine and fails on the CI runner is a timing
bug until proven otherwise, and the runner's conditions can be reproduced:
a few cores, all busy. Pin the CPU with `yes` and loop the suite under the
thread sanitizer:

```sh
# Run in a disposable bash shell; cleanup owns only the processes it starts.
bash <<'SH'
load_pids=()
cleanup() {
  for load_pid in "${load_pids[@]}"; do kill "$load_pid" 2>/dev/null || true; done
  wait 2>/dev/null || true
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
for i in $(seq 1 14); do
  yes > /dev/null &
  load_pids+=("$!")
done
swift build --package-path CortaTerminal --build-tests --sanitize=thread || exit
for i in $(seq 1 30); do
  CORTA_TEST_TIMEOUT_SCALE=10 swift test --package-path CortaTerminal \
    --skip-build --sanitize=thread --filter SFTP 2>&1 | grep '✘ Test'
done | sort | uniq -c
SH
```

This is how the two `SFTPSession` bugs behind the 2026-09-15 → 09-21
nightly failures were found: both were real races (window admission
counted from registration rather than from acquisition; a cancelled id
recycled before its marker was consumed), not slow-runner noise.

### Real SSH and SFTP

`scripts/verify-ssh-integration.py` runs `SFTPSSHIntegrationTests` through
real OpenSSH on encrypted localhost TCP. It creates temporary host and
client keys (one with a passphrase), `known_hosts` and client and server
configs, disables agent use and forwarding, and reaps the test sshd and
deletes the credentials afterwards; the installed SSH service and your SSH
configuration are never touched. Besides sign-in and its refusals it covers
a user, port and key given as options, a passphrase and a new host key asked
through a forced `SSH_ASKPASS`, and a config's `RemoteCommand` and
`RequestTTY force` not reaching the channel. Run it from the repository
root; `ci.yml`'s core job runs it after `swift test`:

```sh
python3 scripts/verify-ssh-integration.py
```

Without the fixture the suite skips itself; a failed fixture set-up is
never counted as a refused sign-in. The SFTP protocol fake and the real
`sftp-server` tests cover hostile replies, silent-peer cancellation, request
admission, list and tree budgets, atomic transfer and local destination
symlinks, not every server, proxy or authentication method. The app's own
askpass, `SSHAskpassBrokerTests`, runs the real executable against the
broker with the test process standing where ssh would. A development stage
isolates Corta's own storage only, not `HOME`, `SSH_AUTH_SOCK` or
credentials: use the fixture, or another account, for anything that signs in.

### Hot-path allocations

`HotPathAllocationTests` holds parse → grid to zero heap allocations once
warm, counted through libmalloc's `malloc_logger`. Unoptimised generics
allocate everywhere, so the suite disables itself in Debug. CI runs it on
main pushes and manual runs — a Release rebuild of the core, ~7 minutes —
not on every PR; run it the same way:

```sh
swift test --package-path CortaTerminal -c release --filter HotPathAllocationTests
```

For a profile rather than a count, record Allocations in Instruments while
the release `corta-bench --scroll-allocations` runs: it warms 100k × 120
rows of history and scrolls for 30 seconds. Select a range after the
printed `STEADY` marker. History arenas and row indices allocate once per
256 rows; any per-line allocation is the regression.

### Parser and scrollback checks

`CORTA_DIFFERENTIAL_CASES=1000000 swift test --package-path CortaTerminal
--filter ParserSIMDTests` compares the vector parser with scalar dispatch
over random slices; the default case count is smaller. `ScrollbackCompressionTests`
covers compression, snapshots, concurrent cache reads, id reclamation and
clear. The real-PTY 100 MB drain test wants a quiet machine: its 30-second
ceiling is a hang guard, not a throughput figure.

## App tests

`CortaTests/` mirrors the app's areas: `App`, `Window`, `Pane`,
`TerminalView`, `Renderer`, `Remote`, `Settings` and `Shell`. Put shared
fixtures and helpers in `Support/`; use `TestPaths.repositoryRoot` for
repository files and `TestPaths.renderReferences` for the PNG references
beside the renderer tests. Do not derive paths by counting parent directories
from an individual test file. Suite names and `-only-testing:` identifiers
are independent of these folders, so existing focused commands still apply.


The tests are hosted inside the app. A local ad-hoc signature lets a contributor
run them without the maintainer's signing identity:

```sh
xcodebuild test \
  -project Corta.xcodeproj -scheme Corta \
  -testPlan Unit \
  -destination 'platform=macOS' \
  CODE_SIGN_IDENTITY="-" CODE_SIGN_STYLE=Manual \
  CODE_SIGNING_REQUIRED=NO DEVELOPMENT_TEAM="" \
  -resultBundlePath /tmp/CortaTests.xcresult
```

Use a fresh result-bundle path for each run. Add
`-only-testing:CortaTests/ConfigurationTests` to focus a suite.
For SSH connection placement, run `RemoteConnectWindowTests`,
`SSHDestinationTests` and `WindowTabsTests`. These check the initiating
window even after focus changes, replacement of the current pane’s session
without adding tabs, the explicit new-window option, fallback without an available source window,
and the dialog's default resetting each time. Routing fixtures use a local
shell and do not connect to a server. The UI test
`TerminalRecoveryUITests/testConnectionSheetWindowOptionAndButtonShapes`
checks the option resets after closing the sheet and captures the selected
recent host and capsule buttons using the `connection-sheet` fixture.
`testConnectUsesCurrentPaneWithoutAddingATabOrWindow` clicks Connect against
the `connection-placement` fixture’s recent host on loopback port 1 with
real OpenSSH and checks the original window still has
one tab and shows the new session's output instead of the fixture prompt.
The hosted regressions also check that a directly launched SSH session
requires close confirmation, cancelling a replacement leaves it alive,
and a second Close during a split collapse reaches the tab close path.

Three test plans under `TestPlans/` say what runs where:

| Plan | Contains | Run it with |
| ---- | -------- | ----------- |
| `Unit` | `CortaTests`; `CortaUITests` and `CortaPerformanceTests` listed but disabled | `-scheme Corta -testPlan Unit` — the default, and what CI runs |
| `UI` | `CortaUITests`, except `MeasurementUITests` | `-scheme Corta -testPlan UI` — an interactive desktop session only |
| `Release` | `CortaPerformanceTests`: the frame-CPU baseline, the instance-upload benchmark, renderer construction cost; `CortaUITests/MeasurementUITests`: the app-level numbers | `-scheme Corta -testPlan Release -configuration Benchmark`, with `-only-testing:` one of the two — the measurement D17 records, or the app's (below) |

`UI` is deliberately not part of the default run: a UI test drives the
keyboard and the frontmost window, so running it takes the machine away
from whatever else is happening on it. It stays *listed* in `Unit` with
`enabled: false` so the target is still built — a compile error in the UI
tests is caught on every run — without anything being driven. Neither CI
nor an offscreen rendering test replaces launching the app.
`CortaPerformanceTests` is listed the same way, for the same reason.

For shell-integration latency comparisons, set
`TEST_RUNNER_CORTA_MEASUREMENT_SHELL=/bin/zsh` when running
`MeasurementUITests/testKeypressToGlass` or its full-screen counterpart.
Use the same isolated measurement stage and in-memory history for both runs,
changing only the feature toggle in its config; the default baseline shell
remains `/bin/sh`. XCTest figures exclude the keyboard HID stage and do not
replace the manual/Typometer check in `PERFORMANCE.md` §5.17.

Running the `UI` plan may raise a system authentication dialog for Automation
Mode. While it waits for an answer, **every** XCTest run hangs, the `Unit` plan
included: the test host launches and idles. Answer it before blaming a test, and
do not start this plan unattended.

Two things that look like failures of the code. On macOS a coordinate's
`press(forDuration:thenDragTo:)` reaches the app as no mouse event at all; use
`click(forDuration:thenDragTo:)`. And after the command palette closes, XCUITest's
`typeText` goes nowhere, though a real key press lands in the pane: ask
`hasKeyboardFocus` instead.

### Stages for the UI plan

The UI runner is sandboxed: it reads anywhere but writes only its own
container, which the app cannot read, so a UI test cannot write the
config it launches the app with. `CursorAndWindowUITests` and
`SystemStatusAndThemeEditorUITests` read theirs from a root prepared
outside the sandbox. Prepare them with:

```sh
UI_FIXTURES=$(CortaUITests/stage-ui-fixtures.sh)
FEEDBACK_STAGE=$(CortaUITests/stage-feedback-ui.sh)
TEST_RUNNER_CORTA_UI_FIXTURES="$UI_FIXTURES" \
TEST_RUNNER_CORTA_FEEDBACK_STAGE="$FEEDBACK_STAGE" xcodebuild test \
  -project Corta.xcodeproj -scheme Corta -testPlan UI
```

Claude Code is the CLI task state was developed against (reference version
2.1.310); Codex 0.166.0 was checked once by hand, with no test here
(`CONFORMANCE.md`, CLI signal compatibility). Most `AgentStatusUITests` cases
use synthetic OSC fixtures. They do not establish real Claude lifecycle
coverage or task-state compatibility with other CLIs.

`AgentStatusUITests/testWaitingNavigationAcrossHiddenTabsWindowsAndZoom`
uses the `waiting-navigation` stage for synthetic OSC 7501 waits, hidden-tab
and cross-window cycling, zoom recovery, and fixed menu/palette text. It
captures the normally launched development app's Dock icon for human review;
a captured image alone is not a badge acceptance result. Ask before running
this UI test, as for the rest of the UI plan.

`AgentStatusUITests` uses the `agents` stage for background status, palette
navigation, process-only unknown state and session exit. Its native notification click test is
opt-in: add `TEST_RUNNER_CORTA_UI_NOTIFICATIONS=1` and select
`CortaUITests/AgentStatusUITests/testProgramNotificationChannelsAndClick`.
It uses the `agent-notifications` stage for OSC 9, OSC 777 and OSC 99.
Enable notifications for Corta Dev before running it; Focus and system
delivery rules still apply. The test never changes these settings. A
missing native notification is a failed acceptance check, not a pass.

`testRealClaudeBackgroundPermissionAndNotificationChannels` is a separate,
opt-in, billable acceptance test. Set `TEST_RUNNER_CORTA_REAL_CLAUDE` to the
installed executable, `TEST_RUNNER_CORTA_REAL_HOME` to the authenticated home
directory and `TEST_RUNNER_CORTA_REAL_CWD` to an already trusted checkout.
Use the fixture root above and select that one test. When overriding the
app's product name, also set `TEST_RUNNER_CORTA_REAL_APP_NAME` to that name
(default `CortaDev`). Use a separate bundle identity if other development
windows are in use. Pass `CORTA_PRODUCT_NAME=CortaCompat CORTA_BUNDLE_SUFFIX=.compat.dev`
at build and test time, plus `TEST_RUNNER_CORTA_UI_APP_NAME=CortaCompat` and
`TEST_RUNNER_CORTA_REAL_APP_NAME=CortaCompat`. To narrow a failed channel,
set `TEST_RUNNER_CORTA_REAL_CHANNELS=kitty` (or a comma-separated subset);
the default remains all four channels. Keep the custom suffix ending in
`.dev` so development-only startup/update protections still apply; headless
hosts bypass those services independently. The human must enable notifications for that identity;
the test never changes system permissions or Focus.

The test launches actual Claude with a per-invocation settings overlay and
manual Bash approval. It asks only to create a disposable marker in the
`real-claude` stage, checks a background permission notice, retains Dock
tile screenshots, clicks back to the permission prompt, approves that
invocation only, and waits for `done`. It repeats with `auto`, `iterm2`,
`ghostty` and `kitty`, checking the real transcript for each explicit OSC
channel. After completion, each explicit channel must also deliver the real
idle-reminder text while the pane is not blocked. The fixed 7501 permission
notice cannot satisfy that check. Dock tile screenshots require human visual
review; capture alone does not validate their contents. It reads normal Claude account configuration; transcripts can
contain private context and must stay local. Remove them with the fixture
root. Failure, cancellation and auth-required lifecycles need separate
acceptance; this test does not claim them.

The background-safe checks for this integration are `ProgramSignalsTests`
(core), `PaneAgentsTests`, `AgentWaitGateTests`, `ProgramNotificationTests`,
`AgentTabViewTests` and the notification routing tests under the headless
host described below. In pane tests, use `deliverAgentTestOutput` before
simulating a process exit. A title can change while the reader is still
identifying the foreground program. The output callback carrying that
title runs after the reader has finished the check.

Wire fixtures independently transcribe 2.1.310's emitters, including BEL/ST,
all typed states, optional blocked kind, main plus 32 subtasks, and kitty's
body packet without `d=0` followed by its empty final packet. These distribution-derived fixtures are distinct from the checked-in,
text-redacted `Golden/claude-2.1.310-signals.json`, which replays actual PTY
captures of cancellation, failure, auth waiting, a subtask and abrupt exit.
Notification
policy tests inject asynchronous authorization, submission failure and late
completion; they never request permission or post a real native notice.

`RealClaudeLifecycleTests` is a separate billable/background-PTY acceptance
suite. After explicit authorization, run it with `CORTA_REAL_MODEL_ACCEPTANCE=1`,
`CORTA_REAL_CLAUDE`, `CORTA_REAL_HOME`, `CORTA_REAL_CWD` and optionally
`CORTA_REAL_EVIDENCE` (a private local evidence directory):

```sh
CORTA_REAL_MODEL_ACCEPTANCE=1 \
CORTA_REAL_CLAUDE=/absolute/path/to/claude \
CORTA_REAL_HOME=/path/to/authenticated/home \
CORTA_REAL_CWD=/path/to/already-trusted/checkout \
swift test --package-path CortaTerminal --filter RealClaudeLifecycleTests
```

It cancels a real Bash permission with Esc (never approves the sleep), uses
an invalid model for an API failure, runs a single Agent worker that only
replies OK, and kills only its own unreaped CLI child to verify an integrated shell clears stale Waiting after
SIGKILL (including a CLI left on the alternate screen). The auth-required
case supplies an intentionally invalid
OAuth token in an isolated configuration directory: it cannot recover or
rewrite the user's account. All cases disable hooks and nonessential
traffic and retain private local transcripts under printed directories.
They cover those specific flows, not every failure reason or auth recovery.
Normal-account cases can produce Claude's usual account/session bookkeeping;
the harness supplies settings only as per-invocation overlays. Remove the
printed evidence directories after review.

Coverage limits must remain explicit: auth recovery and notification clicks
after pane regroup/restart are not exercised by these live cases (routing
policy has separate unit tests). Dock screenshot contents require visual
review for each acceptance run. Record version, input,
observed bytes, UI outcome and result in the PR. A test's existence, a retained
screenshot, or a skipped opt-in test is not a passing result. Do not run the
billable/foreground checks without the user's authorization; background-only
work must report them as unverified.

Remove both printed directories once the development app has exited, and prepare
fresh ones for each run: a test leaves its settings in them, and
`SystemStatusAndThemeEditorUITests` then fails on the second run.
Build into the default derived data, not a `-derivedDataPath` under a
private temporary directory: the fixture launcher starts the app by URL
from the test bundle's products, and from there the launch never gets a
process ID — six fixture tests fail with that while every test launched
through the default target passes.
`InputSourceIndicatorUITests` and `DirectoryCompletionUITests` report a
setup failure when the root or their config is missing, or the fixture
prompt did not load. Their shared launcher also isolates `HOME` and
`ZDOTDIR`; a missing fixture must never be counted as feature coverage.

### Running app suites without a window

The hosted Unit job runs the full plan with `CORTA_HEADLESS_TESTS`.
The Debug host installs the command menu but suppresses activation, the
initial window and shell, update checks and secure-input monitoring.
The flag is confined to test builds. If the same host stays alive for
two minutes, CI logs a stack sample to help diagnose hangs before the
job timeout. To run selected offscreen suites locally, use these commands.

```sh
xcodebuild build-for-testing -project Corta.xcodeproj -scheme Corta \
  -testPlan Unit -destination 'platform=macOS' -derivedDataPath /tmp/corta-headless \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS='DEBUG CORTA_HEADLESS_TESTS'
xcodebuild test-without-building -project Corta.xcodeproj -scheme Corta \
  -testPlan Unit -destination 'platform=macOS' -derivedDataPath /tmp/corta-headless \
  -only-testing:CortaTests/DamageTrackingTests \
  -only-testing:CortaTests/RenderReferenceTests
```

Under `Benchmark` the flag is `BENCHMARK CORTA_HEADLESS_TESTS`, and the
Release plan's offscreen suites (`FrameCPUBaselineTests`,
`InstanceUploadBenchmarkTests`, `RenderAllocationTests`) run the same way.
The Benchmark host omits the menus. Select unattended cases individually.
Tests that order windows or change focus can still affect the desktop.
Interactive verification is tracked separately under D14.

For V2 panel fixtures, pass `TEST_RUNNER_CORTA_SHOTS=1` to the second
command above and select `CortaTests/TerminalPanelTests` and
`CortaTests/PaneComposerTests`. The result bundle includes Quick Jump,
Recent Failures, workspace search and four draft previews. The capture
helper checks that the window remains hidden and paints the window
background behind translucent controls. These fixtures cover content
and layout. Use a foreground check for material, focus and keyboard
routing.

### Terminal feedback regression (#213)

The UI runner is sandboxed; Corta and its spawn helper cannot reliably use
fixtures inside that runner's container. Prepare a disposable shared stage
before running the tab, font and appearance regression:

```sh
TASK_STAGE=$(CortaUITests/stage-feedback-ui.sh)
TEST_RUNNER_CORTA_FEEDBACK_STAGE="$TASK_STAGE" xcodebuild test \
  -project Corta.xcodeproj -scheme Corta -testPlan UI \
  -only-testing:CortaUITests/SearchAndTabUITests/testFeedbackAppearanceTabsAndFontSize
```

The test checks the actual configuration write and dark/light pixels, not
only whether clicking a menu succeeded. It also verifies in-place tab
rename, Escape cancellation, tab shortcuts, right-click New Tab and theme
preview. Without the shared stage it reports a skip with the setup reason.
Remove the printed stage after the development app has exited.

### Measuring input alongside continuous output

Build the Release tool and its PTY helper in the same directory.

```sh
swift build --package-path CortaTerminal -c release --product corta-exec
swift build --package-path CortaTerminal -c release --product corta-bench
bin=$(swift build --package-path CortaTerminal -c release --show-bin-path)
"$bin/corta-bench" --interactive --passive-neighbours
"$bin/corta-bench" --interactive --passive-neighbours --paced
```

The first command after the builds sends the next key on echo. The paced
run pauses 1 ms before each write, outside the echo timer. Compare the
per-key percentiles with combined output rows per second. For each
neighbour the paced run also checks progress every 250 keys. Its last two
columns give the smallest interval in rows and the number of intervals
without progress. A single pane has no neighbours and reports zero for
both. Run both orders on the same Mac and separate busy and quiet samples.

### Measuring the render loop

A render-loop change records a new frame-CPU baseline (`DECISIONS.md`
D17), and the baseline is a Release number:

```sh
results=$(mktemp -d)
TEST_RUNNER_CORTA_BASELINE_OUTPUT="$results/frame.txt" \
TEST_RUNNER_CORTA_UPLOAD_OUTPUT="$results/upload.txt" \
xcodebuild test -project Corta.xcodeproj -scheme Corta \
  -testPlan Release -configuration Benchmark -destination 'platform=macOS' \
  -only-testing:CortaPerformanceTests
cat "$results/frame.txt" "$results/upload.txt"
```

Take three runs before the change and three after, on the same machine
and toolchain. `-configuration Benchmark` is not optional: without it the
scheme's Debug configuration builds the same plan, and the report's first
line says `Debug, -Onone`. `Benchmark` is Release's compiler settings with
the development identity (D22), so the test host is `CortaDev.app`.

The measuring suites live in their own bundle, `CortaPerformanceTests`,
which imports the app without `@testable`: `-enable-testing` inhibits the
optimisation a Release figure exists to see, and every file in
`CortaTests` needs it. A suite added there can reach only what `Corta`
declares `public`. `PERFORMANCE.md` §5.8 has the recorded numbers and what
the figure does and does not include.

For an offscreen comparison, include
`'SWIFT_ACTIVE_COMPILATION_CONDITIONS=BENCHMARK CORTA_HEADLESS_TESTS'`
in the build arguments. The large-grid attachment records the median
instance bytes copied as well as CPU submission times. Check local
edits, full rebuilds and small panes separately. The Debug suite
`GlyphUploadTests` checks all three Metal slots and compares the pixels
of queued edits with a full redraw.

### Measuring the app

The numbers `PERFORMANCE.md` §5.6 quotes from a live window come from
four commands, run from the repository root on the machine the numbers
are for (§5.2). None of them reads or writes your configuration: the
Benchmark build is `CortaDev.app` (D22).

```sh
# 1. Launch time, idle and occluded CPU, 1/2/4-pane floods, window
#    memory, scripted keypress → glass. About five minutes; it drives the
#    keyboard and the front window, so leave the machine alone.
xcodebuild test -project Corta.xcodeproj -scheme Corta \
  -testPlan Release -configuration Benchmark -destination 'platform=macOS' \
  -only-testing:CortaUITests/MeasurementUITests

# 2. Energy: per-process CPU, idle wakeups and App Nap, recorded while
#    command 1 runs in another terminal. Filter the trace on CortaDev.
xcrun xctrace record --template 'Activity Monitor' --all-processes \
  --time-limit 6m --output .build/traces/energy.trace

# 3. Where the latency goes: the os_signpost chain (§5.3), recorded while
#    command 1's keypress test — or a person — types.
xcrun xctrace record --instrument os_signpost --all-processes \
  --time-limit 90s --output .build/traces/signposts.trace

# 4. A person typing (the --manual kind, §5.7) or scrolling: launch the
#    Benchmark build with the rings on, type ~300 digits, read the lines.
xcodebuild build -project Corta.xcodeproj -scheme Corta \
  -configuration Benchmark -derivedDataPath .build/measure -quiet &&
  CORTA_RESTORE_WINDOWS=0 CORTA_RENDER_METRICS=1 SHELL=/bin/sh \
  .build/measure/Build/Products/Benchmark/CortaDev.app/Contents/MacOS/CortaDev &
  log stream --style compact \
  --predicate 'subsystem == "dev.noahqin.Corta" AND category == "render-metrics"'
```

Command 1 prints every figure on a line starting `measurement:` and
attaches the raw summary lines to the result bundle. The distributions —
`keypressToPresent`, `cpuFrame`, `gpu`, `drawableWait` — are what gets
quoted; XCTest's launch, CPU and memory metrics are averages and are
regression baselines only (§5.1). It types with a Latin keyboard layout
selected and puts yours back afterwards. For an A/B, put
`TEST_RUNNER_CORTA_MAX_DRAWABLES=2` or `TEST_RUNNER_CORTA_FRAME_LATENCY=1`
in front of it; the test passes the variable to the app.

Machine-wide power in watts needs `powermetrics`, which needs root: `sudo
powermetrics --samplers cpu_power,gpu_power -i 1000` beside command 1, when
the person running it chooses to. Nothing here asks for it.

With `CORTA_RENDER_METRICS` set, the frame rings also report `wakeHop`,
`callbackLead`, `firstAfterResume`, `resumeToCallback` and `frameInterval`.
`firstAfterResume` is a presentation lead and `resumeToCallback` the wait
since resume: do not add `firstAfterResume` and `callbackLead` as separate
stages. Only uninterrupted ticks count towards `frameInterval`.
`gpuExecution` comes from Metal 4's own start and end timestamps and
`gpuFeedbackDelay` from GPU end to the completion callback; the `gpu`
submission-to-feedback figure stays the one quoted. The flood tests print
both, with `drawableWait`, beside `gpu` whenever their rings filled, so a
`gpu` tail can be read as a wait for a drawable, GPU work or a late
callback (#337, question 3); the header names `CORTA_FRAME_DRIVER`.

Additional measurements:

- **A Kitty image to glass.** Place a 4096 × 4096 PNG at
  `measurement/corta-4096.png` under the newly prepared fixture root
  (`sips -z 4096 4096 docs/brand/about.png --out "${UI_FIXTURES}/measurement/corta-4096.png"`),
  install `kitten`, and run Release-plan
  `MeasurementUITests/testKitty4096PNGToGlass` under Benchmark with the
  stage `stage-ui-fixtures.sh` prepares. `imageToPresent` runs from the
  final payload being stored to a drawable with the image on it.
- **Reader priority under real producers.** `corta-bench --reader-qos`
  compares reader scheduling, with `--utility` for the background side;
  `--real-producers` runs three cold Swift builds and ten-pass `find`s
  through PTYs instead (`--repository <package>`, `--root-find` or
  `--bounded-root-find` choose what they build and walk). Its figures are
  CPU and wall-time proxies, not watts.
- **Interactive echo.** Run `swift run --package-path CortaTerminal -c release corta-bench --interactive`
  twice, adding `--passive-neighbours` on the second invocation. Alternate
  the order on subsequent pairs. The two drivers are a real zsh line
  editor without user startup files and a raw echo process. Each sends
  1,000 keys at 1, 4 and 8 panes and verifies the resulting cells. Check
  errors and the slowest producer's row count alongside p50, p95 and p99.
  The clock stops when the grid reflects the key. Display latency needs
  the interactive test in `PERFORMANCE.md` §5.7.
- **Session endurance.** `swift run --package-path CortaTerminal -c release corta-bench --stability`
  opens and closes 100 PTYs. Add `--eight-hours` for 480 cycles spaced
  one minute apart. Check the final cycle number, cumulative errors,
  descriptors and footprint in the CSV. Each cycle resizes a PTY, checks
  echo and verifies a marker across resize, compression and search in a
  long-lived history. The process exits nonzero if any cycle fails.
  Check for 480 consecutive samples and at least 28,800 elapsed seconds
  in a single process. Keep interrupted attempts separate. The
  [eight-hour measurements](PERFORMANCE.md#eight-hour-session-endurance)
  include the first and last hours and the highest sampled footprint.
- **GPU resource lifetimes.** `TEST_RUNNER_CORTA_STRESS_SECONDS=300` with
  the whole `CortaTests/ImageMemoryAndTextureTests` suite; check the printed
  cycle count, since a method-only filter can select no Swift Testing case.

### Against other terminals

`PERFORMANCE.md` §5.5 compares Corta with Ghostty and iTerm2 on one
machine, with Typometer for keypress-to-glass and `alacritty/vtebench` plus
a timed `cat` for throughput. The tool that configured and launched the
three for that run, with its Typometer settings and pitfalls, is
[`script/cross-terminal.swift` at the commit that last carried it](https://github.com/noah-qin/Corta/blob/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/script/cross-terminal.swift);
it changes none of the three terminals' own settings (D13). Restore it from
there to repeat the comparison.

The 2026-11-20 run (#549) added memory, idle and launch, and its pull
request has the recipe. Two traps it hit with iTerm2 3.7: a killed iTerm2
leaves its sessions running in `iTermServer` and restores them at the next
launch, so each test window must be closed and iTerm2 quit through
AppleScript; and a window running a program asks before closing, so the
temporary dynamic profile sets `"Prompt Before Closing 2": 0` (it applies
only to that profile, removed after the run).

For the #627 throughput comparison, generate the workload files once
for all three terminals. Use the [pinned vtebench source](https://github.com/alacritty/vtebench/tree/ead80032e57dee2e75f0b51f2ea67528647d9944).
In a scratch copy of its benchmark recipes, use the measured window
dimensions (120 columns and 30 rows) in place of the `tput` calls and
remove the `ps`-derived TTY assignments. On macOS, BSD `ps` pads the TTY
field, and `tput` can return terminfo's 24 rows when its output is
captured. Those results can silently change the payload or scroll
margins. Run each recipe with its original working files and check
that it emits nonempty bytes with no errors. Wrap each captured
`setup` or `benchmark` in an executable script that cats its bytes and
point `vtebench --benchmarks` at that directory. The 120 × 30
`dense_cells` payload is 2,527,278 bytes including its SGR and print
sequences. The `scrolling_top_region` setup ends in `CSI 2;30 r`.

Before each session, check `stty size` and enable `opost onlcr` on the
benchmark PTY so newline output undergoes the same translation in all
three terminals. Use the one-pane 18 pt throughput profiles described
in [#628](https://github.com/noah-qin/Corta/pull/628), with the test
window frontmost, and record the session order. Pass `--silent --dat`
to save the individual write times. Run `cat` on the 100 MiB corpus three
times through the same window and divide bytes by elapsed time. Repeat
in three sessions and report the pooled median and the range of session
medians.

### Which environments can run the render tests

Measured 2026-09-25 (issue #107). `scripts/metal-capability.swift` is the
one implementation of the question — `ci.yml` prints it on every run,
`render.yml` requires it, and you can ask it yourself:

```sh
swift scripts/metal-capability.swift                  # print the families
swift scripts/metal-capability.swift --require-metal4  # exit 1 without Metal 4
```

| Environment | Device | `MTLGPUFamily.metal4` | Families |
| ----------- | ------ | --------------------- | -------- |
| GitHub hosted `macos-26` | `Apple Paravirtual device` | **no** | `apple5` |
| Apple silicon hardware (M1 or later) | e.g. `Apple M5` | yes | `metal4`, `apple9`, … |

Metal 4 is the only renderer (#109), so the hosted runner cannot build
one at all, and a pane there shows the "does not support Metal 4" failure
and starts no shell — the same thing a user in a virtual machine sees.
Every suite that renders, or that needs a working pane (a live session, a
font size the renderer applied), carries
`.enabled(if: MetalRenderTarget.supportsMetal4, …)`, so a run without the
family reports it as *skipped, with the reason*. That is not done to keep
CI green: those tests have nothing to test on that GPU, and running them
there would test the failure pane instead. `Metal4UnavailablePaneTests`
is the reverse — enabled only *without* Metal 4 — and holds the failure
pane to its message, to starting no shell, and to surviving a font-size
and a focus change. Until #107 measured this, the Metal 4 tests returned
early instead, which is indistinguishable from passing: every one went
unexecuted on CI for the whole of 1.0 while the job stayed green.

`ci.yml` prints both halves of that on every run: the capability line
before the build, and `tests: total=… passed=… skipped=…` after it. The
hosted Unit step has a 35-minute limit within the 45-minute job so a
stall can still leave diagnostics. The summary must contain consistent
counts, at least one pass and no failures (including expected failures).
Download `app-test-evidence` within 14 days for the summary, method-level
results and any sample of a slow test host. A failed run also keeps the
available `xcresult-app` bundle. A terminated run can leave incomplete
files. Missing results are never evidence of a pass.

Metal 4 hardware is therefore the only place those tests mean anything,
and there are two ways to get there:

- `.github/workflows/render.yml` — the same test plan on a **self-hosted**
  Apple silicon runner. It is `workflow_dispatch` only, on purpose: this
  repository is public, and a `pull_request` trigger would let a stranger's
  fork run code on the maintainer's machine. It fails before the tests if
  the machine does not report `metal4`, and records which Xcode produced
  the result.
- Locally, on any Apple silicon Mac:
  `xcodebuild test -scheme Corta -testPlan Unit`, with the result recorded
  in the pull request before a release. The launched-app check
  (`CONFORMANCE.md` §4.4) is done on the same machine
  and carries the rest of the guarantee.

That is the trade #107 measured and #109 accepted; it is not a reason to
keep a second backend alive.

**Whole frames against a reference.** `RenderReferenceTests` compares
complete frames — the synthetic quad scene, an empty frame's clear, and a
terminal frame with a Kitty image, a selection, current and other search
matches, a hovered link and each cursor shape — with the PNGs in
`CortaTests/Renderer/RenderReferences/`. They were recorded from the classic Metal
path before #109 removed it, so they are the before/after comparison that
replaced comparing two live backends: one code value per channel is
blend rounding, anything more fails with both images attached.
`TEST_RUNNER_CORTA_RECORD_RENDER_REFERENCES=1` rewrites them; use it only
for an intended visual change, and inspect every PNG it writes. They were
recorded with Menlo 14 on macOS 27; a macOS release that changes glyph
rasterisation fails them, which is the signal to look, then re-record.

### Waits are ceilings, and CI gets a bigger one

The app suite waits on real child processes printing, a reader loop
observing an exit, a debounced sweep settling — latencies that belong to
the machine rather than to the code. Those figures are written so that
reaching one means something is genuinely wrong, which stops being true on
a saturated runner: `childExitOnItsOwnShowsAToast` waited ten seconds for a
toast and did not get one on a run where nothing was broken.

`CortaTests/Support/TestTimeout.swift`'s `testTimeoutScale` multiplies every such
ceiling. CI sets `TEST_RUNNER_CORTA_TEST_TIMEOUT_SCALE=3`, which
`xcodebuild` delivers to the test host as `CORTA_TEST_TIMEOUT_SCALE`;
nothing else sets it, so a local run keeps the written number and a genuine
hang still fails quickly.

The core package has the same knob under the same name (#129) and CI sets
it there too — as `CORTA_TEST_TIMEOUT_SCALE` directly, because `swift test`
runs the tests in-process rather than inside a host. It was introduced for
the nightly sanitizer lane and for a while *only* that lane set it, so on
ordinary CI the deadlines it was meant to relax were still their original
length; that is why #128 recurred there.

It scales a *ceiling*, never a sleep: a wait finishes as soon as its
condition holds, so a larger ceiling costs nothing on a healthy run.

Ceilings are measured on `SuspendingClock`, which stops while the Mac
sleeps. On `ContinuousClock` or `Date` a closed lid mid-run spent every
deadline in flight at once: two unrelated app tests failed together, each
"after" less than its own ceiling, across a 93-second clamshell sleep.
Only an instant a production API takes keeps that API's clock.

**It is not a substitute for a test that races.** An assertion that
something has *not* happened yet, or one that compares against a value
sampled before the event it is about, gets rarer under a bigger ceiling and
no more correct. Three of the four flakes fixed alongside this were of that
kind and were rewritten instead.

### The test host cannot reach your own configuration

The Debug configuration builds a separate application — `CortaDev.app`,
bundle identifier `dev.noahqin.Corta.dev` (D22) — and `AppPaths` gives any
bundle whose identifier ends in `.dev` a stage directory. A *unit-test
host* goes one step further: XCTest sets `XCTestConfigurationFilePath` in
it, and with no explicit stage `AppPaths` gives it a throwaway one,
`$TMPDIR/Corta-Tests-<UUID>`. So the suite reads and writes nothing of
yours — not `~/.config/corta/config`, not
`~/Library/Application Support/Corta/`, not the development build's own
`Corta Dev/` (the one you run day to day), not `~/.zshrc`. Nothing has to
be set on the command line for that to hold. A clean exit removes only
that host's implicit stage after its writes finish. An explicit stage remains
with the caller. After an abort, check the run's exact path before removing it.
Later runs leave siblings alone.

The test runner and staged UI app exchange clipboard text through a
private pasteboard per test launch. Unit tests use private boards too.
Use a fresh `stage-ui-fixtures.sh` root for UI tests, including the remote
bootstrap, shortcuts, settings menu and split-window checks.
Measurement PID files live alongside the shell under `measurement/`. The remote
fixture refuses existing paths and checks its directory identity and nonce
on cleanup. Its editor accepts only regular files under the remote edit
directory and rejects symbolic links and hard links. Agent recognition
tests create npm and Homebrew layouts under a temporary home. A unit-test
pane starts, falls back and reconnects with a private shell home under
the stage and a minimal environment. Explicit preset values still apply.

Test stage isolation dates from 2026-10-02. Before it the test host used the
development build's stage, and a sanitizer abort between
`commandHistoryBounds`' write and its `defer` left
`command-history-limit = 0` in the developer's `Corta Dev/config`; every
later run that expected a command record then failed, and the
development build silently stopped recording command history.

`CORTA_STAGE_DIR` still overrides the choice, which is what stages a
*Release* build for a launched-app check. UI tests launch the app as a
separate process, which XCTest does not mark, so they keep the
development stage unless they set `CORTA_STAGE_DIR` themselves.

### A Release build without the Developer ID certificate

A contributor with no signing identity can build the Release configuration, but
the result does not launch as built: with `CODE_SIGN_IDENTITY=-` the app is
ad hoc signed with the hardened runtime, and dyld refuses `Sparkle.framework`
(which carries its own Team ID) with *mapping process and mapped file
(non-platform) have different Team IDs*. Re-sign the whole bundle ad hoc, once,
after the build, then launch it staged:

```sh
xcodebuild -project Corta.xcodeproj -scheme Corta -configuration Release \
  -derivedDataPath .build/release-check \
  CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO build
app=.build/release-check/Build/Products/Release/Corta.app
codesign --force --deep -s - "$app"
stage=$(mktemp -d)
CORTA_STAGE_DIR="$stage" "$app/Contents/MacOS/Corta"
```

`--deep` matters: it gives the app and Sparkle the same ad hoc identity, which
is what library validation compares. The scratch `CORTA_STAGE_DIR` keeps the
run off `~/.config/corta/config` and `~/Library/Application Support/Corta/`;
remove it afterwards. The re-signed bundle is for a launched-app check only,
never for distribution. The shipped entitlements do not carry
`com.apple.security.cs.disable-library-validation` and must not gain it to make
this work, and the official release is signed as `release.yml` says (D20,
D26).

### Downloads to a volume without ACLs

exFAT, FAT and some SMB shares answer `ENOTSUP` when a download clears its
inherited ACL. The real-server test for it is opt-in, because it needs such
a volume mounted; a scratch disk image, mounted out of sight and removed
afterwards, is enough:

```sh
dir=$(mktemp -d)
hdiutil create -size 64m -fs ExFAT -volname CortaNoACL -o "$dir/noacl.dmg" -quiet
hdiutil attach "$dir/noacl.dmg" -nobrowse -mountpoint "$dir/mnt" -quiet
CORTA_NOACL_VOLUME="$dir/mnt" swift test --package-path CortaTerminal \
  --filter downloadToVolumeWithoutACLs
hdiutil detach "$dir/mnt" -quiet && rm -rf "$dir"
```

On 2026-10-02 it passed with the fix and failed with `errno 45` without it.

### The application under the thread sanitizer

```sh
TEST_RUNNER_CORTA_TEST_TIMEOUT_SCALE=3 TEST_RUNNER_TSAN_OPTIONS=halt_on_error=0 \
  xcodebuild test -project Corta.xcodeproj -scheme Corta -testPlan Unit \
  -enableThreadSanitizer YES -only-testing:CortaTests
grep -c 'WARNING: ThreadSanitizer' <log>
```

`halt_on_error=0` collects every report in one run instead of stopping at
the first; the scale gives the sanitizer's slowdown the same headroom CI
gets. A test that indexes into a result after a wait must `#require` the
wait, or a slow run crashes the whole host instead of failing one test.

### Launching the app in isolation

App-layer changes are verified by launching the app (`DECISIONS.md` D14).
The `Corta (Dev)` scheme is that launch: ⌘R in Xcode, or

```sh
xcodebuild -project Corta.xcodeproj -scheme 'Corta (Dev)' \
  -configuration Debug -derivedDataPath .build/run build
open -n .build/run/Build/Products/Debug/CortaDev.app
```

It runs beside an installed Corta rather than over it — a different
identity, a different icon, its own configuration — so it can be rebuilt,
crashed or killed while you keep working in the installed one. The
development build also never offers to move itself into `/Applications`
and carries no updater.

Logs and telemetry come from the ordinary tools, since both builds log
under the same subsystem:

```sh
log stream --info --predicate 'process == "CortaDev"'
log stream --info --predicate 'subsystem == "dev.noahqin.Corta"'
```

Accessibility attribute queries are opt-in debug diagnostics. Launch with
`CORTA_ACCESSIBILITY_TRACE=1`, then use `log stream --debug --predicate 'subsystem == "dev.noahqin.Corta" and category == "accessibility"'`.

If the console reports `(Metal) mdb_txn_commit error: MDB_MAP_FULL`, quit
other development instances and run `./scripts/build-and-run.sh --repair-metal-cache`.
This stops this checkout's app, backs up only Corta Dev's Metal archive
usage index, then builds and launches. Metal recreates the index; the
installed app and settings are untouched. The backup path is printed.
The published archive and its temporary file both use stable names. A
disposable XCTest stage builds pipelines in memory unless a test explicitly
exercises archive persistence. Existing full indexes can still need a repair
once all development instances are closed.

The system input method can also log `IMKXPCServerProxy` secure-decoding
warnings and `TextInputUI` ViewBridge cancellation. A BaseBoard task-port
message naming WindowServer, or SQLite's missing `/private/var/db/DetachedSignatures`,
is not an app-owned XPC or database failure. Capture the full subsystem,
process and symptoms when investigating them. Do not disable input methods,
change WindowServer privileges, create the system database or globally
suppress logging to make the console quiet.

`CORTA_RESTORE_WINDOWS=0` (set by the `Corta (Dev)` scheme) skips the
restore, and `SHELL` names the shell to spawn — pass it in the environment
of the launch you control, never through `launchctl setenv`. Then run the
launched-app check in
[conformance §4.4](CONFORMANCE.md#44-app-layer-verification-requires-a-launched-app).

**Window-free UI checks.** Use an isolated stage with window restoration
disabled. Keep the host inactive and windows unordered. Record visible window
count and process activation with each capture. Render synthetic content and
read back Metal layers separately when a view snapshot omits the terminal.
Record which states were injected. Never submit test commands or modify
devices, credentials or saved workspaces to capture a confirmation.

Inspect the accessibility tree after entering text. Check the editable find
cell as well as its parent, palette headings, selection and disabled rows.
With VoiceOver on in a foreground session, use Up and Down in the palette.
The selected result should be spoken once while the search field keeps focus.
Check the first and last rows for repeated announcements and verify that
disabled commands are skipped. For ⌘N listen for both the Command modifier
and the letter N. Changing the query alone should not trigger
the arrow-key announcement.

Clear the simulator app filter and check that focus returns. Exercise Return,
keypad Enter and Escape on a disposable host-key sheet with a stubbed reply.
Check that workspace clearing has no destructive default.

**Glass under the accessibility settings.** Reduce Transparency and
Increase Contrast are system settings, so they are not switched to check
the find bar and the command palette. The development build's
`--glass-preview` launch argument opens one window with both in all four
combinations over a terminal background; light or dark follows the
`appearance` in the stage's `config`. The system's own glass still follows the machine's real settings, so the preview shows the four rows truthfully only with both settings off. Capture it with a throwaway XCUITest's
`window.screenshot()` rather than the whole screen.

Never change global hotkeys, secure-input state, shell startup files or
`launchctl` environment variables just to test (D13). Prefer injected
dependencies and per-process environments. Use temporary directories for
fixtures and clean up the resources you create.

### Primary button contrast

Compare active windows in light and dark appearance on the same background.
Use an isolated process per accent. Test the app default and the blue,
purple, pink, red, orange, yellow, green and graphite system overrides.
Include a SwiftUI primary button, an AppKit primary button, a selected
segment and an active circular icon. Keep a secondary action and a disabled
primary action nearby. Check the disabled state on both sides of the style
modifier and verify the default and cancel shortcuts.

Record the screenshot profile, scale and modal fill in a rectangle inside
each control. Compare the label and fill in the same color space. Keep
the unrounded ratios when screening ordinary text at 4.5 to 1 and
essential icons at 3 to 1. A screenshot samples one backdrop. Repeat the
check in a real sheet. Switch focus to a second window and back. In both
appearances, check that AppKit releases its title color when the accent
disappears and restores it with the accent. Check the selected segment
and circular symbol against the untinted background in both light and
dark windows. Verify separately that a solid selection with Reduce
Transparency still uses the contrast rule. Check disabled controls for
a distinct state separately.

### Simulator presentation and CLI verification

The headless `CortaSocketServerTests.cancelOnGrantChange()` test uses a
local socket. It waits for the request handler to start before revoking
the grant. Check that the handler sees cancellation, the client receives
`CANCELLED`, the original credential stays valid for discovery and a
second pane can still make requests.

Use a staged Release build and a disposable simulator. Enable
`simulator-cli` only in that stage. Launch with
`CORTA_SIMULATOR_METRICS=1` and capture standard error. Open a new regular
pane and grant the required permissions under **Shell ▸ Terminal and
Connection ▸ Simulator Permissions…**. Grants expire after 15 minutes.
Run the [simulator CLI examples](CONFIGURATION.md#simulator-testing)
from that pane against the test UDID. Verify the foreground app on Android.
Select a form field by its accessibility identifier, enter text, save,
and assert the new label.
Also assert an absent label and check for `ASSERTION_FAILED` and a nonzero
exit. Check that a recording contains decodable, changing frames.

For a cold start, launch a Pixel and select a stopped Duo before Android
finishes booting. Start the Duo and return to the Pixel. Check both
spinners in the picker, then check that the Pixel stays selected when
the Duo finishes. Repeat with a restart. Use a new host process for
the first fold and capture the width of the native shell throughout
the transition. Compare the first close with a subsequent close.

Test the four native pose controls at rest and during rotation. Check
the hit regions as well as the artwork. Keep all icons upright. Verify
the selected hinge angle when closed, partly open and flat. Record the
complete interval from before each click until the content is stable.
Compare both raw panels and the embedded view with asymmetric labels.
Flag black frames, upside-down text, extra motion after the model stops,
missing touches, pre-shrink and clipping even if the display ID matches.

For Android, leave another app in the task stack and verify the launcher
is focused. At 1×, drag down about 22% of the screen in 90–190 ms inside
the open app drawer. Inspect the returned home screen. Repeat the drag
inside the app, after a long hold, and while zoomed. Check that only the
drawer flick receives extra travel. Confirm a newly installed system
image has finished any one-time window-management tutorial before
interpreting a successful tap response as an app interaction.

For a disposable iPhone Duo, verify **Unfold** opens the inner panel
and **Fold** returns to the cover. Check the active integrated display
using `xcrun devicectl device info displays --device <UDID>` and compare
the live surface dimensions and orientation. Tap a visible control on
each panel and verify the change in a new screenshot. Repeat with the
device renamed and verify a single-screen phone has no hinge control.
Test both request orders. Start recording in one pane and try to switch
screens from the sidebar. Then switch screens and try to start recording
from another pane before the display settles. The first request should
finish normally, and the second should leave the device and files alone.

Start in portrait, unfold, rotate clockwise, rotate back and fold.
Repeat under load. For each of the two panels, also test both landscape
directions. Start with a swipe that changes the app label, then tap an
off-center button to change it again. Wait for each label and check the
PNG dimensions. Alternate explicit `px` and `normalized` input. Use a
second portrait sample after returning to the cover. A nine-pose check
of this sequence caught a landscape tap that landed beside the button
even though the input request succeeded.

Verify the resulting orientation after activation,
including a guest that locks rotation. Compare the target of a tap with
the resulting UI change. Repeat in Screen only. Check the native
Device frame in both appearances and inspect the bottom edge for clipped
shadows. A host view in the hierarchy confirms loading. A guest screenshot
does not show the native 3D motion. Log visible motion separately.

For Android use a matching SDK skin, then an empty skin directory.
Exercise the open, half-open, closed and reopened states of a foldable.
Compare panel IDs and capture dimensions at every step. Keep the AVD
resolution and test workload fixed across cold boots when comparing
[memory profiles](PERFORMANCE.md#android-emulator-measurements).

For an agent test, start the agent in a new authorized test pane. Give
it a disposable device ID, an app and fresh media paths. Compare each
reported action with the CLI exit status, inspect the PNG and decode
the MP4. Repeat a denied action with that permission disabled in a new
pane. Retain the failure and retry results separately.

For a presentation test, keep the app window visible, wait for a live
connection, then scroll continuously in the guest. Collect idle,
scrolling and closed-sidebar samples separately. Each `sim-frame` line
contains the platform, submission time and presentation time. Use the
nonzero presentation timestamps for frame intervals. Count unpresented
drawables separately. Measure the host process and the selected emulator
process tree separately. A hidden or covered sidebar suspends the stream
and may report `offline` while the guest is still `Booted`. Discard
occluded intervals from the visible-window comparison. For background
runs, report guest frame statistics and offscreen GPU completions
separately from window presentation.

### Native controls and remote files

Run `SimulatorNativeTests` with `AndroidSkinTests` and
`SimctlManagerTests`. Compare emulator rotation, folded bounds (including
offsets), mode, sequence and timestamp before and after a turn. Read the
guest rotation lock before and after using Rotate. Verify a mirrored
Option-drag, wheel, right click, key, screenshot and GPS request. Verify
stream shutdown with the recorder active, including early failure.

The background Pixel Fold check used a 1080 × 2092 cover and 2208 × 1840
inner display with the local SDK skin. At 1×, 2×, 1×, 1.5× and 1× the
cover drawable widths were 438, 876, 438, 657 and 438 pixels. The inner
widths were 792, 1584, 792, 1188 and 792. Check actual Metal drawable
sizes against requests and the incoming stream at each step. Repeat
without skin resources to exercise the fallback. Check the source size
separately from the screenshot export.

Use a disposable output directory. Revoke access while starting a
recording, make the recorder exit early, then interrupt it after capture
begins. Check both the immediate error and the later save callback. For
a publish conflict, verify the original bytes and retry with the owner.
Let the 170-second timer fire without a stop request, and decode a frame
from each saved movie. On iOS also close a disposable helper parent
during capture and check that its recorder exits.

For Xcode 27, check DeviceKit loading and the live simulator views
independently of the CLI. In a local Duo test, the embedded hierarchy
contained two `SimDisplayRenderableView` instances and a
`RealityRendererHostView`. Hinge readings went from 0° to 180° to 0°.
With the native iPhone 17 Pro preview, a 382 × 762.5 point
frame scaled uniformly to 704 points tall inside a 720-point viewport.
Check the corners and the island separately. With `--mask=alpha`
iPhone 14 had a transparent notch while iPhone 17 Pro kept the island
black and made the outer corners transparent. Repeat with black and
ignored masks on the same guest screen.

In an offscreen fixture, a window reporting visible to its own view
tree allowed DeviceKit to advance the native model. On iOS 27.1,
cover → inner → cover captured 1398 × 2034, 2007 × 2853 and 1398 × 2034.
The raw surface matched the corresponding screenshot at all three
stops. A click, drag and Option-drag through the native input view
produced three distinct guest labels at each stop. Inspect a composited
frame separately. A CPU snapshot of the host view can miss the screen
mesh even when the shell and input work. For a background test, render
the isolated test panel’s own layer tree into a Metal target with
`CARenderer`. This preserves the DeviceKit screen mesh without recording
the desktop. After each transition compare the active panel with the
requested view. The physical orientation command can report portrait
while the cover still reports `rot270`. Check the output PNG as well.

Check the edge of the frame during motion as well as at rest. Capture
both directions in a narrow and a wide viewport. At each stop compare
the next action in the toolbar with the live surface and active screen.
Run the full sequence again in the opposite appearance. Also repeat
with frame collection disabled, using the Chinese toolbar at widths of
336 and 560 points. Send one mouse press and release per action through
the test panel. Alternate Unfold and Fold six times without retrying a
missed click. Check all seven resting states against the active display,
screenshot dimensions and next toolbar action. A completed input task
alone does not verify the new panel.

Before opening a native test view, disable automatic pasteboard sharing
in the test process's volatile defaults. Check the device-specific value
through the installed framework without starting a view. Require the
test device to report false and verify that the override did not affect
an unrelated UUID. Confirm that the session log contains no sync start
or clipboard transfers. Never read the contents of the Mac pasteboard
for this test.

Capture from before the first press through the last stable, readable
frame. Keep the original timestamps, including stalls. Compare a
visible, asymmetric label and a blue button above center on both
panels with the same markers on the embedded preview. Record the
time to the first movement separately from the time to usable content.
A dark interval, inverted label, second turn in a stationary shell,
preemptive shrink or clipped corner fails visual acceptance even when
the angle and the active display ID match. Mark sampling gaps explicitly.
Start from both landscape directions as well as portrait. Include rapid
reversals, the half-open preset and tapping the visible button after
each switch. Check the response inside the app.

Keep the toolbar outside the marker search region. The selected open
pose icon can be the same blue as the test button. Convert the image
row to a bottom-origin window coordinate once, taking the backing
scale into account. Record the guest event and the changed label.
Include a cold start with both device orientations reported as
`unknown`. Try opening before rotating and repeat after a single
rotation. Do not initialize tests by forcing the device upright.
Check for unwanted content rotation during a pause at an intermediate
tilt as well as at the final resting position. Repeat with both the
auxiliary screen stream and raw surface observer stopped after setup.
Keep sampling the embedded native view. See the [observed failures](PERFORMANCE.md#duo-display-changes-on-ios-273).

Delay the first active-display query and check that capture uses the
confirmed panel on retry. When both probes fail on a dual-screen device,
expect `DISPLAY_UNAVAILABLE` before writing an image or starting a
recorder. A cached touch target can still refer to the previous screen.

Repeat the hinge test on the exact installed runtime. The iOS 27.1
runner rejected both `XCUIHinge` endpoints. With Xcode 27.3 (27C47)
and iOS 27.3 (24C64), an independent UI test verified 0°, 90°, 180°,
90°, 0°, 180° and 0° in order. At each stop wait for the angle and
app frame, tap a counted button, and use `devicectl` to confirm the
active built-in display. Save the chosen panel via `simctl io` before
continuing. Both 90° and 180° selected the inner display. This runner
does not prove that the CLI uses XCUIAutomation. Check the CLI through
a real pane socket separately. On a device advertising `pinch`, verify
that input denial blocks both directions. Use a two-finger gesture
recognizer in the fixture. Require the recognizer's completion label,
reset it with a drag and repeat in the opposite direction. Verify that
`record start` fails during a switch without creating an output file.

For the embedded native controls use the actual SwiftUI buttons in an
isolated panel. Check the camera position through all four rotations
on the home screen, even when the guest continues to report portrait.
Try rotating before unfolding. Test interrupted input, changing panels
during recording, and the reverse order. Check cold start independently
from later taps. The native partly open preset reached 130° in this
test, distinct from the explicit 90° UI test request.

Run the SFTP header tests in Aqua and Dark Aqua. Check a promised file
in Finder, a cancelled transfer and retry, Quick Look on Space, Share
and a disconnect during download. A moved directory should be suggested
without altering `workspaces.json`. Confirm the mapping explicitly.
Try Undo after a rename and after an external configuration edit.
When testing Command History and the palette, commit IME composition
before using arrows, Return and Escape. Hold Return across a workspace
save and sheet dismissal for longer than two seconds. The first new
Return after release must be the only byte sent to the terminal.

### SFTP rows dragged to Finder

`SFTPDragProviderTests` holds the row's provider and the table's published
pasteboard to the rule: no file URL is advertised, a read during a hover
downloads nothing, a file arrives asynchronously from the folder it was picked
up in, and failures and cancellation complete the provider. The UI-plan case
`RemoteWorkflowUITests/testFileRowHeldOverFinderDownloadsOnlyWhenDropped` holds
a real drag over Finder with the real `sftp-server`. Only a real drag shows
what a destination does: reading the pasteboard in a test cannot say which
reads Finder makes, or that it waits. To measure it by hand, run a private
`sshd` on loopback as `scripts/verify-ssh-integration.py` does, point
`CORTA_SFTP_SSH` at a script running `ssh -F` with its configuration, add a
rate-limiting `ProxyCommand` so a large file takes a while, hold a row over a
scratch Finder folder, and time an AppleScript round trip to Finder meanwhile.

### The SFTP browser without a server

Debug builds offer **Help ▸ SFTP Development Preview**, or launch with
`./scripts/build-and-run.sh --sftp-preview`. It opens the real file-browser
view with read-only fixtures and example transfer rows. Navigate `/home/demo`,
`src`, `docs`, and `empty` to inspect connected and empty listings. No server,
credentials, or local file staging is used. The preview menu and fixture
client are excluded from Release builds.

### SFTP browser large-directory benchmark

Run `SFTPLargeDirectoryBenchmark` in the macOS Unit test plan with
`TEST_RUNNER_CORTA_SFTP_DIRECTORY_BENCHMARK=1` in the `xcodebuild`
environment. The window stays offscreen. Layout runs until the native table
has the expected rows and the requested row view exists. The benchmark feeds it
local fixtures of 10,000, 50,000 and 100,000 entries. Each size runs three
times and reports time to the first native table row, 12 scroll jumps
with 16 ms between inputs, a return to the parent directory after
scrolling, a separate jump to the last listing page, and filtering the
full directory down to a single visible match from that page.
The `gap` field reports the largest interval observed by an 8 ms
main-run-loop timer during each action. Use the same build configuration
and machine for comparisons. These timings exclude network latency and
display presentation. They are diagnostic rather than test thresholds.

### Environment switches

The app reads these from its own launch environment, and only through
`DiagnosticsEnvironment` (`Corta/App/DiagnosticsEnvironment.swift`). They are
measurement and staging seams, deliberately not config keys (D10): a
launch that sets none behaves as shipped. Set one on the launch you
control — or as `TEST_RUNNER_<name>` in front of `xcodebuild test`, which
hands it to the test host — never through `launchctl setenv` (D13). None
of these diagnostics switches reaches a shell: `ChildEnvironment` strips
inherited `CORTA_` names. The zsh bootstrap adds its own two temporary
`CORTA_USER_ZDOTDIR` variables to restore the user's startup paths.
`DiagnosticsEnvironmentTests` holds this table, that stripping and the
single reader to the code.

| Variable | Values | Builds | Effect |
| --- | --- | --- | --- |
| `CORTA_ACCESSIBILITY_TRACE` | `1` | all | Enables debug logs for accessibility attribute queries; off by default, including under Xcode |
| `CORTA_MAIN_STALL` | `<ms>/<period-ms>`, e.g. `8/33` | Debug / Benchmark only | Repeated bounded main-thread stall, to measure what a busy main thread costs a frame; ignored in Release |
| `CORTA_DIRECT_FULLSCREEN` | unset (default), `0`; in Debug / Benchmark also `1` or a comma-separated subset of `toolbar,mask,overlays,colorspace,present` | all; experimental values Debug / Benchmark only | For a full-screen window with one pane (#285), the default drops the corner mask; on macOS 27 or later it also selects present-by-copy. `0` disables those full-screen changes. On macOS 26 every window presents by copy as a compatibility path for #380, including when this switch is `0`. Debug / Benchmark can explicitly select `present` on later OS versions for controlled re-measurement. |
| `CORTA_FRAME_DRIVER` | `ondemand` (default), `displaylink` | all | `ondemand` paces with a `CADisplayLink` and acquires its own drawable, presenting an echo at once while the link is parked; `displaylink` is the `CAMetalDisplayLink` driver that was the default until #337, kept for an A/B (`PERFORMANCE.md` §5.7). Both use display synchronization |
| `CORTA_FRAME_LATENCY` | number ≥ 1 | all | The display link's `preferredFrameLatency` (default 2; `PERFORMANCE.md` §5.7) |
| `CORTA_MAX_DRAWABLES` | `2` or `3` | all | The drawable count for Metal layers (default 3 for the terminal and 2 for simulators) |
| `CORTA_XCUI_DEVICE` | simulator UUID | all | Opts a single iOS 27.3+ simulator into the separately started CortaProbe runner for posture control and accessibility inspection. |
| `CORTA_XCUI_BUNDLE` | app bundle identifier | all | Limits the optional CortaProbe hierarchy query to a foreground app on that simulator. |
| `CORTA_SIMULATOR_METRICS` | `1` | all | Writes simulator submission and Metal presentation times in monotonic seconds to stderr. Zero presentation time means the drawable was not displayed. No screen contents or device identifiers. |
| `CORTA_RENDER_METRICS` | any; an absolute path also writes there | all | Frame-timing percentiles to the `render-metrics` log category, and to the file until it reaches 16 MiB |
| `CORTA_RENDER_METRICS_FRAMES` | integer 1–6000 | all | Frames per CPU/GPU summary (default 600); `1` makes idle-cursor frame cessation observable |
| `CORTA_RENDER_METRICS_KEYSTROKES` | integer > 0 | all | Keystrokes per keypress-to-present summary (default 200) |
| `CORTA_RESTORE_WINDOWS` | `0` | all | Skips reopening last run's windows |
| `CORTA_STAGE_DIR` | absolute path | all | Config, Application Support and rc files move into it (`AppPaths`) |
| `CORTA_SFTP_SSH` | absolute path to an executable | Debug only | Runs in place of `ssh` for the SFTP browser, with the same argv; logged (`SECURITY.md` §4.3) |

The test suites read their own `CORTA_*` knobs — `CORTA_TEST_TIMEOUT_SCALE`,
`CORTA_RECORD_RENDER_REFERENCES`, `CORTA_STRESS_SECONDS`,
`CORTA_UPDATE_GOLDEN` and the benchmark output paths — described where
each is used above; the app never reads them.

## The update feed

`appcast.xml` on `main` *is* the live feed — `Sparkle-Info.plist`'s `SUFeedURL`
points straight at it, so merging a change to that file publishes it to
every running Corta. It is held to one invariant: **the feed, the
signature in it and the archive it points at describe the same bytes, and
that signature verifies under the `SUPublicEDKey` the shipped app
carries.**

`scripts/verify-appcast.swift` is that check, in three layers:

```sh
swift scripts/verify-appcast.swift                       # offline: structure, URLs, builds, key
swift scripts/verify-appcast.swift --archive dist/Corta-<version>.dmg --version <version>
swift scripts/verify-appcast.swift --download            # every item, against the published archives
```

- The **offline** layer runs on every CI run: well-formed XML, every item
  carrying a version, an integer build, an enclosure, a length and a
  base64 64-byte signature; each enclosure URL being exactly the GitHub
  release URL for its own version; build numbers unique and newest-first,
  since Sparkle offers whichever item has the highest one; and nothing in
  an item beyond those fields — no release notes, link, critical or
  informational flag, channel or rollout tag, which Sparkle acts on and
  the enclosure's signature does not cover. A channel-level
  `sparkle:bundleIdentifier`, when Sparkle 2.11's signer writes one, must
  be the single value `dev.noahqin.Corta`. A `sparkle-signatures` block,
  once the feed carries one (D20, amended 2026-10-08), must verify over
  every byte before it; from build 11 on the feed must carry one.
- The **archive** layer is what `corta-release-check check --archive`
  adds, offline, against the archive it already holds, with or without
  `--appcast` — `appcast.yml` runs it once the feed is signed, standing on
  `main` and passing the tag's commit as `--source-ref`. `corta-release-check
  package` cannot: it runs in `release.yml` before the release is
  published, and the feed is signed only after that (D20), so there is no
  signature yet. It verifies the feed alone and checks that the feed does
  not already publish the version, whose signed bytes a rebuild would
  never match; `--rehearsal` skips only that rule, for a dry run.
- The **`--download`** layer runs nightly and covers *every* item, not
  only the newest — an update nobody can install is equally broken
  whichever release it belongs to, and the older entries are the ones no
  release ever re-checks.

Presence of a signature was never the question. A signature made with a
private key whose public half is not the app's `SUPublicEDKey` is
well-formed, and every installed Corta rejects it: an update nobody can
install, with every other check green. The SHA-256 sidecar does not catch
that — it proves the bytes are the published bytes, not that the key pairs
with the app.

Exit status is the number of failed checks, as `corta-release-check` reports.
`scripts/tests/test_appcast_formats.py` holds the rejections to fixtures: a
feed changed after signing or stripped of its signature, another key, a wrong
length, an archive shortened or changed, and a bundle identifier other than
the shipping app's or named more than once. `test_appcast_workflow.py` reads
`appcast.yml` for what its signing job may run; it does not replace `actionlint`
or a rehearsal.

## Packaging

```sh
swift run --package-path CortaTerminal -c release corta-release-check \
  package path/to/Corta.app <version> dist --require-notarized  # finished image, sidecar, checks
swift run --package-path CortaTerminal -c release corta-release-check \
  check path/to/Corta.app --version <version> --archive dist/Corta-<version>.dmg \
  --appcast --require-notarized
```

Create, sign, notarise and staple the DMG through Release before using
`package`; it validates the finished image and writes its checksum, and
never rebuilds notarised bytes. It mounts read-only and checks the app
inside the image. The root is only Corta.app, an Applications symlink and
the Finder layout (`.DS_Store`, `.background/background.tiff`, both
regular files) on a volume named Corta; the image has no license agreement
and passes Developer ID, stapler and Gatekeeper checks. The feed verifier accepts immutable ZIP entries through
1.1.8 and requires DMG for later versions; nightly verifies both formats.

`corta-release-check` is the one implementation of the release rules
(`RELEASING.md`): versions, build number and, when the project declares
one, the application category against `project.pbxproj`,
license headers, the CHANGELOG naming the version and README providing
current download instructions (a versioned archive or a latest-release link
with a `Corta-x.y.z.dmg.sha256` example), arm64-only
executables (D21), the code signature, every Mach-O in the bundle (the app,
`corta-exec`, Sparkle and its helpers) signed with the hardened runtime, under
one team identifier, carrying none of the entitlements that undo it
(`ReleaseCheck.deniedEntitlements`: `get-task-allow`, library-validation,
`DYLD_*`, JIT and unsigned-memory exceptions) and searching only the bundle
and the system for libraries (`LC_RPATH` and dylib paths), the app's `SU*`
`Info.plist` values being exactly `Sparkle-Info.plist`'s, and — with the flags — the archive
and its sidecar, the feed item, Developer ID, the staple and Gatekeeper.
Every rule prints `ok` or `FAIL`; the exit status is the number that
failed. The judgements over text live in the `ReleaseCheck` library and
are unit-tested by `swift test --package-path CortaTerminal`; the checks
that need a signed, notarised app only run against one.

## Documentation

All Markdown changes first run the lightweight file-target check:

```sh
python3 -B scripts/check-doc-links.py
```

Configuration-reference changes also need the compiled consistency tests:

```sh
xcodebuild test -project Corta.xcodeproj -scheme Corta \
  -only-testing:CortaTests/DocumentationDriftTests
```

`DocumentationDriftTests` checks every local link and image in the
repository's Markdown, including files not yet staged. It does not follow remote URLs or fragments — review
those, and the rendered result, on GitHub or in a Markdown preview.
The same suite, part of the app suite, pins `docs/CONFIGURATION.md` to
the code: every key the config file is written with, and every `bind.`
command with its default, must have a matching row. Scalar defaults and the
complete INI example are also checked against a fresh `Configuration`,
including its documented nondefault values. Link existence alone cannot
verify these contracts. For release-tool changes, also run Python helper
tests and `swift test --package-path CortaTerminal --filter ReleaseCheckTests`.

## Lint

[SwiftLint](https://github.com/realm/SwiftLint) checks the sources, tests and
scripts that `.swiftlint.yml` includes; build trees and the generated
`CharacterWidth.swift` are excluded. Run it from the repository root:

```sh
swiftlint lint --quiet
```

It reports nothing, and a change keeps it that way by fixing the finding,
not by raising a limit. A rule the project adjusts carries its reason
beside it in `.swiftlint.yml`; a single suppression in the source states
its reason on the line above, as the one on
`TerminalRenderer.appendRowInstances` does. `swiftlint --fix` rewrites
files: run it only for the rule at hand, and review its diff. CI does not
run SwiftLint, for the same reason it does not run Periphery.

## Dead code

[Periphery](https://periphery.pro) finds unused declarations, parameters,
properties that are only ever written, `public` that nothing outside its
module uses, and unused imports. Its scans run locally from the CLI after
`periphery auth login`; nothing in CI runs it, because the repository's
Actions policy admits only GitHub's own actions. Two scans, each from its
checked-in configuration:

```sh
results=$(mktemp -d)
periphery scan --format json > "$results/periphery-app.json"
(cd CortaTerminal && periphery scan --format json > "$results/periphery-package.json")
```

The package scan reads the index SwiftPM's native build system writes to
`.build/debug/index/store`. A toolchain whose SwiftPM builds with
`swiftbuild` by default writes no index there, and the scan stops at
`index store path does not exist`. Build with the native system into a
scratch directory, then scan that index without building again:

```sh
cd CortaTerminal
results=$(mktemp -d)
swift build --build-tests --build-system native --scratch-path "$results/build"
periphery scan --skip-build --index-store-path "$results/build/debug/index/store" \
  --format json > "$results/periphery-package.json"
```

Read them together. The app scan cannot see the package's executables and
tests, and the package scan cannot see the app, so each reports
declarations the other uses: a declaration under `CortaTerminal/Sources/`
is dead only when both scans report it, and anything else only when its
own scan does. The app scheme builds the Unit plan; to count code that only
the UI or Release plans use, build each plan with
`COMPILER_INDEX_STORE_ENABLE=YES` into its own derived data and pass every
`Index.noindex/DataStore` with `--index-store-path`.

If combining Debug and Benchmark indexes reports a declaration conflict for
the same module, scan each plan separately instead. A declaration is removable
only when every scan that can see its callers reports it unused: read app, UI
and Release results together, then cross-check package declarations against
the package scan. Do not silence the conflict by excluding a test target or
retaining all public declarations.

Code kept on purpose carries a `// periphery:ignore - reason` comment on
the member the scan reports, not on its type, which the scan would call
superfluous: a field read only by a synthesised `==` or `hash`, one the
shader reads, a protocol's named constant, an action reached by selector.

## Report a result

Include the commit, macOS and Xcode versions, exact command, test result and
any skipped checks. Separate build failures, assertion failures, crashes,
timing failures and fixture/setup problems. Attach an `.xcresult` for app
failures or the smallest byte stream for parser failures, after removing
private data. A manual pass is recorded in the pull request or issue it
verifies, not as a file in the tree.

The historical esctest2 number that includes “known bugs” is a compatibility
classification, not an automated-test pass rate. Always report all three
counts: passed, known bugs and failed.
