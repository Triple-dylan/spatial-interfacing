import CoreGraphics
import Foundation

/// Maps between Vision / capture-device / view spaces using the same aspect-fill
/// crop that `AVCaptureVideoPreviewLayer` uses with `.resizeAspectFill`.
public enum PreviewMapping {
    /// Vision normalized point: origin bottom-left, y up.
    /// Capture-device normalized point: origin top-left, y down (AVFoundation).
    public static func visionToCaptureDevice(_ p: Vec2) -> Vec2 {
        Vec2(p.x, 1.0 - p.y)
    }

    /// Aspect-fill content rect of `videoSize` inside `viewSize` (top-left origin).
    public static func aspectFillContentRect(videoSize: Vec2, viewSize: Vec2) -> CGRectLike {
        let vw = max(videoSize.x, 1)
        let vh = max(videoSize.y, 1)
        let sw = max(viewSize.x, 1)
        let sh = max(viewSize.y, 1)
        let videoAspect = vw / vh
        let viewAspect = sw / sh
        if videoAspect > viewAspect {
            // Video wider — crop sides.
            let scaledW = sh * videoAspect
            return CGRectLike(x: (sw - scaledW) * 0.5, y: 0, w: scaledW, h: sh)
        } else {
            // Video taller — crop top/bottom.
            let scaledH = sw / videoAspect
            return CGRectLike(x: 0, y: (sh - scaledH) * 0.5, w: sw, h: scaledH)
        }
    }

    /// Map capture-device normalized point (0…1, top-left) into view pixels with aspect-fill + optional mirror.
    public static func captureDevicePointToView(
        _ capturePoint: Vec2,
        videoSize: Vec2,
        viewSize: Vec2,
        mirrored: Bool
    ) -> Vec2 {
        var nx = Geometry.clamp(capturePoint.x, 0, 1)
        let ny = Geometry.clamp(capturePoint.y, 0, 1)
        if mirrored { nx = 1.0 - nx }
        let content = aspectFillContentRect(videoSize: videoSize, viewSize: viewSize)
        return Vec2(content.x + nx * content.w, content.y + ny * content.h)
    }

    public static func visionPointToView(
        _ visionPoint: Vec2,
        videoSize: Vec2,
        viewSize: Vec2,
        mirrored: Bool
    ) -> Vec2 {
        captureDevicePointToView(
            visionToCaptureDevice(visionPoint),
            videoSize: videoSize,
            viewSize: viewSize,
            mirrored: mirrored
        )
    }

    /// Inverse: view pixel → capture-device normalized (for sampling / x-ray crop).
    public static func viewPointToCaptureDevice(
        _ viewPoint: Vec2,
        videoSize: Vec2,
        viewSize: Vec2,
        mirrored: Bool
    ) -> Vec2? {
        let content = aspectFillContentRect(videoSize: videoSize, viewSize: viewSize)
        guard content.w > 0, content.h > 0 else { return nil }
        var nx = (viewPoint.x - content.x) / content.w
        let ny = (viewPoint.y - content.y) / content.h
        if nx < 0 || nx > 1 || ny < 0 || ny > 1 { return nil }
        if mirrored { nx = 1.0 - nx }
        return Vec2(nx, ny)
    }

    /// Normalized crop of the video frame that appears under `windowRect` on screen.
    /// Uses the same aspect-fill + mirror transform as the preview — never squashes the whole frame.
    public static func xrayVideoCrop(
        windowRect: CGRectLike,
        videoSize: Vec2,
        viewSize: Vec2,
        mirrored: Bool
    ) -> CGRectLike? {
        guard let tl = viewPointToCaptureDevice(
            Vec2(windowRect.minX, windowRect.minY),
            videoSize: videoSize, viewSize: viewSize, mirrored: mirrored
        ),
        let br = viewPointToCaptureDevice(
            Vec2(windowRect.maxX, windowRect.maxY),
            videoSize: videoSize, viewSize: viewSize, mirrored: mirrored
        ) else {
            return nil
        }
        // After optional mirror, tl.x/br.x may be swapped in capture space.
        let x0 = min(tl.x, br.x)
        let x1 = max(tl.x, br.x)
        let y0 = min(tl.y, br.y)
        let y1 = max(tl.y, br.y)
        return CGRectLike(x: x0, y: y0, w: x1 - x0, h: y1 - y0)
    }
}
