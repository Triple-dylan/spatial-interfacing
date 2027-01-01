import AVFoundation
import Foundation

/// AVFoundation capture with best ≥30 fps format (prefer 1920×1080 @ 60, else 30).
/// Capture state is confined to `sessionQueue`; `isRunning` is only written on main.
public final class AVCaptureFrameSource: NSObject, FrameSource, @unchecked Sendable {
    public weak var delegate: FrameSourceDelegate?

    public private(set) var isRunning = false
    public private(set) var deviceName: String = "Camera"
    public private(set) var deviceID: String = ""
    public let previewLayer: AVCaptureVideoPreviewLayer?

    private let session = AVCaptureSession()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let sessionQueue = DispatchQueue(label: "com.dylandahl.gesturestudio.capture")
    private let visionQueue = DispatchQueue(label: "com.dylandahl.gesturestudio.frames")
    private var currentDevice: AVCaptureDevice?
    private var mirrored = true

    public static let preferredDeviceKey = "GestureStudio.preferredCameraID"

    public override init() {
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        self.previewLayer = layer
        super.init()
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ]
        videoOutput.setSampleBufferDelegate(self, queue: visionQueue)
    }

    public static func availableDevices() -> [AVCaptureDevice] {
        var types: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera, .external]
        types.append(.continuityCamera)
        types.append(.deskViewCamera)
        return AVCaptureDevice.DiscoverySession(
            deviceTypes: types,
            mediaType: .video,
            position: .unspecified
        ).devices
    }

    public static func preferredDevice() -> AVCaptureDevice? {
        let devices = availableDevices()
        if let saved = UserDefaults.standard.string(forKey: preferredDeviceKey),
           let match = devices.first(where: { $0.uniqueID == saved }) {
            return match
        }
        // Prefer Continuity Camera (e.g. "Papi Camera"), else built-in.
        if let continuity = devices.first(where: { $0.deviceType == .continuityCamera }) {
            return continuity
        }
        if let named = devices.first(where: { $0.localizedName.localizedCaseInsensitiveContains("papi") }) {
            return named
        }
        return devices.first(where: { $0.deviceType == .builtInWideAngleCamera }) ?? devices.first
    }

    public func selectDevice(_ device: AVCaptureDevice) throws {
        UserDefaults.standard.set(device.uniqueID, forKey: Self.preferredDeviceKey)
        try configure(device: device)
    }

    public func start() throws {
        guard CameraPermission.currentAccess() == .authorized
                || CameraPermission.currentAccess() == .notDetermined else {
            throw FrameSourceError.denied
        }
        if currentDevice == nil {
            guard let device = Self.preferredDevice() else { throw FrameSourceError.noCamera }
            try configure(device: device)
        }
        sessionQueue.async { [weak self] in
            self?.session.startRunning()
            DispatchQueue.main.async { self?.isRunning = true }
        }
    }

    public func stop() {
        sessionQueue.async { [weak self] in
            self?.session.stopRunning()
            DispatchQueue.main.async { self?.isRunning = false }
        }
    }

    public func setMirrored(_ mirrored: Bool) {
        self.mirrored = mirrored
        if let connection = previewLayer?.connection {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = mirrored
        }
    }

    private func configure(device: AVCaptureDevice) throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        for input in session.inputs {
            session.removeInput(input)
        }
        if session.outputs.contains(videoOutput) {
            session.removeOutput(videoOutput)
        }

        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { throw FrameSourceError.noCamera }
        session.addInput(input)
        guard session.canAddOutput(videoOutput) else { throw FrameSourceError.noCamera }
        session.addOutput(videoOutput)

        try Self.selectBestFormat(for: device)
        currentDevice = device
        deviceName = device.localizedName
        deviceID = device.uniqueID

        if let connection = videoOutput.connection(with: .video) {
            connection.automaticallyAdjustsVideoMirroring = false
            if connection.isVideoMirroringSupported {
                connection.isVideoMirrored = false // mirror only at preview; Vision gets unmirrored buffer
            }
        }
        setMirrored(mirrored)
    }

    /// Prefer 1920×1080 @ 60, else 1080p30, else highest ≥30 fps.
    public static func selectBestFormat(for device: AVCaptureDevice) throws {
        let formats = device.formats
        func dims(_ f: AVCaptureDevice.Format) -> CMVideoDimensions {
            CMVideoFormatDescriptionGetDimensions(f.formatDescription)
        }
        func maxFPS(_ f: AVCaptureDevice.Format) -> Double {
            f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
        }

        let ranked = formats.sorted { a, b in
            let da = dims(a), db = dims(b)
            let score: (CMVideoDimensions, Double) -> Double = { d, fps in
                var s = Double(d.width * d.height)
                if d.width == 1920 && d.height == 1080 { s += 1_000_000_000 }
                if fps >= 60 { s += 50_000_000 }
                else if fps >= 30 { s += 10_000_000 }
                return s
            }
            return score(da, maxFPS(a)) > score(db, maxFPS(b))
        }

        guard let best = ranked.first(where: { maxFPS($0) >= 30 }) ?? ranked.first else {
            return
        }
        try device.lockForConfiguration()
        device.activeFormat = best
        let fps = min(60.0, maxFPS(best))
        let duration = CMTime(value: 1, timescale: CMTimeScale(fps))
        device.activeVideoMinFrameDuration = duration
        device.activeVideoMaxFrameDuration = duration
        device.unlockForConfiguration()
    }
}

extension AVCaptureFrameSource: AVCaptureVideoDataOutputSampleBufferDelegate {
    public func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let orientation = CGImagePropertyOrientation.up
        delegate?.frameSource(self, didOutput: sampleBuffer, orientation: orientation)
    }
}
