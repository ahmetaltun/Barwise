import BarwiseKit
import Foundation

/// Deterministic virtual clock: time only moves when `advance(by:)` is called,
/// and sleepers wake immediately once their virtual deadline is reached.
final class MockClock: BarwiseClock, @unchecked Sendable {
    private let lock = NSLock()
    private var current: ContinuousClock.Instant
    private var waiters: [(deadline: ContinuousClock.Instant, continuation: CheckedContinuation<Void, Never>)] = []

    init(start: ContinuousClock.Instant = ContinuousClock.now) {
        current = start
    }

    var now: ContinuousClock.Instant {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    var pendingWaiterCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return waiters.count
    }

    func advance(by duration: Duration) {
        lock.lock()
        current = current + duration
        let reached = current
        var due: [CheckedContinuation<Void, Never>] = []
        waiters = waiters.filter { waiter in
            if waiter.deadline <= reached {
                due.append(waiter.continuation)
                return false
            }
            return true
        }
        lock.unlock()
        for continuation in due {
            continuation.resume()
        }
    }

    func sleep(for duration: Duration) async throws {
        if Task.isCancelled {
            throw CancellationError()
        }
        let deadline = now + duration
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if current >= deadline {
                lock.unlock()
                continuation.resume()
            } else {
                waiters.append((deadline: deadline, continuation: continuation))
                lock.unlock()
            }
        }
        if Task.isCancelled {
            throw CancellationError()
        }
    }
}
