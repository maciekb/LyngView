import Foundation
import Combine

struct Playback: Decodable {
    struct Roles: Decodable {
        struct Media: Decodable {
            struct Metadata: Decodable {
                let artist: String?
                let album: String?
                let serviceID: String?
                let playbackSource: String?
                let radioStation: Bool?
            }
            struct Resource: Decodable {
                let codec: String?
                let mimeType: String?
                let sampleFrequency: Double?
                let bitsPerSample: Double?
                let nrAudioChannels: Double?
                let bitRate: Double?
            }
            let metaData: Metadata?
            let resources: [Resource]?
        }
        let title: String?
        let path: String?
        let icon: String?
        let mediaData: Media?
    }
    struct Controls: Decodable {
        let pause: Bool?
        let previous: Bool?
        let next_: Bool?
        let seekTime: Bool?
        let stop: Bool?
        let playMode: [String: Bool]?
    }
    struct Status: Decodable {
        let duration: Double?
    }
    struct PlayID: Decodable, Equatable {
        let timestamp: Int64
        let systemMemberId: String
    }
    let status: Status?
    let playId: PlayID?
    let state: String?
    let trackRoles: Roles?
    let mediaRoles: Roles?
    let controls: Controls?
    let error: String?

    var duration: Double? {
        guard let value = status?.duration, value.isFinite, value > 0 else { return nil }
        return value
    }

    var canSeek: Bool {
        controls?.seekTime == true && duration != nil && playId != nil
            && (state == "playing" || state == "paused")
    }

    var title: String? { radioTrack?.title ?? nonempty(trackRoles?.title) ?? nonempty(mediaRoles?.title) }
    var artist: String? { metadataArtist ?? radioTrack?.artist }

    private var metadataArtist: String? {
        nonempty(trackRoles?.mediaData?.metaData?.artist)
            ?? nonempty(mediaRoles?.mediaData?.metaData?.artist)
    }

    private var radioTrack: (artist: String, title: String)? {
        guard metadataArtist == nil,
              trackRoles?.mediaData?.metaData?.radioStation == true
                || mediaRoles?.mediaData?.metaData?.radioStation == true,
              let title = trackRoles?.title, title != mediaRoles?.title else { return nil }
        // These separators were observed on the connected radio presets.
        let dash = title.range(of: " - ")
        let slash = title.range(of: " / ")
        let separator: Range<String.Index>?
        if let dash, let slash {
            separator = dash.lowerBound < slash.lowerBound ? dash : slash
        } else {
            separator = dash ?? slash
        }
        guard let separator,
              let artist = nonempty(String(title[..<separator.lowerBound])),
              let song = nonempty(String(title[separator.upperBound...])) else { return nil }
        return (artist, song)
    }

    private func nonempty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
    var icon: String? {
        [trackRoles?.icon, mediaRoles?.icon].compactMap { nonempty($0) }.first {
            ArtworkAddress.url($0) != nil
        }
    }
    var album: String? { nonempty(trackRoles?.mediaData?.metaData?.album) ?? nonempty(mediaRoles?.mediaData?.metaData?.album) }
    var serviceID: String? { nonempty(trackRoles?.mediaData?.metaData?.serviceID) ?? nonempty(mediaRoles?.mediaData?.metaData?.serviceID) }
    var context: String? { nonempty(trackRoles?.mediaData?.metaData?.playbackSource) ?? nonempty(mediaRoles?.title) }
    var isRadio: Bool {
        serviceID == "airableRadios" || trackRoles?.mediaData?.metaData?.radioStation == true
            || mediaRoles?.mediaData?.metaData?.radioStation == true
    }
    var seekUnavailableReason: String? {
        if controls?.seekTime != true { return L10n.text("The source does not support seeking.") }
        if duration == nil { return L10n.text("Track duration unavailable.") }
        if playId == nil { return L10n.text("Track identifier unavailable.") }
        if state != "playing" && state != "paused" { return L10n.text("Seeking is unavailable in this state.") }
        return nil
    }
    var resource: Roles.Media.Resource? { trackRoles?.mediaData?.resources?.first }
    var stateLabel: String {
        switch state {
        case "playing": return L10n.text("Playing")
        case "paused": return L10n.text("Paused")
        case "stopped": return L10n.text("Playback stopped")
        case "transitioning": return L10n.text("Changing track")
        default: return L10n.text("State unavailable")
        }
    }
}

enum SeekTarget: Equatable {
    case absolute(Double)
    case relative(Double)

    // Use the display sample for the preview and the fresh, bracketed sample for the write.
    func position(from baseline: Double, duration: Double) -> Double? {
        let current = min(duration, max(0, baseline))
        let value: Double
        switch self {
        case .absolute(let position):
            guard position >= 0 else { return nil }
            value = position
        case .relative(let offset):
            value = current + offset
        }
        guard value.isFinite, value < Double(Int64.max) else { return nil }
        let destination = min(duration, max(0, value))
        // Do not offer or submit a step that displays as zero seconds.
        return abs(destination - current) >= 500 ? destination : nil
    }
}

enum PlaybackAction: String {
    case pause, resume, stop, next, previous

    func isAvailable(in playback: Playback) -> Bool {
        switch self {
        case .pause: return !playback.isRadio && playback.state == "playing" && playback.controls?.pause == true
        case .resume: return !playback.isRadio && playback.state == "paused" && playback.controls?.pause == true
        // Verified on TDAI-2210 / 1.1.8: airable stop works without advertised capabilities.
        case .stop: return playback.state == "playing" && (playback.controls?.stop == true
            || playback.serviceID == "airableRadios")
        case .next: return playback.controls?.next_ == true
        case .previous: return playback.controls?.previous == true
        }
    }
}

struct SavedPreset: Identifiable, Equatable {
    let id: Int
    let title: String
    let path: String

    var isRadio: Bool { path.hasPrefix("airable:") && path.contains("/radio/") }

    static func adjacent(to current: SavedPreset, action: PlaybackAction, in presets: [SavedPreset]) -> SavedPreset? {
        let stations = presets.filter(\.isRadio).sorted { $0.id < $1.id }
        guard stations.count > 1, let index = stations.firstIndex(where: { $0.id == current.id && $0.path == current.path }),
              action == .next || action == .previous else { return nil }
        return stations[(index + (action == .next ? 1 : stations.count - 1)) % stations.count]
    }

    func matchesSource(in playback: Playback?) -> Bool {
        guard let playback, playback.state == "playing" || playback.state == "paused",
              !path.isEmpty else { return false }
        return playback.mediaRoles?.path == path
    }

    struct Value: Decodable {
        let title: String?
        let path: String?

        func preset(at index: Int) -> SavedPreset? {
            guard let path, !path.isEmpty else { return nil }
            return SavedPreset(id: index, title: title.flatMap { $0.isEmpty ? nil : $0 } ?? "Preset \(index)", path: path)
        }
    }
}

struct PlaybackTiming {
    private(set) var position: Double?
    private(set) var extrapolating = false
    private var receivedAt: ContinuousClock.Instant?
    private var playID: Playback.PlayID?
    private var state: String?
    private var duration: Double?
    private var progressionCandidate = false
    private var heldPosition: Double?
    private var samplingSpotify = false
    // Allow one second of LAN jitter, but never coast through a missed read.
    private var freshness: Double { samplingSpotify ? seconds(Self.spotifyInterval) + 1 : 3 }
    static let spotifyInterval: Duration = .seconds(5)

    var nextSpotifySample: ContinuousClock.Instant? {
        extrapolating ? receivedAt?.advanced(by: Self.spotifyInterval) : nil
    }

    mutating func beginSpotifySampling() {
        samplingSpotify = true
    }

    mutating func accept(_ position: Double?, playback: Playback, at now: ContinuousClock.Instant) {
        let elapsed = receivedAt.map { seconds($0.duration(to: now)) }
        let delta = position.flatMap { value in self.position.map { value - $0 } }
        // The amplifier advances Spotify playTime in roughly 1.2 s steps.
        let toleranceMS: Double = samplingSpotify && playback.serviceID == "spotify" ? 1250 : 750
        // Require actual same-track progression, not just the device's state string.
        extrapolating = progressionCandidate && playID != nil && playID == playback.playId
            && state == "playing" && playback.state == "playing"
            && elapsed.map { $0 > 0 && $0 <= freshness } == true
            && delta.map { advance in
                advance > 0 && abs(advance - (elapsed ?? 0) * 1000) <= toleranceMS
            } == true
        samplingSpotify = false
        self.position = position
        receivedAt = position == nil ? nil : now
        playID = playback.playId
        state = playback.state
        duration = playback.duration
        progressionCandidate = position != nil && playback.state == "playing"
        heldPosition = nil
    }

