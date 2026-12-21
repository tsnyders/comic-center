/// Allows at most `permits` requests in any sliding window of `period`.
/// Callers `await acquire()` before each request; excess callers wait their turn.
public actor RateLimiter {
    public let permits: Int
    public let period: Duration
    private var stamps: [ContinuousClock.Instant] = []
    private var pausedUntil: ContinuousClock.Instant?

    public init(permits: Int, per period: Duration) {
        self.permits = max(permits, 1)
        self.period = period
    }

    public func acquire() async throws {
        let clock = ContinuousClock()
        while true {
            let now = clock.now
            if let pausedUntil, pausedUntil > now {
                try await Task.sleep(until: pausedUntil, clock: clock)
                continue
            }
            stamps.removeAll { now - $0 >= period }
            if stamps.count < permits {
                stamps.append(now)
                return
            }
            // The oldest request in the window leaves it first.
            try await Task.sleep(until: stamps[0] + period, clock: clock)
        }
    }

    /// Holds every caller off for `duration`, e.g. after the server answers 429.
    public func pause(for duration: Duration) {
        let until = ContinuousClock().now + duration
        pausedUntil = max(pausedUntil ?? until, until)
    }
}
