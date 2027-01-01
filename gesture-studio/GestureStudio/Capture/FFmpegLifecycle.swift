import Darwin
import Foundation

/// Single-instance flock, precise child records, and process metrics for Gesture Studio.
public enum FFmpegLifecycle {
    public static let huskyHostMarker = "192.168.88.1"
    public static let lockFileName = "gesture-studio.singleton.lock"
    public static let childRecordFileName = "gesture-studio.ffmpeg.child.json"

    public static let knownFFmpegPaths = [
        "/opt/homebrew/bin/ffmpeg",
        "/usr/local/bin/ffmpeg",
    ]

    public static var supportDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/GestureStudio", isDirectory: true)
    }

    public static var defaultChildRecordURL: URL {
        supportDirectory.appendingPathComponent(childRecordFileName)
    }

    // MARK: - Singleton lock

    public final class SingletonLock: @unchecked Sendable {
        private var fd: Int32 = -1
        public let path: URL

        public init(directory: URL? = nil) {
            let dir = directory ?? FFmpegLifecycle.supportDirectory
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            path = dir.appendingPathComponent(FFmpegLifecycle.lockFileName)
        }

        /// Non-blocking exclusive lock. Returns false if another instance holds it.
        @discardableResult
        public func acquire() -> Bool {
            if fd >= 0 { return true }
            let cPath = path.path
            let opened = open(cPath, O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
            guard opened >= 0 else { return false }
            if flock(opened, LOCK_EX | LOCK_NB) != 0 {
                close(opened)
                return false
            }
            fd = opened
            let pid = String(ProcessInfo.processInfo.processIdentifier)
            pid.withCString { ptr in
                ftruncate(opened, 0)
                write(opened, ptr, strlen(ptr))
            }
            return true
        }

        public var isHeld: Bool { fd >= 0 }

        public func release() {
            guard fd >= 0 else { return }
            flock(fd, LOCK_UN)
            close(fd)
            fd = -1
        }

        deinit { release() }
    }

    // MARK: - Precise child record (pid + path + start time)

    public struct ChildRecord: Codable, Equatable, Sendable {
        public var pid: Int32
        public var path: String
        public var startSec: Int64

        public init(pid: Int32, path: String, startSec: Int64) {
            self.pid = pid
            self.path = path
            self.startSec = startSec
        }
    }

    public static func writeChildRecord(_ record: ChildRecord, to url: URL = defaultChildRecordURL) {
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if let data = try? JSONEncoder().encode(record) {
            try? data.write(to: url, options: .atomic)
        }
    }

    public static func loadChildRecord(from url: URL = defaultChildRecordURL) -> ChildRecord? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(ChildRecord.self, from: data)
    }

    public static func clearChildRecord(at url: URL = defaultChildRecordURL) {
        try? FileManager.default.removeItem(at: url)
    }

    public static func processPath(pid: Int32) -> String? {
        // PROC_PIDPATHINFO_MAXSIZE is a C macro (`4*MAXPATHLEN`) unavailable to Swift on Xcode 26.
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        guard n > 0 else { return nil }
        return String(cString: buf)
    }

    public static func processStartSec(pid: Int32) -> Int64? {
        var info = proc_taskallinfo()
        let size = Int32(MemoryLayout<proc_taskallinfo>.stride)
        let got = proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &info, size)
        guard got == size else { return nil }
        return Int64(info.pbsd.pbi_start_tvsec)
    }

    public static func recordMatchesLiveProcess(_ record: ChildRecord) -> Bool {
        guard Darwin.kill(record.pid, 0) == 0 else { return false }
        guard let path = processPath(pid: record.pid), path == record.path else { return false }
        if let start = processStartSec(pid: record.pid), start != record.startSec {
            return false
        }
        return true
    }

    /// Kill only the exact previously recorded child (pid + path + start time).
    @discardableResult
    public static func killRecordedChild(
        recordURL: URL = defaultChildRecordURL,
        signal: Int32 = SIGTERM
    ) -> Int32? {
        guard let record = loadChildRecord(from: recordURL) else { return nil }
        guard recordMatchesLiveProcess(record) else {
            clearChildRecord(at: recordURL)
            return nil
        }
        if Darwin.kill(record.pid, signal) == 0 {
            return record.pid
        }
        return nil
    }

    /// 1 if the recorded child is still alive and matches, else 0. No `/bin/ps`.
    public static func recordedChildAliveCount(recordURL: URL = defaultChildRecordURL) -> Int {
        guard let record = loadChildRecord(from: recordURL) else { return 0 }
        return recordMatchesLiveProcess(record) ? 1 : 0
    }

    // MARK: - Safe process pipe helpers

    /// Run a process, reading stdout to EOF before waiting (avoids >64KB pipe deadlock).
    public static func runAndReadStdout(
        executable: String,
        arguments: [String]
    ) -> (status: Int32, stdout: Data, stderr: Data) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        do {
            try proc.run()
        } catch {
            return (-1, Data(), Data())
        }
        let stdout = outPipe.fileHandleForReading.readDataToEndOfFile()
        let stderr = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return (proc.terminationStatus, stdout, stderr)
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
        rotation: VideoRotation = .none,
        softwareThreads: Int = 2,
        networkTimeoutUs: Int = 3_000_000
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
                "-timeout", "\(networkTimeoutUs)",
                "-rw_timeout", "\(networkTimeoutUs)",
                "-i", url.absoluteString,
            ]
        case .file(let url):
            args += [
                "-re",
                "-i", url.path,
            ]
        }
        args += ["-an"]
        if let filter = rotation.ffmpegFilter {
            args += ["-vf", filter]
        }
        let out = rotation.outputSize(width: width, height: height)
        args += [
            "-f", "rawvideo",
            "-pix_fmt", "bgra",
            "-s", "\(out.width)x\(out.height)",
            "pipe:1",
        ]
        return args
    }

    public static func argumentsContainHardwareAccel(_ args: [String]) -> Bool {
        let joined = args.joined(separator: " ").lowercased()
        return joined.contains("-hwaccel") || joined.contains("videotoolbox")
    }
}

