import Foundation

/// A clock abstraction so time-dependent logic can be tested deterministically.
public protocol BarwiseClock: Sendable {
    var now: ContinuousClock.Instant { get }
    func sleep(for duration: Duration) async throws
}

/// The real clock backed by `ContinuousClock`.
public struct SystemClock: BarwiseClock {
    public init() {}

    public var now: ContinuousClock.Instant {
        ContinuousClock.now
    }

    public func sleep(for duration: Duration) async throws {
        try await ContinuousClock().sleep(for: duration)
    }
}