    func displayedPosition(at now: ContinuousClock.Instant) -> Double? {
        guard let position else { return nil }
        let age = receivedAt.map { max(0, seconds($0.duration(to: now))) } ?? 0
        let value = heldPosition ?? (position + (extrapolating ? min(age, freshness) * 1000 : 0))
        return min(duration ?? value, max(0, value))
    }

    func isStale(at now: ContinuousClock.Instant) -> Bool {
        guard let receivedAt else { return false }
        return seconds(receivedAt.duration(to: now)) >= freshness
    }

    mutating func freeze(at now: ContinuousClock.Instant) {
        heldPosition = displayedPosition(at: now)
        extrapolating = false
        progressionCandidate = false
    }

    mutating func expire(at now: ContinuousClock.Instant) {
        if isStale(at: now) { freeze(at: now) }
    }

    private func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}

struct PlaybackSnapshot {
    let playback: Playback
    let position: Double?
    let receivedAt: ContinuousClock.Instant
    var positionReadStartedAt: ContinuousClock.Instant? = nil
    var positionCoherent = true
    var playMode: PlayMode? = nil
}

struct AmplifierAPI {
    let host: String
    let session: URLSession
    let lifetime: ObservationLifetime?
    let metrics: NetworkMetrics

    enum PollTimeout: Int {
        case active = 2
        case idle = 15

        var requestDeadline: TimeInterval { TimeInterval(rawValue + 6) }
    }

    static func validatedHost(_ host: String) throws -> String {
        let value = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains(where: { $0.isWhitespace }),
              let url = URL(string: "http://\(value):8080"), url.host == value,
              url.user == nil, url.password == nil, url.path.isEmpty else {
            throw APIError.invalidHost
        }
        return value
    }

    init(host: String, lifetime: ObservationLifetime? = nil, metrics: NetworkMetrics = NetworkMetrics()) throws {
        self.metrics = metrics
        self.host = try Self.validatedHost(host)
        guard NetworkMetrics.permits(host: self.host, endpoint: "getData", items: []) else {
            throw APIError.invalidHost
        }
        self.lifetime = lifetime
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = PollTimeout.idle.requestDeadline + 2
        configuration.httpMaximumConnectionsPerHost = 2
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration, delegate: AmplifierRedirectPolicy(), delegateQueue: nil)
    }

    func request(_ endpoint: String, items: [URLQueryItem], teardown: Bool = false,
                 pollTimeout: PollTimeout? = nil) async throws -> Data {
        guard NetworkMetrics.permits(host: host, endpoint: endpoint, items: items) else {
            metrics.traffic("blocked:\(endpoint)")
            throw APIError.response
        }
        if !teardown { try Task.checkCancellation(); try lifetime?.check() }
        var components = URLComponents()
        components.scheme = "http"
        components.host = host
        components.port = 8080
        components.path = "/api/\(endpoint)"
        components.queryItems = items
        guard let url = components.url else { throw APIError.invalidHost }
        var request = URLRequest(url: url)
        if let pollTimeout { request.timeoutInterval = pollTimeout.requestDeadline }
        let start = ContinuousClock.now
        metrics.recordHTTP()
        let path = items.first(where: { $0.name == "path" })?.value ?? ""
        let kind: String
        if endpoint == "getData" {
            if path == "player:player/data" { kind = "player" }
            else if path == Self.positionPath { kind = "position" }
            else if path == "settings:/mediaPlayer/playMode" { kind = "mode" }
            else if path.hasPrefix("settings:/presets/presets/") { kind = "preset" }
            else { kind = "other" }
        } else { kind = endpoint }
        metrics.traffic("http:\(kind)")
        var failed = true
        defer { metrics.finish(start: start, failed: failed && !Task.isCancelled) }
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw APIError.response }
        guard response.statusCode == 200 else { throw APIError.http(endpoint, response.statusCode) }
        failed = false
        return data
    }

    func playback() async throws -> Playback {
        let data = try await request("getData", items: [
            URLQueryItem(name: "path", value: "player:player/data"),
            URLQueryItem(name: "roles", value: "value")
        ])
        let values: [Playback] = try decode(data, endpoint: "getData player")
        guard values.count == 1, let value = values.first, value.state != nil else {
            throw APIError.response
        }
        return value
    }

    func snapshot(includeMode: Bool = true) async throws -> PlaybackSnapshot {
        let before = try await playback()
        guard before.duration != nil else {
            return PlaybackSnapshot(playback: before, position: nil, receivedAt: .now,
                                    playMode: includeMode ? try? await readPlayMode() : nil)
        }
        let positionReadStartedAt = ContinuousClock.now
        let position = try? await playTime()
        let receivedAt = ContinuousClock.now
        let after = try await playback()
        // Radio can lose its duration without changing playId or playback state.
        let coherent = after.duration != nil && before.playId != nil
            && before.playId == after.playId && before.state == after.state
        return PlaybackSnapshot(playback: after, position: coherent ? position : nil, receivedAt: receivedAt,
                                positionReadStartedAt: positionReadStartedAt, positionCoherent: coherent,
                                playMode: includeMode ? try? await readPlayMode() : nil)
    }

    func playTime() async throws -> Double {
        struct Value: Decodable {
            let type: String
            let i64_: Double?
        }
        let data = try await request("getData", items: [
            URLQueryItem(name: "path", value: "player:player/data/playTime"),
            URLQueryItem(name: "roles", value: "value")
        ])
        let values: [Value] = try decode(data, endpoint: "getData playTime")
        guard values.count == 1, let value = values.first, value.type == "i64_",
              let time = value.i64_, time.isFinite, time >= 0 else { throw APIError.response }
        return time
    }

    struct Event: Decodable {
        struct Value: Decodable {
            let type: String?
            let i64_: Double?
            let playerPlayMode: String?
        }
        let itemType: String
        let path: String?
        let itemValue: Value?

        var position: Double? {
            guard itemType == "update", path == AmplifierAPI.positionPath,
                  itemValue?.type == "i64_", let value = itemValue?.i64_,
                  value.isFinite, value >= 0 else { return nil }
            return value
        }
    }

    private struct Subscription: Encodable {
        let path: String
        let type = "itemWithValue"
    }

    static let positionPath = "player:player/data/playTime"
    static let playerPaths = ["player:player/data", positionPath, "settings:/mediaPlayer/playMode"]
    // Only the first ten have confirmed event and individual-read paths.
    static let presetCapacity = 20
    static let presetPaths = (0..<10).map { "settings:/presets/presets/\($0)" }

    func modifyQueue(_ queue: String, adding: [String] = [], removing: [String] = [],
                     teardown: Bool = false) async throws -> String {
        func subscriptions(_ paths: [String]) throws -> String {
            guard !paths.isEmpty else { return "[]" }
            let items = paths.map { Subscription(path: $0) }
            return String(decoding: try JSONEncoder().encode(items), as: UTF8.self)
        }
        let data = try await request("event/modifyQueue", items: [
            URLQueryItem(name: "queueId", value: queue),
            URLQueryItem(name: "subscribe", value: try subscriptions(adding)),
            URLQueryItem(name: "unsubscribe", value: try subscriptions(removing))
        ], teardown: teardown)
        let id: String = try decode(data, endpoint: "event/modifyQueue")
        guard !id.isEmpty else { throw APIError.response }
        return id
    }

    func events(queue: String, timeout: PollTimeout) async throws -> [Event] {
        let data = try await request("event/pollQueue", items: [
            URLQueryItem(name: "queueId", value: queue),
            URLQueryItem(name: "timeout", value: String(timeout.rawValue))
        ], pollTimeout: timeout)
        return try decode(data, endpoint: "event/pollQueue")
    }

    func unsubscribe(queue: String, paths: [String] = AmplifierAPI.playerPaths) async {
        // Teardown must still run when the observation task has been cancelled.
        await Task.detached {
            // A scene exit may already be cancelling the observation session.
            // Use a dedicated short-lived session rather than creating tasks on an invalidated one.
            guard let cleanup = try? AmplifierAPI(host: host, metrics: metrics) else { return }
            defer { cleanup.session.invalidateAndCancel() }
            _ = try? await cleanup.modifyQueue(queue, removing: paths, teardown: true)
        }.value
    }

    func seek(to milliseconds: Double) async throws {
        struct Value: Encodable {
            let control = "seekTime"
            let time: Int64
        }
        let value = String(decoding: try JSONEncoder().encode(Value(time: Int64(milliseconds))), as: UTF8.self)
        try await write(items: [
            URLQueryItem(name: "path", value: "player:player/control"),
            URLQueryItem(name: "roles", value: "activate"),
            URLQueryItem(name: "value", value: value)
        ])
    }

    func send(_ action: PlaybackAction) async throws {
        let value = String(decoding: try JSONEncoder().encode(["control": action == .resume ? "pause" : action.rawValue]), as: UTF8.self)
        try await write(items: [
            URLQueryItem(name: "path", value: "player:player/control"),
            URLQueryItem(name: "roles", value: "activate"),
            URLQueryItem(name: "value", value: value)
        ])
    }

    func preset(at index: Int) async throws -> SavedPreset? {
        guard (0..<Self.presetCapacity).contains(index) else { throw APIError.response }
        if !Self.presetPaths.indices.contains(index) {
            return try await presets().first { $0.id == index }
        }
        let data = try await request("getData", items: [
            URLQueryItem(name: "path", value: Self.presetPaths[index]),
            URLQueryItem(name: "roles", value: "value")
        ])
        let values: [SavedPreset.Value] = try decode(data, endpoint: "getData preset")
        guard values.count == 1, let value = values.first else { throw APIError.response }
        return value.preset(at: index)
    }

    func presets() async throws -> [SavedPreset] {
        struct Page: Decodable {
            let rowsCount: Int
            let rows: [SavedPreset.Value]
        }
        let data = try await request("getRows", items: [
            URLQueryItem(name: "from", value: "0"),
            URLQueryItem(name: "to", value: String(Self.presetCapacity - 1)),
            URLQueryItem(name: "roles", value: "@all"),
            URLQueryItem(name: "path", value: "presets:/data"),
            URLQueryItem(name: "type", value: "structure")
        ])
        let page: Page = try decode(data, endpoint: "getRows presets")
        guard page.rows.count == min(page.rowsCount, Self.presetCapacity) else { throw APIError.response }
        return page.rows.enumerated().compactMap { $1.preset(at: $0) }
    }

    func playPreset(_ index: Int) async throws {
        struct Value: Encodable {
            let type = "i32_"
            let i32_: Int
        }
        let value = String(decoding: try JSONEncoder().encode(Value(i32_: index)), as: UTF8.self)
        try await write(expectedBody: "true", items: [
            URLQueryItem(name: "path", value: "presets:/playPreset"),
            URLQueryItem(name: "roles", value: "activate"),
            URLQueryItem(name: "value", value: value)
        ])
    }

    func readPlayMode() async throws -> PlayMode {
        struct Value: Decodable { let type: String; let playerPlayMode: String }
        let data = try await request("getData", items: [URLQueryItem(name: "path", value: "settings:/mediaPlayer/playMode"),
                                                    URLQueryItem(name: "roles", value: "value")])
        let values: [Value] = try decode(data, endpoint: "getData playMode")
        guard values.count == 1, values[0].type == "playerPlayMode",
              let mode = PlayMode(rawValue: values[0].playerPlayMode) else { throw APIError.response }
        return mode
    }

    func setPlayMode(_ mode: PlayMode) async throws {
        let value = String(decoding: try JSONEncoder().encode(["control": "changePlayMode", "playMode": mode.rawValue]), as: UTF8.self)
        try await write(items: [URLQueryItem(name: "path", value: "player:player/control"),
                                               URLQueryItem(name: "roles", value: "activate"), URLQueryItem(name: "value", value: value)])
    }

    private func write(expectedBody: String = "null", items: [URLQueryItem]) async throws {
        let data = try await request("setData", items: items)
        // Transport returns JSON null; preset activation returns JSON true on the target.
        // An unfamiliar HTTP 200 body is not proof of acceptance.
        guard String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == expectedBody else {
            throw APIError.response
        }
    }

    private func decode<Value: Decodable>(_ data: Data, endpoint: String) throws -> Value {
        do { return try JSONDecoder().decode(Value.self, from: data) }
        catch let error as DecodingError {
            let path: [CodingKey]
            switch error {
            case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context): path = context.codingPath
            case .keyNotFound(let key, let context): path = context.codingPath + [key]
            @unknown default: path = []
            }
            throw APIError.schema(endpoint, path.map(\.stringValue).joined(separator: "."))
        }
    }

    enum APIError: LocalizedError {
        case invalidHost, response
        case http(String, Int), schema(String, String)
        var errorDescription: String? {
            switch self {
            case .invalidHost: return L10n.text("Enter a hostname or IPv4 address, without http:// or a port.")
            case .response: return L10n.text("The amplifier returned an unexpected API response.")
            case .http(let endpoint, let status): return L10n.format("HTTP error %@: %@.", String(status), endpoint)
            case .schema(let endpoint, let path): return L10n.format("Unexpected API format: %@, field %@.", endpoint, path.isEmpty ? "root" : path)
            }
        }
    }
}


