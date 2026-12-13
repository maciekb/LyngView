import Foundation

// Keep a short movement or edition after the final dash when a long title needs shortening.
func fittedTitle(_ label: String, keepEnding: Bool, fits: (String) -> Bool) -> String {
    if fits(label) { return label }
    let words = label.split(whereSeparator: \.isWhitespace)
    var high = words.count
    var suffix = "…"
    if keepEnding, let split = words.lastIndex(where: { $0 == "—" || $0 == "–" }),
       split > 1, split + 1 < words.count {
        let ending = "… " + label[words[split].startIndex...]
        if fits(String(label[..<words[min(split / 2, 6)].endIndex]) + ending) {
            high = split
            suffix = ending
        }
    }
    var low = 0
    while low < high {
        let mid = (low + high) / 2
        let candidate = String(label[..<words[mid].endIndex]) + suffix
        if fits(candidate) { low = mid + 1 } else { high = mid }
    }
    // Repeated editions can otherwise leave “— Remastered in… — Remastered in 2025”.
    if suffix != "…", let dash = words.prefix(low).lastIndex(where: { $0 == "—" || $0 == "–" }),
       dash > 0, suffix.dropFirst(2).hasPrefix(label[words[dash].startIndex..<words[low - 1].endIndex]) {
        low = dash
    }
    // Let native truncation handle a single unbreakable name.
    guard low > 0 else { return label }
    return String(label[..<words[low - 1].endIndex]) + suffix
}

func fittedArtist(_ artist: String, fits: (String) -> Bool) -> String {
    if fits(artist) { return artist }
    var lastComplete: String?
    for index in artist.indices {
        let delimiter = artist[index]
        guard delimiter == "," || delimiter == ";" ||
            (delimiter == "&" && artist[..<index].last?.isWhitespace == true &&
             artist[artist.index(after: index)...].first?.isWhitespace == true) else { continue }
        let name = artist[..<index].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { continue }
        let candidate = name + "…"
        guard fits(candidate) else { break }
        lastComplete = candidate
    }
    return lastComplete ?? fittedTitle(artist, keepEnding: false, fits: fits)
}

enum ConnectionHealth {
    case connected, partial, disconnected

    // The store stays connected on external inputs without an HTTP player queue.
    init(connected: Bool, status: AmplifierStatus?) {
        if connected && status?.hasListeningStatus == true { self = .connected }
        else if connected || status != nil { self = .partial }
        else { self = .disconnected }
    }

    var title: String {
        switch self {
        case .connected: return L10n.text("Connected")
        case .partial: return L10n.text("Partially connected")
        case .disconnected: return L10n.text("Disconnected")
        }
    }
}

/// Consumer-facing identity and artwork decisions shared by the listening layouts.
/// Artwork loading stays in the view; an absent or failed image uses artworkSymbol.
struct ListeningPresentation {
    let isHistorical: Bool
    let title: String
    let missingTrackTitle: Bool
    let artist: String?
    let album: String?
    let displayAlbum: String?
    let isLive: Bool
    let isStopped: Bool
    let artworkSymbol: String
    let serviceName: String?
    let stationName: String?
    let hasLongIdentity: Bool

    let sourceFormatItems: [String]
    let signalSummary: [String]

    var titleLines: Int { title.count > 52 ? 3 : 2 }
    var artistLines: Int { (artist?.count ?? 0) > 60 ? 2 : 1 }
    var albumIsOnlyIdentity: Bool { missingTrackTitle && artist == nil && displayAlbum != nil }
    var secondaryArtist: String? { missingTrackTitle ? nil : artist }
    var secondaryAlbum: String? { albumIsOnlyIdentity ? nil : album }
    var listeningAlbum: String? {
        guard !albumIsOnlyIdentity else { return nil }
        if isHistorical && hasLongIdentity && (titleLines == 3 || artist != nil) { return nil }
        // Reserve the format row even when hidden, so revealing controls cannot move the title.
        let rows = titleLines + (secondaryArtist == nil ? 0 : artistLines) + (sourceFormatItems.isEmpty ? 0 : 1)
        return rows < 6 ? displayAlbum : nil
    }

