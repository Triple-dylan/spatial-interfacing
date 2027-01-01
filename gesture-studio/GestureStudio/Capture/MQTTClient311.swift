import Foundation
import Network

/// Minimal MQTT 3.1.1 subscriber with generation-tagged connections and capped reconnect.
public final class MQTTClient311: @unchecked Sendable {
    public static let maxPacketBytes = 64 * 1024
    public static let connectTimeoutSeconds: TimeInterval = 5
    public static let healthySecondsBeforeReset: TimeInterval = 2

    public struct Config: Sendable {
        public var host: String
        public var port: UInt16
        public var username: String?
        public var password: String?
        public var clientID: String
        public var keepAlive: UInt16
        public var maxReconnectFailures: Int
        public var connectTimeout: TimeInterval
        public var healthySecondsBeforeReset: TimeInterval

        public init(
            host: String = "192.168.88.1",
            port: UInt16 = 1883,
            username: String? = "huskylens",
            password: String? = "dfrobot",
            clientID: String = "gesture-studio-\(UUID().uuidString.prefix(8))",
            keepAlive: UInt16 = 30,
            maxReconnectFailures: Int = 5,
            connectTimeout: TimeInterval = MQTTClient311.connectTimeoutSeconds,
            healthySecondsBeforeReset: TimeInterval = MQTTClient311.healthySecondsBeforeReset
        ) {
            self.host = host
            self.port = port
            self.username = username
            self.password = password
            self.clientID = clientID
            self.keepAlive = keepAlive
            self.maxReconnectFailures = maxReconnectFailures
            self.connectTimeout = connectTimeout
            self.healthySecondsBeforeReset = healthySecondsBeforeReset
        }
    }

    public var onMessage: ((String, Data) -> Void)?
    public var onState: ((String) -> Void)?

    private let config: Config
    private let queue = DispatchQueue(label: "com.dylandahl.gesturestudio.mqtt")
    private var connection: NWConnection?
    private var topics: [String] = []
    private var buffer = Data()
    private var running = false
    private var pingTimer: DispatchSourceTimer?
    private var packetID: UInt16 = 1
    private var reconnect = ReconnectPolicy(maxFailures: 5)
    private var reconnectWorkItem: DispatchWorkItem?
    private var connectTimeoutWorkItem: DispatchWorkItem?
    private var generationGate = MQTTGenerationGate()
    private var failureCoalescer = MQTTFailureCoalescer()
    private var health = MQTTHealthReset()

    /// Test seam: last generation used for a connect attempt.
    public private(set) var currentGeneration: UInt64 = 0
    public private(set) var reconnectFailureCount: Int = 0

    public init(config: Config = Config()) {
        self.config = config
        self.reconnect = ReconnectPolicy(maxFailures: config.maxReconnectFailures)
        self.health = MQTTHealthReset(healthySeconds: config.healthySecondsBeforeReset)
    }

    public func subscribe(_ topic: String) {
        queue.async {
            if !self.topics.contains(topic) {
                self.topics.append(topic)
            }
            if self.connection != nil, self.health.sawConnack {
                self.sendSubscribe(topic)
            }
        }
    }

    /// Send a QoS 0 message. Dropped if not connected yet.
    public func publish(_ topic: String, payload: Data) {
        queue.async {
            guard self.running, self.connection != nil, self.health.sawConnack else { return }
            var body = Data()
            body.appendMQTTString(topic)
            body.append(payload)
            self.sendPacket(type: 0x30, flags: 0, payload: body)
        }
    }

    public func start() {
        queue.async {
            self.running = true
            // Explicit start/restart resets the retry budget; CONNACK + healthy also resets mid-session.
            self.reconnect.reset()
            self.reconnectFailureCount = 0
            self.connect()
        }
    }

    public func stop() {
        queue.async {
            self.running = false
            self.reconnectWorkItem?.cancel()
            self.reconnectWorkItem = nil
            self.connectTimeoutWorkItem?.cancel()
            self.connectTimeoutWorkItem = nil
            self.pingTimer?.cancel()
            self.pingTimer = nil
            _ = self.generationGate.beginAttempt()
            self.currentGeneration = self.generationGate.generation
            self.connection?.cancel()
            self.connection = nil
            self.buffer.removeAll()
            self.health = MQTTHealthReset(healthySeconds: self.config.healthySecondsBeforeReset)
            self.failureCoalescer = MQTTFailureCoalescer()
        }
    }

    // MARK: - Connect

