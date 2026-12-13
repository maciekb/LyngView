# Simulator traffic measurement

Build the tvOS simulator app with `scripts/build.sh` first. Choose an available tvOS simulator UDID. The runner installs the supplied app and terminates any running LyngView instance on that simulator; it stops the launched app and its owned fixture on exit. It does not use a debugger, packet capture, or additional network polling. It records app-client events only; artwork and system traffic are not included.

The default is an isolated, paused loopback fixture on `127.0.0.1:8080`. Port 8080 must be free. TCP status and the control WebSocket are not supplied by this fixture, so their connection failures do not represent a real amplifier. Run the fixture proof with:

```sh
scripts/measure-traffic.sh --simulator '<TVOS-UDID>' --duration 180 --output /tmp/lyngview-traffic.json
```

The output must be a new file. Inspect its `fixture_writes`, which should be empty, and the startup and steady counts. This proves only the fixture run, not real-device behavior. The fixture's artificial event cadence is not representative of hardware. Rebuild before measuring after source changes.

For an explicitly authorized observation of a real amplifier, specify both mode and host:

```sh
scripts/measure-traffic.sh --simulator '<TVOS-UDID>' --duration 180 --mode live-readonly --host tdai2210.local --output /tmp/lyngview-live.json
```

Read-only mode blocks all app `setData` requests, including GET writes. Event queue subscription and unsubscription remain enabled. Live control is a separate opt-in: pass `--mode live-control` and one or more `--allow pause`, `--allow stop`, `--allow next`, or `--allow previous` arguments. Only the exact named player operations are permitted; they are not sent automatically. User interaction can trigger an allowed operation, and pause is a toggle. Presets, seeking, play-mode changes, source, volume and power operations are not authorized. Never authorize operations without the amplifier owner's agreement. HTTP success does not establish an audible effect.

The app's `NetworkMetrics` records monotonic events to a temporary file in its simulator data container. The report splits the first 30 seconds from the remaining 150 seconds by default; `--startup` changes the boundary and must be less than `--duration`. The window begins when the store is initialized, and launch/termination scheduling may leave the end of the observation slightly short. HTTP counts are request starts by API kind, TCP counts are commands sent, and WebSocket counts are received application messages; the control client sends no application messages, so tx is zero. Reconnects and errors count observed client events, not distinct underlying failures. Track and source changes are counted when the store observes a change from a known prior identity; changes while disconnected may be missed. The report contains no track titles or request payloads. Normal app launches do not enable instrumentation or measurement restrictions.