// Cancellation handlers run outside MainActor. A lifetime fences independent button tasks too.
final class ObservationLifetime: @unchecked Sendable {
    private let lock = NSLock()
    private var active = true
    var isActive: Bool { lock.lock(); defer { lock.unlock() }; return active }
    func cancel() { lock.lock(); active = false; lock.unlock() }
    func check() throws { if !isActive { throw CancellationError() } }
}

enum PlayMode: String, CaseIterable {
    case normal, shuffle, repeatOne, repeatAll, shuffleRepeatOne, shuffleRepeatAll
    var label: String {
        switch self {
        case .normal: return L10n.text("No repeat")
        case .shuffle: return L10n.text("Shuffle")
        case .repeatOne: return L10n.text("Repeat track")
        case .repeatAll: return L10n.text("Repeat all")
        case .shuffleRepeatOne: return L10n.text("Shuffle + repeat track")
        case .shuffleRepeatAll: return L10n.text("Shuffle + repeat all")
        }
    }
    func isAvailable(in playback: Playback) -> Bool {
        guard let capabilities = playback.controls?.playMode else { return false }
        return self == .normal ? capabilities.values.contains(true) : capabilities[rawValue] == true
    }
}

struct ObservationPolicy {
    var staleFeedInterval: Double = 15
    var metadataInterval: Double = 60
    var reconnectDelay: Double = 2
    var confirmationInterval: Double = 0.4
    var confirmationAttempts = 6
    var successFeedbackDuration: Double = 3
    var sleepForSuccessFeedback: @MainActor (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    var statusPort: UInt16 = 84
    var controlPort: UInt16? = 80
    var controlSilence: Double = 12
}

@MainActor
final class PlaybackStore: ObservableObject {
    @Published private(set) var playback: Playback?
    /// Historical display context only; never used to authorize player controls.
    private struct HistoricalPlayback {
        let playback: Playback
        let stationTitle: String?
        let inputName: String?
    }
    @Published private var historicalPlayback: HistoricalPlayback?
    var lastKnownPlayback: Playback? { historicalPlayback?.playback }
    var lastKnownStationTitle: String? { historicalPlayback?.stationTitle }
    var lastKnownInputName: String? { historicalPlayback?.inputName }
    @Published private var connectionFeedback: LocalizedMessage?
    var error: String? { connectionFeedback?.text }
    @Published private(set) var connected = false
    @Published private(set) var sending = false
    @Published private(set) var commandNeedsAttention = false
    @Published private var commandFeedback: LocalizedMessage? {
        didSet {
            commandFeedbackExpiryTask?.cancel()
            commandFeedbackExpiryTask = nil
            commandNeedsAttention = commandFeedback != nil
        }
    }
    var commandMessage: String? { commandFeedback?.text }
    @Published private var loadedPresets: [SavedPreset]?
    var presets: [SavedPreset] { loadedPresets ?? [] }
    var hasSavedPresets: Bool? {
        guard connected, !loadingPresets, presetFeedback == nil else { return nil }
        return loadedPresets.map { !$0.isEmpty }
    }
    @Published private(set) var loadingPresets = false
    @Published private var presetFeedback: LocalizedMessage?
    var presetError: String? { presetFeedback?.text }
    @Published private(set) var timing = PlaybackTiming()
    @Published private(set) var playMode: PlayMode?
    @Published private(set) var amplifierStatus: AmplifierStatus?
    @Published private var amplifierFeedback: LocalizedMessage?
    var amplifierError: String? { amplifierFeedback?.text }
    @Published private(set) var lastEventAt: Date?
    @Published private(set) var lastPositionAt: Date?
    @Published private(set) var lastSnapshotAt: Date?
    @Published private(set) var lastAmplifierAt: Date?
    @Published private(set) var resynchronizations = 0
    @Published private(set) var observingHost = ""
    @Published private(set) var confirmedPausedTrack: Playback.PlayID?
    private var pausedPosition: Double?
    private var api: AmplifierAPI?
    private var lifetime: ObservationLifetime?
    private var generation = 0
    private var commandRevision = 0
    private var sendingID: UUID?
    private var dismissedSuccessCommandID: UUID?
    private var commandFeedbackExpiryTask: Task<Void, Never>?
    private var presetLoadID: UUID?
    private var presetRefreshTask: Task<Void, Never>?
    private var presetPanelVisible = false
    private var idlePoll: Task<[AmplifierAPI.Event], Error>?
    @Published private(set) var presetSubscriptionActive = false
    private var presetRepository: PresetRepository?
    private var presetRepositoryGeneration = -1
    private var presetRepositoryEpoch = -1
    private var statusRefreshID: UUID?
    private var statusTask: Task<Void, Never>?
    private var statusMonitor = AmplifierStatusMonitor()
    private var statusInputRevision = 0
    @Published private(set) var controlStreaming: Bool?
    private var controlTask: Task<Void, Never>?
    private var routeChanges: AsyncStream<Void>.Continuation?
    private var awaitingControl = false
    private var playerRequired: Bool { controlStreaming != false || presetPanelVisible }

