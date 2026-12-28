# Live simulator display checks

The standard Corta unit tests do not boot a device or send test input.
Use a disposable iOS 27.3 or newer Duo for the optional XCUI tests. Run
from the simulator branch with Xcode selected.

## Optional XCUI runner

Set `DUO` to the disposable simulator's UDID. Start it first. To enable
the live Corta test that changes angles, name the simulator with the
prefix `Corta-Isolated-`. The runner itself never launches the fixture
or takes screenshots. It occupies the simulator's UI test session until
three minutes of inactivity. Stop any other UI tests on this device first.

```sh
xcodebuild test -project scripts/simulator-runner/CortaProbe.xcodeproj \
  -scheme CortaProbe -destination "platform=iOS Simulator,id=$DUO" \
  -derivedDataPath "$TMPDIR/CortaProbe" -parallel-testing-enabled NO
```

After the runner prints `Corta test runner ready`, install and launch the
test fixture from another terminal if you want a moving test pattern.

```sh
xcrun simctl install "$DUO" "$TMPDIR/CortaProbe/Build/Products/Debug-iphonesimulator/CortaProbe.app"
xcrun simctl launch "$DUO" dev.noahqin.corta.tests.CortaProbe
```

Start the Corta developer build with `CORTA_XCUI_DEVICE` equal to the
same UDID. Set `CORTA_XCUI_BUNDLE` to the foreground test bundle identifier
for an optional XCUI accessibility snapshot. The example uses
`dev.noahqin.corta.tests.CortaProbe`. Corta never launches that bundle
automatically. Commands use the runner's local simulator data container,
a random session identifier and an expiring request. No ports are opened.
The runner refreshes a heartbeat every five seconds. Corta stops
advertising numeric angles when the heartbeat is older than 15 seconds.
Remove these environment variables to disable the runner.

Enable simulator CLI input and capture in Settings, open a new local pane
and select the disposable device. Stop any recording before a hinge change.

```sh
corta sim status --json
corta sim hinge 90 --expect-udid "$DUO" --json
corta sim find --id corta.probe.button --expect-udid "$DUO" --json
corta sim hinge 130 --expect-udid "$DUO" --json
corta sim fold --expect-udid "$DUO" --json
```

For a local agent, read the selected device and selection epoch again
before each action. Pass `--expect-udid` and `--selection-epoch` together
to reject a stale selection. Intermediate iOS angles require the runner.
Without it, use Fold and Unfold. The native Duo toolbar is independent of
XCTest. XCUI control can interfere with other test sessions. A timeout
does not imply that the hinge stayed still.

## Test options

Run `SimulatorSessionTests`, `SimulatorMotionTests`, `SimulatorLaunchTests`, `AndroidSkinTests` or `SimulatorProbeTests` in the Unit test plan. Pass the
following variables to the test host, prefixing each name with
`TEST_RUNNER_` when using xcodebuild test-without-building.

