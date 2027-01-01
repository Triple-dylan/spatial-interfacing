import AVFoundation
import CoreVideo
import Darwin
import Foundation
import QuartzCore

/// Decodes HuskyLens RTSP (or a dev `.mp4` / `.h264` file) via exactly one ffmpeg child
/// into pooled BGRA `CVPixelBuffer`s → `CMSampleBuffer`s for `AVSampleBufferDisplayLayer`.
///
/// All child lifecycle runs on one serial queue with a generation token.
public final class FFmpegRTSPVideoSource: FrameSource, @unchecked Sendable {
    public static let defaultURL = URL(string: "rtsp://192.168.88.1:8554/live")!
    public static let frameWidth = 1280
    public static let frameHeight = 720
    public static let bytesPerPixel = 4
    public static var frameByteCount: Int { frameWidth * frameHeight * bytesPerPixel }
    public static let stallTimeout: TimeInterval = 3.0
    public static let killGraceSeconds: TimeInterval = 2.0
    /// Per-instance timeouts so tests can shorten them without global mutable state.
    public var stallTimeout: TimeInterval
    public var killGraceSeconds: TimeInterval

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
    public let childRecordURL: URL
    public let frameSlot = LatestOnlySlot<CMSampleBuffer>()
    public private(set) var lastError: String?
    public private(set) var activeChildPID: Int32?

    private let lifecycle = DispatchQueue(label: "com.dylandahl.gesturestudio.ffmpeg.lifecycle")
    private var generation: UInt64 = 0
    private var process: Process?
    private var stdinPipe: Pipe?
    private var stdoutPipe: Pipe?
    private var stderrPipe: Pipe?
    private var reader: FileHandle?
    private var mirrored = true
    private var leftover = Data()
    private var pixelBufferPool: CVPixelBufferPool?
    private var reconnect = ReconnectPolicy(maxFailures: 5)
    private var intentionalStop = false
    private var restartWorkItem: DispatchWorkItem?
    private var stallWorkItem: DispatchWorkItem?
    private var lastFrameAt: TimeInterval = 0
    private let stderrRing = BoundedByteRing(capacity: 16 * 1024)
    private var stderrDrainStarted = false

    public init(
        url: URL = FFmpegRTSPVideoSource.defaultURL,
        ffmpegPath: String = "/opt/homebrew/bin/ffmpeg",
        childRecordURL: URL = FFmpegLifecycle.defaultChildRecordURL,
        stallTimeout: TimeInterval = FFmpegRTSPVideoSource.stallTimeout,
        killGraceSeconds: TimeInterval = FFmpegRTSPVideoSource.killGraceSeconds
    ) {
        self.input = .rtsp(url)
        self.ffmpegPath = ffmpegPath
        self.childRecordURL = childRecordURL
        self.stallTimeout = stallTimeout
        self.killGraceSeconds = killGraceSeconds
    }

    public func setInput(_ kind: FFmpegLifecycle.InputKind) {
        stop()
        lifecycle.sync {
            input = kind
            reconnect.reset()
            lastError = nil
        }
    }

    public func start() throws {
        var thrown: Error?
        lifecycle.sync {
            intentionalStop = false
            lastError = nil
            reconnect.reset()
            do {
                try spawnChildLocked()
            } catch {
                thrown = error
            }
        }
        if let thrown { throw thrown }
    }

    public func stop() {
        lifecycle.sync {
            intentionalStop = true
            restartWorkItem?.cancel()
            restartWorkItem = nil
            stallWorkItem?.cancel()
            stallWorkItem = nil
            isRunning = false
            tearDownChildLocked(wait: true)
            leftover.removeAll(keepingCapacity: false)
            frameSlot.clear()
            stderrRing.clear()
            activeChildPID = nil
            FFmpegLifecycle.clearChildRecord(at: childRecordURL)
        }
    }

    /// Blocks until the child is gone (SIGTERM → wait → SIGKILL). For app termination.
    public func stopAndWaitForChild() {
        stop()
    }

    public func setMirrored(_ mirrored: Bool) {
        self.mirrored = mirrored
    }

    public func takeLatestSample() -> CMSampleBuffer? {
        frameSlot.take()
    }

    // MARK: - Spawn / teardown (lifecycle queue only)

