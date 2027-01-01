import XCTest
@testable import GestureStudio

final class FFmpegLifecycleTests: XCTestCase {
    func testRTSPArgsOmitVideotoolboxAndUseSoftwareThreads() {
        let args = FFmpegLifecycle.ffmpegArguments(
            input: .rtsp(URL(string: "rtsp://192.168.88.1:8554/live")!)
        )
        XCTAssertFalse(FFmpegLifecycle.argumentsContainHardwareAccel(args))
        XCTAssertTrue(args.contains("-threads"))
        XCTAssertTrue(args.contains("2"))
        XCTAssertTrue(args.contains("-rtsp_transport"))
        XCTAssertTrue(args.contains("tcp"))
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

    func testParseProcessListFindsHuskyFFmpeg() {
        let text = """
          111 /opt/homebrew/bin/ffmpeg -i rtsp://192.168.88.1:8554/live pipe:1
          222 /usr/bin/vim notes.txt
          333 /opt/homebrew/bin/ffmpeg -i rtsp://10.0.0.1/live pipe:1
        """
        let rows = FFmpegLifecycle.parseProcessList(text)
        let husky = FFmpegLifecycle.huskyFFmpegRows(in: rows)
        XCTAssertEqual(husky.map(\.pid), [111])
        XCTAssertTrue(husky[0].looksLikeHuskyFFmpeg)
    }

    func testExcludingPIDSkipsLiveChild() {
        let rows = [
            FFmpegLifecycle.ProcessRow(pid: 10, args: "ffmpeg -i rtsp://192.168.88.1:8554/live"),
            FFmpegLifecycle.ProcessRow(pid: 11, args: "ffmpeg -i rtsp://192.168.88.1:8554/live"),
        ]
        let filtered = FFmpegLifecycle.huskyFFmpegRows(in: rows, excludingPID: 10)
        XCTAssertEqual(filtered.map(\.pid), [11])
    }
}
