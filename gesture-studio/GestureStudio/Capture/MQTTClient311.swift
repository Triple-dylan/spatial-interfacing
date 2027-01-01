import Foundation
import Network

/// Minimal MQTT 3.1.1 subscriber (CONNECT / SUBSCRIBE / PUBLISH / PING) with capped reconnect.
/// Prefer CocoaMQTT when SPM is available; this keeps CI/offline builds free of network deps.
public final class MQTTClient311: @unchecked Sendable {
    public struct Config: Sendable {
        public var host: String
        public var port: UInt16
        public var username: String?
        public var password: String?
        public var clientID: String
        public var keepAlive: UInt16
        public var maxReconnectFailures: Int

        public init(
            host: String = "192.168.88.1",
            port: UInt16 = 1883,
            username: String? = "huskylens",
            password: String? = "dfrobot",
            clientID: String = "gesture-studio-\(UUID().uuidString.prefix(8))",
            keepAlive: UInt16 = 30,
            maxReconnectFailures: Int = 5
        ) {
            self.host = host
            self.port = port
            self.username = username
            self.password = password
            self.clientID = clientID
            self.keepAlive = keepAlive
            self.maxReconnectFailures = maxReconnectFailures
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

    public init(config: Config = Config()) {
        self.config = config
        self.reconnect = ReconnectPolicy(maxFailures: config.maxReconnectFailures)
    }

    public func subscribe(_ topic: String) {
        queue.async {
            if !self.topics.contains(topic) {
                self.topics.append(topic)
            }
            if self.connection != nil {
                self.sendSubscribe(topic)
            }
        }
    }

    public func start() {
        queue.async {
            self.running = true
            self.reconnect.reset()
            self.connect()
        }
    }

    public func stop() {
        queue.async {
            self.running = false
            self.reconnectWorkItem?.cancel()
            self.reconnectWorkItem = nil
            self.pingTimer?.cancel()
            self.pingTimer = nil
            self.connection?.cancel()
            self.connection = nil
            self.buffer.removeAll()
        }
    }

    private func connect() {
        guard running else { return }
        let host = NWEndpoint.Host(config.host)
        let port = NWEndpoint.Port(rawValue: config.port)!
        let conn = NWConnection(host: host, port: port, using: .tcp)
        connection = conn
        onState?("connecting \(config.host):\(config.port)")
        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            self.queue.async {
                switch state {
                case .ready:
                    self.reconnect.reset()
                    self.onState?("connected")
                    self.sendConnect()
                    self.receiveLoop()
                    self.startPing()
                case .failed(let error):
                    self.onState?("failed \(error.localizedDescription)")
                    self.scheduleReconnect()
                case .cancelled:
                    self.onState?("cancelled")
                    if self.running { self.scheduleReconnect() }
                default:
                    break
                }
            }
        }
        conn.start(queue: queue)
    }

    private func scheduleReconnect() {
        pingTimer?.cancel()
        pingTimer = nil
        connection?.cancel()
        connection = nil
        reconnectWorkItem?.cancel()
        guard running else { return }

        if let delay = reconnect.nextDelaySeconds() {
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
            onState?("mqtt failed after \(reconnect.maxFailures) attempts")
        }
    }

    private func startPing() {
        pingTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let interval = max(5.0, Double(config.keepAlive) * 0.6)
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { [weak self] in
            self?.sendRaw(Data([0xC0, 0x00])) // PINGREQ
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

    private func receiveLoop() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            self.queue.async {
                if let data, !data.isEmpty {
                    self.buffer.append(data)
                    self.drainBuffer()
                }
                if isComplete || error != nil {
                    self.scheduleReconnect()
                    return
                }
                self.receiveLoop()
            }
        }
    }

    private func drainBuffer() {
        while true {
            guard let (type, flags, payload, consumed) = MQTTPacket.parse(buffer) else { return }
            buffer.removeFirst(consumed)
            handle(type: type, flags: flags, payload: payload)
        }
    }

    private func handle(type: UInt8, flags: UInt8, payload: Data) {
        switch type {
        case 0x20: // CONNACK
            onState?("connack")
            for topic in topics { sendSubscribe(topic) }
        case 0x30: // PUBLISH
            let qos = (flags >> 1) & 0x03
            var offset = 0
            guard let topic = payload.readMQTTString(at: &offset) else { return }
            if qos > 0 {
                offset += 2 // packet id
            }
            let message = payload.subdata(in: offset..<payload.count)
            onMessage?(topic, message)
        case 0xD0: // PINGRESP
            break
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
        // Offsets are relative to startIndex: a Data left over from removeFirst keeps
        // the original indices, so subscripting with 0-based offsets traps.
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
    static func parse(_ data: Data) -> (type: UInt8, flags: UInt8, payload: Data, consumed: Int)? {
        guard data.count >= 2 else { return nil }
        let header = data[data.startIndex]
        let type = header & 0xF0
        let flags = header & 0x0F
        guard let rem = MQTTRemainingLength.decode(data, start: 1) else { return nil }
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