    private func spawnChildLocked() throws {
        guard !isRunning else { return }
        leftover.removeAll(keepingCapacity: false)
        stderrRing.clear()
        lastFrameAt = 0

        let path = resolvedFFmpegPath()
        guard FileManager.default.isExecutableFile(atPath: path) else {
            throw FrameSourceError.notImplemented("ffmpeg not found at \(path)")
        }

        // Kill only our previously recorded child, not every cmdline match.
        _ = FFmpegLifecycle.killRecordedChild(recordURL: childRecordURL, signal: SIGKILL)
        FFmpegLifecycle.clearChildRecord(at: childRecordURL)

        let args = FFmpegLifecycle.ffmpegArguments(input: input)
        precondition(
            !FFmpegLifecycle.argumentsContainHardwareAccel(args),
            "ffmpeg must not use VideoToolbox hwaccel"
        )

        ensurePixelBufferPool()

        generation &+= 1
        let gen = generation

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
            self.lifecycle.async {
                self.handleChildExitLocked(
                    generation: gen,
                    pid: process.processIdentifier,
                    status: process.terminationStatus
                )
            }
        }

        try proc.run()
        process = proc
        activeChildPID = proc.processIdentifier
        stdinPipe = stdin
        stdoutPipe = stdout
        stderrPipe = stderr
        reader = stdout.fileHandleForReading
        isRunning = true
        lastFrameAt = CACurrentMediaTime()

        let startSec = FFmpegLifecycle.processStartSec(pid: proc.processIdentifier)
            ?? Int64(Date().timeIntervalSince1970)
        // Prefer libproc's reported path so shebang fakes and real binaries both round-trip.
        let recordedPath = FFmpegLifecycle.processPath(pid: proc.processIdentifier) ?? path
        FFmpegLifecycle.writeChildRecord(
            .init(pid: proc.processIdentifier, path: recordedPath, startSec: startSec),
            to: childRecordURL
        )

        startStderrDrainLocked(generation: gen)
        scheduleStallWatchLocked(generation: gen)

