import AVFoundation
import CoreVideo
import Foundation

/// Decodes HuskyLens RTSP (or a dev `.mp4` / `.h264` file) via exactly one ffmpeg child
/// into pooled BGRA `CVPixelBuffer`s → `CMSampleBuffer`s for `AVSampleBufferDisplayLayer`.
///
/// Lifecycle rules (Mimir / Dylan 42161be postmortem):
/// - No `-hwaccel videotoolbox` (it failed and burned CPU on M2).
/// - Software decode with `-threads 2`.
/// - Exactly one child; stdin pipe held open so ffmpeg exits on EOF when we stop / crash.
/// - Kill stale HuskyLens ffmpeg leftovers on start.
/// - Reconnects back off 1s, 2s, 4s… and stop after 5 failures (no tight loop, no auto-relaunch storm).
/// - Depth-1 latest-frame slot (renderer drops oldest when busy).
/// - Every frame body runs inside `autoreleasepool`.
public final class FFmpegRTSPVideoSource: FrameSource, @unchecked Sendable {
    public static let defaultURL = URL(string: "rtsp://192.168.88.1:8554/live")!
    public static let frameWidth = 1280
    public static let frameHeight = 720
    public static let bytesPerPixel = 4
    public static var frameByteCount: Int { frameWidth * frameHeight * bytesPerPixel }

    public weak var delegate: FrameSourceDelegate?
    public weak var sampleDelegate: SampleBufferFrameDelegate?

    public private(set) var isRunning = false
    public var deviceName: String {
        switch input {
        case .rtsp: return "HuskyLens 2 RTSP"
        case .file(let url): return "File \(url.lastPathComponent)"
        }
    }
    public var previewLayer: AVCaptureVideoPreviewLayer? { nil }

    public private(set) var input: FFmpegLifecycle.InputKind
    public let ffmpegPath: String

    /// Latest decoded sample; depth 1 — store replaces unread frames.
    public let frameSlot = LatestOnlySlot<CMSampleBuffer>()

    private var process: Process?
    private var childPID: Int32?
    private var stdinPipe: Pipe?
    private var stdoutPipe: Pipe?
    private var reader: FileHandle?
    private let readQueue = DispatchQueue(label: "com.dylandahl.gesturestudio.ffmpeg")
    private var mirrored = true
    private var leftover = Data()
    private var pixelBufferPool: CVPixelBufferPool?
    private var reconnect = ReconnectPolicy(maxFailures: 5)
    private var intentionalStop = false
    private var restartWorkItem: DispatchWorkItem?
    public private(set) var lastError: String?

    public init(
        url: URL = FFmpegRTSPVideoSource.defaultURL,
        ffmpegPath: String = "/opt/homebrew/bin/ffmpeg"
    ) {
        self.input = .rtsp(url)
        self.ffmpegPath = ffmpegPath
    }

    public func setInput(_ kind: FFmpegLifecycle.InputKind) {
        stop()
        input = kind
        reconnect.reset()
        lastError = nil
    }

    public func start() throws {
        intentionalStop = false
        lastError = nil
        reconnect.reset()
        try spawnChild()
    }

    public func stop() {
        intentionalStop = true
        restartWorkItem?.cancel()
        restartWorkItem = nil
        isRunning = false
        tearDownChild()
        leftover.removeAll(keepingCapacity: false)
        frameSlot.clear()
    }

    public func setMirrored(_ mirrored: Bool) {
        self.mirrored = mirrored
    }

    /// Take the newest unread sample (for display-link consumers).
    public func takeLatestSample() -> CMSampleBuffer? {
        frameSlot.take()
    }

    // MARK: - Spawn / teardown

    private func spawnChild() throws {
        guard !isRunning else { return }
        let path = resolvedFFmpegPath()
        guard FileManager.default.isExecutableFile(atPath: path) else {
            throw FrameSourceError.notImplemented("ffmpeg not found at \(path)")
        }

        // Kill leftovers from previous crash-relaunches before we start ours.
        _ = FFmpegLifecycle.killStaleHuskyFFmpeg(excludingPID: nil)

        let args = FFmpegLifecycle.ffmpegArguments(input: input)
        precondition(
            !FFmpegLifecycle.argumentsContainHardwareAccel(args),
            "ffmpeg must not use VideoToolbox hwaccel"
        )

        ensurePixelBufferPool()

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args

        let stdin = Pipe()
        let stdout = Pipe()
        let stderr = Pipe()
        proc.standardInput = stdin
        proc.standardOutput = stdout
        proc.standardError = stderr

        proc.terminationHandler = { [weak self] process in
            guard let self else { return }
            let errData = stderr.fileHandleForReading.readDataToEndOfFile()
            let err = String(data: errData, encoding: .utf8) ?? ""
            self.readQueue.async {
                self.handleChildExit(status: process.terminationStatus, stderr: err)
            }
        }

        try proc.run()
        process = proc
        childPID = proc.processIdentifier
        stdinPipe = stdin
        stdoutPipe = stdout
        reader = stdout.fileHandleForReading
        isRunning = true

        readQueue.async { [weak self] in
            self?.readLoop()
        }
    }

