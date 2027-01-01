import AVFoundation
import CoreVideo
import Foundation

/// Abstraction over live video (AVCapture fallback or HuskyLens ffmpeg RTSP).
public protocol FrameSource: AnyObject {
    var isRunning: Bool { get }
    var deviceName: String { get }
    /// Preview layer for zero-copy display when available (AVCapture). Nil for network sources.
    var previewLayer: AVCaptureVideoPreviewLayer? { get }
    func start() throws
    func stop()
    func setMirrored(_ mirrored: Bool)
}

public protocol FrameSourceDelegate: AnyObject {
    func frameSource(_ source: FrameSource, didOutput sampleBuffer: CMSampleBuffer, orientation: CGImagePropertyOrientation)
    func frameSource(_ source: FrameSource, didFail error: Error)
}

public enum FrameSourceError: Error, LocalizedError {
    case notImplemented(String)
    case noCamera
    case denied

    public var errorDescription: String? {
        switch self {
        case .notImplemented(let msg): return msg
        case .noCamera: return "No camera is available."
        case .denied: return "Camera access is denied or restricted."
        }
    }
}

public enum InputSourceMode: String, CaseIterable, Identifiable, Sendable {
    case huskyLens = "HuskyLens 2"
    case faceTimeVision = "FaceTime + Vision (fallback)"
    case replay = "JSONL Replay"
    case devFile = "Dev File (mp4/h264)"

    public var id: String { rawValue }
}
