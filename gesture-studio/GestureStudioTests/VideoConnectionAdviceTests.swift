import XCTest
@testable import GestureStudio

final class VideoConnectionAdviceTests: XCTestCase {
    func testConnectionRefusedMeansStreamingIsOff() {
        let err = """
        ffmpeg exited 195: [tcp @ 0x7b2704c000] Connection to tcp://192.168.88.1:8554?timeout=3000000 failed: Connection refused
        Error opening input file rtsp://192.168.88.1:8554/live.
        """
        let advice = VideoConnectionAdvice.classify(err)
        XCTAssertEqual(advice, .streamingOff)
        XCTAssertTrue(advice.keepsPolling)
        XCTAssertTrue(advice.message?.contains("RTSP Streaming ON") ?? false)
    }

    func testUnreachableCamera() {
        XCTAssertEqual(VideoConnectionAdvice.classify("failed: No route to host"), .cameraUnreachable)
        XCTAssertEqual(VideoConnectionAdvice.classify("Operation timed out"), .cameraUnreachable)
        XCTAssertTrue(VideoConnectionAdvice.cameraUnreachable.keepsPolling)
    }

    func testOtherErrorsUseTheNormalRetryLimit() {
        let advice = VideoConnectionAdvice.classify("video stall: no frame for 3s")
        XCTAssertEqual(advice, .other)
        XCTAssertFalse(advice.keepsPolling)
        XCTAssertNil(advice.message)
    }
}