| Variable | Scope |
| --- | --- |
| `CORTA_STREAM_PROBE` | Comma-separated booted IDs. Time to the first usable IOSurface, ten iterations each. |
| `CORTA_LIVE_WINDOW` | Booted ID. A 320-point nonactivating panel verifies selection, the display pipeline and a brief pause. |
| `CORTA_XCUI_DEVICE` and `CORTA_XCUI_BUNDLE` | With the isolated fixture above, exercise 90, 130, 180 and 0 degrees and check the button on each display. |
| `CORTA_SWITCH_TEST=1` | With a single-screen live device and one booted `Corta-Isolated-` Duo, reattach ten times and make twenty rapid switches. |
| `CORTA_TEST_FIXTURE=1` | With the isolated CortaProbe app, tap its button on both panels and in landscape. Then measure seven seconds of the moving guest in screen-only mode. |
| `CORTA_TEST_CAPTURE=1` | For the fixture, fold, Air and Pixel tests, save only the current process’s test panel as temporary PNGs with paths in the log. |
| `CORTA_TEST_FOLD` | Disposable, booted `Corta-Isolated-` Duo ID. Starts with the inner screen, clicks the native close and open buttons twice each, checks both axes of the outline and verifies the active panel after each press. |
| `CORTA_TEST_MISSED_FOLD` | Booted `Corta-Isolated-` Duo ID. Omit the native command while arming the tap recovery, then check real hinge readings and active displays for close and open. Use `SimulatorPoseRecoveryTests` for gesture boundaries and cancellation checks without a device. |
| `CORTA_TEST_TABLET` | Booted portrait `Corta-Isolated-iPad-` ID. Compare the drawable against the window at fit, 2×, resize and landscape. Use Settings with capture enabled for image comparisons, or CortaProbe with metrics only for five-second presentation intervals. |
| `CORTA_TEST_LOCAL_AIR` | Booted, upright `Corta-Isolated-Air-` ID on its Home Screen. Click the test panel’s rotate button twice individually and twice in quick succession. Check intermediate angles and the final physical pose with a portrait-only guest. Run separately from the external rotation test. |
| `CORTA_TEST_AIR_DOCK=1` | With the local Air test on a fresh iOS 27.3 Home Screen, tap the left Safari dock icon after a right turn. Verify the normalized touch and landscape UI, then turn left. Leaves Safari open in portrait. |
| `CORTA_TEST_ROTATE_AIR` | Booted, upright `Corta-Isolated-Air-` ID. Rotate outside the sidebar, restore a paused stream and inject stale landscape metadata before simulating app activation. |
| `CORTA_TEST_ROTATE_PIXEL=1` | Booted upright `Corta_Test_Pixel_10` in the isolated `ANDROID_AVD_HOME`, with the standard Corta stream enabled. Leave Reduce Motion off. Measure the center lines and diagonals of the test panel in both directions. |
| `CORTA_OFFSCREEN_FOLD` | Disposable, booted `Corta-Isolated-` Duo ID. Send two close/open cycles through the compatibility hinge channel while the Apple viewer is attached. Measure the center line of this test panel’s own layer tree in Metal and check each active screen. This does not exercise pointer input or measure presentation FPS. |
| `CORTA_FOLD_MARKERS=1` | With `CORTA_OFFSCREEN_FOLD`, launch CortaProbe with `--markers` in portrait. Check red above green on every sampled frame. For the native toolbar, pair the markers with `CORTA_TEST_FOLD` in place of `CORTA_OFFSCREEN_FOLD`. This samples a nonactivating test panel behind normal windows. Add `CORTA_TEST_PLAIN_DEVICEKIT=1` to compare with a bare Apple DeviceView and its pose control. The marker check reports any interruption, including a native blackout. Add `CORTA_TEST_CAPTURE=1` only with this disposable fixture to save transition samples. |
| `CORTA_TEST_XCUI_MATRIX=1` | With `CORTA_OFFSCREEN_FOLD`, the runner, `CORTA_XCUI_DEVICE`, `CORTA_XCUI_BUNDLE=dev.noahqin.corta.tests.CortaProbe` and `CORTA_TEST_FIXTURE=1`, start CortaProbe without markers and leave capture off. Check the button counter via CLI touch in four orientations, at 90°, 130°, 0° and 180° and at 1× and 2× preview zoom. This does not test the trackpad. |
| `CORTA_NATIVE_SOAK_SECONDS=1800` | With `CORTA_OFFSCREEN_FOLD` and the moving fixture, sample the offscreen viewer's process CPU, resident bytes, footprint, Metal allocations and outline every ten seconds. Run separately from the matrix and marker checks. |
| `CORTA_TEST_CHROME=1` | Resolve installed phone and tablet profiles and check native and fallback layout in both orientations. |
| `CORTA_TEST_HOST` | Absolute path to the disposable host dev.noahqin.corta.tests.Host. Check a background launch and repeat opening with NSWorkspace. |
| `CORTA_TEST_RUNNING_HOST=1` | Verify detection of an already running Device Hub or Simulator from the selected Xcode without launching or activating it. |
| `CORTA_SWITCH_DUO` | Shutdown `Corta-Isolated-` Duo ID. Also requires a shutdown `Corta_Test_Pixel_10` AVD in an isolated `ANDROID_AVD_HOME`. Starts both from the sidebar and changes selection during boot. |
| `CORTA_TEST_INPUT_SERIAL` | Use a disposable 1080×2400 phone named Corta_Test_Input_37_0 or Corta_Test_Input_37_2. Supply its emulator serial and launch a fresh Android Probe process with `--ez checkInput true` in the foreground. Read only its input markers. Check touch and mouse drags, invalidation while pressed, and the next press over both the streaming and unary transports. |
| `CORTA_TEST_PIXEL_SOURCE=1` | Same disposable Pixel, without a visible window. Check native source size during repeated layout, then test a black guest over a green background in portrait and landscape. |
| `CORTA_TEST_PIXEL=1` | Booted `Corta_Test_Pixel_10` with the Pixel 10 Pro XL SDK skin. Use the moving Android fixture, metrics and optional window capture to check delivered size, corners and cadence. |
| `CORTA_TEST_NATIVE` | Isolated Duo ID with the moving CortaProbe fixture in front. Sample visible stripe changes in this process's own DeviceKit panel for 12 seconds. |
| `CORTA_TEST_RESTART` | Isolated Duo ID. The opt-in test restarts this booted disposable device ten times and checks both integrated panels. Run separately from the XCUI and display tests. Set `CORTA_RESTART_WITNESS=1` with CortaProbe installed to read back a unique test file after every restart. |
| `CORTA_TEST_PRESENT=1` | Show a five-second, 60 Hz synthetic Metal test. |
| `CORTA_SIMULATOR_METRICS=1` | Write host timing events. Run `python3 scripts/simulator/frames.py trace.log` for a summary. |
| `CORTA_TEST_AVD=Corta_Test_Resizable` | Change modes on this exact disposable running AVD. Set `ANDROID_AVD_HOME` to its isolated directory. |

