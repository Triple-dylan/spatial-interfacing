import CoreGraphics
import Foundation

/// Layout helpers for mirrored video layers.
///
/// NSView-backed CALayers default `anchorPoint` to `(0,0)`. Combining that with
/// `scaleX = -1` (or a translate-then-scale affine) pushes the frame off-screen —
/// the black window Dylan hit at 42161be. Correct layout uses anchor `(0.5, 0.5)`
/// centered on the view bounds with an optional horizontal flip.
public enum MirrorGeometry: Sendable {
    public struct LayerLayout: Sendable {
        public var bounds: CGRect
        public var position: CGPoint
        public var anchorPoint: CGPoint
        public var affineTransform: CGAffineTransform

        public init(
            bounds: CGRect,
            position: CGPoint,
            anchorPoint: CGPoint,
            affineTransform: CGAffineTransform
        ) {
            self.bounds = bounds
            self.position = position
            self.anchorPoint = anchorPoint
            self.affineTransform = affineTransform
        }
    }

    /// Layout for an `AVSampleBufferDisplayLayer` (or CALayer) filling `viewBounds`.
    public static func displayLayerLayout(viewBounds: CGRect, mirrored: Bool) -> LayerLayout {
        let size = viewBounds.size
        return LayerLayout(
            bounds: CGRect(origin: .zero, size: size),
            position: CGPoint(x: viewBounds.midX, y: viewBounds.midY),
            anchorPoint: CGPoint(x: 0.5, y: 0.5),
            affineTransform: mirrored
                ? CGAffineTransform(scaleX: -1, y: 1)
                : .identity
        )
    }

    /// Maps a point in unmirrored layer-local coordinates through the mirror transform
    /// into the parent view's coordinate space (origin top-left for AppKit views that
    /// flip geometry is handled by the host; this is pure 2D math for tests).
    public static func mapLocalPoint(
        _ point: CGPoint,
        viewBounds: CGRect,
        mirrored: Bool
    ) -> CGPoint {
        let layout = displayLayerLayout(viewBounds: viewBounds, mirrored: mirrored)
        // Local point relative to layer bounds origin; convert via anchor-centered transform.
        let ax = layout.anchorPoint.x * layout.bounds.width
        let ay = layout.anchorPoint.y * layout.bounds.height
        let centered = CGPoint(x: point.x - ax, y: point.y - ay)
        let flipped = centered.applying(layout.affineTransform)
        return CGPoint(
            x: layout.position.x + flipped.x,
            y: layout.position.y + flipped.y
        )
    }

    /// Axis-aligned bounding box of the mirrored layer in parent coordinates.
    public static func mirroredContentFrame(viewBounds: CGRect, mirrored: Bool) -> CGRect {
        let corners = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: viewBounds.width, y: 0),
            CGPoint(x: 0, y: viewBounds.height),
            CGPoint(x: viewBounds.width, y: viewBounds.height),
        ].map { mapLocalPoint($0, viewBounds: viewBounds, mirrored: mirrored) }
        let xs = corners.map(\.x)
        let ys = corners.map(\.y)
        let minX = xs.min() ?? 0
        let maxX = xs.max() ?? 0
        let minY = ys.min() ?? 0
        let maxY = ys.max() ?? 0
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}
