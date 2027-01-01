import Foundation
import QuartzCore

/// Feeds Studio from HuskyLens MQTT keypoints (no on-Mac hand detector).
public final class HuskyLensHandSource: @unchecked Sendable {
    public struct Config: Sendable {
        public var brokerHost: String
        public var brokerPort: UInt16
        public var username: String
        public var password: String
        public var topic: String
        public var videoWidth: Double
        public var videoHeight: Double

        public init(
            brokerHost: String = "192.168.88.1",
            brokerPort: UInt16 = 1883,
            username: String = "huskylens",
            password: String = "dfrobot",
            topic: String = HuskyLensMQTTParser.handTopic,
            videoWidth: Double = HuskyLensMQTTParser.videoWidth,
            videoHeight: Double = HuskyLensMQTTParser.videoHeight
        ) {
            self.brokerHost = brokerHost
            self.brokerPort = brokerPort
            self.username = username
            self.password = password
            self.topic = topic
            self.videoWidth = videoWidth
            self.videoHeight = videoHeight
        }
    }

    public let mailbox = HandFrameMailbox()
    public var viewSize = Vec2(1280, 800)
    public var mirrored = true
    public var onKeypointMessage: (() -> Void)?
    public var onState: ((String) -> Void)?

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

    public init(config: Config = Config()) {
        self.config = config
        self.mqtt = MQTTClient311(config: .init(
            host: config.brokerHost,
            port: config.brokerPort,
            username: config.username,
            password: config.password
        ))
    }

    public func start() {
        guard !running else { return }
        running = true
        mqtt.onState = { [weak self] state in
            self?.onState?(state)
        }
        mqtt.onMessage = { [weak self] topic, data in
            guard let self, topic == self.config.topic || topic.hasSuffix("/8") else { return }
            guard let text = String(data: data, encoding: .utf8) else { return }
            self.ingestMQTTJSON(text, now: CACurrentMediaTime())
        }
        mqtt.subscribe(config.topic)
        mqtt.start()
    }

    public func stop() {
        running = false
        mqtt.stop()
        lock.lock()
        tracker.reset()
        mailbox.reset()
        sequence = 0
        lastTimestamp = 0
        prevTips.removeAll()
        parser.reset()
        lock.unlock()
    }

    public func setMirrored(_ mirrored: Bool) {
        self.mirrored = mirrored
    }

    /// Replay / test entry: ingest one MQTT JSON payload, or a JSONL wrapper
    /// `{"t":ms,"payload":{...}}` / `{"t":ms,"payload":"..."}`.
    @discardableResult
    public func ingestMQTTJSON(_ text: String, now: TimeInterval = CACurrentMediaTime()) -> HandFrame? {
        let payload = Self.unwrapReplayPayload(text)
        guard let message = parser.parse(payload: payload) else { return nil }
        onKeypointMessage?()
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

        let observations = message.hands.map { hand -> ObservedHand in
            var joints = hand.joints
            if mirrored {
                joints = MirrorMapping.mirrorJoints(joints, width: config.videoWidth)
            }
            let mapped = joints.map {
                PreviewMapping.captureDevicePointToView(
                    Vec2($0.x / config.videoWidth, $0.y / config.videoHeight),
                    videoSize: Vec2(config.videoWidth, config.videoHeight),
                    viewSize: viewSize,
                    mirrored: false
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
