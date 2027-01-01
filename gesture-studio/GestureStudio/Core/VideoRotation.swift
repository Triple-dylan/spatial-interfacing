import Foundation

/// Turn the camera picture to match how the camera is mounted.
/// Applied to the video itself (in ffmpeg) and to the camera's hand keypoints,
/// so the picture, the X-ray view and the hand positions all stay lined up.
public enum VideoRotation: Int, CaseIterable, Sendable {
    case none = 0
    case clockwise90 = 90
    case upsideDown = 180
    case counterClockwise90 = 270

    public var degrees: Int { rawValue }

    public var next: VideoRotation {
        let all = Self.allCases
        let idx = all.firstIndex(of: self) ?? 0
        return all[(idx + 1) % all.count]
    }

    /// ffmpeg filter for this turn, or nil for none.
    public var ffmpegFilter: String? {
        switch self {
        case .none: return nil
        case .clockwise90: return "transpose=clock"
        case .upsideDown: return "hflip,vflip"
        case .counterClockwise90: return "transpose=cclock"
        }
    }

    public var swapsSides: Bool { self == .clockwise90 || self == .counterClockwise90 }

    /// Picture size after turning.
    public func outputSize(width: Int, height: Int) -> (width: Int, height: Int) {
        swapsSides ? (height, width) : (width, height)
    }

    /// Turn a normalized point (0...1, top-left origin) the same way as the picture.
    public func rotateNormalized(_ p: Vec2) -> Vec2 {
        switch self {
        case .none: return p
        case .clockwise90: return Vec2(1 - p.y, p.x)
        case .upsideDown: return Vec2(1 - p.x, 1 - p.y)
        case .counterClockwise90: return Vec2(p.y, 1 - p.x)
        }
    }
}
