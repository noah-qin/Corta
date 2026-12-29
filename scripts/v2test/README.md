# Local Corta V2 tests

Run from the repository root with Python 3.10+ and Git. No additional Python packages.
Without arguments the command prints a plan. It never opens a device picker.

```sh
python3 -B scripts/v2test
python3 -B scripts/v2test inventory
python3 -B scripts/v2test plan release
python3 -B scripts/v2test doctor app --allow-heavy
python3 -B scripts/v2test run quick
python3 -B -m unittest discover -s scripts/tests -p test_v2tool.py -v
```

Inventory, run and report print a fresh directory containing `report.md` and
`report.json`. Use `--out PATH` for a new directory outside the checkout.
Runs retain logs, XML, bundles and exports there. Treat them as private.
`head` identifies the local checkout. The inventory includes working tree edits.

## Scope at a44e642

These counts describe source methods. Swift Testing can run multiple cases per
method. Regenerate the inventory after changing tests or plans.

| Group | Selection | Local requirements |
| --- | --- | --- |
| quick | Python unittest discovery in scripts/tests, including inherited tests and the tooling tests | CryptoKit fixtures need macOS and Swift |
| core | CortaTerminalTests 1,086, CortaSFTPTests 156, LicenseHeadersTests 22, ReleaseCheckTests 25, CortaIPCTests 10 | SwiftPM Debug, serial, 54 parameterized methods |
| app | Unit, CortaTests 2,494 including 107 parameterized methods | macOS app host, Debug, local signing |
| simulator | 183 Unit methods under CortaTests/Simulator, including extensions | macOS host, live selectors stripped |
| metal | 293 Unit methods gated on Metal 4 support | Metal 4 capability probe |
| ui | UI, 62 CortaUITests excluding MeasurementUITests | Interactive desktop, fixtures and Automation permission |
| performance | Release, 7 CortaPerformanceTests and 15 MeasurementUITests | Benchmark configuration, Metal 4, fixtures and desktop |
| release | quick, core, app, ui and performance in order | All of the above. Unit already includes simulator and metal |

The Corta scheme contains Unit, UI and Release. Unit lists UI and performance
targets as disabled. Corta (Dev) references only Unit and UI.
The separate [CortaProbe scheme](../simulator-runner/README.md) contains
CortaProbeTests.testServe on an isolated iOS simulator. Inventory includes
that runner but never schedules it. The companion Android Probe is a fixture.
SwiftPM also supplies the standalone corta-bench and corta-fuzz executables.
The Release plan selects only the measurement suite from
the UI target. The independent website suite has seven Bun cases across
`website/scripts/{preview,site-config}.test.mjs`. Inventory lists them separately.
Run `bun test scripts/site-config.test.mjs scripts/preview.test.mjs` inside
`website` for site changes.

`release` covers the local app test matrix. It excludes packaging, publication,
website checks, interactive device validation and optional integration jobs.
See [Testing Corta](../../docs/TESTING.md) for the separate optimized SwiftPM
hot-path filter, real OpenSSH harness, sanitizer and fuzz jobs, no-ACL volume,
live model runs, remote UI staging, render comparisons and manual hardware checks.
Record their evidence separately. A skipped opt-in test provides no coverage.

## Execution boundaries

`plan` prints commands and missing prerequisites. `doctor` returns nonzero
when blocked. With the required flags on macOS it also prints tool versions,
the Xcode pin and checks xcresulttool for Xcode groups. Metal-dependent
groups invoke the repository's capability probe. Desktop permissions, input
sources and fixture contents still need operator review.

Only `run` executes tests. Every group except quick requires `--allow-heavy`.
UI, performance and release also require `--allow-ui`. They take over the
keyboard and foreground window. A release run checks prerequisites for the
whole selection and probes Metal before starting any tests. A missing
prerequisite blocks the entire selection. Run those commands on an idle Mac after
preparing the stages. No command here boots a simulator or selects a physical
device. The runner strips inherited CORTA switches including live simulator,
ADB serial, model, stress and recording selectors. Only the two UI stage
variables below are forwarded. Performance writes its own output paths.
The simulator group exercises the macOS Unit host. Live cases stay gated.

```sh
python3 -B scripts/v2test run core --allow-heavy
python3 -B scripts/v2test run simulator --allow-heavy
python3 -B scripts/v2test run metal --allow-heavy

export TEST_RUNNER_CORTA_UI_FIXTURES="$(CortaUITests/stage-ui-fixtures.sh)"
export TEST_RUNNER_CORTA_FEEDBACK_STAGE="$(CortaUITests/stage-feedback-ui.sh)"
python3 -B scripts/v2test doctor release --allow-heavy --allow-ui
python3 -B scripts/v2test run release --allow-heavy --allow-ui
```

