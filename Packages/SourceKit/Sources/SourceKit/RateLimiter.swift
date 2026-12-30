import Foundation

/// Allows at most `limit` calls in any window of `interval`, and makes later callers wait.
public actor RateLimiter {
    private let limit: Int
    private let interval: Duration
    private let clock = ContinuousClock()
    /// Times already granted, including ones in the future for callers that are still waiting.
    private var granted: [ContinuousClock.Instant] = []
    private var blockedUntil: ContinuousClock.Instant?

    public init(limit: Int, interval: Duration) {
        precondition(limit > 0)
        self.limit = limit
        self.interval = interval
    }

    public func acquire() async throws {
        let now = clock.now
        granted.removeAll { $0 + interval <= now }
        var slot = now
        if granted.count >= limit { slot = max(slot, granted[granted.count - limit] + interval) }
        if let blockedUntil { slot = max(slot, blockedUntil) }
        if let last = granted.last { slot = max(slot, last) }
        granted.append(slot)
        if slot > now { try await clock.sleep(until: slot) }
        try Task.checkCancellation()
    }

    /// Holds every new call for a while, after the server asked us to slow down.
    public func pause(for duration: Duration) {
        let until = clock.now + duration
        blockedUntil = max(blockedUntil ?? until, until)
    }
}
