import XCTest
@testable import GestureStudio

final class MirrorGeometryTests: XCTestCase {
    func testMirroredLayoutUsesCenterAnchor() {
        let bounds = CGRect(x: 0, y: 0, width: 1280, height: 720)
        let layout = MirrorGeometry.displayLayerLayout(viewBounds: bounds, mirrored: true)
        XCTAssertEqual(layout.anchorPoint.x, 0.5, accuracy: 1e-9)
        XCTAssertEqual(layout.anchorPoint.y, 0.5, accuracy: 1e-9)
        XCTAssertEqual(layout.position.x, bounds.midX, accuracy: 1e-9)
        XCTAssertEqual(layout.position.y, bounds.midY, accuracy: 1e-9)
        XCTAssertEqual(layout.affineTransform.a, -1, accuracy: 1e-9)
        XCTAssertEqual(layout.affineTransform.d, 1, accuracy: 1e-9)
    }

    func testMirroredContentStaysInsideViewBounds() {
        let bounds = CGRect(x: 0, y: 0, width: 1280, height: 720)
        let frame = MirrorGeometry.mirroredContentFrame(viewBounds: bounds, mirrored: true)
        // With anchor 0.5,0.5 and scaleX -1 the frame must still cover the view —
        // not translate off to x∈[-w,0] the way anchor (0,0) + scaleX -1 does.
        XCTAssertEqual(frame.origin.x, 0, accuracy: 0.5)
        XCTAssertEqual(frame.origin.y, 0, accuracy: 0.5)
        XCTAssertEqual(frame.width, bounds.width, accuracy: 0.5)
        XCTAssertEqual(frame.height, bounds.height, accuracy: 0.5)
    }

    func testUnmirroredIdentityKeepsCorners() {
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
        let layout = MirrorGeometry.displayLayerLayout(viewBounds: bounds, mirrored: false)
        XCTAssertEqual(layout.affineTransform.a, 1, accuracy: 1e-9)
        XCTAssertEqual(layout.affineTransform.d, 1, accuracy: 1e-9)
        let tl = MirrorGeometry.mapLocalPoint(.zero, viewBounds: bounds, mirrored: false)
        XCTAssertEqual(tl.x, 0, accuracy: 0.5)
        XCTAssertEqual(tl.y, 0, accuracy: 0.5)
    }

    func testMirrorFlipsHorizontalLocalPoints() {
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 40)
        let left = MirrorGeometry.mapLocalPoint(CGPoint(x: 0, y: 20), viewBounds: bounds, mirrored: true)
        let right = MirrorGeometry.mapLocalPoint(CGPoint(x: 100, y: 20), viewBounds: bounds, mirrored: true)
        XCTAssertEqual(left.x, 100, accuracy: 0.5)
        XCTAssertEqual(right.x, 0, accuracy: 0.5)
        XCTAssertEqual(left.y, 20, accuracy: 0.5)
    }

    /// Documents the bad 42161be geometry: anchor (0,0) + scaleX -1 leaves the view.
    func testLegacyAnchorZeroScaleNegXLeavesView() {
        let bounds = CGRect(x: 0, y: 0, width: 1280, height: 720)
        // Simulate old bug: transform around (0,0).
        let corners = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: bounds.width, y: 0),
            CGPoint(x: 0, y: bounds.height),
            CGPoint(x: bounds.width, y: bounds.height),
        ].map { p -> CGPoint in
            var t = CGAffineTransform.identity
            t = t.scaledBy(x: -1, y: 1)
            return p.applying(t)
        }
        let minX = corners.map(\.x).min()!
        XCTAssertLessThan(minX, -0.5, "legacy scaleX -1 at anchor 0,0 goes off-screen")
    }
}
