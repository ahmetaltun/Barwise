import Foundation

/// Connects manual Presentation Mode toggles and optional Auto-Presentation signals
/// (display mirroring / macOS Screen Sharing, OFF by default) to `VisibilityCoordinator` (`D3`).
@MainActor
public final class PresentationCoordinator {
    private let signalProvider: any PresentationSignalProvider
    private let visibility: VisibilityCoordinator
    private var isStarted = false

    public init(
        signalProvider: any PresentationSignalProvider,
        visibility: VisibilityCoordinator
    ) {
        self.signalProvider = signalProvider
        self.visibility = visibility
    }

    public var isPresentationActive: Bool {
        visibility.core.isPresentationActive(
            state: visibility.engineState,
            config: visibility.config
        )
    }

    public var isManualPresentationEnabled: Bool {
        visibility.engineState.manualPresentation
    }

    public var isAutoPresentationEnabled: Bool {
        visibility.config.autoPresentationEnabled
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true

        signalProvider.startObserving { [weak self] isActive in
            Task { @MainActor [weak self] in
                self?.handleSignalChanged(isActive)
            }
        }

        handleSignalChanged(signalProvider.isPresentationSignalActive())
    }

    public func stop() {
        signalProvider.stopObserving()
        isStarted = false
    }

    public func setManualPresentation(_ enabled: Bool) {
        visibility.dispatch(.setManualPresentation(enabled: enabled))
    }

    public func toggleManualPresentation() {
        setManualPresentation(!visibility.engineState.manualPresentation)
    }

    public func setAutoPresentationEnabled(_ enabled: Bool) throws {
        try visibility.updateAutoPresentationEnabled(enabled)
        handleSignalChanged(signalProvider.isPresentationSignalActive())
    }

    public func handleSignalChanged(_ active: Bool) {
        visibility.dispatch(.setAutoPresentationSignal(active: active))
    }
}