        let readHandle = stdout.fileHandleForReading
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.readLoop(generation: gen, handle: readHandle)
        }
    }

    private func startStderrDrainLocked(generation gen: UInt64) {
        guard let stderrPipe else { return }
        let handle = stderrPipe.fileHandleForReading
        DispatchQueue.global(qos: .utility).async { [weak self] in
            while true {
                let chunk = handle.readData(ofLength: 4096)
                if chunk.isEmpty { break }
                guard let self else { break }
                self.lifecycle.async {
                    guard self.generation == gen else { return }
                    self.stderrRing.append(chunk)
                }
            }
        }
    }

    private func scheduleStallWatchLocked(generation gen: UInt64) {
        stallWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lifecycle.async {
                self.checkStallLocked(generation: gen)
            }
        }
        stallWorkItem = work
        lifecycle.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    private func checkStallLocked(generation gen: UInt64) {
        guard generation == gen, isRunning, !intentionalStop else { return }
        let now = CACurrentMediaTime()
        if lastFrameAt > 0, now - lastFrameAt >= stallTimeout {
            lastError = "video stall: no frame for \(Int(stallTimeout))s"
            tearDownChildLocked(wait: true)
            handleFailureLocked(message: lastError ?? "video stall")
            return
        }
        scheduleStallWatchLocked(generation: gen)
    }

    private func tearDownChildLocked(wait: Bool) {
        // Close ALL pipes first — ffmpeg 7.1 ignores SIGTERM while stdout is full
        // and only exits once every pipe end is closed.
        if let stdinPipe {
            try? stdinPipe.fileHandleForWriting.close()
            try? stdinPipe.fileHandleForReading.close()
        }
        if let stdoutPipe {
            try? stdoutPipe.fileHandleForWriting.close()
            // Keep reading end briefly for drain; close after signal path.
            _ = stdoutPipe
        }
        if let stderrPipe {
            try? stderrPipe.fileHandleForWriting.close()
        }

        stdinPipe = nil

        guard let process else {
            reader = nil
            stdoutPipe = nil
            stderrPipe = nil
            return
        }

        if process.isRunning {
            process.terminate() // SIGTERM
            if wait {
                let deadline = Date().addingTimeInterval(killGraceSeconds)
                while process.isRunning, Date() < deadline {
                    Thread.sleep(forTimeInterval: 0.05)
                }
                if process.isRunning {
                    Darwin.kill(process.processIdentifier, SIGKILL)
                    process.waitUntilExit()
                } else {
                    process.waitUntilExit()
                }
            }
        }

        try? stdoutPipe?.fileHandleForReading.close()
        try? stderrPipe?.fileHandleForReading.close()
        reader = nil
        stdoutPipe = nil
        stderrPipe = nil
        self.process = nil
        activeChildPID = nil
        isRunning = false
    }

    private func handleChildExitLocked(generation gen: UInt64, pid: Int32, status: Int32) {
        // Ignore exits from superseded children.
        guard gen == generation else { return }
        let wasIntentional = intentionalStop
        let err = stderrRing.snapshotString()
        process = nil
        activeChildPID = nil
        reader = nil
        stdinPipe = nil
        stdoutPipe = nil
        stderrPipe = nil
        isRunning = false
        stallWorkItem?.cancel()
        stallWorkItem = nil

        if !wasIntentional {
            FFmpegLifecycle.clearChildRecord(at: childRecordURL)
        }

        guard !wasIntentional else { return }

        if status == 0, case .file = input {
            lastError = nil
            return
        }

        let message = err.isEmpty
            ? "ffmpeg exited \(status)"
            : "ffmpeg exited \(status): \(err.trimmingCharacters(in: .whitespacesAndNewlines))"
        handleFailureLocked(message: message)
    }

    private func handleFailureLocked(message: String) {
        lastError = message
        if let delay = reconnect.nextDelaySeconds() {
            delegate?.frameSource(
                self,
                didFail: FrameSourceError.notImplemented(
                    "video reconnect in \(Int(delay))s (\(reconnect.failureCount)/\(reconnect.maxFailures)): \(message)"
                )
            )
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.lifecycle.async {
                    guard !self.intentionalStop else { return }
                    // Ensure previous child is fully gone before respawn.
                    self.tearDownChildLocked(wait: true)
                    do {
                        try self.spawnChildLocked()
                    } catch {
                        self.lastError = error.localizedDescription
                        self.delegate?.frameSource(self, didFail: error)
                    }
                }
            }
            restartWorkItem = work
            lifecycle.asyncAfter(deadline: .now() + delay, execute: work)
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

    private func readLoop(generation gen: UInt64, handle: FileHandle) {
        let frameSize = Self.frameByteCount
        var localLeftover = Data()
        while true {
            let snapshot: (active: Bool, stallMs: Int32) = lifecycle.sync {
                (
                    generation == gen && isRunning && !intentionalStop,
                    Int32(stallTimeout * 1000)
                )
            }
            guard snapshot.active else { return }

            autoreleasepool {
                var chunk = localLeftover
                while chunk.count < frameSize {
                    // Poll with timeout so a quiet pipe becomes a stall, not a forever block.
                    guard let more = Self.readWithTimeout(
                        handle: handle,
                        maxLength: frameSize - chunk.count,
                        timeoutMs: snapshot.stallMs
                    ) else {
                        lifecycle.async {
                            guard self.generation == gen, self.isRunning, !self.intentionalStop else { return }
                            self.lastError = "video stall: read timeout"
                            self.tearDownChildLocked(wait: true)
                            self.handleFailureLocked(message: self.lastError ?? "read timeout")
                        }
                        return
                    }
                    if more.isEmpty {
                        localLeftover = chunk
                        return
                    }
                    chunk.append(more)
                }
                let frameData = chunk.prefix(frameSize)
                localLeftover = Data(chunk.dropFirst(frameSize))
                lifecycle.async {
                    guard self.generation == gen else { return }
                    self.leftover = localLeftover
                }
                if let pb = copyIntoPooledPixelBuffer(frameData),
                   let sb = makeSampleBuffer(from: pb) {
                    frameSlot.store(sb)
                    lifecycle.async {
                        guard self.generation == gen else { return }
                        self.lastFrameAt = CACurrentMediaTime()
                    }
                    sampleDelegate?.videoSource(self, didOutput: sb, mirrored: mirrored)
                    delegate?.frameSource(self, didOutput: sb, orientation: .up)
                }
            }
        }
    }

    /// Non-blocking-ish read: poll the fd, then read. `nil` means timeout/error.
    public static func readWithTimeout(handle: FileHandle, maxLength: Int, timeoutMs: Int32) -> Data? {
        var pfd = pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
        let rc = poll(&pfd, 1, timeoutMs)
        if rc == 0 { return nil }
        if rc < 0 { return nil }
        if pfd.revents & Int16(POLLIN) == 0 { return nil }
        return handle.readData(ofLength: maxLength)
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
        let which = FFmpegLifecycle.runAndReadStdout(
            executable: "/usr/bin/which",
            arguments: ["ffmpeg"]
        )
        let path = String(data: which.stdout, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return path.isEmpty ? ffmpegPath : path
    }
}

public protocol SampleBufferFrameDelegate: AnyObject {
    func videoSource(_ source: FFmpegRTSPVideoSource, didOutput sampleBuffer: CMSampleBuffer, mirrored: Bool)
}
