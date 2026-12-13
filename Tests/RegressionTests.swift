import Foundation
import Darwin

@MainActor
final class FeedbackSleepGate {
    private(set) var scheduled = 0
    private(set) var resumed: Set<Int> = []
    private var pending: [Int: CheckedContinuation<Void, Never>] = [:]

    func sleep() async {
        let index = scheduled
        scheduled += 1
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            pending[index] = continuation
        }
        resumed.insert(index)
    }

    func resume(_ index: Int) {
        pending.removeValue(forKey: index)?.resume()
    }
}

@main struct RegressionTests {
    @MainActor static var checks = 0
    @MainActor static func expect(_ value: Bool, _ label: String) throws {
        guard value else { throw NSError(domain: label, code: 1) }
        checks += 1
    }
    static func fixture<Value: Decodable>(_ name: String, as type: Value.Type) throws -> Value {
        try JSONDecoder().decode(type, from: Data(contentsOf: URL(fileURLWithPath: "Tests/Fixtures/\(name).json")))
    }
    static func control(_ path: String, _ values: [String: Any] = [:]) async throws -> [String: Any] {
        var url = URLComponents(string: "http://127.0.0.1:8080/__test/\(path)")!
        if !values.isEmpty {
            url.queryItems = [URLQueryItem(name: "value", value: String(decoding: try JSONSerialization.data(withJSONObject: values), as: UTF8.self))]
        }
        let (data, _) = try await URLSession.shared.data(from: url.url!)
        return try JSONSerialization.jsonObject(with: data) as! [String: Any]
    }
    @MainActor static func wait(line: Int = #line, _ predicate: () -> Bool) async throws {
        for _ in 0..<150 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(30))
        }
        throw NSError(domain: "Timed out waiting for expected store state at line \(line)", code: 1)
    }
    @MainActor static func main() async {
        do {
            if CommandLine.arguments.contains("--traffic-check") {
                let client = try AmplifierAPI(host: "127.0.0.1")
                let allowNext = ProcessInfo.processInfo.environment["LYNGVIEW_TRAFFIC_MODE"] == "live-control"
                for action in [PlaybackAction.previous, .next] {
                    do {
                        try await client.send(action)
                        try expect(allowNext && action == .next, "unauthorized command succeeded")
                    } catch AmplifierAPI.APIError.response {
                        try expect(!allowNext || action != .next, "authorized command was blocked")
                    }
                }
                let state = try await control("state")
                try expect((state["writes"] as? [Any])?.count == (allowNext ? 1 : 0),
                           "only explicitly authorized writes reach loopback")
                print("PASS: traffic write policy")
                return
            }
            var retry = RetryBackoff(base: 2)
            let delays = (0..<6).map { _ in retry.next() }
            try expect(zip(delays, [2.0, 4, 8, 15, 30, 30]).allSatisfy { abs($0 - $1) <= $1 * 0.11 && $0 <= 30 },
                       "retries grow with bounded jitter and cap at 30 seconds")
            retry.reset()
            try expect(retry.next() <= 2.2, "healthy connection resets retry delay")
            var guardrail = PollGuard()
            let start = ContinuousClock.now
            for _ in 0..<3 { try await guardrail.throttle(empty: true, since: .now) }
            try expect(start.duration(to: .now) >= .milliseconds(740), "rapid empty polls cannot spin")
            try await run()
            print("PASS: \(checks) regression assertions")
        } catch { print("FAIL: \(error)"); exit(1) }
    }
    @MainActor static func testProgressRouting(playID: Playback.PlayID) throws {
        var remote = ListeningRemote()
        var controls = ListeningRemote.Controls(connected: true, primary: true, previous: true, next: true)
        func move(_ direction: ListeningRemote.Direction, from focus: ListeningRemote.Focus, native: Bool = false) -> ListeningRemote.Decision {
            remote.receive(.move(direction, enteredProgress: native), from: focus, controls: controls, now: 1)
        }
        try expect(move(.up, from: .primary) == .focus(.presets) && move(.down, from: .more) == .focus(.primary),
                   "nonseekable playback bypasses progress in both directions")
        controls.progress = .init(playID: playID, position: 5_000, duration: 18_000)
        try expect(move(.down, from: .settings) == .focus(.seek), "Settings returns to the available progress bar")
        try expect(move(.up, from: .previous) == .focus(.seek) && move(.down, from: .presets) == .focus(.seek),
                   "both rows can enter progress")
        try expect(move(.up, from: .seek, native: true) == .none && move(.up, from: .seek) == .focus(.presets),
                   "native entry consumes only the entering press")
        _ = move(.left, from: .seek)
        try expect(remote.draft?.target == .absolute(0), "Seek draft stops at the beginning")
        _ = move(.right, from: .seek)
        _ = move(.right, from: .seek)
        let end = ListeningRemote.SeekDraft(playID: playID, target: .absolute(18_000))
        try expect(remote.receive(.select, from: .seek, controls: controls, now: 2) == .seek(end) && remote.draft == nil,
                   "Select commits the bounded Seek draft once")
        _ = move(.right, from: .seek)
        try expect(move(.down, from: .seek) == .focus(.primary) && remote.draft == nil, "leaving progress cancels the draft")
        _ = move(.right, from: .seek)
        controls.progress = .init(playID: .init(timestamp: playID.timestamp + 1, systemMemberId: playID.systemMemberId),
                                  position: 0, duration: 18_000)
        try expect(remote.receive(.select, from: .seek, controls: controls, now: 3) == .none && remote.draft == nil,
                   "a changed track cannot receive an earlier Seek draft")
        controls.progress = .init(playID: playID, position: 88_000, duration: 562_000, playing: true)
        _ = move(.right, from: .seek)
        let advanced = ListeningRemote.Progress(playID: playID, position: 103_000, duration: 562_000, playing: true)
        controls.progress = advanced
        try expect(remote.draft?.target.position(from: advanced.position, duration: advanced.duration) == 113_000,
                   "a forward step still points ten seconds ahead after fifteen seconds of playback")
        _ = move(.left, from: .seek)
        try expect(remote.receive(.select, from: .seek, controls: controls, now: 3) == .none,
                   "opposite steps cancel rather than submitting a zero-distance seek")
        _ = move(.left, from: .seek)
        try expect(remote.draft?.target.position(from: 118_000, duration: 562_000) == 108_000,
                   "a backward step follows playback until committed")
        controls.progress?.stale = true
        try expect(remote.receive(.select, from: .seek, controls: controls, now: 3) == .none && remote.draft == nil,
                   "a stale sample cannot commit an existing draft")
        _ = move(.right, from: .seek)
        try expect(remote.draft == nil && move(.down, from: .seek) == .focus(.primary),
                   "a stale bar rejects edits but still lets focus leave")
        controls.progress = .init(playID: playID, position: 560_000, duration: 562_000, playing: true)
        _ = move(.right, from: .seek)
        try expect(remote.draft?.target.position(from: 561_000, duration: 562_000) == 562_000,
                   "fresh playback restores seeking up to the track boundary")
        controls.progress = .init(playID: playID, position: 562_000, duration: 562_000, playing: true)
        try expect(remote.receive(.select, from: .seek, controls: controls, now: 3) == .none && remote.draft == nil,
                   "playback reaching the draft before Select cancels the command")
        try expect(SeekTarget.relative(10_000).position(from: 561_990, duration: 562_000) == nil,
                   "a fractional remainder rounding to zero is not a seek target")
        controls.progress = advanced
        remote.update(eligible: true, now: 4)
        _ = remote.receive(.move(.right), from: .seek, controls: controls, now: 5)
        remote.update(eligible: true, now: 35)
        try expect(remote.isQuiet && remote.draft == nil, "quiet listening cancels uncommitted progress")
    }

    static func waitForHeldSlot() async throws {
        for _ in 0..<150 {
            if try await control("state")["slotEventHeld"] as? Bool == true { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw NSError(domain: "No delayed slot event", code: 1)
    }

    @MainActor static func testControl() async throws {
        let port = UInt16(ProcessInfo.processInfo.environment["LYNG_CONTROL_PORT"]!)!
        let policy = ObservationPolicy(reconnectDelay: 0.2, statusPort: 18484, controlPort: port, controlSilence: 1.5)
        let store = PlaybackStore(policy: policy)
        let inputs: [[String: Any]] = [
            ["id": 48, "name": "Cinema", "streaming": false],
            ["id": 72, "name": "airable", "streaming": true]
        ]
        let external: [String: Any] = ["status": ["input": 48, "volume": -808, "mute": false, "roomperfect": 9, "voicing": 1]]
        let initial: [[String: Any]] = [
            ["protocol": ["device_type": "TDAI2210"]], external, ["input": ["setup": inputs]],
            ["voicing": ["list": [["name":"Flat"], ["name":"Soft"]]]],
            ["roomperfect": ["rp_list": [["id":9, "name":"Global"]]]],
            ["device": ["version_list": [["name":"System", "version":"1.1.8"]]]]
        ]
        _ = try await control("reset")
        _ = try await control("config", ["controlFrames":initial])
        let observation = Task { await store.observe(host: "127.0.0.1") }
        defer { observation.cancel() }
        try await wait { store.amplifierStatus?.firmware != nil }
        let status = store.amplifierStatus
        try expect(store.connected && status?.inputName == "Cinema" && status?.volumeDB == -80.8
                   && status?.roomPerfect == "Global" && status?.voicing == "Soft"
                   && store.metrics.summary().http == 0 && store.metrics.summary().tcp == 0,
                   "renamed external input connects with one passive control session and no player polling")
        store.setPresetPanelVisible(true)
        try await wait { store.presetSubscriptionActive && !store.presets.isEmpty }
        try expect(store.playback == nil && !store.isAvailable(.next), "preset browsing cannot revive stale player data")
        store.setPresetPanelVisible(false)
        try await wait { store.metrics.summary().queues == 0 && !store.presetSubscriptionActive }
        _ = try await control("config", ["controlFrames":[["status":["input":72]]]])
        try await wait { store.playback?.title == "Fixture Track" }
        try expect(store.amplifierStatus?.inputName == "airable" && store.metrics.summary().queues == 1,
                   "streaming input starts a single anchored player subscription")
        _ = try await control("config", ["controlFrames":[external]])
        try await wait { store.metrics.summary().queues == 0 && store.playback == nil }
        try expect(store.connected && !store.canResume && store.timing.position == nil, "external change clears stream controls and timing")
        try expect(!store.isPlaying, "an external input alone must not keep the display awake")
        try await wait { store.amplifierStatus?.inputName == "Fixture, Input" && store.playback != nil }
        try expect(store.metrics.summary().tcp > 0, "silent control socket restores TCP and HTTP")
        _ = try await control("config", ["controlFrames":initial])
        try await wait { store.controlStreaming == false && store.metrics.summary().queues == 0 }
        _ = try await control("config", ["controlFrames":[["status":["input":99]]]])
        try await wait { store.controlStreaming == nil && store.playback != nil }
        try expect(store.connected, "unmapped input cannot leave player observation suspended")
        _ = try await control("config", ["controlFrames":initial])
        try await wait { store.controlStreaming == false && store.metrics.summary().queues == 0 }
        store.setPresetPanelVisible(true)
        try await wait { store.presetSubscriptionActive && !store.presets.isEmpty && !store.loadingPresets }
        let preset = store.presets[0]
        _ = try await control("config", ["presetSlotReads":[], "presetSlotDelay":[String(preset.id):0.6]])
        let activation = Task { await store.playPreset(preset) }
        var reading = false
        for _ in 0..<50 {
            if (try await control("state")["presetSlotReads"] as? [Int])?.contains(preset.id) == true {
                reading = true
                break
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        try expect(reading && store.sending, "preset slot validation is in flight")
        let stream = [["status":["input":72]]]
        _ = try await control("config", ["controlFrames":stream, "presetSlotDelay":[:]])
        try await wait { store.controlStreaming == true }
        let aborted = await activation.value
        let writes = try await control("state")["writes"] as! [[String:Any]]
        try expect(aborted == .notConfirmed && writes.isEmpty, "a source switch during slot validation prevents the preset write")

        _ = try await control("config", ["controlFrames":[external], "controlAfterPreset":stream, "presetReadDelay":0.2])
        try await wait { store.controlStreaming == false && store.presetSubscriptionActive }
        let confirmed = await store.playPreset(preset)
        let dispatched = try await control("state")["writes"] as! [[String:Any]]
        try expect(confirmed == .confirmed && store.controlStreaming == true && dispatched.count == 1,
                   "the dispatched preset can confirm its own switch to streaming without repeating the write")
        observation.cancel()
        await observation.value
        let final = try await control("state")
        try expect(final["clientSentData"] == nil && (final["queueSizes"] as! [String:Int]).values.allSatisfy { $0 == 0 },
                   "passive observation never sends control data and removes every player subscription")
    }

    @MainActor static func testIdlePoll() async throws {
        func waitForPoll(_ seconds: Int) async throws {
            for _ in 0..<100 {
                if try await control("state")["lastPollTimeout"] as? Int == seconds { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw NSError(domain: "No poll with timeout \(seconds)", code: 1)
        }
        _ = try await control("reset")
        let idle: [String: Any] = ["state":"stopped", "trackRoles":[:], "mediaRoles":[:]]
        _ = try await control("config", ["player":idle, "playerEvents":true])
        let store = PlaybackStore(policy: ObservationPolicy(statusPort: 18484, controlPort: nil))
        let observation = Task { await store.observe(host: "127.0.0.1") }
        defer { observation.cancel() }
        try await waitForPoll(15)
        try expect(store.connected && store.playback?.state == "stopped", "idle input uses longer polling after a short initial drain")
        let track = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: "Tests/Fixtures/active.json")))
        _ = try await control("config", ["player":track])
        try await waitForPoll(2)
        try expect(store.playback?.title == "Fixture Track", "player event restores fast track polling")
        _ = try await control("config", ["player":idle, "idleDelay":6])
        try await waitForPoll(15)
        try expect(store.hasSavedPresets == nil, "unread slots do not imply an empty preset list")
        store.setPresetPanelVisible(true)
        try await waitForPoll(2)
        try await wait { store.presets.first?.path == "fixture:station-a" }
        try expect(store.hasSavedPresets == true, "saved slots make the stopped preset suggestion actionable")
        _ = try await control("config", ["presets": [String: String]()])
        try await wait { store.hasSavedPresets == false }
        try expect(store.presets.isEmpty, "a confirmed empty page removes the previous saved station")
        let queues = try await control("state")["queueSizes"] as! [String:Int]
        try expect(Array(queues.values) == [13] && store.metrics.summary().errors == 0,
                   "preset list interrupts idle wait without reconnecting or reporting a network failure")
        _ = try await control("config", ["presets": ["19": ["title": "Station", "path": "fixture:19"]]])
        await store.refreshVisiblePresets()
        try expect(store.presets.map(\.id) == [19], "panel discovers a saved slot outside the live subscriptions")
        _ = try await control("config", ["presets": [String: String]()])
        await store.refreshVisiblePresets()
        try expect(store.presets.isEmpty, "panel drops a removed slot outside the live subscriptions")
        store.setPresetPanelVisible(false)
        let reads = try await control("state")["presetPageReads"] as? Int
        await store.refreshVisiblePresets()
        let closedReads = try await control("state")["presetPageReads"] as? Int
        try expect(reads != nil && closedReads == reads, "no periodic preset page reads outside the panel")
        try expect(store.hasSavedPresets == false, "closing the panel retains a confirmed empty list")
        observation.cancel()
        await observation.value
    }

    @MainActor private static func testCinematicTitles() throws {
        let concerto = "Piano Concerto No. 2 in C minor, Op. 18 recorded in Amsterdam — II. Adagio"
        let movement = fittedTitle(concerto, keepEnding: true) { $0.count <= 49 }
        try expect(movement == "Piano Concerto No. 2 in C minor,… — II. Adagio",
                   "cinematic titles keep the movement and shorten at complete words")
        let remasterSuffix = " — Remastered in 2025"
        let reissue = fittedTitle("Live in Berlin" + remasterSuffix + " (Deluxe collection)" + remasterSuffix,
                                  keepEnding: true) { $0.count <= 54 }
        try expect(reissue == "Live in Berlin…" + remasterSuffix, "a repeated edition does not straddle the ellipsis")
        let ensemble = "Orchestra, Choir; Soloist & Conductor"
        try expect(fittedArtist(ensemble) { $0.count <= 21 } == "Orchestra, Choir…",
                   "artist truncation keeps whole credits before a semicolon")
        try expect(fittedArtist(ensemble) { $0.count <= 14 } == "Orchestra…",
                   "artist truncation avoids a partial name after a comma")
        try expect(fittedArtist(ensemble) { $0.count <= 30 } == "Orchestra, Choir; Soloist…",
                   "artist truncation removes dangling conjunctions")
        try expect(fittedArtist("Berlin Symphony Orchestra") { $0.count <= 20 } == "Berlin Symphony…",
                   "a single long ensemble is cut at a word boundary")
        try expect(fittedArtist("Simon & Garfunkel") { $0.count <= 18 } == "Simon & Garfunkel",
                   "credits that fit keep their full names")
    }

    @MainActor private static func testConnectionHealth() throws {
        var status = AmplifierStatus(volumeDB: -40, muted: false, inputName: "Optical")
        try expect(ConnectionHealth(connected: true, status: status) == .connected,
                   "an external input with telemetry needs no HTTP playback")
        try expect(ConnectionHealth(connected: false, status: status) == .partial,
                   "telemetry alone does not imply a working player")
        status.muted = nil
        try expect(ConnectionHealth(connected: true, status: status) == .partial &&
                   ConnectionHealth(connected: true, status: nil) == .partial,
                   "missing mute or unavailable telemetry is not a full connection")
        try expect(ConnectionHealth(connected: false, status: nil) == .disconnected,
                   "both channels unavailable means disconnected")
    }

    @MainActor static func run() async throws {
        let station = try JSONDecoder().decode(Playback.self, from: Data(#"{"state":"playing","mediaRoles":{"title":"Evening Radio","mediaData":{"metaData":{"radioStation":true}}}}"#.utf8))
        let listening = ListeningPresentation(playback: station, connected: true, stationTitle: nil, inputName: nil)
        try expect(listening.title == "Evening Radio" && listening.artist == nil && listening.isLive && listening.artworkSymbol == "dot.radiowaves.left.and.right", "listening surface shows station identity and broadcast without unknown metadata")
        let broadcast = try JSONDecoder().decode(Playback.self, from: Data(#"{"state":"playing","trackRoles":{"title":"Miles Davis - So What"},"mediaRoles":{"title":"Radio Jazz","mediaData":{"metaData":{"radioStation":true}}}}"#.utf8))
        let onAir = ListeningPresentation(playback: broadcast, connected: true, stationTitle: "Old preset", inputName: nil)
        try expect(onAir.stationName == "Radio Jazz" && onAir.title == "So What" && onAir.artist == "Miles Davis"
                   && listening.stationName == nil, "radio keeps the station alongside song credits without repeating a station-only title")
        let eponymous = try JSONDecoder().decode(Playback.self, from: Data(#"{"trackRoles":{"title":"Blackbird","mediaData":{"metaData":{"artist":"The Beatles","album":" THE BEATLES "}}}}"#.utf8))
        let whiteAlbum = ListeningPresentation(playback: eponymous, connected: true, stationTitle: nil, inputName: nil)
        try expect(whiteAlbum.listeningAlbum == nil && whiteAlbum.informationSections[0].rows.last?.value == "THE BEATLES",
                   "artist-named albums stay available in Information without a duplicate listening row")
        var activity = ListeningRemote()
        var controls = ListeningRemote.Controls(connected: true, primary: true, next: true)
        activity.focusChanged(to: .next)
        activity.update(eligible: true, now: 0)
        var deadlineActivity = activity
        try expect(deadlineActivity.inactivityDeadline == 8, "eligible listening schedules one inactivity deadline")
        _ = deadlineActivity.receive(.move(.right), from: .next, controls: controls, now: 5)
        try expect(deadlineActivity.inactivityDeadline == 13, "remote input resets the inactivity deadline")
        deadlineActivity.update(eligible: true, now: 8)
        try expect(!deadlineActivity.isQuiet, "an earlier cancelled deadline cannot quiet after input")
        deadlineActivity.update(eligible: false, now: 31)
        try expect(deadlineActivity.inactivityDeadline == nil, "ineligible listening cancels the deadline")
        deadlineActivity.update(eligible: true, now: 32)
        try expect(deadlineActivity.inactivityDeadline == 40, "resuming eligibility starts a fresh deadline")
        activity.update(eligible: true, now: 7.999)
        try expect(!activity.isQuiet, "controls remain visible before eight seconds")
        activity.update(eligible: true, now: 8)
        try expect(activity.isQuiet, "playing listening surface quiets at eight seconds")
        try expect(activity.inactivityDeadline == nil, "quiet listening has no pending deadline")
        try expect(activity.receive(.select, from: .quietReceiver, controls: controls, now: 31) == .focus(.next) && !activity.isQuiet,
                   "first quiet Select reveals only and restores prior available action")
        try expect(activity.receive(.select, from: .next, controls: controls, now: 32) == .activate, "visible subsequent Select performs its action")
        activity.update(eligible: true, now: 62)
        try expect(activity.isQuiet, "metadata refresh does not restart inactivity")
        controls.next = false
        try expect(activity.receive(.move(.right), from: .quietReceiver, controls: controls, now: 63) == .focus(.primary),
                   "quiet direction restores primary when previous action disappears")
        var ended = activity
        ended.focusChanged(to: .primary)
        ended.update(eligible: true, now: 72)
        try expect(ended.receive(.reveal, from: .quietReceiver, controls: .init(connected: true), now: 73) == .focus(.presets),
                   "when transport disappears during quiet, restore the presets opener")
        activity.update(eligible: true, now: 93)
        try expect(activity.receive(.back, from: .quietReceiver, controls: controls, now: 94) == .navigateBack && activity.isQuiet, "Back retains navigation without pretending it is Select")
        try expect(activity.receive(.playPause, from: .quietReceiver, controls: controls, now: 95) == .playPause(restoring: .primary) && !activity.isQuiet, "dedicated Play Pause remains a command while quiet")
        let external = ListeningRemote.canQuiet(active: true, connected: true, playing: false, externalInput: true, blocked: false)
        var tv = ListeningRemote()
        tv.update(eligible: external, now: 0)
        tv.update(eligible: external, now: 8)
        try expect(tv.isQuiet && tv.receive(.select, from: .quietReceiver, controls: .init(connected: true), now: 9) == .focus(.presets),
                   "external input hides controls and consumes the first Select without claiming playback")
        for context in [(true, true, false, false), (true, true, true, true), (true, false, true, false), (false, true, true, false)] {
            let eligible = ListeningRemote.canQuiet(active: context.0, connected: context.1, playing: context.2, blocked: context.3)
            activity.update(eligible: eligible, now: 140)
            try expect(!activity.isQuiet, "pause error panel disconnection and scene suspension reveal controls")
        }
        activity.update(eligible: true, now: 200)
        activity.update(eligible: true, now: 207.999)
        try expect(!activity.isQuiet, "active return starts a fresh visible interval")
        activity.update(eligible: true, now: 208)
        try expect(activity.isQuiet, "active return may quiet only after its own eight seconds")
        let offline = ListeningRemote.Controls(connected: false)
        try expect(activity.receive(.select, from: .quietReceiver, controls: offline, now: 231) == .focus(.connection), "disconnected reveal falls back to recovery")
        for origin in [ListeningRemote.Focus.connection, .configureConnection] {
            try expect(activity.receive(.move(.up), from: origin, controls: offline, now: 232) == .focus(.more),
                       "offline Up reaches Information from either recovery action")
        }
        try expect(activity.receive(.move(.down), from: .more, controls: offline, now: 233) == .focus(.connection),
                   "offline Down returns to Reconnect")
        let active: Playback = try fixture("active", as: Playback.self)
        try testProgressRouting(playID: active.playId!)
        let stopped: Playback = try fixture("stopped", as: Playback.self)
        let englishUS = AppLocalization(preferredLanguages: ["en"], locale: Locale(identifier: "en_US"))
        let regional = AppLocalization(preferredLanguages: ["pl"], locale: Locale(identifier: "pl_PL"))
        for (state, expected) in [("playing", "Odtwarzanie"), ("paused", "Odtwarzanie wstrzymane"),
                                  ("stopped", "Odtwarzanie zatrzymane")] {
            let unnamed = try JSONDecoder().decode(Playback.self, from: Data("{\"state\":\"\(state)\"}".utf8))
            let display = ListeningPresentation(playback: unnamed, connected: true, stationTitle: nil,
                                                inputName: nil, localization: regional)
            try expect(display.title == expected && display.missingTrackTitle == (state != "stopped")
                       && display.informationSections[0].rows.isEmpty, "no invented title or false stopped state for \(state)")
        }
        var inputState = ControlState()
        _ = try inputState.receive(Data(#"{"protocol":{"device_type":"TDAI2210"},"input":{"setup":[{"id":48,"streaming":false}]}}"#.utf8))
        for (format, rate, expected) in [
            ("PCM 16", "44.1 kHz", "PCM · 16 bit · 44,1 kHz"),
            ("PCM", "48 kHz", "PCM · 48 kHz"), ("PCM", "44,1 kHz", "PCM · 44,1 kHz"),
            ("PCM", "0 kHz", "PCM · 0 kHz"), ("PCM", "", "PCM"), ("PCM unknown", " ", "PCM unknown"),
            (" Dolby Digital ", "48 kHz ", "Dolby Digital · 48 kHz"), ("", "44.1 kHz", "44,1 kHz")
        ] {
            let frame = #"{"status":{"input":48,"audio_input_format":"\#(format)","audio_samplerate":"\#(rate)"}}"#
            let update = try inputState.receive(Data(frame.utf8))
            try expect(update.flatMap { ListeningPresentation.inputFormat($0.status, localization: regional) } == expected,
                       "input format preserves distinct reported fields: \(format), \(rate)")
        }
        try expect(ListeningPresentation.inputFormat(.init(audioInputFormat: " ", audioSampleRate: "")) == nil,
                   "empty signal fields do not create an input format")
        let inputInformation = ListeningPresentation(playback: active, connected: true, stationTitle: nil, inputName: "HDMI 1",
                                                      localization: englishUS)
        let sections = inputInformation.informationSections
        let radioService = try JSONDecoder().decode(Playback.self, from: Data(#"{"trackRoles":{"mediaData":{"metaData":{"serviceID":"airableRadios"}}}}"#.utf8))
        let radioDisplay = ListeningPresentation(playback: radioService, connected: true, stationTitle: nil,
                                                 inputName: nil, localization: regional)
        try expect(radioDisplay.serviceName == "Radio internetowe", "radio service ID is localized for listeners")
        let symphony = try JSONDecoder().decode(Playback.self, from: Data(#"{"trackRoles":{"title":"Ludwig van Beethoven: Symphony No. 9 in D Minor, Op. 125 — IV. Presto","mediaData":{"metaData":{"artist":"Berliner Philharmoniker, Herbert von Karajan, Wiener Singverein","album":"Beethoven: Symphony No. 9 in D Minor, Op. 125 — Berliner Philharmoniker & Herbert von Karajan"}}}}"#.utf8))
        let classical = ListeningPresentation(playback: symphony, connected: true, stationTitle: nil, inputName: nil)
        try expect(classical.displayAlbum == nil && classical.informationSections[0].rows.last?.value == symphony.album,
                   "repeated work and performer credits stay available in Information only")
        let edition = try JSONDecoder().decode(Playback.self, from: Data(#"{"trackRoles":{"title":"Ludwig van Beethoven: Symphony No. 9 in D Minor, Op. 125 — IV. Presto","mediaData":{"metaData":{"artist":"Berliner Philharmoniker, Herbert von Karajan","album":"Beethoven: Symphony No. 9 in D Minor, Op. 125 — Berliner Philharmoniker (Live 1977)"}}}}"#.utf8))
        let liveEdition = ListeningPresentation(playback: edition, connected: true, stationTitle: nil, inputName: nil)
        try expect(liveEdition.displayAlbum == edition.album, "distinct edition credit stays on the listening surface")
        let recital = try JSONDecoder().decode(Playback.self, from: Data(#"{"trackRoles":{"title":"Ludwig van Beethoven: Symphony No. 9 in D Minor, Op. 125 — IV. Presto","mediaData":{"metaData":{"artist":"Berliner Philharmoniker, Herbert von Karajan, Wiener Singverein, José van Dam","album":"Live in Vienna"},"resources":[{"codec":"FLAC"}]}}}"#.utf8))
        let recitalDisplay = ListeningPresentation(playback: recital, connected: true, stationTitle: nil, inputName: nil)
        try expect(recitalDisplay.listeningAlbum == nil && recitalDisplay.album == "Live in Vienna"
                   && recitalDisplay.titleLines + recitalDisplay.artistLines + 1 == 6,
                   "long credits leave room for format without losing the full album in Information")
        try expect(sections.map(\.id) == [.track, .source, .sourceFormat]
                   && sections.map(\.title) == ["Track", "Source", "Source format"],
                   "Information always presents Track, Source and Source format in reading order")
        try expect(sections[0].rows.map(\.key) == ["Title", "Artist", "Album"]
                   && sections[0].rows.map(\.value) == ["Fixture Track", "Fixture Artist", "Fixture Album"],
                   "Track contains the full available title, artist and album")
        try expect(sections[1].rows.map(\.key) == ["Source", "Service"]
                   && sections[1].rows.map(\.value) == ["Fixture Playlist", "Spotify"],
                   "Source contains playback context and service")
        try expect(!sections.flatMap(\.rows).contains(where: { $0.key == "Input" })
                   && sections[2].rows.map(\.key) == ["Codec", "Sample rate", "Reported bit depth", "Channels", "Bitrate"]
                   && sections[2].rows.map(\.value) == ["Free Lossless Audio Codec (FLAC)", "44.1 kHz", "16 bit", "2", "700 kb/s"]
                   && inputInformation.sourceFormatItems == ["FLAC", "16 bit", "44.1 kHz"],
                   "amplifier input stays out of Information while the reported source format remains truthful")

        let historical = ListeningPresentation(playback: station, connected: false, stationTitle: nil, inputName: nil,
                                               lastKnownPlayback: active, localization: englishUS)
        let historicalSections = historical.informationSections
        try expect(historical.title == "Fixture Track" && historical.artist == "Fixture Artist"
                   && historical.isHistorical && !historical.isLive && historical.sourceFormatItems.isEmpty
                   && historicalSections.map(\.id) == [.track, .source, .sourceFormat],
                   "disconnected listening retains explicitly historical identity without claiming live playback")
        try expect(historicalSections[0].rows.map(\.value) == ["Fixture Track", "Fixture Artist", "Fixture Album"]
                   && historicalSections[1].rows.map(\.value) == ["Fixture Playlist", "Spotify"]
                   && historicalSections[2].rows.isEmpty
                   && historicalSections[2].emptyMessage == "No source format reported.",
                   "last-known track and source remain available without retaining old source format")
        let reconnected = ListeningPresentation(playback: station, connected: true, stationTitle: nil, inputName: nil,
                                                lastKnownPlayback: active, localization: englishUS)
        try expect(!reconnected.isHistorical && reconnected.isLive
                   && reconnected.informationSections[0].rows.isEmpty
                   && reconnected.informationSections[1].rows.map(\.value) == ["Evening Radio"]
                   && reconnected.informationSections[2].rows.isEmpty && reconnected.sourceFormatItems.isEmpty,
                   "reconnection displays fresh radio rather than historical track, source or format")
        let historicalStation = ListeningPresentation(playback: nil, connected: false, stationTitle: "Station from preset",
                                                      inputName: nil, lastKnownPlayback: stopped, localization: englishUS)
        try expect(historicalStation.isHistorical && historicalStation.title == "Station from preset"
                   && historicalStation.informationSections[0].rows.isEmpty
                   && historicalStation.informationSections[1].rows.map(\.key) == ["Source"]
                   && historicalStation.informationSections[1].rows.map(\.value) == ["Station from preset"]
                   && historicalStation.informationSections[2].rows.isEmpty,
                   "last-known stopped radio keeps the preset station as source, not as a fabricated track")
        let historicalStationWithContext = ListeningPresentation(playback: nil, connected: false, stationTitle: "Older preset",
                                                                 inputName: nil, lastKnownPlayback: station, localization: englishUS)
        try expect(historicalStationWithContext.isHistorical
                   && historicalStationWithContext.informationSections[0].rows.isEmpty
                   && historicalStationWithContext.informationSections[1].rows.map(\.value) == ["Evening Radio"]
                   && historicalStationWithContext.informationSections[2].rows.isEmpty,
                   "last-known reported station context takes precedence over the preset fallback")
        let disconnectedEmpty = ListeningPresentation(playback: active, connected: false, stationTitle: "Old station",
                                                      inputName: "HDMI 1", localization: englishUS)
        try expect(!disconnectedEmpty.isHistorical && disconnectedEmpty.sourceFormatItems.isEmpty
                   && disconnectedEmpty.informationSections.allSatisfy { $0.rows.isEmpty },
                   "disconnection without last-known playback does not expose stale input, source or format")

        let emptyStopped = ListeningPresentation(playback: stopped, connected: true, stationTitle: nil,
                                                 inputName: "HDMI 1", localization: englishUS)
        try expect(emptyStopped.title == "HDMI 1"
                   && emptyStopped.informationSections.map(\.id) == [.track, .source, .sourceFormat]
                   && emptyStopped.informationSections.allSatisfy { $0.rows.isEmpty }
                   && emptyStopped.informationSections.map(\.emptyMessage) == [
                       "No track information reported.", "No source information reported.", "No source format reported."
                   ],
                   "stopped empty playback preserves the listening title fallback without presenting an input as a track")
        let emptyConnected = ListeningPresentation(playback: nil, connected: true, stationTitle: nil,
                                                   inputName: nil, localization: englishUS)
        try expect(emptyConnected.informationSections.allSatisfy { $0.rows.isEmpty },
                   "connected playback with no metadata uses empty sections rather than a fabricated title")
        let stationFallback = ListeningPresentation(playback: stopped, connected: true, stationTitle: "Station from preset",
                                                    inputName: "HDMI 1", localization: englishUS)
        try expect(stationFallback.title == "Station from preset"
                   && stationFallback.informationSections[0].rows.isEmpty
                   && stationFallback.informationSections[1].rows.map(\.key) == ["Source"]
                   && stationFallback.informationSections[1].rows.map(\.value) == ["Station from preset"]
                   && stationFallback.informationSections[2].rows.isEmpty,
                   "stopped radio keeps its listening title while the preset station appears only as source")
        try expect(listening.isLive && listening.informationSections[0].rows.isEmpty
                   && listening.informationSections[1].rows.map(\.value) == ["Evening Radio"]
                   && listening.informationSections[2].rows.isEmpty && listening.sourceFormatItems.isEmpty,
                   "radio without a track or duration shows station context only and invents no source format")
        let playlistOnly = try JSONDecoder().decode(Playback.self, from: Data(#"{"state":"playing","trackRoles":{"title":"  "},"mediaRoles":{"title":"A playlist without track metadata"}}"#.utf8))
        let playlistInformation = ListeningPresentation(playback: playlistOnly, connected: true, stationTitle: nil,
                                                        inputName: nil, localization: englishUS)
        try expect(playlistInformation.title == "Playing" && playlistInformation.missingTrackTitle
                   && playlistInformation.informationSections[0].rows.isEmpty
                   && playlistInformation.informationSections[1].rows.map(\.key) == ["Source"]
                   && playlistInformation.informationSections[1].rows.map(\.value) == ["A playlist without track metadata"],
                   "a playlist with no reported track remains source context without inventing a track title")
        let albumOnly = try JSONDecoder().decode(Playback.self, from: Data(#"{"state":"paused","trackRoles":{"title":"","mediaData":{"metaData":{"artist":"Miles Davis","album":"Kind of Blue"}}},"mediaRoles":{"title":"Kind of Blue"}}"#.utf8))
        let untitled = ListeningPresentation(playback: albumOnly, connected: true, stationTitle: nil,
                                             inputName: "TIDAL Connect", localization: englishUS)
        try expect(untitled.title == "Miles Davis" && untitled.missingTrackTitle && untitled.secondaryArtist == nil
                   && untitled.listeningAlbum == "Kind of Blue" && untitled.artist == "Miles Davis"
                   && untitled.informationSections[0].rows.map(\.key) == ["Artist", "Album"],
                   "album context never impersonates an absent song title")
        let anonymous = try JSONDecoder().decode(Playback.self, from: Data(#"{"state":"playing","trackRoles":{"mediaData":{"metaData":{"album":"A Love Supreme"}}}}"#.utf8))
        let albumIdentity = ListeningPresentation(playback: anonymous, connected: true, stationTitle: nil,
                                                  inputName: "TIDAL Connect", localization: englishUS)
        try expect(albumIdentity.title == "Album: A Love Supreme" && albumIdentity.listeningAlbum == nil
                   && albumIdentity.informationSections[0].rows.map(\.key) == ["Album"],
                   "minimal listening promotes a labelled album without repeating it or inventing a title")
        let history = ListeningPresentation(playback: nil, connected: false, stationTitle: nil,
                                            inputName: "TIDAL Connect", lastKnownPlayback: anonymous, localization: regional)
        try expect(history.title == "Album: A Love Supreme" && history.isHistorical && history.listeningAlbum == nil
                   && history.informationSections[0].rows.map(\.value) == ["A Love Supreme"],
                   "last-known playback preserves album identity ahead of the historical input")
        let unnamedInput = ListeningPresentation(playback: playlistOnly, connected: true, stationTitle: nil,
                                                 inputName: "TIDAL Connect", localization: regional)
        try expect(unnamedInput.title == "Odtwarzanie", "an input is not a fallback song title")
        let radioSong = try JSONDecoder().decode(Playback.self, from: Data(#"{"state":"playing","trackRoles":{"title":"Artist - Song","mediaData":{"metaData":{"radioStation":true}}},"mediaRoles":{"title":"Evening Radio"}}"#.utf8))
        let radioSongInformation = ListeningPresentation(playback: radioSong, connected: true, stationTitle: nil,
                                                         inputName: nil, localization: englishUS)
        try expect(radioSongInformation.informationSections[0].rows.map(\.key) == ["Title", "Artist"]
                   && radioSongInformation.informationSections[0].rows.map(\.value) == ["Song", "Artist"]
                   && radioSongInformation.informationSections[1].rows.map(\.value) == ["Evening Radio"],
                   "reported radio track uses the existing artist-title heuristic while station remains source")

        let format = ListeningPresentation(playback: active, connected: true, stationTitle: nil, inputName: nil,
                                           localization: AppLocalization(preferredLanguages: ["en"], locale: Locale(identifier: "pl_PL")))
        try expect(format.sourceFormatItems == ["FLAC", "16 bit", "44,1 kHz"]
                   && format.informationSections[2].rows.first(where: { $0.key == "Sample rate" })?.value == "44,1 kHz",
                   "English labels retain Polish regional number formatting without quality claims")
        let lossy = try JSONDecoder().decode(Playback.self, from: Data(#"{"trackRoles":{"title":"A full title that exceeds the listening surface without truncation","mediaData":{"metaData":{"artist":"A remarkably long artist name preserved in full","album":"An album name preserved without truncation","serviceID":"Example Service","playbackSource":"A very long playlist name kept intact for reading"},"resources":[{"codec":"AAC","sampleFrequency":48000,"bitsPerSample":32,"nrAudioChannels":2,"bitRate":256000,"mimeType":"audio/aac"}]}}}"#.utf8))
        let lossyInformation = ListeningPresentation(playback: lossy, connected: true, stationTitle: nil,
                                                     inputName: nil, localization: englishUS)
        try expect(lossyInformation.sourceFormatItems == ["AAC", "48 kHz", "256 kb/s"]
                   && lossyInformation.informationSections[2].rows.map(\.key) == [
                       "Codec", "MIME type", "Sample rate", "Reported bit depth", "Channels", "Bitrate"
                   ]
                   && lossyInformation.informationSections[2].rows.map(\.value) == [
                       "AAC", "audio/aac", "48 kHz", "32 bit", "2", "256 kb/s"
                   ],
                   "lossy source format preserves all six reported fields with qualified bit depth")
        try expect(lossyInformation.informationSections[0].rows.map(\.value) == [
                       "A full title that exceeds the listening surface without truncation",
                       "A remarkably long artist name preserved in full", "An album name preserved without truncation"
                   ]
                   && lossyInformation.informationSections[1].rows.map(\.value) == [
                       "A very long playlist name kept intact for reading", "Example Service"
                   ],
                   "Information preserves long identity and source values without truncation")
        let polishInformation = ListeningPresentation(playback: lossy, connected: true, stationTitle: nil, inputName: nil,
                                                       localization: AppLocalization(preferredLanguages: ["pl"], locale: Locale(identifier: "en_US")))
        let polishEmpty = ListeningPresentation(playback: stopped, connected: true, stationTitle: nil, inputName: nil,
                                                 localization: AppLocalization(preferredLanguages: ["pl"], locale: Locale(identifier: "en_US")))
        try expect(polishInformation.informationSections.map(\.title) == ["Utwór", "Źródło", "Format źródła"]
                   && polishEmpty.informationSections.allSatisfy { $0.rows.isEmpty }
                   && polishEmpty.informationSections.map(\.emptyMessage) == [
                       "Nie zgłoszono informacji o utworze.", "Nie zgłoszono informacji o źródle.", "Nie zgłoszono formatu źródła."
                   ]
                   && polishInformation.informationSections[2].rows.first(where: { $0.key == "Reported bit depth" })?.label == "Zgłoszona głębia bitowa"
                   && polishInformation.informationSections[0].rows[0].value == "A full title that exceeds the listening surface without truncation",
                   "Polish section text and labels are localized without translating reported metadata")
        let polishUS = ListeningPresentation(playback: active, connected: true, stationTitle: nil, inputName: nil,
                                             localization: AppLocalization(preferredLanguages: ["pl"], locale: Locale(identifier: "en_US")))
        let fallbackLanguage = ListeningPresentation(playback: active, connected: true, stationTitle: nil, inputName: nil,
                                                      localization: AppLocalization(preferredLanguages: ["fr", "pl"], locale: Locale(identifier: "pl_PL")))
        try expect(polishUS.informationSections[2].rows.first(where: { $0.key == "Sample rate" })?.value == "44.1 kHz"
                   && fallbackLanguage.informationSections[0].title == "Track"
                   && fallbackLanguage.informationSections[2].rows.first(where: { $0.key == "Sample rate" })?.value == "44,1 kHz",
                   "interface language and regional number format remain independent, with English fallback")
        let unknownFormat = try JSONDecoder().decode(Playback.self, from: Data(#"{"trackRoles":{"mediaData":{"resources":[{"codec":"Future Codec","mimeType":"audio/flac","bitRate":1000000,"bitsPerSample":24}]}}}"#.utf8))
        let unknownInformation = ListeningPresentation(playback: unknownFormat, connected: true, stationTitle: nil, inputName: nil)
        try expect(unknownInformation.sourceFormatItems == ["Future Codec"]
                   && unknownInformation.informationSections[2].rows.first(where: { $0.key == "MIME type" })?.value == "audio/flac"
                   && format.informationSections[2].rows.first(where: { $0.key == "Codec" })?.value == "Free Lossless Audio Codec (FLAC)",
                   "unknown codec stays unclassified and Information preserves original codec and MIME values")
        let emptyFields = try JSONDecoder().decode(Playback.self, from: Data(#"{"trackRoles":{"title":"  ","mediaData":{"metaData":{"artist":" ","album":"\n","serviceID":" ","playbackSource":" "},"resources":[{"codec":" ","mimeType":" ","sampleFrequency":0,"bitsPerSample":-1,"nrAudioChannels":0,"bitRate":-1}]}}}"#.utf8))
        let absentInformation = ListeningPresentation(playback: emptyFields, connected: true, stationTitle: nil, inputName: nil,
                                                      localization: englishUS)
        try expect(absentInformation.sourceFormatItems.isEmpty
                   && absentInformation.informationSections.allSatisfy { $0.rows.isEmpty },
                   "blank metadata and non-positive resource properties do not invent section values")
        try expect(active.album == "Fixture Album" && active.context == "Fixture Playlist", "album and context")
        try expect(active.canSeek && PlaybackAction.pause.isAvailable(in: active), "active capabilities")
        let sparse = try JSONDecoder().decode(Playback.self, from: Data(#"{"controls":{"playMode":{"shuffleRepeatAll":true}}}"#.utf8))
        try expect(ListeningPresentation.directModes(for: sparse, shuffled: false) == [.shuffleRepeatAll]
                   && ListeningPresentation.directModes(for: sparse, shuffled: true) == [.normal],
                   "combined-only sources allow entering shuffle-repeat and returning to normal")
        try expect(!stopped.canSeek && !PlaybackAction.resume.isAvailable(in: stopped), "unknown capabilities disabled")
        try expect(emptyStopped.isStopped && !emptyStopped.isLive, "stopped status does not require resume capability")
        let stoppedRadio = try JSONDecoder().decode(Playback.self, from: Data(#"{"state":"stopped","mediaRoles":{"mediaData":{"metaData":{"radioStation":true}}}}"#.utf8))
        let stoppedDisplay = ListeningPresentation(playback: stoppedRadio, connected: true, stationTitle: nil, inputName: nil)
        try expect(stoppedDisplay.isStopped && !stoppedDisplay.isLive, "stopped radio never advertises a live broadcast")
        let bad = Data(#"{"state":"playing","trackRoles":{"title":"  ","icon":"ftp://invalid/art"},"mediaRoles":{"title":"Station","icon":"https://example.com/station.png"}}"#.utf8)
        let fallback = try JSONDecoder().decode(Playback.self, from: bad)
        try expect(fallback.title == "Station" && fallback.icon == "https://example.com/station.png", "empty title and invalid artwork fallback")
        let safeArt = "http://192.168.1.2:8080/images/album-1.jpg"
        try expect(ArtworkAddress.resolved(safeArt, host: "tdai2210.local")?.absoluteString
                   == "http://tdai2210.local:8080/images/album-1.jpg", "safe local artwork uses connected host")
        for unsafe in ["http://192.168.1.2:8080/api/getData?path=player:player/control",
                       "http://192.168.1.2:8080/api/art.jpg", "http://192.168.1.2:8080/images/../art.jpg",
                       "http://192.168.1.2:8080/images/%2e%2e/art.jpg",
                       "http://192.168.1.2:8080/art.jpg?control=pause",
                       "http://user:pass@example.com/art.jpg"] {
            try expect(ArtworkAddress.url(unsafe) == nil, "unsafe artwork address rejected")
        }
        try expect(ArtworkAddress.resolved("http://static.airable.io/logo.png", host: "tdai2210.local")?.absoluteString
                   == "https://static.airable.io/logo.png", "airable artwork upgrades to HTTPS")
        try expect(ArtworkAddress.resolved("https://example.com/art?size=large", host: "tdai2210.local")?.absoluteString
                   == "https://example.com/art?size=large", "external artwork is preserved")
        try expect(!ArtworkAddress.redirectAllowed(from: URL(string: "https://example.com/a")!,
                                                    to: URL(string: "http://example.com/b")!)
                   && !ArtworkAddress.redirectAllowed(from: URL(string: "https://example.com/a")!,
                                                       to: URL(string: "https://user:pass@example.com/b")!)
                   && ArtworkAddress.redirectAllowed(from: URL(string: "http://example.com/a")!,
                                                      to: URL(string: "https://example.com/b")!),
                   "artwork redirects cannot downgrade or include credentials")
        for empty in [NSNull(), "", "  \n"] as [Any] {
            let json: [String:Any] = ["trackRoles":["title":empty,"icon":empty],
                                      "mediaRoles":["title":"Context","icon":"https://example.com/art.png"]]
            let model = try JSONDecoder().decode(Playback.self, from: JSONSerialization.data(withJSONObject: json))
            try expect(model.title == "Context" && model.icon == "https://example.com/art.png", "null and empty field fallbacks")
        }
        try expect(try AmplifierAPI.validatedHost("  tdai2210.local\n") == "tdai2210.local", "host validation trims before saving")
        for host in ["", "   ", "http://tdai2210.local", "tdai2210.local:8080", "host/path", "host name", "user@host"] {
            do {
                _ = try AmplifierAPI.validatedHost(host)
                throw NSError(domain: "invalid host accepted: \(host)", code: 1)
            } catch AmplifierAPI.APIError.invalidHost { checks += 1 }
        }
        let sourcePreset = SavedPreset(id: 2, title: "Same name", path: "fixture:station")
        let source = try JSONDecoder().decode(Playback.self, from: Data(#"{"state":"playing","mediaRoles":{"title":"Different name","path":"fixture:station"}}"#.utf8))
        try expect(sourcePreset.matchesSource(in: source), "preset indicator matches exact source path rather than title")
        let other = try JSONDecoder().decode(Playback.self, from: Data(#"{"state":"playing","mediaRoles":{"title":"Same name","path":"fixture:other"}}"#.utf8))
        try expect(!sourcePreset.matchesSource(in: other), "same title does not imply active source")
        let stoppedSource = try JSONDecoder().decode(Playback.self, from: Data(#"{"state":"stopped","mediaRoles":{"path":"fixture:station"}}"#.utf8))
        try expect(!sourcePreset.matchesSource(in: stoppedSource) && !sourcePreset.matchesSource(in: nil), "stopped or unavailable playback has no active source indicator")
        let slots: [SavedPreset.Value] = try fixture("empty-preset", as: [SavedPreset.Value].self)
        try expect(slots[0].path == "", "empty preset string mediaData accepted")

        // Preset panel opening: completions and focus recovery belong to the opening that initiated them.
        var panel = PresetPanelOpening()
        panel.open()
        let oldActivation = panel.beginActivation()
        panel.close()
        panel.open()
        let currentActivation = panel.beginActivation()
        try expect(panel.completeActivation(oldActivation, presented: true, confirmed: true, connected: true, firstID: 3) == .stale
                   && !panel.activationFailed, "old successful activation cannot dismiss a reopened Preset panel")
        try expect(panel.completeActivation(oldActivation, presented: true, confirmed: false, connected: true, firstID: 3) == .stale
                   && !panel.activationFailed, "old failure cannot warn in a reopened Preset panel")
        try expect(panel.completeActivation(currentActivation, presented: false, confirmed: true, connected: true, firstID: 3) == .stale,
                   "dismissed Preset panel rejects a completion before disappearance")
        if case .failed(let focus) = panel.completeActivation(currentActivation, presented: true, confirmed: false, connected: true, firstID: 3) {
            try expect(panel.activationFailed && focus == .preset(3), "failed activation warns and focuses first available preset")
        } else { throw NSError(domain: "current failure was not handled", code: 1) }
        _ = panel.beginActivation()
        try expect(!panel.activationFailed, "retry clears the activation warning")
        try expect(panel.completeActivation(currentActivation, presented: true, confirmed: true, connected: true, firstID: 3) == .dismiss,
                   "current confirmed activation dismisses the Preset panel")
        try expect(PresetPanelOpening.fallback(connected: true, firstID: 4) == .preset(4)
                   && PresetPanelOpening.fallback(connected: true, firstID: nil) == .refresh
                   && PresetPanelOpening.fallback(connected: false, firstID: 4) == .close,
                   "load focus falls back to first preset, Refresh, or Close")
        try testCinematicTitles()
        try testConnectionHealth()
        let stationPrefix = "BBC Radio 3 — Festival of Early Music, London — Live from the Royal Albert Hall, "
        let editions = ["Baroque", "Romantic", "Jazz", "Classical"]
        let stations = editions.enumerated().map { index, edition in
            SavedPreset(id: index, title: stationPrefix + edition + " — Concertgebouw Orchestra, Amsterdam, Remastered Edition",
                        path: "fixture:edition-\(index)")
        }
        for (station, edition) in zip(stations, editions) {
            let label = PresetPanelOpening.compactTitle(for: station, among: stations) { $0.count <= 60 }
            try expect(label.hasPrefix("BBC Radio 3") && label.prefix(48).contains(edition)
                       && label.filter({ $0 == "…" }).count == 1 && label.count <= 60
                       && station.title.contains(String(label.dropLast().split(separator: " ").last ?? "") + " "),
                       "similar stations expose the edition and truncate after a complete word")
        }
        let longStation = SavedPreset(id: 12, title: "News and documentaries around the world", path: "fixture:news")
        try expect(PresetPanelOpening.compactTitle(for: longStation, among: [longStation]) { $0.count <= 26 }
                   == "News and documentaries…", "a unique title also avoids mid-word cuts")
        for count in [1, 3, 4, 19, 20] {
            let grid = (0..<count).map { SavedPreset(id: 20 - count + $0, title: "Radio", path: "fixture:\($0)") }
            let left = (count - 1) / 2 * 2
            try expect(PresetPanelOpening.down(from: left, in: grid) == .refresh,
                       "last left tile leads to Refresh for \(count) saved presets")
            if count > 1 {
                let right = count.isMultiple(of: 2) ? count - 1 : count - 2
                try expect(PresetPanelOpening.down(from: right, in: grid) == .close
                           && PresetPanelOpening.down(from: 0, in: grid) == .preset(grid[2].id),
                           "right column reaches Close without skipping a remaining left tile for \(count) presets")
            }
        }
        try expect(PresetPanelOpening.focusAfterPresetsChange(.preset(3), connected: true, presetIDs: [4]) == .preset(4)
                   && PresetPanelOpening.focusAfterPresetsChange(.preset(3), connected: true, presetIDs: []) == .refresh
                   && PresetPanelOpening.focusAfterPresetsChange(.preset(3), connected: false, presetIDs: []) == .close
                   && PresetPanelOpening.focusAfterPresetsChange(.preset(3), connected: true, presetIDs: [3, 4]) == .preset(3)
                   && PresetPanelOpening.focusAfterPresetsChange(.preset(19), connected: true, presetIDs: [1, 4, 11, 12, 19]) == .preset(19)
                   && PresetPanelOpening.focusAfterPresetsChange(.preset(19), connected: true, presetIDs: [1, 4, 12]) == .preset(12)
                   && PresetPanelOpening.focusAfterPresetsChange(.close, connected: true, presetIDs: []) == .close,
                   "removal recovers focus without moving an available preset or button")
        try expect(PresetPanelOpening.focusAfterConnectionChange(.preset(3), connected: false) == .close
                   && PresetPanelOpening.focusAfterConnectionChange(.refresh, connected: false) == .close
                   && PresetPanelOpening.focusAfterConnectionChange(.close, connected: true) == .close,
                   "disconnect focuses Close and reconnect does not move focus")
        let events: [AmplifierAPI.Event] = try fixture("events", as: [AmplifierAPI.Event].self)
        try expect(events[0].position == 10000, "position event")
        var timing = PlaybackTiming()
        let now = ContinuousClock.now
        timing.accept(10000, playback: active, at: now)
        timing.accept(11200, playback: active, at: now.advanced(by: .milliseconds(1200)))
        try expect(timing.extrapolating, "bounded local movement")
        var sampled = timing
        sampled.beginSpotifySampling()
        let deadline = now.advanced(by: .milliseconds(6200))
        try expect(sampled.nextSpotifySample == deadline && sampled.displayedPosition(at: deadline) == 16200,
                   "Spotify advances locally until the five-second read")
        for offset in [-1251, -1250, 1038, 1250, 1251] {
            var quantized = sampled
            quantized.accept(16200 + Double(offset), playback: active, at: deadline)
            try expect(quantized.extrapolating == (abs(offset) <= 1250),
                       "Spotify distinguishes device ticks from jumps at offset \(offset) ms")
        }
        sampled.accept(16200, playback: active, at: deadline)
        try expect(sampled.extrapolating, "Spotify accepts a five-second progression")
        var resumedEvents = sampled
        resumedEvents.accept(17951, playback: active, at: deadline.advanced(by: .seconds(1)))
        try expect(!resumedEvents.extrapolating, "normal position events reject 751 ms drift after sampling")
        sampled.beginSpotifySampling()
        try expect(sampled.isStale(at: deadline.advanced(by: .seconds(6))), "Spotify bounds a missed read")
        sampled.accept(16200, playback: active, at: deadline.advanced(by: .seconds(5)))
        try expect(!sampled.extrapolating, "Spotify stops extrapolation on a stationary sample")
        timing.expire(at: now.advanced(by: .seconds(5)))
        try expect(!timing.extrapolating, "stale position frozen")
        var parser = AmplifierStatusParser()
        try parser.append(Data("!VOL(-41".utf8))
        try parser.append(Data("9)\r\n!SRCNAME(22,\"Input, name\")\r!MUTE(ON)\r!VOL(nan)\r".utf8))
        try expect(parser.status.volumeDB == -41.9 && parser.status.inputID == 22 && parser.status.muted == true, "fragmented TCP and invalid number")
        try parser.append(Data("!AUDIOSTATUS(\"PCM 24,96 kHz\")\r".utf8))
        try expect(ListeningPresentation.inputFormat(parser.status, localization: englishUS) == "PCM · 24 bit · 96 kHz",
                   "TCP signal reports PCM bit depth")
        try parser.append(Data("!AUDIOSTATUS(\"PCM,44,1 kHz\")\r".utf8))
        try expect(ListeningPresentation.inputFormat(parser.status, localization: englishUS) == "PCM · 44.1 kHz",
                   "TCP signal keeps the decimal comma within the sample rate")
        let tcp = try await AmplifierStatusClient(host: "127.0.0.1", port: 18484).read()
        try expect(tcp.firmware == "1.1.8" && tcp.inputName == "Fixture, Input" && tcp.voicing == "Muzyka", "real TCP adapter framing")
        let inputOnly = try await AmplifierStatusClient(host: "127.0.0.1", port: 18484).read(queries: ["SRCNAME"])
        try expect(inputOnly.inputID == 22 && inputOnly.model == nil, "TCP completion follows the requested input scope")
        var monitor = AmplifierStatusMonitor()
        try expect(Set(monitor.queries) == ["DEVICE", "SWVER", "SRCNAME"], "initial background status requests identity and input")
        _ = monitor.succeeded(tcp)
        try expect(monitor.queries == ["SRCNAME"], "background status reuses identity")
        monitor.visibilityChanged(true)
        try expect(Set(monitor.queries) == ["VOL", "MUTE", "SRCNAME", "AUDIOSTATUS", "RPNAME", "VOINAME"],
                   "diagnostics requests dynamic status without repeated identity")
        let cached = monitor.succeeded(inputOnly)
        try expect(cached.model == tcp.model && cached.firmware == tcp.firmware, "partial status retains cached identity")
        let token = ObservationLifetime(); token.cancel()
        let fencedAPI = try AmplifierAPI(host: "127.0.0.1", lifetime: token)
        do { try await fencedAPI.send(.next); throw NSError(domain: "inactive API wrote", code:1) }
        catch is CancellationError { checks += 1 }
        fencedAPI.session.invalidateAndCancel()

        let feedbackDuration = 3.0
        try await testControl()
        try await testIdlePoll()
        _ = try await control("reset")
        let store = PlaybackStore(policy: ObservationPolicy(staleFeedInterval: 0.2, metadataInterval: 0.5,
                                                            reconnectDelay: 0.03, confirmationInterval: 0.15, confirmationAttempts: 14,
                                                            successFeedbackDuration: feedbackDuration, statusPort: 18484, controlPort: nil))
        var observer = Task { await store.observe(host: "127.0.0.1") }
        try await wait { store.connected }
        var quietRemote = ListeningRemote()
        quietRemote.update(eligible: true, now: 0)
        quietRemote.update(eligible: true, now: 30)
        try expect(quietRemote.receive(.select, from: .primary, controls: controls, now: 31) == .focus(.primary),
                   "quiet Select delivered to a hidden button does not activate it")
        quietRemote.update(eligible: true, now: 61)
        try expect(quietRemote.receive(.move(.right), from: .seek, controls: controls, now: 62) == .focus(.primary)
                   && quietRemote.draft == nil, "quiet direction cannot start a Seek draft")
        store.retryConnection()
        try expect(!store.connected && store.playback == nil && store.timing.position == nil
                   && !store.isAvailable(.next) && !store.canResume && store.radioPreset == nil,
                   "retry immediately disables current playback and every historical command")
        try expect(store.lastKnownPlayback?.title == "Fixture Track", "retry retains historical identity")
        try await wait { store.connected }
        await store.send(.next)
        var state = try await control("state")
        var writes = state["writes"] as! [[String:Any]]
        try expect(writes.count == 1 && (writes[0]["value"] as! [String:Any])["control"] as? String == "next", "correct next spelling and no automatic retry")
        try expect(store.commandMessage == "Potwierdzono zmianę odtwarzania.", "confirmed next effect")
        try expect(!store.commandNeedsAttention, "confirmed command allows quiet listening")
        let languageDomain = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        UserDefaults.standard.setVolatileDomain(["AppleLanguages": ["en-US"]], forName: UserDefaults.argumentDomain)
        let localization = LocalizationSettings()
        localization.refresh()
        try expect(localization.context.language == "en" && store.commandMessage == "Playback change confirmed.", "retained feedback updates after language refresh")
        UserDefaults.standard.setVolatileDomain(languageDomain, forName: UserDefaults.argumentDomain)
        try await wait { store.commandMessage == nil }
        try expect(!store.commandNeedsAttention, "confirmed feedback expires without requiring attention")

        observer.cancel(); await observer.value
        let sleepGate = FeedbackSleepGate()
        let feedbackStore = PlaybackStore(policy: ObservationPolicy(
            staleFeedInterval: 0.2, metadataInterval: 0.5, reconnectDelay: 0.03,
            confirmationInterval: 0.15, confirmationAttempts: 14, successFeedbackDuration: feedbackDuration,
            sleepForSuccessFeedback: { _ in await sleepGate.sleep() }, statusPort: 18484, controlPort: nil))
        let feedbackObserver = Task { await feedbackStore.observe(host: "127.0.0.1") }
        try await wait { feedbackStore.connected }

        await feedbackStore.send(.next)
        try await wait { sleepGate.scheduled == 1 }
        try expect(feedbackStore.commandMessage != nil && !feedbackStore.commandNeedsAttention, "confirmed feedback is visible before dismissal")
        feedbackStore.dismissSuccessfulCommandFeedback()
        try expect(feedbackStore.commandMessage == nil && !feedbackStore.commandNeedsAttention, "panel dismissal clears confirmed feedback")
        sleepGate.resume(0)
        try await wait { sleepGate.resumed.contains(0) }

        await feedbackStore.send(.next)
        try await wait { sleepGate.scheduled == 2 }
        await feedbackStore.send(.next)
        try await wait { sleepGate.scheduled == 3 }
        try expect(feedbackStore.commandMessage != nil && !feedbackStore.commandNeedsAttention, "new confirmation is immediately visible")
        sleepGate.resume(1)
        try await wait { sleepGate.resumed.contains(1) }
        try expect(feedbackStore.commandMessage != nil && !feedbackStore.commandNeedsAttention, "older confirmation expiry does not erase newer confirmation")

        _ = try await control("config", ["writeBody":["error":"fixture rejection"]])
        await feedbackStore.send(.next)
        let attentionMessage = feedbackStore.commandMessage
        try expect(attentionMessage != nil && feedbackStore.commandNeedsAttention, "unconfirmed command requires attention")
        feedbackStore.dismissSuccessfulCommandFeedback()
        try expect(feedbackStore.commandMessage == attentionMessage && feedbackStore.commandNeedsAttention, "panel dismissal preserves attention feedback")
        sleepGate.resume(2)
        try await wait { sleepGate.resumed.contains(2) }
        try expect(feedbackStore.commandMessage == attentionMessage && feedbackStore.commandNeedsAttention, "older confirmation expiry does not erase attention feedback")

        _ = try await control("config", ["writeBody":NSNull(), "delay":0.1])
        let pendingConfirmation = Task { await feedbackStore.send(.next) }
        try await wait { feedbackStore.sending }
        feedbackStore.dismissSuccessfulCommandFeedback()
        await pendingConfirmation.value
        try expect(feedbackStore.commandMessage == nil && !feedbackStore.commandNeedsAttention, "panel entry suppresses an already pending confirmation")

        _ = try await control("config", ["writeBody":["error":"fixture rejection"]])
        let pendingAttention = Task { await feedbackStore.send(.next) }
        try await wait { feedbackStore.sending }
        feedbackStore.dismissSuccessfulCommandFeedback()
        await pendingAttention.value
        let pendingAttentionMessage = feedbackStore.commandMessage
        try expect(pendingAttentionMessage != nil && feedbackStore.commandNeedsAttention, "panel entry does not suppress a pending unconfirmed outcome")
        feedbackStore.dismissSuccessfulCommandFeedback()
        try expect(feedbackStore.commandMessage == pendingAttentionMessage && feedbackStore.commandNeedsAttention, "dismissing success leaves a pending command's attention feedback")

        _ = try await control("config", ["writeBody":NSNull(), "delay":0])
        await feedbackStore.send(.next)
        try await wait { sleepGate.scheduled == 4 }
        try expect(feedbackStore.commandMessage != nil && !feedbackStore.commandNeedsAttention, "a command started after panel entry can confirm normally")
        feedbackStore.stopObserving()
        try expect(feedbackStore.commandMessage == nil && !feedbackStore.commandNeedsAttention, "observation exit clears transient feedback")
        sleepGate.resume(3)
        try await wait { sleepGate.resumed.contains(3) }
        feedbackObserver.cancel(); await feedbackObserver.value
        observer = Task { await store.observe(host: "127.0.0.1") }
        try await wait { store.connected }

        await store.changePlayMode(.shuffleRepeatAll)
        try expect(store.playMode == .shuffleRepeatAll, "shuffle/repeat read-back")
        await store.send(.pause)
        try expect(store.canResume, "paused source permits resume")
        try expect(!store.isPlaying, "paused playback lets the display sleep")
        await store.playPause()
        try expect(store.playback?.state == "playing", "pilot resume sends source toggle")
        try expect(store.isPlaying, "resuming a track keeps the display awake again")
        await store.loadPresets()
        let preset = store.presets.first!
        _ = try await control("config", ["presetPath":"fixture:replacement", "writes":[]])
        let activated = await store.playPreset(preset)
        state = try await control("state")
        writes = state["writes"] as! [[String:Any]]
        print("PRESET replaced-slot \(String(decoding: try JSONSerialization.data(withJSONObject: ["writes":writes]), as: UTF8.self))")
        try expect(activated == .notConfirmed && writes.isEmpty
                   && store.commandMessage == "Preset zmienił się lub został usunięty. Wybierz ponownie po odświeżeniu listy.",
                   "LYNG-4: replaced preset reports the change without activation")
        let currentPreset = store.presets.first!
        let validActivation = await store.playPreset(currentPreset)
        try expect(validActivation == .confirmed && store.commandMessage == "Potwierdzono zmianę odtwarzania.", "LYNG-4: preset JSON true accepted and effect confirmed")
        observer.cancel(); store.stopObserving(); await observer.value
        let presetStore = PlaybackStore(policy: ObservationPolicy(staleFeedInterval: 3600, metadataInterval: 3600,
                                                                  reconnectDelay: 0.03, confirmationInterval: 0.15,
                                                                  confirmationAttempts: 14, statusPort: 18484, controlPort: nil))
        let presetObserver = Task { await presetStore.observe(host: "127.0.0.1") }
        try await wait { presetStore.connected }
        _ = try await control("config", ["writes":[], "tracePresetReads":true])
        for behavior in ["no-effect", "wrong-path", "paused", "delayed", "refused", "read-failure", "same-source"] {
            var player = (try await control("state"))["player"] as! [String:Any]
            player["mediaRoles"] = ["title":"Fixture Radio", "path":behavior == "same-source" ? currentPreset.path : "fixture:other"]
            player["state"] = "playing"
            _ = try await control("config", ["player":player, "writes":[], "pendingPreset":NSNull(),
                                              "presetBehavior":["read-failure", "refused", "same-source"].contains(behavior) ? "no-effect" : behavior,
                                              "writeBody":behavior == "refused" ? false : NSNull(),
                                              "presetFailPlayer":behavior == "read-failure"])
            let result = await presetStore.playPreset(currentPreset)
            let observed = try await control("state")
            let allWrites = observed["writes"] as! [[String:Any]]
            let trace: [String:Any] = ["writes":allWrites, "reads":observed["presetReads"] ?? [],
                                       "snapshots":observed["presetSnapshots"] ?? 0,
                                       "result":String(describing: result), "message":presetStore.commandMessage ?? ""]
            print("PRESET \(behavior) \(String(decoding: try JSONSerialization.data(withJSONObject: trace, options: [.sortedKeys]), as: UTF8.self))")
            let expected: PlaybackStore.PresetResult = ["delayed", "same-source"].contains(behavior) ? .confirmed : (behavior == "refused" ? .notConfirmed : .acceptedUnconfirmed)
            try expect(result == expected && allWrites.count == 1 && allWrites[0]["path"] as? String == "presets:/playPreset"
                       && allWrites[0]["roles"] as? String == "activate" && (allWrites[0]["value"] as? [String:Any])?["i32_"] as? Int == currentPreset.id,
                       "LYNG-4: \(behavior) produces the correct result with one preset write")
            if behavior == "read-failure" {
                let reads = observed["presetReads"] as! [[String:Any]]
                try expect(reads.contains { $0["path"] as? String == "player:player/data" && $0["status"] as? Int == 503 }
                           && presetStore.commandMessage?.contains("503") == true, "LYNG-4: failed player read has distinct feedback")
            }
            if behavior == "delayed" {
                try expect((observed["presetSnapshots"] as? Int ?? 0) >= 2, "LYNG-4: later confirmation requires a second player read")
            }
            if behavior == "same-source" {
                let reads = observed["presetReads"] as! [[String:Any]]
                let initialID = player["playId"] as! NSDictionary
                try expect(reads.contains { read in
                    read["state"] as? String == "playing"
                    && (read["media"] as? [String:Any])?["path"] as? String == currentPreset.path
                    && (read["playId"] as? NSDictionary) == initialID
                }, "LYNG-4: same playing source confirms without a new playback identity")
            }
            _ = try await control("config", ["writes":[], "presetFailPlayer":false, "writeBody":NSNull(), "presetBehavior":"normal"])
        }
        _ = try await control("config", ["writes":[], "presetReads":[], "presetReadDelay":0.5, "presetBehavior":"no-effect"])
        let interrupted = Task { await presetStore.playPreset(currentPreset) }
        var readStarted = false
        for _ in 0..<100 {
            let observed = try await control("state")
            if !(observed["presetReads"] as! [Any]).isEmpty { readStarted = true; break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try expect(readStarted, "LYNG-4: interruption occurs during a player read")
        presetStore.retryConnection()
        let interruptedResult = await interrupted.value
        let interruptedState = try await control("state")
        let interruptionTrace: [String:Any] = ["writes":interruptedState["writes"] ?? [], "reads":interruptedState["presetReads"] ?? [],
                                                "result":String(describing: interruptedResult), "message":presetStore.commandMessage ?? ""]
        print("PRESET interruption \(String(decoding: try JSONSerialization.data(withJSONObject: interruptionTrace, options: [.sortedKeys]), as: UTF8.self))")
        try expect(interruptedResult == .notConfirmed && presetStore.commandMessage == nil
                   && (interruptedState["writes"] as! [Any]).count == 1,
                   "LYNG-4: interrupted read cannot publish feedback or repeat its write")
        _ = try await control("config", ["writes":[], "presetReadDelay":0, "presetBehavior":"normal"])
        try await wait { presetStore.connected }
        presetStore.stopObserving(); presetObserver.cancel(); await presetObserver.value
        _ = try await control("reset")
        store.setPresetPanelVisible(true)
        observer = Task { await store.observe(host: "127.0.0.1") }
        try await wait { store.connected && store.presets.first?.path == "fixture:station-a" }
        let reconnectBaseline = store.metrics.summary().reconnects
        _ = try await control("config", ["silent":true, "historicalFirstBatch":true])
        try await wait { store.presets.first?.path == "fixture:turnover" && store.timing.position == 32000 }
        try expect(store.connected && store.timing.position == 32000, "replacement drains stale position and refreshes subscribed slots")
        try await wait { store.resynchronizations >= 2 }
        let silentQueues = (try await control("state"))["queueSizes"] as! [String:Int]
        try expect(silentQueues.values.sorted() == [0, 13], "historical first batch does not trigger repeated queue replacement")
        store.setPresetPanelVisible(false)
        try expect(store.metrics.summary().reconnects == reconnectBaseline && store.lastSnapshotAt != nil,
                   "silent feed retains an authoritative snapshot without reconnecting")

        _ = try await control("config", ["delay":0.3])
        let beforeWrites = (try await control("state"))["writes"] as! [[String:Any]]
        let pending = Task { await store.send(.next) }
        try await Task.sleep(for: .milliseconds(80))
        store.stopObserving()
        observer.cancel()
        await pending.value
        await observer.value
        state = try await control("state")
        try expect((state["writes"] as! [[String:Any]]).count == beforeWrites.count, "scene cancellation fences pending command")
        try expect(!store.connected && store.playback == nil, "observation exit clears stale metadata")
        try expect(store.lastKnownPlayback?.title == "Fixture Track" && store.lastKnownPlayback?.artist == "Fixture Artist", "observation exit retains explicitly historical listening identity")
        store.stopObserving(nextHost: "localhost")
        try expect(store.lastKnownPlayback == nil && store.artworkURL(host: "localhost") == nil,
                   "host switch clears previous amplifier identity before observation begins")
        let sizes = state["queueSizes"] as! [String:Int]
        try expect(sizes.values.allSatisfy { $0 == 0 }, "all player paths unsubscribed")
        try expect((state["maxPolls"] as! [String:Int]).values.allSatisfy { $0 == 1 }, "single outstanding poll per queue")

        _ = try await control("reset")
        observer = Task { await store.observe(host: "127.0.0.1") }
        try await wait { store.connected }
        _ = try await control("config", ["failAfterWrite":true])
        await store.send(.next)
        state = try await control("state")
        try expect((state["writes"] as! [[String:Any]]).count == 1, "failed refresh does not repeat accepted command")
        try expect(store.commandMessage?.contains("Żądanie przyjęte") == true, "accepted write distinct from failed refresh")
        let retainedAttention = store.commandMessage
        observer.cancel(); await observer.value
        try expect(retainedAttention != nil && store.commandMessage == retainedAttention && store.commandNeedsAttention,
                   "observation exit preserves actionable command feedback")

        _ = try await control("reset")
        // Hold the fixture clock steady until the poll carrying the slot change.
        // Otherwise an unrelated tick can satisfy the position assertion.
        _ = try await control("config", ["paused":true, "position":10000])
        observer = Task { await store.observe(host: "127.0.0.1") }
        try await wait { store.connected }
        let trackQueues = (try await control("state"))["queueSizes"] as! [String:Int]
        try expect(Array(trackQueues.values) == [3], "ordinary tracks subscribe only to player paths")
        _ = try await control("config", ["presetPageDelay":0.3])
        store.setPresetPanelVisible(true)
        var firstSlotStarted = false
        for _ in 0..<100 {
            if try await control("state")["presetPageReads"] as? Int == 1 { firstSlotStarted = true; break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try expect(firstSlotStarted, "opening the panel starts the initial preset page read")
        let panelLoad = Task { await store.loadPresets(refresh: false) }
        await panelLoad.value
        try await wait { store.presets.first?.path == "fixture:station-a" }
        state = try await control("state")
        try expect(state["presetPageReads"] as? Int == 1 && (state["presetSlotReads"] as! [Int]).isEmpty,
                   "panel and subscription share one page read for all twenty slots")
        let sharedQueues = state["queueSizes"] as! [String:Int]
        try expect(sharedQueues == trackQueues.mapValues { _ in 13 } && store.metrics.summary().queues == 1,
                   "panel adds ten paths to the existing player queue")
        try expect(store.timing.position == 10000, "position stays at the fixture baseline before the mixed batch")
        _ = try await control("config", ["presetPageDelay":0, "presetSlotReads":[],
                                         "presetPath":"fixture:changed-live", "position":42000])
        // A metadata refresh can finish after the slot read from the same batch.
        try await wait { store.presets.first?.path == "fixture:changed-live" && store.timing.position == 42000 }
        state = try await control("state")
        try expect(store.presets.first?.path == "fixture:changed-live" && store.timing.position == 42000,
                   "the mixed batch updates both the open list and the playback position")
        try expect((state["presetSlotReads"] as! [Int]) == [1], "one changed preset refreshes only its slot")
        try expect((state["maxPolls"] as! [String:Int]) == trackQueues.mapValues { _ in 1 },
                   "the mixed batch uses one outstanding poll on the original queue")
        _ = try await control("config", ["paused":false, "presetPageDelay":0.5])
        let olderRefresh = Task { await store.loadPresets() }
        var staleReadStarted = false
        for _ in 0..<100 {
            if try await control("state")["presetPageReads"] as? Int == 2 { staleReadStarted = true; break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try expect(staleReadStarted, "explicit refresh has an older page in flight")
        _ = try await control("config", ["presetPath":"fixture:newer", "presetPageDelay":0])
        try await wait { store.presets.first?.path == "fixture:newer" }
        await olderRefresh.value
        try expect(store.presets.first?.path == "fixture:newer",
                   "an older full refresh cannot overwrite a newer slot update")
        let reconnects = store.metrics.summary().reconnects
        _ = try await control("config", ["presetSlotFailures":1, "presetPath":"fixture:retried"])
        try await wait { store.presets.first?.path == "fixture:retried" && store.presetError == nil }
        try expect(store.connected && store.metrics.summary().reconnects == reconnects,
                   "one failed slot read retries without disconnecting the shared player")
        _ = try await control("config", ["presetPollFailures":1])
        try await wait { store.metrics.summary().reconnects > reconnects && store.connected && store.presetSubscriptionActive }
        _ = try await control("config", ["presetPath":"fixture:recovered"])
        try await wait { store.presets.first?.path == "fixture:recovered" && store.presetError == nil }
        state = try await control("state")
        let recoveredQueues = state["queueSizes"] as! [String:Int]
        try expect(recoveredQueues.values.sorted() == [0, 13], "poll failure replaces all shared subscriptions together")
        store.setPresetPanelVisible(false)
        try await wait { !store.presetSubscriptionActive }
        let spotifyPaths = ["player:player/data", "settings:/mediaPlayer/playMode"]
        for _ in 0..<100 {
            state = try await control("state")
            if state["lastPollTimeout"] as? Int == 15 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let remaining = state["queuePaths"] as! [String:[String]]
        try expect(remaining == recoveredQueues.mapValues { $0 == 13 ? spotifyPaths : [] },
                   "closing the panel keeps Spotify metadata and mode on the same queue without position events")
        _ = try await control("config", ["liePaused":true])
        await store.send(.pause)
        try expect(store.canResume && store.confirmedPausedTrack != nil, "pause recognized by stable authoritative position despite playing label")
        try expect(!store.isPlaying, "confirmed pause overrides a stale playing label for display sleep")
        _ = try await control("config", ["silent":true])
        let queuesBeforePause = (try await control("state"))["queueSizes"] as! [String:Int]
        try await Task.sleep(for: .milliseconds(850))
        let queuesAfterPause = (try await control("state"))["queueSizes"] as! [String:Int]
        try expect(store.canResume && queuesBeforePause == queuesAfterPause, "confirmed pause does not rebuild a silent queue")
        _ = try await control("config", ["silent":false])
        await store.playPause()
        try expect(store.confirmedPausedTrack == nil && store.playback?.state == "playing", "verified pause marker cleared by resume")
        _ = try await control("config", ["writeBody":["error":"fixture rejection"]])
        let beforeCount = ((try await control("state"))["writes"] as! [[String:Any]]).count
        await store.send(.next)
        state = try await control("state")
        try expect((state["writes"] as! [[String:Any]]).count == beforeCount + 1, "unrecognized write body not retried")
        try expect(store.commandMessage?.contains("Nie potwierdzono przyjęcia") == true, "HTTP 200 alone not accepted as success")
        try expect(store.commandNeedsAttention, "unconfirmed command outcome keeps attention visible")
        observer.cancel(); await observer.value

        var radioJSON = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: "Tests/Fixtures/active.json"))) as! [String:Any]
        radioJSON.removeValue(forKey: "status")
        radioJSON["trackRoles"] = ["title":"Artist - Song", "mediaData":["metaData":["serviceID":"airableRadios","radioStation":true]]]
        let radio = try JSONDecoder().decode(Playback.self, from: JSONSerialization.data(withJSONObject: radioJSON))
        try expect(radio.artist == "Artist" && radio.title == "Song", "radio title heuristic")
        try expect(PlaybackAction.stop.isAvailable(in: radio) && !PlaybackAction.resume.isAvailable(in: radio), "radio stop separated from resume")
        var timedRadio = radioJSON
        timedRadio["status"] = ["duration":180000]
        var live = radioJSON
        live["status"] = ["duration":0]
        live["trackRoles"] = ["title":"Artist - New Song", "mediaData":["metaData":["serviceID":"airableRadios","radioStation":true]]]
        // Force the transition between the two metadata reads, with the same playId.
        _ = try await control("reset")
        _ = try await control("config", ["player":timedRadio, "playerAfterPosition":live])
        let radioClient = try AmplifierAPI(host: "127.0.0.1")
        let transition = try await radioClient.snapshot()
        radioClient.session.invalidateAndCancel()
        try expect(transition.playback.title == "New Song" && transition.playback.duration == nil,
                   "the snapshot retains the new live metadata")
        try expect(!transition.positionCoherent && transition.position == nil,
                   "a position read across the transition to live radio is discarded")

        _ = try await control("reset")
        _ = try await control("config", ["player":radioJSON])
        observer = Task { await store.observe(host: "127.0.0.1") }
        try await wait { store.connected }
        try await wait { store.presetSubscriptionActive }
        let radioPaths = ["player:player/data", "settings:/mediaPlayer/playMode"] + AmplifierAPI.presetPaths
        func waitForProfile(_ paths: [String], timeout: Int) async throws -> String {
            for _ in 0..<120 {
                let info = try await control("state")
                let queues = info["queuePaths"] as! [String:[String]]
                if queues.count == 1, let queue = queues.first, queue.value == paths.sorted(),
                   info["lastPollTimeout"] as? Int == timeout { return queue.key }
                try await Task.sleep(for: .milliseconds(25))
            }
            throw NSError(domain: "Missing subscription profile: \(paths)", code: 1)
        }
        let originalQueue = try await waitForProfile(radioPaths, timeout: 15)
        _ = try await control("config", ["player":timedRadio, "playerEvents":true])
        let timedQueue = try await waitForProfile(AmplifierAPI.playerPaths + AmplifierAPI.presetPaths, timeout: 2)
        try await wait { store.timing.position != nil }
        try expect(timedQueue == originalQueue, "finite radio restores progress without replacing the queue")
        _ = try await control("config", ["player":live])
        let restoredQueue = try await waitForProfile(radioPaths, timeout: 15)
        try expect(restoredQueue == originalQueue, "live radio keeps metadata and presets on the original queue")
        try expect(store.timing.position == nil, "zero-duration radio clears the previous position")
        try expect(store.playback?.title == "New Song", "live radio shows the new title")
        await store.playPause()
        try expect(store.playback?.state == "stopped", "radio remote button issues stop")
        observer.cancel(); await observer.value

        let stationA = SavedPreset(id: 1, title: "Station A", path: "airable:https://example.com/radio/a")
        let stationB = SavedPreset(id: 4, title: "Station B", path: "airable:https://example.com/radio/b")
        let stationC = SavedPreset(id: 19, title: "Station C", path: "airable:https://example.com/radio/c")
        let podcast = SavedPreset(id: 2, title: "Podcast", path: "airable:https://example.com/podcast/a")
        let stationList = [stationC, podcast, stationA, stationB]
        try expect(SavedPreset.adjacent(to: stationA, action: .next, in: stationList)?.id == 4, "radio skip ignores non-radio slots and sorts by actual index")
        try expect(SavedPreset.adjacent(to: stationC, action: .next, in: stationList)?.id == 1, "next station wraps")
        try expect(SavedPreset.adjacent(to: stationA, action: .previous, in: stationList)?.id == 19, "previous station wraps")
        try expect(SavedPreset.adjacent(to: stationA, action: .next, in: [stationA, podcast]) == nil, "one radio station has no adjacent station")
        let entries = Dictionary(uniqueKeysWithValues: stationList.map { (String($0.id), ["title": $0.title, "path": $0.path]) })
        radioJSON["controls"] = ["next_":false, "previous":false, "seekTime":false]
        radioJSON["mediaRoles"] = ["title":stationA.title, "path":stationA.path]
        _ = try await control("reset")
        _ = try await control("config", ["player":radioJSON, "presets":entries, "radioOnPreset":true, "clearStopped":true])
        observer = Task { await store.observe(host: "127.0.0.1") }
        try await wait { store.connected && store.amplifierStatus != nil && store.radioPreset?.id == stationA.id }
        try expect(store.presets.map(\.id) == [1, 2, 4, 19], "empty slots are skipped without renumbering the last slot")
        state = try await control("state")
        try expect(Array((state["queuePaths"] as! [String:[String]]).values) == [radioPaths.sorted()],
                   "live radio keeps preset, metadata and mode subscriptions without position or an open panel")
        try expect(store.isAvailable(.stop) && store.isAvailable(.next) && store.isAvailable(.previous), "radio controls do not require track capabilities")
        try expect(store.isPlaying, "live radio keeps the display awake without position updates")
        var renamed = entries
        renamed[String(podcast.id)]?["title"] = "Updated podcast"
        _ = try await control("config", ["presets":renamed, "holdSlotUntilWrite":true])
        try await waitForHeldSlot()
        await store.send(.next)
        try expect(store.playback?.mediaRoles?.path == stationB.path && store.commandMessage == "Potwierdzono zmianę odtwarzania.", "next activates next station with path confirmation")
        try await wait { store.presets.contains { $0.id == podcast.id && $0.title == "Updated podcast" } }
        try expect(store.metrics.summary().queues == 1 && store.radioPreset?.id == stationB.id,
                   "next station preserves a delayed preset event on the shared radio queue")
        await store.send(.previous)
        try expect(store.playback?.mediaRoles?.path == stationA.path, "previous returns to preceding station")
        await store.playPause()
        try expect(store.playback?.state == "stopped" && store.canResume && store.primaryAction == .resume, "stop preserves resumable preset despite empty metadata and controls")
        try expect(!store.isPlaying, "a resumable but stopped station lets the display sleep")
        try expect(store.radioPreset?.path == stationA.path, "stopped radio retains station identity")
        _ = try await control("config", ["tcpOmitSource":true])
        store.setDiagnosticsVisible(true)
        await store.refreshAmplifier()
        try expect(!store.canResume && store.amplifierStatus?.model == "TDAI-2210",
                   "partial diagnostics blocks resume without discarding cached identity")
        let beforePartialResume = ((try await control("state"))["writes"] as! [[String:Any]]).count
        await store.playPause()
        try expect(((try await control("state"))["writes"] as! [[String:Any]]).count == beforePartialResume,
                   "missing input never activates a preset")
        _ = try await control("config", ["tcpOmitSource":false])
        await store.refreshAmplifier()
        try expect(store.canResume && store.radioPreset?.path == stationA.path,
                   "fresh matching input restores preserved radio resume")
        store.setDiagnosticsVisible(false)
        _ = try await control("config", ["tcpOmitSource":true])
        await store.playPause()
        let afterPartialResume = (try await control("state"))["writes"] as! [[String:Any]]
        try expect(!store.canResume && afterPartialResume.count == beforePartialResume,
                   "failed fresh input check blocks a stale resume")
        _ = try await control("config", ["tcpOmitSource":false])
        await store.refreshAmplifier()
        try expect(store.canResume, "resume context survives a failed action input check")
        await store.playPause()
        try expect(store.playback?.state == "playing" && store.playback?.mediaRoles?.path == stationA.path, "resume reactivates same preset rather than pause toggle")
        await store.playPause()
        await store.send(.previous)
        try expect(store.playback?.mediaRoles?.path == stationC.path, "previous from stopped radio activates wrapped station")
        state = try await control("state")
        writes = state["writes"] as! [[String:Any]]
        try expect(!writes.contains { ["next", "previous", "pause"].contains(($0["value"] as? [String:Any])?["control"] as? String ?? "") }, "radio uses preset activation and stop only")
        await store.playPause()
        observer.cancel(); await observer.value
        state = try await control("state")
        try expect((state["queueSizes"] as! [String:Int]).values.allSatisfy { $0 == 0 },
                   "leaving stopped radio unsubscribes all paths")
        try expect(store.lastKnownStationTitle == "Station C", "last-known stopped radio retains station identity through scene exit")
        observer = Task { await store.observe(host: "127.0.0.1") }
        try await wait { store.connected && store.amplifierStatus != nil && store.canResume }
        try expect(store.canResume && store.radioPreset?.path == stationC.path, "stopped preset survives scene observation restart for same host")
        let radioWriteCount = ((try await control("state"))["writes"] as! [[String:Any]]).count
        _ = try await control("config", ["inputID":99])
        await store.playPause()
        state = try await control("state")
        try expect((state["writes"] as! [[String:Any]]).count == radioWriteCount && !store.canResume, "external input switch blocks stale radio resume")
        _ = try await control("config", ["player":radioJSON, "inputID":22])
        try await wait { store.playback?.state == "playing" }
        var changedEntries = entries
        changedEntries["1"] = ["title":"Replacement", "path":"airable:https://example.com/radio/replacement"]
        _ = try await control("config", ["presets":changedEntries])
        await store.send(.next)
        state = try await control("state")
        try expect((state["writes"] as! [[String:Any]]).count == radioWriteCount, "changed source preset blocks station switching")
        _ = try await control("config", ["presets":entries])
        await store.loadPresets()
        _ = try await control("config", ["delay":0.3])
        let radioPending = Task { await store.send(.next) }
        try await Task.sleep(for: .milliseconds(80))
        store.stopObserving()
        observer.cancel()
        await radioPending.value
        observer.cancel(); await observer.value
        state = try await control("state")
        try expect((state["writes"] as! [[String:Any]]).count == radioWriteCount, "scene cancellation fences pending radio preset activation")

        _ = try await control("reset")
        _ = try await control("config", ["malformed":true])
        let api = try AmplifierAPI(host:"127.0.0.1")
        do { _ = try await api.playback(); throw NSError(domain:"malformed schema accepted",code:1) }
        catch let error as AmplifierAPI.APIError {
            try expect(error.localizedDescription.contains("controls.pause"), "schema diagnostics expose field not private JSON")
        }
        api.session.invalidateAndCancel()

        _ = try await control("reset")
        observer = Task { await store.observe(host: "127.0.0.1") }
        try await wait { store.connected }
        await store.loadPresets()
        let retainedPreset = store.presets.first!
        _ = try await control("config", ["malformed":true])
        try await wait { !store.connected && store.error != nil }
        try expect(store.lastKnownPlayback?.title == "Fixture Track" && store.playback == nil
                   && store.timing.position == nil && !store.isAvailable(.next) && !store.canResume
                   && store.radioPreset == nil && !retainedPreset.matchesSource(in: store.playback),
                   "observation loss retains identity without timing, commands or active preset")
        try expect(!store.isPlaying, "last-known playback cannot keep a disconnected display awake")
        try expect(store.artworkURL(host:"127.0.0.1")?.absoluteString == "https://example.com/art.png"
                   && store.artworkURL(host:"localhost") == nil,
                   "historical artwork remains available only for its amplifier host")
        await store.send(.next)
        await store.playPause()
        let historicalActivation = await store.playPreset(retainedPreset)
        state = try await control("state")
        try expect(historicalActivation == .notConfirmed && (state["writes"] as! [[String:Any]]).isEmpty,
                   "historical context never sends transport or preset activation")
        var recovered = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath:"Tests/Fixtures/active.json"))) as! [String:Any]
        var track = recovered["trackRoles"] as! [String:Any]
        track["title"] = "Fresh recovered track"
        recovered["trackRoles"] = track
        _ = try await control("config", ["malformed":false,"player":recovered])
        try await wait { store.connected && store.playback?.title == "Fresh recovered track" }
        try expect(store.isPlaying, "fresh playback restores the display hold after reconnecting")
        try expect(store.lastKnownPlayback?.title == "Fresh recovered track" && store.isAvailable(.next),
                   "fresh observation replaces historical listening context and restores capabilities")
        observer.cancel(); await observer.value

        _ = try await control("reset")
        let budgetAPI = try AmplifierAPI(host: "127.0.0.1")
        let coordinator = CommandCoordinator(api: budgetAPI)
        let transportRead = try await coordinator.read(.playback)
        let transportTraffic = try await control("state")
        try expect(transportRead.playback.playId != nil && (transportTraffic["positionReads"] as! [Any]).isEmpty,
                   "transport state confirmation does not read position")
        let seekRead = try await coordinator.read(.position)
        let seekTraffic = try await control("state")
        try expect(seekRead.positionCoherent && seekRead.position != nil
                   && (seekTraffic["positionReads"] as! [Any]).count == 1,
                   "seek confirmation reads one bracketed position sample")
        budgetAPI.session.invalidateAndCancel()

        // LYNG-4: a seek needs evidence of a same-track jump, not just proximity to its target.
        for (label, playbackState, behavior, start, target, confirmed, expectedPosition) in [
            ("stationary", "paused", "ignore", 2000, 0, false, 2000),
            ("unchanged target", "paused", "apply", 2000, 2000, false, 2000),
            ("playing overrun", "playing", "apply", 241000, 251000, false, 241000),
            ("paused jump", "paused", "apply", 2000, 0, true, 0),
            ("playing jump", "playing", "apply", 2000, 12000, true, 12000),
            ("natural progress", "playing", "progress", 2000, 4000, false, 4000),
            ("natural step", "playing", "natural-step", 8000, 10000, false, 9208),
            ("track change", "paused", "track", 2000, 0, false, 0),
            ("state change", "paused", "state-change", 2000, 3000, false, 3000),
            ("state bracket", "paused", "state-bracket", 2000, 3000, false, 3000),
            ("missing baseline", "paused", "missing", 2000, 0, false, 2000)
        ] where ProcessInfo.processInfo.environment["LYNG_SEEK_CASE"].map({ $0 == label }) ?? true {
            _ = try await control("reset")
            var player = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: "Tests/Fixtures/active.json"))) as! [String:Any]
            player["state"] = playbackState
            _ = try await control("config", ["player":player, "position":start, "paused":true, "seekBehavior":behavior])
            let interval = label == "natural progress" ? 2.1 : 0.05
            let seekStore = PlaybackStore(policy: ObservationPolicy(confirmationInterval: interval, confirmationAttempts: 2, statusPort: 18484, controlPort: nil))
            let seekObserver = Task { await seekStore.observe(host: "127.0.0.1") }
            try await wait { seekStore.connected && seekStore.playback?.playId != nil }
            let destination: SeekTarget = playbackState == "playing" ? .relative(Double(target - start)) : .absolute(Double(target))
            await seekStore.seek(to: destination, playID: seekStore.playback!.playId!)
            let result = try await control("state")
            let seekWrites = result["writes"] as! [[String:Any]]
            if label == "unchanged target" || label == "playing overrun" || label == "missing baseline" {
                try expect(seekWrites.isEmpty && result["position"] as? Int == expectedPosition
                           && seekStore.commandMessage != "Potwierdzono zmianę odtwarzania.",
                           "LYNG-4 \(label): no write or false confirmation without a distinct destination")
                seekObserver.cancel()
                await seekObserver.value
                continue
            }
            let payload = seekWrites.first?["value"] as? [String:Any]
            try expect(seekWrites.count == 1 && payload?["control"] as? String == "seekTime"
                       && payload?["time"] as? Int == target, "LYNG-4 \(label): exactly one requested seek")
            let actualPosition = result["position"] as! Int
            try expect(actualPosition == expectedPosition && seekStore.timing.position == Double(expectedPosition),
                       "LYNG-4 \(label): actual position is retained")
            let expectedMessage = confirmed ? "Potwierdzono zmianę odtwarzania." : "Żądanie przyjęte; nie potwierdzono jeszcze zmiany odtwarzania."
            try expect(seekStore.commandMessage == expectedMessage,
                       "LYNG-4 \(label): only a demonstrated jump confirms")
            print("SEEK \(label): reads=\(result["positionReads"]!) writes=\(seekWrites) message=\(seekStore.commandMessage ?? "nil")")
            seekObserver.cancel(); await seekObserver.value
        }
    }
}