    // SRCNAME numbers are not control IDs (airable reports 25 vs 72 on the same unit).
    private enum RadioInput: Equatable { case tcp(Int), control(Int) }
    private var currentInput: RadioInput? {
        guard let id = amplifierStatus?.inputID else { return nil }
        return controlStreaming == nil ? .tcp(id) : .control(id)
    }
    private var retryRevision = 0
    private var connectionEpoch = 0
    private var commandEpoch = 0
    private var awaitingPresetSwitch = false
    private struct StoppedRadio {
        let preset: SavedPreset
        let input: RadioInput
        let playID: Playback.PlayID
    }
    private var stoppedRadio: StoppedRadio?
    private let policy: ObservationPolicy
    let metrics = NetworkMetrics()

    init(policy: ObservationPolicy = ObservationPolicy()) { self.policy = policy }

    deinit { commandFeedbackExpiryTask?.cancel() }

    func dismissSuccessfulCommandFeedback() {
        dismissedSuccessCommandID = sendingID
        clearSuccessfulCommandFeedback()
    }

    private func clearSuccessfulCommandFeedback() {
        if commandFeedback != nil && !commandNeedsAttention { commandFeedback = nil }
    }

    var isPlaying: Bool {
        connected && playback?.state == "playing" && !canResume
    }

    var canResume: Bool {
        guard connected else { return false }
        if let stoppedRadio, playback?.state == "stopped", playback?.playId == stoppedRadio.playID {
            return currentInput == stoppedRadio.input
                && presets.contains { $0.id == stoppedRadio.preset.id && $0.path == stoppedRadio.preset.path }
        }
        guard let playback, !playback.isRadio, playback.controls?.pause == true else { return false }
        return playback.state == "paused" || (confirmedPausedTrack != nil && confirmedPausedTrack == playback.playId)
    }
    var primaryAction: PlaybackAction { canResume ? .resume : (playback?.isRadio == true ? .stop : .pause) }
    func positionIsStale(at now: ContinuousClock.Instant) -> Bool {
        isPlaying && timing.isStale(at: now)
    }

    var needsPresetObservation: Bool {
        presetPanelVisible || playback?.isRadio == true || (stoppedRadio != nil && playback?.state == "stopped")
    }

    func setPresetPanelVisible(_ visible: Bool) {
        guard visible != presetPanelVisible else { return }
        presetPanelVisible = visible
        if visible {
            if presetSubscriptionActive, let api {
                // Radio can keep the first ten slots subscribed between panel visits.
                presetRepository(for: api).invalidate(Set(AmplifierAPI.presetPaths.indices))
            } else {
                idlePoll?.cancel()
            }
        }
        if controlStreaming == false { routeChanges?.yield(()) }
    }

    private var playingLiveRadio: Bool {
        guard let playback else { return false }
        return playback.isRadio && playback.state == "playing" && playback.duration == nil
    }

    // Input IDs and display names are device-specific. External inputs report
    // a stopped player without stream metadata, including on TV ARC.
    private var canWaitForIdleInput: Bool {
        guard let playback, playback.state == "stopped", !needsPresetObservation,
              amplifierStatus?.inputID != nil else { return false }
        return playback.duration == nil && playback.serviceID == nil && playback.title == nil
            && playback.trackRoles?.path == nil && playback.mediaRoles?.path == nil
    }

    private var samplingSpotify: Bool {
        playback?.serviceID == "spotify" && playback?.duration != nil && timing.extrapolating
            && !canResume && !needsPresetObservation && !sending
    }

    // Scoped to one outstanding metadata poll. A track change cancels the sampler
    // before applying the new snapshot; playTime itself has no track identity.
    private func sampleSpotify(_ client: AmplifierAPI, poll: Task<[AmplifierAPI.Event], Error>,
                               current: Int, token: ObservationLifetime) async {
        let revision = commandRevision
        let retry = retryRevision
        func valid() -> Bool {
            !Task.isCancelled && !poll.isCancelled && isCurrent(current, token)
                && commandRevision == revision && retryRevision == retry && samplingSpotify
        }
        do {
            while valid(), let deadline = timing.nextSpotifySample, let playback {
                try await Task.sleep(until: deadline, clock: .continuous)
                guard valid() else { return }
                let position = try await client.playTime()
                let now = ContinuousClock.now
                guard valid(), playback.playId == self.playback?.playId else { return }
                // A seek, pause or track boundary needs a coherent snapshot.
                var sample = timing
                sample.accept(position, playback: playback, at: now)
                guard sample.extrapolating else { poll.cancel(); return }
                sample.beginSpotifySampling()
                timing = sample
                lastPositionAt = Date()
            }
        } catch {
            if valid() { poll.cancel() }
        }
    }

    private func waitForIdlePoll(_ task: Task<[AmplifierAPI.Event], Error>, generation current: Int) async throws -> [AmplifierAPI.Event]? {
        idlePoll = task
        defer { if generation == current { idlePoll = nil } }
        do {
            return try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
        } catch {
            // Opening presets interrupts only the pending read, not the queue.
            guard task.isCancelled, !Task.isCancelled else { throw error }
            return nil
        }
    }

    var radioPreset: SavedPreset? {
        guard connected else { return nil }
        if let stoppedRadio, canResume { return stoppedRadio.preset }
        guard playback?.isRadio == true else { return nil }
        return presets.first { $0.isRadio && $0.matchesSource(in: playback) }
    }

    func isAvailable(_ action: PlaybackAction) -> Bool {
        guard connected, let playback else { return false }
        if action == .next || action == .previous, let preset = radioPreset {
            return SavedPreset.adjacent(to: preset, action: action, in: presets) != nil
        }
        if playback.isRadio && (action == .next || action == .previous) { return false }
        return action == .resume ? canResume : action.isAvailable(in: playback)
    }