    private func connect() {
        guard running else { return }
        failureCoalescer.resetForNewConnectAttempt()
        let gen = generationGate.beginAttempt()
        currentGeneration = gen
        health = MQTTHealthReset(healthySeconds: config.healthySecondsBeforeReset)

        let host = NWEndpoint.Host(config.host)
        let port = NWEndpoint.Port(rawValue: config.port)!
        let conn = NWConnection(host: host, port: port, using: .tcp)
        connection = conn
        onState?("connecting \(config.host):\(config.port)")

        connectTimeoutWorkItem?.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.queue.async {
                guard self.generationGate.accepts(gen), self.running, !self.health.sawConnack else { return }
                self.onState?("connect timeout")
                self.connection?.cancel()
                self.connection = nil
                self.scheduleReconnect(generation: gen)
            }
        }
        connectTimeoutWorkItem = timeout
        queue.asyncAfter(deadline: .now() + config.connectTimeout, execute: timeout)

        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            self.queue.async {
                guard self.generationGate.accepts(gen) else { return }
                switch state {
                case .ready:
                    // TCP ready must NOT reset reconnect — only CONNACK + healthy time.
                    assert(!MQTTHealthReset.shouldResetOnTCPReady())
                    self.onState?("connected")
                    self.sendConnect()
                    self.receiveLoop(generation: gen)
                    self.startPing(generation: gen)
                case .waiting(let error):
                    self.onState?("waiting \(error.localizedDescription)")
                    self.scheduleReconnect(generation: gen)
                case .failed(let error):
                    self.onState?("failed \(error.localizedDescription)")
                    self.scheduleReconnect(generation: gen)
                case .cancelled:
                    self.onState?("cancelled")
                    if self.running {
                        self.scheduleReconnect(generation: gen)
                    }
                default:
                    break
                }
            }
        }
        conn.start(queue: queue)
    }

    private func scheduleReconnect(generation gen: UInt64) {
        guard generationGate.accepts(gen) else { return }
        guard running else { return }
        // One failure → one retry step (not failed+cancelled double-count).
        guard failureCoalescer.shouldSchedule() else { return }

        pingTimer?.cancel()
        pingTimer = nil
        connectTimeoutWorkItem?.cancel()
        connection?.cancel()
        connection = nil
        reconnectWorkItem?.cancel()

        if let delay = reconnect.nextDelaySeconds() {
            reconnectFailureCount = reconnect.failureCount
            onState?(
                "mqtt reconnect in \(Int(delay))s (\(reconnect.failureCount)/\(reconnect.maxFailures))"
            )
            let work = DispatchWorkItem { [weak self] in
                self?.connect()
            }
            reconnectWorkItem = work
            queue.asyncAfter(deadline: .now() + delay, execute: work)
        } else {
            running = false
            reconnectFailureCount = reconnect.failureCount
            onState?("mqtt failed after \(reconnect.maxFailures) attempts")
        }
    }

    private func markHealthyIfNeeded() {
        let now = Date().timeIntervalSinceReferenceDate
        guard health.shouldResetFailures(at: now) else { return }
        reconnect.reset()
        reconnectFailureCount = 0
    }

    private func startPing(generation gen: UInt64) {
        pingTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let interval = max(5.0, Double(config.keepAlive) * 0.6)
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { [weak self] in
            guard let self, self.generationGate.accepts(gen) else { return }
            self.markHealthyIfNeeded()
            self.sendRaw(Data([0xC0, 0x00])) // PINGREQ
        }
        timer.resume()
        pingTimer = timer
    }

    private func sendConnect() {
        var payload = Data()
        payload.appendMQTTString("MQTT")
        payload.append(0x04) // protocol level 3.1.1
        var flags: UInt8 = 0x02 // clean session
        if config.username != nil { flags |= 0x80 }
        if config.password != nil { flags |= 0x40 }
        payload.append(flags)
        payload.append(UInt8(config.keepAlive >> 8))
        payload.append(UInt8(config.keepAlive & 0xff))
        payload.appendMQTTString(config.clientID)
        if let user = config.username { payload.appendMQTTString(user) }
        if let pass = config.password { payload.appendMQTTString(pass) }
        sendPacket(type: 0x10, flags: 0, payload: payload)
    }

    private func sendSubscribe(_ topic: String) {
        packetID &+= 1
        if packetID == 0 { packetID = 1 }
        var payload = Data()
        payload.append(UInt8(packetID >> 8))
        payload.append(UInt8(packetID & 0xff))
        payload.appendMQTTString(topic)
        payload.append(0x00) // QoS 0
        sendPacket(type: 0x80, flags: 0x02, payload: payload)
    }

    private func sendPacket(type: UInt8, flags: UInt8, payload: Data) {
        var packet = Data([type | flags])
        packet.append(MQTTRemainingLength.encode(payload.count))
        packet.append(payload)
        sendRaw(packet)
    }

    private func sendRaw(_ data: Data) {
        connection?.send(content: data, completion: .contentProcessed { _ in })
    }

    private func receiveLoop(generation gen: UInt64) {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            self.queue.async {
                guard self.generationGate.accepts(gen) else { return }
                if let data, !data.isEmpty {
                    self.buffer.append(data)
                    // Cap buffer so a runaway broker can't OOM us.
                    if self.buffer.count > MQTTClient311.maxPacketBytes * 2 {
                        self.buffer.removeAll(keepingCapacity: false)
                        self.onState?("mqtt buffer overflow")
                        self.scheduleReconnect(generation: gen)
                        return
                    }
                    self.drainBuffer(generation: gen)
                }
                if isComplete || error != nil {
                    self.scheduleReconnect(generation: gen)
                    return
                }
                self.receiveLoop(generation: gen)
            }
        }
    }

    private func drainBuffer(generation gen: UInt64) {
        while true {
            guard let (type, flags, payload, consumed) = MQTTPacket.parse(
                buffer,
                maxPayload: MQTTClient311.maxPacketBytes
            ) else { return }
            buffer.removeFirst(consumed)
            handle(type: type, flags: flags, payload: payload, generation: gen)
        }
    }

    private func handle(type: UInt8, flags: UInt8, payload: Data, generation gen: UInt64) {
        guard generationGate.accepts(gen) else { return }
        switch type {
        case 0x20: // CONNACK
            health.noteConnack(at: Date().timeIntervalSinceReferenceDate)
            onState?("connack")
            for topic in topics { sendSubscribe(topic) }
            // Schedule healthy reset check.
            queue.asyncAfter(deadline: .now() + config.healthySecondsBeforeReset) { [weak self] in
                guard let self, self.generationGate.accepts(gen) else { return }
                self.markHealthyIfNeeded()
            }
        case 0x30: // PUBLISH
            let qos = (flags >> 1) & 0x03
            var offset = 0
            guard let topic = payload.readMQTTString(at: &offset) else { return }
            if qos > 0 {
                offset += 2
            }
            let message = payload.subdata(in: offset..<payload.count)
            onMessage?(topic, message)
        case 0xD0: // PINGRESP
            markHealthyIfNeeded()
        default:
            break
        }
    }
}

