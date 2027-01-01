import Foundation
import QuartzCore

/// Feeds Studio from HuskyLens MQTT keypoints (no on-Mac hand detector).
///
/// MQTT publishes land in a depth-2 dropping inbox and are drained by one serial
/// consumer — no per-message `Task` / actor hop.
public final class HuskyLensHandSource: @unchecked Sendable {
    public struct Config: Sendable {
        public var brokerHost: String
        public var brokerPort: UInt16
        public var username: String
        public var password: String
        public var topic: String
        public var videoWidth: Double
        public var videoHeight: Double
        public var inboxCapacity: Int
        /// HuskyLens 2 answers requests: send `get_result` here, read answers on `responseTopic`.
        public var requestTopic: String
        public var responseTopic: String
        public var handAlgorithm: Int
        /// How often to ask for hand results when the camera isn't pushing them itself.
        public var pollInterval: TimeInterval

        public init(
            brokerHost: String = "192.168.88.1",
            brokerPort: UInt16 = 1883,
            username: String = "huskylens",
            password: String = "dfrobot",
            topic: String = HuskyLensMQTTParser.handTopic,
            videoWidth: Double = HuskyLensMQTTParser.videoWidth,
            videoHeight: Double = HuskyLensMQTTParser.videoHeight,
            inboxCapacity: Int = 2,
            requestTopic: String = "usr/cmd",
            responseTopic: String = "usr/response",
            handAlgorithm: Int = 8,
            pollInterval: TimeInterval = 1.0 / 30.0
        ) {
            self.brokerHost = brokerHost
            self.brokerPort = brokerPort
            self.username = username
            self.password = password
            self.topic = topic
            self.videoWidth = videoWidth
            self.videoHeight = videoHeight
            self.inboxCapacity = inboxCapacity
            self.requestTopic = requestTopic
            self.responseTopic = responseTopic
            self.handAlgorithm = handAlgorithm
            self.pollInterval = pollInterval
        }
    }

    public let mailbox = HandFrameMailbox()
    public var viewSize = Vec2(1280, 800)
    public var mirrored = true
    /// Same turn as the video, so keypoints line up with the turned picture.
    public var rotation: VideoRotation = .none

    /// Polled by the display loop — no MainActor hop per message.
    public private(set) var connectionStatus: String = "idle"
    private let statusLock = NSLock()
    private var keypointTimestamps: [TimeInterval] = []

    private let config: Config
    private let parser = HuskyLensMQTTParser()
    private let mqtt: MQTTClient311
    private let lock = NSLock()
    private var tracker = HandTracker()
    private var sequence: UInt64 = 0
    private var lastTimestamp: TimeInterval = 0
    private var prevTips: [Int: (index: Vec2, middle: Vec2, time: TimeInterval)] = [:]
    private let extrapolator = JointExtrapolation(maxLeadMs: 50)
    private var running = false

    private let inbox: BoundedDroppingQueue<String>
    private let pollQueue = DispatchQueue(label: "com.dylandahl.gesturestudio.husky.poll")
    private var pollTimer: DispatchSourceTimer?
    private var awaitingSince: TimeInterval?
    private var lastPushAt: TimeInterval = 0
    private var requestCounter: UInt64 = 0
    private var connected = false
    private var lastAnswer: HuskyAnswer = .none
    private var answerTimestamps: [TimeInterval] = []

    /// What the camera last said about hand results.
    public enum HuskyAnswer: Sendable, Equatable {
        case none, hands, noHands, refused(String)
    }
    private let consumerQueue = DispatchQueue(label: "com.dylandahl.gesturestudio.mqtt.consumer")

    public init(config: Config = Config()) {
        self.config = config
        self.inbox = BoundedDroppingQueue(capacity: config.inboxCapacity)
        self.mqtt = MQTTClient311(config: .init(
            host: config.brokerHost,
            port: config.brokerPort,
            username: config.username,
            password: config.password,
            maxReconnectFailures: 5
        ))
    }

    public func start() {
        guard !running else { return }
        running = true
        mqtt.onState = { [weak self] state in
            guard let self else { return }
            self.setStatus(state)
            self.pollQueue.async {
                self.connected = state == "connack" || state == "connected"
                self.awaitingSince = nil
            }
        }
        mqtt.onMessage = { [weak self] topic, data in
            guard let self else { return }
            guard let text = String(data: data, encoding: .utf8) else { return }
            if topic == self.config.responseTopic {
                guard self.acceptAnswer(text) else { return }
            } else if topic == self.config.topic || topic.hasSuffix("/\(self.config.handAlgorithm)") {
                self.pollQueue.async { self.lastPushAt = CACurrentMediaTime() }
            } else {
                return
            }
            self.inbox.push(text)
            self.scheduleDrain()
        }
        mqtt.subscribe(config.topic)
        mqtt.subscribe(config.responseTopic)
        mqtt.start()
        startPolling()
    }