    private func apply(_ snapshot: PlaybackSnapshot) {
        guard controlStreaming != false else { return }
        if let previous = playback?.playId, let next = snapshot.playback.playId, previous != next {
            metrics.traffic("track-change")
        }
        if let stoppedRadio, snapshot.playback.state != "stopped" || snapshot.playback.playId != stoppedRadio.playID {
            self.stoppedRadio = nil
        }
        if confirmedPausedTrack != snapshot.playback.playId
            || (snapshot.position.map { abs($0 - (pausedPosition ?? $0)) > 100 } == true) {
            confirmedPausedTrack = nil
            pausedPosition = nil
        }
        playback = snapshot.playback
        historicalPlayback = HistoricalPlayback(playback: snapshot.playback,
                                                stationTitle: radioPreset?.title,
                                                inputName: amplifierStatus?.inputName)
        playMode = snapshot.playMode
        timing.accept(snapshot.position, playback: snapshot.playback, at: snapshot.receivedAt)
        connectionFeedback = snapshot.playback.error.flatMap { value in
            value.isEmpty ? nil : LocalizedMessage { value }
        }
        lastSnapshotAt = Date()
        if snapshot.position != nil { lastPositionAt = Date() }
    }

    private func clearCurrentPlayback() {
        idlePoll?.cancel()
        idlePoll = nil
        clearSuccessfulCommandFeedback()
        if connected, let playback {
            historicalPlayback = HistoricalPlayback(playback: playback,
                                                    stationTitle: radioPreset?.title,
                                                    inputName: amplifierStatus?.inputName)
        }
        playback = nil
        timing = PlaybackTiming()
        playMode = nil
        connected = false
        loadedPresets = nil
        stopPresetRefresh()
    }

    // The view calls this synchronously on scene exit; cancellation also fences via lifetime.
    func stopObserving(nextHost: String? = nil) {
        clearCurrentPlayback()
        if let nextHost, nextHost != observingHost {
            historicalPlayback = nil
        }
        lifetime?.cancel()
        controlTask?.cancel()
        controlTask = nil
        routeChanges?.finish()
        routeChanges = nil
        controlStreaming = nil
        generation += 1
        api = nil
        amplifierStatus = nil
        confirmedPausedTrack = nil
        pausedPosition = nil
        sendingID = nil
        awaitingPresetSwitch = false
        dismissedSuccessCommandID = nil
        sending = false
        presetLoadID = nil
        loadingPresets = false
        statusRefreshID = nil
        statusTask?.cancel()
        statusTask = nil
    }

    func retryConnection() {
        retryRevision += 1
        connectionEpoch += 1
        clearCurrentPlayback()
        routeChanges?.yield(())
    }

    func observe(host: String) async {
        stopObserving(nextHost: host)
        if observingHost != host {
            stoppedRadio = nil
            let visible = statusMonitor.diagnosticsVisible
            statusMonitor = AmplifierStatusMonitor()
            statusMonitor.visibilityChanged(visible)
        } else {
            statusMonitor.wake()
        }
        let current = generation
        let token = ObservationLifetime()
        lifetime = token
        observingHost = host
        connectionFeedback = nil
        commandFeedback = nil
        loadedPresets = nil
        presetFeedback = nil
        amplifierFeedback = nil
        lastEventAt = nil
        lastPositionAt = nil
        lastSnapshotAt = nil
        lastAmplifierAt = nil
        resynchronizations = 0
        defer {
            token.cancel()
            if current == generation { stopObserving() }
        }
        await withTaskCancellationHandler {
            do {
                let client = try AmplifierAPI(host: host, lifetime: token, metrics: metrics)
                defer { client.session.invalidateAndCancel() }
                api = client
                await observeRoutes(client, current: current, token: token)
            } catch {
                if isCurrent(current, token) && !Task.isCancelled { self.connectionFeedback = LocalizedMessage { Self.describe(error) } }
            }
        } onCancel: { token.cancel() }
    }

    private func receiveControl(_ update: ControlState.Update?) {
        let previous = controlStreaming
        let wasWaiting = awaitingControl
        awaitingControl = false
        if let update {
            let switched = previous != nil && amplifierStatus?.inputID != update.status.inputID
            if switched { metrics.traffic("source-change") }
            if previous == nil {
                statusInputRevision += 1
                statusTask?.cancel()
                statusTask = nil
            }
            if previous != update.streaming { controlStreaming = update.streaming }
            amplifierStatus = update.status
            amplifierFeedback = nil
            lastAmplifierAt = Date()
            if let stoppedRadio, stoppedRadio.input != currentInput { self.stoppedRadio = nil }
            if switched || (previous != false && !update.streaming) {
                playback = nil
                historicalPlayback = nil
                timing = PlaybackTiming()
                playMode = nil
                confirmedPausedTrack = nil
                pausedPosition = nil
                idlePoll?.cancel()
                // Invalidate pending batches even if a fast switch back to
                // streaming coalesces both route notifications.
                retryRevision += 1
                // Only an already dispatched preset may cross one switch to
                // streaming. Its readback still has to match the selected path.
                if awaitingPresetSwitch && update.streaming && commandEpoch == connectionEpoch {
                    commandEpoch += 1
                }
                awaitingPresetSwitch = false
                connectionEpoch += 1
            }
            if !update.streaming {
                connected = true
                connectionFeedback = nil
            }
            if switched && previous == update.streaming { routeChanges?.yield(()) }
        } else {
            guard wasWaiting || previous != nil else { return }
            controlStreaming = nil
            amplifierStatus = nil
            statusMonitor.wake()
            scheduleStatus()
            if previous == false {
                retryRevision += 1
                clearCurrentPlayback()
            }
        }
        if wasWaiting || previous != controlStreaming { routeChanges?.yield(()) }
    }

