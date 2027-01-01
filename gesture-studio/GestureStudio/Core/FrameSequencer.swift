import Foundation

/// Ensures each hand-tracking result is processed exactly once.
/// The render loop must call `consume` / `processIfNew` rather than re-reading a shared snapshot.
public struct FrameSequencer {
    public private(set) var lastProcessedSequence: UInt64 = 0

    public init() {}

    public mutating func reset() {
        lastProcessedSequence = 0
    }

    /// Returns the frame only if its sequence is newer than the last processed one.
    public mutating func consume(_ frame: HandFrame) -> HandFrame? {
        guard frame.sequence > lastProcessedSequence else { return nil }
        lastProcessedSequence = frame.sequence
        return frame
    }

    /// Process `frame` at most once. Returns events from `handler`, or empty if already seen.
    public mutating func processIfNew(
        _ frame: HandFrame,
        handler: (HandFrame) -> [GestureEvent]
    ) -> [GestureEvent] {
        guard let fresh = consume(frame) else { return [] }
        return handler(fresh)
    }
}

/// Latest-frame mailbox. Writers publish; readers consume by sequence.
public final class HandFrameMailbox: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: HandFrame?
    private var sequencer = FrameSequencer()

    public init() {}

    public func publish(_ frame: HandFrame) {
        lock.lock()
        latest = frame
        lock.unlock()
    }

    /// Peek without consuming (for overlay draw of latest geometry).
    public func peek() -> HandFrame? {
        lock.lock()
        defer { lock.unlock() }
        return latest
    }

    /// Consume the latest frame for gesture processing exactly once.
    public func consumeForGestures() -> HandFrame? {
        lock.lock()
        defer { lock.unlock() }
        guard let frame = latest else { return nil }
        return sequencer.consume(frame)
    }

    public func reset() {
        lock.lock()
        latest = nil
        sequencer.reset()
        lock.unlock()
    }
}