    // MARK: - Asking the camera for results

    /// The request the HuskyLens 2 expects for one round of hand results.
    public static func requestPayload(algorithm: Int, id: UInt64) -> Data {
        let json = "{\"cmd\":\"get_result\",\"peer\":\"gesture-studio\",\"algorithm\":\(algorithm),"
            + "\"correlation_id\":\"gesture-studio-\(id)\"}"
        return Data(json.utf8)
    }

    private func startPolling() {
        let timer = DispatchSource.makeTimerSource(queue: pollQueue)
        timer.schedule(deadline: .now() + 0.2, repeating: config.pollInterval, leeway: .milliseconds(2))
        timer.setEventHandler { @Sendable [weak self] in
            self?.pollTick()
        }
        pollTimer = timer
        timer.resume()
    }

    private func pollTick() {
        guard running, connected else { return }
        let now = CACurrentMediaTime()
        // The camera is already pushing results: no need to ask.
        if now - lastPushAt < 1.0 { return }
        // One request in flight; give up on a lost answer after a quarter second.
        if let since = awaitingSince, now - since < 0.25 { return }
        requestCounter &+= 1
        awaitingSince = now
        mqtt.publish(config.requestTopic, payload: Self.requestPayload(algorithm: config.handAlgorithm, id: requestCounter))
    }

    /// Keep only answers to our own requests; note refusals so the screen can say why.
    private func acceptAnswer(_ text: String) -> Bool {
        let answer = Self.classifyAnswer(text)
        pollQueue.async {
            self.awaitingSince = nil
            guard let answer else { return }
            self.lastAnswer = answer
            let now = CACurrentMediaTime()
            self.answerTimestamps.append(now)
            self.answerTimestamps.removeAll { now - $0 > 1.0 }
        }
        if case .refused = answer { return false }
        return answer != nil
    }

    /// nil = not an answer to us. Otherwise whether it carried hands, no hands, or a refusal.
    public static func classifyAnswer(_ text: String) -> HuskyAnswer? {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let id = obj["correlation_id"] as? String, !id.hasPrefix("gesture-studio") { return nil }
        if let ret = obj["ret"] as? String, ret.lowercased() != "success" {
            let message = (obj["msg"] as? String) ?? (obj["message"] as? String) ?? ret
            return .refused(message)
        }
        let results = obj["results"] as? [Any] ?? []
        return results.isEmpty ? .noHands : .hands
    }

    /// One line for the screen about the camera's own hand tracking.
    public func handStatusLine(now: TimeInterval = CACurrentMediaTime()) -> String {
        let (isConnected, answer, rate, pushing) = pollQueue.sync {
            (connected, lastAnswer, answerTimestamps.filter { now - $0 <= 1.0 }.count, now - lastPushAt < 1.0)
        }
        let kps = keypointMessagesPerSecond(now: now)
        if !isConnected {
            let s = currentStatus()
            if s.contains("failed") || s.contains("refused") || s.contains("unreachable") {
                return "HuskyLens hand results: can't reach the camera's message service"
            }
            return "HuskyLens hand results: connecting"
        }
        if pushing { return "HuskyLens hand results: \(Int(kps))/s" }
        switch answer {
        case .refused(let why):
            return "HuskyLens hand results: camera said \"\(why)\". Open Hand Recognition on the camera."
        case .none:
            return "HuskyLens hand results: waiting for the camera"
        case .noHands:
            return "HuskyLens hand results: connected, no hand in view (\(rate)/s)"
        case .hands:
            return "HuskyLens hand results: \(rate)/s"
        }
    }

    public func stop() {
        running = false
        pollTimer?.cancel()
        pollTimer = nil
        pollQueue.async {
            self.connected = false
            self.awaitingSince = nil
            self.lastAnswer = .none
            self.answerTimestamps.removeAll()
        }
        mqtt.stop()
        inbox.removeAll()
        lock.lock()
        tracker.reset()
        mailbox.reset()
        sequence = 0
        lastTimestamp = 0
        prevTips.removeAll()
        parser.reset()
        lock.unlock()
        statusLock.lock()
        keypointTimestamps.removeAll()
        connectionStatus = "stopped"
        statusLock.unlock()
    }

    public func setMirrored(_ mirrored: Bool) {
        self.mirrored = mirrored
    }

