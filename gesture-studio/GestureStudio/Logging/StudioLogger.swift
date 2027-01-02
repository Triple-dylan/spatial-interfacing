import Foundation
import QuartzCore

public final class StudioLogger: @unchecked Sendable {
    public static let shared = StudioLogger()

    private let queue = DispatchQueue(label: "com.dylandahl.gesturestudio.logger")
    private let perfURL: URL
    private let eventsURL: URL
    private var lastPerfWrite: TimeInterval = 0

    public init(directory: URL? = nil) {
        let dir = directory ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/GestureStudio", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        perfURL = dir.appendingPathComponent("perf.log")
        eventsURL = dir.appendingPathComponent("events.log")
    }

    public func logEvent(_ message: String) {
        let line = "\(isoNow()) \(message)\n"
        queue.async {
            if let data = line.data(using: .utf8) {
                if FileManager.default.fileExists(atPath: self.eventsURL.path) {
                    if let handle = try? FileHandle(forWritingTo: self.eventsURL) {
                        defer { try? handle.close() }
                        _ = try? handle.seekToEnd()
                        try? handle.write(contentsOf: data)
                    }
                } else {
                    try? data.write(to: self.eventsURL)
                }
            }
        }
    }

    public func logGesture(_ event: GestureEvent) {
        switch event {
        case let .pinchStart(id): logEvent("pinch_start track=\(id)")
        case let .pinchEnd(id): logEvent("pinch_end track=\(id)")
        case let .fourFingerStart(id): logEvent("four_finger_start track=\(id)")
        case let .fourFingerEnd(id): logEvent("four_finger_end track=\(id)")
        case let .stringCreated(id, length, note):
            logEvent("string_created id=\(id) length=\(String(format: "%.1f", length)) note=\(note)")
        case let .stringCommitted(id, length, note):
            logEvent("string_committed id=\(id) length=\(String(format: "%.1f", length)) note=\(note)")
        case let .stringDeleted(id): logEvent("string_deleted id=\(id)")
        case let .pluck(sid, freq, tid, tip, velocity):
            logEvent(
                "pluck string=\(sid) freq=\(String(format: "%.2f", freq)) track=\(tid) tip=\(tip.rawValue) "
                    + "velocity=\(String(format: "%.2f", velocity))"
            )
        case let .grabStart(kind, id, tid): logEvent("grab_start \(kind.rawValue)=\(id) track=\(tid)")
        case let .grabRelease(kind, id, tid): logEvent("grab_release \(kind.rawValue)=\(id) track=\(tid)")
        case .boardCleared: logEvent("board_cleared")
        case .xrayOpened: logEvent("xray_opened")
        case .xrayClosed: logEvent("xray_closed")
        case let .instrumentChanged(i): logEvent("instrument \(i.rawValue)")
        case let .wall(g): logEvent("wall \(g.rawValue)")
        case .mouse: break
        case let .cursorMode(on): logEvent("cursor_mode \(on)")
        case let .grabWindow(g):
            if case .move = g { break }
            logEvent("grab_window \(g)")
        case .calibrated: logEvent("cursor_calibrated")
        case .calibrationFailed: logEvent("cursor_calibration_failed")
        }
    }

    public func maybeWritePerf(
        keypointMsgsPerSec: Double,
        cameraFPS: Double,
        frameTimingP50: Double,
        frameTimingP95: Double,
        visionP50: Double,
        visionP95: Double,
        overlayFPS: Double,
        pluckLatencyMs: Double?,
        appCPUPercent: Double,
        threadCount: Int,
        ffmpegChildCount: Int
    ) {
        let now = CACurrentMediaTime()
        guard now - lastPerfWrite >= 2.0 else { return }
        lastPerfWrite = now
        let pluck = pluckLatencyMs.map { String(format: "%.1f", $0) } ?? "n/a"
        let line = String(
            format: "%@ kp_msgs_s=%.1f video_fps=%.1f frame_ms p50=%.2f p95=%.2f vision_ms p50=%.2f p95=%.2f overlay_fps=%.1f pluck_ms=%@ app_cpu=%.1f threads=%d ffmpeg_children=%d\n",
            isoNow(),
            keypointMsgsPerSec,
            cameraFPS,
            frameTimingP50,
            frameTimingP95,
            visionP50,
            visionP95,
            overlayFPS,
            pluck,
            appCPUPercent,
            threadCount,
            ffmpegChildCount
        )
        queue.async {
            if let data = line.data(using: .utf8) {
                if FileManager.default.fileExists(atPath: self.perfURL.path) {
                    if let handle = try? FileHandle(forWritingTo: self.perfURL) {
                        defer { try? handle.close() }
                        _ = try? handle.seekToEnd()
                        try? handle.write(contentsOf: data)
                    }
                } else {
                    try? data.write(to: self.perfURL)
                }
            }
        }
    }

    private func isoNow() -> String {
        ISO8601DateFormatter().string(from: Date())
    }
}
