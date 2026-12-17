import Foundation

/// Prevents runaway consecutive AI auto-skips (e.g. if heuristic threshold is set too low).
public final class CircuitBreaker: @unchecked Sendable {
    private let lock = NSLock()
    private var consecutiveSkips: Int = 0
    private var tripped: Bool = false

    public init() {}

    public var isTripped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return tripped
    }

    /// Records an AI auto-skip. Returns `true` if the circuit breaker trips now.
    public func recordSkip(maxConsecutive: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        consecutiveSkips += 1
        let limit = max(2, maxConsecutive)
        if consecutiveSkips >= limit {
            tripped = true
            return true
        }
        return false
    }

    public func recordHumanTrack() {
        lock.lock()
        defer { lock.unlock() }
        consecutiveSkips = 0
        tripped = false
    }

    public func reset() {
        recordHumanTrack()
    }
}
