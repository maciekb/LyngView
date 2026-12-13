import Foundation

// The panel and the shared event queue read through one connection-scoped cache.
@MainActor
final class PresetRepository {
    struct Snapshot {
        let values: [SavedPreset]
        let revision: Int
    }

    private let api: AmplifierAPI
    private var values: [SavedPreset] = []
    private var dirty = Set(AmplifierAPI.presetPaths.indices)
    private struct Batch {
        let id: UUID
        let task: Task<Void, Error>
        var waiters: Set<UUID>
    }
    private var fullRead: Batch?
    private(set) var revision = 0

    init(api: AmplifierAPI) { self.api = api }

    func invalidate(_ indices: Set<Int>) {
        dirty.formUnion(indices)
        revision += 1
    }

    private func readChanges() async throws {
        while !dirty.isEmpty {
            let version = revision
            if dirty.count == 1, let index = dirty.first {
                let preset = try await api.preset(at: index)
                try Task.checkCancellation()
                guard version == revision else { continue }
                values.removeAll { $0.id == index }
                if let preset {
                    values.insert(preset, at: values.firstIndex { $0.id > index } ?? values.endIndex)
                }
            } else {
                let page = try await api.presets()
                try Task.checkCancellation()
                guard version == revision else { continue }
                values = page
            }
            dirty.removeAll(keepingCapacity: true)
        }
    }

    func snapshot() async throws -> Snapshot {
        try await load(refresh: false)
    }

    private func release(_ waiter: UUID, batch id: UUID, cancelled: Bool) {
        guard var batch = fullRead, batch.id == id, batch.waiters.remove(waiter) != nil else { return }
        if batch.waiters.isEmpty {
            fullRead = nil
            if cancelled {
                batch.task.cancel()
                invalidate(Set(AmplifierAPI.presetPaths.indices))
            }
        } else {
            fullRead = batch
        }
    }

    func load(refresh: Bool) async throws -> Snapshot {
        try Task.checkCancellation()
        if refresh { invalidate(Set(AmplifierAPI.presetPaths.indices)) }
        while !dirty.isEmpty {
            try await waitForRead()
        }
        return Snapshot(values: values, revision: revision)
    }

    private func waitForRead() async throws {
        if fullRead == nil {
            let task = Task { try await self.readChanges() }
            fullRead = Batch(id: UUID(), task: task, waiters: [])
        }
        let waiter = UUID()
        fullRead!.waiters.insert(waiter)
        let batch = fullRead!
        try await withTaskCancellationHandler {
            defer { release(waiter, batch: batch.id, cancelled: false) }
            try await batch.task.value
            if fullRead?.id == batch.id { fullRead = nil }
            try Task.checkCancellation()
        } onCancel: {
            Task { @MainActor in self.release(waiter, batch: batch.id, cancelled: true) }
        }
    }
}
