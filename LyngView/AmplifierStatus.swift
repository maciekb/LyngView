import Foundation
import Network

struct AmplifierStatus {
    var model: String?
    var firmware: String?
    var volumeDB: Double?
    var muted: Bool?
    var inputID: Int?
    var inputName: String?
    var audioInputFormat: String?
    var audioSampleRate: String?
    var roomPerfect: String?
    var voicing: String?

    var hasListeningStatus: Bool {
        volumeDB != nil && inputName != nil && muted != nil
    }

    var compatibility: String {
        guard let model, let firmware else { return L10n.text("Model or firmware unavailable") }
        return model == "TDAI-2210" && firmware == "1.1.8"
            ? L10n.text("Verified profile: TDAI-2210 / 1.1.8")
            : L10n.text("Different model or firmware — compatibility unverified")
    }
}

struct AmplifierStatusParser {
    private var buffer = Data()
    private(set) var status = AmplifierStatus()
    private(set) var received = Set<String>()
    static let expected: Set<String> = ["DEVICE", "SWVER", "VOL", "MUTE", "SRCNAME", "AUDIOSTATUS", "RPNAME", "VOINAME"]

    mutating func append(_ bytes: Data) throws {
        buffer.append(bytes)
        guard buffer.count <= 65536 else { throw StatusError.invalidResponse }
        // The target sends CRLF; accept either delimiter and fragmented UTF-8 frames.
        while let boundary = buffer.firstIndex(where: { $0 == 13 || $0 == 10 }) {
            let frame = Data(buffer[..<boundary])
            buffer.removeSubrange(...boundary)
            guard !frame.isEmpty, let line = String(data: frame, encoding: .utf8) else { continue }
            parse(line)
        }
    }

    private mutating func parse(_ line: String) {
        guard line.hasPrefix("!"), line.hasSuffix(")"), let open = line.firstIndex(of: "(") else { return }
        let key = String(line[line.index(after: line.startIndex)..<open])
        let value = String(line[line.index(after: open)..<line.index(before: line.endIndex)])
        switch key {
        case "DEVICE": status.model = value
        case "SWVER": status.firmware = value
        case "VOL":
            guard let number = Double(value), number.isFinite else { return }
            status.volumeDB = number / 10
        case "MUTE":
            guard ["ON", "OFF"].contains(value) else { return }
            status.muted = value == "ON"
        case "SRCNAME", "RPNAME", "VOINAME":
            let parts = value.split(separator: ",", maxSplits: 1).map(String.init)
            guard parts.count == 2, let index = Int(parts[0]),
                  let text = quoted(parts[1]) else { return }
            if key == "SRCNAME" { status.inputID = index; status.inputName = text }
            if key == "RPNAME" { status.roomPerfect = text }
            if key == "VOINAME" { status.voicing = text }
        case "AUDIOSTATUS":
            guard let text = quoted(value) else { return }
            // Only TCP combines the two fields. A second comma may be a decimal mark.
            let parts = text.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
            status.audioInputFormat = String(parts[0])
            status.audioSampleRate = parts.count == 2 ? String(parts[1]) : nil
        default: return
        }
        received.insert(key)
    }

    private func quoted(_ value: String) -> String? {
        guard value.hasPrefix("\""), value.hasSuffix("\"") else { return nil }
        return (try? JSONDecoder().decode(String.self, from: Data(value.utf8))) ?? String(value.dropFirst().dropLast())
    }

    enum StatusError: LocalizedError {
        case timeout, invalidResponse
        var errorDescription: String? {
            switch self {
            case .timeout: return L10n.text("TCP 84 read timed out.")
            case .invalidResponse: return L10n.text("Unexpected TCP 84 status response.")
            }
        }
    }
}
struct AmplifierStatusMonitor {
    private var model: String?
    private var firmware: String?
    private var backoff = RetryBackoff(base: 5)
    private(set) var nextAttempt = ContinuousClock.now
    var diagnosticsVisible = false

    var queries: [String] {
        var result = diagnosticsVisible
            ? ["VOL", "MUTE", "SRCNAME", "AUDIOSTATUS", "RPNAME", "VOINAME"]
            : ["SRCNAME"]
        if model == nil { result.insert("DEVICE", at: 0) }
        if firmware == nil { result.insert("SWVER", at: 0) }
        return result
    }

    mutating func succeeded(_ status: AmplifierStatus) -> AmplifierStatus {
        model = status.model ?? model
        firmware = status.firmware ?? firmware
        var result = status
        result.model = model
        result.firmware = firmware
        if status.inputID == nil {
            failed()
        } else {
            backoff.reset()
            nextAttempt = ContinuousClock.now.advanced(by: .seconds(diagnosticsVisible ? 5 : 30))
        }
        return result
    }

