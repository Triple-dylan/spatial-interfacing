import Foundation
import Network
import XCTest
@testable import GestureStudio

/// Exercises `MQTTClient311` against a local TCP fake broker (no real HuskyLens).
final class MQTTClientIntegrationTests: XCTestCase {
    func testClientConnectsReceivesConnackAndSubscribes() throws {
        let broker = try FakeMQTTBroker()
        defer { broker.stop() }
        let port = try broker.waitForPort(timeout: 2)

        let connected = expectation(description: "connack")
        let client = MQTTClient311(config: .init(
            host: "127.0.0.1",
            port: port,
            username: nil,
            password: nil,
            clientID: "gs-test",
            keepAlive: 30,
            maxReconnectFailures: 3,
            connectTimeout: 2,
            healthySecondsBeforeReset: 0.2
        ))
        var states: [String] = []
        let lock = NSLock()
        client.onState = { state in
            lock.lock()
            states.append(state)
            lock.unlock()
            if state == "connack" {
                connected.fulfill()
            }
        }
        client.subscribe("usr/result/8")
        client.start()
        defer { client.stop() }

        wait(for: [connected], timeout: 3)
        XCTAssertTrue(broker.acceptedConnection, "broker should accept TCP")
        XCTAssertTrue(broker.sawConnect, "broker should see MQTT CONNECT")
        lock.lock()
        let snapshot = states
        lock.unlock()
        XCTAssertTrue(snapshot.contains("connack"), snapshot.joined(separator: ","))
    }

    func testExplicitRestartResetsRetryCount() throws {
        // Bind then close so we know the port is unoccupied.
        let probe = try FakeMQTTBroker()
        let closedPort = try probe.waitForPort(timeout: 2)
        probe.stop()
        Thread.sleep(forTimeInterval: 0.1)

        let client = MQTTClient311(config: .init(
            host: "127.0.0.1",
            port: closedPort,
            username: nil,
            password: nil,
            clientID: "gs-retry",
            keepAlive: 30,
            maxReconnectFailures: 2,
            connectTimeout: 0.25,
            healthySecondsBeforeReset: 10
        ))
        defer { client.stop() }

        let failed = expectation(description: "exhausted")
        failed.assertForOverFulfill = false
        let lock = NSLock()
        var statesAfterRestart: [String] = []
        var restarted = false
        client.onState = { state in
            lock.lock()
            if restarted { statesAfterRestart.append(state) }
            lock.unlock()
            if state.contains("failed after") {
                failed.fulfill()
            }
        }
        client.start()
        wait(for: [failed], timeout: 6)
        XCTAssertGreaterThanOrEqual(client.reconnectFailureCount, 1)

        // Explicit stop + start must reset the retry budget. On localhost the
        // refused connect fails within milliseconds, so a zero count is too
        // brief to sample. Instead check that the first failure after restart
        // is counted as attempt 1 again rather than ending the retries at once.
        client.stop()
        Thread.sleep(forTimeInterval: 0.2)
        lock.lock()
        restarted = true
        lock.unlock()
        client.start()
        let deadline = Date().addingTimeInterval(3.0)
        var firstOutcome: String?
        while Date() < deadline, firstOutcome == nil {
            lock.lock()
            firstOutcome = statesAfterRestart.first(where: {
                $0.contains("mqtt reconnect in") || $0.contains("failed after")
            })
            lock.unlock()
            if firstOutcome == nil { Thread.sleep(forTimeInterval: 0.01) }
        }
        XCTAssertNotNil(firstOutcome, "restart should attempt a connection")
        XCTAssertTrue(
            firstOutcome?.contains("(1/2)") ?? false,
            "explicit restart must reset MQTT retry count, got: \(firstOutcome ?? "nothing")"
        )
    }
}

// MARK: - Fake broker

/// Network.framework callbacks are `@Sendable` under Swift 6. The broker's state
/// is written on its own serial queue and read by the test only after waiting.
private final class FakeMQTTBroker: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "com.dylandahl.gesturestudio.fake-mqtt-broker")
    private let lock = NSLock()
    private var accepted = false
    private var connectedMQTT = false
    private var portValue: UInt16?

    var acceptedConnection: Bool {
        lock.lock()
        defer { lock.unlock() }
        return accepted
    }

    var sawConnect: Bool {
        lock.lock()
        defer { lock.unlock() }
        return connectedMQTT
    }

    init() throws {
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [weak self] connection in
            self?.handle(connection)
        }
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            if case .ready = state {
                if let port = self.listener.port?.rawValue {
                    self.lock.lock()
                    self.portValue = port
                    self.lock.unlock()
                }
                ready.signal()
            }
        }
        listener.start(queue: queue)
        let waitResult = ready.wait(timeout: .now() + 2)
        if waitResult != .success {
            listener.cancel()
            throw NSError(domain: "FakeMQTTBroker", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "listener did not become ready",
            ])
        }
    }

    func waitForPort(timeout: TimeInterval) throws -> UInt16 {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            lock.lock()
            let port = portValue
            lock.unlock()
            if let port { return port }
            Thread.sleep(forTimeInterval: 0.01)
        }
        lock.lock()
        let port = portValue
        lock.unlock()
        if let port { return port }
        throw NSError(domain: "FakeMQTTBroker", code: 2, userInfo: [
            NSLocalizedDescriptionKey: "no port",
        ])
    }

    func stop() {
        listener.cancel()
    }

    private func handle(_ connection: NWConnection) {
        lock.lock()
        accepted = true
        lock.unlock()
        connection.start(queue: queue)
        receive(on: connection)
    }

    private func receive(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, _ in
            guard let self else { return }
            if let data, !data.isEmpty {
                // MQTT CONNECT starts with 0x10
                if data[data.startIndex] & 0xF0 == 0x10 {
                    self.lock.lock()
                    self.connectedMQTT = true
                    self.lock.unlock()
                    // CONNACK: type 0x20, remaining length 2, flags 0, return code 0
                    let connack = Data([0x20, 0x02, 0x00, 0x00])
                    connection.send(content: connack, completion: .contentProcessed { _ in })
                }
            }
            if isComplete {
                connection.cancel()
                return
            }
            self.receive(on: connection)
        }
    }
}
