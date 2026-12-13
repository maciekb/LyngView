import Foundation

struct RetryBackoff {
    let base: Double
    private var failures = 0

    init(base: Double) { self.base = base }
    mutating func reset() { failures = 0 }
    mutating func next() -> Double {
        defer { failures = min(failures + 1, 4) }
        return min(30, base * [1, 2, 4, 7.5, 15][failures] * Double.random(in: 0.9...1.1))
    }
}

struct PollGuard {
    private var rapid = 0

    mutating func throttle(empty: Bool, since start: ContinuousClock.Instant) async throws {
        let elapsed = start.duration(to: .now)
        guard empty, elapsed < .milliseconds(500) else { rapid = 0; return }
        rapid = min(rapid + 1, 5)
        if rapid >= 2 {
            try await Task.sleep(until: start.advanced(by: .milliseconds(250 << (rapid - 2))), clock: .continuous)
        }
    }
}

// A server redirect must never turn a read or a write into a second command.
final class AmplifierRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

final class NetworkMetrics: @unchecked Sendable {
    struct Summary {
        let http, tcp, queues, reconnects, errors: Int
        let mean, p95: Int?
    }
    private struct Bucket {
        var second = -1
        var http = 0
        var tcp = 0
        var errors = 0
        var durations: [Int] = []
    }
    private let lock = NSLock()
    private let origin = ContinuousClock.now
    private var second: Int { Int(origin.duration(to: .now).components.seconds) }
    private var buckets = Array(repeating: Bucket(), count: 60)
    private var queues = 0
    private var reconnects = 0
    private static let environment = ProcessInfo.processInfo.environment
    private static let traceLock = NSLock()
    private static let trafficFile: FileHandle? = {
        #if DEBUG && targetEnvironment(simulator)
        guard let path = ProcessInfo.processInfo.environment["LYNGVIEW_TRAFFIC_FILE"],
              FileManager.default.createFile(atPath: path, contents: nil) else { return nil }
        guard let file = FileHandle(forWritingAtPath: path) else { return nil }
        file.write(Data("\(ProcessInfo.processInfo.systemUptime)\tstart\n".utf8))
        return file
        #else
        return nil
        #endif
    }()

    func traffic(_ kind: String) {
        guard let trafficFile = Self.trafficFile else { return }
        Self.traceLock.withLock {
            let record = "\(ProcessInfo.processInfo.systemUptime)\t\(kind)\n"
            trafficFile.write(Data(record.utf8))
        }
    }

    static var measurementHost: String? {
        #if DEBUG && targetEnvironment(simulator)
        guard environment["LYNGVIEW_TRAFFIC_MODE"] != nil, trafficFile != nil else { return nil }
        return environment["LYNGVIEW_TRAFFIC_HOST"]
        #else
        return nil
        #endif
    }

    static func permits(host: String, endpoint: String, items: [URLQueryItem]) -> Bool {
        #if (DEBUG && targetEnvironment(simulator)) || TRAFFIC_TESTS
        guard let mode = environment["LYNGVIEW_TRAFFIC_MODE"] else { return true }
        guard mode == "fixture" || mode == "live-readonly" || mode == "live-control" else { return false }
        guard environment["LYNGVIEW_TRAFFIC_HOST"] == host,
              mode != "fixture" || host == "127.0.0.1" else { return false }
        if endpoint == "getData" || endpoint == "event/modifyQueue" || endpoint == "event/pollQueue" { return true }
        if endpoint == "getRows" { return items.first(where: { $0.name == "path" })?.value == "presets:/data" }
        guard endpoint == "setData", mode == "live-control",
              items.first(where: { $0.name == "path" })?.value == "player:player/control",
              items.first(where: { $0.name == "roles" })?.value == "activate",
              let value = items.first(where: { $0.name == "value" })?.value,
              let data = value.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: String],
              object.count == 1, let operation = object["control"],
              ["pause", "stop", "next", "previous"].contains(operation) else { return false }
        return Set((environment["LYNGVIEW_TRAFFIC_ALLOW"] ?? "").split(separator: ",").map(String.init)).contains(operation)
        #else
        return true
        #endif
    }


    func queueDelta(_ delta: Int) { lock.withLock { queues += delta } }
    func reconnect() { lock.withLock { reconnects += 1 }; traffic("reconnect") }
    func recordTCP(_ count: Int) { update { $0.tcp += count }; traffic("tcp:\(count)") }
    func recordHTTP() { update { $0.http += 1 } }
    func finish(start: ContinuousClock.Instant, failed: Bool) {
        if failed { traffic("error:http-or-tcp") }
        let time = start.duration(to: .now).components
        update {
            if failed { $0.errors += 1 }
            $0.durations.append(Int(time.seconds * 1000 + time.attoseconds / 1_000_000_000_000_000))
        }
    }
    private func update(_ body: (inout Bucket) -> Void) {
        lock.withLock {
            let now = second, index = now % 60
            if buckets[index].second != now { buckets[index] = Bucket(second: now) }
            body(&buckets[index])
        }
    }
    func summary() -> Summary {
        lock.withLock {
            let cutoff = second - 60
            var http = 0, tcp = 0, errors = 0, times: [Int] = []
            for bucket in buckets where bucket.second > cutoff {
                http += bucket.http
                tcp += bucket.tcp
                errors += bucket.errors
                times += bucket.durations
            }
            times.sort()
            return Summary(http: http, tcp: tcp, queues: queues, reconnects: reconnects, errors: errors,
                           mean: times.isEmpty ? nil : times.reduce(0, +) / times.count,
                           p95: times.isEmpty ? nil : times[(times.count * 95 - 1) / 100])
        }
    }
}