    public func keypointMessagesPerSecond(now: TimeInterval = CACurrentMediaTime()) -> Double {
        statusLock.lock()
        defer { statusLock.unlock() }
        keypointTimestamps = keypointTimestamps.filter { now - $0 < 1.0 }
        return Double(keypointTimestamps.count)
    }

    public func currentStatus() -> String {
        statusLock.lock(); defer { statusLock.unlock() }
        return connectionStatus
    }

    /// Replay / test entry: ingest one MQTT JSON payload, or a JSONL wrapper
    /// `{"t":ms,"payload":{...}}` / `{"t":ms,"payload":"..."}`.
    @discardableResult
    public func ingestMQTTJSON(_ text: String, now: TimeInterval = CACurrentMediaTime()) -> HandFrame? {
        let payload = Self.unwrapReplayPayload(text)
        guard let message = parser.parse(payload: payload) else { return nil }
        recordKeypoint(now: now)
        return publish(message: message, now: now)
    }

    /// Peel a JSONL replay wrapper so duplicate-drop sees the inner MQTT body.
    static func unwrapReplayPayload(_ text: String) -> String {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              obj["payload"] != nil,
              obj["algorithm"] == nil else {
            return text
        }
        if let s = obj["payload"] as? String {
            return s
        }
        if let p = obj["payload"],
           let pdata = try? JSONSerialization.data(withJSONObject: p, options: [.sortedKeys]),
           let s = String(data: pdata, encoding: .utf8) {
            return s
        }
        return text
    }

    private func scheduleDrain() {
        consumerQueue.async { [weak self] in
            guard let self else { return }
            while let text = self.inbox.pop() {
                autoreleasepool {
                    _ = self.ingestMQTTJSON(text, now: CACurrentMediaTime())
                }
            }
        }
    }

    private func setStatus(_ state: String) {
        statusLock.lock()
        connectionStatus = state
        statusLock.unlock()
    }

    private func recordKeypoint(now: TimeInterval) {
        statusLock.lock()
        keypointTimestamps.append(now)
        if keypointTimestamps.count > 120 {
            keypointTimestamps.removeFirst(keypointTimestamps.count - 120)
        }
        statusLock.unlock()
    }

    private func publish(message: HuskyLensHandMessage, now: TimeInterval) -> HandFrame {
        lock.lock()
        defer { lock.unlock() }
        sequence &+= 1
        let seq = sequence
        let dt: Double
        if lastTimestamp == 0 {
            dt = 1.0 / 30.0
        } else {
            dt = max(1.0 / 60.0, now - lastTimestamp)
        }
        lastTimestamp = now

        let turned = rotation.outputSize(width: Int(config.videoWidth), height: Int(config.videoHeight))
        let turnedSize = Vec2(Double(turned.width), Double(turned.height))
        let observations = message.hands.map { hand -> ObservedHand in
            let mapped = hand.joints.map { joint -> Vec2 in
                // Normalize, turn like the picture, then mirror like the display.
                let n = rotation.rotateNormalized(
                    Vec2(joint.x / config.videoWidth, joint.y / config.videoHeight)
                )
                return PreviewMapping.captureDevicePointToView(
                    n,
                    videoSize: turnedSize,
                    viewSize: viewSize,
                    mirrored: mirrored
                )
            }
            // Extrapolate tips slightly for pluck detection (<= 50 ms).
            var raw = mapped
            if let prev = prevTips[hand.id] {
                raw[JointIndex.indexTip.rawValue] = extrapolator.extrapolate(
                    prev: prev.index,
                    curr: mapped[JointIndex.indexTip.rawValue],
                    prevTime: prev.time,
                    currTime: now,
                    now: now
                )
                raw[JointIndex.middleTip.rawValue] = extrapolator.extrapolate(
                    prev: prev.middle,
                    curr: mapped[JointIndex.middleTip.rawValue],
                    prevTime: prev.time,
                    currTime: now,
                    now: now
                )
            }
            prevTips[hand.id] = (
                index: mapped[JointIndex.indexTip.rawValue],
                middle: mapped[JointIndex.middleTip.rawValue],
                time: now
            )
            return ObservedHand(
                joints: mapped,
                rawJoints: raw,
                chirality: .unknown,
                confidence: 1.0,
                deviceHandID: hand.id
            )
        }

        let tracks = tracker.update(
            observations: observations,
            sequence: seq,
            timestamp: now,
            dt: dt
        )
        let frame = HandFrame(sequence: seq, timestamp: now, tracks: tracks, viewSize: viewSize)
        mailbox.publish(frame)
        return frame
    }
}
