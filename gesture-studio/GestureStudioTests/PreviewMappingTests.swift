import XCTest
@testable import GestureStudio

final class PreviewMappingTests: XCTestCase {
    func testVisionToCaptureFlipsY() {
        let p = PreviewMapping.visionToCaptureDevice(Vec2(0.25, 0.20))
        XCTAssertEqual(p.x, 0.25, accuracy: 1e-9)
        XCTAssertEqual(p.y, 0.80, accuracy: 1e-9)
    }

    func testAspectFill1920x1080Into1280x800() {
        let video = Vec2(1920, 1080)
        let view = Vec2(1280, 800)
        let content = PreviewMapping.aspectFillContentRect(videoSize: video, viewSize: view)
        // 16:9 into 16:10 → crop top/bottom (scaled height > view height).
        XCTAssertEqual(content.x, 0, accuracy: 0.1)
        XCTAssertLessThan(content.y, 0)
        XCTAssertEqual(content.w, 1280, accuracy: 0.1)
        XCTAssertGreaterThan(content.h, 800)

        // Center of video → center of view.
        let center = PreviewMapping.captureDevicePointToView(
            Vec2(0.5, 0.5), videoSize: video, viewSize: view, mirrored: false
        )
        XCTAssertEqual(center.x, 640, accuracy: 0.5)
        XCTAssertEqual(center.y, 400, accuracy: 0.5)

        // Known point: left-center of capture (0, 0.5) maps to left edge of content.
        let left = PreviewMapping.captureDevicePointToView(
            Vec2(0.0, 0.5), videoSize: video, viewSize: view, mirrored: false
        )
        XCTAssertEqual(left.x, content.x, accuracy: 0.5)
        XCTAssertEqual(left.y, 400, accuracy: 0.5)

        // Mirrored: left capture goes to right of content.
        let leftMirrored = PreviewMapping.captureDevicePointToView(
            Vec2(0.0, 0.5), videoSize: video, viewSize: view, mirrored: true
        )
        XCTAssertEqual(leftMirrored.x, content.x + content.w, accuracy: 0.5)
    }

    func testAspectFill4by3Into16x10() {
        let video = Vec2(1440, 1080) // 4:3
        let view = Vec2(1280, 800)   // 16:10
        let content = PreviewMapping.aspectFillContentRect(videoSize: video, viewSize: view)
        // 4:3 is taller relative to 16:10? 1.333 vs 1.6 → video narrower → crop top/bottom.
        XCTAssertEqual(content.x, 0, accuracy: 0.1)
        XCTAssertLessThan(content.y, 0)
        XCTAssertEqual(content.w, 1280, accuracy: 0.1)

        let topCenter = PreviewMapping.captureDevicePointToView(
            Vec2(0.5, 0.0), videoSize: video, viewSize: view, mirrored: false
        )
        XCTAssertEqual(topCenter.x, 640, accuracy: 0.5)
        XCTAssertEqual(topCenter.y, content.y, accuracy: 0.5)

        let bottomRight = PreviewMapping.captureDevicePointToView(
            Vec2(1.0, 1.0), videoSize: video, viewSize: view, mirrored: false
        )
        XCTAssertEqual(bottomRight.x, content.x + content.w, accuracy: 0.5)
        XCTAssertEqual(bottomRight.y, content.y + content.h, accuracy: 0.5)
    }

    func testXrayCropIsRegionNotWholeFrame() {
        let video = Vec2(1920, 1080)
        let view = Vec2(1280, 800)
        let window = CGRectLike(x: 400, y: 200, w: 320, h: 240)
        let crop = PreviewMapping.xrayVideoCrop(
            windowRect: window, videoSize: video, viewSize: view, mirrored: true
        )
        XCTAssertNotNil(crop)
        // Must be a partial crop, not the entire 0…1 frame.
        XCTAssertLessThan(crop!.w, 0.999)
        XCTAssertLessThan(crop!.h, 0.999)
        XCTAssertGreaterThan(crop!.w, 0.05)
        XCTAssertGreaterThan(crop!.h, 0.05)

        // Round-trip: window center maps into crop.
        let centerCapture = PreviewMapping.viewPointToCaptureDevice(
            window.center, videoSize: video, viewSize: view, mirrored: true
        )
        XCTAssertNotNil(centerCapture)
        XCTAssertTrue(Geometry.pointInRect(centerCapture!, crop!))
    }
}
