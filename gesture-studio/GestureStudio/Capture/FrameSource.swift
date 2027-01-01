import AVFoundation
import CoreVideo
import Foundation

/// Abstraction over live video so a HuskyLens 2 RTSP source can be plugged in later.
public protocol FrameSource: AnyObject {
    var isRunning: Bool { get }
    var deviceName: String { get }
    /// Preview layer for zero-copy display when available (AVCapture). Nil for network stubs.
    var previewLayer: AVCaptureVideoPreviewLayer? { get }
    func start() throws
    func stop()
    func setMirrored(_ mirrored: Bool)
}

public protocol FrameSourceDelegate: AnyObject {
    func frameSource(_ source: FrameSource, didOutput sampleBuffer: CMSampleBuffer, orientation: CGImagePropertyOrientation)
    func frameSource(_ source: FrameSource, didFail error: Error)
}

/// Extension point for HuskyLens 2 Wi-Fi RTSP (`rtsp://<ip>:8554/live`).
/// Not implemented yet — keeps the FrameSource seam obvious.
public final class HuskyLensRTSPFrameSource: FrameSource {
    public let url: URL
    public private(set) var isRunning = false
    public var deviceName: String { "HuskyLens 2 (RTSP stub)" }
    public var previewLayer: AVCaptureVideoPreviewLayer? { nil }
    public weak var delegate: FrameSourceDelegate?

    public init(url: URL) {
        self.url = url
    }

    public func start() throws {
        // Intentionally unimplemented. Wire FFmpeg/VideoToolbox decode here later.
        isRunning = true
        throw FrameSourceError.notImplemented(
            "HuskyLens RTSP source is a stub. Connect via FrameSource when ready: \(url.absoluteString)"
        )
    }

    public func stop() { isRunning = false }
    public func setMirrored(_ mirrored: Bool) { _ = mirrored }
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
