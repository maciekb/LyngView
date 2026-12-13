import Foundation

/// The control socket sends independent JSON sections, not one atomic snapshot.
/// Never carry an input map or status across socket lifetimes.
struct ControlState {
    struct Update {
        let status: AmplifierStatus
        let streaming: Bool
    }

    private struct Message: Decodable {
        struct DeviceProtocol: Decodable { let deviceType: String? }
        struct Status: Decodable {
            let input: Int?
            let volume: Double?
            let mute: Bool?
            let audioInputFormat, audioSamplerate: String?
            let roomperfect, voicing: Int?
        }
        struct Input: Decodable {
            let id: Int
            let name, defaultName: String?
            let streaming: Bool?
        }
        struct Named: Decodable { let name: String; let id: Int? }
        struct Version: Decodable { let name, version: String }
        struct Inputs: Decodable { let setup: [Input]? }
        struct Voicings: Decodable { let list: [Named]? }
        struct RoomPerfect: Decodable { let rpList: [Named]? }
        struct Device: Decodable { let versionList: [Version]? }
        let `protocol`: DeviceProtocol?
        let status: Status?
        let input: Inputs?
        let voicing: Voicings?
        let roomperfect: RoomPerfect?
        let device: Device?
    }

    private var model: String?
    private var status: Message.Status?
    private var inputs: [Message.Input]?
    private var voicings: [Message.Named] = []
    private var positions: [Message.Named] = []
    private var firmware: String?
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    mutating func receive(_ data: Data) throws -> Update? {
        let message = try decoder.decode(Message.self, from: data)
        if let info = message.protocol {
            guard info.deviceType == "TDAI2210" else { throw AmplifierAPI.APIError.response }
            model = "TDAI-2210"
        }
        if let value = message.status { status = value }
        if let setup = message.input?.setup { inputs = setup }
        if let list = message.voicing?.list { voicings = list }
        if let list = message.roomperfect?.rpList { positions = list }
        if let list = message.device?.versionList {
            firmware = list.first { $0.name == "System" }?.version
        }
        if message.protocol == nil && message.status == nil && message.input?.setup == nil
            && message.voicing?.list == nil && message.roomperfect?.rpList == nil
            && message.device?.versionList == nil { return nil }
        guard let model, let status, let inputs else { return nil }
        guard let id = status.input, let input = inputs.first(where: { $0.id == id }),
              let streaming = input.streaming else { throw AmplifierAPI.APIError.response }
        let value = AmplifierStatus(model: model, firmware: firmware, volumeDB: status.volume.map { $0 / 10 },
                                    muted: status.mute, inputID: id, inputName: input.name ?? input.defaultName,
                                    audioInputFormat: status.audioInputFormat, audioSampleRate: status.audioSamplerate,
                                    roomPerfect: positions.first { $0.id == status.roomperfect }?.name,
                                    voicing: status.voicing.flatMap { voicings.indices.contains($0) ? voicings[$0].name : nil })
        return Update(status: value, streaming: streaming)
    }
}

/// One receiver and one reschedulable silence deadline per connection. No client pings.
actor AmplifierControl {
    private var deadline = ContinuousClock.now

    func observe(url: URL, policy: ObservationPolicy, metrics: NetworkMetrics, update: @MainActor @Sendable (ControlState.Update?) -> Void) async {
        let session = URLSession(configuration: .ephemeral, delegate: AmplifierRedirectPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var retry = RetryBackoff(base: policy.reconnectDelay)
        while !Task.isCancelled {
            let socket = session.webSocketTask(with: url, protocols: ["control"])
            let started = ContinuousClock.now
            deadline = started.advanced(by: .seconds(2))
            let watchdog = Task {
                while !Task.isCancelled {
                    try await Task.sleep(until: deadline, clock: .continuous)
                    if ContinuousClock.now >= deadline {
                        socket.cancel()
                        return
                    }
                }
            }
            var state = ControlState()
            var ready = false
            socket.resume()
            do {
                try await withTaskCancellationHandler {
                    while !Task.isCancelled {
                        let message = try await socket.receive()
                        metrics.traffic("websocket:rx")
                        guard case .string(let text) = message else { throw AmplifierAPI.APIError.response }
                        if let value = try state.receive(Data(text.utf8)) {
                            ready = true
                            await update(value)
                        }
                        if ready { deadline = ContinuousClock.now.advanced(by: .seconds(policy.controlSilence)) }
                    }
                } onCancel: { socket.cancel(with: .normalClosure, reason: nil) }
            } catch {
                if !Task.isCancelled { metrics.traffic("error:websocket") }
                socket.cancel(with: .goingAway, reason: nil)
            }
            watchdog.cancel()
            guard !Task.isCancelled else { return }
            metrics.traffic("reconnect:websocket")
            await update(nil)
            if ready && started.duration(to: .now) >= .seconds(10) { retry.reset() }
            do { try await Task.sleep(for: .seconds(retry.next())) } catch { return }
        }
    }
}
