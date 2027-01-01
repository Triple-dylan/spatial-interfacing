import Foundation

/// Turns ffmpeg's RTSP errors into plain steps for the HuskyLens 2.
///
/// DFRobot's streaming guide: RTSP is off until you turn on
/// Video Streaming → RTSP Streaming on the camera, and the stream only runs
/// while a model (Hand Recognition) is open. With RTSP off, nothing listens on
/// 192.168.88.1:8554, so ffmpeg reports "Connection refused".
public enum VideoConnectionAdvice: Equatable, Sendable {
    /// Camera is reachable but its RTSP server is off (or no model is open).
    case streamingOff
    /// Camera is not reachable over the USB-C network at all.
    case cameraUnreachable
    /// Anything else: counts toward the normal retry limit.
    case other

    public static func classify(_ ffmpegError: String) -> VideoConnectionAdvice {
        let text = ffmpegError.lowercased()
        if text.contains("connection refused") {
            return .streamingOff
        }
        let unreachable = [
            "no route to host",
            "network is unreachable",
            "host is down",
            "connection timed out",
            "operation timed out",
        ]
        if unreachable.contains(where: { text.contains($0) }) {
            return .cameraUnreachable
        }
        return .other
    }

    /// Setup problems the person fixes on the camera; keep checking instead of giving up.
    public var keepsPolling: Bool { self != .other }

    /// Seconds between checks while waiting for the person to fix the setup.
    public static let pollSeconds: TimeInterval = 3

    public var message: String? {
        switch self {
        case .streamingOff:
            return "HuskyLens video is off. On the camera: swipe to Video Streaming, turn RTSP Streaming ON "
                + "(WebRTC off), then open Hand Recognition. Checking again every few seconds."
        case .cameraUnreachable:
            return "Can't reach the HuskyLens at 192.168.88.1. Check the USB-C cable and that the Mac "
                + "shows the HuskyLens network. Checking again every few seconds."
        case .other:
            return nil
        }
    }
}