    // Some sources expose combinations without either intermediate mode.
    static func directModes(for playback: Playback, shuffled: Bool) -> [PlayMode] {
        let plain: [PlayMode] = [.normal, .repeatOne, .repeatAll]
        let mixed: [PlayMode] = [.shuffle, .shuffleRepeatOne, .shuffleRepeatAll]
        if zip(plain, mixed).contains(where: { $0.0.isAvailable(in: playback) && $0.1.isAvailable(in: playback) }) {
            return []
        }
        return (shuffled ? plain : mixed).filter { $0.isAvailable(in: playback) }
    }

    static func inputFormat(_ status: AmplifierStatus, localization: AppLocalization = AppLocalization()) -> String? {
        var format = status.audioInputFormat?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var rate = status.audioSampleRate?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if format.hasPrefix("PCM "), let bits = Int(format.dropFirst(4)), bits > 0 {
            format = "PCM · \(bits) bit"
        }
        if rate.hasSuffix(" kHz"),
           let kHz = Double(rate.dropLast(4).replacingOccurrences(of: ",", with: ".")), kHz.isFinite, kHz > 0 {
            rate = localization.number(kHz) + " kHz"
        }
        if format.isEmpty { return rate.isEmpty ? nil : rate }
        return rate.isEmpty ? format : format + " · " + rate
    }
    let informationSections: [InformationSection]

    struct InformationSection: Identifiable {
        enum Kind: Hashable { case track, source, sourceFormat }
        let id: Kind
        let title: String
        let rows: [InformationRow]
        let emptyMessage: String
    }

    struct InformationRow: Identifiable {
        let key: String
        let label: String
        let value: String
        var id: String { key }
    }