    private func tearDownChild() {
        // Closing stdin makes ffmpeg exit (no -nostdin); then terminate as backup.
        if let stdinPipe {
            try? stdinPipe.fileHandleForWriting.close()
        }
        stdinPipe = nil
        if let process, process.isRunning {
            process.terminate()
            // Give it a moment; avoid zombies accumulating.
            DispatchQueue.global().async {
                process.waitUntilExit()
            }
        }
        process = nil
        childPID = nil
        reader = nil
        stdoutPipe = nil
    }

    private func handleChildExit(status: Int32, stderr: String) {
        let wasIntentional = intentionalStop
        isRunning = false
        process = nil
        childPID = nil
        reader = nil
        stdinPipe = nil
        stdoutPipe = nil

        guard !wasIntentional else { return }

        // Clean end-of-file for dev playback is not a reconnect storm.
        if status == 0, case .file = input {
            lastError = nil
            return
        }

        let message = stderr.isEmpty
            ? "ffmpeg exited \(status)"
            : "ffmpeg exited \(status): \(stderr.trimmingCharacters(in: .whitespacesAndNewlines))"
        lastError = message

        if let delay = reconnect.nextDelaySeconds() {
            delegate?.frameSource(
                self,
                didFail: FrameSourceError.notImplemented(
                    "video reconnect in \(Int(delay))s (\(reconnect.failureCount)/\(reconnect.maxFailures)): \(message)"
                )
            )
            let work = DispatchWorkItem { [weak self] in
                guard let self, !self.intentionalStop else { return }
                do {
                    try self.spawnChild()
                } catch {
                    self.lastError = error.localizedDescription
                    self.delegate?.frameSource(self, didFail: error)
                }
            }
            restartWorkItem = work
            readQueue.asyncAfter(deadline: .now() + delay, execute: work)
        } else {
            delegate?.frameSource(
                self,
                didFail: FrameSourceError.notImplemented(
                    "video failed after \(reconnect.maxFailures) attempts: \(message)"
                )
            )
        }
    }

    // MARK: - Read / decode

    private func readLoop() {
        let frameSize = Self.frameByteCount
        while isRunning, let handle = reader {
            autoreleasepool {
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
                if let pb = copyIntoPooledPixelBuffer(frameData),
                   let sb = makeSampleBuffer(from: pb) {
                    frameSlot.store(sb)
                    sampleDelegate?.videoSource(self, didOutput: sb, mirrored: mirrored)
                    delegate?.frameSource(self, didOutput: sb, orientation: .up)
                }
            }
        }
    }

    private func ensurePixelBufferPool() {
        if pixelBufferPool != nil { return }
        let poolAttrs: [CFString: Any] = [
            kCVPixelBufferPoolMinimumBufferCountKey: 6,
        ]
        let pbAttrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: Self.frameWidth,
            kCVPixelBufferHeightKey: Self.frameHeight,
            kCVPixelBufferBytesPerRowAlignmentKey: Self.frameWidth * Self.bytesPerPixel,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
        ]
        var pool: CVPixelBufferPool?
        let status = CVPixelBufferPoolCreate(
            kCFAllocatorDefault,
            poolAttrs as CFDictionary,
            pbAttrs as CFDictionary,
            &pool
        )
        if status == kCVReturnSuccess {
            pixelBufferPool = pool
        }
    }

    private func copyIntoPooledPixelBuffer(_ data: Data.SubSequence) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        if let pool = pixelBufferPool {
            let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pb)
            if status != kCVReturnSuccess {
                pb = nil
            }
        }
        if pb == nil {
            // Pool exhausted — still avoid unbounded growth by creating one IOSurface buffer.
            let attrs: [CFString: Any] = [
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            ]
            CVPixelBufferCreate(
                kCFAllocatorDefault,
                Self.frameWidth,
                Self.frameHeight,
                kCVPixelFormatType_32BGRA,
                attrs as CFDictionary,
                &pb
            )
        }
        guard let pb else { return nil }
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

    private func resolvedFFmpegPath() -> String {
        if FileManager.default.isExecutableFile(atPath: ffmpegPath) { return ffmpegPath }
        for candidate in FFmpegLifecycle.knownFFmpegPaths
            where FileManager.default.isExecutableFile(atPath: candidate) {
            return candidate
        }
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
}

public protocol SampleBufferFrameDelegate: AnyObject {
    func videoSource(_ source: FFmpegRTSPVideoSource, didOutput sampleBuffer: CMSampleBuffer, mirrored: Bool)
}
