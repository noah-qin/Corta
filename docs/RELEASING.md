# Releasing Corta

[Documentation index](README.md) · [Contributing](../CONTRIBUTING.md)

Merging to `main` runs CI without releasing the app. [Website changes](../website/README.md#deployment) can deploy independently. From 1.9.0 onward,
prepare one [version file](releases/README.md) for **every stable release**
using the [copy template](releases/TEMPLATE.md). Keep technical changes
and contributor credits in CHANGELOG under Unreleased. Commit the reviewed
file with the changes it describes. Leave project versions and builds alone.

For a major update from 1.9.2, review the proposed `2.0.0.md` locally with
`python3 -B scripts/prepare-release.py --bump major --preview` after the
file is in place. A different version’s draft cannot supply the copy.
Use the same bump in **Actions → Release → Run workflow** on **main**.
Leave the title empty. The existing title input is an optional assertion
and must match the file if supplied. Missing, malformed or mismatched copy
stops preparation before it pushes a branch. Historical releases retain
their original formats.

The GitHub title is **1.9.0 — Efficiency & Control**, the tag is
`v1.9.0`, and the CHANGELOG heading is
`## [1.9.0] — Efficiency & Control - YYYY-MM-DD`. The shared renderer adds
the approved introduction, full technical section and installation details.
The preview assumes Apple silicon and the project deployment target. The
workflow reads hardware and OS requirements from the built app and replaces
preview placeholders with the final DMG digest and Xcode build. Sparkle
summaries stay offline under the [feed security rules](SECURITY.md).

Select `dry_run` for a signed rehearsal. Leaving it unchecked requests
publication, including automatic PR merge after CI. There is no further
approval step.

## One-click releases

1. `Release` checks out the latest `main`, uses the chosen increment, defaulting to patch
   (for example, `1.1.1` → `1.1.2`) and advances the integer Sparkle build
   number past both the project and the existing feed. Stable ancestor tags
   are compared numerically; prerelease tags do not set the next version.
2. It synchronizes every `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION`
   in the Xcode project, `CortaVersion.string`, any version-specific README
   download/status block and CHANGELOG. Version-independent instructions
   that link to the latest release keep their `x.y.z` checksum example. Unreleased notes move under the new dated version;
   commit subjects since the previous release are included automatically only
   when Unreleased has no notes.
   Historical installation instructions and older changelog entries stay intact.
3. It opens a version PR, explicitly dispatches the ordinary CI (bot-token
   PR creation does not trigger CI), waits for the matching commit's run,
   and squash-merges only after the branch's required checks allow it.
   GitHub does not count a dispatched run's checks toward a PR, so
   `scripts/report-ci-statuses.sh` copies each CI job's conclusion onto the
   PR’s head commit as a status of the same name, linked to the job.
   For the skipped PR-only title job, the script verifies the matching
   open PR’s actual title before reporting success. Other unsuccessful
   jobs are reported as failed. The feed PR (step 6) does the
   same. Without it the 1.1.5 version PR sat blocked behind green checks.
   Opening the PR also leaves a `pull_request` run of each PR workflow
   held for approval — the repository holds outside contributors' runs,
   and `github-actions[bot]` counts as one — that never starts.
   `scripts/cancel-held-pr-runs.sh` cancels those before the merge (or
   deletes one that will not cancel); otherwise GitHub marks each failed
   once the branch is deleted, and every release showed red runs beside
   the green one. It only tidies the run list, so it warns instead of
   failing the release.
4. It checks out that exact merge commit. [Release CI evidence](../scripts/release-ci-evidence.py)
   allows reuse of successful preparation tests only when the tested head
   matches the successful run, the source tree and pinned Xcode match, the
   tracked checkout is clean and the expected core and app test steps
   actually succeeded. Missing evidence and dry runs repeat testing.
   It archives
   with the pinned Xcode and Developer ID, exports, packages, notarises,
   staples and checks the app and image with `corta-release-check --require-notarized`.
   Missing signing or Sparkle configuration fails the run; automatic
   releases never fall back to ad-hoc signing.
5. Only after those checks does it create the version tag, upload the DMG
   and SHA-256 sidecar to a temporary draft, and publish it automatically.
   A draft is only an upload staging area, never an approval step.
6. The same pipeline calls `Update feed` as a reusable workflow. On a checkout
   of `main`, it requires the tag's commit to be an ancestor of `main`, checks
   the published archive, signs the new item into `main`'s feed with Sparkle,
   validates it against the app with `main`'s tools, and opens an
   automatically merged feed PR after CI. Nothing from the tag's tree runs:
   its files reach the check as data (`--source-ref`, read with `git cat-file`). The pipeline waits until the
   feed PR has actually merged, so installed users can see the update.

The pipeline is serialized with `cancel-in-progress: false`: an active
release finishes rather than being interrupted during publication. It reads
the latest `main` when preparation starts. Ordinary merges, dependency or
documentation updates, and the generated version/feed commits do not trigger
Release. Only a manual dispatch on this upstream repository's `main` can
prepare a release. GitHub can coalesce multiple pending dispatches, so avoid
clicking Run workflow repeatedly while a release is in progress.

For a deliberate minor or major increment, select `minor` or `major` in the
Run workflow form. The default is `patch`.
A manually chosen higher, not-yet-prepared project version is respected by
the default patch route. Performance measurements and conformance records
are added when measured; the automation does not invent evidence.

The issue and discussion forms use an `x.y.z`
placeholder, and `CLAUDE.md`'s status line points at the latest release.
The README's *Quality, with evidence* table names the release each figure
was measured on; a re-measurement updates the figure and that column
together, in its own pull request.

## Disk-image packaging (D26)

Release notarises the Developer ID signed app using a temporary ZIP sent
only to Apple, deletes that ZIP and staples the app. It then copies the
app, an Applications symlink and the committed Finder layout into an
isolated staging folder, creates a read-only APFS image named Corta,
lzma-compressed (ULMO), signs it with a Developer ID timestamp,
notarises it and staples the image. `corta-release-check package
--require-notarized` checks the finished image and its mounted app and writes
the SHA-256 sidecar. No ZIP is uploaded. Rehearsal package artifacts contain
only `Corta-<version>.dmg` and its `.sha256` sidecar; the source patch and
signed-feed evidence remain separate artifacts.

The Finder layout lives in `scripts/disk-image/`. To change it, edit
`render-background.swift` (the arrow) or `make-layout.sh` (window size and
icon positions; keep the two in step), then regenerate both files locally
and commit them:

```sh
swift scripts/disk-image/render-background.swift scripts/disk-image/background.tiff
scripts/disk-image/make-layout.sh path/to/Corta.app
```

`make-layout.sh` mounts a scratch image as `/Volumes/Corta` and has Finder
write the layout, so it needs a logged-in session and permission to control
Finder; it detaches and deletes the scratch image when it exits. It measures
the window's title bar on the running macOS instead of assuming one, so
rerun it if a macOS release changes that height. Finder records the
background as a bookmark naming the volume and the scratch image's path,
and that bookmark ships in every release: the script always builds the
scratch image at `/private/tmp/corta-dmg-layout/Corta.dmg` and refuses a
layout that names anything else on the machine. The volume name must stay
`Corta`; `corta-release-check` fails an image named otherwise. If a viewer
already has a volume named Corta mounted, the new one mounts as
`Corta 1` and Finder shows the window without its background. Installing
still works.

`release.yml`'s staging step and `make-layout.sh` build the same root, so a
change to one belongs in the other.

The feed workflow checks the checksum, mounts read-only with cleanup on
success or failure, and generates/signs from the same DMG with the key on
stdin. `verify-appcast.swift` accepts historical ZIP URLs through 1.1.8
and requires DMG afterwards; nightly verifies the bytes of both formats.
Sparkle 2.9.6 and pinned 2.11.1 support DMG with pre-extraction verification
and a signed feed with zero grace period; neither security setting changes.

After a packaging change merges on main, run the signed/notarised dry run
before requesting a real release. Validate both image and app, checksum,
drag-install and offline first launch on Apple silicon without changing
machine-wide settings. A change to the update format also needs Check for
Updates tested from the last release in the old format, through a
successful restart — 1.1.8's ZIP to 1.1.9's DMG was that transition. If it
fails, revert the batch on main and ship a new patch in the old format;
never replace published assets. Enable release immutability only after
these checks pass. Uploads and retries may alter drafts only; published
releases have no asset-mutation path.

## Recovery

A version or feed PR blocked with its CI green is missing those statuses:
check that the job had `statuses: write`, then re-run. As a one-off, closing
and reopening the PR as a maintainer starts an ordinary `pull_request` CI
run instead; reopening cancels its auto-merge, so merge it afterwards.

Re-run the **same Actions run** (failed jobs or all jobs) after a transient CI, signing, upload or
feed failure. The preparation PR is keyed by run ID, so retries reuse its
version and exact merge commit. If an upload left a draft, the same run refreshes its title and notes,
replaces only draft assets and downloads both files for byte comparison.
A mismatched body, extra attachment or unexpected publication stops the
run. Investigate the mismatch before retrying. A published archive is never rebuilt or
replaced; a retry proceeds to feed verification/publication instead.
A tag that already names another commit is refused. An older failed run
cannot publish after a newer stable tag exists; start a new main run to
release the fix instead. A new dispatch is a new release, not a retry.

The feed workflow can also be dispatched on `main` with `tag=vX.Y.Z` to
repair just the feed. If the feed already carries that version, it verifies
the published bytes and the existing signed item without generating
another PR. A preparation/feed PR left blocked by strict branch checks
stays open; resolve its checks and rerun. Closed unmerged version PRs and
unexpected changes to an existing automation branch fail explicitly. A tag
whose commit is not on `main` is refused before any repository code runs.

## One-time GitHub configuration

Configure the `release` environment to keep the existing certificate,
notary and Sparkle secrets. Its deployment policy must admit only the
protected `main` branch; remove the former `v*` tag policy and disable
required reviewers and wait timers. The manual Run workflow request is the
release decision. Workflow edits do not change these GitHub settings.
Signing a main-branch build is an intentional change from D20's
original tag-only, per-run-review policy. `docs/DECISIONS.md` records it.
Other branches and pull request refs are not admitted to this environment.

The repository must permit Actions to create PRs and enable squash and
auto-merge. Verify the current required checks on both generated PRs. CI separates
`Terminal core (SwiftPM)` from `Terminal core (Release)`. Inspect the
app and feed job and the CodeQL gate as well. A workflow job and a
required branch rule are distinct. Automation does not bypass the
ruleset or push directly to `main`.

## Validation

For simulator changes, smoke-test the signed app with the local Xcode
and SDK using the [sidebar checklist](TESTING.md#simulator-presentation-and-cli-verification).
Check launch without either optional toolchain, Duo Device frame and the
screen-only fallback, and an Android AVD without an SDK skin. Record the
tool versions and cases skipped. An ad hoc development build alone cannot
verify library loading in the distributed app. Check the bundled
`Contents/Resources/bin/corta` and `Contents/MacOS/corta-sim-ax`
in the signed candidate. Test install and uninstall on disposable devices
with similar names, including delayed replies, cancellation and two windows.
Read back the installed apps on both devices. Check the first Android
recording for duration and decode errors.

For an upgrade from 1.9.2, use a separate copy of the old configuration
and application data. Verify explicit shortcuts, clipboard preferences
with and without a saved value, [layout recovery](USER-GUIDE.md#restore-a-v192-layout)
and conflicting backups. Exercise update, retry, skip and rollback.
Record the signed candidate, prior version and feed tested separately
from a source build or an offline release preview.

For terminal V2 release notes, use the scope and units in
[Performance §5.33](PERFORMANCE.md#533-terminal-v2-measurements). PTY echo
ends at a grid update. The renderer figures cover CPU work. Only a
foreground measurement can establish display latency or delivered FPS.
Check [Features](FEATURES.md) and [Security](SECURITY.md) when describing
private sessions, local clipboard defaults and simulator grants.

```sh
python3 -B -m unittest discover -s scripts/tests -v
bash -n scripts/prepare-release.sh
bash -n scripts/publish-draft.sh
python3 -B scripts/prepare-release.py --check-copy
```

Validate workflow expressions/dependencies with `actionlint`. An end-to-end
rehearsal, once the workflow is on main, tests/signs/notarises the proposed
next version and retains the source patch and archive without creating a
PR, tag, release or feed change:

```sh
gh workflow run release.yml --ref main -f dry_run=true -f bump=minor
```

The rehearsal also runs the pinned `generate_appcast` against the final
stapled archive, using the release environment key through stdin. It
verifies the feed's own signature and the archive's signature with
`verify-appcast.swift`, and keeps `rehearsal-appcast-v<version>` for seven
days. It does not push that feed or publish the archive; the publication
job stays skipped. This exercises `SURequireSignedFeed` before a release
can offer a build that requires it.

The feed workflow rehearses on its own, once its change is on `main`, against
the latest published tag:

```sh
gh workflow run appcast.yml --ref main -f tag=<latest released tag> -f dry_run=true
```

That proves the checkout of `main`, the ancestry check, the download and
`corta-release-check` with the tag's files as data. That tag is already in the
feed, so the signing step is skipped: its key handling is exercised by the
`release.yml` rehearsal's own `generate_appcast` call, and by the next release.

The feed is signed whole, so its header comment cannot be edited on
`main` between releases: one changed byte and every Corta that checks the
feed's signature refuses it. Before signing, both the rehearsal and
`appcast.yml` run `scripts/appcast-header.py`, which repoints any path the
comment names that has since moved (`Corta/UpdateController.swift`, now
under `Corta/App/`) and fails the run if the file is gone or ambiguous.

## The signing secrets

`release.yml` signs with the Developer ID Application certificate and
notarises with an App Store Connect API key. All of it lives in the
`release` GitHub environment, beside the Sparkle key. Its branch policy
admits only `main` without another review after the manual run request.
No copy is kept anywhere else — a lost secret is replaced,
not restored:

| Name                        | Kind                 | Value                                  |
| --------------------------- | -------------------- | -------------------------------------- |
| `DEVELOPER_ID_P12`          | environment secret   | the Developer ID Application `.p12`, base64 |
| `DEVELOPER_ID_P12_PASSWORD` | environment secret   | its password                           |
| `ASC_KEY`                   | environment secret   | the API key's `.p8`, as downloaded     |
| `ASC_KEY_ID`                | environment variable | its Key ID                             |
| `ASC_ISSUER_ID`             | environment variable | the team's Issuer ID                   |

All five signing values and `SPARKLE_PRIVATE_KEY` must be present. A
missing or empty value fails both real releases and rehearsals rather than
publishing an unsigned build. Check the file before storing it — `base64`
of a nonexistent path prints nothing, and `gh secret set` stores that nothing.

**Why a certificate and not the key alone.** An App Store Connect API
key cannot sign with the team's cloud-managed Developer ID certificate:
`xcodebuild -exportArchive -allowProvisioningUpdates` with the key fails
with *Cloud signing permission error*, whatever the key's role (#134's
rehearsal, 2026-09-30), and a hosted runner cannot sign in to an Xcode
account instead. So the `.p12` reaches the runner, in a throwaway
keychain that the job deletes.

**Rotating the API key**, when it may have leaked or once a year:

1. In App Store Connect, **Users and Access → Integrations → Team Keys**,
   generate a key. Notarisation needs no more than the Developer role.
2. Store it without letting it touch the command line, then delete the
   download:

   ```sh
   gh secret set ASC_KEY --env release < AuthKey_KEYID.p8
   gh variable set ASC_KEY_ID --env release --body KEYID
   rm AuthKey_KEYID.p8
   ```

   `ASC_ISSUER_ID` only changes if the team does.
3. Rehearse (*Validation*, above). Once it passes, **Revoke** the old key in App Store
   Connect. Revoking a key stops nothing that already shipped.

**Replacing the certificate**, before it expires (the current one runs
to 2031-09-04) or if it may have leaked:

1. As the Account Holder, create a Developer ID Application certificate
   (developer.apple.com → Certificates) and export it with its private
   key from Keychain Access as a `.p12` with a password.
2. Store both, then delete the file and the keychain copy:

   ```sh
   base64 -i Developer-ID.p12 | gh secret set DEVELOPER_ID_P12 --env release
   gh secret set DEVELOPER_ID_P12_PASSWORD --env release   # prompts
   rm Developer-ID.p12
   ```

3. Rehearse. A new certificate from the same team satisfies the
   designated requirement of every earlier build, so Sparkle updates and
   the user's privacy grants carry over. Only a leaked certificate is
   revoked: Gatekeeper can then refuse software signed with it, so an
   old one is otherwise left to expire.

**Rehearsing** a signing change uses the dry-run command above on `main`.
It prepares the proposed next version as a patch, signs and notarises it,
runs the ordinary release checks, then retains the archive for a week.
No temporary environment branch exception is needed.

## Platform protection evidence

Before the automation change, GitHub's API on 2026-10-06 confirmed that the
main ruleset required both CI checks and blocked deletion/non-fast-forward
pushes; squash/auto-merge and Actions PR creation were enabled. The release
environment was tag-only and required maintainer review. The automatic
configuration removes that per-run review and replaces the tag policy with
an explicit `main` branch policy, while retaining the environment secrets
and main checks.
Readback on 2026-10-06 confirmed the applied environment has only the `main`
branch policy and no required-reviewer or wait-timer rule.
Platform settings can change independently from this repository; recheck
them when diagnosing a blocked workflow. Never download secret values to
verify their presence.

Sparkle 2.11.1 is pinned to revision
7653e0fd5fedeac1951de8059ca891396f8b808c (`Package.resolved`;
`scripts/tests/test_appcast_workflow.py` holds this paragraph to it). The source
review below was made at 2.10.0, eef1a539a373c1f1a320624b1130fc5de7b2e100, and
has not been repeated since. It covered
`SUSignatureVerifier`, `SUUpdateValidator` and their code-signing calls:
missing/invalid Ed25519 signatures are rejected when the installed app has
an Ed25519 key, the downloaded bytes are verified, and update validation
also considers code signing and key changes. This is a scoped source review,
not an exhaustive dependency or cryptographic implementation audit.
