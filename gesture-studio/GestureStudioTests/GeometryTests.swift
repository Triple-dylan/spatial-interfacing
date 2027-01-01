import XCTest
@testable import GestureStudio

final class GeometryTests: XCTestCase {
    func testSegmentsIntersectAndPluckCrossing() {
        XCTAssertTrue(Geometry.segmentsIntersect(Vec2(0, 0), Vec2(10, 0), Vec2(5, -5), Vec2(5, 5)))
        XCTAssertFalse(Geometry.segmentsIntersect(Vec2(0, 0), Vec2(10, 0), Vec2(0, 1), Vec2(10, 1)))
        XCTAssertTrue(Geometry.fingertipCrossesString(
            prevTip: Vec2(100, 100), tip: Vec2(200, 200),
            stringA: Vec2(100, 200), stringB: Vec2(200, 100)
        ))
        XCTAssertFalse(Geometry.fingertipCrossesString(
            prevTip: Vec2(100, 100), tip: Vec2(100, 100),
            stringA: Vec2(0, 0), stringB: Vec2(50, 50)
        ))
        XCTAssertFalse(Geometry.fingertipCrossesString(
            prevTip: Vec2(0, 0), tip: Vec2(10, 0),
            stringA: Vec2(20, -5), stringB: Vec2(20, 5)
        ))
    }

    func testTrashZone() {
        let w = 1280.0, h = 800.0
        XCTAssertTrue(Geometry.inTrashZone(Vec2(w - 20, h - 20), width: w, height: h))
        XCTAssertFalse(Geometry.inTrashZone(Vec2(100, 100), width: w, height: h))
        XCTAssertTrue(Geometry.rectHitsTrash(CGRectLike(x: w - 80, y: h - 80, w: 60, h: 60), width: w, height: h))
    }

    func testCornerAndEdgeHit() {
        let rect = CGRectLike(x: 100, y: 100, w: 200, h: 150)
        XCTAssertEqual(Geometry.hitCorner(Vec2(100, 100), rect, threshold: 20), .nw)
        XCTAssertEqual(Geometry.hitCorner(Vec2(300, 250), rect, threshold: 20), .se)
        XCTAssertNil(Geometry.hitCorner(Vec2(200, 175), rect, threshold: 20))
        XCTAssertEqual(Geometry.hitEdge(Vec2(200, 100), rect, threshold: 20), .n)
        let resized = Geometry.resizeRectFromCorner(rect, corner: .se, point: Vec2(400, 300), minSize: 48)
        XCTAssertEqual(resized.w, 300, accuracy: 0.1)
        XCTAssertEqual(resized.h, 200, accuracy: 0.1)
    }
}
