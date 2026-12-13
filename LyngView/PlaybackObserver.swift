import Foundation

/// Replacing a silent subscription is not a player disconnect. Keep the current
/// snapshot and command epoch valid while the new queue starts collecting events.
struct PlaybackObserver {
    let client: AmplifierAPI
    private var queue: String?
    private(set) var hasPresets = false
    private(set) var hasPosition = true
    private var cleanupPaths = AmplifierAPI.playerPaths
    private var guardrail = PollGuard()
    private var replacedForSilence = false
    private var lastPosition = ContinuousClock.now
    private var lastSnapshot = ContinuousClock.now

    init(client: AmplifierAPI) { self.client = client }

    mutating func subscribe() async throws -> PlaybackSnapshot {
        let paths = cleanupPaths
        let presets = hasPresets
        let position = hasPosition
        let next = try await client.modifyQueue("", adding: paths)
        client.metrics.queueDelta(1)
        await close()
        cleanupPaths = paths
        hasPresets = presets
        hasPosition = position
        queue = next
        guardrail = PollGuard()
        // Every new queue can start with historical positions lacking a track ID.
        // Drain once, then anchor both initial and replacement observations.
        _ = try await poll()
        let snapshot = try await client.snapshot()
        lastSnapshot = .now
        lastPosition = .now
        return snapshot
    }

    // Called only between polls. A failed modification can still have reached
    // the device, so teardown must cover every path we attempted to add.
    mutating func setSubscriptions(presets: Bool, position: Bool) async throws {
        guard let queue else { throw AmplifierAPI.APIError.response }
        var adding: [String] = []
        var removing: [String] = []
        if presets != hasPresets {
            if presets { adding = AmplifierAPI.presetPaths }
            else { removing = AmplifierAPI.presetPaths }
        }
        if position != hasPosition {
            if position { adding.append(AmplifierAPI.positionPath) }
            else { removing.append(AmplifierAPI.positionPath) }
        }
        cleanupPaths += adding
        let id = try await client.modifyQueue(queue, adding: adding, removing: removing)
        guard id == queue else { throw AmplifierAPI.APIError.response }
        cleanupPaths.removeAll { removing.contains($0) }
        if position && !hasPosition { positionReceived() }
        hasPresets = presets
        hasPosition = position
    }

    mutating func close() async {
        guard let queue else { return }
        self.queue = nil
        client.metrics.queueDelta(-1)
        await client.unsubscribe(queue: queue, paths: cleanupPaths)
        hasPresets = false
        hasPosition = true
        cleanupPaths = AmplifierAPI.playerPaths
    }

    mutating func poll(timeout: AmplifierAPI.PollTimeout = .active) async throws -> [AmplifierAPI.Event] {
        guard let queue else { throw AmplifierAPI.APIError.response }
        let start = ContinuousClock.now
        let events = try await client.events(queue: queue, timeout: timeout)
        try await guardrail.throttle(empty: events.isEmpty, since: start)
        return events
    }

    mutating func positionReceived() {
        lastPosition = .now
        replacedForSilence = false
    }

    func positionSilent(_ playback: Playback?, paused: Bool, interval: Double) -> Bool {
        !paused && playback?.state == "playing" && playback?.duration != nil
            && lastPosition.duration(to: .now) >= .seconds(interval)
    }

    func metadataDue(interval: Double) -> Bool { lastSnapshot.duration(to: .now) >= .seconds(interval) }

    mutating func synchronized(silent: Bool, stillPlaying: Bool) async throws -> PlaybackSnapshot? {
        lastSnapshot = .now
        guard silent else { return nil }
        lastPosition = .now
        guard stillPlaying, !replacedForSilence else { return nil }
        replacedForSilence = true
        return try await subscribe()
    }
}
