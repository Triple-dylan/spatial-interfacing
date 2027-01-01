import AVFoundation
import CoreVideo
import Foundation

/// Decodes HuskyLens RTSP (`rtsp://192.168.88.1:8554/live`) via an ffmpeg child process
/// into BGRA CVPixelBuffers. AVFoundation cannot play RTSP.
public final class FFmpegRTSPVideoSource: FrameSource, @unchecked Sendable {
    public static let defaultURL = URL(string: "rtsp://192.168.88.1:8554/live")!
    public static let frameWidth = 1280
    public static let frameHeight = 720
    public static let bytesPerPixel = 4
    public static var frameByteCount: Int { frameWidth * frameHeight * bytesPerPixel }

    public weak var delegate: FrameSourceDelegate?
    public weak var pixelDelegate: PixelBufferFrameDelegate?

    public private(set) var isRunning = false
    public var deviceName: String { "HuskyLens 2 RTSP" }
    public var previewLayer: AVCaptureVideoPreviewLayer? { nil }

    public let url: URL
    public let ffmpegPath: String
    private var process: Process?
    private var reader: FileHandle?
    private var readQueue = DispatchQueue(label: "com.dylandahl.gesturestudio.ffmpeg")
    private var mirrored = true
    private var leftover = Data()

    public init(
        url: URL = FFmpegRTSPVideoSource.defaultURL,
        ffmpegPath: String = "/opt/homebrew/bin/ffmpeg"
    ) {
        self.url = url
        self.ffmpegPath = ffmpegPath
    }

    public func start() throws {
        guard !isRunning else { return }
        let path = resolvedFFmpegPath()
        guard FileManager.default.isExecutableFile(atPath: path) else {
            throw FrameSourceError.notImplemented("ffmpeg not found at \(path)")
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = [
            "-hide_banner", "-loglevel", "error",
            "-rtsp_transport", "tcp",
            "-fflags", "nobuffer",
            "-flags", "low_delay",
            "-hwaccel", "videotoolbox",
            "-i", url.absoluteString,
            "-an",
            "-f", "rawvideo",
            "-pix_fmt", "bgra",
            "-s", "\(Self.frameWidth)x\(Self.frameHeight)",
            "pipe:1",
        ]
        let stdout = Pipe()
        let stderr = Pipe()
        proc.standardOutput = stdout
        proc.standardError = stderr
        proc.terminationHandler = { [weak self] process in
            guard let self else { return }
            let err = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            Task { @MainActor in
                self.isRunning = false
            }
            if process.terminationStatus != 0 {
                self.delegate?.frameSource(
                    self,
                    didFail: FrameSourceError.notImplemented("ffmpeg exited \(process.terminationStatus): \(err)")
                )
            }
        }
        try proc.run()
        process = proc
        reader = stdout.fileHandleForReading
        isRunning = true
        readQueue.async { [weak self] in
            self?.readLoop()
        }
    }

    public func stop() {
        isRunning = false
        process?.terminate()
        process = nil
        reader = nil
        leftover.removeAll()
    }

    public func setMirrored(_ mirrored: Bool) {
        self.mirrored = mirrored
    }

    private func resolvedFFmpegPath() -> String {
        if FileManager.default.isExecutableFile(atPath: ffmpegPath) { return ffmpegPath }
        if let which = try? runWhich("ffmpeg"), !which.isEmpty { return which }
        return ffmpegPath
    }

    private func runWhich(_ name: String) throws -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/which")
        proc.arguments = [name]
        let pipe = Pipe()
        proc.standardOutput = pipe
        try proc.run()
        proc.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private func readLoop() {
        let frameSize = Self.frameByteCount
        while isRunning, let handle = reader {
            var chunk = leftover
            while chunk.count < frameSize {
                let more = handle.readData(ofLength: frameSize - chunk.count)
                if more.isEmpty {
                    leftover = chunk
                    return
                }
                chunk.append(more)
            }
            let frameData = chunk.prefix(frameSize)
            leftover = Data(chunk.dropFirst(frameSize))
            if let pb = makePixelBuffer(from: frameData) {
                pixelDelegate?.videoSource(self, didOutput: pb, mirrored: mirrored)
                // Also publish a CMSampleBuffer for FrameSourceDelegate consumers (display only).
                if let sb = makeSampleBuffer(from: pb) {
                    delegate?.frameSource(self, didOutput: sb, orientation: .up)
                }
            }
        }
    }

    private func makePixelBuffer(from data: Data.SubSequence) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            Self.frameWidth,
            Self.frameHeight,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pb
        )
        guard status == kCVReturnSuccess, let pb else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let rowBytes = CVPixelBufferGetBytesPerRow(pb)
        data.withUnsafeBytes { raw in
            guard let src = raw.baseAddress else { return }
            if rowBytes == Self.frameWidth * Self.bytesPerPixel {
                memcpy(base, src, Self.frameByteCount)
            } else {
                for y in 0..<Self.frameHeight {
                    memcpy(
                        base.advanced(by: y * rowBytes),
                        src.advanced(by: y * Self.frameWidth * Self.bytesPerPixel),
                        Self.frameWidth * Self.bytesPerPixel
                    )
                }
            }
        }
        return pb
    }

    private func makeSampleBuffer(from pixelBuffer: CVPixelBuffer) -> CMSampleBuffer? {
        var format: CMFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescriptionOut: &format
        )
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
            decodeTimeStamp: .invalid
        )
        var sample: CMSampleBuffer?
        CMSampleBufferCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            dataReady: true,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: format,
            sampleTiming: &timing,
            sampleBufferOut: &sample
        )
        return sample
    }
}

public protocol PixelBufferFrameDelegate: AnyObject {
    func videoSource(_ source: FFmpegRTSPVideoSource, didOutput pixelBuffer: CVPixelBuffer, mirrored: Bool)
}
