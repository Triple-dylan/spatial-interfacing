import CoreMedia
import Darwin
import ImageIO
import XCTest
@testable import GestureStudio

final class FFmpegChildLifecycleTests: XCTestCase {
    private var recordURL: URL!
    private var fakeFFmpeg: String!

    override func setUpWithError() throws {
        try super.setUpWithError()
        fakeFFmpeg = Self.fixturePath("fake-ffmpeg.sh")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: fakeFFmpeg), "missing fake-ffmpeg")
        recordURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("gs-ffmpeg-record-\(UUID().uuidString).json")
        FFmpegRTSPVideoSource.stallTimeoutOverride = 0.8
        FFmpegRTSPVideoSource.killGraceOverride = 0.4
        setenv("FAKE_FFMPEG_FRAMES", "2", 1)
        setenv("FAKE_FFMPEG_HANG", "1", 1)
        setenv("FAKE_FFMPEG_STDERR_BYTES", "8192", 1)
        setenv("FAKE_FFMPEG_IGNORE_TERM", "0", 1)
        setenv("FAKE_FFMPEG_STALL_AFTER", "0", 1)
    }

    override func tearDownWithError() throws {
        FFmpegRTSPVideoSource.stallTimeoutOverride = nil
        FFmpegRTSPVideoSource.killGraceOverride = nil
        FFmpegLifecycle.clearChildRecord(at: recordURL)
        try super.tearDownWithError()
    }

    func testSingleChildAndCleanTeardownLeavesNoOrphan() throws {
        let source = FFmpegRTSPVideoSource(
            url: URL(string: "rtsp://192.168.88.1:8554/live")!,
            ffmpegPath: fakeFFmpeg,
            childRecordURL: recordURL
        )
        try source.start()

        let pid = waitForChildPID(source: source, timeout: 2)
        XCTAssertNotNil(pid)
        XCTAssertEqual(FFmpegLifecycle.recordedChildAliveCount(recordURL: recordURL), 1)

        // Exactly one live recorded child.
        XCTAssertTrue(FFmpegLifecycle.recordMatchesLiveProcess(FFmpegLifecycle.loadChildRecord(from: recordURL)!))

        source.stopAndWaitForChild()
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(FFmpegLifecycle.recordedChildAliveCount(recordURL: recordURL), 0)
        if let pid {
            XCTAssertNotEqual(0, Darwin.kill(pid, 0)) // ESRCH expected
        }
    }

    func testStallTimeoutTriggersRestartPathWithoutOrphan() throws {
        setenv("FAKE_FFMPEG_STALL_AFTER", "1", 1)
        setenv("FAKE_FFMPEG_FRAMES", "5", 1)

        let source = FFmpegRTSPVideoSource(
            ffmpegPath: fakeFFmpeg,
            childRecordURL: recordURL
        )
        var failures: [String] = []
        let delegate = FailRecorder { failures.append($0) }
        source.delegate = delegate
        try source.start()
        _ = waitForChildPID(source: source, timeout: 2)

        // Wait for stall (~0.8s) + reconnect scheduling message.
        let deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline, failures.isEmpty {
            Thread.sleep(forTimeInterval: 0.05)
        }
        XCTAssertFalse(failures.isEmpty, "expected stall/reconnect failure")
        XCTAssertTrue(
            failures.contains(where: { $0.contains("stall") || $0.contains("reconnect") || $0.contains("timeout") }),
            failures.joined(separator: " | ")
        )

        source.stopAndWaitForChild()
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(FFmpegLifecycle.recordedChildAliveCount(recordURL: recordURL), 0)
    }

    func testSIGKILLFallbackWhenChildIgnoresSIGTERM() throws {
        setenv("FAKE_FFMPEG_IGNORE_TERM", "1", 1)
        setenv("FAKE_FFMPEG_FRAMES", "1", 1)

        let source = FFmpegRTSPVideoSource(
            ffmpegPath: fakeFFmpeg,
            childRecordURL: recordURL
        )
        try source.start()
        let pid = waitForChildPID(source: source, timeout: 2)
        XCTAssertNotNil(pid)

        let started = Date()
        source.stopAndWaitForChild()
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertGreaterThanOrEqual(elapsed, 0.35, "should wait grace before SIGKILL")
        if let pid {
            XCTAssertNotEqual(0, Darwin.kill(pid, 0))
        }
        XCTAssertEqual(FFmpegLifecycle.recordedChildAliveCount(recordURL: recordURL), 0)
    }

    func testChildRecordRejectsWrongPathOrStart() {
        let record = FFmpegLifecycle.ChildRecord(pid: 1, path: "/no/such/ffmpeg", startSec: 1)
        XCTAssertFalse(FFmpegLifecycle.recordMatchesLiveProcess(record))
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

