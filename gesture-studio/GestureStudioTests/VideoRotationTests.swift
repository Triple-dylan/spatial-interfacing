import XCTest
@testable import GestureStudio

final class VideoRotationTests: XCTestCase {
    func testQuarterTurnSwapsSizeAndAddsFilter() {
        let args = FFmpegLifecycle.ffmpegArguments(
            input: .rtsp(URL(string: "rtsp://192.168.88.1:8554/live")!),
            rotation: .clockwise90
        )
        XCTAssertTrue(args.contains("-vf"))
        XCTAssertTrue(args.contains("transpose=clock"))
        XCTAssertTrue(args.contains("720x1280"))
        let plain = FFmpegLifecycle.ffmpegArguments(input: .rtsp(URL(string: "rtsp://192.168.88.1:8554/live")!))
        XCTAssertFalse(plain.contains("-vf"))
        XCTAssertTrue(plain.contains("1280x720"))
    }

    func testPointsTurnWithThePicture() {
        // Top-left corner of the camera picture.
        let p = Vec2(0, 0)
        XCTAssertEqual(VideoRotation.clockwise90.rotateNormalized(p), Vec2(1, 0), "goes to top-right")
        XCTAssertEqual(VideoRotation.upsideDown.rotateNormalized(p), Vec2(1, 1), "goes to bottom-right")
        XCTAssertEqual(VideoRotation.counterClockwise90.rotateNormalized(p), Vec2(0, 1), "goes to bottom-left")
        XCTAssertEqual(VideoRotation.none.rotateNormalized(Vec2(0.3, 0.7)), Vec2(0.3, 0.7))
    }

    func testCyclesThroughAllTurns() {
        var r = VideoRotation.none
        var seen: [Int] = []
        for _ in 0..<4 { seen.append(r.degrees); r = r.next }
        XCTAssertEqual(seen, [0, 90, 180, 270])
        XCTAssertEqual(r, .none)
    }
}