    private func observeRoutes(_ client: AmplifierAPI, current: Int, token: ObservationLifetime) async {
        let (changes, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        routeChanges = continuation
        awaitingControl = true
        if let port = policy.controlPort, let url = URL(string: "ws://\(client.host):\(port)/") {
            controlTask = Task { [weak self, policy] in
                await AmplifierControl().observe(url: url, policy: policy, metrics: client.metrics) { [weak self] value in
                    guard let self, self.isCurrent(current, token) else { return }
                    self.receiveControl(value)
                }
            }
        } else {
            receiveControl(nil)
        }

        var player: Task<Void, Never>?
        var runningRevision: Int?
        for await _ in changes {
            guard isCurrent(current, token), !Task.isCancelled else { break }
            // Stop the previous queue before starting another. A control failure
            // during streaming only changes status transport, not the player.
            if player != nil && playerRequired && runningRevision == retryRevision { continue }
            player?.cancel()
            await player?.value
            player = nil
            guard isCurrent(current, token), !Task.isCancelled else { break }
            stopPresetRefresh()
            guard playerRequired else { continue }
            let retry = retryRevision
            runningRevision = retry
            player = Task { [self] in
                var backoff = RetryBackoff(base: policy.reconnectDelay)
                while !Task.isCancelled && isCurrent(current, token) && retry == retryRevision {
                    var observer = PlaybackObserver(client: client)
                    do {
                        if !connected { connectionEpoch += 1 }
                        let initial = try await observer.subscribe()
                        let established = ContinuousClock.now
                        try checkCurrent(current, token)
                        guard retry == retryRevision else { throw CancellationError() }
                        apply(initial)
                        connected = true
                        var resynchronize = false
                        while !Task.isCancelled && isCurrent(current, token) && retry == retryRevision {
                            let wantsPresets = needsPresetObservation
                            let spotify = samplingSpotify && !resynchronize
                            let wantsPosition = !playingLiveRadio && !spotify
                            if wantsPresets != observer.hasPresets || wantsPosition != observer.hasPosition {
                                let presetsChanged = wantsPresets != observer.hasPresets
                                let restoringPosition = wantsPosition && !observer.hasPosition
                                try await observer.setSubscriptions(presets: wantsPresets, position: wantsPosition)
                                try checkCurrent(current, token)
                                guard retry == retryRevision else { break }
                                // The first batch after re-adding playTime can include historical samples.
                                if restoringPosition { resynchronize = true }
                                if presetsChanged && wantsPresets {
                                    presetSubscriptionActive = true
                                    refreshSubscribedPresets(Set(AmplifierAPI.presetPaths.indices), api: client, token: token)
                                } else if presetsChanged {
                                    stopPresetRefresh()
                                }
                                // Commands or panel changes may have interleaved with modifyQueue.
                                continue
                            }
                            let revision = commandRevision
                            let events: [AmplifierAPI.Event]
                            let longWait = !resynchronize && !sending
                            if spotify {
                                timing.beginSpotifySampling()
                                let task = Task { try await observer.poll(timeout: .idle) }
                                async let _: Void = sampleSpotify(client, poll: task, current: current, token: token)
                                guard let batch = try await waitForIdlePoll(task, generation: current) else {
                                    resynchronize = true
                                    continue
                                }
                                events = batch
                            } else if longWait && canWaitForIdleInput {
                                let task = Task { try await observer.poll(timeout: .idle) }
                                guard let batch = try await waitForIdlePoll(task, generation: current) else {
                                    // An interrupted response may have contained a player change.
                                    resynchronize = true
                                    continue
                                }
                                events = batch
                            } else {
                                // Radio also carries preset changes. Keep this read alive across
                                // commands so a slot event already drained by the device is not lost.
                                events = try await observer.poll(timeout: longWait && playingLiveRadio ? .idle : .active)
                            }
                            let now = ContinuousClock.now
                            if elapsed(established, now) >= 10 { backoff.reset() }
                            try checkCurrent(current, token)
                            guard retry == retryRevision else { break }
                            if !events.isEmpty { lastEventAt = Date() }
                            // Slot invalidations survive an overlapping command even when
                            // its revision fence discards player data from this batch.
                            if observer.hasPresets && needsPresetObservation {
                                let changed = Set(events.compactMap { event -> Int? in
                                    guard event.itemType == "update", let path = event.path else { return nil }
                                    return AmplifierAPI.presetPaths.firstIndex(of: path)
                                })
                                if !changed.isEmpty { refreshSubscribedPresets(changed, api: client, token: token) }
                            }
                            guard revision == commandRevision, !sending else { resynchronize = true; continue }
                            let metadataChanged = events.contains { $0.itemType == "update" && $0.path == "player:player/data" }
                            if events.contains(where: { $0.position != nil }) { observer.positionReceived() }
                            let positionSilent = observer.hasPosition && observer.positionSilent(playback, paused: canResume, interval: policy.staleFeedInterval)
                            let watchdog = positionSilent || observer.metadataDue(interval: policy.metadataInterval)
                            if metadataChanged || resynchronize || watchdog {
                                let snapshot = try await client.snapshot()
                                try checkCurrent(current, token)
                                guard retry == retryRevision else { break }
                                if revision == commandRevision && !sending {
                                    let sameTrack = playback?.playId == snapshot.playback.playId
                                    apply(snapshot)
                                    resynchronize = false
                                    if watchdog { resynchronizations += 1 }
                                    let stillPlaying = sameTrack && !canResume && playback?.state == "playing" && playback?.duration != nil
                                    if let anchor = try await observer.synchronized(silent: positionSilent, stillPlaying: stillPlaying) {
                                        try checkCurrent(current, token)
                                        guard retry == retryRevision else { break }
                                        if observer.hasPresets && needsPresetObservation {
                                            refreshSubscribedPresets(Set(AmplifierAPI.presetPaths.indices), api: client, token: token)
                                        }
                                        if revision == commandRevision && !sending { apply(anchor) }
                                        else { resynchronize = true }
                                    }
                                } else { resynchronize = true }
                            } else {
                                if let modeEvent = events.last(where: { $0.path == "settings:/mediaPlayer/playMode" && $0.itemType == "update" }) {
                                    playMode = modeEvent.itemValue?.playerPlayMode.flatMap(PlayMode.init(rawValue:))
                                }
                                if observer.hasPosition, let position = events.last(where: { $0.position != nil })?.position,
                                   let playback, playback.duration != nil {
                                    if let pausedPosition, abs(position - pausedPosition) > 100 {
                                        confirmedPausedTrack = nil
                                        self.pausedPosition = nil
                                    }
                                    timing.accept(position, playback: playback, at: now)
                                    lastPositionAt = Date()
                                }
                            }
                            timing.expire(at: .now)
                        }
                    } catch {
                        if isCurrent(current, token) && !Task.isCancelled && retry == retryRevision && controlStreaming == false {
                            stopPresetRefresh()
                            presetFeedback = LocalizedMessage { Self.describe(error) }
                        } else if isCurrent(current, token) && !Task.isCancelled && retry == retryRevision {
                            clearCurrentPlayback()
                            self.connectionFeedback = LocalizedMessage { Self.describe(error) }
                            connectionEpoch += 1
                        }
                    }
                    // A route change cancels only this queue, not the host lifetime.
                    await observer.close()
                    if Task.isCancelled || !isCurrent(current, token) || retry != retryRevision { break }
                    do { try await Task.sleep(for: .seconds(backoff.next())) } catch { break }
                    metrics.reconnect()
                }
            }
        }
        player?.cancel()
        await player?.value
    }

    private func isCurrent(_ current: Int, _ token: ObservationLifetime) -> Bool {
        current == generation && token.isActive
    }
    private func checkCurrent(_ current: Int, _ token: ObservationLifetime) throws {
        try Task.checkCancellation()
        guard isCurrent(current, token) else { throw CancellationError() }
    }
    private func checkCommand(_ current: Int, _ token: ObservationLifetime) throws {
        try checkCurrent(current, token)
        guard connected, commandEpoch == connectionEpoch else { throw CancellationError() }
    }
    private func elapsed(_ from: ContinuousClock.Instant, _ to: ContinuousClock.Instant) -> Double {
        let duration = from.duration(to: to).components
        return Double(duration.seconds) + Double(duration.attoseconds) / 1e18
    }
    private static func describe(_ error: Error) -> String {
        if error is AmplifierAPI.APIError { return L10n.errorDescription(error) }
        return L10n.format("Connection error: %@", L10n.errorDescription(error))
    }

    func setDiagnosticsVisible(_ visible: Bool) {
        statusMonitor.visibilityChanged(visible)
        if visible { scheduleStatus() }
    }

    private func scheduleStatus() {
        guard !awaitingControl, controlStreaming == nil, statusRefreshID == nil, lifetime?.isActive == true else { return }
        statusTask?.cancel()
        let deadline = statusMonitor.nextAttempt
        statusTask = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.readStatus()
        }
    }

    func refreshAmplifier() async {
        guard !awaitingControl, controlStreaming == nil, statusRefreshID == nil else { return }
        statusTask?.cancel()
        await readStatus()
    }

    private func readStatus() async {
        guard statusRefreshID == nil, let token = lifetime, token.isActive, let api else { return }
        let current = generation
        let id = UUID()
        let diagnostics = statusMonitor.diagnosticsVisible
        let queries = statusMonitor.queries
        let inputRevision = statusInputRevision
        statusRefreshID = id
        defer {
            if statusRefreshID == id {
                statusRefreshID = nil
                statusTask = nil
                scheduleStatus()
            }
        }
        do {
            let value = try await AmplifierStatusClient(host: api.host, port: policy.statusPort, metrics: metrics).read(queries: queries)
            try checkCurrent(current, token)
            guard inputRevision == statusInputRevision else { statusMonitor.wake(); return }
            if let old = amplifierStatus?.inputID, let new = value.inputID, old != new {
                metrics.traffic("source-change")
            }
            amplifierStatus = statusMonitor.succeeded(value)
            if diagnostics != statusMonitor.diagnosticsVisible && statusMonitor.diagnosticsVisible { statusMonitor.wake() }
            if let stoppedRadio, let inputID = value.inputID, .tcp(inputID) != stoppedRadio.input { self.stoppedRadio = nil }
            amplifierFeedback = nil
            lastAmplifierAt = Date()
        } catch {
            if isCurrent(current, token) && !Task.isCancelled && inputRevision == statusInputRevision {
                amplifierStatus = nil
                statusMonitor.failed()
                amplifierFeedback = LocalizedMessage { Self.describe(error) }
            }
        }
    }

    private func command(fenceConnection: Bool = false, _ operation: (AmplifierAPI, Int, ObservationLifetime) async throws -> Void) async -> Bool {
        guard !sending, connected, let api, let token = lifetime, token.isActive else { return false }
        let current = generation
        let id = UUID()
        sendingID = id
        dismissedSuccessCommandID = nil
        commandEpoch = connectionEpoch
        sending = true
        commandRevision += 1
        idlePoll?.cancel()
        timing.freeze(at: .now)
        commandFeedback = nil
        defer {
            if sendingID == id {
                sendingID = nil
                awaitingPresetSwitch = false
                dismissedSuccessCommandID = nil
                sending = false
            }
        }
        do {
            try checkCurrent(current, token)
            try await operation(api, current, token)
            if fenceConnection { try checkCommand(current, token) }
            return isCurrent(current, token) && !Task.isCancelled
        } catch {
            if isCurrent(current, token) && !Task.isCancelled && (!fenceConnection || (connected && commandEpoch == connectionEpoch && !(error is CancellationError))) {
                commandFeedback = LocalizedMessage { Self.describe(error) }
            }
            return false
        }
    }

