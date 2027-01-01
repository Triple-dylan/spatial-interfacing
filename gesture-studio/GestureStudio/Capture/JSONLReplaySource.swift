import Foundation

/// Plays a recorded MQTT JSONL file so gestures can be tested without hardware.
/// Each non-empty line is one MQTT payload (or `{"t":ms,"payload":{...}}` / `{"t":ms,"payload":"..."}`).
public final class JSONLReplaySource: @unchecked Sendable {
    public let handSource: HuskyLensHandSource
    public private(set) var isRunning = false
    public var speed: Double = 1.0
    public var onFinished: (() -> Void)?

    private let url: URL
    private var timer: DispatchSourceTimer?
    private var lines: [(delayMs: Double, payload: String)] = []
    private var index = 0
    private let queue = DispatchQueue(label: "com.dylandahl.gesturestudio.replay")

    public init(url: URL, handSource: HuskyLensHandSource = HuskyLensHandSource()) {
        self.url = url
        self.handSource = handSource
    }

    public func load() throws {
        let text = try String(contentsOf: url, encoding: .utf8)
        var parsed: [(Double, String)] = []
        var lastT: Double?
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if let data = line.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               obj["payload"] != nil {
                let t = (obj["t"] as? Double)
                    ?? (obj["t"] as? Int).map(Double.init)
                    ?? (obj["time"] as? Double)
                    ?? Double(parsed.count) * (1000.0 / 30.0)
                let payload: String
                if let s = obj["payload"] as? String {
                    payload = s
                } else if let p = obj["payload"],
                          let pdata = try? JSONSerialization.data(
                            withJSONObject: p,
                            options: [.sortedKeys]
                          ),
                          let s = String(data: pdata, encoding: .utf8) {
                    payload = s
                } else {
                    continue
                }
                let delay: Double
                if let lastT {
                    delay = max(0, t - lastT)
                } else {
                    delay = 0
                }
                lastT = t
                parsed.append((delay, payload))
            } else {
                // Bare MQTT JSON line — assume ~30 Hz.
                parsed.append((1000.0 / 30.0, line))
            }
        }
        lines = parsed
        index = 0
    }

    /// Unwrapped MQTT payloads after `load()`, for tests and hardware-free replay.
    public func loadedPayloads() -> [String] {
        lines.map(\.payload)
    }

    public func start() throws {
        if lines.isEmpty { try load() }
        guard !lines.isEmpty else {
            throw FrameSourceError.notImplemented("JSONL replay file empty: \(url.path)")
        }
        isRunning = true
        index = 0
        scheduleNext(delayMs: 0)
    }

    public func stop() {
        isRunning = false
        timer?.cancel()
        timer = nil
    }

    private func scheduleNext(delayMs: Double) {
        guard isRunning else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let nanos = UInt64(max(0, delayMs) / max(speed, 0.01) * 1_000_000)
        timer.schedule(deadline: .now() + .nanoseconds(Int(nanos)))
        timer.setEventHandler { [weak self] in
            self?.tick()
        }
        timer.resume()
        self.timer = timer
    }

    private func tick() {
        guard isRunning else { return }
        guard index < lines.count else {
            isRunning = false
            onFinished?()
            return
        }
        let item = lines[index]
        index += 1
        _ = handSource.ingestMQTTJSON(item.payload)
        if index < lines.count {
            scheduleNext(delayMs: lines[index].delayMs)
        } else {
            isRunning = false
            onFinished?()
        }
    }
}