/// Bounded stderr collector for ffmpeg children.
public final class BoundedByteRing: @unchecked Sendable {
    private let capacity: Int
    private var storage = Data()
    private let lock = NSLock()

    public init(capacity: Int = 16 * 1024) {
        self.capacity = max(1024, capacity)
    }

    public func append(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        storage.append(data)
        if storage.count > capacity {
            storage.removeFirst(storage.count - capacity)
        }
    }

    public func snapshotString() -> String {
        lock.lock()
        defer { lock.unlock() }
        return String(data: storage, encoding: .utf8) ?? ""
    }

    public func clear() {
        lock.lock()
        storage.removeAll(keepingCapacity: true)
        lock.unlock()
    }
}

/// Process CPU / thread census for perf.log (no `/bin/ps`).
public enum ProcessMetrics {
    public static func threadCount() -> Int {
        var threadList: thread_act_array_t?
        var threadCount: mach_msg_type_number_t = 0
        let kr = task_threads(mach_task_self_, &threadList, &threadCount)
        guard kr == KERN_SUCCESS, let threadList else { return 0 }
        for i in 0..<Int(threadCount) {
            mach_port_deallocate(mach_task_self_, threadList[i])
        }
        let deallocSize = vm_size_t(MemoryLayout<thread_t>.stride * Int(threadCount))
        vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: threadList)), deallocSize)
        return Int(threadCount)
    }

    /// Approximate app CPU% across threads (tenths of a percent → percent).
    public static func appCPUPercent() -> Double {
        var threadList: thread_act_array_t?
        var threadCount: mach_msg_type_number_t = 0
        let kr = task_threads(mach_task_self_, &threadList, &threadCount)
        guard kr == KERN_SUCCESS, let threadList else { return 0 }
        defer {
            for i in 0..<Int(threadCount) {
                mach_port_deallocate(mach_task_self_, threadList[i])
            }
            let deallocSize = vm_size_t(MemoryLayout<thread_t>.stride * Int(threadCount))
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: threadList)), deallocSize)
        }
        var totalUser: Double = 0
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
        }
        return totalUser / 10.0
    }
}