## Evidence and acceptance

```sh
xcrun xcresulttool get test-results tests --path Unit.xcresult > tests.json
xcrun xcresulttool get test-results summary --path Unit.xcresult > summary.json
python3 -B scripts/v2test report app --input tests.json --summary summary.json
python3 -B scripts/v2test report app --input tests.json --baseline reviewed.json
python3 -B scripts/v2test report core --input core.xml
python3 -B scripts/v2test report quick --input quick.log
```

Some SwiftPM versions write Swift Testing results to
`core-swift-testing.xml`. The core runner prefers this file when present.
Use that filename for offline replay on those toolchains.

Repeat `--input` for distinct runs in the same selection. Supply a summary
only with its single corresponding xcresult export. The tool checks the
summary against parent test cases before accepting the report. Argument
and retry rows contribute to the separate execution totals.
Summary counts alone cannot recover skipped identities or establish case coverage.
The parser accepts xcresulttool testNodes JSON, SwiftPM xUnit XML,
verbose unittest logs and JSON shaped like
`{"observations":[{"id":"Target/Suite/f(value:)","status":"passed"}]}`.
Use full signatures. Bare suffixes must resolve uniquely. Descendant runs
and argument results replace parent totals. Retries remain separate observations.
The inventory scanner follows this repository's declaration and indentation
conventions. It does not expand macros, evaluate argument providers or predict
runtime case counts. Check unresolved IDs against actual discovery on macOS.

* Methods are unique target, suite and signature identities. Executions count
  matched outcomes, including skips and expected failures. Blocked means a
  prerequisite or runner prevented collection. Unobserved means an expected
  method has no matching evidence and no explicit block.
* Review skipped IDs and reasons for the **same group and environment** before
  selecting a prior report or a reviewed manifest such as
  `{"group":"app","skipped_methods":["Target/Suite/f(value:)"]}`.
  New skips are the observed skipped method IDs absent from that set.
  Without a baseline this value is unknown. A missing prior ID can also
  indicate removal or a changed signature. Review `baseline_only` against the diff.
* Exit zero requires observed passes, no failures, expected failures, unmatched
  IDs, errors, blocks, missing methods or unreviewed skips. A successful
  underlying command can still yield a nonzero acceptance result. A reviewed
  skip remains visible. Never approve a baseline using a skip count alone.

## Historical check against the B19 figure

The [historical B19 run](https://github.com/noah-qin/Corta/actions/runs/52218405032)
recorded 2,306 methods, including 2,006 passes, one failure and 299 skips.
Replaying the archived export reproduced all 299 skipped IDs. The reviewed
manifest lives outside the repository. A separate 299-skip run exists on
PR #728. Both jobs in the table reported an Apple Paravirtual
device with metal4=false and only aggregate outcomes in the quiet log.

| Unit job | Total | Passed | Failed | Skipped | Expected failures |
| --- | ---: | ---: | ---: | ---: | ---: |
| [9920b542](https://github.com/noah-qin/Corta/actions/runs/52109287171/job/161128439414) | 2178 | 1879 | 0 | 299 | 0 |
| [a44e642](https://github.com/noah-qin/Corta/actions/runs/52438295936/job/162214825828) | 2494 | 2174 | 0 | 320 | 0 |

```sh
git fetch origin refs/pull/728/head
python3 -B scripts/v2test inventory --since 9920b542b8243ab6fe2ec4a28d604fd3e8b74d73
```

The Unit diff adds 317 signatures and removes one, including the transition
of PrivateTerminalTests.basicSimulatorStatusOmitsRecordingAndDisplayDetails
from no arguments to `(platform:)` for Android and iOS. The remaining 316
additions are new methods. There were no exact-body rename candidates.
Core gained 18 methods and LicenseHeaderRuleTests.classification changed
its argument table. UI and performance selections were unchanged.
The isolated CortaProbeTests runner is new. Python discovery grew from 115 to 117 before this tool.

Each snapshot has the same 293 positive Metal gates, three inverse gates
and three installed profile or artwork conditions. Environment-gated Unit
methods grew from four to 25. See `previous_unit_conditions` and
`unit_conditions` for the IDs. The 21 added gates explain a possible source
of the numerical difference. Only per-method exports can establish the
overlap between either run in the table and B19.
The current run skipped the entire SwiftPM job, separate from Unit skips.

Linux verification covers source comparison, script execution, synthetic
exports and blocked plans. Offline replay on macOS covers archived xcresult
exports and a targeted SwiftPM XML run. Full Xcode discovery, live export,
Metal, UI automation, simulator behavior and Benchmark execution
remain unverified on macOS.
