import Foundation

/// Fixed-capacity queue that drops the oldest item when full (backpressure).
public final class BoundedDroppingQueue<Element>: @unchecked Sendable {
    public let capacity: Int
    private var storage: [Element] = []
    private let lock = NSLock()
    private var droppedTotal: Int = 0

    public init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    public var count: Int {
        lock.lock(); defer { lock.unlock() }
        return storage.count
    }

    public var droppedCount: Int {
        lock.lock(); defer { lock.unlock() }
        return droppedTotal
    }

    /// Enqueue; drops oldest until there is room. Returns how many were dropped this call.
    @discardableResult
    public func push(_ element: Element) -> Int {
        lock.lock()
        defer { lock.unlock() }
        var dropped = 0
        while storage.count >= capacity {
            storage.removeFirst()
            dropped += 1
            droppedTotal += 1
        }
        storage.append(element)
        return dropped
    }

    public func pop() -> Element? {
        lock.lock()
        defer { lock.unlock() }
        guard !storage.isEmpty else { return nil }
        return storage.removeFirst()
    }

    public func removeAll() {
        lock.lock()
        storage.removeAll(keepingCapacity: true)
        lock.unlock()
    }
}

/// Depth-1 slot: a new store always replaces (drops) the previous unread value.
public final class LatestOnlySlot<Element>: @unchecked Sendable {
    private var value: Element?
    private let lock = NSLock()
    private var droppedTotal: Int = 0

    public var droppedCount: Int {
        lock.lock(); defer { lock.unlock() }
        return droppedTotal
    }

    public func store(_ element: Element) {
        lock.lock()
        if value != nil { droppedTotal += 1 }
        value = element
        lock.unlock()
    }

    public func take() -> Element? {
        lock.lock()
        defer { lock.unlock() }
        let out = value
        value = nil
        return out
    }

    public func clear() {
        lock.lock()
        value = nil
        lock.unlock()
    }
}
