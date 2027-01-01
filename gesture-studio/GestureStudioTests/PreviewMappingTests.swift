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
        // 16:9 is wider than 16:10. Aspect-fill scales by height (800/1080)
        // and crops the sides: width = 1920 * 800/1080 = 12800/9 ≈ 1422.222,
        // x = (1280 - 1422.222)/2 ≈ -71.111, y = 0, height = 800.
        let scale = 800.0 / 1080.0
        let expectedW = 1920.0 * scale
        let expectedX = (1280.0 - expectedW) * 0.5
        XCTAssertEqual(content.x, expectedX, accuracy: 0.05)
        XCTAssertEqual(content.y, 0, accuracy: 0.05)
        XCTAssertEqual(content.w, expectedW, accuracy: 0.05)
        XCTAssertEqual(content.h, 800, accuracy: 0.05)
        XCTAssertLessThan(content.x, 0)
        XCTAssertGreaterThan(content.w, 1280)

        // Center of video → center of view.
        let center = PreviewMapping.captureDevicePointToView(
            Vec2(0.5, 0.5), videoSize: video, viewSize: view, mirrored: false
        )
        XCTAssertEqual(center.x, 640, accuracy: 0.5)
        XCTAssertEqual(center.y, 400, accuracy: 0.5)

        // Known interior point: capture (0.25, 0.5) lands on the displayed pixel
        // content.x + 0.25 * content.w, y = 400.
        let quarter = PreviewMapping.captureDevicePointToView(
            Vec2(0.25, 0.5), videoSize: video, viewSize: view, mirrored: false
        )
        XCTAssertEqual(quarter.x, expectedX + 0.25 * expectedW, accuracy: 0.05)
        XCTAssertEqual(quarter.y, 400, accuracy: 0.05)

        // Cropped left edge of the capture frame sits left of the view.
        let left = PreviewMapping.captureDevicePointToView(
            Vec2(0.0, 0.5), videoSize: video, viewSize: view, mirrored: false
        )
        XCTAssertEqual(left.x, expectedX, accuracy: 0.05)
        XCTAssertEqual(left.y, 400, accuracy: 0.05)

        // Mirrored: left capture goes to the right edge of the filled content.
        let leftMirrored = PreviewMapping.captureDevicePointToView(
            Vec2(0.0, 0.5), videoSize: video, viewSize: view, mirrored: true
        )
        XCTAssertEqual(leftMirrored.x, expectedX + expectedW, accuracy: 0.05)
        XCTAssertEqual(leftMirrored.y, 400, accuracy: 0.05)

        // Mirrored interior point is the horizontal flip of the unmirrored one
        // around the view center.
        let quarterMirrored = PreviewMapping.captureDevicePointToView(
            Vec2(0.25, 0.5), videoSize: video, viewSize: view, mirrored: true
        )
        XCTAssertEqual(quarterMirrored.x, expectedX + 0.75 * expectedW, accuracy: 0.05)
    }

    func testAspectFill4by3Into16x10() {
        let video = Vec2(1440, 1080) // 4:3
        let view = Vec2(1280, 800)   // 16:10
        let content = PreviewMapping.aspectFillContentRect(videoSize: video, viewSize: view)
        // 4:3 is taller relative to 16:10? 1.333 vs 1.6 → video narrower → crop top/bottom.
        XCTAssertEqual(content.x, 0, accuracy: 0.1)
        XCTAssertLessThan(content.y, 0)
        XCTAssertEqual(content.w, 1280, accuracy: 0.1)

        // Known point: capture (0.5, 0.25) → view (640, content.y + 0.25 * content.h).
        let quarter = PreviewMapping.captureDevicePointToView(
            Vec2(0.5, 0.25), videoSize: video, viewSize: view, mirrored: false
        )
        XCTAssertEqual(quarter.x, 640, accuracy: 0.05)
        XCTAssertEqual(quarter.y, content.y + 0.25 * content.h, accuracy: 0.05)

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