The Android test requires a resizable AVD with the hidden Qt controller
(`-qt-hide-window`) and a running Android guest. Confirm the physical
dimensions using `adb -s SERIAL shell wm size`. Some Emulator releases
ignore desktop even if the AVD configuration declares it. Corta checks
the guest's supported modes before offering a change.

## Android motion and input latency

Use the isolated AVD above and a fresh install. The test APK has no
permissions and uses a temporary signing identity. The build uses the
local Android Studio JDK, platform android-37.0 and build tools 36.0.0.
Override JAVA_HOME, ANDROID_SDK_ROOT, ANDROID_PLATFORM and BUILD_TOOLS
as needed.

```sh
apk=$(bash scripts/simulator-runner/android/build.sh)
adb -s "$SERIAL" emu avd name  # verify Corta_Test_Resizable
adb -s "$SERIAL" install "$apk"
adb -s "$SERIAL" shell am start -W -n dev.noahqin.corta.probe/.Probe
```

Use the SimulatorProbeTests suite alone with CORTA_TEST_AVD,
CORTA_SIMULATOR_METRICS and CORTA_TEST_LATENCY=1. It sends 31 taps to
the foreground fixture. The first warms the gRPC input connection.
The test observes only the center pixel of each leased IOSurface.
The analyzer joins the first changed pixel to the exact submission,
GPU completion and positive presentation time. Report incomplete
matches as well as latency. The start time is the host injection,
so hardware pointing-device latency is outside the measurement.

For continuously moving lines, relaunch just the fixture with
`adb -s "$SERIAL" shell am start -S -W -n dev.noahqin.corta.probe/.Probe --ez animate true`.
Also set CORTA_TEST_ANIMATION=1 for this run. The test samples the host
process CPU and presentation intervals for 12 seconds after warm-up.
