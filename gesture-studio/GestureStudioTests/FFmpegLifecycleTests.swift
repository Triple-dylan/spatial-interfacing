import XCTest
@testable import GestureStudio

final class FFmpegLifecycleTests: XCTestCase {
    func testRTSPArgsOmitVideotoolboxUseSoftwareThreadsAndTimeouts() {
        let args = FFmpegLifecycle.ffmpegArguments(
            input: .rtsp(URL(string: "rtsp://192.168.88.1:8554/live")!)
        )
        XCTAssertFalse(FFmpegLifecycle.argumentsContainHardwareAccel(args))
        XCTAssertTrue(args.contains("-threads"))
        XCTAssertTrue(args.contains("2"))
        XCTAssertTrue(args.contains("-rtsp_transport"))
        XCTAssertTrue(args.contains("tcp"))
        XCTAssertTrue(args.contains("-timeout"))
        XCTAssertFalse(args.contains("-rw_timeout"))
        XCTAssertTrue(args.contains("rawvideo"))
        XCTAssertTrue(args.contains("bgra"))
        XCTAssertTrue(args.contains("pipe:1"))
        XCTAssertFalse(args.contains(where: { $0.lowercased().contains("videotoolbox") }))
        XCTAssertFalse(args.contains("-hwaccel"))
    }

    func testFileArgsUseRealtimeAndSameRawPath() {
        let url = URL(fileURLWithPath: "/tmp/clip.mp4")
        let args = FFmpegLifecycle.ffmpegArguments(input: .file(url))
        XCTAssertTrue(args.contains("-re"))
        XCTAssertTrue(args.contains(url.path))
        XCTAssertFalse(args.contains("-rtsp_transport"))
        XCTAssertFalse(FFmpegLifecycle.argumentsContainHardwareAccel(args))
    }

    func testRunAndReadStdoutDoesNotDeadlockOnLargeOutput() {
        // Generate >64KB of stdout; old wait-then-read pattern would deadlock.
        let result = FFmpegLifecycle.runAndReadStdout(
            executable: "/bin/bash",
            arguments: ["-c", "head -c 200000 /dev/zero | wc -c"]
        )
        XCTAssertEqual(result.status, 0)
        let text = String(data: result.stdout, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        XCTAssertEqual(text, "200000")
    }

    func testChildRecordRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("gs-record-\(UUID().uuidString).json")
        defer { FFmpegLifecycle.clearChildRecord(at: url) }
        let record = FFmpegLifecycle.ChildRecord(pid: 4242, path: "/opt/homebrew/bin/ffmpeg", startSec: 99)
        FFmpegLifecycle.writeChildRecord(record, to: url)
        XCTAssertEqual(FFmpegLifecycle.loadChildRecord(from: url), record)
    }
}
