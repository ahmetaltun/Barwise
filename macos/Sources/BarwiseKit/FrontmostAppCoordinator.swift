import Foundation

/// Observes the frontmost application and drives Rust's 500ms dwell debounce (`A7`)
/// using an injected `BarwiseClock` so unit tests advance time deterministically in 0ms.
@MainActor
public final class FrontmostAppCoordinator {
    private let workspace: any WorkspaceObserver
    private let visibility: VisibilityCoordinator
    private let clock: any BarwiseClock
    private var dwellTask: Task<Void, Never>?
    private var isStarted = false

    /// Notified immediately on every frontmost application change (used by Split Pills overlay bounds refresh).
    public var onFrontmostAppChanged: ((String?) -> Void)?

    public init(
        workspace: any WorkspaceObserver,
        visibility: VisibilityCoordinator,
        clock: any BarwiseClock = SystemClock()
    ) {
        self.workspace = workspace
        self.visibility = visibility
        self.clock = clock
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true

        workspace.startObserving(
            onFrontmostAppChanged: { [weak self] bundleID in
                Task { @MainActor [weak self] in
                    self?.handleFrontmostAppChanged(bundleID)
                }
            },
            onAppLaunched: { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.visibility.refreshAndReconcile()
                }
            },
            onAppTerminated: { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.visibility.refreshAndReconcile()
                }
            }
        )

        if let initial = workspace.currentFrontmostBundleID() {
            handleFrontmostAppChanged(initial)
        }
    }

    public func stop() {
        dwellTask?.cancel()
        dwellTask = nil
        workspace.stopObserving()
        isStarted = false
    }

    /// Exposed internally/publicly for deterministic testing and live workspace callbacks.
    public func handleFrontmostAppChanged(_ bundleID: String?) {
        dwellTask?.cancel()
        dwellTask = nil

        let nowMs = visibility.monotonicNowMs()
        visibility.dispatch(.frontmostAppChanged(appId: bundleID, nowMs: nowMs))
        onFrontmostAppChanged?(bundleID)

        guard let deadlineMs = visibility.core.nextDeadlineMs(state: visibility.engineState) else {
            return
        }

        let remainingMs = deadlineMs > nowMs ? (deadlineMs - nowMs) : 0
        dwellTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                if remainingMs > 0 {
                    try await self.clock.sleep(for: .milliseconds(Int64(remainingMs)))
                }
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            let tickMs = self.visibility.monotonicNowMs()
            self.visibility.dispatch(.tick(nowMs: tickMs))
        }
    }
}
