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
    public let maxReconnectFailures: Int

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
    /// How the picture is turned (applied by ffmpeg on the next start).
    public private(set) var rotation: VideoRotation = .none
    /// Size of the frames the current child writes.
    private var frameW = FFmpegRTSPVideoSource.frameWidth
    private var frameH = FFmpegRTSPVideoSource.frameHeight
    private var poolSize: (Int, Int)?
    /// Plain setup steps while the camera's stream is off or unreachable; nil once video flows.
    public private(set) var setupHint: String?
    public private(set) var activeChildPID: Int32?
    public private(set) var reconnectFailureCount: Int = 0
    /// Bytes accepted into the stderr ring during the current generation (capped by ring size).
    public private(set) var stderrAcceptedBytes: Int = 0

    private let lifecycle = DispatchQueue(label: "com.dylandahl.gesturestudio.ffmpeg.lifecycle")
    private var generation: UInt64 = 0
    /// Generation for which we already accepted a stall/exit — prevents double restart.
    private var failureHandledGeneration: UInt64 = 0
    private var process: Process?
    private var stdinPipe: Pipe?
    private var stdoutPipe: Pipe?
    private var stderrPipe: Pipe?
    private var reader: FileHandle?
    private var mirrored = true
    private var leftover = Data()
    private var pixelBufferPool: CVPixelBufferPool?
    private var reconnect: ReconnectPolicy
    private var intentionalStop = false
    private var restartWorkItem: DispatchWorkItem?
    private var stallWorkItem: DispatchWorkItem?
    private var lastFrameAt: TimeInterval = 0
    private let stderrRing = BoundedByteRing(capacity: 16 * 1024)
    private var readerGroup = DispatchGroup()
    private var activeReaders = 0

    public init(
        url: URL = FFmpegRTSPVideoSource.defaultURL,
        ffmpegPath: String = "/opt/homebrew/bin/ffmpeg",
        childRecordURL: URL = FFmpegLifecycle.defaultChildRecordURL,
        stallTimeout: TimeInterval = FFmpegRTSPVideoSource.stallTimeout,
        killGraceSeconds: TimeInterval = FFmpegRTSPVideoSource.killGraceSeconds,
        maxReconnectFailures: Int = 5
    ) {
        self.input = .rtsp(url)
        self.ffmpegPath = ffmpegPath
        self.childRecordURL = childRecordURL
        self.stallTimeout = stallTimeout
        self.killGraceSeconds = killGraceSeconds
        self.maxReconnectFailures = maxReconnectFailures
        self.reconnect = ReconnectPolicy(maxFailures: maxReconnectFailures)
    }

    /// Takes effect the next time the video starts.
    public func setRotation(_ newRotation: VideoRotation) {
        lifecycle.sync { rotation = newRotation }
    }

    public func setInput(_ kind: FFmpegLifecycle.InputKind) {
        stop()
        lifecycle.sync {
            input = kind
            reconnect.reset()
            reconnectFailureCount = 0
            lastError = nil
            setupHint = nil
        }
    }

    public func start() throws {
        var thrown: Error?
        lifecycle.sync {
            intentionalStop = false
            lastError = nil
            reconnect.reset()
            reconnectFailureCount = 0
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
            stderrAcceptedBytes = 0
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

    public func stderrSnapshot() -> String {
        lifecycle.sync { stderrRing.snapshotString() }
    }

    // MARK: - Spawn / teardown (lifecycle queue only)

    private func spawnChildLocked() throws {
        guard !isRunning else { return }
        leftover.removeAll(keepingCapacity: false)
        stderrRing.clear()
        stderrAcceptedBytes = 0
        lastFrameAt = 0

        let path = resolvedFFmpegPath()
        guard FileManager.default.isExecutableFile(atPath: path) else {
            throw FrameSourceError.notImplemented("ffmpeg not found at \(path)")
        }

        // Kill only our previously recorded child, not every cmdline match.
        _ = FFmpegLifecycle.killRecordedChild(recordURL: childRecordURL, signal: SIGKILL)
        FFmpegLifecycle.clearChildRecord(at: childRecordURL)

        let out = rotation.outputSize(width: Self.frameWidth, height: Self.frameHeight)
        frameW = out.width
        frameH = out.height
        let args = FFmpegLifecycle.ffmpegArguments(input: input, rotation: rotation)
        precondition(
            !FFmpegLifecycle.argumentsContainHardwareAccel(args),
            "ffmpeg must not use VideoToolbox hwaccel"
        )

        ensurePixelBufferPool()

        generation &+= 1
        let gen = generation
        // New generation may fail independently of the previous one.
        if failureHandledGeneration == gen {
            failureHandledGeneration = 0
        }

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

        startReadersLocked(generation: gen)
        scheduleStallWatchLocked(generation: gen)
    }

    private func startReadersLocked(generation gen: UInt64) {
        guard let stdoutPipe, let stderrPipe else { return }
        let stdoutHandle = stdoutPipe.fileHandleForReading
        let stderrHandle = stderrPipe.fileHandleForReading
        readerGroup = DispatchGroup()
        activeReaders = 2
        readerGroup.enter()
        readerGroup.enter()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            defer { self?.readerGroup.leave() }
            self?.readLoop(generation: gen, handle: stdoutHandle)
        }

        DispatchQueue.global(qos: .utility).async { [weak self] in
            defer { self?.readerGroup.leave() }
            while true {
                // FileHandle.readData throws an Objective-C exception (which ends the
                // whole app) when a read comes back "try again", so read the pipe directly.
                let chunk: Data
                switch FFmpegRTSPVideoSource.readWithTimeout(handle: stderrHandle, maxLength: 4096, timeoutMs: 500) {
                case .timeout: continue
                case .eof: chunk = Data()
                case let .data(d): chunk = d
                }
                if chunk.isEmpty { break }
                guard let self else { break }
                self.lifecycle.async {
                    guard self.generation == gen else { return }
                    self.stderrRing.append(chunk)
                    self.stderrAcceptedBytes += chunk.count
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
            // Accept exactly one failure/exit for this generation before tearing down.
            guard acceptFailureOrExitLocked(generation: gen) else { return }
            tearDownChildLocked(wait: true)
            handleFailureLocked(generation: gen, message: lastError ?? "video stall")
            return
        }
        scheduleStallWatchLocked(generation: gen)
    }

    /// First stall or child-exit for `gen` wins; later callers are no-ops.
    @discardableResult
    private func acceptFailureOrExitLocked(generation gen: UInt64) -> Bool {
        guard gen == generation else { return false }
        guard failureHandledGeneration != gen else { return false }
        failureHandledGeneration = gen
        return true
    }

    private func tearDownChildLocked(wait: Bool) {
        // Mark inactive first so the stdout read loop exits without needing EOF.
        isRunning = false
        stallWorkItem?.cancel()
        stallWorkItem = nil

        // Close our pipe WRITE ends (and stdin) so the child can notice peer close.
        // Do NOT close the read ends yet — stderr/stdout reader threads still use them.
        if let stdinPipe {
            try? stdinPipe.fileHandleForWriting.close()
            try? stdinPipe.fileHandleForReading.close()
        }
        if let stdoutPipe {
            try? stdoutPipe.fileHandleForWriting.close()
        }
        if let stderrPipe {
            try? stderrPipe.fileHandleForWriting.close()
        }
        stdinPipe = nil

        if let process {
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
            self.process = nil
            activeChildPID = nil
        }

        // Child exit closes its write ends → stderr drain gets EOF and leaves.
        // Wait for readers before closing the read-end FDs they still hold.
        if activeReaders > 0 {
            let group = readerGroup
            let sem = DispatchSemaphore(value: 0)
            DispatchQueue.global(qos: .utility).async {
                _ = group.wait(timeout: .now() + 3.5)
                sem.signal()
            }
            sem.wait()
            activeReaders = 0
        }

        closeReadEndsLocked()
    }

    private func closeReadEndsLocked() {
        try? stdoutPipe?.fileHandleForReading.close()
        try? stderrPipe?.fileHandleForReading.close()
        reader = nil
        stdoutPipe = nil
        stderrPipe = nil
        activeReaders = 0
    }

    private func handleChildExitLocked(generation gen: UInt64, pid: Int32, status: Int32) {
        // Ignore exits from superseded children.
        guard gen == generation else { return }
        let wasIntentional = intentionalStop
        let err = stderrRing.snapshotString()
        process = nil
        activeChildPID = nil
        // Do not close read ends here if readers may still be draining — tearDown owns that
        // for intentional stops. For unexpected exits, close write ends and wait briefly.
        if isRunning {
            isRunning = false
            if let stdoutPipe {
                try? stdoutPipe.fileHandleForWriting.close()
            }
            if let stderrPipe {
                try? stderrPipe.fileHandleForWriting.close()
            }
            if activeReaders > 0 {
                let group = readerGroup
                let sem = DispatchSemaphore(value: 0)
                DispatchQueue.global(qos: .utility).async {
                    _ = group.wait(timeout: .now() + 3.5)
                    sem.signal()
                }
                sem.wait()
                activeReaders = 0
            }
            closeReadEndsLocked()
        } else if activeReaders == 0 {
            // tearDown already finished waiting on readers
            closeReadEndsLocked()
        }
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

        // Stall handler may already have accepted this generation — do not double-count.
        guard acceptFailureOrExitLocked(generation: gen) else { return }

        let message = err.isEmpty
            ? "ffmpeg exited \(status)"
            : "ffmpeg exited \(status): \(err.trimmingCharacters(in: .whitespacesAndNewlines))"
        handleFailureLocked(generation: gen, message: message)
    }

    private func handleFailureLocked(generation gen: UInt64, message: String) {
        // Camera-side setup problems (RTSP switched off, cable out) are not
        // crashes: show the fix and keep checking without using up retries, so
        // video appears as soon as the person turns streaming on.
        if case .rtsp = input {
            let advice = VideoConnectionAdvice.classify(message)
            if advice.keepsPolling, let help = advice.message {
                lastError = nil
                setupHint = help
                delegate?.frameSource(self, didFail: FrameSourceError.notImplemented(help))
                scheduleRestartLocked(generation: gen, after: VideoConnectionAdvice.pollSeconds)
                return
            }
        }
        setupHint = nil
        lastError = message
        if let delay = reconnect.nextDelaySeconds() {
            reconnectFailureCount = reconnect.failureCount
            delegate?.frameSource(
                self,
                didFail: FrameSourceError.notImplemented(
                    "video reconnect in \(Int(delay))s (\(reconnect.failureCount)/\(reconnect.maxFailures)): \(message)"
                )
            )
            scheduleRestartLocked(generation: gen, after: delay)
        } else {
            reconnectFailureCount = reconnect.failureCount
            delegate?.frameSource(
                self,
                didFail: FrameSourceError.notImplemented(
                    "video failed after \(reconnect.maxFailures) attempts: \(message)"
                )
            )
        }
    }

    private func scheduleRestartLocked(generation gen: UInt64, after delay: TimeInterval) {
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.lifecycle.async {
                    guard !self.intentionalStop else { return }
                    // Only the restart scheduled for this failed generation may respawn.
                    guard self.failureHandledGeneration == gen else { return }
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
    }

    // MARK: - Read / decode

    private func readLoop(generation gen: UInt64, handle: FileHandle) {
        let (width, height) = lifecycle.sync { (frameW, frameH) }
        let frameSize = width * height * Self.bytesPerPixel
        var localLeftover = Data()
        while true {
            let snapshot: (active: Bool, stallMs: Int32) = lifecycle.sync {
                (
                    generation == gen && isRunning && !intentionalStop,
                    Int32(max(1, stallTimeout * 1000))
                )
            }
            guard snapshot.active else { return }

            var shouldExit = false
            autoreleasepool {
                var chunk = localLeftover
                while chunk.count < frameSize {
                    switch Self.readWithTimeout(
                        handle: handle,
                        maxLength: frameSize - chunk.count,
                        timeoutMs: snapshot.stallMs
                    ) {
                    case .timeout:
                        lifecycle.async {
                            guard self.generation == gen, self.isRunning, !self.intentionalStop else { return }
                            self.lastError = "video stall: read timeout"
                            guard self.acceptFailureOrExitLocked(generation: gen) else { return }
                            self.tearDownChildLocked(wait: true)
                            self.handleFailureLocked(generation: gen, message: self.lastError ?? "read timeout")
                        }
                        shouldExit = true
                        return
                    case .eof:
                        // EOF / POLLHUP — leave the loop; child-exit handler owns failure accounting.
                        localLeftover = chunk
                        shouldExit = true
                        return
                    case .data(let more):
                        chunk.append(more)
                    }
                }
                let frameData = chunk.prefix(frameSize)
                localLeftover = Data(chunk.dropFirst(frameSize))
                let leftoverCopy = localLeftover
                lifecycle.async {
                    guard self.generation == gen else { return }
                    self.leftover = leftoverCopy
                }
                if let pb = copyIntoPooledPixelBuffer(frameData, width: width, height: height),
                   let sb = makeSampleBuffer(from: pb) {
                    frameSlot.store(sb)
                    lifecycle.async {
                        guard self.generation == gen else { return }
                        self.lastFrameAt = CACurrentMediaTime()
                        self.setupHint = nil
                    }
                    sampleDelegate?.videoSource(self, didOutput: sb, mirrored: mirrored)
                    delegate?.frameSource(self, didOutput: sb, orientation: .up)
                }
            }
            if shouldExit { return }
        }
    }

    public enum TimedRead: Equatable {
        case data(Data)
        case timeout
        case eof
    }

    /// Poll the fd then read. EOF/POLLHUP → `.eof` (exit loop). Quiet pipe → `.timeout`.
    public static func readWithTimeout(handle: FileHandle, maxLength: Int, timeoutMs: Int32) -> TimedRead {
        var pfd = pollfd(
            fd: handle.fileDescriptor,
            events: Int16(POLLIN) | Int16(POLLHUP),
            revents: 0
        )
        let rc = poll(&pfd, 1, timeoutMs)
        if rc == 0 { return .timeout }
        if rc < 0 { return .eof }
        let revents = pfd.revents
        if revents & (Int16(POLLIN) | Int16(POLLHUP) | Int16(POLLERR) | Int16(POLLNVAL)) != 0 {
            return readChunk(fd: handle.fileDescriptor, maxLength: maxLength)
        }
        return .timeout
    }

    /// One read(2). "Try again" and interrupted reads come back as `.timeout`
    /// (never an exception); 0 bytes or a real error is the end.
    public static func readChunk(fd: Int32, maxLength: Int) -> TimedRead {
        var buf = [UInt8](repeating: 0, count: max(1, maxLength))
        while true {
            let n = buf.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n > 0 { return .data(Data(buf[0..<n])) }
            if n == 0 { return .eof }
            let err = errno
            if err == EINTR { continue }
            if err == EAGAIN || err == EWOULDBLOCK { return .timeout }
            return .eof
        }
    }

    private func ensurePixelBufferPool() {
        if pixelBufferPool != nil, let size = poolSize, size == (frameW, frameH) { return }
        pixelBufferPool = nil
        poolSize = (frameW, frameH)
        let poolAttrs: [CFString: Any] = [
            kCVPixelBufferPoolMinimumBufferCountKey: 6,
        ]
        let pbAttrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: frameW,
            kCVPixelBufferHeightKey: frameH,
            kCVPixelBufferBytesPerRowAlignmentKey: frameW * Self.bytesPerPixel,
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

    private func copyIntoPooledPixelBuffer(_ data: Data.SubSequence, width: Int, height: Int) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        if let pool = pixelBufferPool, let size = poolSize, size == (width, height) {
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
                width,
                height,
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
            let srcRow = width * Self.bytesPerPixel
            if rowBytes == srcRow {
                memcpy(base, src, srcRow * height)
            } else {
                for y in 0..<height {
                    memcpy(base.advanced(by: y * rowBytes), src.advanced(by: y * srcRow), srcRow)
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