enum MQTTRemainingLength {
    static func encode(_ length: Int) -> Data {
        var x = length
        var out = Data()
        repeat {
            var encoded = UInt8(x % 128)
            x /= 128
            if x > 0 { encoded |= 0x80 }
            out.append(encoded)
        } while x > 0
        return out
    }

    static func decode(_ data: Data, start: Int) -> (value: Int, bytes: Int)? {
        var multiplier = 1
        var value = 0
        var i = data.startIndex + start
        repeat {
            guard i < data.endIndex else { return nil }
            let encoded = Int(data[i])
            i += 1
            value += (encoded & 127) * multiplier
            if multiplier > 128 * 128 * 128 { return nil }
            multiplier *= 128
            if encoded & 128 == 0 { break }
        } while true
        return (value, i - data.startIndex - start)
    }
}

enum MQTTPacket {
    static func parse(
        _ data: Data,
        maxPayload: Int = MQTTClient311.maxPacketBytes
    ) -> (type: UInt8, flags: UInt8, payload: Data, consumed: Int)? {
        guard data.count >= 2 else { return nil }
        let header = data[data.startIndex]
        let type = header & 0xF0
        let flags = header & 0x0F
        guard let rem = MQTTRemainingLength.decode(data, start: 1) else { return nil }
        if rem.value > maxPayload {
            // Reject oversized packets by consuming what we can and failing closed.
            return nil
        }
        let total = 1 + rem.bytes + rem.value
        guard data.count >= total else { return nil }
        let payloadStart = 1 + rem.bytes
        let base = data.startIndex
        let payload = data.subdata(in: (base + payloadStart)..<(base + total))
        return (type, flags, payload, total)
    }
}

private extension Data {
    mutating func appendMQTTString(_ string: String) {
        let utf8 = Array(string.utf8)
        append(UInt8((utf8.count >> 8) & 0xff))
        append(UInt8(utf8.count & 0xff))
        append(contentsOf: utf8)
    }

    func readMQTTString(at offset: inout Int) -> String? {
        guard offset + 2 <= count else { return nil }
        let len = Int(self[startIndex + offset]) << 8 | Int(self[startIndex + offset + 1])
        offset += 2
        guard offset + len <= count else { return nil }
        let slice = subdata(in: (startIndex + offset)..<(startIndex + offset + len))
        offset += len
        return String(data: slice, encoding: .utf8)
    }
}
