import XCTest
@testable import GestureStudio

final class XRayCropTests: XCTestCase {
    func testCropMatchesWindowOnAspectFilledVideo() {
        // 1280x720 video filling a 1280x720 view: crop is the window's share of the frame.
        let crop = XRayRenderer.clampedCrop(
            windowRect: CGRectLike(x: 320, y: 180, w: 640, h: 360),
            videoSize: Vec2(1280, 720),
            viewSize: Vec2(1280, 720),
            mirrored: false
        )
        XCTAssertNotNil(crop)
        XCTAssertEqual(crop!.x, 0.25, accuracy: 0.001)
        XCTAssertEqual(crop!.y, 0.25, accuracy: 0.001)
        XCTAssertEqual(crop!.w, 0.5, accuracy: 0.001)
        XCTAssertEqual(crop!.h, 0.5, accuracy: 0.001)
    }

    func testMirroredCropComesFromTheOtherSide() {
        let crop = XRayRenderer.clampedCrop(
            windowRect: CGRectLike(x: 0, y: 0, w: 320, h: 720),
            videoSize: Vec2(1280, 720),
            viewSize: Vec2(1280, 720),
            mirrored: true
        )
        XCTAssertEqual(crop!.x, 0.75, accuracy: 0.001)
        XCTAssertEqual(crop!.w, 0.25, accuracy: 0.001)
    }

    func testWindowPartlyOffScreenIsClamped() {
        let crop = XRayRenderer.clampedCrop(
            windowRect: CGRectLike(x: 1100, y: 600, w: 400, h: 400),
            videoSize: Vec2(1280, 720),
            viewSize: Vec2(1280, 720),
            mirrored: false
        )
        XCTAssertNotNil(crop)
        XCTAssertLessThanOrEqual(crop!.x + crop!.w, 1.0001)
        XCTAssertLessThanOrEqual(crop!.y + crop!.h, 1.0001)
    }
}
