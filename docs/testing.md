# LyngView testing and acceptance

[development.md](development.md) covers building and installation. [Tests/README.md](../Tests/README.md) defines regression coverage. This document defines application-surface tests and distinguishes their results from compilation and model checks.

## Local checks

Run from the repository root:

```sh
python3 Tests/run.py
scripts/build.sh
```

Regressions use loopback only; an occupied port aborts the run. Passing checks do not verify SwiftUI, local-network permissions, or amplifier effects. A successful build verifies compilation, not application behavior.

For isolated native simulator QA, use the [safe QA entrypoint](../Tests/README.md#safe-qa-entrypoint), not the app's ordinary launch with its configured host. Run [Information navigation](../Tests/README.md#information-navigation-probe) with `--probe information` or [focus and seek](../Tests/README.md#focus-and-seek-probes) with `--probe focus` or `--probe seek`. Each runs against the owned loopback fixture and records app-surface evidence separately from model checks.

For reproducible traffic measurements see [traffic modes](../Tests/Traffic.md). Keep startup separate from steady playback. Record source changes and the measurement window; historical request rates are not universal firmware limits.

## Application acceptance

### Observer-visible automation

For interactive simulator QA with agent-device, keep the tested simulator's display visible on the Mac desktop in Device Hub (or Simulator, depending on Xcode). Foregrounding the app inside the simulator does not make its display window visible on the desktop. When the user is observing remotely, confirm that they see LyngView on the exact simulator being controlled before continuing with test navigation; repeat this confirmation after switching devices. Use background-only UI testing only when agreed with the user. This visibility requirement does not impose pauses between commands or apply to command-line builds and regression checks.

### Acceptance procedure

Install the app in a simulator or on Apple TV. Navigate with directional controls, Select, Back/Menu, and Play/Pause. Record the device, tvOS, app version, amplifier model/firmware, and playback source. State whether the test used a local mock or a real amplifier.

Coordinate hardware playback tests with the user: preset selection, transport, and modes have real effects. Record the initial preset/mode and restore them afterward. `setData` is not a safe API discovery probe. Use an isolated environment for simulated failures; a physical LAN-loss test requires separate agreement.

UI labels below use the Polish localization; the app also supports English.

| Area | Procedure and completion criterion |
| --- | --- |
| Connection | Check the default host, saving a valid hostname/IPv4 address, rejecting schemes and ports, canceling the form, and focus restoration. After saving, the app connects to the selected host. |
| Metadata | Start a source with metadata, such as Spotify Connect. Compare title, artist, album, artwork, and available parameters with the amplifier UI. Missing fields must not receive invented values. |
| Track transport | Start from a middle track in a playlist. Check next/previous, pause/resume, and Play/Pause. Confirm track identity and stopped/advancing position on the amplifier, not just the app message. Play/Pause must not control playback while panels are open. |
| Changes during quiet listening | Let the controls hide, pause at the source, then stop with no track or transport. Presets must receive focus. Right and Select open Information, Back returns to its opener. With one saved radio station, check that unavailable Previous and Next are absent. |
| Seek and progress | For a source supporting seek, check Left/Right ±10 s, Select, track boundaries, and cancellation on leaving the bar. Confirm the position change on the device. Check playing, paused, stopped, and track changes; a draft for the old track must not apply to the new one. |
| Freshness | In a controlled environment, stop position delivery: after 3 s the bar stops extrapolating and shows a message. Check reconnection and recovery of current data. Label mock results separately from physical LAN loss. |
| Modes | Under **Informacje → Ustawienia → Tryb odtwarzania**, check available shuffle/repeat modes, confirm the setting by reading it back, and restore the previous mode. Reading a setting does not verify the behavior of an entire playlist. |
| Presets | Compare names and slot numbers, empty-slot filtering, refresh, and activation of two entries. Confirm playing and exact source identity on the amplifier. A replaced slot requires a new selection. In isolated loopback acceptance, verify confirmed and unconfirmed Select in English and Polish, the complete write log, warning visibility even alongside a list error, and focus returning to an available tile after waiting. Remove the focused slot and verify focus moves to an available tile or Refresh; disconnect and verify Close returns to connection recovery. Check Back and Close restore the opener focus. For the late-result race, launch the isolated debug simulator with `--hold-preset-confirmation`. Select a preset and verify the owned fixture reports `presetHoldWaiting` after the store confirms it. Dismiss the sheet, reopen Presets while that result is held, and call the fixture's `/__test/release-confirmed` endpoint. Require its HTTP 200 and a subsequent fixture state with `presetHoldReleased` true and `presetHoldIdentity` false: the latter records that the sheet rejected the resumed result because it belonged to the earlier opening. Verify the second sheet stays open and retain both openings, the hold/release, acknowledgement and write log. A missing acknowledgement, timeout or failed release is inconclusive. This simulator-only hook holds a confirmed result after the store returns; it does not change release navigation or rely on ending the session. |
| Radio | Check previous/next station and wraparound. Stop produces stopped; resume starts the same live station. After stopping, check Home/return and Play/Pause. A host/input/source change or process restart invalidates the resume context. Radio without duration shows **Na żywo**. |
| Diagnostics and TCP | Compare model/firmware, input, volume, mute, RoomPerfect, and Voicing with the device. Check refresh, an independent TCP error, and reconnection. Missing values remain unavailable. |
| Layouts A/B/C and focus | Check layout selection, selection marking, persistence after restart, and switching offline. In each layout, check transport, seek, leaving the bar, Back, and focus restoration from panels. Include disabled controls, errors, missing artwork, and long metadata. |
| Information and Settings | Information starts at the top with visible focus on its reading area. Read Track, then Source/Source format columns, including full long values and all reported format fields. Down reaches Settings/Close; Left/Right traverses actions. Settings starts on Playback appearance; Back/Done/Cancel return one level and restore the opener. Return from Settings restores both Information scroll position and Settings focus. Metadata updates must not steal focus. Check missing/empty sections, radio/no duration, offline historical identity without historical format, offline connection access, and leaving a mode entry disabled by a source change. |
| Localization | Check primary Polish and English language variants, then an unsupported primary language with secondary Polish (English UI). Keep a Polish region with English UI and verify comma decimal formatting in audio parameters. Check all panels, errors and accessibility labels; device names and metadata remain unchanged. Change the primary language in system settings, return to the app and check translation refresh without losing the host/layout. The bilingual network-permission purpose follows tvOS localization rules. |
| Quiet listening | With connected playing content, wait 8 seconds without input. Confirm input, volume, artwork/title/artist stay in place, controls and time counters disappear and live radio keeps one Live label. Check Minimal hides album, progress and format, Standard retains album and a thin lower progress bar, and Hi-Fi also retains available format and profile. First direction and first Select must reveal only, restoring prior available focus without writes or seek. A subsequent visible Select acts normally. Dedicated Play/Pause remains a command; Back retains navigation. Verify pause, seek draft, error, open panels and suspension prevent hiding, active return starts visibly, and metadata/artwork updates do not reset inactivity. Check A/B/C and EN/PL. |
| Automatic screen saver | On a physical Apple TV, leave a playing track and then live radio on the listening surface without remote input beyond the configured screen saver interval. Confirm the listening surface remains visible and OLED dimming still works when enabled. Check that the system can start the screen saver again after pause, stop, disconnect, opening a panel or leaving the app. Resume playback and return to the listening surface to verify the hold is restored. |
| Physical television | Assess readability at 2–3 m, contrast with varied artwork, safe margins, and focus visibility. Simulator checks do not replace this assessment. |

HTTP 200 acceptance or a write-confirmation message is insufficient to establish a command effect. Record separately: regressions, build, application navigation, amplifier reads, user confirmation, and listening. Do not mark skipped steps as passed.

## Verification status

Earlier builds were tested on Apple TV with a TDAI-2210 running firmware 1.1.8. Those observations covered basic transport, seeking, metadata, focus and readability at 2–3 m. They do not establish that the current build has passed physical acceptance. Repeat the relevant checks above after UI or protocol changes.

Simulator tests with loopback fixtures cover long metadata, English and Polish layouts, focus and scrolling, command feedback, and returning from nested panels. They cannot establish the audible effect of a command.

Open coverage includes physical LAN loss, full radio acceptance on Apple TV, a native save to a different amplifier host, VoiceOver speech, tvOS 17 runtime rendering, listening, AirPlay/Tidal, every mode combination, and App Store distribution. A public versioned TDAI-2210 HTTP specification was not confirmed in the collected sources; the contract is based on the tested device's web code and responses.

## Command feedback and constrained layouts

Confirmed command success is transient (three seconds) and is cleared on opening a panel, changing the Information destination or losing current playback. Navigation while a command is pending suppresses only that command's later success, not an error or unconfirmed outcome. A command initiated in the panel can still show its own confirmation. Native verification changed the mode to Shuffle, returned to Information and reopened Playback mode: the old confirmation was absent 1.5 seconds after it appeared, before its expiry interval.

For layout acceptance, select `--scenario long-metadata-feedback` in the safe QA entrypoint (or the low-level fixture server). Check at most six lines of track credits and format in A and B, except when B can fit a second artist line below a four-line title without crowding the format or controls. Check the three-line source preview and full description below signal details in Information, usable artwork, a short warning with at least 32 px below it at 1080p and the full device warning in Diagnostics. In B, a fallback thumbnail may be wholly omitted when it cannot retain a usable size; a clipped fragment is not acceptable. Inspect both seekable and nonseekable progress: one accessible position name/value, while the elapsed and remaining counters remain visible. For a two-hour track, a single seek step must leave both the actual position and the draft visible. Keep VoiceOver speech and physical-TV viewing-distance checks separate.
