import Darwin
import Foundation

/// Single-instance flock + stale ffmpeg cleanup for Gesture Studio.
public enum FFmpegLifecycle {
    public static let huskyHostMarker = "192.168.88.1"
    public static let lockFileName = "gesture-studio.singleton.lock"

    /// Absolute paths we consider "our" ffmpeg binary.
    public static let knownFFmpegPaths = [
        "/opt/homebrew/bin/ffmpeg",
        "/usr/local/bin/ffmpeg",
    ]

    // MARK: - Singleton lock

    public final class SingletonLock: @unchecked Sendable {
        private var fd: Int32 = -1
        public let path: URL

        public init(directory: URL? = nil) {
            let dir = directory ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/GestureStudio", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            path = dir.appendingPathComponent(FFmpegLifecycle.lockFileName)
        }

        /// Non-blocking exclusive lock. Returns false if another instance holds it.
        @discardableResult
        public func acquire() -> Bool {
            if fd >= 0 { return true }
            let cPath = path.path
            let opened = open(cPath, O_CREAT | O_RDWR, 0o644)
            guard opened >= 0 else { return false }
            if flock(opened, LOCK_EX | LOCK_NB) != 0 {
                close(opened)
                return false
            }
            fd = opened
            let pid = String(ProcessInfo.processInfo.processIdentifier)
            _ = pid.withCString { ptr in
                ftruncate(opened, 0)
                write(opened, ptr, strlen(ptr))
            }
            return true
        }

        public func release() {
            guard fd >= 0 else { return }
            flock(fd, LOCK_UN)
            close(fd)
            fd = -1
        }

        deinit { release() }
    }

    // MARK: - Stale process census / kill

    public struct ProcessRow: Equatable, Sendable {
        public var pid: Int32
        public var args: String

        public init(pid: Int32, args: String) {
            self.pid = pid
            self.args = args
        }

        public var looksLikeHuskyFFmpeg: Bool {
            let lower = args.lowercased()
            guard lower.contains("ffmpeg") else { return false }
            return args.contains(huskyHostMarker)
        }
    }

    /// Parses `ps -ax -o pid= -o args=` style lines into rows.
    public static func parseProcessList(_ text: String) -> [ProcessRow] {
        text.split(whereSeparator: \.isNewline).compactMap { line -> ProcessRow? in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return nil }
            var parts = trimmed.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard parts.count == 2, let pid = Int32(parts[0]) else { return nil }
            return ProcessRow(pid: pid, args: String(parts[1]))
        }
    }

    public static func huskyFFmpegRows(in rows: [ProcessRow], excludingPID: Int32? = nil) -> [ProcessRow] {
        rows.filter { row in
            if let excludingPID, row.pid == excludingPID { return false }
            return row.looksLikeHuskyFFmpeg
        }
    }

    /// Snapshot via `/bin/ps`. Safe to call from any thread.
    public static func currentProcessRows() -> [ProcessRow] {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/ps")
        proc.arguments = ["-ax", "-o", "pid=", "-o", "args="]
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
        } catch {
            return []
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let text = String(data: data, encoding: .utf8) ?? ""
        return parseProcessList(text)
    }

    public static func countHuskyFFmpegChildren(excludingPID: Int32? = nil) -> Int {
        huskyFFmpegRows(in: currentProcessRows(), excludingPID: excludingPID).count
    }

    /// Kill leftover ffmpeg processes whose args mention the HuskyLens host.
    /// Does not kill our own live child (pass its pid in `excludingPID`).
    @discardableResult
    public static func killStaleHuskyFFmpeg(excludingPID: Int32? = nil, signal: Int32 = SIGTERM) -> [Int32] {
        let targets = huskyFFmpegRows(in: currentProcessRows(), excludingPID: excludingPID)
        var killed: [Int32] = []
        for row in targets {
            if Darwin.kill(row.pid, signal) == 0 {
                killed.append(row.pid)
            }
        }
        return killed
    }

    // MARK: - Argument builders (no VideoToolbox hwaccel)

    public enum InputKind: Equatable, Sendable {
        case rtsp(URL)
        case file(URL)
    }

    /// Build ffmpeg argv. Never includes `-hwaccel` / `videotoolbox`.
    public static func ffmpegArguments(
        input: InputKind,
        width: Int = 1280,
        height: Int = 720,
        softwareThreads: Int = 2
    ) -> [String] {
        var args: [String] = [
            "-hide_banner",
            "-loglevel", "error",
            "-threads", "\(max(1, softwareThreads))",
        ]
        switch input {
        case .rtsp(let url):
            args += [
                "-rtsp_transport", "tcp",
                "-fflags", "nobuffer",
                "-flags", "low_delay",
                "-i", url.absoluteString,
            ]
        case .file(let url):
            args += [
                "-re",
                "-i", url.path,
            ]
        }
        args += [
            "-an",
            "-f", "rawvideo",
            "-pix_fmt", "bgra",
            "-s", "\(width)x\(height)",
            "pipe:1",
        ]
        return args
    }

    public static func argumentsContainHardwareAccel(_ args: [String]) -> Bool {
        let joined = args.joined(separator: " ").lowercased()
        return joined.contains("-hwaccel") || joined.contains("videotoolbox")
    }
}

/// Process CPU / thread census for perf.log.
public enum ProcessMetrics {
    public static func threadCount() -> Int {
        var threadList: thread_act_array_t?
        var threadCount: mach_msg_type_number_t = 0
        let kr = task_threads(mach_task_self_, &threadList, &threadCount)
        guard kr == KERN_SUCCESS, let threadList else { return 0 }
        let deallocSize = vm_size_t(MemoryLayout<thread_t>.stride * Int(threadCount))
        vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: threadList)), deallocSize)
        return Int(threadCount)
    }

    /// Approximate app CPU% across threads (not normalized to core count).
    public static func appCPUPercent() -> Double {
        var threadList: thread_act_array_t?
        var threadCount: mach_msg_type_number_t = 0
        let kr = task_threads(mach_task_self_, &threadList, &threadCount)
        guard kr == KERN_SUCCESS, let threadList else { return 0 }
        defer {
            let deallocSize = vm_size_t(MemoryLayout<thread_t>.stride * Int(threadCount))
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: threadList)), deallocSize)
        }
        var totalUser: Double = 0
        var totalSystem: Double = 0
        for i in 0..<Int(threadCount) {
            var info = thread_basic_info()
            var count = mach_msg_type_number_t(THREAD_INFO_MAX)
            let result = withUnsafeMutablePointer(to: &info) { ptr -> kern_return_t in
                ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                    thread_info(threadList[i], thread_flavor_t(THREAD_BASIC_INFO), intPtr, &count)
                }
            }
            guard result == KERN_SUCCESS else { continue }
            if info.flags & TH_FLAGS_IDLE != 0 { continue }
            totalUser += Double(info.cpu_usage)
            totalSystem += 0
        }
        // cpu_usage is in tenths of a percent.
        return (totalUser + totalSystem) / 10.0
    }
}