    mutating func failed() {
        nextAttempt = ContinuousClock.now.advanced(by: .seconds(backoff.next()))
    }
    mutating func wake() { nextAttempt = .now }


    mutating func visibilityChanged(_ visible: Bool) {
        guard diagnosticsVisible != visible else { return }
        diagnosticsVisible = visible
        if visible { nextAttempt = .now }
    }
}


struct AmplifierStatusClient {
    let host: String
    var port: UInt16 = 84
    var metrics: NetworkMetrics?
    func read(queries: [String] = ["DEVICE", "SWVER", "VOL", "MUTE", "SRCNAME", "AUDIOSTATUS", "RPNAME", "VOINAME"]) async throws -> AmplifierStatus {
        guard !queries.isEmpty, Set(queries).isSubset(of: AmplifierStatusParser.expected) else {
            throw AmplifierStatusParser.StatusError.invalidResponse
        }
        let start = ContinuousClock.now
        let request = StatusRequest(host: host, port: port, queries: queries, metrics: metrics)
        do {
            let value = try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await withCheckedThrowingContinuation { request.start($0) }
            } onCancel: { request.cancel() }
            metrics?.finish(start: start, failed: false)
            return value
        } catch {
            metrics?.finish(start: start, failed: true)
            throw error
        }
    }
}

// All mutable request state lives on one serial queue, including cancellation and timeout.
private final class StatusRequest: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.lyngview.status")
    private let host: String
    private let port: UInt16
    private let queries: [String]
    private let expected: Set<String>
    private let metrics: NetworkMetrics?
    private var connection: NWConnection?
    private var continuation: CheckedContinuation<AmplifierStatus, Error>?
    private var parser = AmplifierStatusParser()
    private var finished = false
    private var deadline: DispatchWorkItem?

    init(host: String, port: UInt16, queries: [String], metrics: NetworkMetrics?) {
        self.host = host
        self.port = port
        self.queries = queries
        self.expected = Set(queries)
        self.metrics = metrics
    }

    func start(_ continuation: CheckedContinuation<AmplifierStatus, Error>) {
        queue.async { [self] in
            if self.finished { continuation.resume(throwing: CancellationError()); return }
            self.continuation = continuation
            guard let port = NWEndpoint.Port(rawValue: self.port) else {
                self.finish(.failure(AmplifierStatusParser.StatusError.invalidResponse)); return
            }
            let connection = NWConnection(host: NWEndpoint.Host(self.host), port: port, using: .tcp)
            self.connection = connection
            connection.stateUpdateHandler = { [weak self] state in
                guard let self, !self.finished else { return }
                switch state {
                case .ready:
                    // Read-only whitelist. This client has no interface for arbitrary commands.
                    let queries = self.queries.map { "!\($0)?\r" }.joined()
                    self.metrics?.recordTCP(self.queries.count)
                    connection.send(content: Data(queries.utf8), completion: .contentProcessed { [weak self] error in
                        guard let self else { return }
                        if let error { self.finish(.failure(error)) } else { self.receive() }
                    })
                case .failed(let error): self.finish(.failure(error))
                default: break
                }
            }
            let deadline = DispatchWorkItem { [weak self] in
                guard let self else { return }
                if !self.parser.received.intersection(self.expected).isEmpty {
                    self.finish(.success(self.parser.status))
                } else { self.finish(.failure(AmplifierStatusParser.StatusError.timeout)) }
            }
            self.deadline = deadline
            self.queue.asyncAfter(deadline: .now() + 3, execute: deadline)
            connection.start(queue: self.queue)
        }
    }

    func cancel() { queue.async { self.finish(.failure(CancellationError())) } }

    private func receive() {
        guard !finished, let connection else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, complete, error in
            guard let self, !self.finished else { return }
            do {
                if let data { try self.parser.append(data) }
                if self.parser.received.isSuperset(of: self.expected) {
                    self.finish(.success(self.parser.status))
                } else if let error { self.finish(.failure(error)) }
                else if complete {
                    if !self.parser.received.intersection(self.expected).isEmpty { self.finish(.success(self.parser.status)) }
                    else { self.finish(.failure(AmplifierStatusParser.StatusError.invalidResponse)) }
                } else { self.receive() }
            } catch { self.finish(.failure(error)) }
        }
    }

    private func finish(_ result: Result<AmplifierStatus, Error>) {
        guard !finished else { return }
        finished = true
        deadline?.cancel()
        deadline = nil
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        continuation?.resume(with: result)
        continuation = nil
    }
}
