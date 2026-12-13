# LyngView client regressions

Run `python3 Tests/run.py` from the repository root on macOS with Xcode/Command Line Tools and Python 3, without external dependencies. Output goes to the ignored `.build/regressions/` directory.

Model-level UI/UX regressions cover host validation before saving and exact-path matching between the playing source and a preset. The same name does not imply the same source; stopped state and missing data do not imply an active preset. Preset activation checks the selected slot and a single write, then distinguishes confirmed playback from accepted but unconfirmed playback and an unconfirmed request. Loopback cases include no effect, failed readback, later readback, a different path with the same title, paused playback, refusal, and slot replacement. The simulator still must verify panel lifetime, messages, and focus.

The runner compiles application sources with `RegressionTests.swift`, without copying implementation into the tests. Servers bind only to loopback: HTTP 8080, TCP 18484. An occupied port aborts the run; there is no fallback to a real host. Tested commands modify only local server state. TCP sends split frames, echo, CR/LF, UTF-8, and commas inside names.

The same command first runs the public simulator-QA CLI safety regressions in `test_simulator_qa.py`, before binding the regression servers. Run just those checks with `python3 -B -m unittest discover -s Tests -p test_simulator_qa.py -v`. They must start with port 8080 free. They verify occupied-port refusal, interruption cleanup without deleting unrelated files, direct fixture reads despite environment proxy settings, and probe retention and failure classification with a stub automation client. Node-dependent regressions are skipped when Node is absent; the native probe requires Node.

Radio regressions cover slot order, non-radio filtering, wraparound, stop without advertised capabilities, resuming the same preset, context preservation when observation restarts, input/source changes, and cancellation before activation. `ObservationPolicy` configures the status port; the app defaults to 84, while the runner uses only 18484.

The control regression uses a loopback WebSocket on an ephemeral port. It covers external and streaming inputs, preset browsing, queue teardown, restoration after silence, and unknown input IDs. TCP-only cases explicitly disable WebSocket discovery.

Command-feedback regressions exercise confirmed-success expiry, dismissal on panel entry, pending-command success suppression, preservation of unconfirmed outcomes, superseding commands and observation exit through `PlaybackStore`. A controlled sleep boundary makes stale-expiry races deterministic; a separate integration check exercises actual timed expiry. Confirmed success lasts three seconds by default; attention-worthy feedback is not dismissed or expired by this policy. Native panel wiring and accessibility/layout behavior remain simulator acceptance.

Information regressions use the public `informationSections` presentation boundary: ordered Track/Source/Source format sections, full values, omitted empty fields, exclusion of amplifier input, live radio without invented format, and current versus last-known data. They verify empty-section explanations and EN/PL regional formatting without inferring amplifier output quality. Remote scrolling, per-section accessibility containers and Settings/Back/Done/Cancel focus restoration require native simulator acceptance, not source-text assertions.

## Localization coverage

`LocalizationTests.swift` exercises the actual language policy, packaged EN/PL text and permission-purpose resources, network/API/TCP error wording, regional numbers and playback time formatting. The runner executes it with primary Polish, primary English, and primary German with secondary Polish. Resource validation rejects missing keys and mismatched format arguments. A store regression switches process-local language preferences and verifies retained feedback updates after a localization refresh; it does not change the machine's global preferences.

These tests establish public presentation behavior and the activation refresh operation. They do not simulate a system-settings change while the tvOS process is suspended or establish VoiceOver pronunciation and the system permission window's appearance.

## Fixture provenance

Fixtures are synthetic and anonymized, with field shapes verified on TDAI-2210 / firmware 1.1.8 on 2026-10-05. They are not raw user-session recordings. Names, URLs, identifiers, and timestamps are test values.