    init(playback: Playback?, connected: Bool, stationTitle: String?, inputName: String?,
         lastKnownPlayback: Playback? = nil, localization: AppLocalization = AppLocalization()) {
        isHistorical = !connected && lastKnownPlayback != nil
        let identity = connected ? playback : lastKnownPlayback
        let hasIdentity = connected || isHistorical
        func nonempty(_ value: String?) -> String? {
            value.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        }
        // A non-radio media title describes the album or playlist, not the current song.
        let hasTrack = nonempty(identity?.trackRoles?.title) != nil
        let reportedTitle = (hasTrack || identity?.isRadio == true ? identity?.title : nil) ?? nonempty(stationTitle)
        artist = hasIdentity ? nonempty(identity?.artist) : nil
        album = hasIdentity ? nonempty(identity?.album) : nil
        missingTrackTitle = reportedTitle == nil && (isHistorical || identity?.state == "playing" || identity?.state == "paused")
        if !hasIdentity {
            title = localization.text("Not connected")
        } else if let reportedTitle {
            title = reportedTitle
        } else if missingTrackTitle, let artist {
            title = artist
        } else if missingTrackTitle, let album {
            title = localization.text("Album") + ": " + album
        } else if !missingTrackTitle, let input = nonempty(inputName) {
            title = input
        } else if isHistorical {
            title = localization.text("No track information reported.")
        } else {
            switch identity?.state {
            case "playing": title = localization.text("Playing")
            case "paused": title = localization.text("Playback paused")
            case "stopped": title = localization.text("Playback stopped")
            case "transitioning": title = localization.text("Changing track")
            default: title = localization.text("State unavailable")
            }
        }
        if !missingTrackTitle, let album, Self.isRepeatedAlbum(album, title: title, artist: artist) {
            displayAlbum = nil
        } else {
            displayAlbum = album
        }
        hasLongIdentity = title.count > 52 || (artist?.count ?? 0) > 60 || (displayAlbum?.count ?? 0) > 70
        switch identity?.serviceID?.lowercased() {
        case "airableradios": serviceName = localization.text("Internet radio")
        case "spotify": serviceName = "Spotify"
        case "tidal": serviceName = "TIDAL"
        case "airplay": serviceName = "AirPlay"
        default: serviceName = nonempty(identity?.serviceID)
        }
        isStopped = connected && playback?.state == "stopped"
        isLive = connected && playback?.state == "playing" && playback?.isRadio == true && playback?.duration == nil
        if identity?.isRadio == true,
           let station = nonempty(identity?.mediaRoles?.title) ?? nonempty(stationTitle) ?? nonempty(identity?.context),
           station.caseInsensitiveCompare(title) != .orderedSame {
            stationName = station
        } else {
            stationName = nil
        }
        artworkSymbol = identity?.isRadio == true ? "dot.radiowaves.left.and.right" : "music.note"
        let resource = connected ? playback?.resource : nil
        let codec = nonempty(resource?.codec)
        // Explicit aliases identify a reported codec, never establish an output path.
        let codecs: [String: (name: String, lossy: Bool)] = [
            "flac": ("FLAC", false), "free lossless audio codec (flac)": ("FLAC", false),
            "alac": ("ALAC", false), "apple lossless audio codec (alac)": ("ALAC", false),
            "pcm": ("PCM", false), "aac": ("AAC", true), "advanced audio coding (aac)": ("AAC", true),
            "mp3": ("MP3", true), "mpeg layer-3 (mp3)": ("MP3", true),
            "mpeg audio layer 3": ("MP3", true), "opus": ("Opus", true), "vorbis": ("Vorbis", true)
        ]
        let known = codec.flatMap { codecs[$0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] }
        func number(_ value: Double?, divisor: Double = 1, unit: String = "") -> String? {
            guard let value, value.isFinite, value > 0 else { return nil }
            return localization.number(value / divisor) + unit
        }
        sourceFormatItems = [known?.name ?? codec,
                             known?.lossy == false ? number(resource?.bitsPerSample, unit: " bit") : nil,
                             number(resource?.sampleFrequency, divisor: 1000, unit: " kHz"),
                             known?.lossy == true ? number(resource?.bitRate, divisor: 1000, unit: " kb/s") : nil].compactMap { $0 }
        let resolution = [known?.lossy == false ? number(resource?.bitsPerSample, unit: " bit") : nil,
                          number(resource?.sampleFrequency, divisor: 1000, unit: " kHz")]
        let channels = resource?.nrAudioChannels == 2 ? "Stereo" : number(resource?.nrAudioChannels).map { localization.text("Channels") + ": " + $0 }
        let stream = [channels, number(resource?.bitRate, divisor: 1000, unit: " kb/s")]
        signalSummary = [known?.name ?? codec, nonempty(resolution.compactMap { $0 }.joined(separator: " · ")),
                         nonempty(stream.compactMap { $0 }.joined(separator: " · "))].compactMap { $0 }
        var trackRows: [InformationRow] = []
        var sourceRows: [InformationRow] = []
        var formatRows: [InformationRow] = []
        func append(_ key: String, _ value: String?, to rows: inout [InformationRow]) {
            if let value = nonempty(value) {
                rows.append(InformationRow(key: key, label: localization.text(key), value: value))
            }
        }
        if hasIdentity {
            if hasTrack {
                append("Title", identity?.title, to: &trackRows)
            }
            append("Artist", artist, to: &trackRows)
            append("Album", album, to: &trackRows)
            append("Source", identity?.context ?? nonempty(stationTitle), to: &sourceRows)
            append("Service", serviceName, to: &sourceRows)
        }
        append("Codec", codec, to: &formatRows)
        append("MIME type", resource?.mimeType, to: &formatRows)
        append("Sample rate", number(resource?.sampleFrequency, divisor: 1000, unit: " kHz"), to: &formatRows)
        append("Reported bit depth", number(resource?.bitsPerSample, unit: " bit"), to: &formatRows)
        append("Channels", number(resource?.nrAudioChannels), to: &formatRows)
        append("Bitrate", number(resource?.bitRate, divisor: 1000, unit: " kb/s"), to: &formatRows)
        informationSections = [
            InformationSection(id: .track, title: localization.text("Track"), rows: trackRows,
                               emptyMessage: localization.text("No track information reported.")),
            InformationSection(id: .source, title: localization.text("Source"), rows: sourceRows,
                               emptyMessage: localization.text("No source information reported.")),
            InformationSection(id: .sourceFormat, title: localization.text("Source format"), rows: formatRows,
                               emptyMessage: localization.text("No source format reported."))
        ]
    }

