import Foundation

@MainActor
struct CommandCoordinator {
    enum Readback {
        case playback, position
    }

    let api: AmplifierAPI

    func read(_ kind: Readback) async throws -> PlaybackSnapshot {
        switch kind {
        case .playback:
            return PlaybackSnapshot(playback: try await api.playback(), position: nil, receivedAt: .now)
        case .position:
            return try await api.snapshot(includeMode: false)
        }
    }

    func confirm(attempts: Int, interval: Double, read: () async throws -> Bool) async throws -> Bool {
        for attempt in 0..<attempts {
            if attempt > 0 { try await Task.sleep(for: .seconds(interval)) }
            if try await read() { return true }
        }
        return false
    }
}
