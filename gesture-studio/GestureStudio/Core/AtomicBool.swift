import Foundation

/// Tiny lock-backed flag for coalescing display-link posts off the main actor.
public final class AtomicBool: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    public init(_ initial: Bool = false) {
        value = initial
    }

    /// Sets to true. Returns `true` if this call flipped false→true (caller should schedule work).
    @discardableResult
    public func testAndSet() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if value { return false }
        value = true
        return true
    }

    public var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    public func set(_ newValue: Bool) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    public func clear() {
        lock.lock()
        value = false
        lock.unlock()
    }
}
