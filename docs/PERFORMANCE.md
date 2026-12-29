# Corta — Performance

[Documentation index](README.md) · [Project overview](../README.md)

Performance is the first priority (`DESIGN.md` §1). This document states
the targets, the rules that protect them, and how they are measured.

For V2, start with [history, search, PTY and endurance](#533-terminal-v2-measurements)
and [large panes and throughput](#534-large-pane-updates-and-pty-throughput).
The baselines vary by workload. A benchmark process’s physical footprint
does not isolate scrollback storage. PTY echo ends at the grid. Offscreen
CPU submission and GPU completion leave presentation and input-to-display
latency unmeasured. Retain the full-redraw, small-pane, scrolling and
throughput results when comparing the single-row optimization.

## Measuring the simulator preview

For the sidebar, follow the [simulator measurement procedure](TESTING.md#simulator-presentation-and-cli-verification).
Compute displayed frame intervals from nonzero presentation timestamps
while the sidebar is visible. Report guest updates, offscreen GPU
completions and unpresented frames separately. Include device model,
platform, resolution, workload and whether the window was occluded.

Set `CORTA_SIMULATOR_METRICS=1` for a diagnostic run and capture stderr.
Use `python3 scripts/simulator/frames.py trace.log` on a single-window run.
A positive Metal drawable presentation timestamp counts as a displayed
frame. A zero timestamp counts as a discarded submission. The summary
reports first-to-last frame rate and p50, p95 and p99 times for display
intervals, submission to presentation and GPU execution. Idle content
produces no continuous frame stream. Separate idle and animated intervals.

Android additionally records stream generations, source sequence numbers,
input events and local transport completion. A transport completion only
confirms the host write. Use an instrumented guest with a visible response
to identify the frame caused by a specific input event. Apple's native
DeviceView owns its renderer and does not contribute Metal timing events
to this trace. See [live test setup](../scripts/simulator-runner/README.md).

## Performance goals

**The language is not the bottleneck.** Every modern GPU terminal —
Ghostty, Alacritty, kitty — shares the same architecture: a glyph atlas
and instanced quads. What separates fast from slow is the two decisions
in §2, not the implementation language. Swift with `ContiguousArray` and
raw integer buffers reaches the same ceiling, provided the hot path
avoids the constructs in §3.

---

## 1. Targets

Set before the first release and defended from then on. A change that regresses one of these
is a bug regardless of what it improves.

| Metric                     | Target                        | Why                                            |
| -------------------------- | ----------------------------- | ---------------------------------------------- |
| Frame budget (CPU)         | **< 4 ms**                    | 120 Hz ProMotion is an 8.3 ms frame            |
| Parser throughput          | **> 100 MB/s** single-thread  | `cat` of a large file must not be the slow part |
| Keypress → pixel latency   | **< 1 frame + input latency** | The metric a user actually feels               |
| Scrollback memory          | **100k 120-column lines within ~200 MB** | Log-heavy ML workloads are a target use case; the column count is stated because without it the target is unfalsifiable |
| Idle CPU                   | **~0%**                       | No redraw when nothing changed                  |

Numbers are re-measured at every release (§5.6). "It feels
fast" is not a measurement.

### 1.1 User-visible targets

§1's table states engineering targets (frame budget, parser throughput) — the
numbers a change is checked against. This table states what those numbers are
*for*: the categories a person actually notices, each with a target stated in
terms a user would recognize and the harness that is supposed to hold it
accountable. Where no repeatable number exists yet, that is stated plainly
rather than filled in with a guess.

| Category      | Target                                              | Held accountable by |
| -------------- | ---------------------------------------------------- | -------------------- |
| Input          | Keypress → glass feels immediate; §1's latency target | `RenderMetrics.keypressToPresent` via `MeasurementUITests.testKeypressToGlass` (§5.7), `corta-bench`'s `benchmarkKeypressLatency` |
| Sustained output | A flood (`yes`, a build log, a training run) does not fall behind or drop frames below §1's frame budget | `corta-bench`'s parse-throughput and write-backpressure benchmarks; `MeasurementUITests`' 1-, 2- and 4-pane floods |
| Scrolling      | Scrolling a long buffer tracks the pointer/trackpad with no visible stutter | `CORTA_RENDER_METRICS` ring buffer, by hand (`TESTING.md`, *Measuring the app*); `InstanceUploadBenchmarkTests` region/history/flood-while-scrolled cases, plus `MeasurementUITests.testRegionAndHistoryScrolling` (interactive) |
| Startup        | A warm launch reaches an interactive window fast enough that switching to Corta does not feel like waiting for an app to open | `MeasurementUITests.testLaunchToFirstWindow` (`XCTApplicationLaunchMetric`, 5 warm launches) |
| Memory         | §1's scrollback figure holds, and closing panes/windows returns memory rather than leaking it | `corta-bench`'s scrollback-footprint and peak-RSS benchmarks; `MeasurementUITests.testOpenAndCloseWindowReturnsMemory` |
| Energy         | An idle pane draws no more power than idle CPU (§1) implies; a flooding pane does not keep the GPU busier than the frames it is actually producing require | An *Activity Monitor* `xctrace` recording (per-process CPU, idle wakeups, App Nap) across `MeasurementUITests`' idle, occluded and flood scenarios; machine-wide watts need `sudo powermetrics`, a person's call (`TESTING.md`, *Measuring the app*) — §5.6 has the figures. Thermal pressure is not forced and stays *not judged* |
| Compatibility  | The real-program and esctest pass rates `CONFORMANCE.md` already tracks | `CONFORMANCE.md` §4.2 (esctest), §4.4.2 (real-program table), §4.6 (manual scenario pass) — cross-referenced here rather than duplicated |
| Recovery       | A crashed or force-quit Corta restores its window/split/directory metadata on next launch without asking the user to rebuild the arrangement by hand; terminal text and child processes are not restored | `SessionRestore`'s crash marker and its tests; the manual scenario in `CONFORMANCE.md` §4.6 |

Startup, memory and energy inherit their machine dependency from §5.2 below —
a number recorded here is only comparable to another run that held the same
fixed environment.

---

## 2. The Two Decisions That Matter

Everything else in this document is a detail by comparison.

### 2.1 Decouple PTY drain rate from frame rate

```
PTY read (blocking read / DispatchIO, batched — never byte-at-a-time)
        │
        ▼
Parser → Grid                     runs as fast as bytes arrive
        │
        ▼  CAMetalDisplayLink (vsync)  snapshot taken here, at most 1× per frame
Metal renderer
```

Three properties follow, and all three are mandatory:

**Never render per chunk of input.** A flooding process can produce tens
of MB/s. Rendering is driven by vsync and reads the latest grid state;
intermediate states are simply never drawn.

**Never stop draining the PTY.** If reading stops, the pipe fills, the
child blocks in `write`, and the terminal becomes the reason a training
job runs slowly. This is the classic cause of "my terminal slows down my
program" — draining must not be coupled to rendering, to the main thread,
or to any lock the renderer can hold for long.
During resize, the reader pauses at a parse-slice boundary until the resized
grid can accept output. The alternate-screen exit reflows the parked main
screen outside the render snapshot lock and resumes parsing after it commits.

**Cap the work in one parse batch.** Give a batch a byte budget (roughly
1 MB) and yield afterwards. Without a cap, a single enormous burst
starves the UI and the window appears frozen.
Within a batch, each slice fed under the session lock is bounded in time as well
as in bytes: past 4 ms the next slice halves, down to 256 bytes, and under 1 ms it
doubles back to 16 KiB, because a few bytes of output can do a whole screen's work
(§5.30).

### 2.2 An ASCII fast path that bypasses shaping

Calling Core Text per line per frame costs milliseconds and destroys the
frame budget immediately.

- **Pure-ASCII runs skip shaping entirely** — look glyphs up directly via
  `CTFontGetGlyphsForCharacters`. This is the single largest text
  rendering win available, and it covers the overwhelming majority of
  terminal content.
- **Single BMP non-ASCII scalars take a direct fast path** — check a
  2048-slot L1 direct-mapped cache (`shapedDirectCache`) first and, on a
  miss, look glyphs up via `CTFontGetGlyphsForCharacters` against the
  primary font and a pre-resolved outline fallback table (rasterized
  through reusable grayscale/colour scratch `CGContext`s), bypassing
  `NSAttributedString` / `CTLine` bridging.
- **Multi-scalar clusters, emoji/colour glyphs and fallback misses** shape
  through `CTLine` and reuse the atlas cache across frames.

---

## 3. Hot-Path Rules

The hot path is: PTY read → parse → grid write → instance buffer build.
These rules apply there, and only there. Elsewhere, write ordinary
idiomatic Swift.

| Rule                                                     | Reason                                                     |
| -------------------------------------------------------- | ---------------------------------------------------------- |
| `struct` + `ContiguousArray`, never a `class` per cell or glyph | A `class` per cell means an ARC retain/release storm per frame |
| `UInt8` / `UInt32` buffers for bytes and scalars          | `String` carries grapheme-breaking semantics that are not free |
| Convert to `String` only at the Core Text boundary        | Shaping is the only place that needs it                     |
| No `NSString` / `NSArray` / ObjC bridging                 | Bridging cost per element                                   |
| No allocation per cell or per frame                       | Reuse buffers; size them at resize, not at draw             |
| Reuse pipelines and the atlas texture when the font changes | Rebuilding a `TerminalRenderer` per keystroke recompiled pipeline states and allocated a new atlas texture, which is what made key-repeat font sizing stutter |
| Triple-buffer the Metal instance buffer                   | Avoids a CPU/GPU stall waiting on the previous frame        |
| Rebuild the instance buffer only on damage                | Idle CPU must be ~0%; a static screen rebuilds nothing      |

Instances occupy 24 bytes: two `Float2` geometry fields, RGBA8 and a
rectangle index. The 8-byte-per-glyph atlas rectangle table has a buffer of its
own, uploaded when the atlas changes rather than with every draw: a frame over
glyphs already in the atlas uploads only its instances.
Glyph UVs normalize integer pixel rectangles using the actual texture size;
Kitty draws retain fractional source UVs in a per-draw uniform. Cell stays
16 bytes. Negative bearings and fractional geometry are retained.

### On damage tracking

With instanced quads, redrawing a full screen on the GPU is already
cheap. The win from damage tracking is **not rebuilding the instance
buffer** on the CPU when nothing changed. Track damage at line
granularity; per-cell damage tracking is complexity that does not pay for
itself.

On the live screen the line-granularity check is not a comparison of
each row's full `Line` value against the cache but a `UInt64` stamp (`Grid.lineRevision(_:)`, bumped centrally by
`ScreenLines` on every row it touches: `ScreenLines.swift`). The
granularity is unchanged, still one row, not one cell; only the cost of
asking "did this row change" dropped, from an `O(row length)` comparison
to one integer compare. The renderer stores `cachedRowMarks: [LineMark]`
rather than `Line` copies for live rows, eliminating cross-thread
copy-on-write reallocations when the reader mutates the screen. Scrolled
into history the rows come from immutable scrollback storage with no such
stamp, so that path still tracks history marks (`TerminalRenderer.rebuildDamagedRows`).
The shell takes one `session.snapshot()` and consolidates per-frame
session state reads into a single lock acquisition (`takeFrameBundle`) in
`PaneFrameLoop.prepareFrame`, and releases it there: `render` draws the
renderer's cached instances and reads no grid. A second snapshot would
diff a grid the first had just diffed in the same vsync callback, and one
held until the next frame would cost the reader a scrollback copy (§5.9).
During instance generation, contiguous same-colour background runs
coalesce into a single `QuadInstance`.

Because a `ScreenLines` swap (an alternate-screen enter/exit, a column
resize replacing `lines` outright) restarts row revisions from small
numbers a moment-ago screen's cache could coincidentally already hold,
`ScreenLines.generation` — a process-wide unique value set once per
instance — is checked alongside `lineRevision` so that coincidence can
never be mistaken for "unchanged" (`Grid.linesGeneration`).

**On scrolling specifically:** `ScreenLines` rotates storage and revisions
together. A 64-event journal records full-screen and margin-region rotations
in order; `TerminalRenderer.applyShift` moves retained instances in Y and
invalidates only exposed rows. If the journal overflows, the ordinary revision
check rebuilds changed rows instead. A generation change still rebuilds all
rows. The randomized instance/count oracle covers mixed region/full/history
scrolls, edits, cursor movement and journal overflow, including deliberate
mutations that omit Y adjustment or journal replay.

History caches track `scrollback.totalPushed - offset`, the top document row.
A viewport movement shifts retained rows in either direction; output with an
unchanged document top rebuilds no history rows. Live rows at the bottom of a
partly scrolled viewport use `Grid.lineRevision(_:)` directly so no `Line`
array is retained in the renderer. Retained history rows
check only their mutable mark, without copying cells out of the arena. Eviction of the cached top forces a full rebuild. Kitty placements
entirely inside a scroll region move and permanently clip their source pixels
at its margins; placements straddling a margin stay fixed, following the
[Kitty page-area rule](https://sw.kovidgoyal.net/kitty/graphics-protocol/#interaction-with-other-terminal-actions).

**Copying changed glyphs.** For a monochrome glyph stream of at least
256 KiB, an edit to one or two rows can reuse the rest of the instance
buffer. Each of the three slots accumulates the span of changes since
its own last upload. Updating rows records damage even if the drawable
never arrives. Only a successful upload to an acquired slot clears that
slot's pending span. No in-flight buffer is modified.

A scroll, a full rebuild, more than two rebuilt rows or any change to a
row's glyph count invalidates all three copies. The count check happens
before updating the cache, even if two changes cancel out in the total.
A new allocation starts with a complete copy. Smaller streams, additional
draws, cursor capture, backgrounds and colour instances use the ordinary
copy. Uniforms and the versioned atlas rectangle table keep their own
update rules. The upload counter reports instance bytes actually copied.
See [the follow-up measurements](#534-large-pane-updates-and-pty-throughput).

---

## 4. Memory

- **Rows are variable length**, stored up to the last non-blank cell.
  Fixed 200-cell rows over 100k lines is ~320 MB (`DECISIONS.md` D05).
- **Scrollback is a ring buffer** with a configured line cap; eviction is
  O(1) and never a reallocation of the whole history.
- **The glyph atlas is bounded and lazy**: grayscale starts at 2048×128,
  color at 1×1, growing height to the 2048 ceiling as needed. Pixel rectangles
  remain stable across growth; old textures retire after queued frames.
  Exhausted pages evict independently. Apple silicon uses shared storage.
- **Cold history is compressed in memory** in 256-row arenas. Four newest
  sealed batches and the tail stay plain; LZ4 encoding and ID scans run outside
  the session lock. Decoded arenas are bounded to four batches / 8 MiB,
  shared ASCII planes to 32 MiB. Clear invalidates both caches. Reflow and dumps
  stream batches rather than materializing the whole history.
- **Every unbounded input has a cap** — OSC/DCS string length, CSI
  parameter count and magnitude. See `SECURITY.md` §3; these are
  simultaneously a memory-safety and a denial-of-service concern.

---

## 5. Benchmarks

Because the terminal core is a separate SwiftPM package (`DECISIONS.md`
D04), the core benchmarks run without launching the app.

| Benchmark                              | Measures                              |
| -------------------------------------- | ------------------------------------- |
| `vtebench`                             | The standard cross-terminal comparison |
| `cat` of a ~100 MB text file           | End-to-end throughput                  |
| `find / 2>/dev/null`                   | Sustained realistic output             |
| `yes`                                  | Worst-case flood; also verifies §2.1   |
| Neovim scrolling a large file in tmux  | Interactive full-screen redraw path    |
| Parser-only harness over a byte corpus | Isolates parse cost from rendering     |

Latency (keypress → glass) is measured separately — since 1.0.0 from
inside the app (§5.7); before that with an external screen-capture tool.
It is invisible to
throughput benchmarks and is the number users actually perceive.

The measurements taken before 1.0.0 with that tool, and why they cannot
be read against each other, are
[a record of their own](https://github.com/noah-qin/Corta/blob/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs/history/2026-09-09-LATENCY-BEFORE-1.0.md).

**The percentile-shaped view of the render stage.** Between
`corta-bench` (headless, core-only) and the end-to-end §5.7 number sits
`CORTA_RENDER_METRICS`
(`RenderMetrics.swift`'s 600-sample ring buffer): it dumps real p50/p99 for
`cpuFrame`, `drawableWait` and `gpu` from a live, on-screen app, without
Instruments. `MeasurementUITests` fills the rings with a sustained `yes`
in 1, 2 and 4 panes and reports each summary line; a scroll or a real
typing session is still a person's, with the rings streamed from the
unified log (`TESTING.md`, *Measuring the app*).

**Every target has a baseline.** Without one, "performance is the
first priority" is a slogan rather than a constraint.

### 5.1 Report distributions, never averages

Every latency number in this document must carry **p50, p95, p99 and the
maximum**. `corta-bench` reports all four (`LatencyDistribution`), and so does
§5.7's in-app measure; the screen-capture figures from before 1.0.0
([earlier records](https://github.com/noah-qin/Corta/tree/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs/history)) predate the rule and are averages, which is exactly the
shape of the problem.

An average is the one statistic a latency measurement should not be
reduced to. Keypress latency is not normally distributed — a tight body
with a tail of vsync misses and scheduling hiccups — and it is the tail
that is felt: 45 ms average with a 90 ms p99 is a terminal that visibly
stutters once a second while averaging "fine". A change that trades 2 ms
off the mean for 20 ms on the p99 is a regression that an average
reports as an improvement.

The sample count has to support the percentile it claims. The p99 of 200
samples is the second-largest value in the set, which is one scheduling
hiccup away from being noise; `corta-bench` takes 2,000.

### 5.2 The fixed benchmark environment

Every new latency record must state power source, Low Power Mode state and
physical panel refresh rate, alongside the effective requested frame-rate
range and measured `frameInterval`. The range alone does not prove delivered
120 Hz. These details were missing from some historical battery runs.

Numbers recorded in this document or in the [0.1 roadmap](https://github.com/noah-qin/Corta/blob/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs/history/ROADMAP-0.1.md) are only comparable
against numbers taken the same way. Any run that is quoted must state:

| Variable          | Fixed at                                              |
| ----------------- | ----------------------------------------------------- |
| Machine           | The recorded machine and chip |
| Build             | Release (`-c release` / the Release scheme), never Debug |
| Display           | Built-in panel, and its refresh rate — a 120 Hz panel halves the vsync quantum a 60 Hz one imposes, which moves every latency number in this table |
| Scale factor      | The display's native backing scale (the atlas is rasterised per scale) |
| Font              | System monospaced at 12 pt, the default when these figures were measured (13 pt since 2026-10-20) |
| Window            | 120×30, one pane, not full screen, no tab bar |
| Power             | Mains, not battery — the efficiency cores and a lowered display refresh rate are both on the table otherwise |
| Other load        | No other application in the foreground; the app activated and its window frontmost |
| Test program      | Named explicitly (`cat`, `yes`, `nvim` in `tmux`, `vtebench` case) |

Two runs that differ in any row of that table are two different
measurements. In particular a Debug build is not a slow Release build:
the parse path's bounds checks and non-inlined generics change its shape,
not only its speed.

**Toolchain.** Compiler, SDK, language mode and deployment target are
four different things — conflating them makes a "same environment" claim
unfalsifiable. Recorded on the machine this run was measured on
(2026-09-10):

| Variable            | Value                                                    |
| -------------------- | --------------------------------------------------------- |
| Xcode                | 26.6, build 17F113 (stable channel; `xcodebuild -version`) |
| Swift compiler       | 6.3.3 (swiftlang-6.3.3.1.3, clang-2100.1.1.101; `swift --version`) |
| Swift language mode  | Swift 6, per the Xcode project's `SWIFT_VERSION` and `CortaTerminal/Package.swift`'s `swift-tools-version: 6.2` |
| macOS (build machine) | 26.6.2, build 25G83 (`sw_vers`) — the OS actually running the benchmark, not a promise every contributor matches it |
| Deployment target    | `MACOSX_DEPLOYMENT_TARGET = 26.0` (`Corta.xcodeproj/project.pbxproj`) — the oldest OS the shipped binary claims to run on, independent of the two rows above |

**Current stable toolchain (2026-09-19).** The benchmark identity above
is historical; the installed toolchain has since changed. The following
compatibility results are not new benchmark measurements.

| Xcode / build | Swift compiler | macOS SDK / build | Language / deployment | Core / app result |
| --- | --- | --- | --- | --- |
| 27.0 / 27A266a | 6.4 (`swiftlang-6.4.0.34.1`, `clang-2100.3.34.1`) | 27.0 / 26A425 | Swift 6 / macOS 26.0 | 615 core / 653 app tests passed; 4 expected known issues |

The host runs macOS 27.0 (26A428). Results and diagnostics are recorded in
the [dated verification record](https://github.com/noah-qin/Corta/blob/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs/test-results/2026-09-19-issues-88-90.md).

**The pin and the measurement are deliberately two different toolchains.**
`.xcode-version` — 26.6.0, which every workflow selects — is what compiles
the binary users run.
The numbers in this document come from the machine above and whatever
toolchain it has, currently Xcode 27.0. There is no standard GitHub-hosted
runner with Xcode 27 (`macos-27` is not a label; the `xcode-27` image is a
preview that requires a paid larger runner), and CI was never going to be
where a performance number came from anyway: its runner is a virtual
machine whose GPU reports only `MTLGPUFamily.apple5` and cannot construct
a Metal 4 renderer at all (issue #107).

So the rule that keeps both usable is: **a number and the number it is
compared against must come from the same machine and the same toolchain**,
and every quoted figure says which one. That is enough for everything this
document is for — D17's "re-measure after touching the render loop", a
before/after on a batch, a regression guard — because all of them are
differential. What it is *not* enough for is an absolute claim about the
shipped binary: that binary is compiled by the pinned toolchain, and each
release records which one in its own notes (`release.yml`). Moving a
number to a new toolchain means re-recording its baseline on both sides
once, as a bridge, exactly as a Debug-to-Release move would.

A run quoted without this table predates the distinction — it is not a
claim that it used a different toolchain.

### 5.3 Attributing latency: `os_signpost`

An end-to-end number says whether the last change helped. It cannot say
*where* the time goes, and each stage has a different fix — so the whole
chain emits `os_signpost` intervals (`Corta/TerminalView/InputLatencySignposts.swift`),
subsystem `dev.noahqin.Corta`, category `input-latency`:

| Signpost  | Covers                                              |
| --------- | --------------------------------------------------- |
| `keyDown` | key event → bytes written to the PTY                |
| `output`  | a parse batch has been applied to the grid (a point, not an interval — it is emitted on the reader thread) |
| `wake`    | the MainActor hop that un-parks the display link — at most one a frame (§5.10) |
| `frame`   | the vsync callback: damage diff, instance build, `nextDrawable` |
| `commit`  | encode and submit                                   |
| `gpu`     | submission → the command buffer's completion handler |

```sh
xcrun xctrace record --instrument os_signpost --all-processes \
    --time-limit 90s --output .build/traces/signposts.trace
```

`--instrument`, not `--template`: `os_signpost` is not one of
`xctrace list templates`' entries on current Xcode (it is one of
`xctrace list instruments`' entries instead), so `--template 'os_signpost'` — this
document's own earlier wording — fails outright with "Cannot find
template matching name". Never `--launch`, for the reason the paragraph
below this one explains: launching *through* xctrace/Instruments does not
hand the new process window focus, so typing right after fails silently.
Record every process and let something else bring Corta forward — run
`MeasurementUITests/testKeypressToGlass` during the recording, or launch
Corta yourself and type — then filter on the subsystem. The trace goes
under `.build/traces/`, not `~/Desktop`, which needs a one-time
Files-and-Folders permission grant Terminal does not have by default and
`xctrace` fails on outright.

Everything is behind `OSSignposter.isEnabled`, which is false unless a
trace is recording, so the render path pays one atomic load per stage.
That is what makes it safe in a Release build — and the point is that the
2.40 ms → 4.19 ms frame-CPU regression this document warns about was
invisible to every passing test and would have been one interval wide in
a trace.

**Open question this instrumentation exists to answer:** whether an
input-triggered partial redraw occasionally misses the current display
frame and waits a whole refresh period. In a trace this is visible
directly — an `output` event landing after that frame's `frame` interval
has begun, with the next `frame` an interval later.

**First two attempts: no valid data.** Two Instruments recordings against
the Release build both showed zero `keyDown` and `output` events — only
`wake`/`frame`/`commit`/`gpu` from idle cursor-blink activity — because
the typing done immediately after launching Corta from Instruments'
Record button never reached `TerminalView` (launching a target this way
does not appear to hand it window focus).

One incidental result from those two recordings, unrelated to the
missed-frame question but relevant to §5.4: Instruments' own
`CAMetalLayer.Stalls` track recorded real stalls from idle cursor-blink
redraws alone — 146 stalls averaging 30.6 ms in the first recording, 305
stalls averaging 30.5 ms in the second. Drawable stalling is happening on
this machine at rest, not only under load.

**Answered.** Two more things had to be fixed before a valid recording
was possible, both real gaps rather than test-environment noise:

1. Launching *through* `xctrace`/Instruments never hands the new process
   focus, confirmed again — the fix, at the time a script, was to launch
   Corta normally (it gets focus the way it always does), block until
   System Events itself confirms it is frontmost, *then* attach a trace to
   the already-running process. An unguarded `activate` that
   silently swallowed its own failure (`2>/dev/null || true`) was the
   actual reason two further attempts still showed a mistyped-into-the-
   wrong-window session — the script now surfaces that failure instead of
   hiding it.
2. `InputLatencySignposts.keyDown` only wrapped `TerminalView
   .deliverBytes` — the control-sequence bypass path (⌘/⌃, or an event
   the input context declines). Ordinary typing, composed or not, commits
   through `TerminalView.insertText` instead (Cocoa's input-context
   pipeline, not a Corta choice), and Return/Delete/Escape/the arrows
   through `doCommand(by:)` — neither had ever been instrumented. A trace
   of a completely normal typing session showed real keystrokes reaching
   the child (bytes on the PTY, grid updates, frames) with zero `keyDown`
   signposts the whole time, which is what exposed this: the chain's
   first link was silently only covering the path a small minority of
   real keystrokes take. Both paths are now wrapped in
   `InputLatencySignposts.measure(.keyDown)`, matching `deliverBytes`.

With both fixed, a 12-second recording of ordinary typing (122
keystrokes) gives:

| Stage | n | min | p50 | p99 | max |
| --- | --- | --- | --- | --- | --- |
| `keyDown` → next `output` | 122 | 0.07 ms | 0.13 ms | 0.19 ms | 0.43 ms |
| `output` → next `frame` begin | 131 | 0.56 ms | 9.46 ms | 15.61 ms | 15.73 ms |

The core-side chain (`keyDown` → `output`) stays sub-millisecond, in line
with `corta-bench`'s separately-measured 0.005 ms average for the same
span — the end-to-end latency is not spent in the core.

`output` → `frame` spreads roughly uniformly across the whole 0–16 ms
window this machine's frame-begin-to-frame-begin gaps cluster around
(§5.2's fixed-environment table was not held for this run — power and
foreground load were not controlled — so the exact frame period is a
observation of this run, not a citable number). That shape is what
*ordinary* vsync alignment looks like — a keystroke lands at a random
phase of the refresh clock, and the closer to the start of the current
period it lands, the nearer to a full period it waits for the next one.
**No `output` → `frame` gap in this recording exceeded roughly one frame
period** — the specific pattern a genuinely missed frame would show
(waiting for the vsync *after* the one that should have caught it) did
not appear. One 12-second sample is not exhaustive — a longer or busier
session could still catch a rarer double-miss — but this is a real answer
where none existed before, not another inconclusive attempt.

### 5.4 `maximumDrawableCount`

`CAMetalLayer.maximumDrawableCount = 2` is often cited as removing a
frame of latency; it can equally add one, because `nextDrawable()` then
blocks the main thread more often waiting for a drawable to be recycled.
Which one happens depends on how long a frame takes on the machine in
question, so it is a measurement, not a choice.

Corta ships the default (3). `CORTA_MAX_DRAWABLES=2` sets it for one launch, so the
comparison is two launches of the same binary rather than a code change.
Pair it with a signpost trace: if double buffering is costing rather than
saving, it appears as the `frame` interval growing at its front.

**Preliminary signal, not the A/B itself.** `RenderMetrics`
(`Corta/TerminalView/RenderMetrics.swift`, `CORTA_RENDER_METRICS=1`) reports
`drawableWait` — how long
`nextDrawable()` blocks — directly, without Instruments. One
informal run at the default drawable count (3), auto-repeat plus `yes`
for a few seconds, held nothing else about the machine fixed the way
§5.2 requires:

| Metric | n | avg | p50 | p99 | max |
| --- | --- | --- | --- | --- | --- |
| `drawableWait` | 600 | 0.00 ms | 0.00 ms | 0.00 ms | 0.00 ms |
| `cpuFrame` | 600 | 0.38 ms | 0.34 ms | 0.78 ms | 3.79 ms |
| `gpu` | 600 | 0.93 ms | 0.89 ms | 1.22 ms | 8.22 ms |

`drawableWait` never left zero — at the default count, `nextDrawable()`
is not blocking on this machine under this load, which is the condition
under which dropping to 2 has nothing to buy back and can plausibly only
cost (more frequent blocking, not less). Not a substitute for the actual
end-to-end A/B — that is the only way to turn "probably not worth it"
into a number.

**The end-to-end A/B itself.** The same Release build measured twice,
back to back, so the only variable between the two runs is
`CORTA_MAX_DRAWABLES`: `MeasurementUITests/testKeypressToGlass` (§5.7)
once as is and once with `TEST_RUNNER_CORTA_MAX_DRAWABLES=2` in front of
the command, which the test passes to the app it launches. The pair below was taken with the external screen-capture
tool of the day (200 chars / 150 ms delay / 50 ms period / 1,000 ms
length, synchronous, no pauses), mains power, Corta frontmost with
nothing else running:

| Run | Min, ms | Max, ms | Avg, ms | SD, ms |
| --- | ------- | ------- | ------- | ------ |
| A — default (`maximumDrawableCount = 3`) | 45.4 | 99.4 | 70.1 | 13.9 |
| B — `CORTA_MAX_DRAWABLES=2`              | 46.2 | 95.4 | 70.4 | 13.5 |

Run A and Run B are within noise of each other on every column — the
gap in the mean (0.3 ms) is far smaller than either run's own standard
deviation (13.5–13.9 ms). This matches the `drawableWait` finding above:
`nextDrawable()` is not blocking at the default count on this machine, so
there is nothing for a smaller count to buy back, and it does not cost
anything either. **Conclusion: leave the default (3).** Forcing 2 has no
measured benefit and is not worth the added blocking risk on a slower
frame or a busier machine.

(These two runs' Avg/SD are higher across the board than the pre-1.0
cross-terminal run's single-run numbers for Corta (its table is in
[the 2026-10-09 cross-terminal run](https://github.com/noah-qin/Corta/blob/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs/history/2026-10-09-CROSS-TERMINAL-RUN.md)) — 70 ms vs. 45 ms — despite identical
capture settings; §5.2's environment table was not fully controlled for
this pair either, e.g. other background load on the machine varied
between sessions. The A vs. B *comparison* is still valid, since both
runs shared whatever that day's uncontrolled conditions were — only the
absolute numbers should not be cross-cited against that table.)

### 5.5 Cross-terminal comparison

The latency, memory, idle and launch results below are from Corta 1.7.0
(the signed release, launched by path with a scratch stage), Ghostty
1.4.0 and iTerm2 3.7.8, on one MacBook Air M5 at 60 Hz, on AC, Low
Power Mode off, on 2026-11-20 (#549). Each terminal ran with its own
defaults apart from a test profile: the font and grid below, a test shell,
no restored windows. Every run alternated the three, in the order
Corta–Ghostty–iTerm2, then reversed, then the first order again. The
evidence, the scripts' recipe and every raw figure are in the pull request
that closes #549. The 1.1.9 table this replaces, from 2026-10-09 (#279), is
kept [at its commit](https://github.com/noah-qin/Corta/blob/56371708228db0b1ac9b3d5ef1240a43bf56c554/docs/PERFORMANCE.md#55-cross-terminal-comparison).
`TESTING.md` → *Against other terminals* has the method.

Keypress → glass, Typometer, 3 × 200 samples each, pooled, ms (Corta and
iTerm2 at 18 pt in an 8-row window, Ghostty at 12 pt in 30 rows, Typometer
below the window):

| Terminal | p50 | p95 | p99 | max | Per-run p50 |
| -------- | --- | --- | --- | --- | ----------- |
| Corta 1.7.0 | 21.0 | 40.9 | 48.6 | 55.8 | 20.7–21.6 |
| Ghostty 1.4.0 | 20.9 | 38.4 | 45.5 | 67.8 | 20.5–21.1 |
| iTerm2 3.7.8 | 22.2 | 40.5 | 55.6 | 71.8 | 22.1–22.3 |

**Ties Ghostty**, inside the run-to-run spread at p50; its p99 is 3 ms
above Ghostty's, and the per-run p99s overlap (43.8–49.6 against
42.6–45.5). **Leads iTerm2** by about 1 ms at p50 and 7 ms at p99. On
2026-10-09 Corta 1.1.9 trailed Ghostty by 26 ms at p50; #337's on-demand
frame driver closed it (§5.7).

#### Window throughput

The #627 rerun used the same MacBook Air M5 on 2026-11-28, with macOS
27.2 (26B123), the built-in 60 Hz panel at 2× backing scale, AC power
and Low Power Mode off. Corta was an arm64 Benchmark build based on
`0d7d385` plus the region rotation and PTY read changes, built with
Xcode 27.2 (27B52) and Swift 6.4.2. Ghostty was 1.4.0 and iTerm2 was
3.7.8. The benchmark window was frontmost, one pane, 120 × 30,
with the system monospaced font at 18 pt. Corta used the default
frame-rate range and recorded a 16.67 ms median frame interval in the
profiling runs.

All three used the same captured inputs from `vtebench` at
`ead80032e57d` with 120 × 30 geometry substituted in the recipes.
With BSD `ps` padding the TTY name, the old `dense_cells` recipe
generated only 78 bytes of cursor-home commands. The old
`scrolling_top_region` recipe used a 24-row terminfo fallback.
The new inputs also recover `cursor_motion` and `light_cells`. The
original figures are in [#628](https://github.com/noah-qin/Corta/pull/628).
See [the workload preparation recipe](TESTING.md#against-other-terminals).

Medians in ms per `vtebench` sample, pooled across three sessions, with
the range of session medians in parentheses. Each case used one warm-up
and a three-second sampling window, with the default 1 MiB minimum
payload. The suite measures how long the child takes to write its
payload including PTY backpressure. The `cat` row measures throughput
in MiB/s from three copies of the 100 MiB corpus in each session.
Overlapping session-median ranges count as within spread.
The rates varied substantially across sessions, including on Ghostty.
The table links Corta's costs wherever its pooled result trails.
The iTerm2 test window opened in front of its default startup window.
Timed-out and foreground-lost sessions were repeated.

| Case | Corta (Benchmark) | Ghostty 1.4.0 | iTerm2 3.7.8 | Corta vs Ghostty |
| ---- | ----------------: | ------------: | -----------: | --------------- |
| `cursor_motion` | 13 (10–21) | 9 (6–13) | 168 (164–193) | Within spread ([Cursor addressing](#escape-heavy-output)) |
| `dense_cells` | 18 (14–28) | 16 (9–19) | 122 (87.5–130) | Within spread ([SGR and cell writes](#escape-heavy-output)) |
| `light_cells` | 4 (3–7) | 5 (3–7) | 32 (32–32) | Within spread |
| `medium_cells` | 9 (7–13) | 7 (4–10) | 412.5 (398.5–414.5) | Within spread ([Mixed CSI dispatch](#escape-heavy-output)) |
| `scrolling` | 26 (21–39) | 21 (12–22) | 31 (24–39.5) | Within spread ([Per-line history work](#scrolling-and-history)) |
| `scrolling_bottom_region` | 30 (24–37) | 21 (13–23) | 4597 (4123–4884) | [Margin rotation and recycling](#scrolling-and-history) |
| `scrolling_bottom_small_region` | 37 (32–40.5) | 21 (13–22) | 2684.5 (2449.5–2782.5) | [Small-band rotation](#scrolling-and-history) |
| `scrolling_fullscreen` | 5 (4–6) | 6 (4–8) | 11 (11–12) | Within spread |
| `scrolling_top_region` | 29 (25–31) | 21 (14–23) | 4542 (4204–4566) | [Margin rotation and recycling](#scrolling-and-history) |
| `scrolling_top_small_region` | 38 (34–43) | 22 (13–23) | 2789.5 (2709–2836.5) | [Small-band rotation](#scrolling-and-history) |
| `sync_medium_cells` | 12 (11–14) | 8 (5–9) | 376 (359–378.5) | [CSI and synchronized output](#escape-heavy-output) |
| `unicode` | 12 (12–14) | 7 (5–9) | 201 (181–214) | [Wide-cell writes and glyph rasterization](#throughput-attribution) |
| `cat` 100 MiB (MiB/s) | 118.3 (109.2–122.7) | 92.5 (91.2–146.5) | 8.2 (8.1–8.3) | Within spread |

Corta was within the observed spread on seven of thirteen measurements.
The remaining gaps were the four margin-scroll cases, synchronized
medium cells and Unicode. The slowest iTerm2 margin cases each had
one or two timed writes per session.

#### Throughput attribution

The initial profile used a Benchmark build of `d332805` with temporary
signposts on the reader and the corrected 120 × 30 workloads.
`readBatch` included the PTY read, readiness checks and copying bytes
into the batch. Separate intervals marked lock acquisition, lock hold
and the parser's grid writes. The default on-demand frame driver reported
CPU frame time through `CORTA_RENDER_METRICS`. The table divides captured
interval totals and complete frame-metric buckets by the number of
timed writes. The stages can overlap across threads and lock hold
includes parse and grid work. Instrumentation, setup and warm-up affect
these totals, so use the uninstrumented table for comparisons.

| Case | Writes | PTY batch | Of which `read` / `poll` | Parse + grid | Lock wait | Lock hold | CPU frame |
| ---- | -----: | --------: | ------------------------: | -----------: | --------: | --------: | --------: |
| `scrolling_top_region` | 47 | 5.59 | 1.94 / 2.60 | 26.40 | 0.31 | 27.12 | 0.73 |
| `unicode` | 111 | 3.55 | 1.04 / 1.98 | 4.04 | 0.11 | 4.36 | 9.14 |
| `dense_cells` | 55 | 8.25 | 2.46 / 4.59 | 6.57 | 0.27 | 7.35 | 1.21 |

Times are milliseconds per timed write. Time Profiler also put 585 of
1,960 reader samples for `scrolling_top_region` inside
`ScreenLines.rotate`. The reader held the lock while doing that work,
and spent little time waiting to acquire it. Smaller regions have more
rows to swap within the region, so acquiring both mutable arrays once
per rotation made the largest difference there. The bottom and top
small-region medians fell from 158 to 63 ms and 168.5 to 61 ms,
respectively.
[Region rotation before/after](https://github.com/noah-qin/Corta/pull/638).

In `dense_cells`, 609 of 1,644 reader samples were in the read batch.
The ready PTY used to take a poll and a read. The read can now handle a
ready PTY directly and park on the close-aware poll when it returns
`EAGAIN`. The remaining parser work includes SGR dispatch and cell
writes. The direct read took the pooled `dense_cells` median from 24
to 18 ms and the corpus from 87.6 to 118.3 MiB/s with the rotation
change already applied.
[Direct PTY read before/after](https://github.com/noah-qin/Corta/pull/639).

In `unicode`, the reader spent time decoding and writing wide
cells. Glyph atlas lookups and rasterization also dominated frame
preparation. The frame CPU medians of the four 30-frame buckets were
8.42–8.67 ms. In the combined build, wide-cell writing accounted for
222 of 907 reader samples, and glyph lookup accounted for 447 of 506
main-thread samples, including 260 inside rasterization. The renderer
paces new glyph work to bound the cost of a redraw (§5.21).

#### Escape-heavy output

`cursor_motion` addresses the cursor before each of its 93,600 cell
writes. The parser dispatches each CUP and the grid moves the cursor
before handling the single printable character. Parsing accounted for
622 of 966 reader samples in the combined build. `dense_cells`
sets indexed foreground and background colours and attributes before
every cell. Its SGR semantics and short printable runs account for the
remaining parser and grid work after removing the ready-PTY poll.
[Parser and dispatch](../CortaTerminal/Sources/CortaTerminal/Parsing/Parser.swift).

`medium_cells` and `sync_medium_cells` both replay 9,759 cursor
addresses and 5,930 SGR commands per source payload, along with line
erases and margin changes. `sync_medium_cells` adds 462 synchronized
output pairs. These commands still go through CSI dispatch even when a
synchronized frame is deferred. Parsing accounted for 524 of 985
reader samples in the combined `sync_medium_cells` run. `light_cells`
mainly writes long printable runs that go straight to the ASCII run writer.
[CSI handling](../CortaTerminal/Sources/CortaTerminal/Parsing/Performer.swift).

#### Scrolling and history

`scrolling_top_region` and `scrolling_bottom_region` leave one row
outside the region. Both still recycle a line and record a scroll event
for every line feed. The two small-region cases leave more rows outside
the margins, so the cheaper path is to move rows within the band. The
buffer change removes repeated uniqueness checks in those moves.
In the combined build, `ScreenLines.rotate` accounted for 27–28% of
reader samples in the wider regions and 43–46% in the smaller ones.
The warmed small-region allocation test measured zero allocations.
[Region rotation](../CortaTerminal/Sources/CortaTerminal/Screen/ScreenLines.swift).

Plain `scrolling` processes a one-character line at a time and copies its
visible cells and row metadata into history. `Scrollback.push` accounted
for 238 of 1,006 reader samples in the combined build.
`scrolling_fullscreen` writes a full ASCII line before each line feed,
so the run writer amortizes dispatch across more text. The colourized
`cat` corpus combines SGR
dispatch and longer ASCII runs with the full-screen history work.
[Scrollback storage](../CortaTerminal/Sources/CortaTerminal/Screen/Scrollback.swift).

The Release D17 suite passed all seven checks on the main baseline
and on the combined build. The 120 × 40 full rebuild was 0.274 ms p50
and 0.656 ms p95 before, and 0.330 ms p50 and 0.946 ms p95 after.
The large-grid and per-frame allocation tests passed on both.

Memory, idle and launch, three runs each (five for launch), medians:

| Measure | Corta 1.7.0 | Ghostty 1.4.0 | iTerm2 3.7.8 | Corta |
| ------- | ----------- | ------------- | ------------ | ----- |
| `phys_footprint`, 100k lines of history | 98 MB (96–99) | 133 MB (133) | 265 MB (261–282) | leads both |
| Idle CPU, one window, 60 s | 0.0% | 0.3% | 0.9% | leads both |
| Idle wakeups, 60 s | 19 (16–20) | 384 (337–395) | 365 (357–374) | leads both |
| `top` power, idle | 0.0 | 0.6 | 1.0 | leads both |
| Launch → first window, warm | 269 ms (247–285) | 311 ms (299–314) | 481 ms (457–485) | leads both |

Memory is `footprint`'s `phys_footprint` five seconds after
`head -n 100000` of the corpus, with each terminal's history set to hold
it. Idle is `top -l 2 -s 60` on the app's process, so a helper process
(iTerm2's `iTermServer`) is not counted. Launch is `open -n -a` to the first
on-screen window, warm, not cold: a cold launch needs the file cache
purged, which needs root and changes the machine (D13).

---

### 5.6 Numbers by release

One column per release, on the machine §5.2 records. A cell says *not
re-measured* rather than carrying an older figure forward. Each release's
full run — machine state, every scenario, the energy tables and the
reading of them — is its record, preserved at a commit:
[1.0.0](https://github.com/noah-qin/Corta/blob/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs/history/2026-09-18-V1.0.0-BENCHMARK-RUN.md),
[1.0.1](https://github.com/noah-qin/Corta/blob/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs/history/2026-09-21-V1.0.1-BENCHMARK-RUN.md),
[1.1.0](https://github.com/noah-qin/Corta/blob/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs/history/2026-10-03-V1.1.0-BENCHMARK-RUN.md),
[1.1.1](https://github.com/noah-qin/Corta/blob/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs/history/2026-10-03-V1.1.1-BENCHMARK-RUN.md),
[1.1.5](https://github.com/noah-qin/Corta/blob/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs/history/2026-10-07-V1.1.5-BENCHMARK-RUN.md).

| Metric | 1.7.0 (2026-11-20) | 1.1.5 (2026-10-07) | 1.1.1 (2026-10-03) | 1.1.0 (2026-10-03) | 1.0.1 (2026-09-21) | 1.0.0 (2026-09-18) | How |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Core feed throughput | 286.6 MiB/s (one run) | 143.8 MiB/s (one run) | 137.8 MiB/s (one run) | 144.1 MiB/s (one run) | 138.5 MiB/s (one run) | **144.2 MiB/s** (5-run mean; 141.2–146.6) | `corta-bench`, `-c release` |
| Parser-only / parser + grid | 635.3 / 322.2 MiB/s | 766.0 / 169.2 MiB/s | 751.7 / 155.4 MiB/s | 779.4 / 167.2 MiB/s | 766.9 / 161.4 MiB/s | 806.3 / 166.9 MiB/s | same run |
| Memory @ 100k × 120 lines | 4.4 MB (compressed history, §5.28) | 185.0 MB | 185.0 MB | 185.0 MB | 184.4 MB | **185.0 MB** | `corta-bench` |
| Keypress → grid (core side) | p50 0.012 / p95 0.014 / p99 0.015 ms | p50 0.012 / p95 0.014 / p99 0.016 ms | p50 0.012 / p95 0.014 / p99 0.016 ms | p50 0.018 / p95 0.023 / p99 0.029 ms | p50 0.009 / p95 0.011 / p99 0.012 ms | p50 0.014 / p95 0.018 / p99 0.020 ms | `corta-bench`, 2000 samples; excludes vsync and display |
| Frame CPU, 120×40 full rebuild, Debug | not re-measured | not re-measured | not re-measured | not comparable — now a Release figure, next row | **1.79 ms** avg (1.76 / 1.75 / 1.87) | **2.26 ms** avg (2.31 / 2.26 / 2.20) | `FrameCPUBaselineTests` (D17), Debug test action; from 1.1.0 a Release figure (§5.8) |
| Frame CPU, 120×40 full rebuild, Release | not re-measured in this run; §5.7 (#337, 2026-11-19) | **0.57 ms** avg (0.56 / 0.59 / 0.57); full rebuild CPU-only p50 0.126–0.127 ms | not re-measured | **0.87 ms** avg (0.86 / 0.88 / 0.88); full rebuild CPU-only p50 0.13–0.15 ms | — | — | `FrameCPUBaselineTests` (D17), §5.8 command |
| Live frame CPU, Release, 2 / 4 panes flooded | not re-measured | not re-measured | not re-measured | not re-measured | not re-measured | avg 0.60 / 0.14–0.49 ms; p99 2.59 / 0.38–0.45 | `MeasurementUITests` floods, `CORTA_RENDER_METRICS` |
| GPU, 2 / 4 panes flooded | not re-measured | not re-measured | not re-measured | not re-measured | not re-measured | avg 0.49 / 0.47 ms | same |
| Idle CPU, Release, 20 s | 0.0%, one window, 60 s `top` (§5.5) | not re-measured | not re-measured | not re-measured | not re-measured | **0.05%**; occluded 0.0–0.1% | same |
| Launch → first window | 269 ms warm, one new window (§5.5) | not re-measured | not re-measured | not re-measured | not re-measured | 208 ms (2-pane restore), 451 ms (4-pane) | same |
| Spawn: `zsh -l` → first output | p50 51.3 ms | p50 42.1 ms | p50 40.3 ms | p50 41.2 ms | p50 46.8 ms | p50 44.5 ms | `corta-bench` |
| Reflow, 100k lines, 120 → 80 columns | 30.0 ms | 53.3 ms | 58.9 ms | **51.2 ms** | 97.9 ms | 94.1 ms | `corta-bench` |
| Search, 100k lines, one query | 25.6 ms warm | 25.5 ms warm | 25.8 ms warm | **25.6 ms** warm | ~400 ms warm | ~395 ms warm | `corta-bench` |
| Keypress → glass, scripted | Typometer p50 21.0 / p95 40.9 / p99 48.6 ms (§5.5) | not re-measured | not re-measured | not re-measured | not re-measured | **61.9 ms** avg; p50 61.4 / p95 69.7 / p99 70.9 | §5.7 |
| Keypress → glass, a person typing | not re-measured | not re-measured | not re-measured | not re-measured | not re-measured | **66.3 ms** avg; p50 67.0 / p95 78.7 / p99 84.5 | §5.7, `--manual` |
| Energy, background flood (`yes`, occluded) | not re-measured | not re-measured | not re-measured | not re-measured | not re-measured | 10.2 W machine-wide on mains; 2.6 W in Low Power Mode; idle, occluded and a static image within the machine's noise floor | 1.0.0: a `powermetrics` script, since removed; now an *Activity Monitor* trace (§5.6 note) |

The 1.0.0 and 1.0.1 runs were on battery for the core benchmarks, not the mains power
§5.2 asks for; the 1.0.0 keypress and energy runs were on AC. Every
1.0.1 figure is inside the run-to-run spread the 1.0.0 run recorded, and
the frame-CPU difference is the machine's state on the day, not the
change: the claim for 1.0.1 is "no regression".

1.1.0's run was on battery too. Its frame CPU is the first Release figure
in this table (§5.8), so it has no 1.0.x neighbour to compare with; it
sits inside the spread §5.8 and *Follow-up performance checks* recorded
during the milestone. Reflow and search are the release's measured gains
(#137 and the 2026-10-02 follow-up); the rest is inside the 1.0.0 spread.

1.1.5's run was on battery as well. Between 1.1.1 and 1.1.5 the render loop
changed (#226's theme-derived overlay colours, #232's opaque canvas, #240's
command-status rules in the Metal pass), so D17 was re-measured: the Release
frame CPU and its CPU-only rebuild are inside §5.8's post-cleanup spread
(0.58 ms; p50 0.128–0.135 ms). The average is lower than 1.1.0's 0.87 ms,
but it includes the GPU's round trip (§5.8); the CPU-only rebuild, 0.13–0.15
ms at 1.1.0, is the comparison, and it did not move. Every scripted core
figure is inside the 1.0.0–1.1.1 range or better than it.

1.7.0's column is from 2026-11-20, on AC, alongside §5.5's comparison:
`corta-bench` for the core rows, and §5.5's app-level runs where a row
names it. Those use a different method from 1.0.0's (a 60-second `top`, a
warm launch to one new window, Typometer), so they sit beside the older
cells rather than continuing them. Against 1.1.5, core feed and parser + grid
are about twice as fast (the scrolling work in §5.14 onward), history is
compressed (§5.28) and reflow is faster; parser-only reads 17% lower and
`zsh -l` spawn about 9 ms slower, neither attributed here, both one run.
The render-loop rows were not re-run for this column; §5.7 has the
2026-11-19 figures for the same code.

**Between 1.1.5 and 1.7.0 no release had a whole-table run.** 1.2.0's changes were
measured one batch at a time, each before/after on the same M5 and
toolchain: scrolling and throughput in §5.14, memory and the core in §5.15,
full screen in §5.17, the instance build in §5.19. The 2026-10-11 memory
and core run, for instance, measures the 100k-line history's resident
increment at **185 → 11.4 MiB** (maintained ingestion), the CJK feed median
at **70.8 → 87.4 MiB/s** and the AI ANSI feed at **123.3 → 133.7 MiB/s**,
each five samples after one warmup. The ASCII feed, **345.2 → 340.3
MiB/s**, has overlapping ranges and is not a speedup. Warm ASCII history
search is about **25.6 → 20.8 ms**, while first-query setup is slower
(**27.2 → 44.7 ms**).
[The dated record](https://github.com/noah-qin/Corta/blob/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs/test-results/2026-10-11-memory-core-optimization.md)
has the corpora, distributions, stage gates and verification limits.

### 5.7 Keypress → glass, measured from inside the app

A third-party screen-capture tool — one that grabs the window in a loop
until the pixels change — can measure keypress to glass, but Corta
measures the same interval from the inside, with nothing installed and no
permission asked:

- `TerminalView`'s three key-delivery sites hand `RenderMetrics` the
  event's `timestamp` — the HID timestamp for a real key, the posting
  time for a synthetic one;
- the reader thread marks the first parse batch after that keystroke
  as its echo (the assumption a screen-capture tool makes too: "the
  pixels changed after the key");
- the next drawable to be presented closes the sample in its
  *presented handler*, using `MTLDrawable.presentedTime` — the moment
  the frame reached the glass, not the moment it was scheduled. A
  drawable the compositor replaced before showing (`presentedTime ==
  0`, about half the frames of a burst) hands the keystroke back so
  the frame that *did* show the echo closes it; dropping those would
  keep only the lucky frames.

`CORTA_RENDER_METRICS=1` turns it on; 200 samples print one line on the
unified log (`keypressToPresent: n=200 avg=… p50=… p95=… p99=… max=…`) —
and, when the variable names a file, to that file.
`MeasurementUITests/testKeypressToGlass` launches the Benchmark build,
types 320 digits about 150 ms apart and reports the line; a person typing
is the `--manual` kind, the launch-and-stream command in `TESTING.md`
(*Measuring the app*). Two kinds of number come out of it, and a quoted figure
says which:

| Kind | Includes | Comparable to |
| --- | --- | --- |
| Scripted (`typeKey` from XCTest; `key code` via System Events before 1.1.0) | Corta's whole path plus the compositor and scanout; **not** the keyboard's HID stage (1–8 ms on USB/Bluetooth) | a lower bound on what a finger sees |
| `--manual` (a person typing) | everything a screen-capture tool saw | the [pre-1.0 screen-capture figures](https://github.com/noah-qin/Corta/blob/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs/history/2026-09-09-LATENCY-BEFORE-1.0.md) |

Under XCTest (1.1.0 on), more of the echo's frames are replaced before
they reach the glass than under System Events, so a sample is closed by a
later frame — the one that actually showed the echo, which the pane is
asked for as soon as the first one reports `presentedTime == 0`. The
median agrees with the System Events runs (68 ms against 61–64 ms); the
p95–p99 tail is longer (about 147–153 ms against about 71 ms) and is not
to be compared across the two drivers. Before that request existed the
test closed only about 60 of 320 keystrokes and never filled the ring.

The two kinds differ by the keyboard's HID stage plus the wider spread of
human keystrokes: a synthetic `key code` arrives at a fixed cadence, a
typist's do not, and the p95–p99 tail is where that shows. §5.6 has both
numbers for each release.

Both kinds say the same thing the target row in §1 says: above one
frame plus input latency, on a 60 Hz panel a good three to four frames.
Where those frames go is the `os_signpost` chain's job (§5.3); the
in-app number is what says whether a change moved it.

**`preferredFrameLatency` (#114, 2026-09-28).** `CAMetalDisplayLink`
asks for a latency in frames; it reads 2.0 by default and clamps
anything below 1 to 1.0. The question was whether 1 buys back a frame
of the three to four above. Scripted runs, 200 samples each, two rounds
alternating, `CORTA_FRAME_LATENCY` passed through the launch; the
Benchmark configuration's `CortaDev.app` at `main` after #166–#168; the
built-in 60 Hz panel:

| `preferredFrameLatency` | p50 | p95 | p99 | max |
| --- | --- | --- | --- | --- |
| Default (reads 2.0) | 63.7 / 64.3 ms | 72.2 / 70.9 ms | 80.1 / 72.3 ms | 82.8 / 72.7 ms |
| 1 | 63.3 / 63.1 ms | 70.0 / 71.5 ms | 72.8 / 73.3 ms | 74.1 / 73.6 ms |
| 2 | 64.0 / 64.0 ms | 71.2 / 72.1 ms | 72.8 / 74.0 ms | 74.4 / 74.6 ms |

Apple M5, macOS 27.0 (26A428), Xcode 27.0 (27A266a), on battery.
A frame is 16.7 ms here, and 1 moved the median by half a millisecond
and the tail not at all beyond the run-to-run spread — Apple's note that
the final latency "may be larger in windowed modes on macOS" is what
this measures. **The default stays**: `FrameScheduler.attach` sets
nothing, and `CORTA_FRAME_LATENCY` remains the seam to measure it again
(full-screen, another panel, a later macOS).

The `--manual` kind, a person typing digits on the built-in keyboard,
one run of 200 samples per setting, same build, machine and power:

| `preferredFrameLatency` | p50 | p95 | p99 | max |
| --- | --- | --- | --- | --- |
| Default (reads 2.0) | 64.2 ms | 80.3 ms | 84.5 ms | 136.7 ms |
| 1 | 65.1 ms | 80.5 ms | 134.5 ms | 145.3 ms |
| 2 | 63.6 ms | 79.5 ms | 133.0 ms | 146.0 ms |

It says the same: 1 is no faster at the median or at p95. The tail is
a person's — the default and 2 are one setting, yet their p99 differ by
48 ms, since at 200 samples p99 is the second-slowest keystroke — and
not something to choose a value by.

**October 9 follow-up (#280, #282).** Correlated diagnostics now record
keypress→output, echo→main, main→frame and frame→actual glass, alongside
`wakeHop`, callback target lead, first-after-resume lead, resume→callback,
actual-target presentation slip and delivered `frameInterval`. Timing is
conditional on metrics being enabled. Requested ranges are recorded as
requests, not evidence of delivered refresh.

Three alternating same-binary rounds on the built-in 60 Hz panel, AC and Low
Power Mode off, give DisplayLink p50 **83.75–84.12 ms** and opt-in on-demand
p50 **33.94–34.21 ms**, with lower p95/p99. Three Typometer rounds confirm the
direction: **54.81–56.37 ms → 22.26–24.12 ms**. Internal and external gains
differ by about one frame; the old calibration offset is not reused. Human
rounds were subsequently recorded on reported battery power; these are supplemental, not verified mains acceptance. #279's external baseline is now closed.

The first resumed callback has approximately the same 49.9 ms target lead as
steady callbacks; resume→callback is approximately 16.4 ms. No additional
first-tick penalty was observed, so no hold-awake was added. The mixed
CAMetalDisplayLink/nextDrawable prototype trapped twice and was removed; the
opt-in experiment uses separate CADisplayLink pacing and only bypasses pacing
for paused-link echoes within 50 ms of input, rate-limited to one refresh.
**DisplayLink stayed the default then:** three alternating flood rounds showed higher experimental tails, so the promotion
gate failed (passed on November 19, below). Verified-mains human driver pairs later give median p50 **68.85 → 39.39 ms**
with every paired p95/p99 lower; full visual/tearing acceptance is still pending; scripted power-mode pairs are recorded below.

[Full environment, decomposition, raw rounds and acceptance limits](https://github.com/noah-qin/Corta/blob/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs/test-results/2026-10-09-input-followup.md)
also record final full Unit, D17, idle/occluded Activity Monitor counters and
valid Allocations evidence. No 120 Hz panel was available. Idle process CPU
was approximately 0.03%. A later explicit PTY close wakeup removes the 250 ms
reader poll: input-then-idle interrupt wakeups fall from 4.7974/s to about
0.4–0.55/s, with zero render commits/frame callbacks over 20 seconds. Total
process wakeups are still not strictly zero; raw controls are linked above.

Typing, committed IME text, selector commands, accepted paste and reported
mouse input now request an interactive rate for a re-armed one-second grace.
The pure policy overrides serious thermal pressure, Low Power Mode and window
inactivity during interaction. Critical pressure still caps at 20 Hz, including
scroll gestures (a change from their former precedence). Above 60 Hz the
interactive range explicitly prefers the screen maximum; non-interactive
output prefers 60 Hz with the screen maximum as its ceiling. Screen-change
notifications reapply the policy. The scheduler still parks at idle; the grace
does not wake it or re-present unchanged frames.

Three scripted power-mode pairs (October 9–10, shipping DisplayLink driver)
measure low-power p50 medians **186.64 → 64.08 ms** and normal-mode medians
**108.48 → 107.23 ms**. Low-power target-interval p50/p99 is 16.67/16.67 ms.
XCTest input cadence differs by power mode. Later three human mains pairs
per power mode (current PTY-wakeup build) give normal p50 medians
**68.32 → 69.02 ms**, low-power **184.54 → 68.33 ms**. Current normal
first-pair p99 175.47 ms exceeds old max 169.47 ms; mixed key content and
prelaunched inactive processes limit the result. Energy/visual acceptance
and the full raw distributions remain in the linked record. No 120 Hz result or energy equivalence is inferred
from policy tests.

The [later authorized foreground retry](https://github.com/noah-qin/Corta/blob/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs/test-results/2026-10-10-foreground-followup.md)
fixes directory-preview overlap with real Pinyin preedit. Three further
default-driver four-pane pairs still fail GPU tails: old p99 0.80/0.50/1.42
ms versus current 1.05/2.80/1.73 ms. CPU/wakeup energy proxies do not
increase in the recorded stable windows, but are not watts. System Trace
confirms a 27.127-second blocked reader; process wakeups remain about
0.45/s, and disabling diagnostics still gives about 0.60/s. The user did
not observe the continuous animation, so physical temporal tearing remains
unconfirmed. No experimental default or acceptance completion is claimed.

**`ondemand` becomes the default (#337, 2026-11-19).** The October
figures above are why it waited: a four-pane flood GPU tail and no tearing
check. Both were taken again on the M5 Air's built-in 60 Hz panel, macOS
27.2 (26B123), AC power, Low Power Mode off, one Benchmark build of
`f53c869`, the drivers alternated A B / B A / A B. The flood rings now split
`gpu` into the drawable wait, Metal's own execution time and the callback's
delay (#623).

| Scripted, `MeasurementUITests` (3 rounds each) | `displaylink` | `ondemand` |
| --- | --- | --- |
| keypress → glass p50, window | 66.5–68.4 ms | 27.0–28.9 ms |
| keypress → glass p99, window | 119.2–133.6 ms | 38.7–50.2 ms |
| keypress → glass p50, full screen | 66.7–68.3 ms | 31.2–31.4 ms |
| keypress → glass p99, full screen | 152.0–153.5 ms | 38.7–40.8 ms |
| four-pane flood `gpu` p99 | 0.71–0.91 ms | 0.59–0.64 ms |
| four-pane flood `gpuExecution` p99 | 0.55–0.57 ms | 0.16–0.40 ms |
| four-pane flood `cpuFrame` p99 | 0.26–0.27 ms | 0.27 / 0.31 / 0.40 ms |
| idle and blinking-cursor CPU, per 4 s sample | ≈ 1 ms | ≈ 1 ms |

| Typometer, same session (3 × 200 each, alternated) | p50 | p95 | p99 |
| --- | --- | --- | --- |
| Corta, `ondemand` | 20.7 ms | 40.5 ms | 50.0 ms |
| Ghostty 1.3.1 | 32.2 ms | 39.8 ms | 44.2 ms |
| Corta, `displaylink` | 53.9 ms | 69.2 ms | 75.3 ms |

The October GPU tail did not recur: `ondemand`'s `gpu` p99 sat below the
link driver's in every round. Its `cpuFrame` p99 exceeded the link's range
in two rounds, by 0.04 and 0.13 ms. That is where the two drivers time
differently, not extra work: `ondemand` calls `nextDrawable()` inside the
measured frame, and the 0.40 ms round's `drawableWait` p99 was 0.28 ms,
while the link hands its drawable over before the frame starts. A person
watched `cat` of 100 MB, `htop -d 5` and `nvim` scrolling in a loop, windowed
and full screen, and saw no tearing. D17 in the same session: 0.331 ms mean,
0.308 ms p50, 0.572 ms p95, 1.070 ms p99. Spotlight indexing ran
intermittently during the scripted rounds; the load at each run is in #337.

So `FrameScheduler` presents an echo on the next refresh by default, and
`CORTA_FRAME_DRIVER=displaylink` brings back the link driver for an A/B.
Not measured: a 120 Hz panel, battery or Low Power Mode, and a person
typing with the in-app counter.

### 5.8 The frame-CPU baseline, under Release (D17)

The [terminal V2 comparison](#533-terminal-v2-measurements) on 2026-12-26
measured a 120 × 40 frame at 0.425 ms mean, 0.305 ms p50, 0.995 ms p95
and 4.556 ms p99 under Benchmark. These are medians of twelve runs of
60 frames. See §5.33 for the concurrent reference, range and limits.
[§5.34](#534-large-pane-updates-and-pty-throughput) covers the later
large-pane upload change and includes a separate small-pane check.

The November 7, 2026 stability pass measured a 120 × 40 full rebuild over
60 iterations in the Release-equivalent Benchmark configuration. Frame CPU
was 0.360 ms mean, 0.288 ms p50, 0.570 ms p95, and 2.525 ms p99. The
large-grid gate, copy presentation, and allocation tests also passed.

D17's number is a Release number. One command produces it:

```sh
results=$(mktemp -d)
TEST_RUNNER_CORTA_BASELINE_OUTPUT="$results/frame.txt" \
TEST_RUNNER_CORTA_UPLOAD_OUTPUT="$results/upload.txt" \
xcodebuild test -project Corta.xcodeproj -scheme Corta \
  -testPlan Release -configuration Benchmark -destination 'platform=macOS' \
  -only-testing:CortaPerformanceTests
cat "$results/frame.txt" "$results/upload.txt"
```

`TestPlans/Release` holds `FrameCPUBaselineTests`,
`InstanceUploadBenchmarkTests` and `RendererConstructionCostTests`, in the
`CortaPerformanceTests` bundle; `-configuration Benchmark` builds it and
the app with Release's compiler settings (`-O`, whole-module, no
`-enable-testing`) and the development identity (D22), so the test host is
`CortaDev.app` and never the installed Corta. The bundle imports the app
*without* `@testable` — testability inhibits exactly the optimisation this
number exists to see — and so reaches only what the renderer declares
`public`. Every report names the configuration it was built in: the same
plan under the scheme's default configuration is a Debug run, and says
`Debug, -Onone` on its first line.

Until 2026-10-14 none of the three test plans turned coverage off, and
Xcode reads a missing `codeCoverage` as on: this plan's build compiled the
app and both libraries with `-profile-generate`, so every frame-CPU figure
up to §5.17 includes coverage counters. They compare with each other — both
sides of each A/B carried them — but not with figures from §5.19 on.

`CORTA_BASELINE_OUTPUT`, `CORTA_UPLOAD_OUTPUT` and
`CORTA_CONSTRUCTION_OUTPUT` optionally export the reports to explicit files.
By default each report is an attachment in that run’s test results.

**What the figure includes.** The timed window runs from the `render`
call to `waitUntilCompleted`, so it holds the instance rebuild, the
upload, the encode *and* the GPU's round trip. In Release the CPU side is
the small part: `InstanceUploadBenchmarkTests`' full-rebuild row, which
stops the clock before the commit, reads ~0.13 ms p50 where this one
averages ~0.6 ms, and its p95 is the GPU's scheduling. A change to the
CPU path is best read on that row; the averaged figure stays the D17
baseline so the history below remains comparable.

**Mac audit closeout (2026-10-08–09).** The [dated record](https://github.com/noah-qin/Corta/blob/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs/test-results/2026-10-09-mac-audit-closeout.md)
rebuilds the exact 1.1.8 tree and the audit follow-up on the same Apple M5,
macOS 27.0.1 (26A434), Xcode 27.0 (27A266a), AC power, Benchmark `-O`.
Three initial runs averaged 0.630 ms on 1.1.8 and 0.627 ms after #277/#278.
After the atlas-overflow correction, a further batch averaged 0.678 ms, with
larger GPU-completion tails; CPU-only full rebuild p50 was 0.135 ms versus
0.133 ms in the preceding batch. Three subsequent alternating runs average **0.831 ms on 1.1.8 / 0.823 ms
on the final fix**; CPU-only p50 ranges overlap (0.145–0.154 /
0.133–0.158 ms). The paired sample does not show a stable frame-time regression.
The record includes the per-run numbers and A1 stress verification: the fixed
first 600 frames average 0.78 ms CPU, subsequent batches 0.60–0.65 ms, with a
4.7% main-thread sample versus 36.6% before the overflow correction. The overflow correction
prevents deferred work from forcing a whole-screen rebuild after eviction;
it retains follow-up frames for a static CJK screen that fits the atlas.

**The bridge (2026-09-27).** Until 1.1.0 this figure was taken under the
Debug test action (`-Onone`), which is the column §5.6 still shows for
1.0.x. It was re-recorded both ways once, on the same commit, machine and
toolchain, three alternating runs each:

| Build | Frame CPU avg (runs) | Full rebuild p50, CPU only |
| --- | --- | --- |
| Debug, `-Onone` | **2.12 ms** (2.14 / 2.10 / 2.13) | 1.18 ms |
| Release, `-O` | **0.74 ms** (0.82 / 0.68 / 0.74) | 0.13 ms |

Apple M5, macOS 27.0 (26A428), Xcode 27.0 (27A266a), on mains power. The
Debug build spends nine times the CPU on the rebuild; that ratio, not
the GPU wait both share, is what the Debug figure was mostly measuring.

**Shapes that were only there for Debug.** Three render-loop idioms were
written against the Debug figure and were re-measured under Release
before being kept or undone (five alternating runs each, full-rebuild
p50 median, same machine):

| Shape | Release, kept | Release, ordinary Swift | Outcome |
| --- | --- | --- | --- |
| Raw masks instead of `OptionSet.contains` | 0.127 ms | 0.130 ms | Undone — `contains` is elided under `-O` |
| `nil` instead of an empty overrides dictionary | 0.137 ms | 0.132 ms | Undone — no cost to avoid |
| The palette read once per row, not per cell | 0.130 ms | 0.137 ms | Kept — the per-cell global read costs ~5% in Release too |

A fourth shape turned out to be doing real work: removing the
single test that rejects cells with no underline, strikethrough, conceal
or link cost ~8% (0.128 → 0.139 ms), so it stays — spelled as an
`OptionSet` test rather than a mask. After the cleanup the Release figure
is **0.58 ms** avg (0.50 / 0.62 / 0.63; full rebuild p50 0.128–0.135 ms),
which is inside the bridge's spread.

**Metal 4 as the only backend (#109, 2026-09-27).** Same machine,
toolchain and power as the bridge, three runs each side; before is
`main` with the classic path as the default, after is the branch:

| | Before (classic path) | After (Metal 4 only) |
| --- | --- | --- |
| Frame CPU avg | 0.68 ms (0.677 / 0.653 / 0.692) | **0.55 ms** (0.586 / 0.535 / 0.526) |
| Frame CPU p95 | 2.65–2.98 ms | **0.70–0.86 ms** |
| Typing (1 row) p50, CPU only | 0.035 ms | 0.018 ms |
| Scroll (shift + 1 row) p50, CPU only | 0.012 ms | 0.016 ms |
| Full rebuild p50, CPU only | 0.123–0.129 ms | 0.140–0.151 ms |
| Backend construction, warm | 0.000 ms (`QuadRenderer`) | 0.057 ms p50 (`Metal4Backend`) |

The averaged figure and its tail both fall: a frame is now one render
pass, where the classic path ran up to three, each a tile load and store
of its own. The CPU-only rows are not like for like and are recorded as
such: `render` now commits inside its window (the backend owns the
command buffer), and the upload benchmark waits for each frame's GPU
completion outside it, because a frame slot is released only when its
previous frame completes. A warm backend costs 0.06 ms per pane where
`QuadRenderer` cost nothing: each pane's backend owns its own queue,
command buffers, allocators and residency set.

### 5.9 A snapshot's lifetime (#111)

A `Grid` snapshot shares the scrollback's arenas with the reader. While it
lives, the reader's next `Scrollback.push` copies the `batches` array and
the tail arena (up to 256 rows × width × 16 bytes) — once, since the copy
is the reader's own from then on. Until 1.1.0 the frame's snapshot was
held from one `prepareFrame` to the next, so the reader paid that copy
once per frame under any flood; since #109 it is released as soon as it
is diffed.

`corta-bench`'s *feed throughput under a 60 Hz snapshotter* measures the
difference: the reader feeds in the session's 16 KiB lock slices while a
`.userInteractive` thread takes a snapshot under the same lock at 60 Hz,
and drops it at once or holds it to the next tick. Median of three
alternating runs, `-c release`:

| Corpus | No snapshotter | Released at once | Held to the next tick |
| --- | --- | --- | --- |
| `yes` lines (`y\r\n`, 32 MiB) | 53.1 MiB/s | 52.4 MiB/s | 52.1 MiB/s |
| 200-column lines (64 MiB) | 207.6 MiB/s | 199.5 MiB/s | 199.8 MiB/s |

The copy itself, timed on its own — one 200-column line fed into a full
scrollback, 1,000 samples each:

| | p50 | p95 | p99 | max |
| --- | --- | --- | --- | --- |
| Nothing sharing the scrollback | 0.001 ms | 0.001 ms | 0.002 ms | 0.005 ms |
| A snapshot alive (the copy-on-write) | 0.008 ms | 0.014 ms | 0.020 ms | 0.089 ms |

Apple M5, macOS 27.0 (26A428), Xcode 27.0 (27A266a), on battery.
Held and released are inside each other's run-to-run spread, and the
second table says why: the copy is ~8 µs, so a snapshot held across
every frame cost the reader ~0.5 ms a second at 60 Hz — well under the
noise of a throughput run (a one-off run at 2 kHz could not separate the
two either). What a snapshot does cost is the lock hand-off, the ~4%
between no snapshotter and either mode on wide lines, which is the
frame's to pay. The benchmark stays so that a snapshot that starts
outliving its frame again shows up as a number.

Two holders outlive a frame on purpose: a search sweep (`Task.detached`,
for the sweep's duration) and an export (until the save panel's row walk
finishes). Each pays the copy once. A selection drag re-snapshots per
mouse event, so it holds one for at most an event's interval.

### 5.10 Main-actor wakes under a flood (#112)

The reader calls `onOutput` once per parse batch, and a `yes` flood is
tens of thousands of batches a second. Until 1.1.0 each one enqueued a
`Task` on the main actor to resume the display link and restart the
long-task notifier's idle `Timer`. Now each session has an
`OutputWakeGate`: a batch hops only when the gate was idle, and the frame
that takes the flag in `prepareFrame` re-arms it, so a flood wakes the
main actor at most once a frame. The notifier no longer hears about
output at all; its idle timer reads the gate's last-output time when it
fires and re-arms itself for the rest of the grace, which also keeps it
right while a hidden pane's frames are paused. The reader's batch is fed
to the parser as slices of its buffer (`Terminal.feed(_: ArraySlice)`),
not copied into an `Array` per 16 KiB lock slice.

| Measure | Before | After |
| --- | --- | --- |
| `corta-bench`, `yes` at 200 columns, frames taken at 60 Hz | 42,499 batches/s, one hop each | **50 hops/s** |
| The app, Debug, one `yes` pane, 5 s `os_signpost` trace: `output` / `wake` events | 22,014 / 43,904 (a hop per batch) | 22,005 / **167** (as many as `frame`, 167) |
| Release frame CPU (D17), three alternating runs | 0.689 ms avg (0.684 / 0.712 / 0.670) | 0.691 ms avg (0.707 / 0.617 / 0.749) |
| Parser-only / parser + grid / core feed, three alternating runs | 716–768 / 158–161 / 140–144 MiB/s | 739–748 / 164–165 / 143–146 MiB/s |

Apple M5, macOS 27.0 (26A428), Xcode 27.0 (27A266a), on battery. The
signpost counts are intervals' begin and end events, so a hop or a frame
is two. The frame-CPU figure does not move, as it should not: the render
loop is unchanged, and D17 is recorded because the frame's entry point
is. `corta-bench`'s *main-actor wakes under flood* holds the number.

### 5.11 The per-cell loop without hashing or allocation (#113)

Three changes to `TerminalRenderer`'s instance build, each measured on
its own. `GlyphAtlas.glyph(forASCII:style:)` reads a 512-entry table
indexed by `(style << 7) | scalar` instead of hashing a key into a
dictionary; the table lives on the ASCII page, so an eviction or a font
reset clears it. `BlockElements.pieces(for:)` returns an inline
three-slot value instead of a fresh `[Piece]` per cell. And
`rebuildDamagedRows` builds every damaged row into scratch first, then
places them per instance array the cheaper way: row by row in place when
the instances that would move come to less than one array (typing moves
none; a scroll's new bottom row moves only the overlay), otherwise one
pass that copies unchanged rows and takes rebuilt ones from scratch —
where it had spliced per row, O(rows × instances) when a redraw changes
every row's count.

`InstanceUploadBenchmarkTests` gained two rows for it: *every row
redrawn* (the whole screen rewritten in place at new lengths) and *full
rebuild, blocks* (a screen of U+2580–U+259F). CPU-only p50, median of
three alternating runs, each step against the one before:

| Scenario | Before | ASCII table | Inline pieces | One-pass placement |
| --- | --- | --- | --- | --- |
| Full rebuild | 0.166 ms | 0.128 ms | 0.130 ms | **0.124 ms** |
| Every row redrawn | 0.235 ms | 0.173 ms | 0.169 ms | **0.119 ms** |
| Full rebuild, blocks | 0.336 ms | 0.408 ms | 0.129 ms | **0.138 ms** |
| Typing (1 row) | 0.021 ms | 0.019 ms | 0.019 ms | 0.019 ms |
| Scroll (shift + 1 row) | 0.020 ms | 0.017 ms | 0.017 ms | 0.017 ms |

Heap allocations on the rendering thread per frame, counted through
libmalloc's `malloc_logger` hook around `render` (a verification probe,
not a checked-in test), warm atlas:

| | No-damage frame | Full rebuild, ASCII | Full rebuild, blocks |
| --- | --- | --- | --- |
| Before | 16 | 16 | 10,555 |
| After | 16 | 16 | 16 |

The 16 are the frame's own (encoder and command buffer), with or
without a rebuild; the ASCII path allocated nothing before either — the
dictionary cost a hash per cell, not an allocation — and a block
element cost one array per cell.

**The averaged D17 figure did not move with them.** Nine runs each over
three sessions, the three orders mixed: before 0.705 ms avg (0.586–0.875),
after 0.740 ms (0.587–0.885). The first session alone put the after
figure 0.09 ms higher; the third put it 0.08 ms lower, and a control
that spun the saved 40 µs back into every frame landed inside the spread of
both. The window runs to the GPU's completion (§5.8) and its spread
between runs is several times the CPU change, so, as §5.8 says, the
CPU-only rows are where this change is read.

Apple M5, macOS 27.0 (26A428), Xcode 27.0 (27A266a), on battery.

### 5.12 Overlays against the Metal frame, and `presentsWithTransaction` (#124)

The question #124 left: do AppKit overlays drawn over the Metal layer
fall out of step with the text by a frame, and does presenting inside the
Core Animation transaction fix it? A screen recording is not available to
an automated check, so the measurement uses what a screenshot is — one
composited frame — and makes a one-frame gap visible in a single still.

**Method.** A scratch `ZDOTDIR` whose `.zshrc` prints, every 16 ms (about
one frame), `OSC 133 A`, `$ step N`, `OSC 133 C`, `output line N` and
`OSC 133 D;s`, with `s = 1` when `N % 3 == 0`. Every command is two rows,
so the status rule of a prompt that is one frame stale lands exactly on
the previous command's prompt: the positions stay right and the colour
pattern moves. A throwaway XCUITest launches the staged development build
and takes `window.screenshot()` repeatedly while the output scrolls; a
Swift script reads each prompt's number with Vision and the rule's colour
beside it, and reports the shift `s` (0, 1 or 2) for which every rule's
colour is the status of command `N + s`. `presentsWithTransaction` was a
launch-time switch in the spike, not in the tree.

| Configuration | Frames | Shift 0 | Shift 1 | Shift 2 |
| --- | --- | --- | --- | --- |
| Default | 8 | 0 | 5 | 3 |
| `presentsWithTransaction` | 8 | 0 | 5 | 3 |
| `CORTA_FRAME_LATENCY=1` | 12 | 0 | 5 | 7 |
| Both | 12 | 0 | 7 | 5 |

The core's mapping of records to marked rows is correct, checked against
a grid snapshot older than the records. The rules lead because
`ShellOverlayView` commits with this run-loop pass while the drawable for
the same snapshot lands one to two frames later; neither property changes
that. The fix is to draw what must stay locked to the text in the Metal
pass (#238, §5.13).

**Cost.** `MeasurementUITests/testKeypressToGlass`, Benchmark
configuration, 200 samples, two rounds alternating:

| `presentsWithTransaction` | p50 | p95 | p99 |
| --- | --- | --- | --- |
| Off | 117.3 / 109.8 ms | 134.4 / 133.5 ms | 135.6 / 136.0 ms |
| On | 118.6 / 111.5 ms | 134.7 / 133.8 ms | 135.8 / 135.2 ms |

These absolute figures are not comparable with §5.7's (another session,
another load on the machine); the A/B within the session is. On costs a
millisecond and a half at the median and buys nothing, so it stays off
(D25).

**The titlebar.** The same session tried `NSBackgroundExtensionView`
under the titlebar; that is a visual result, recorded in D24.

Apple M5, macOS 27.0.1 (26A434), Xcode 27.0 (27A266a), on battery.

### 5.13 The command-status rules in the Metal pass (#238)

§5.12 found the rules one to two frames ahead of the text. They are now
instances of their own, rebuilt from the frame's rows whenever the frame
changes and drawn in the same render pass, scissored to the 2-point column
6 points left of the grid; `ShellOverlayView` keeps only their tooltips.

**Acceptance.** §5.12's method unchanged — a prompt-and-output pair every
16 ms, every third failing, `window.screenshot()` while it scrolls, Vision
reading each prompt's number and the rule's colour beside it — on the same
machine, the development build, before and after:

| Build | Frames | Shift 0 | Shift 1 | Shift 2 |
| --- | --- | --- | --- | --- |
| Before (`main`, AppKit rules) | 16 | 1 | 9 | 6 |
| After (rules in the Metal pass) | 16 | 16 | 0 | 0 |

Each frame showed 8 to 14 prompts, every one with a rule. A hover over a
rule still shows its tooltip.

**D17.** Five runs each of `-testPlan Release -configuration Benchmark`,
alternating, the first three before-first and the last two after-first;
medians, with the range:

| Build | Frame CPU avg | Full rebuild p50, CPU only | Every row redrawn p50 |
| --- | --- | --- | --- |
| Before | 0.825 ms (0.794–0.857) | 0.149 ms (0.141–0.167) | 0.126 ms (0.125–0.131) |
| After | 0.769 ms (0.684–0.874) | 0.154 ms (0.149–0.161) | 0.134 ms (0.125–0.138) |

The averaged figure is inside its own spread (§5.8). The CPU-only rows
moved by 5 and 8 µs, within the before build's own range for the full
rebuild; the rule pass is one walk of the frame's rows on a changed frame,
and the benchmark's screen carries no marks.

Apple M5, macOS 27.0.1 (26A434), Xcode 27.0 (27A266a), on mains power.

### 5.14 Scrolling without per-line screen allocation (#281, #283)

October 9, 2026: Apple M5 MacBook Air (Mac17,3), 32 GB; macOS 27.0.1
(26A434), Xcode 27.0 (27A266a), Swift 6.4 (`swiftlang-6.4.0.34.1`), AC,
Low Power Mode off. Baseline `b0917dd`; same toolchain, Release optimization,
three alternating before/after launches with no concurrent builds or fuzzing.
The original `corta-bench` corpus, slices and snapshotter modes were retained.
Each feed-throughput launch already alternates its three snapshot modes three
times; the table reports the median of the three launch medians.

| Core path | Before | After |
| :--- | ---: | ---: |
| Parser + grid, MiB/s | 158.0 | 355.9 |
| Core feed, MiB/s | 137.2 | 317.3 |
| `yes`, no snapshotter, MiB/s | 50.1 | 85.4 |
| `yes`, 60 Hz released snapshot, MiB/s | 49.4 | 83.9 |
| `yes`, 60 Hz held snapshot, MiB/s | 49.3 | 83.7 |
| 200-column rows, no snapshotter, MiB/s | 203.8 | 491.8 |
| 200-column rows, released snapshot, MiB/s | 195.3 | 452.9 |
| 200-column rows, held snapshot, MiB/s | 194.8 | 446.4 |
| Warm-run memory increment, 100k × 120 rows, MB | 185.0 | 185.9 |
| Standalone memory increment, same rows, MB | 192.4 | 192.4 |

The warm-run resident increment depends on allocations left by the earlier
parse phase: resident memory after filling was 326.6 MB before and 326.5 MB
after (medians), while the starting resident value differed. To isolate that
confound, `corta-bench --memory-only` runs only the existing memory workload
in a fresh process. Standalone before range 192.4–192.9 MB, after 192.4 MB;
this shows no footprint increase and retains the approximately 200 MB target.
The harness's MB unit divides bytes by 1,048,576, as earlier records did.
The isolated figure must not replace the historical 185.0 MB without naming
the changed measurement sequence.

The render table uses `InstanceUploadBenchmarkTests`, Menlo 14 @1x,
120 × 40, Release `-O`. Region scroll retains a 39-row region and status
line and writes a full-width replacement row each frame. History is filled
with SGR-varied full-width rows and alternates by one or 13 rows; flood output
reanchors a history viewport. Each run has 5 warmups and 60 samples and waits
for GPU completion outside the CPU timing window. The same new harness was
compiled against the baseline core/renderer and the changed core/renderer.
Medians of three p50 and p95 readings:

| CPU-only scene | Before p50 / p95, ms | After p50 / p95, ms |
| :--- | ---: | ---: |
| Region scroll by 1, with replacement text | 0.130 / 0.146 | 0.026 / 0.030 |
| History scroll by 1 | 0.103 / 0.111 | 0.024 / 0.026 |
| History scroll by 13 | 0.098 / 0.104 | 0.047 / 0.048 |
| Flood while anchored in history | 0.096 / 0.103 | 0.010 / 0.010 |
| Full rebuild, same harness | 0.153 / 0.168 | 0.132 / 0.159 |

D17's separate full-rebuild CPU benchmark averaged **0.769 ms before**
(0.806 / 0.786 / 0.716), **0.753 ms after** (0.779 / 0.755 / 0.726).
Its p95 ranges overlap: 1.121–3.220 ms before, 1.329–2.929 ms after.
No full-rebuild regression was observed in this run. These measurements do
not establish displayed flood GPU tails, compositor latency or idle energy.
The anchored-history regression test asserts 0 rebuilt rows after new output.

[Raw measurements](https://github.com/noah-qin/Corta/blob/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs/test-results/2026-10-09-scrolling-raw.md) preserve all
rounds. [Verification and outstanding gates](https://github.com/noah-qin/Corta/blob/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs/test-results/2026-10-09-scrolling.md)
record the original background tests and limits. The subsequent
[authorized desktop follow-up](https://github.com/noah-qin/Corta/blob/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs/test-results/2026-10-09-input-followup.md)
includes a valid steady-state Allocations call tree: no per-line Line allocation,
with the two reserved history arrays still allocated once per 256-row batch.
It also records final full Unit and D17, live flood tails and outstanding gates.

October 11 merge follow-up: the [final validation](https://github.com/noah-qin/Corta/blob/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs/test-results/2026-10-11-merge-validation.md) corrects flood sampling before teardown, records three passing sustained default-driver pairs and a final-source check, matches scripted input cadence across power modes, withdraws no-sync, and attributes the three-second idle timer to Apple AGX deferred GPU setup. Historical negative results above are retained with their method limits; absolute zero process wakeups and an unperformed human panel observation are not claimed.

#### Region scroll that does not grow with its height (#547, 2026-11-11)

A scroll region taller than what lies outside it used to be rotated in place,
so each scrolled line cost O(region height). `ScreenLines.rotate` now turns the
whole ring and puts back only the rows above and below the region.

November 11, 2026: Apple M5, macOS 27.2, Xcode 27.2 (27B52), Release
optimization, on battery (15% charge, Low Power Mode not checked). Baseline
`2f3f9ec`; `corta-bench --region-scroll` feeds 82-byte LF-terminated lines
with `CSI 1;(rows-1) r` set, best of five runs of 400,000 lines, two
alternating before/after launches (both shown as a range). Battery power and
the run-to-run spread make the figures indicative; the shape is what the
change is for.

| Rows | Before, ns/line | After, ns/line |
| ---: | ---: | ---: |
| 25 | 295–319 | 125–139 |
| 50 | 457–663 | 126–136 |
| 100 | 819–870 | 131–144 |
| 200 | 1,583–1,807 | 135–146 |

The change touches no rendering code. The Release performance tests still
pass; their figures were not compared against a baseline here, and
`vtebench` and a launched app were not run.

### 5.15 Memory and core optimization (#286–#289, 2026-10-11)

The same-machine before/after record, codec experiment, Unicode corpus,
parser profile, stage gates and verification limits are in
[test-results/2026-10-11-memory-core-optimization.md](https://github.com/noah-qin/Corta/blob/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs/test-results/2026-10-11-memory-core-optimization.md).
Run `corta-bench --unicode`, `--compression`, `--memory-only`,
`--search-only --compressed`, `--reflow-only --compressed` or `--cold-history`
for the new drivers. `--unicode` defaults to five measured samples after
one warmup per mode; `--unicode-samples N` selects 1–20 samples. Maintenance runs during ingestion in the memory driver;
`--cold-history --deferred` demonstrates allocator high-water retention when
compression is postponed until the entire uncompressed history exists.

The SIMD parser differential test has a scalar `advance` reference and
random feed boundaries. `CORTA_DIFFERENTIAL_CASES=1000000 swift test
--package-path CortaTerminal --filter ParserSIMDTests` runs the acceptance load.
The four-pane 400×120 CPU gate has one render target per pane. GPU cell
expansion depended on #284's render thread, which was removed (D04), so
that stage was never taken; these figures do not approve it. Row-relative
instance positions and shared ASCII atlases failed their benefit gates and
were not adopted.

### 5.16 Shared images, render ownership and idle energy (#291/#284/#290, 2026-10-11)

[Implementation, measurements and acceptance limits](https://github.com/noah-qin/Corta/blob/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs/test-results/2026-10-11-render-image-energy.md)
record three large-image decode/texture rounds, full-UV sampling, reader QoS
throughput/backpressure, real cursor handoffs and a stalled rendering A/B.
The opt-in render thread's
[final validation](https://github.com/noah-qin/Corta/blob/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs/test-results/2026-10-11-render-final-validation.md)
improved the steady and stalled A/B p50/p95/p99 and held 1/2/4-pane flood
interval p99 at 16.67 ms on the 60 Hz display, but never showed a power
saving; it was removed on 2026-10-14 (DECISIONS D04).
The unchanged helper sandbox now receives an inherited
anonymous mapping and emits only an eight-byte header. The
[follow-up measurements](https://github.com/noah-qin/Corta/blob/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs/test-results/2026-10-11-followup.md) record actual
Kitty payload-to-glass latency/footprint and real Swift-build/find CPU/wakeup
proxies. Those proxies do not establish a power saving.

### 5.17 Full screen without the compositor (#285, 2026-10-13)

A drawable a Metal 4 command buffer wrote is never presented directly to the
display, on macOS 27, whichever queue presents it: the window server
composites it, a frame later. Copying the Metal 4 frame into the drawable on
a classic `MTLCommandQueue` lifts that. So a full-screen window with one pane
renders into a staging texture and presents by copy
(`Metal4Backend.presentsByCopy`), and drops its canvas corner mask; nothing
visible changes. Windowed and split panes keep the plain Metal 4 path.

On macOS 26 *every* window presents by copy: that system's WindowServer
was seen to abort while compositing a drawable presented from the Metal 4
queue ([#380](https://github.com/noah-qin/Corta/issues/380)). macOS 27 and
later keep the full-screen-only behaviour measured below.

What the copy costs on macOS 26, measured on the affected Mac (M4 Pro,
Xcode 26.2) as an alternating A/B in one optimized build: 60 full rebuild
frames per path into a 2940×1846 texture, to GPU completion. Direct averaged
**0.358 ms** (p50 0.345, p95 0.398); by copy **0.555 ms** (p50 0.558, p95
0.616), about **0.20 ms** more per rendered frame, plus one staging texture
per pane (about 21.7 MB at that size). Composition, keypress-to-glass latency
and energy are not included and have not been measured on macOS 26. An idle
pane submits no frames, so it pays nothing.

Measured on the M5 Air's built-in 60 Hz panel, Benchmark `-O`, full screen,
one pane:

| Method | today p50 / p99 | by copy, direct p50 / p99 |
| --- | --- | --- |
| a person typing, in-app `keypressToPresent` (3 runs each) | 64.3–67.6 / 153.6–179.7 ms | 49.1–50.8 / 82.9–84.2 ms |
| Typometer, 600 samples each | 57.0 / 73.6 ms | 50.5 / 67.2 ms |

A person typing gets a frame back at the median and half the tail: the
display link's lead drops from three frames to two once the surface is
presented directly. While Typometer captures the screen the lead stays at
three frames, so its gain, ≈ 6.5 ms at every percentile, is the compositor
pass alone. Under XCUITest the frames are rejected for direct presentation,
so an XCUI run cannot measure this. The copy costs ≈ 0.8 ms of GPU round
trip a presented full-screen frame (`measurePresentByCopyCost`); D17's
windowed figure did not move (0.37–0.39 ms against main's 0.40–0.57 ms,
battery, alternated). The
[record](https://github.com/noah-qin/Corta/blob/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs/test-results/2026-10-13-direct-fullscreen.md) has the method (Metal
System Trace's *Direct to Display* column), the probe that isolated the
Metal 4 blocker, every run and what was not verified.

### 5.18 Search and reflow without per-cell work (2026-10-02)

For a fresh core measurement, build `corta-bench` in Release and run
`corta-bench --reflow-sample` in a new process per sample. It narrows a
120-column grid with 100,000 history rows to 80 columns. Use
`--default-history` for 10,000 rows, `--grow` for 140 columns, or
`--short`, `--mixed`, `--repeat` and `--panes` for the other workloads.
Interleave revisions in ABBA order with the same scheduling policy.
Record both peak RSS and physical footprint after compression and five
seconds later. This measures core resize work and excludes presentation.

Reflow prunes only on shrink with more than 10,000 retained history rows.
The plain search delay instead uses cumulative rows pushed. It is 40 ms
on quiet terminals up to 10,000 pushes and 150 ms for longer histories,
recent output or regex. Background refreshes remain paced at 250 ms.

Since 2026-11-06 a reflow runs outside the session's lock, so these figures are
how long `SIGWINCH` and the reader wait, not how long a frame does; frames draw
the old size meanwhile (§5.22).

An ASCII query keeps a cell-based path for scalars whose case folding
cannot match ASCII; combining and format scalars, and ASCII folds, keep the
full Unicode match. Reflow reserves row capacity and reuses its scratch
cell and row-start arrays across logical lines. `corta-bench`, release, two
alternating rounds each against `main` (`0af9fa9`), no build beside them:

| Benchmark | main | change |
| --- | --- | --- |
| Reflow, 100k lines, 120 → 80 columns | 92.7 / 92.3 ms | 48.1 / 48.4 ms |
| Search, 100k lines, ASCII scrollback, warmed p50 | 25.7 / 25.1 ms | 25.5 / 25.8 ms |
| Search, 100k lines, non-ASCII scrollback, ASCII query, p50 | 450.9 / 449.1 ms | 27.4 / 27.6 ms |

The frame path did not move (D17 averages 0.840–0.913 ms on both sides).
Apple silicon MacBook Air, macOS 27.0.1, Xcode 27.0 (27A266a).

### 5.19 Coverage off, inlined cell reads, allocation-free clusters (2026-10-14)

Three changes, measured together against the tree before them with
coverage already off on both sides (§5.8):

- **No coverage counters.** The test plans set `codeCoverage` false.
- **The renderer's cell reads inline.** The app builds the core as a
  module of its own without cross-module optimisation, so the per-cell loop
  called `Line`'s subscript and `count` and an addressor for every
  `CellAttributes` flag it tested — about ten calls a cell. Those members are
  `@inlinable`, the ASCII glyph hit is an inlined load from a table in a
  `let` buffer (no exclusivity check, no prologue), and the instance arrays
  are `ContiguousArray`.
- **A grown grapheme cluster is found without building its array**
  (`GraphemeTable.intern(extending:base:with:)`): steady emoji, flag and
  accent output allocated about twice per combining scalar.

`InstanceUploadBenchmarkTests`, CPU-only p50, three alternating Benchmark
rounds on the M5 Air (macOS 27.0.1, Xcode 27.0), the machine otherwise in
use:

| Scenario | Before | After |
| --- | --- | --- |
| Full rebuild | 0.067–0.074 ms | 0.037–0.050 ms |
| Every row redrawn | 0.058–0.064 ms | 0.036–0.041 ms |
| Full rebuild, block elements | 0.063–0.065 ms | 0.058–0.059 ms |
| Typing (one row) | 0.011–0.016 ms | 0.011–0.017 ms |

D17's average, which waits on the GPU, stayed inside its spread
(0.327–0.396 ms before, 0.273–0.351 ms after). Splitting the renderer's long
methods afterwards measured within noise of this (full rebuild p50
0.036–0.041 ms on both sides).

Two tests now hold the allocation figures the M6 work found by hand:
`HotPathAllocationTests` (core, `-c release` in CI) requires zero heap
allocations from parse to grid for ASCII, SGR, cursor and erase sequences,
wide text and grapheme clusters, and only arena growth when scrolling into
history; `RenderAllocationTests` (Release plan) requires a frame's
allocation count not to grow with damage. Metal's own bookkeeping makes
that count drift between 17 and 20 a frame, so the check allows 16 over the
idle frame — one allocation per row would add 40.

### 5.20 A large image decoded outside the session lock (2026-10-21)

The reader feeds under the session lock, and every frame takes that lock for
its bell, synchronized-output and snapshot reads. A Kitty transmission's
last chunk used to decode inside the feed — base64, then zlib, over up to
64 MiB — so the frame waited out the whole decode, on the main thread every
window shares. Now `Terminal.feedDeferringImageDecode` stops the feed right
after a transmission of 64 KiB of base64 or more, the session decodes it with
the lock released, and the next acquisition stores, places and answers it
before feeding on: no byte after the image is applied before it, so the
placement, the cursor and the reply are the ones an inline decode gives
(`KittyGraphicsDeferredDecodeTests`). A clear, resize or reset the user makes
in the pause applies first, as if it came a moment earlier; after a RIS the
image is answered but not stored. The decode stays charged to the image
budget while it runs.

`corta-bench --image-stall`: a 3840×2160 RGBA image, `o=z`, in 128 KiB
chunks (32 MiB of stream) through `/bin/cat` and a real PTY, a
`.userInteractive` thread reading the bell and a snapshot at 240 Hz.
Release, alternating builds:

| | p95 | max |
| --- | --- | --- |
| Decoded in the feed | 0.007–0.867 ms | 110.2–112.9 ms |
| Decoded outside the lock | 0.006–0.007 ms | 0.008–1.256 ms |

`--unicode` feed throughput did not move (ASCII 323–329 MiB/s, CJK
85.9–86.7 MiB/s on both sides). Apple M5, macOS 27.0.1 (26A434),
Xcode 27.1 (27A9275), on AC power.
### 5.21 First draws of CJK text bounded by time (2026-10-21)

A glyph not yet in the atlas is shaped and rasterised on the main thread.
The per-frame cap was 1024 such shapes, taken to be about 20 ms; a Han
character's first draw costs Core Text 40–60 µs at Retina 14 pt, most of it
loading the outline (a second draw of the same glyph costs ~2 µs), so a page
of new CJK text held every window for 50–90 ms — on a new pane, a zoom step,
a first `cat` of a document.

Now the time spent shaping is counted, around each shape alone, in a ledger
every atlas shares, and a frame begins no new shape once 8 ms of it is spent
(`TerminalRenderer.shapingTimePerFrame`). The ledger restarts with each
display refresh — `FrameScheduler` notes the display link's target timestamp
— so the panes drawing in one refresh share one budget and each refresh gets
a fresh one. A frame always gets one shape. The rows that lost a glyph are
marked and rebuilt alone on the frames `onGlyphsDeferred` asks for. A fill-in
that evicts the atlas once (a page that was nearly full) keeps going; a
second eviction in the same fill-in means the content overflows the atlas,
and it stops until output asks again.

A 30×100 screen of 1,500 Han characters the atlas has not seen,
`updateInstances` per refresh until nothing is deferred, three blocks of
characters, Debug test host:

| | Frames to fill | Worst frame | Total |
| --- | --- | --- | --- |
| 1024 shapes (before) | 2 | 52.3–56.3 ms | 76.7–81.0 ms |
| 4 ms per pane, every row rebuilt per deferred frame (first try) | 23–24 | 5.2–5.6 ms | 104.1–109.1 ms |
| 8 ms per pane, every row rebuilt (second try) | 11–14 | 9.2 ms (one 18.0 ms) | 92.8–128.0 ms |
| 8 ms per refresh, shared, deferred rows only (chosen) | 9–10 | 9.3–10.3 ms (one 15.5 ms) | 79.1–83.5 ms |

Four panes each showing such a page in the same refreshes fill in over 37
refreshes, the worst 13.8–14.3 ms; with a budget per pane that refresh would
have cost four.

In the launched Debug app (`CORTA_RENDER_METRICS`, a scratch `ZDOTDIR` whose
shell prints 30 rows of new Han text at launch), the slowest `cpuFrame`s were
86.8 / 90.1 ms before and 14.9–15.6 ms after, every other frame ≤ 13.1 ms.
D17 stayed inside its spread (0.646 / 0.721 ms against 0.657 / 0.697 ms).

A page now appears over about 80 ms rather than after one long frame; a 4 ms
budget doubled that for a stall a dropped frame already hides. Holding ⌘= over
CJK text resets the atlas each step, so each step fills in rather than
stalling. Apple M5, macOS 27.0.1 (26A434), Xcode 27.1 (27A9275).

### 5.22 Paste, reflow and image peaks off the main path (2026-11-06)

Apple M5, Xcode 27.2, release core probes, before and after on the same run with
other builds running beside them (load average 25–65): compare within a row, and
do not quote them as absolutes.

| Measurement | Before | After |
| --- | --- | --- |
| Paste risks, sanitise and chunk: 1 / 4 / 16 MiB of plain log | 1.12 / 4.72 / 20.8 s, on the main thread | 0.011 / 0.042 / 0.188 s, off it |
| The same, text with `\|`, `sh`, `sudo` and `rm` in every line | 1.44 / 5.99 / 18.7 s, on the main thread | 0.26 / 1.11 / 4.93 s, off it |
| Frame snapshot during a 100k-line reflow, p95 / p99 / longest | 154 / 219 / 417 ms | 0.006 / 0.014 / 1.2 ms |
| Process peak across those resizes | 501–585 MiB | 503–543 MiB |
| Process peak decoding a 61 MiB raw image through a session | 313 MiB (5.1×) | 150 MiB (2.5×) |
| 4 MiB of OSC 133 prompts at `command-history-limit` 512 / 10000 | 0.62 / 12.1 s | 0.12 / 0.12 s |

The snapshot row is 60 resizes 100 ms apart with a snapshot every 8 ms, as a frame
would ask; `SIGWINCH` still waits for the reflow. A loop snapshotting with no gap
holds so many old grids alive that it showed 1106 MiB, which no frame does.

**Reading the pasteboard before the size check (2026-11-09).** ⌘V reads the
whole string, then refuses one over `Paste.maximumBytes` (64 MiB). Read from
another process — as ⌘V reads what another app copied — on Apple M5, Xcode
27.2, macOS 27.2, a private named pasteboard, one run each:

| Text on the pasteboard | `string(forType:)` + UTF-16 count | `data(forType:)` | `types` |
| --- | --- | --- | --- |
| 64 MiB | 15–35 ms | 12.5 ms | < 0.1 ms |
| 128 MiB | 31–47 ms | 10.3 ms | < 0.1 ms |

Under the ~50 ms a frame-visible stall needs, and AppKit offers no size for an
item without copying its data (`types` names it; `data(forType:)` is the copy),
so the read stays on the main thread — `NSPasteboard` is not safe to read from
another. A paste over the threshold is now also cut into its chunks off the
main thread, with its scan, for the `?2004` encoding it was judged under.

### 5.23 Non-ASCII text without a per-byte decoder (#548, 2026-11-12)

A complete, well-formed two-, three- or four-byte sequence that is already in the
slice being parsed is decoded in place (`Parser+UTF8Run.swift`) and the parser
stays in ground; any malformed, cut-off or control-interrupted sequence still goes
byte by byte through `UTF8Decoder`, so U+FFFD reporting and reads split anywhere
are unchanged (`UTF8ParseLoopTests` compares whole, cut and one-byte feeds,
every malformed class and a seeded random sweep). `displayWidth(of:)` answers the
Basic Multilingual Plane from a 64 KiB table built once from the range search.

`corta-bench --unicode` (release, 72-cell lines, 5 samples after one warmup),
Apple M5, macOS 27.2, Xcode 27.2, **on battery**; the old and new binaries run
alternately, three rounds, and the table gives feed throughput (MiB/s), the
middle of the three:

| Corpus | Before | After | Factor |
| --- | ---: | ---: | ---: |
| ASCII | 305 | 305 | 1.0 |
| CJK | 97 | 144 | 1.5 |
| Box drawing | 88 | 163 | 1.9 |
| Accented Latin | 125 | 156 | 1.25 |
| Emoji | 82 | 133 | 1.6 |
| AI CLI | 147 | 198 | 1.35 |

Parser-only throughput, which has no grid behind it, moved much more (box drawing
220 to 1,441, accented Latin 452 to 1,056, CJK 222 to 796): the decoder was the
parser's cost, and the grid write the rest. The grid write is now what is left,
which is why the feed factors are smaller. Parser-only ASCII read 722 before and
631–692 after, inside a spread that wide in both (391–745 across runs); the ASCII
grid and feed figures did not move.

Not done: `vtebench`'s `unicode` case against the built app, the `esctest` rate,
the D17 frame-CPU baseline and a launched-app check (D14); the cluster-join skip
in `Grid.write` the issue also suggests is not part of this change.

### 5.24 Searching for non-ASCII text over ASCII history (#521, 2026-11-12)

A query with a scalar that stays non-ASCII under case folding and canonical
decomposition (a CJK ideograph, a full-width letter, `é`) cannot equal any text
made only of ASCII, so `Search.find` reads such a line with the ASCII reader it
already had, finds no non-ASCII cell and moves on, and builds a `String` only for
a line that holds non-ASCII text. The Kelvin sign, U+037E and ligatures fold or
decompose to ASCII and keep the old path, as do queries made only of combining,
format or control scalars. `SearchNonASCIIQueryTests` compares the result with a
`String` comparison on every logical line for mixed lines, full-width forms,
queries that fold to ASCII, combining and joiner scalars, and wrapped wide
characters.

`corta-bench --search-only --compressed` (release core, 120 columns, an 80-cell ASCII
log line repeated, cold scrollback compressed, match cap 5,000), Apple M5,
macOS 27.2, Xcode 27.2, on battery; the old and new binaries run back to back,
steady runs of five:

| History | ASCII hit | ASCII miss | CJK miss, before | CJK miss, after |
| --- | ---: | ---: | ---: | ---: |
| 10,000 lines | 2.4–2.8 ms | 2.5–4.8 ms | 70–75 ms | 1.8–2.1 ms |
| 100,000 lines | 1.2–1.5 ms | 23–30 ms | 692–735 ms | 18–19 ms |

A CJK query over ASCII history is now within the 2× of an ASCII query that finds
nothing that #521 asks for. Plain search keeps no time budget: at 19 ms over
100,000 lines the 250 ms re-sweep under a streaming bar is no longer a core held
busy, so it gets no bounded-slice treatment. A history of CJK or mixed lines still
takes the `String` path on every line, as before; this change is for the ASCII
logs most scrollback is.

### 5.25 What a line's storage reserves (#537, 2026-11-12)

The issue's diagnostic grew a bare `ContiguousArray<Cell>` one append at a time and
found 158 cells of capacity for 120, 57 MB of slack over 100,000 rows. That is how
the standard array grows, not how a row reaches history: `Scrollback.push` copies a
line's trimmed cells into a batch's shared arena, so no row keeps its own capacity.
`corta-bench --footprint` now measures the real structures, for 100,000 lines of
120 columns:

| What | Held | Reserved |
| --- | ---: | ---: |
| The 50 live screen rows | 91 KiB | +7 KiB (8 %) |
| Uncompressed history, plain text | 185,846 KiB | +1,853 KiB (1.0 %) |
| Uncompressed history, a 256-colour SGR on every line | 93,704 KiB | +6,379 KiB (6.8 %) |
| Compressed history before this change | 3,264 KiB | 95,027 KiB (28×) |
| Compressed history after this change | 3,264 KiB | 3,738 KiB (1.15×) |

The slack was in the compressed buffers: LZ4 was given half the raw size to write
into and a log line packs to about 1.5 % of it, so each batch kept a buffer 28 times
what it held, with the pages it had written staying resident. The buffer is now
copied to its own size (a memcpy of about 3 KiB per 256 rows, off the session lock).
No allocation is added per character or per frame, and a live row is not touched:
reserving a row to the column count would trade a rare growth step for a larger
allocation on every row, to save the 8 % of 50 rows.

`corta-bench --memory-only` at 100,000 lines of the plain ASCII corpus, Apple M5,
macOS 27.2, Xcode 27.2, release, old and new binaries alternated, four runs each:
memory added by the history 9.0 / 11.8 / 16.1 / 16.7 MB before, 3.1 / 7.5 / 7.5 /
7.5 MB after (a standalone run varies with what the allocator had cached; the
reserved bytes above are exact). Core feed throughput did not move (278 MiB/s
after, 284 before, on a run in which neither was alone on the machine).

### 5.26 CJK ideographs written as runs (#536, 2026-11-12)

The parser finds a run of two or more whole three-byte sequences in CJK Unified
Ideographs (U+4E00–U+9FFF) in the ground state and hands it to the grid in one call
(`printCJK`, as `printASCII` does for ASCII). Every scalar of the block is width 2,
a letter, never combining, concealing, a control or East Asian Ambiguous
(`CJKRunTests` checks all 20,992). `Grid.writeCJK` sends the first scalar the
ordinary way, since it may continue a ZWJ cluster, then writes whole pairs that fit
the row with one growth and one buffer borrow (`Line.overwriteIdeographs`),
blanking only the pair halves at the two ends that the old per-pair path would have.
A pending wrap, the last column, insert mode, autowrap off and a one-column screen
take `write` for the scalar, as they always did. A run at the borrowed span's end
that is cut off, or not well formed, ends the run, so reads split anywhere match.

`corta-bench --unicode` feed (MiB/s), release, Apple M5, macOS 27.2, Xcode 27.2, on
battery; old and new binaries alternated, three rounds, the three results:

| Corpus | Before | After |
| --- | ---: | ---: |
| CJK | 144–147 | 245–246 |
| AI CLI | 199–201 | 218–224 |
| ASCII | 297–312 | 302–308 |
| Box drawing | 163–171 | 163–171 |
| Accented Latin | 159–162 | 156–163 |
| Emoji | 127–139 | 129–137 |

The first version of the run detector was inlined into the parse loop and made every
other corpus 15–25 % slower (box drawing 170 to 135, emoji 137 to 105, accented
Latin 161 to 122); out of line, behind a lead-byte test, they are level. A corpus
that is not CJK pays two compares per multi-byte sequence for it.

Not done: the D17 frame-CPU baseline (nothing in the render loop changed), a
`vtebench` run and a launched-app check. The core's CJK feed is still about 70 % of
ASCII's; what is left is the per-cell write and the pen lookup.

### 5.27 What a pane's memory is made of after heavy output (#526, 2026-11-12)

One run on the maintainer's Mac measured 141 MB above a fresh window after three
kinds of output, against about 11 MiB in the table above. The 11 MiB is what the
*history* adds for 100,000 lines of 120 columns; it was never the pane's footprint
after a flood. `corta-bench --flood-memory` feeds the three floods the issue names,
64 MiB of ASCII log, 64 MiB of CJK log and 400,000 lines of 256-colour,
true-colour and bold/underline SGR (29 MiB), each twice, into a 100,000-line
terminal in 16 KiB reads, compressing as the session does (`--compress-every N`
reads, default 4), and prints the process footprint after each pass.

Core only (no window, atlas or GPU), Apple M5, macOS 27.2, Xcode 27.2, release;
footprint added since the empty terminal, MB, two runs each, old and new binary
alternated:

| After | Before #537 (main at 38f8326) | After #537 |
| --- | ---: | ---: |
| two ASCII floods | 78–79 | 20 |
| plus two CJK floods | 121–124 | 26 |
| plus two SGR floods | 123–126 | 40 |

The 123–126 is the size of the 141 MB the issue saw (an earlier variant of the probe that held its corpora in memory read 139–142). Most of it was the compressed batches
reserving 28 times what they held (§5.25); with that fixed the history holds 7.2
MB after the ASCII floods, 3.5 MB after CJK and 9.6 MB after the SGR file, and
reserves 7.7 / 4.0 / 11.3 MB. The dense SGR lines do compress worse than the plain
log (9.6 MB against 7.2 for the same 100,000 lines, 1.3×) but not by an order of
magnitude: they are the largest single contributor to the 40.

What the 40 MB is made of, from the same runs: the history (up to 9.6 MB held,
1.7 MB reserved beyond that), the 50-row screen (0.1 MB), and the rest, about
25–30 MB, is memory malloc has freed and not returned (`malloc_zone_statistics`:
the zone's allocated bytes minus its in-use bytes; `malloc_zone_pressure_relief`
returned none of it). It depends on how much uncompressed history exists at once:
compressing every 2 reads gave +17–21 MB after the ASCII floods, every 16 reads +25 MB
and every 64 reads (a megabyte) +172 MB, with the same history afterwards. The session compresses as
batches seal, which is the first case.

The application, ad hoc signed Release build, `CORTA_STAGE_DIR` with
`scrollback-lines = 100000`, a shell script as `$SHELL` that waits and then `cat`s
each file twice, `footprint` and `vmmap -summary` on the process after each; the
window was not watched while it ran, so the glyph atlas and drawables saw no
sustained drawing:

| Physical footprint, MB | Fresh | after ASCII | after CJK | after SGR and idle |
| --- | ---: | ---: | ---: | ---: |
| before #537 | 31.3 | 61.4 | 84.4 | 84.4 |
| after #537 | 31.7 | 48.2 | 55.5 | 55.5 |
| of which `MALLOC`, before / after | 18.5 / 18.8 | 48.5 / 35.3 | 71.5 / 42.8 | 71.5 / 42.8 |

Every megabyte of the growth, 53.1 before and 23.8 after, is in `MALLOC`; the other
regions I read (the 4.5 MB `IOSurface` and `IOKit`) did not move. So the 141 MB was
the core's compressed batches plus allocator retention, not the atlas or the GPU
buffers, as far as an unwatched window can say; a run with the window visible
and the CJK flood drawn was not made, and the issue's fresh window (54–56 MB)
is larger than this one (31 MB), so its absolute figures are not comparable.

The 25–30 MB the allocator keeps is addressed in §5.28.

### 5.28 Compressed history in chunks, not small blocks (#526, 2026-11-12)

§5.27 left 25–30 MB that malloc had freed and not returned, and
`malloc_zone_pressure_relief` gave back none of it, also not with a goal of 1 GiB or
after five idle seconds. `vmmap` and `heap` on the probe showed why: every live
object was in the allocator's *small* zone, 387 compressed batches of 28 KiB beside
392 row indexes of 3.5 KiB, and that zone also served the half-megabyte arena and
245 KiB encoder buffer each batch used for a moment. A freed hole in it cannot hold
a block of a different size, and history changes its block size as the text does (a
log packs to 3 KiB a batch, CJK to 9, colour codes to 28), so the holes stayed
resident, dirty, beside 13 MB of live data.

Compressed batches now sit in one-megabyte chunks of their own mapping
(`CompressedChunk`), appended in arrival order. History drops its oldest batches
first, so a chunk is unmapped whole when its last batch leaves. The encoder writes
into a mapping of its own too, instead of a 245 KiB `malloc` block, and the exact
bytes are copied out. Chunks share their fill mark between copies of a scrollback (a
suspended screen and the live one), so no two copies are handed the same bytes.
Recycling the emptied arena for the next batch was tried and changed nothing, so it
is not in.

The encoder's mapping was first made and unmapped for every batch, which a 64 MiB
`y` flood with compression showed as a zero-fill fault and an unmap per 256 rows:
system time 0.40–0.98 s against 0.02–0.08 s before chunks, and 2.5 G more
instructions (2 %). A pool of up to four mappings, each taken by one encoder at a
time (`EncodeScratch`), brings the instructions back to the figure before chunks
(116.9 G) and the system time to 0.10–0.11 s. Filling a new chunk still faults its
pages in once, which `malloc` reusing freed blocks did not: cycles for that flood
are about 5 % above the figure before chunks, the price of returning the memory.

Footprint added since the start, the three floods of §5.27, Apple M5, macOS 27.2,
Xcode 27.2, release:

| Measurement | main (after #565) | chunks |
| --- | ---: | ---: |
| Core probe, after the dense SGR floods (2 runs each) | 38–41 MB | 26–28 MB |
| Application, ad hoc Release, window on screen, after the ASCII floods | 54.3 to 125.5 MB (+71.2) | 54.9 to 65.8 MB (+10.9) |
| the same, after the CJK floods | 136.5 MB (+82.2) | 74.2 MB (+19.3) |
| the same, after the SGR floods and 20 s idle (one run each; see below) | 136.5 MB (+82.2) | 74.2 MB (+19.3) |

The window was on screen this time, which the run in §5.27 was not: its fresh
footprint, 54–55 MB, is the issue's 54–56 MB. That single run of the chunked build
is the low end, though: its GPU regions did not grow. Three more runs of each
build on AC power (a41f1ae against 639b2c8, the build before #565), `vmmap -summary`
before and after the three floods and 20 s idle:

| Build | fresh | after | added |
| --- | ---: | ---: | ---: |
| 639b2c8 | 54.4 / 53.2 MB | 272.5 / 252.3 MB | +218 / +199 |
| a41f1ae (#565, #569, #571) | 53.3 / 54.4 / 53.2 MB | 116.3 / 131.0 / 108.3 MB | +63 / +77 / +55 |

By region, in a41f1ae: `IOSurface` +15.9 MB and `IOAccelerator` +3.1 MB, the
drawables and the glyph atlas after the CJK flood, the same in both builds; the
compressed history chunks (`Untagged`) +10.2 MB; `MALLOC_SMALL` in use +11–15 MB; and
`MALLOC_SMALL (empty)` +11–37 MB still kept by the allocator from elsewhere in the
application, against +129 MB before. That last part is what is left to attribute.
What is left in the core probe, about 9 MB of the 27, appears in the first megabyte
of input and does not grow with it; it was not attributed either.

### 5.29 CJK history lines ruled out by their row index (#521, 2026-11-12)

§5.24 made a CJK query over ASCII history cheap and left history that is itself CJK on
the `String` path: every line was built as text to learn that it lacks the word.
The scrollback's row index already lists each row's distinct non-ASCII scalars
(the plane `Search` reads for ASCII queries), so for a query that names CJK Unified
Ideographs a history line is skipped when its rows do not hold all of them. A line is
never skipped when it cannot be sure: a row with a grapheme cluster, or with a
compatibility ideograph (U+F900–FAFF, U+2F800–2FA1F), which is canonically equivalent
to a unified one the query may name. `SearchNonASCIIQueryTests` compares the result
with the `String` comparison on every line, including both directions of that
equivalence, a combining mark after an ideograph, and wrapped lines.

`corta-bench --search-only --compressed`, history of 80-cell CJK lines, one in 1,000
holding `状态` (release core, Apple M5, macOS 27.2, Xcode 27.2, on battery, five runs):

| History | Query | Before | After |
| --- | --- | ---: | ---: |
| 10,000 lines | absent | 93–100 ms | 1.4 ms |
| 10,000 lines | in 10 lines | 93–97 ms | 2–3 ms |
| 100,000 lines | absent | 998–1,129 ms | 9–11 ms |
| 100,000 lines | in 100 lines | 982–1,053 ms | 17–23 ms |

A line that does hold the ideographs still takes the `String` path, and so does a
query with none (a kana or Hangul query, for instance): those are not helped.


### 5.30 Where the session lock, a title change and the image caps stand (2026-11-18)

A survey of what is left, not a change: no code moved. It records three limits
measured in the app and the shapes of output that were checked and found sound, so
the next measurement starts from them. The figures below are the ones measured on
2026-11-18 and stay as the record. What was fixed afterwards, and the figures after
the fix, are in "Fixed since" at the end of this section.

**A lock slice is bounded in bytes, not in time.** *Fixed: DECALN (#601) and the
slice's time (#603); see "Fixed since".* The reader feeds the terminal in
16 KiB slices under the session lock (§2.1), and the main thread takes that lock
several times a frame: `takeFrameState`, the grid snapshot, `takeProgramSignals`,
the title's read. A sequence a few bytes long that does work proportional to the
grid makes a slice long. Core time for one slice filled with one sequence (release,
best of 3):

| Sequence | 50 × 200 | 120 × 400 |
| --- | ---: | ---: |
| `ESC # 8` (DECALN) | 374 ms | 1,838 ms |
| `SGR 41` + `ED 2` (erase with a background colour) | 12 ms | 57 ms |
| `ESC c` (RIS) | 16 ms | 18 ms |
| Every other sequence tried (scrolls, insert and delete, alternate screen, tabs, `REP`, Kitty delete, palette) | under 2 ms | under 4 ms |

DECALN is the outlier because `Grid.alignmentDisplay` writes each cell through
`write(_:)`: 67 µs for a 50 × 200 screen, three bytes of input. In the app a
256 KiB file of it held a 50 × 200 window for 8.7 s in front (frame CPU median
29 ms, worst 81 ms; frame interval median 46 ms against 16.7 ms) and 10.3 s behind
another application (worst frame 490 ms, worst interval 806 ms); a sample of the
main thread found it waiting on the session lock for nearly all of that time. The
erase and RIS floods did not hold the main thread at 50 × 200 (worst frame 6.6 ms
and 3.1 ms); 120 × 400 was measured in the core only.

**A window title change costs the main thread about 5.5 ms in front, 2.5 ms
behind.** *Reduced by #605, #614 and #615, to about a point over the floor without titles; see "Fixed since".* A title set 20 times a second (`OSC 0`) kept the main thread 11 % busy in
a key window, against a frame CPU median of 0.54 ms for a two-byte spinner at the
same rate; a frame that carried a title change had a median of 3.0 ms.
`PaneWindowTitle.apply(fromOutput:)` sets `NSWindow.title` on every output batch
that changes it, and the titlebar's layout and layer commit are most of the cost.
The tab strip's own refresh is already held to once in 100 ms
(`TerminalWindowController.refreshTabStripSoon`); the window's title is not.

**The image caps were about 2 GB, and are now 1 GB.** Twelve panes each sent twenty
1024 × 1024 RGBA images (960 MiB of pixels in all) under the previous ceilings:
physical footprint 1,952 MB. The pixel budget (`ImageMemoryBudget`) and the
texture budget (`GlobalTextureBudget`) are separate ceilings and both were
reached at 1 GB. Each is now 512 MB. That measurement is the old caps working
as written; it is recorded because the sum is what a user sees.

**Checked and sound.** In the app, one 50 × 200 window, 60 Hz in front:

| Output | Result |
| --- | --- |
| ASCII, 256 MiB | frame CPU median 0.21 ms, worst 2.5 ms, no interval over 16.7 ms |
| Every CJK ideograph, Hangul syllable and extension-A ideograph, then three weights | first draws 8.4 ms median, 9.4 ms worst, no interval over 16.7 ms |
| Emoji blocks, then 200,000 distinct grapheme clusters | 10.0 ms median, 14.0 ms worst, no interval over 16.7 ms |
| At a prompt, 20 s | no CPU time, under one wakeup a second |
| One line a second / a spinner at 20 Hz, behind another application | 0.4 % / 2.6 % of a core |

The first-draw frames fit a 60 Hz frame and exceed the 8.3 ms of a 120 Hz one; no
120 Hz display was measured. Twelve panes in three windows, flooding at once,
behind another application: 64 MiB of ASCII to each pane (768 MiB in all) took
2.9–4.1 s a pane with a worst frame of 1.4 ms, and a mixed flood of true colour, CJK and emoji with a worst frame of
8.6 ms. In the core, growth stayed linear through 400,000 distinct hyperlinks,
1,600,000 distinct grapheme clusters, 400,000 command cycles, 40,000 Kitty images
and 40,000 placements of one image, and a repeat count of 2,147,483,647 cost no more
than a clamped one for every sequence that takes one. Malformed UTF-8 (a run of
`0xFF` or `0x80`) feeds at 41 MiB/s against 552 MiB/s for ASCII: each byte draws a
U+FFFD through the full `write(_:)` path (fixed by #607; see "Fixed since").

Apple M5, macOS 27.2 (26B123), Xcode 27.2, on AC power. Core figures from a scratch
SwiftPM package depending on `CortaTerminal` by path, `-c release`; app figures from
the `Benchmark` configuration with `CORTA_RENDER_METRICS`, a staged
`CORTA_STAGE_DIR`, and a script as `SHELL` that writes a prepared file to the
terminal.

#### Fixed since (2026-11-19)

Each fix is measured against `main` just before it, on the same machine (Apple M5,
macOS 27.2, Xcode 27.2). Core figures come from a scratch SwiftPM package with
`CortaTerminal` by path, `-c release`. The pull requests have every run. Another
project's builds and simulators loaded the machine during some of these runs, which
is why several figures are medians of alternating runs.

| Limit (2026-11-18) | Fix | Before | After |
| --- | --- | --- | --- |
| DECALN, one 16 KiB slice at 120 × 400 | #601: one fill a row; a repeat on an untouched screen is skipped | 1,761 ms (50 × 200: 355 ms) | 0.16 ms (50 × 200: 0.12 ms) |
| The same with a byte of output between fills (`ESC # 8 x`) | #601 | 1,479 ms | 90 ms, which #603 then cuts into slices |
| Coloured erase (`SGR 41` + `ED 2`), time a slice holds the lock at 120 × 400 | #603: the next slice halves past 4 ms (to 256 bytes) and doubles under 1 ms | 57 ms | at most 6.9 ms once settled, median 1.9 ms; the first four or five slices still take 64, 32, 17 and 8 ms |
| RIS, the same | #603 | 18 ms | at most 4.4 ms, median 1.6 ms |
| Session throughput, `cat` of 64 MiB of coloured lines | #603 | 127.0 MiB/s | 125.2 MiB/s (−1.4 %) |
| Window title at 20 changes a second, a key window's main thread busy | #605: from output, at most one change in 100 ms, and the last always lands | 9.3–9.5 % | 6.3–7.4 %, against a target of 4 %. About 10 changes a second still land; the floor without titles measured 2.1–4.5 % |
| The same, window title held to 250 ms (6 alternating runs each, machine 70–77 % idle, on battery) | #614: one change in 250 ms; the tab strip keeps 100 ms | 100 ms: 2.8–8.7 %, median 4.6 % | 3.3–6.8 %, median 5.9 %; no titles 2.4–4.8 %, median 2.6 %. `setTitle` samples fell from 10–31 to 9–14, but main-thread commits (tab strip layout among them) stayed; the target is still missed, and #615 profiles the rest |
| The same, a tab whose tooltip alone changed (6 alternating runs each, machine 71–76 % idle, on battery) | #615: the program's title is only the tab's tooltip; a change to it alone sets the tooltip and skips the tab's configure, layout and the strip's colours | #614: 5.9–7.1 %, median 6.2 % | 5.0–5.4 %, median 5.2 %; no titles 3.6–4.7 %, median 4.2 %. Tab and toolbar layout under the commit fell from 14–29 samples to none; what remains is the window title's own text field, four times a second |
| Malformed UTF-8, `0xFF` / `0x80` | #607: a run of bytes malformed on their own is written as a run of U+FFFD cells, identical cell for cell | 26.0 / 33.1 MiB/s | 245.0 / 473.2 MiB/s |
| Foreground group read under the lock for a new wait, 16 members | #608: read outside the lock, stamped before the next slice | reading 202 µs past its cache (38 µs from it); slice under the lock median 154–164 µs | slice under the lock median 18–34 µs |

F13 and the keys above it sent U+F710 and the others as UTF-8 text. That is a
correctness fix, #609, measured as bytes rather than time: F13 now sends
`CSI 25 ~`, or `CSI 57376 u` under kitty's flags.

The pixel and texture budgets are 512 MB each. The 15 fps of a window in the
background is unchanged.

### 5.31 Find in Workspace (#686)

A search takes one pane snapshot at a time. Each visit processes up to
100,000 rows plus the end of a soft wrap. The matcher batches at most
256 single-row lines or one wrap chain, with a shared limit of 16,384
cells. Chains longer than 1,024 rows or the cell budget are skipped and
reported. Cancellation and the clock are checked between batches.

A page has up to 100 matching lines, one hit per logical line, with at
most 256 UTF-8 bytes of excerpt plus a trailing ellipsis per hit.
A query can use up to 512 UTF-8 bytes. A 500 ms slice is shared across
the panes. A completely empty slice can continue up to three more times
per request. A batch in progress may finish after its deadline. Search
Older replaces the page using the remaining cursors.

For a local arm64 macOS test, a staged application compiled with Swift
`-O` ran the workspace search model over four synthetic 80 × 24 grids,
each holding 100,000 history rows. Each grid held one matching ASCII
line at the oldest position and 99,999 identical nonmatching lines.
The timing covers the search request through publication of all four
hits. The memory run also fetched ten dense pages of 100 hits each.

| Fresh process | Oldest matches | Peak footprint increase |
| --- | ---: | ---: |
| 1 | 183 ms | 27.7 MiB |
| 2 | 167 ms | 26.6 MiB |
| 3 | 165 ms | 26.8 MiB |

All four oldest lines appeared on the first request in each run.
Footprint was sampled every 2 ms from a baseline taken after building
the histories. These numbers include process noise and may miss
short-lived peaks. They exclude live shell output and panel rendering.

### 5.32 Hot-path parsing, scrolling, PTY draining and rendering (#714, 2026-12-23)

This batch targets the remaining bottlenecks identified in §5.5's
attribution (`scrolling_*_region`, `sync_medium_cells`, `unicode`, and
live-output lock/memory overhead):

- **Core (`CortaTerminal`)**:
  - Single-buffer-borrow region rotations with bitwise `memmove` for
    single-step shifts (`ScreenLines.rotate`, `shiftLeftByOne` /
    `shiftRightByOne`, `withLine(at:_:)`).
  - Fast-path scanners for simple CSI sequences and ASCII runs
    (`Parser+Runs.swift`), minimal `Parameters.reset()`, zero-allocation
    OSC `1337;File=` prefix checks, guarded subparameter scans, and
    pre-packed `Pen` cell templates.
  - A 64 KiB packed `BMPProperties` lookup table, a `hasZWJInGraphemes`
    gate skipping cluster joins when no ZWJ is present, `writeBMP(_:)`,
    and wide-pair blanking folded into `Line.overwriteWide`.
  - Non-blocking direct PTY reads into the preallocated batch buffer
    without extra `poll(2)` calls between full chunks.
  - `Scrollback.push(borrowing:)`, batched appends, and head-index deque
    eviction replacing `removeFirst()`.
- **Renderer and frame loop (`Corta`)**:
  - `cachedRowMarks: [LineMark]` replacing `cachedLines: [Line]` so live
    rows are never retained across threads (eliminating CoW copies during
    output).
  - A 2048-slot L1 direct-mapped non-ASCII cache (`shapedDirectCache`),
    pre-resolved outline fallback table with BMP direct shaping bypassing
    `CTLine` / `NSAttributedString`, cached `CGColorSpace`, and reusable
    128 × 128 grayscale/colour scratch `CGContext`s.
  - `< U+2500` fast reject in `appendGeometry`, consolidated per-frame
    `session.state` lock acquisition (`takeFrameBundle`), and contiguous
    same-colour background RLE coalescing.
  - An optional `Shaders.metal` gamma LUT was intentionally skipped to
    preserve visual parity on scaled wide glyphs.

**Environment (§5.2):** Apple M5, macOS 27.3 (`26C62`), Xcode 27.3
(`27C47`), Swift 6.4.4 (`arm64-apple-macosx27.3.0`), **on battery power**
(recorded explicitly because §5.2's reference baseline uses AC power).

**Core (`corta-bench --unicode`, `-c release`):**

| Workload | Baseline | #714 | Note |
| --- | ---: | ---: | --- |
| ASCII parser-only | 635.3 MiB/s | **1050.1 MiB/s** | vs 1.7.0 (§5.6) |
| ASCII feed | 286.6 MiB/s | **307.7 MiB/s** | vs 1.7.0 (§5.6) |
| CJK grid | — | **249.0 MiB/s** | new reading |
| CJK feed | 87.4 MiB/s | **223.8 MiB/s** | vs 1.2.0 (§5.6) |
| AI CLI ANSI feed | 133.7 MiB/s | **208.3 MiB/s** | vs 1.2.0 (§5.6) |

`HotPathAllocationTests` (`-c release`) passed 7/7; `corta-fuzz --fuzz
100000 --seed 1 CortaTerminal/Tests/Fuzz/corpus` passed with no crash or
hang.

**App render suite (`CortaPerformanceTests`, `-testPlan Release
-configuration Benchmark`, 7/7 passed in 1.113 s):**

| Benchmark | Result |
| --- | --- |
| 120 × 40 full rebuild | p50 **0.317 ms**, p95 **0.566 ms** |
| 4 × 400 × 120 one-row dirty | p50 **0.154 ms** |
| 4 × 400 × 120 full rebuild | p50 **3.777 ms** (< 4 ms gate) |
| `RenderAllocationTests.allocationsPerFrame` | passed (zero steady-state frame allocations) |
| `InstanceUploadBenchmarkTests` (p50) | typing **0.011 ms**, scroll **0.011 ms**, region scroll **0.015 ms**, history scroll **0.008 ms** |

Cross-terminal `vtebench` under §5.5's AC-power environment has not yet
been re-run against Ghostty 1.4.0 and iTerm2 3.7.8; §5.5 remains the
latest three-way comparison.

### Android emulator measurements

On 2026-12-26 an Apple M5 ran a four-core AVD with a 590 × 1280
preview. Each run had two preview intervals with a scrolling workload.
The table uses the mean of the two interval means per run. CPU is in
units of one core. Physical footprint is the host memory charged to the
emulator process, in MiB. The Corta column measures the preview test
process separately.

| Guest RAM requested | Runs | QEMU CPU | QEMU footprint | Preview process CPU |
| --- | ---: | ---: | ---: | ---: |
| 4 GiB, Standard | 1 | 55.4% | 7,014 MiB | 3.2% |
| 2 GiB, Low memory | 2 | 56.9–59.6% | 4,613–4,695 MiB | 3.3–3.7% |

The smaller guest saved about 2.3 GiB of host memory in these samples.
QEMU CPU was slightly higher. The four Low memory preview intervals
completed 59.83–59.98 Metal frames/s. Two intervals at 1080 × 2340
completed 59.59 and 60.00 frames/s. These were offscreen runs. They
cannot establish visible frame rate, input latency or battery savings.
A guest RAM request does not cap the total host footprint.

[Low memory](CONFIGURATION.md#simulator-testing) keeps the AVD's core
count, resolution, density and refresh rate. Use Standard for Quick Boot
or when background app retention matters. Power saver caps the requested
refresh rate at 30 Hz and requests two cores. Repeat the
[presentation test](TESTING.md#simulator-presentation-and-cli-verification)
on the target machine before comparing smoothness or energy use.

### Android preview sampling

A 2026-12-27 offscreen comparison used a two-core, 2 GiB, 2208 × 1840
foldable AVD. Each sample included eight alternating launcher swipes
over seven seconds. CPU is per core, sampled with ps. RSS is resident
memory, measured separately for QEMU and the stream receiver. The
receiver uses Corta's production gRPC and IOSurface code. The test
excluded window rendering.

| Requested long edge | Received frames | Sequence gaps | QEMU CPU | Receiver CPU | Receiver RSS |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1024 | 299 | 0 | 58.9% | 2.6% | 38 MiB |
| 1280 | 292 | 0 | 59.2% | 4.0% | 44 MiB |
| 1536, two samples | 297 each | 0 | 63.5–65.7% | 6.1–6.7% | 47 MiB |
| 1920 | 296 | 0 | 72.1% | 10.9% | 56 MiB |

QEMU RSS averaged 4199–4254 MiB across these runs. Other host activity
varied. These short samples do not establish energy use or presentation
rate. In a separate Metal test, a 960 × 800 drawable scored 0.9926 SSIM
with a 1024 request and the previous filter, and 0.9953 with a 1536
request and the revised filter. The reference was the same launcher
scene at panel resolution downsampled with Lanczos. The result depends
on the scene and the output size.

Standard and Low memory request up to 2.5 times the backing-pixel edge,
rounded up in 128-pixel steps. Extra sampling stops at 3072 pixels and
never exceeds the panel resolution. For example, a 1262-pixel preview
can use the full 1344 × 2992 Pixel panel. Motion keeps the same source.
Power saver and serious or critical thermal pressure skip extra sampling.
Frame export bypasses preview scaling.

A Pixel 10 Pro XL test delivered 1344 × 2992 pixels to a 571 × 1272
drawable. Across 11.917 seconds, Metal presented 703 frames (58.91 FPS)
and dropped six. This window measurement preceded the final pixel alignment
and first-subscription changes. Two subsequent offscreen runs with repeated
layout each used one full-resolution subscription and received 402 and
400 consecutive frames. Neither run measures presentation timing.
With the SDK skin over a solid black screen, the green background was
absent from the area between the bezel rails on 1220 portrait and 519
landscape scan lines.

### Android frame copies and rotation

Four local microbenchmark runs used a 590 × 1280 RGBA buffer. Values
are ranges of per-run medians in microseconds per frame.

| Destination | Previous copy | Accelerate vImageCopyBuffer |
| --- | ---: | ---: |
| Contiguous | 70–127 | 56–88 |
| 2,432 bytes per row | 111–169 | 62–109 |

The stream uses vImage for both copies and opaque black fills when the
display is off. This measures host memory operations alone. It does
not measure emulator CPU or power.

In a separate headless foldable run with a requested long edge of
1,024 pixels, the stream delivered 987 × 1024 open, 467 × 1024 closed,
987 × 1024 half-open and 1024 × 987 after rotation. Rotating back
restored 987 × 1024. The sampled 196 messages had zero sequence gaps
within their subscriptions. Each subscription starts its own sequence.
The guest's automatic rotation setting stayed on. To inspect message
counts, gaps and the last emulator timestamp at stream shutdown, set
`CORTA_SIMULATOR_METRICS=1`. Visible frame rate requires presentation
timestamps.

Android's image stream already includes the turn. The sidebar carries
the orientation on the same lease as the image, including transfers that
wait for a free surface. On a new orientation it animates the remaining
angle to zero in 340 ms and fits the projected frame to the viewport.
The camera mask, rim and Metal display share one transform. A Pixel 10
Pro XL window test also measures the two diagonal spans. Testing only
width and height missed an earlier jump followed by a scale animation.

On iOS, the physical pose can change before the active display rotates.
Raw previews check the active display when the app regains focus and
when a paused stream resumes, even if no display callback arrived.
A retained surface can paint while the panel is being confirmed.

### Native iPhone Duo controls

DeviceKit can report the starting angle before either screen is visible.
A visible screen also does not imply that the input service is ready.
During one cold connection, the first raw digitizer took 20.018 s to
activate. The button and native input channels followed serially.
DeviceKit reported a 10 s hinge feedback timeout while the model was
edge-on. Those intervals overlap. Neither measures a display frame time.

Native previews now skip raw touch and button warmup. Corta mounts
Apple's controls early and waits for both a visible screen layer for
120 ms and a barrier on the vendor input channel. The barrier runs off
the main actor without sending a pose or a touch. The eight-second
layer discovery limit does not bypass the input check. If native
input is unavailable or the barrier stalls for 30 s, the sidebar
offers the compatibility controls. A new attachment has its own
readiness state.

A separate cold run reached the barrier and displayed the cover, yet
after 2.4 s the sensor still reported open. The center row went from
1,094 px to 131 px. A connection check alone cannot catch this failure.
Corta observes the end of a tap on the native pose selector. If 650 ms
pass without a mechanical pose change, it opens the compatibility
channel, checks the session and pose revision again, then requests
the same absolute target once. Rotation, a new tap, attachment changes,
recording and actual movement invalidate a pending correction. In the
missing-input test, both closed and open recovered on the real guest.
The preceding four working native taps sent no correction.

In a 670 × 820 point panel on iOS 27.1 with Safari, the barrier took
466 ms. All four native close/open commands reached the expected screen.
Minimum spans on the first close were 547 px horizontally and 765 px
vertically at 2×. Sampling both axes covers an edge-on stop with either
chassis orientation. This run did not reproduce the 20 s system delay.

In separate offscreen tests of the compatibility path, opening a fresh
vendor connection stalled on the third hinge command in two runs.
Reusing a per-device connection until disconnect or invalidation allowed
two new test hosts to complete four transitions each. Each change was
checked against the active panel and the Metal rendering of the layer
tree. This measures neither the native button's latency nor display FPS.

In a separate offscreen Corta run on iOS 27.1, the Apple pose provider
received 19 presses across a 336-point light preview and a 560-point
dark preview. Eleven hinge movements produced the first measured
CoreDevice angle change after 87–166 ms. For the eight rotations the
first observed motion events were about 860 ms on the first press
in each host and 34–42 ms on subsequent presses. These intervals
measure device events. They exclude display scanout and the time to
restore the guest content. Some unfolding frames were black.

On iOS 27.3 (24C64), the embedded controls completed 9 presses at 336
points and 10 at 560 points. Time from mouse down to the first detected
change in the outline was 827–907 ms for each host's first rotation,
110–236 ms for later rotations and 129–171 ms for full hinge transitions.
The outline test cannot reliably detect the partly open preset. The
display center went dark for 135–650 ms in the narrow run and 712–2134 ms
in the wide run. The runs used different apps and system loads. They
cannot establish that sidebar width caused the difference. A later
change added a fixed inset to protect diagonal movement.

We then sampled both guest framebuffers and the embedded panel from
before the first press until the last resting frame. The fixture used a
blue button above center and a green label, making flipped content visible.
The two guest samples completed a median of 9.2 ms after the panel
sample in the new 560-point run. Measurements include test overhead.

| 560-point dark sidebar on iOS 27.3 | Before | Native canvas and input preparation |
| --- | ---: | ---: |
| First rotation, input to motion event | 1461 ms | 61 ms |
| First rotation, input to visible change | 1708 ms | 314 ms |
| First rotation, input to stable label and outline | 2134 ms | 892 ms |
| Folded portrait shell in the 1× capture | 236 × 328 | 292 × 404 |
| Minimum inset during open rotation | 12 px | 12 px |
| First landscape unfold, visible dark interval | 2461 ms | 1831 ms |
| First landscape fold, visible inverted interval | 690 ms | 675 ms |

Each column describes one new host with a booted device. The first
press followed attachment and discovery. An immediate press during
connection setup may still wait. The camera uses the actual hinge angle
and reserves the open diagonal for rotations. At 336 points in light
appearance, the smallest observed inset was about 8 px. The test sampled
a 130° preset and both horizontal orientations. Changing to the opposite
portrait orientation left this phone app sideways on the cover.

**Visual acceptance remains open.** The hinge first reached 180° in
352 ms, yet the inner surface was still dark at 2229 ms. When closing,
the cover's button was on the wrong side from 1785 to 2488 ms.
The sidebar showed the same inversion from 1775 to 2450 ms. The
guest logged a 0.6-second interface rotation after the hinge closed.
The observations also occurred with Corta's auxiliary framebuffer
subscription stopped. Host load differed between runs. These figures
do not establish an improvement in guest switching time, performance
in a foreground Device Hub window or displayed FPS. The longest
sampling gaps were 197 ms at 560 points and 227 ms at 336 points.

In a later run, `bootstatus -b` returned `Finished`. Corta disabled
automatic pasteboard sharing before opening the view. The 560-point
panel yielded 1,360 samples over 52.91 seconds, with a maximum gap of
211 ms. On the first landscape unfold the hinge reached 180° at 355 ms.
The visible dark interval ran from 378 to 2528 ms. On closing, the
cover marker was inverted from 1295 to 1798 ms, turned while the shell
was tilted, then faced the right way before the shell finished moving.
The original panel also showed the marker on the opposite side from
1304 to 1907 ms. A separate public XCUIHinge run had a portrait close
where the source marker settled about 1.15 seconds before the sidebar.
That delay remains unexplained. The measurements do not assign all
of the delay to the guest or to the host.

During the final 25.8 seconds of the earlier wide run, 46 samples of the debug
host averaged 42.3% CPU (one core is 100%) and 547.2 MiB RSS. Peak RSS
was 672.1 MiB. These samples include frame readback and image storage.
They cannot predict release resource usage or physical presentation FPS.

On iOS 27.3, a separate UI test took 357–600 ms to observe the requested
hinge angle and app frame over six changes. A setter can return while
the old angle is still visible. Treat runner startup, guest layout,
display verification and native rendering as separate measurements.
Do not compare these observations as if they measured the same event.

### Folding Android preview at two sizes

On 2026-12-27 a two-core, 2 GiB test AVD ran a changing screen for
part of a 251-second background session. Its inner screen was
2208 × 1840 and its cover was 1080 × 1800. The table separates QEMU
from a standalone process running Corta's stream and Metal renderer.
The latter excludes terminal windows and the rest of the app.
CPU is measured in units of one core. Memory is the mean physical
footprint in MiB. The two full-size samples bracket the smaller preview.

| Phase | Seconds | Received/s | GPU completions/s | QEMU CPU | Preview CPU | QEMU MiB | Preview MiB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 2208 × 1840 | 55.98 | 49.50 | 49.50 | 157.7% | 22.6% | 5214 | 119 |
| Five close/open cycles | 54.11 | 57.49 | 57.68 | 127.7% | 22.4% | 5086 | 114 |
| 1280 × 1066 | 62.14 | 59.67 | 59.65 | 73.1% | 10.8% | 5025 | 95 |
| 2208 × 1840 again | 23.40 | 58.52 | 58.52 | 131.1% | 31.6% | 5057 | 127 |
| Static screen | 7.14 | 0 | 0 | 15.1% | <0.1% | 4982 | 85 |

There were two source sequence gaps during folding. Resizing can redraw
an existing surface, so GPU completion count can exceed received frames.
Peak one-second CPU during folding reached 204.6% for QEMU and 40.4%
for the preview. At 1280 × 1066, the median emulator timestamp to host
receipt was 3.12 ms and the 95th percentile was 5.90 ms. Median GPU
execution was 0.22 ms. All three concern different stages of the
pipeline. The offscreen test cannot measure visible FPS or touch to
photon latency.

A separate input test alternated taps between two points on an open
Pixel Fold. The guest drew the last coordinates. A host monotonic clock
timed each input submission to the first incoming IOSurface whose text
region matched the expected pixels. Each size matched all 30 taps.

| Stream size | Median response | 95th percentile |
| --- | ---: | ---: |
| 1280 × 1066 | 33.37 ms | 41.09 ms |
| 2208 × 1840 | 36.45 ms | 45.48 ms |

The guest logged both down and up events. These intervals include
guest processing and transfer to the host. They end before Metal
presentation. The two short runs do not establish a universal latency
difference between sizes.

Across the 250.37-second sampling interval the process energy counter
deltas divided by elapsed time averaged 0.896 W for QEMU and 0.058 W
for the renderer. These are OS estimates for the sampled processes.
They exclude other services and cannot predict battery life or total
device power. The two full-resolution runs varied with host load.
The sidebar requests enough pixels for the current window, rounds up
in 128-pixel steps and caps the request at panel resolution. Enlarging
the view can therefore increase CPU use. A 2 GiB guest still needed
roughly 5 GiB of host memory in this workload.

### iOS offscreen test host

On 2026-12-27 a nonactivating Corta Debug test host used Xcode 27
DeviceKit while a separate stream checked guest surfaces. Each interval
includes setup, captures and test waits. CPU uses one core as 100%.
Memory is physical footprint and power is the process energy-counter
delta over wall time.

| Fixture | Seconds | Mean CPU | Mean MiB | Peak sampled MiB | Estimated W |
| --- | ---: | ---: | ---: | ---: | ---: |
| iPhone 17 Pro, iOS 27.2 | 35.4 | 14.75% | 240.49 | 318.55 | 0.066 |
| iPhone Duo, iOS 27.1 | 185.0 | 6.92% | 447.20 | 560.36 | 0.036 |

The Duo run included a failed initial display query under load and a
missed landscape tap. Its offscreen view received no display-link
ticks. These samples exclude guest processes. They cannot establish
visible animation quality, whole-system power, or a comparison with
the Android renderer. In a later functional retest, a test-only
window reported itself visible to the offscreen view tree. This let
DeviceKit animate and accept input on both panels. That retest did
not measure presentation on a physical display.

### Duo display changes on iOS 27.3

A separate run used iOS 27.3 (24C64), Xcode 27.3 (27C47) and a
560-point-wide offscreen sidebar. The camera and hinge belong to
DeviceKit. A test app displayed an asymmetric label and a button.
Time zero is the press in each row. Ranges cover consecutive dark
or inverted samples. A gap between samples limits timing precision.

| Native action after a single rotation | Target surface dark | Sidebar dark | Sidebar inverted | Readable in sidebar |
| --- | --- | --- | --- | --- |
| Open | 52–1494 ms | 297–1485 ms | None observed | 1619 ms |
| Close | 43–805 ms | 312–839 ms | 972–1553 ms | 1771 ms |

With the auxiliary stream and test surface observer stopped, the
native view still showed 1644 ms of black while opening and 583 ms
of inverted text after closing. The largest gap between observations
in this separate run was 185 ms. In a 336-point light sidebar a
second rotation followed by closing left the text sideways at the
last sample, 7.9 seconds after the press. These cases failed visual
acceptance. This test did not open the standalone Device Hub app.

### 5.33 Terminal V2 measurements

**2026-12-26 to 2026-12-27, development builds.** Apple M5 with 32 GiB RAM, macOS
27.3 (26C62), Xcode 27.3 (27C47), Swift 6.4.4, arm64, AC power.
The reference is `8fd5514e`. Its terminal sources, renderer and
performance tests match both UI revisions `2cdee66a` and `c941ed65`.
This section records the comparison before the partial glyph uploads in
[§5.34](#534-large-pane-updates-and-pty-throughput). The V2 core matches
`2d247263` unless an earlier measurement is labelled separately.
Both core builds used
`swift build --package-path CortaTerminal -c release --product corta-bench`.
The same optimized driver linked against each production module. Neither
module used `-enable-testing`. Trials alternated versions. Other jobs
on the machine varied substantially, so the tables distinguish process
CPU time, wall time and memory. Figures are medians.

#### History resize

One process per trial, four trials per build and workload. Start at
120 × 50 with compressed logs, hold a grid snapshot while resizing and
record footprint five seconds after cold compression finishes. The peak
column is resident memory over the process lifetime up to the resize.
Both memory columns cover the whole benchmark process. Core time ends
at resize completion, before the final compression pass and wait.
Each pair retained the same line counts, push counters and cursor position.

| Input and final width | CPU ms, before → V2 | Wall ms, before → V2 | Peak RSS MiB, before → V2 | Footprint MiB, before → V2 |
| --- | ---: | ---: | ---: | ---: |
| 100,000 rows, 140 | 112.90 → 0.39 | 113.49 → 0.39 | 391.8 → 13.7 | 277.0 → 10.7 |
| 100,000 rows, 80 | 97.35 → 46.59 | 97.85 → 46.72 | 224.1 → 19.9 | 169.6 → 14.8 |
| 100,000 rows, mixed scripts and emoji, 80 | 144.70 → 132.28 | 145.27 → 140.02 | 220.0 → 32.7 | 99.8 → 27.5 |
| 10,000 rows, 80 | 13.21 → 5.57 | 13.27 → 5.59 | 41.8 → 11.2 | 21.4 → 8.0 |
| Four panes of 10,000 rows each, 80 | 52.34 → 18.65 | 53.95 → 18.72 | 75.3 → 24.1 | 53.6 → 20.9 |
| 10,000 rows, five successive resizes | 37.55 → 28.73 | 41.17 → 33.04 | 71.8 → 13.4 | 22.2 → 10.3 |
| 200 rows, 80 | 0.41 → 0.24 | 0.41 → 0.24 | 6.7 → 6.3 | 3.7 → 3.3 |

The widening case can share the original rows. Narrowing packs completed
rows as it goes. Repeated widths were 80, 140, 60, 120 and 80. Run
`corta-bench --reflow-sample` with one of `--grow`, `--mixed`,
`--default-history`, `--panes`, `--repeat` or `--short`, or no modifier
for the 100,000-row shrink. For the same widening case the initial build used
277.1 → 13.4 MiB. The small 200-row case is sensitive to scheduling.
CPU time excludes time waiting to run.

The previous implementation could join words at a soft wrap. After
narrowing and widening, 1,287 of 3,780 text comparisons and 390 cursor
comparisons differed from the expected result on the reference build.
V2 had zero differences in both sets. A separate full-reflow reference
with the same space correction matched V2 byte-for-byte across 60
checkpoints, including wide glyphs, style, cursor and command marks.

#### Search and text processing

Literal search in 100,000 lines of compressed history, six process pairs
with four timed calls after warm-up in each. The frequent match stops at
5,000 results. The sparse match occurs once per 1,000 lines. Both builds
returned the same counts for each query and first page.

| Query | Matches | CPU ms, before → V2 | Wall ms, before → V2 |
| --- | ---: | ---: | ---: |
| ASCII in English, frequent | 5,000 | 1.75 → 0.64 | 1.75 → 0.63 |
| ASCII in English, absent | 0 | 37.91 → 10.35 | 38.05 → 10.35 |
| Chinese in English, absent | 0 | 26.13 → 2.10 | 26.34 → 2.10 |
| Chinese in Chinese, absent | 0 | 17.54 → 6.18 | 17.82 → 6.18 |
| Chinese in Chinese, sparse | 100 | 29.81 → 18.63 | 29.99 → 18.64 |

The feed test uses a 200 × 50 terminal and a 10,000-row limit. It passes
about 8 MiB of repeated UTF-8 lines directly to `Terminal.feed` per trial.
Six process pairs each ran one warm-up and three measured trials. The
byte counts and grid checks agreed. This fixture has different line
lengths and colour sequences from the older `--unicode` table in §5.32.
All six pairs below were repeated after the ASCII append change.

| Text | MiB per CPU second, before → V2 | MiB per elapsed second, before → V2 |
| --- | ---: | ---: |
| ANSI ASCII log | 142.07 → 155.61 | 141.46 → 154.71 |
| Chinese and Japanese | 115.06 → 152.14 | 114.22 → 150.81 |
| Box drawing | 78.23 → 284.64 | 77.90 → 281.37 |
| Accented Latin | 66.54 → 73.40 | 66.22 → 73.07 |
| Emoji and borders | 52.62 → 61.26 | 52.42 → 60.06 |
| Mixed CLI output | 100.38 → 113.51 | 99.93 → 112.77 |

Box drawing and kana benefit from batched processing. In the initial
comparison, ASCII and accented Latin lost about 1% per CPU second.
The revised writer initializes an appended ASCII run directly. It still
repairs wide pairs and fills gaps when overwriting a row. These tests
exclude the PTY and rendering.

#### Large ANSI log through the PTY

The initial comparison used the reference and `b05374b1` with the same
Release driver running `/bin/cat` in a 120 × 30 PTY
with output newline conversion enabled and 10,000 history rows.
Each session timed three reads of the 100 MiB colour listing from the
cross-terminal workload in §5.5. All 44 sessions exited cleanly. Each
delivered 5,998,230 lines and the expected last filename. The driver
checked that count and marker, without creating a window.

| Alternating batch | Reads per build | Reference MiB/s | Initial V2 MiB/s |
| --- | ---: | ---: | ---: |
| 1 | 12 | 72.07 | 62.24 |
| 2 | 18 | 75.14 | 60.78 |
| 3 | 18 | 58.99 | 68.00 |
| 4, V2 first | 18 | 58.05 | 59.43 |
| Median of all reads | 66 | 62.79 | 60.69 |

The pooled median fell 3.3%. V2 was faster in eight of 22 paired
sessions. The median paired change over the entire three-read session
was −4.0%. Throughput per CPU second in the parent process was
47.12 → 46.71 MiB/s. Individual reads spanned 25.10–109.65 MiB/s on
the reference and 31.93–108.07 MiB/s on V2. The direction changed
between batches.

Replaying that log directly through the parser in 4 KiB chunks with
10,000 history rows took 82.31 → 83.38 instructions per source byte
before the follow-up. Initializing new cells once reduced that to 73.57.
The 16 KiB results were 82.23 → 83.27 → 73.47. These process counters
exclude the PTY, the writer and display.

To retest the real PTY, two further sets each exercised all six orders
of the three binaries twice. Each set ran 12 sessions per binary with
three reads per session. All 72 sessions passed the exit, count and
last-filename checks.

| Median read rate in MiB/s | Reference | Initial V2 | V2 with direct append |
| --- | ---: | ---: | ---: |
| Set 1 | 105.75 | 107.77 | 114.14 |
| Set 2 | 65.32 | 68.06 | 71.81 |
| All 72 reads per build | 86.28 | 86.59 | 86.50 |

Pooled single-read medians were within 0.4%. The two sets ran at
different speeds. Comparing adjacent sessions within each rotation,
the revised code beat the reference in 18 of 24, with a median paired
change of +5.5%. Against the initial V2 build it won 17 of 24 (+3.6%).
Each pair uses total bytes divided by the summed duration of the three
reads. The process CPU throughput improved in 21 of 24 pairs compared
with the reference (+5.1% median). A single session can still be slower.

#### PTY scheduling and reader wakeups

The interactive probe used zsh's line editor and raw `cat` with zero,
three or seven neighbouring producers. It timed each accepted key to its
expected cell, checked the final row and cursor, and measured concurrent
output. Twelve rounds rotated the reference, V2 with equal priority and
V2 with unfocused neighbours. All 216,000 echoes matched, and every
neighbour advanced in each burst. In an earlier run at higher system
load, one eight-pane raw burst on each build had an idle producer.
That earlier four-pane zsh p99 was 476.6 → 173.5 µs. The latest
comparison below used a quieter machine. Compare values within each run.

The table shows medians of per-run percentiles in microseconds. Each
cell compares the reference to V2 using unfocused neighbours.

| Echo and pane count | p50 µs | p95 µs | p99 µs |
| --- | ---: | ---: | ---: |
| zsh, 1 | 32.2 → 27.8 | 46.5 → 38.6 | 61.7 → 53.2 |
| zsh, 4 | 63.3 → 53.5 | 89.4 → 77.2 | 103.4 → 90.1 |
| zsh, 8 | 82.5 → 72.1 | 121.7 → 103.5 | 143.0 → 128.5 |
| Raw, 1 | 23.4 → 17.1 | 32.7 → 23.9 | 42.8 → 32.1 |
| Raw, 4 | 48.5 → 36.6 | 68.6 → 54.1 | 82.8 → 66.7 |
| Raw, 8 | 70.4 → 52.4 | 106.0 → 73.4 | 140.8 → 105.7 |

To check sustained progress, a second probe paused 1 ms between keys
and checked every producer every 250 keys. Six pairs at four and eight
panes with both drivers completed 48,000 additional keys. All 960
producer intervals advanced. The slowest V2 interval advanced 51,580
rows. The eight-pane zsh p50 was 92.3 → 78.9 µs, with a p99
of 161.5 → 155.4 µs. The earlier high-load comparison saw a p99
of 198.3 → 212.1 µs. In the latest four-pane zsh run the other panes
processed 4.00 → 3.32 million rows/s together. The corresponding raw
run processed 3.71 → 3.27 million rows/s.

With four real readers held behind resize for one second, a separate
instrumented Debug probe recorded a median of 6,216 → 1 interrupt wakeups
and 26.274 → 0.014 ms of process CPU over three trials. Unblocked idle
readers recorded one wake in both builds. All four resumed after release.
The change replaces a timed poll with a condition wait. This is a
controlled stall measurement and cannot predict battery life.

#### Frame CPU and display scope

The D17 command in [§5.8](#58-the-frame-cpu-baseline-under-release-d17)
used the Release plan and Benchmark configuration on a real Metal device.
The host stayed offscreen. Two sets of six alternating pairs reversed
the starting order. Each entry below is the median of the corresponding
per-run statistic across all twelve runs per build. The four-pane test
uses cached, plain ASCII glyphs, with five warm-up frames and 60 samples
per condition. Other scripts and styled cells can use the general path.
The 120 × 40 full baseline includes waiting for GPU completion. The other
rows time CPU submission.

| Time in ms | Reference | V2 |
| --- | ---: | ---: |
| 120 × 40 full, mean | 0.599 | 0.425 |
| 120 × 40 full, p50 | 0.482 | 0.305 |
| 120 × 40 full, p95 | 1.199 | 0.995 |
| 120 × 40 full, p99 | 4.512 | 4.556 |
| Four 400 × 120 panes, complete rebuild p50 | 9.129 | 2.310 |
| Four panes, complete rebuild p95 | 10.898 | 2.724 |
| Four panes, complete rebuild p99 | 11.310 | 3.164 |
| Four panes, one dirty row p50 | 0.604 | 0.641 |
| Four panes, one dirty row p95 | 0.914 | 0.933 |
| Typing upload benchmark, p50 | 0.053 | 0.044 |
| History scroll by one row, p50 | 0.054 | 0.052 |

All twelve V2 large-grid full rebuild medians were below the 4 ms
target (0.828–2.804 ms). A single dirty row cost 0.037 ms more at
p50. The 120 × 40 p95 fell in both sets (1.028 → 0.880 ms and
1.248 → 1.019 ms). Its p99 rose by 0.044 ms. With only 60 samples,
p99 is also the slowest frame. Median upload bytes per frame matched
in all nine scenarios.

An earlier comparison at higher load measured 10.345 → 2.517 ms
for the four-pane rebuild, 0.643 → 0.724 ms for one dirty row and
1.379 → 0.994 ms for the 120 × 40 p95. The last metric changed in
opposite directions in the two earlier sets.

The on-screen comparison with iTerm2 and Ghostty remains dated to
[§5.5](#55-cross-terminal-comparison). A PTY echo ends at the grid and a
frame CPU sample ends before display. Neither establishes visible FPS or
keypress-to-glass latency. Interactive input and scrolling request the
full display rate, subject to thermal limits. A quiet unfocused split
requests a maximum of 30 Hz.

#### Eight-hour session endurance

Three builds ran concurrently from 23:56 on December 26 to 07:56 on
December 27, 2026 (UTC+8). Each process completed 480 one-minute cycles
in at least 28,800 seconds and exited with status 0. All 1,440 cycles
passed. Every sample reported four open file descriptors. An earlier
session ended after 223, 156 and 54 cycles on the respective builds.
Those partial runs are excluded. Each new process started at cycle one.

Each cycle opened a fresh PTY, resized it twice, verified echo and closed
it. A separate terminal in the same process kept a 10,000-row history
across cycles. It received styled English, Chinese and emoji, alternated
between 72 and 120 columns, compressed history and checked that a unique
marker was still searchable.

| V2 build | Cycles | Errors | First hour MiB | Last hour MiB | Highest footprint MiB | Highest RSS MiB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Initial integration | 480 | 0 | 8.23 | 6.42 | 12.86 | 38.73 |
| With wrap correction | 480 | 0 | 6.95 | 6.81 | 14.41 | 38.34 |
| With direct ASCII append (`2d247263`) | 480 | 0 | 8.23 | 6.91 | 15.22 | 36.86 |

The first and last hours show median process footprint over 60 samples
each. Maxima cover the one-minute samples only. The latest build ended at
6.89 MiB. These observations cover the headless workload and cannot rule
out leaks in other workloads or in the graphical app. To reproduce the
current run, use `corta-bench --stability --eight-hours` in Release.

### 5.34 Large pane updates and PTY throughput

#### Rendering under concurrent load

On December 27, 2026, the same 10-core M5 with 32 GiB ran macOS 27.3,
Xcode 27.3 and Swift 6.4.4. The V2 renderer at `d1eea712` was
compared with `28399445`. Both builds used the same terminal core,
Release benchmark driver and offscreen Metal targets. Two sets of six alternating pairs
reversed the starting order. All 12 pairs count, including the busiest
runs. Sampled one-minute load ranged from 24.12 to 263.44 while other
work ran on the machine. These results are separate from the earlier
reference comparison in §5.33.

The table compares medians of the 12 per-run statistics. The last column
counts paired runs with a lower value after the change. Times are in ms.
Each of the four 400 × 120 panes changes one ASCII row. The full case
also invalidates all rows. Each condition has five warm-up frames and 60
measured frames, so p99 is the maximum. Timing ends at submission except
for the 120 × 40 baseline marked **through GPU**, which waits for GPU
completion. The small-pane upload tests time CPU submission separately.

| Metric | Previous V2 | Updated V2 | Lower pairs |
| --- | ---: | ---: | ---: |
| Four panes, one row p50 | 0.7671 | 0.3619 | 12/12 |
| One row p95 | 1.3168 | 0.5796 | 12/12 |
| One row p99 | 1.5500 | 0.7320 | 10/12 |
| One row, median instance bytes copied | 4,558,272 | 38,400 | 12/12 |
| Four panes, full p50 | 2.6333 | 2.5985 | 8/12 |
| Full p95 | 3.3012 | 3.3831 | 8/12 |
| Full p99 | 4.5590 | 3.6655 | 10/12 |
| Full, median instance bytes copied | 4,558,272 | 4,558,272 | 0/12 |
| 120 × 40 full, through GPU mean | 0.4380 | 0.4645 | 5/12 |
| Through GPU p50 | 0.2975 | 0.3150 | 4/12 |
| Through GPU p95 | 0.9430 | 1.0100 | 5/12 |
| Through GPU p99 | 5.8925 | 5.6850 | 7/12 |
| 120 × 40 full, CPU submission p50 | 0.0915 | 0.0890 | 4/12 |
| Typing, submission p50 | 0.0465 | 0.0475 | 7/12 |
| History scroll by one, submission p50 | 0.0595 | 0.0655 | 3/12 |
| Live scroll by one, submission p50 | 0.0430 | 0.0420 | 7/12 |

For local updates the two sets gave 0.680 → 0.307 and 0.838 → 0.373 ms
at p50. Instance copying fell by 99.16%. Full rebuilds took 2.369 → 2.392
and 2.858 → 2.620 ms at p50. One updated run exceeded the 4 ms target
(4.268 ms, paired control 3.377 ms). None of the controls exceeded it.
The overall full p95 rose by 2.5% even though eight pairs improved.
Medians of two columns can come from different pairs.

Small panes retained full copies in all nine upload scenarios. Their
through-GPU p50 moved in opposite directions in the two sets (0.282 →
0.335 and 0.3155 → 0.3085 ms). History scrolling took 6 µs more at p50.
These samples establish the gain for a stable row edit under load. They
leave the small-pane differences open. A separate low-load run follows.
Offscreen timings do not measure presentation rate or input to display.

All 24 measured runs passed the seven performance checks. The renderer
tests compare the contents of each slot with the CPU cache and the pixels
of queued edits and a selection with a forced full redraw. They also
exercise a missed drawable, changed row lengths, scrolling, invalidation
and small panes. See [the render test recipe](TESTING.md#measuring-the-render-loop).

#### Rendering with low background load

On 2026-12-27, the same two offscreen Release builds ran in six
alternating pairs. The start and end checks required at most 25% CPU,
at most six runnable processes and one-minute load below 10. Each cell
summarises six runs of 60 frames. Times in ms end at CPU submission
except for the small-pane baseline through GPU completion. Change
compares column medians. The paired column is the median of the six
within-pair percentage changes. Positive values mean higher time.

| Metric | Earlier V2 | Updated V2 | Change | Paired | Lower pairs |
| --- | ---: | ---: | ---: | ---: | ---: |
| One row p50 | 0.1779 | 0.0674 | -62.08% | -62.06% | 6/6 |
| Full p50 | 0.8187 | 0.7372 | -9.95% | -7.98% | 5/6 |
| Full p95 | 1.0020 | 0.7650 | -23.65% | -22.23% | 5/6 |
| 120 × 40 full through GPU p50 | 0.1970 | 0.1950 | -1.02% | -1.02% | 4/6 |
| History scroll by one p50 | 0.0080 | 0.0085 | +6.25% | +0.00% | 1/6 |

These are separate from the multitasking runs above. With six pairs,
a difference in medians alone cannot establish a persistent regression.

#### PTY candidates under concurrent load

**The shipping reader is unchanged.** The original 4.00 → 3.32 million
rows/s comparison in §5.33 remains relevant. Earlier measurements showed
the V2 feed path using less time per line, while time waiting for PTY
output varied. Changing how the reader waits or checks for contention did
not consistently recover throughput without worsening input latency.

The first experiment changed the readiness wait only after a nonblocking
read found no data in a visible, unfocused split. In six rotations, a
persistent event queue lost four throughput comparisons and five p99
comparisons against the current polling path. In eight more four-period
rotations on the same live PTYs, alternating select and poll waits in ABBA
or BAAB order gave select a median paired throughput gain of 8.3% but
a 32.2% increase in echo p99. Neither change is included.

The second experiment replaced the separate waiter-count lock with an
atomic counter and published the feed limit only on changes. In eight
alternating pairs with 1 ms pauses, aggregate output increased from
1.206 to 1.296 million rows/s by column medians, but only four pairs
improved. The median paired change in p99 was +41.0%.

A separate producer emitted 48 printable bytes with a sequence number
and explicit CRLF. It disabled output translation in its own test PTY,
drained before exit and compared the total written to the final cursor
and history counters. This replaced a preliminary check that ended
three rows short on unmodified V2 with newline translation enabled.
The preliminary discrepancy is unresolved and excluded from the timed
comparison. Four pairs each at 250,000 rows/s per producer and without a
rate cap matched all final counts (30,177,088 rows total) and the contents
of 49,872 retained rows. At saturation, only two pairs improved throughput.
Changes ranged from −30.8% to +37.8%, with a paired median of −6.3%.

A final three-way rotation used the same Release driver with the reference,
V2 and the experimental counter. The reference used its default
reader priority. Both V2 builds marked the neighbouring panes unfocused.
The table gives medians of three runs per configuration, independent
of §5.33.

| Four panes | Reference | Retained V2 | Experimental counter |
| --- | ---: | ---: | ---: |
| Paced zsh, combined million rows/s | 1.334 | 1.044 | 1.437 |
| Paced zsh, echo p50 µs | 97.1 | 81.5 | 76.8 |
| Paced zsh, echo p99 µs | 383.9 | 1,603.5 | 473.3 |
| Burst zsh, echo p99 µs | 100.0 | 82.1 | 103.2 |
| Paced raw echo p99 µs | 495.0 | 270.5 | 783.0 |

All 108,000 keys across one, four and eight panes reached the expected cell.
All 720 paced producer intervals advanced. In one short eight-pane raw
burst on retained V2, at least one neighbour made no progress. The
workload varied substantially across the rotation. These numbers do not
establish a stable throughput gain. The benchmark now supports
`--interactive --passive-neighbours --paced` to expose both echo latency
and per-neighbour progress. See [the test recipe](TESTING.md#measuring-input-alongside-continuous-output).
