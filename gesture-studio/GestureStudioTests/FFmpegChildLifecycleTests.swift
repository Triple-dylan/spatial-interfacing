import CoreMedia
import Darwin
import ImageIO
import XCTest
@testable import GestureStudio

final class FFmpegChildLifecycleTests: XCTestCase {
    private var recordURL: URL!
    private var wrapperURLs: [URL] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        let fixture = Self.fixturePath("fake-ffmpeg.sh")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: fixture), "missing fake-ffmpeg")
        recordURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("gs-ffmpeg-record-\(UUID().uuidString).json")
        wrapperURLs = []
    }

    override func tearDownWithError() throws {
        FFmpegLifecycle.clearChildRecord(at: recordURL)
        for url in wrapperURLs {
            try? FileManager.default.removeItem(at: url)
        }
        wrapperURLs = []
        try super.tearDownWithError()
    }

    func testSingleChildStartsTwiceAndCleanTeardownLeavesNoOrphan() throws {
        // Hang after frames must not trip the 0.8s stall watch used by the stall test.
        let source = try makeSource(stallTimeout: 30)
        try source.start()

        let pid1 = waitForChildPID(source: source, timeout: 2)
        XCTAssertNotNil(pid1)
        XCTAssertEqual(FFmpegLifecycle.recordedChildAliveCount(recordURL: recordURL), 1)
        XCTAssertTrue(FFmpegLifecycle.recordMatchesLiveProcess(FFmpegLifecycle.loadChildRecord(from: recordURL)!))

        // Stderr flood (>64KB) must be drained so spawn/read is not blocked.
        let drainDeadline = Date().addingTimeInterval(5.0)
        while Date() < drainDeadline, source.stderrAcceptedBytes < 65536 {
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTAssertGreaterThanOrEqual(
            source.stderrAcceptedBytes,
            65536,
            "stderr drain must accept >64KB spew, got \(source.stderrAcceptedBytes)"
        )

        source.stopAndWaitForChild()
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(FFmpegLifecycle.recordedChildAliveCount(recordURL: recordURL), 0)
        if let pid1 {
            XCTAssertNotEqual(0, Darwin.kill(pid1, 0)) // ESRCH expected
        }

        // Must actually start a second time after a clean stop.
        try source.start()
        let pid2 = waitForChildPID(source: source, timeout: 2)
        XCTAssertNotNil(pid2, "second start must spawn a child")
        XCTAssertEqual(FFmpegLifecycle.recordedChildAliveCount(recordURL: recordURL), 1)

        source.stopAndWaitForChild()
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(FFmpegLifecycle.recordedChildAliveCount(recordURL: recordURL), 0)
        if let pid2 {
            XCTAssertNotEqual(0, Darwin.kill(pid2, 0))
        }
    }

    func testStallTimeoutTriggersRestartAndRetryCap() throws {
        let source = try makeSource(
            maxReconnectFailures: 2,
            frames: 5,
            stderrBytes: 70000,
            stallAfter: 1
        )
        var failures: [String] = []
        let lock = NSLock()
        let delegate = FailRecorder {
            lock.lock()
            failures.append($0)
            lock.unlock()
        }
        source.delegate = delegate
        try source.start()
        let pid1 = waitForChildPID(source: source, timeout: 2)
        XCTAssertNotNil(pid1)

        // Wait for stall (~0.8s) + reconnect schedule + replacement child.
        var pid2: Int32?
        let restartDeadline = Date().addingTimeInterval(5.0)
        while Date() < restartDeadline {
            if let p = source.activeChildPID, let pid1, p != pid1 {
                pid2 = p
                break
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        lock.lock()
        let failureCopy = failures
        lock.unlock()
        XCTAssertTrue(
            failureCopy.contains(where: { $0.contains("reconnect") && ($0.contains("stall") || $0.contains("timeout")) }),
            "expected stall reconnect message, got: \(failureCopy.joined(separator: " | "))"
        )
        XCTAssertNotNil(pid2, "stall must restart with a new child PID")

        // Cap: after maxReconnectFailures scheduled reconnects, next stall → "failed after".
        let capDeadline = Date().addingTimeInterval(14.0)
        var sawCap = false
        while Date() < capDeadline {
            lock.lock()
            sawCap = failures.contains(where: { $0.contains("failed after") })
            lock.unlock()
            if sawCap { break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        XCTAssertTrue(sawCap, "expected retry cap after \(source.maxReconnectFailures) attempts")
        XCTAssertEqual(source.reconnectFailureCount, source.maxReconnectFailures)

        source.stopAndWaitForChild()
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(FFmpegLifecycle.recordedChildAliveCount(recordURL: recordURL), 0)
    }

    func testSIGKILLFallbackWhenChildIgnoresSIGTERM() throws {
        // Read-loop poll timeout equals stallTimeout; keep it well above this test's runtime.
        let source = try makeSource(frames: 1, stderrBytes: 0, ignoreTerm: true, stallTimeout: 30)
        try source.start()
        let pid = waitForChildPID(source: source, timeout: 2)
        XCTAssertNotNil(pid)
        guard let pid else { return }

        // Fake prints "fake-ffmpeg-ready" after installing its SIGTERM trap.
        let readyDeadline = Date().addingTimeInterval(2.0)
        while Date() < readyDeadline, source.stderrAcceptedBytes < 1 {
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTAssertGreaterThanOrEqual(source.stderrAcceptedBytes, 1, "fake should signal ready after trap")

        Darwin.kill(pid, SIGTERM)
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(Darwin.kill(pid, 0), 0, "fake ffmpeg should ignore SIGTERM before teardown")

        // The fake installs its SIGTERM trap before it writes a frame. Wait for
        // that frame, or SIGTERM can land while bash is still starting and kill
        // it at once, which says nothing about the SIGKILL fallback.
        let frameDeadline = Date().addingTimeInterval(3.0)
        var sawFrame = false
        while Date() < frameDeadline {
            if source.takeLatestSample() != nil {
                sawFrame = true
                break
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTAssertTrue(sawFrame, "fake ffmpeg should deliver its frame before stop")

        let started = Date()
        source.stopAndWaitForChild()
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertGreaterThanOrEqual(elapsed, 0.35, "should wait grace before SIGKILL")
        XCTAssertNotEqual(0, Darwin.kill(pid, 0))
        XCTAssertEqual(FFmpegLifecycle.recordedChildAliveCount(recordURL: recordURL), 0)
    }

    func testChildRecordRejectsWrongPathOrStart() {
        let record = FFmpegLifecycle.ChildRecord(pid: 1, path: "/no/such/ffmpeg", startSec: 1)
        XCTAssertFalse(FFmpegLifecycle.recordMatchesLiveProcess(record))
    }

    private func makeSource(
        maxReconnectFailures: Int = 5,
        frames: Int = 2,
        stderrBytes: Int = 70000,
        ignoreTerm: Bool = false,
        stallAfter: Int = 0,
        stallTimeout: TimeInterval = 0.8
    ) throws -> FFmpegRTSPVideoSource {
        let path = try installFakeWrapper(
            frames: frames,
            stderrBytes: stderrBytes,
            ignoreTerm: ignoreTerm,
            stallAfter: stallAfter
        )
        return FFmpegRTSPVideoSource(
            url: URL(string: "rtsp://192.168.88.1:8554/live")!,
            ffmpegPath: path,
            childRecordURL: recordURL,
            stallTimeout: stallTimeout,
            killGraceSeconds: 0.4,
            maxReconnectFailures: maxReconnectFailures
        )
    }

    /// Per-test wrapper bakes FAKE_* exports so the child does not depend on XCTest setenv.
    private func installFakeWrapper(
        frames: Int,
        stderrBytes: Int,
        ignoreTerm: Bool,
        stallAfter: Int
    ) throws -> String {
        let fixture = Self.fixturePath("fake-ffmpeg.sh")
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("gs-fake-ffmpeg-\(UUID().uuidString).sh")
        let body = """
        #!/bin/bash
        export FAKE_FFMPEG_FRAMES=\(frames)
        export FAKE_FFMPEG_HANG=1
        export FAKE_FFMPEG_STDERR_BYTES=\(stderrBytes)
        export FAKE_FFMPEG_IGNORE_TERM=\(ignoreTerm ? 1 : 0)
        export FAKE_FFMPEG_STALL_AFTER=\(stallAfter)
        exec "\(fixture)" "$@"

        """
        try body.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: url.path
        )
        wrapperURLs.append(url)
        return url.path
    }

    private func waitForChildPID(source: FFmpegRTSPVideoSource, timeout: TimeInterval) -> Int32? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let pid = source.activeChildPID, pid > 0 { return pid }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return source.activeChildPID
    }

    private static func fixturePath(_ name: String) -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
            .appendingPathComponent(name)
        return url.path
    }
}

private final class FailRecorder: FrameSourceDelegate {
    let handler: (String) -> Void
    init(_ handler: @escaping (String) -> Void) { self.handler = handler }
    func frameSource(_ source: FrameSource, didOutput sampleBuffer: CMSampleBuffer, orientation: CGImagePropertyOrientation) {}
    func frameSource(_ source: FrameSource, didFail error: Error) {
        handler(error.localizedDescription)
    }
}