    // Keep distinct editions and movements. Only collapse a full work / performer credit.
    private static func isRepeatedAlbum(_ album: String, title: String, artist: String?) -> Bool {
        if album.caseInsensitiveCompare(title) == .orderedSame { return true }
        if let artist, album.compare(artist, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame {
            return true
        }
        guard title.count > 52 else { return false }
        if title.localizedCaseInsensitiveContains(album) { return true }
        guard let artist, let separator = album.range(of: " — ") ?? album.range(of: " – ") else { return false }
        let work = album[..<separator.lowerBound]
        let credit = album[separator.upperBound...]
        guard !work.isEmpty, !credit.isEmpty, title.range(of: work, options: .caseInsensitive) != nil else { return false }
        func words(_ text: String) -> String {
            text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
        }
        let performers = words(String(credit))
        return !performers.isEmpty && (" " + words(artist) + " ").contains(" " + performers + " ")
    }
}

/// State belonging to one Preset panel opening, independent of SwiftUI focus.
struct PresetPanelOpening {
    enum Focus: Hashable {
        case preset(Int), refresh, close
    }

    enum Completion: Equatable {
        case stale, dismiss, failed(Focus)
    }

    private(set) var id = UUID()
    private(set) var activationFailed = false

    mutating func open() {
        id = UUID()
        activationFailed = false
    }

    mutating func close() {
        id = UUID()
    }

    mutating func beginActivation() -> UUID {
        activationFailed = false
        return id
    }

    func isCurrent(_ id: UUID, presented: Bool) -> Bool {
        presented && self.id == id
    }

    mutating func completeActivation(_ id: UUID, presented: Bool, confirmed: Bool,
                                     connected: Bool, firstID: Int?) -> Completion {
        guard isCurrent(id, presented: presented) else { return .stale }
        guard !confirmed else { return .dismiss }
        activationFailed = true
        return .failed(Self.fallback(connected: connected, firstID: firstID))
    }

    static func fallback(connected: Bool, firstID: Int?) -> Focus {
        guard connected else { return .close }
        return firstID.map(Focus.preset) ?? .refresh
    }

    // Called only for overflow. Keep the distinguishing word and shorten the tail at a word boundary.
    static func compactTitle(for preset: SavedPreset, among presets: [SavedPreset],
                             fits: (String) -> Bool) -> String {
        fittedTitle(distinguishingTitle(for: preset, among: presets), keepEnding: false, fits: fits)
    }

    private static func distinguishingTitle(for preset: SavedPreset, among presets: [SavedPreset]) -> String {
        let title = preset.title
        guard !title.dropFirst(32).isEmpty else { return title }
        var shared = 0
        for other in presets where other.id != preset.id && other.title != title {
            shared = max(shared, title.commonPrefix(with: other.title).count)
        }
        guard shared > 32 else { return title }
        let prefix = title.prefix(shared)
        let context = prefix.suffix(16)
        let start = context.lastIndex(where: \.isWhitespace).map { title.index(after: $0) } ?? context.startIndex
        guard start < title.endIndex else { return title }
        let leading = title.prefix(16)
        let head = leading.lastIndex(where: \.isWhitespace) ?? leading.endIndex
        let name = title[..<head].trimmingCharacters(in: .whitespaces.union(.punctuationCharacters))
        return "\(name) · \(title[start...])"
    }

    // Columns are positions in the filtered grid, not the original amplifier slot numbers.
    static func down(from index: Int, in presets: [SavedPreset]) -> Focus {
        if index + 2 < presets.count { return .preset(presets[index + 2].id) }
        return index.isMultiple(of: 2) ? .refresh : .close
    }

    static func focusAfterPresetsChange(_ focus: Focus?, connected: Bool, presetIDs: [Int]) -> Focus? {
        guard case let .preset(id) = focus else { return focus }
        guard connected else { return .close }
        guard !presetIDs.contains(id) else { return focus }
        let nearest = presetIDs.min { abs($0 - id) < abs($1 - id) }
        return nearest.map(Focus.preset) ?? .refresh
    }

    static func focusAfterConnectionChange(_ focus: Focus?, connected: Bool) -> Focus? {
        connected ? focus : .close
    }
}