- `Fixtures/active.json`: active Spotify shape, `next_` capabilities, playMode, duration in milliseconds, album/serviceID/playbackSource, and resource parameters.
- `Fixtures/stopped.json`: empty player without capabilities.
- `Fixtures/empty-preset.json`: empty strings, including `mediaData`, accepted by the limited preset decoder.
- `Fixtures/events.json`: position event with `i64_` and a metadata update.
- Paused state, radio, missing/invalid metadata, and transitions are generated from these fixtures in the tests. The server models preset replacement, feed silence, delayed preflight, schema/HTTP errors, missing readback after a write, stationary position despite `playing`, and unknown HTTP 200 bodies.

## Limitations

Regressions exercise the model, actual HTTP/TCP client, and store on macOS. They do not test SwiftUI, ATS/tvOS local-network permissions, or audio. The tvOS build and application test in a simulator with a real amplifier are separate steps in the [testing guide](../docs/testing.md). Neither `swift test` nor `xcodebuild test` is configured.

The regression runner also compiles the consumer-facing listening presentation. Its radio-identity check verifies station fallback, omission of absent artist, live indication and the broadcast artwork decision. Actual icon rendering, focus movement, two-line layout and native materials require application acceptance.

Reported source format checks exercise the public listening presentation: compact codec/sample-rate output with regional numbers, known lossy bitrate, qualified bit depth in information, full identity, preservation of original codec/MIME values, unknown-codec conservatism and omission of missing fields. These assertions do not establish the amplifier output path or physical-TV readability. Native information-panel navigation and opener-focus restoration remain application acceptance.


## Native simulator probes

Stop LyngView before running `Tests/run.py`: a concurrently running app can reconnect to its loopback server and contaminate queue assertions. Stop the regression runner before starting the native fixture server.

### Safe QA entrypoint

Build once with `scripts/build.sh`, then pass an explicit tvOS simulator UUID:

```sh
export SIMULATOR_ID='<UUID of the selected tvOS simulator>'
python3 -B Tests/simulator_qa.py --simulator "$SIMULATOR_ID"
```

This command owns the paused loopback fixture and its lifetime. It refuses an occupied port before any simulator operation, validates the selected tvOS simulator and app bundle, boots/installs as needed, and launches with process-only host `127.0.0.1`, artwork layout and English language overrides. It never adopts an existing fixture or forwards to an amplifier. Fixture reads bypass environment proxies; local automation child processes omit proxy variables without changing the caller's environment. Press Ctrl-C to stop the app and fixture; SIGTERM, probe failure and command errors also trigger cleanup. It does not build or shut down the simulator.

Use `--language pl` for Polish, `--layout artwork|cinematic|typography` for the three playback layouts, `--app PATH` for another built LyngView simulator bundle, and `--output PATH` for a fresh evidence directory. The default output is a unique directory under `.build/simulator-qa/`. `--scenario` accepts `track`, `long-feedback`, `long-metadata`, `long-metadata-feedback`, `seek-stationary`, and `seek-applied`. The seek scenarios start paused at 2000 ms and respectively ignore or apply a seek; the result records the actual position reads and writes.

By default, a successful run retains only `result.json`: its summary includes probe checks, fixture write/read counts and up to the last 20 writes and position reads. On failure or interruption it also retains up to six recent probe evidence files, including a failure screenshot when available. It removes only artifacts created by the run, not other files placed in the output directory. `--keep-artifacts` retains every step snapshot and screenshot, the full fixture logs and the separate probe result. The summary records free bytes on the output filesystem before and after the run; the latter is measured before the final summary write.

`failureCategory` distinguishes an `app` assertion failure from `infrastructure` failures such as an unavailable automation client, watchdog timeout or unhealthy accessibility snapshot, and from `interrupted`. Cleanup errors are reported separately and never turn a failed run into a pass. After a watchdog expires the probe stops the timed-out command and attempts bounded cleanup of its private session; it does not retry the remote action or resume the scenario. A subsequent run is a new, explicit attempt, not proof the failed run passed.

### Information navigation probe

With the trusted `agent-device` CLI and Node on PATH:

```sh
python3 -B Tests/simulator_qa.py --simulator "$SIMULATOR_ID" --probe information
python3 -B Tests/simulator_qa.py --simulator "$SIMULATOR_ID" --probe information --language pl
```