    enum PresetResult {
        case confirmed, acceptedUnconfirmed, notConfirmed
    }

    // No automatic retry of a write. A lost response has an unknown outcome.
    @discardableResult
    private func writeAndConfirm(api: AmplifierAPI, current: Int, token: ObservationLifetime,
                                 fenceConnection: Bool = false, readback: CommandCoordinator.Readback = .playback,
                                 mode: PlayMode? = nil, write: () async throws -> Void,
                                 effect: (PlaybackSnapshot, PlaybackSnapshot?) -> Bool) async throws -> PresetResult {
        do { try await write() }
        catch {
            if fenceConnection { try checkCommand(current, token) }
            else { try checkCurrent(current, token) }
            commandFeedback = LocalizedMessage { L10n.format("Request acceptance not confirmed: %@. Check the status before retrying.", Self.describe(error)) }
            return .notConfirmed
        }
        var previous: PlaybackSnapshot?
        do {
            let coordinator = CommandCoordinator(api: api)
            let confirmed = try await coordinator.confirm(attempts: policy.confirmationAttempts,
                                                          interval: policy.confirmationInterval) {
                if let mode {
                    let value = try await api.readPlayMode()
                    try self.checkCommand(current, token)
                    self.playMode = value
                    return value == mode
                }
                var snapshot = try await coordinator.read(readback)
                try self.checkCommand(current, token)
                snapshot.playMode = self.playMode
                self.apply(snapshot)
                let matched = effect(snapshot, previous)
                previous = snapshot
                return matched
            }
            if confirmed {
                // Position confirmation already bracketed the sample with fresh player data.
                if mode == nil && readback == .position {
                    let refreshedMode = try? await api.readPlayMode()
                    try checkCommand(current, token)
                    playMode = refreshedMode
                } else if mode == nil {
                    let refreshed = try? await api.snapshot()
                    try checkCommand(current, token)
                    if let refreshed { apply(refreshed) }
                }
                if sendingID != dismissedSuccessCommandID {
                    commandFeedback = LocalizedMessage { L10n.text("Playback change confirmed.") }
                    commandNeedsAttention = false
                    let duration = policy.successFeedbackDuration
                    let sleep = policy.sleepForSuccessFeedback
                    commandFeedbackExpiryTask = Task { [weak self] in
                        do { try await sleep(duration) } catch { return }
                        guard !Task.isCancelled else { return }
                        self?.clearSuccessfulCommandFeedback()
                    }
                }
                return .confirmed
            }
            commandFeedback = LocalizedMessage { L10n.text("Request accepted; playback change not yet confirmed.") }
        } catch {
            if fenceConnection { try checkCommand(current, token) }
            else { try checkCurrent(current, token) }
            commandFeedback = LocalizedMessage { L10n.format("Request accepted; status confirmation failed: %@", Self.describe(error)) }
        }
        return .acceptedUnconfirmed
    }

    private func radioInput(_ api: AmplifierAPI, current: Int, token: ObservationLifetime) async throws -> RadioInput? {
        if controlStreaming != nil { return currentInput }
        statusInputRevision += 1
        let revision = statusInputRevision
        amplifierStatus?.inputID = nil
        amplifierStatus?.inputName = nil
        let status = try await AmplifierStatusClient(host: api.host, port: policy.statusPort, metrics: metrics).read(queries: ["SRCNAME"])
        try checkCommand(current, token)
        guard revision == statusInputRevision else { return nil }
        amplifierStatus?.inputID = status.inputID
        amplifierStatus?.inputName = status.inputName
        return status.inputID.map(RadioInput.tcp)
    }

    func send(_ action: PlaybackAction) async {
        guard isAvailable(action) else { return }
        if let preset = radioPreset, action == .next || action == .previous || action == .resume {
            await sendRadio(action, from: preset)
            return
        }
        _ = await command { api, current, token in
            let readback: CommandCoordinator.Readback = (action == .pause || action == .resume || action == .previous) ? .position : .playback
            var before = try await CommandCoordinator(api: api).read(readback)
            before.playMode = self.playMode
            try self.checkCommand(current, token)
            var radioToStop: (SavedPreset, RadioInput)?
            if action == .stop, before.playback.isRadio,
               let preset = self.presets.first(where: { $0.isRadio && $0.matchesSource(in: before.playback) }) {
                let fresh = try await api.preset(at: preset.id)
                try self.checkCommand(current, token)
                guard fresh?.path == preset.path, let input = try await self.radioInput(api, current: current, token: token) else {
                    self.commandFeedback = LocalizedMessage { L10n.text("Preset or input changed. Refresh the status.") }
                    return
                }
                let latest = try await api.playback()
                try self.checkCommand(current, token)
                guard latest.state == "playing", preset.matchesSource(in: latest), self.currentInput == input else {
                    self.commandFeedback = LocalizedMessage { L10n.text("Playback source changed.") }
                    return
                }
                radioToStop = (preset, input)
            }
            var available = action.isAvailable(in: before.playback)
            if action == .resume, self.confirmedPausedTrack == before.playback.playId,
               let held = self.pausedPosition, let position = before.position, abs(held - position) <= 100,
               before.playback.controls?.pause == true, !before.playback.isRadio { available = true }
            guard available else {
                self.apply(before)
                self.commandFeedback = LocalizedMessage { L10n.text("State or control availability changed.") }
                return
            }
            try self.checkCommand(current, token)
            var stationary: PlaybackSnapshot?
            if action == .resume { self.confirmedPausedTrack = nil; self.pausedPosition = nil }
            try await self.writeAndConfirm(api: api, current: current, token: token, readback: readback, write: { try await api.send(action) }) { snapshot, previous in
                switch action {
                case .pause:
                    if snapshot.playback.state == "paused" || snapshot.playback.state == "stopped" { return true }
                    if let position = snapshot.position, snapshot.playback.playId == before.playback.playId {
                        if let candidate = stationary, candidate.position == position,
                           self.elapsed(candidate.receivedAt, snapshot.receivedAt) >= 1.5 {
                            self.confirmedPausedTrack = snapshot.playback.playId
                            self.pausedPosition = position
                            return true
                        }
                        if stationary?.position != position { stationary = snapshot }
                    } else { stationary = nil }
                    return false
                case .resume:
                    return snapshot.playback.playId == before.playback.playId && snapshot.playback.state == "playing"
                        && (snapshot.position ?? 0) > (before.position ?? .greatestFiniteMagnitude)
                case .stop:
                    guard snapshot.playback.state == "stopped" else { return false }
                    if let (preset, input) = radioToStop, self.currentInput == input, let playID = snapshot.playback.playId {
                        self.stoppedRadio = StoppedRadio(preset: preset, input: input, playID: playID)
                    }
                    return true
                case .next: return snapshot.playback.playId != nil && snapshot.playback.playId != before.playback.playId
                case .previous:
                    return (snapshot.playback.playId != nil && snapshot.playback.playId != before.playback.playId)
                        || ((snapshot.position ?? .greatestFiniteMagnitude) + 1000 < (before.position ?? 0))
                }
            }
        }
    }

    func playPause() async { await send(primaryAction) }

