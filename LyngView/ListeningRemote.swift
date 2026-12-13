import Foundation

/// Listening surface focus and Seek draft decisions. SwiftUI applies the requested focus.
struct ListeningRemote {
    enum Focus: Hashable {
        case connection, configureConnection, presets, more, settings, seek, previous, primary, next, quietReceiver

        var canEnterProgress: Bool {
            switch self {
            case .presets, .more, .settings, .previous, .primary, .next: return true
            default: return false
            }
        }
    }

    enum Direction { case up, down, left, right }
    enum Input {
        case move(Direction, enteredProgress: Bool = false)
        case select, playPause, back, reveal
    }
    enum Decision: Equatable {
        case focus(Focus), activate, seek(SeekDraft), playPause(restoring: Focus?), navigateBack, none
    }

    struct SeekDraft: Equatable {
        let playID: Playback.PlayID
        let target: SeekTarget
    }

    struct Progress {
        let playID: Playback.PlayID
        let position: Double
        let duration: Double
        var playing = false
        var stale = false
    }

    struct Controls {
        let connected: Bool
        var sending = false
        var primary = false
        var previous = false
        var next = false
        var progress: Progress?

        var header: Focus { connected && !sending ? .presets : .more }
        var preferred: Focus {
            guard connected else { return .connection }
            return primary ? .primary : header
        }
        var transport: Focus {
            if !connected { return .connection }
            if primary { return .primary }
            if previous { return .previous }
            if next { return .next }
            return header
        }

        func contains(_ focus: Focus) -> Bool {
            switch focus {
            case .connection, .configureConnection: return !connected
            case .more, .settings: return true
            case .presets: return connected && !sending
            case .seek: return progress != nil
            case .previous: return previous
            case .primary: return primary
            case .next: return next
            case .quietReceiver: return false
            }
        }
    }

    static func canQuiet(active: Bool, connected: Bool, playing: Bool, externalInput: Bool = false, blocked: Bool) -> Bool {
        active && connected && (playing || externalInput) && !blocked
    }

    private static let quietDelay: TimeInterval = 8
    private(set) var isQuiet = false
    private(set) var draft: SeekDraft?
    private var previousFocus: Focus = .primary
    private var eligible = false
    private var inactivityStarted: TimeInterval = 0

    var inactivityDeadline: TimeInterval? {
        eligible && !isQuiet ? inactivityStarted + Self.quietDelay : nil
    }

    mutating func update(eligible: Bool, now: TimeInterval) {
        if self.eligible != eligible {
            self.eligible = eligible
            inactivityStarted = now
            isQuiet = false
        } else if eligible && !isQuiet && now - inactivityStarted >= Self.quietDelay {
            isQuiet = true
            draft = nil
        }
    }

    mutating func focusChanged(to focus: Focus?, remember: Bool = true) {
        if focus != .seek { draft = nil }
        if remember, !isQuiet, let focus, focus != .quietReceiver { previousFocus = focus }
    }

    mutating func cancelSeek() { draft = nil }

    mutating func receive(_ input: Input, from focus: Focus?, controls: Controls, now: TimeInterval) -> Decision {
        if case .back = input { return .navigateBack }
        inactivityStarted = now
        if isQuiet {
            isQuiet = false
            let target = controls.contains(previousFocus) ? previousFocus : controls.preferred
            if case .playPause = input { return .playPause(restoring: target) }
            return .focus(target)
        }
        switch input {
        case .back, .reveal: return .none
        case .playPause: return .playPause(restoring: nil)
        case .select:
            guard focus == .seek else { return .activate }
            defer { draft = nil }
            guard let draft, let progress = controls.progress, !progress.stale, draft.playID == progress.playID,
                  draft.target.position(from: progress.position, duration: progress.duration) != nil else { return .none }
            return .seek(draft)
        case .move(let direction, let enteredProgress):
            switch (focus, direction) {
            case (.seek, .left), (.seek, .right):
                guard let progress = controls.progress, !progress.stale else { draft = nil; return .none }
                let start = draft?.playID == progress.playID
                    ? draft?.target.position(from: progress.position, duration: progress.duration) : nil
                let step: Double = direction == .left ? -10_000 : 10_000
                let position = min(progress.duration, max(0, (start ?? progress.position) + step))
                let offset = position - progress.position
                let target: SeekTarget = progress.playing ? .relative(offset) : .absolute(position)
                draft = target.position(from: progress.position, duration: progress.duration) == nil
                    ? nil : SeekDraft(playID: progress.playID, target: target)
                return .none
            case (.seek, .up), (.seek, .down):
                // The native focus engine already handled this press. Do not skip the bar.
                guard !enteredProgress else { return .none }
                draft = nil
                return .focus(direction == .up ? controls.header : controls.transport)
            case (.connection, .up), (.configureConnection, .up): return .focus(.more)
            case (.primary, .up), (.previous, .up), (.next, .up):
                return .focus(controls.progress == nil ? controls.header : .seek)
            case (.more, .down), (.presets, .down), (.settings, .down):
                return .focus(controls.progress == nil ? controls.transport : .seek)
            default: return .none
            }
        }
    }
}