The launcher runs `SimulatorInformationProbe.js` against `long-metadata-feedback` or `long-metadata`. It checks two-column preset navigation, Information scrolling and focus restoration, direct Settings access, the partial connection explanation and Diagnostics shortcut, address cancellation, and an empty write log. It uses Siri Remote directions/Select/Back, native accessibility geometry, focus and screenshots. It does not activate a preset, change the layout, edit the host or issue playback commands.

The probe then makes the local fixture return HTTP 503 for reads while Presets is open. It checks that the panel reports disconnection rather than an empty list and focuses Close. After dismissal, Up reaches Information from both Reconnect and Connection, Down returns to Reconnect, and opening Information and pressing Back restores its opener while offline. The Settings connection summary must focus Reconnect before Edit address and leave endpoint details to Diagnostics. The probe restores fixture reads before cleanup. This simulates a read failure, not physical network loss.

Follow the [observer-visible automation rules](../docs/testing.md#observer-visible-automation); background-only navigation requires prior user agreement. By default snapshots are captured for navigation, while screenshots are taken only for visual assertions and failure evidence; `--keep-artifacts` also captures screenshots for each step. A passed native probe does not verify VoiceOver speech, physical-TV readability, real amplifier behavior or another tvOS runtime. Native probes are intentionally separate from `Tests/run.py`.

### Focus and seek probes

These use the same safe launcher, native session, raw accessibility focus, screenshots and cleanup as Information. Run a quick focus sample or the longer counts across layouts A/B/C:

```sh
python3 -B Tests/simulator_qa.py --simulator "$SIMULATOR_ID" --probe focus --up-tries 3 --down-tries 2 --exit-tries 1
for layout in artwork cinematic typography; do
  python3 -B Tests/simulator_qa.py --simulator "$SIMULATOR_ID" --probe focus --layout "$layout" --up-tries 21 --down-tries 10 --exit-tries 5
  python3 -B Tests/simulator_qa.py --simulator "$SIMULATOR_ID" --probe focus --layout "$layout" --noseek --up-tries 3 --down-tries 2
done
python3 -B Tests/simulator_qa.py --simulator "$SIMULATOR_ID" --probe seek
```

Focus rotates the Up starting point across Resume, Previous and Next, tests Down from the header and counts exits in both directions. Failed entries are recorded in `exitSkipped`; both exit counts must reach the requested number. `--noseek` disables fixture seek capability for the run, expects header/transport fallback and skips exits. Counts and misses are in the summary's probe result; any miss, incomplete exit count or fixture write fails the run.

The focus probe also lets playback enter quiet listening, pauses it and removes all transport controls on stop. Right and Select must open Information from Presets, and Back must return to the stopped surface without a player write.

Seek defaults to `seek-applied`. From transport it verifies progress has native focus, drafts Right and commits Select, then repeats from the still-focused bar. Each commit must produce exactly one +10,000 ms seek write and the corresponding loopback position readback; drafting must not write. Use `--keep-artifacts` to retain the full log. These probes cannot establish real amplifier behavior.

### Visual OCR

The low-level `python3 Tests/serve_simulator.py` fixture binds **127.0.0.1:8080 only**, has no TCP listener and never forwards to an amplifier. Prefer the safe entrypoint, which also owns app lifecycle.

For feedback visibility, compile the screenshot probe once:

```sh
xcrun swiftc Tests/CheckScreenshotText.swift -o .build/CheckScreenshotText
xcrun simctl io "$SIMULATOR_ID" screenshot .build/feedback.png
.build/CheckScreenshotText .build/feedback.png 'End of fixture warning.' 32
```

The final argument is the required bottom margin in screenshot pixels. An optional `literal` argument preserves punctuation for checks such as `'44,1 kHz'`. OCR may misread glyphs and its first use may initialize recognition resources; inspect screenshots too. It verifies text presence and margin, not contrast, focus, physical-TV readability or audio.