    private func sendRadio(_ action: PlaybackAction, from selected: SavedPreset) async {
        let expectedStop = stoppedRadio
        _ = await command { api, current, token in
            let values = try await api.presets()
            var fresh = try await CommandCoordinator(api: api).read(.playback)
            fresh.playMode = self.playMode
            try self.checkCommand(current, token)
            guard let input = try await self.radioInput(api, current: current, token: token) else {
                self.commandFeedback = LocalizedMessage { L10n.text("Preset or input changed. Refresh the status.") }
                return
            }
            let source: SavedPreset?
            if let expectedStop {
                guard fresh.playback.state == "stopped", fresh.playback.playId == expectedStop.playID,
                      input == expectedStop.input else {
                    self.stoppedRadio = nil
                    self.apply(fresh)
                    self.commandFeedback = LocalizedMessage { L10n.text("Playback source changed.") }
                    return
                }
                source = values.first { $0.id == selected.id && $0.path == selected.path }
            } else {
                source = values.first { $0.id == selected.id && $0.path == selected.path
                    && fresh.playback.isRadio && $0.matchesSource(in: fresh.playback) }
            }
            guard let source else {
                self.stoppedRadio = nil
                self.apply(fresh)
                self.commandFeedback = LocalizedMessage { L10n.text("Preset or source changed. Select the station again.") }
                return
            }
            let target = action == .resume ? source : SavedPreset.adjacent(to: source, action: action, in: values)
            guard let target else { self.commandFeedback = LocalizedMessage { L10n.text("No other saved station.") }; return }
            // Revalidate both source and destination after awaited preset/TCP reads.
            let destination = try await api.preset(at: target.id)
            let latest = try await api.playback()
            try self.checkCommand(current, token)
            let sameSource = expectedStop.map { latest.state == "stopped" && latest.playId == $0.playID }
                ?? (latest.isRadio && source.matchesSource(in: latest))
            guard sameSource, destination?.path == target.path, self.currentInput == input else {
                self.commandFeedback = LocalizedMessage { L10n.text("Preset or source changed. Select the station again.") }
                return
            }
            try await self.writeAndConfirm(api: api, current: current, token: token,
                                          write: { try await api.playPreset(target.id) }) { snapshot, _ in
                snapshot.playback.state == "playing" && target.matchesSource(in: snapshot.playback)
            }
        }
    }

    func seek(to target: SeekTarget, playID: Playback.PlayID) async {
        guard playback?.canSeek == true, playback?.playId == playID, !positionIsStale(at: .now) else { return }
        _ = await command { api, current, token in
            var before = try await CommandCoordinator(api: api).read(.position)
            before.playMode = self.playMode
            try self.checkCommand(current, token)
            guard before.playback.canSeek, before.playback.playId == playID, let duration = before.playback.duration,
                  before.positionCoherent, let baseline = before.position else {
                self.commandFeedback = LocalizedMessage { L10n.text("Track or seeking availability changed.") }
                self.apply(before)
                return
            }
            guard let destination = target.position(from: baseline, duration: duration) else {
                self.apply(before)
                return
            }
            let position = Double(Int64(destination))
            var invalidated = false
            try await self.writeAndConfirm(api: api, current: current, token: token, readback: .position,
                                          write: { try await api.seek(to: position) }) { snapshot, _ in
                if !snapshot.positionCoherent || snapshot.playback.playId != playID
                    || snapshot.playback.state != before.playback.state { invalidated = true }
                guard !invalidated, let actual = snapshot.position, abs(actual - position) <= 3500 else { return false }
                let delta = actual - baseline
                if before.playback.state == "paused" {
                    return position < baseline ? delta < 0 : delta > 0
                }
                guard before.playback.state == "playing", let started = before.positionReadStartedAt else { return false }
                // One reported position step can span over a second even without a seek.
                let uncertainty = 1500.0
                let naturalAdvance = max(0, self.elapsed(started, snapshot.receivedAt)) * 1000
                return position < baseline ? delta < -uncertainty : delta > naturalAdvance + uncertainty
            }
        }
    }

    func changePlayMode(_ mode: PlayMode) async {
        _ = await command { api, current, token in
            let fresh = try await api.playback()
            let oldMode = try await api.readPlayMode()
            try self.checkCommand(current, token)
            guard mode.isAvailable(in: fresh) else {
                self.commandFeedback = LocalizedMessage { L10n.text("The source does not support the selected mode.") }
                return
            }
            if oldMode == mode { self.playMode = mode; return }
            try await self.writeAndConfirm(api: api, current: current, token: token, mode: mode,
                                          write: { try await api.setPlayMode(mode) }) { _, _ in false }
        }
    }

    private func presetRepository(for api: AmplifierAPI) -> PresetRepository {
        if presetRepositoryGeneration != generation || presetRepositoryEpoch != connectionEpoch || presetRepository == nil {
            presetRepository = PresetRepository(api: api)
            presetRepositoryGeneration = generation
            presetRepositoryEpoch = connectionEpoch
        }
        return presetRepository!
    }

    func refreshVisiblePresets() async {
        guard presetPanelVisible, presetSubscriptionActive, !sending, presetRefreshTask == nil else { return }
        await loadPresets(silent: true)
    }

    func loadPresets(refresh: Bool = true, silent: Bool = false) async {
        guard !loadingPresets, connected, let api, let token = lifetime, token.isActive else { return }
        let current = generation
        let epoch = connectionEpoch
        let repository = presetRepository(for: api)
        let id = UUID()
        presetLoadID = id
        if !silent {
            loadingPresets = true
            presetFeedback = nil
        }
        defer {
            if presetLoadID == id {
                presetLoadID = nil
                if !silent { loadingPresets = false }
            }
        }
        do {
            let snapshot = try await repository.load(refresh: refresh)
            try checkCurrent(current, token)
            guard presetLoadID == id, connected, epoch == connectionEpoch, snapshot.revision == repository.revision,
                  !silent || (presetPanelVisible && presetSubscriptionActive && !sending) else { return }
            if loadedPresets != snapshot.values { loadedPresets = snapshot.values }
            if presetFeedback != nil { presetFeedback = nil }
        } catch {
            if presetLoadID == id, isCurrent(current, token), !Task.isCancelled, connected, epoch == connectionEpoch,
               !silent || (presetPanelVisible && presetSubscriptionActive && !sending) {
                presetFeedback = LocalizedMessage { Self.describe(error) }
            }
        }
    }

    private func stopPresetRefresh() {
        presetRefreshTask?.cancel()
        presetRefreshTask = nil
        presetSubscriptionActive = false
    }

    // Slow or failing slot reads must not stall the shared player poll. Each
    // invalidation is recorded immediately; one reader drains all dirty slots.
    private func refreshSubscribedPresets(_ indices: Set<Int>, api: AmplifierAPI, token: ObservationLifetime) {
        let repository = presetRepository(for: api)
        repository.invalidate(indices)
        guard presetRefreshTask == nil else { return }
        let current = generation
        let epoch = connectionEpoch
        presetRefreshTask = Task {
            var backoff = RetryBackoff(base: policy.reconnectDelay)
            while isCurrent(current, token) && !Task.isCancelled && epoch == connectionEpoch {
                do {
                    let snapshot = try await repository.snapshot()
                    try checkCurrent(current, token)
                    guard connected && epoch == connectionEpoch else { return }
                    guard snapshot.revision == repository.revision else { continue }
                    loadedPresets = snapshot.values
                    presetFeedback = nil
                    presetRefreshTask = nil
                    return
                } catch {
                    guard isCurrent(current, token), !Task.isCancelled, epoch == connectionEpoch else { return }
                    presetFeedback = LocalizedMessage { Self.describe(error) }
                    do { try await Task.sleep(for: .seconds(backoff.next())) } catch { return }
                }
            }
        }
    }

    func playPreset(_ preset: SavedPreset) async -> PresetResult {
        presetFeedback = nil
        var result: PresetResult = .notConfirmed
        let completed = await command(fenceConnection: true) { api, current, token in
            let fresh = try await api.preset(at: preset.id)
            try self.checkCommand(current, token)
            guard let fresh, fresh.path == preset.path else {
                await self.loadPresets()
                try self.checkCommand(current, token)
                self.commandFeedback = LocalizedMessage { L10n.text("Preset changed or was removed. Refresh the list and select again.") }
                return
            }
            result = try await self.writeAndConfirm(api: api, current: current, token: token, fenceConnection: true, write: {
                try self.checkCommand(current, token)
                self.awaitingPresetSwitch = true
                try await api.playPreset(fresh.id)
            }) { snapshot, _ in
                snapshot.playback.state == "playing" && fresh.matchesSource(in: snapshot.playback)
            }
        }
        return completed ? result : .notConfirmed
    }

    func artworkURL(host: String) -> URL? {
        guard host == observingHost,
              let icon = (connected ? playback : lastKnownPlayback)?.icon else { return nil }
        return ArtworkAddress.resolved(icon, host: host)
    }
}
