import BarwiseKit
import Foundation
import Testing

// MARK: - Protocol Mocks (Host-Safe, Zero OS Side Effects)

private final class MockVisibilityBackend: VisibilityBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var trackedApps: [TrackedAppEntry]
    private var positions: [PositionEntry]
    private var systemControls: [SystemControlId: SystemControlBaseline]
    private(set) var appliedAppPatchHistory: [[TrackedAppPatch]] = []
    private(set) var appliedPositionPatchHistory: [[PositionEntry]] = []
    private(set) var resyncCallCount: Int = 0
    var failNextAppPatch = false

    init(
        trackedApps: [TrackedAppEntry] = [],
        positions: [PositionEntry] = [],
        systemControls: [SystemControlId: SystemControlBaseline] = [:]
    ) {
        self.trackedApps = trackedApps
        self.positions = positions
        self.systemControls = systemControls
    }

    func isAppAllowed(_ id: String) -> Bool? {
        lock.lock()
        defer { lock.unlock() }
        return trackedApps.first(where: { $0.key.canonicalID == id })?.isAllowed
    }

    func currentSystemControl(_ control: SystemControlId) -> SystemControlBaseline? {
        lock.lock()
        defer { lock.unlock() }
        return systemControls[control]
    }

    func position(for key: String) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        return positions.first(where: { $0.key == key })?.position
    }

    func readTrackedApplications() throws -> [TrackedAppEntry] {
        lock.lock()
        defer { lock.unlock() }
        return trackedApps
    }

    func applyTrackedAppPatches(_ patches: [TrackedAppPatch]) throws -> TrackedPatchResult {
        lock.lock()
        defer { lock.unlock() }
        if failNextAppPatch {
            failNextAppPatch = false
            throw VisibilityBackendError.preferenceWriteFailed(
                target: "group.com.apple.controlcenter.plist",
                detail: "simulated write failure"
            )
        }
        appliedAppPatchHistory.append(patches)

        var changed: [String] = []
        var unchanged: [String] = []
        var notFound: [String] = []

        for patch in patches {
            if let idx = trackedApps.firstIndex(where: { $0.key.canonicalID == patch.targetId }) {
                if trackedApps[idx].isAllowed != patch.isAllowed {
                    trackedApps[idx].isAllowed = patch.isAllowed
                    changed.append(patch.targetId)
                } else {
                    unchanged.append(patch.targetId)
                }
            } else {
                notFound.append(patch.targetId)
            }
        }

        return TrackedPatchResult(
            patchedBytes: Data(),
            changedKeys: changed,
            unchangedKeys: unchanged,
            notFoundTargets: notFound
        )
    }

    func readPreferredPositions() throws -> [PositionEntry] {
        lock.lock()
        defer { lock.unlock() }
        return positions.sorted { $0.key < $1.key }
    }

    func applyPreferredPositionPatches(_ patches: [PositionEntry]) throws {
        lock.lock()
        defer { lock.unlock() }
        appliedPositionPatchHistory.append(patches)
        for patch in patches {
            if let idx = positions.firstIndex(where: { $0.key == patch.key }) {
                positions[idx].position = patch.position
            } else {
                positions.append(patch)
            }
        }
    }

    func readSystemControlBaseline(_ control: SystemControlId) throws -> SystemControlBaseline {
        lock.lock()
        defer { lock.unlock() }
        if let existing = systemControls[control] {
            return existing
        }
        switch control {
        case .spotlight:
            return .spotlightHidden(value: nil)
        case .textInput:
            return .textInputVisible(value: nil)
        default:
            return .controlCenterInt(value: nil)
        }
    }

    func setSystemControl(_ control: SystemControlId, visible: Bool) throws {
        lock.lock()
        defer { lock.unlock() }
        switch control {
        case .spotlight:
            systemControls[control] = .spotlightHidden(value: !visible)
        case .textInput:
            systemControls[control] = .textInputVisible(value: visible)
        default:
            systemControls[control] = .controlCenterInt(value: visible ? 18 : 8)
        }
    }

    func restoreSystemControl(_ action: SystemControlRestoreAction) throws {
        lock.lock()
        defer { lock.unlock() }
        systemControls[action.control] = action.baseline
    }

    func resyncMenuBarAgent() throws {
        lock.lock()
        defer { lock.unlock() }
        resyncCallCount += 1
    }
}

private final class MockAccessibilityClient: AccessibilityClient, @unchecked Sendable {
    private let lock = NSLock()
    var trusted = true
    var visibleItems: [AXMenuBarItemInfo] = []
    private var onLayoutChanged: (@Sendable () -> Void)?
    private var onRestarted: (@Sendable () -> Void)?

    func isTrusted(prompt: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return trusted
    }

    func visibleExtraMenuBarItems() -> [AXMenuBarItemInfo] {
        lock.lock()
        defer { lock.unlock() }
        return visibleItems
    }

    func startObservingMenuBarLayout(
        onLayoutChanged: @escaping @Sendable () -> Void,
        onMenuBarAgentRestarted: @escaping @Sendable () -> Void
    ) {
        lock.lock()
        self.onLayoutChanged = onLayoutChanged
        self.onRestarted = onMenuBarAgentRestarted
        lock.unlock()
    }

    func stopObservingMenuBarLayout() {
        lock.lock()
        self.onLayoutChanged = nil
        self.onRestarted = nil
        lock.unlock()
    }
}

private final class MockWorkspaceObserver: WorkspaceObserver, @unchecked Sendable {
    private let lock = NSLock()
    var frontmost: String?
    private var onFrontmost: (@Sendable (String?) -> Void)?

    func currentFrontmostBundleID() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return frontmost
    }

    func startObserving(
        onFrontmostAppChanged: @escaping @Sendable (String?) -> Void,
        onAppLaunched: @escaping @Sendable (String?) -> Void,
        onAppTerminated: @escaping @Sendable (String?) -> Void
    ) {
        lock.lock()
        self.onFrontmost = onFrontmostAppChanged
        lock.unlock()
    }

    func stopObserving() {
        lock.lock()
        self.onFrontmost = nil
        lock.unlock()
    }
}

private final class MockPresentationSignalProvider: PresentationSignalProvider, @unchecked Sendable {
    private let lock = NSLock()
    var active = false
    private var onChanged: (@Sendable (Bool) -> Void)?

    func isPresentationSignalActive() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return active
    }

    func startObserving(onSignalChanged: @escaping @Sendable (Bool) -> Void) {
        lock.lock()
        self.onChanged = onSignalChanged
        lock.unlock()
    }

    func stopObserving() {
        lock.lock()
        self.onChanged = nil
        lock.unlock()
    }

    func emit(_ newValue: Bool) {
        lock.lock()
        active = newValue
        let callback = onChanged
        lock.unlock()
        callback?(newValue)
    }
}

private final class VirtualWallClock: @unchecked Sendable {
    private let lock = NSLock()
    private var unixMs: UInt64

    init(startUnixMs: UInt64 = 1_700_000_000_000) {
        self.unixMs = startUnixMs
    }

    func now() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return unixMs
    }

    func advance(milliseconds: UInt64) {
        lock.lock()
        unixMs += milliseconds
        lock.unlock()
    }
}

// MARK: - Helpers

private func makeTempPaths() throws -> (dir: URL, configPath: String, journalPath: String) {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("barwise-phase1-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return (
        dir,
        dir.appendingPathComponent("layout-state.json").path,
        dir.appendingPathComponent("recovery-journal.json").path
    )
}

private func makeTrackedApp(_ id: String, isAllowed: Bool = true) -> TrackedAppEntry {
    TrackedAppEntry(
        key: .bundle(bundleId: id),
        isAllowed: isAllowed,
        location: .bundle(bundleId: id),
        menuItemLocations: [.bundle(bundleId: id)]
    )
}

// MARK: - Phase 1 Coordinator & UniFFI Contract Tests

@Test
@MainActor
func journalBeforeMutateAndCleanQuitPreserveUserDisabledSwitches() throws {
    let paths = try makeTempPaths()
    defer { try? FileManager.default.removeItem(at: paths.dir) }

    let backend = MockVisibilityBackend(
        trackedApps: [
            makeTrackedApp("com.barwise.app", isAllowed: true),
            makeTrackedApp("com.example.chat", isAllowed: true),
            makeTrackedApp("com.example.userDisabled", isAllowed: false)
        ],
        systemControls: [
            .wifi: .controlCenterInt(value: 2), // "show when active"
            .bluetooth: .controlCenterInt(value: 8) // already hidden by user
        ]
    )
    let ax = MockAccessibilityClient()
    let clock = MockClock()
    let wall = VirtualWallClock()

    let coordinator = VisibilityCoordinator(
        backend: backend,
        accessibility: ax,
        clock: clock,
        configPath: paths.configPath,
        journalPath: paths.journalPath,
        wallClockUnixMs: { wall.now() }
    )
    coordinator.start()

    try coordinator.updateSection(target: .app(id: "com.example.chat"), section: .hidden)
    try coordinator.updateSection(target: .app(id: "com.example.userDisabled"), section: .hidden)
    try coordinator.updateSection(target: .systemControl(control: .wifi), section: .hidden)
    try coordinator.updateSection(target: .systemControl(control: .bluetooth), section: .hidden)

    #expect(backend.isAppAllowed("com.barwise.app") == true)
    #expect(backend.isAppAllowed("com.example.chat") == false)
    #expect(backend.isAppAllowed("com.example.userDisabled") == false)
    #expect(backend.currentSystemControl(.wifi) == .controlCenterInt(value: 8))
    #expect(backend.currentSystemControl(.bluetooth) == .controlCenterInt(value: 8))
    #expect(coordinator.journalSnapshot?.status == .open)

    // Clean quit restores exact pre-Barwise values (Wi-Fi -> 2, Chat -> true, userDisabled -> false, Bluetooth -> 8)
    coordinator.handleCleanQuit()
    #expect(backend.isAppAllowed("com.example.chat") == true)
    #expect(backend.isAppAllowed("com.example.userDisabled") == false)
    #expect(backend.currentSystemControl(.wifi) == .controlCenterInt(value: 2))
    #expect(backend.currentSystemControl(.bluetooth) == .controlCenterInt(value: 8))
    #expect(coordinator.journalSnapshot?.status == .cleanlyClosed)
}

@Test
@MainActor
func crashRecoveryRestoresItemsAndEngagesCrashLoopCircuitBreaker() throws {
    let paths = try makeTempPaths()
    defer { try? FileManager.default.removeItem(at: paths.dir) }

    let backend = MockVisibilityBackend(
        trackedApps: [
            makeTrackedApp("com.barwise.app", isAllowed: true),
            makeTrackedApp("com.example.notes", isAllowed: true)
        ]
    )
    let ax = MockAccessibilityClient()
    let clock = MockClock()
    let wall = VirtualWallClock()

    // Session 1 hides notes and crashes (no handleCleanQuit called!)
    let session1 = VisibilityCoordinator(
        backend: backend,
        accessibility: ax,
        clock: clock,
        configPath: paths.configPath,
        journalPath: paths.journalPath,
        wallClockUnixMs: { wall.now() }
    )
    session1.start()
    try session1.updateSection(target: .app(id: "com.example.notes"), section: .hidden)
    #expect(backend.isAppAllowed("com.example.notes") == false)

    // Session 2 launches 5s later: recovers (crash #1), does NOT auto-pause, re-applies saved layout
    wall.advance(milliseconds: 5_000)
    let session2 = VisibilityCoordinator(
        backend: backend,
        accessibility: ax,
        clock: clock,
        configPath: paths.configPath,
        journalPath: paths.journalPath,
        wallClockUnixMs: { wall.now() }
    )
    session2.start()
    #expect(session2.engineState.isPaused == false)
    #expect(session2.recoveryNotice != nil)
    #expect(backend.isAppAllowed("com.example.notes") == false) // Re-applied cleanly!

    // Session 2 ALSO crashes 5s later -> Session 3 sees 2 crashes within 60s -> starts PAUSED with everything restored!
    wall.advance(milliseconds: 5_000)
    let session3 = VisibilityCoordinator(
        backend: backend,
        accessibility: ax,
        clock: clock,
        configPath: paths.configPath,
        journalPath: paths.journalPath,
        wallClockUnixMs: { wall.now() }
    )
    session3.start()
    #expect(session3.engineState.isPaused == true)
    #expect(backend.isAppAllowed("com.example.notes") == true)
    #expect(session3.journalSnapshot?.status == .cleanlyClosed)
}

@Test
@MainActor
func frontmostAppDwellDebouncesWithVirtualClockInZeroRealTime() async throws {
    let paths = try makeTempPaths()
    defer { try? FileManager.default.removeItem(at: paths.dir) }

    let backend = MockVisibilityBackend(
        trackedApps: [
            makeTrackedApp("com.barwise.app", isAllowed: true),
            makeTrackedApp("com.example.ide", isAllowed: true)
        ]
    )
    let ax = MockAccessibilityClient()
    let clock = MockClock()
    let workspace = MockWorkspaceObserver()

    let visibility = VisibilityCoordinator(
        backend: backend,
        accessibility: ax,
        clock: clock,
        configPath: paths.configPath,
        journalPath: paths.journalPath
    )
    let frontmost = FrontmostAppCoordinator(
        workspace: workspace,
        visibility: visibility,
        clock: clock
    )

    visibility.start()
    try visibility.updateSection(target: .app(id: "com.example.ide"), section: .hidden)
    try visibility.updateShowWhileFrontmost(target: .app(id: "com.example.ide"), enabled: true)
    #expect(backend.isAppAllowed("com.example.ide") == false)

    // Focus IDE -> starts 500ms dwell timer (alongside the 1500ms stall-verification waiter)
    frontmost.handleFrontmostAppChanged("com.example.ide")
    for _ in 0..<20 where clock.pendingWaiterCount < 2 {
        await Task.yield()
    }
    #expect(clock.pendingWaiterCount >= 2)
    #expect(backend.isAppAllowed("com.example.ide") == false)

    // Advance 499ms -> still hidden
    clock.advance(by: .milliseconds(499))
    await Task.yield()
    #expect(backend.isAppAllowed("com.example.ide") == false)

    // Advance final 1ms (500ms total) -> promoted & revealed!
    clock.advance(by: .milliseconds(1))
    for _ in 0..<20 where backend.isAppAllowed("com.example.ide") == false {
        await Task.yield()
    }
    #expect(backend.isAppAllowed("com.example.ide") == true)

    // Switch away -> hidden immediately without waiting
    frontmost.handleFrontmostAppChanged("com.apple.Finder")
    #expect(backend.isAppAllowed("com.example.ide") == false)
}

@Test
@MainActor
func presentationModeOverridesFrontmostAndSupportsOptInAutoDetect() async throws {
    let paths = try makeTempPaths()
    defer { try? FileManager.default.removeItem(at: paths.dir) }

    let backend = MockVisibilityBackend(
        trackedApps: [
            makeTrackedApp("com.barwise.app", isAllowed: true),
            makeTrackedApp("com.example.visible", isAllowed: true),
            makeTrackedApp("com.example.hidden", isAllowed: true)
        ],
        systemControls: [
            .wifi: .controlCenterInt(value: 18)
        ]
    )
    let ax = MockAccessibilityClient()
    let clock = MockClock()
    let signalProvider = MockPresentationSignalProvider()

    let visibility = VisibilityCoordinator(
        backend: backend,
        accessibility: ax,
        clock: clock,
        configPath: paths.configPath,
        journalPath: paths.journalPath
    )
    let presentation = PresentationCoordinator(
        signalProvider: signalProvider,
        visibility: visibility
    )

    visibility.start()
    presentation.start()
    try visibility.updateSection(target: .app(id: "com.example.visible"), section: .visible)
    try visibility.updateSection(target: .app(id: "com.example.hidden"), section: .hidden)

    // Auto-presentation is OFF by default, so mirroring signal does not hide Visible items
    signalProvider.emit(true)
    for _ in 0..<10 where visibility.engineState.autoPresentationSignal == false {
        await Task.yield()
    }
    #expect(presentation.isPresentationActive == false)
    #expect(backend.isAppAllowed("com.example.visible") == true)

    // Opt in to Auto-Presentation -> now hides all non-protected items, keeps Barwise visible!
    try presentation.setAutoPresentationEnabled(true)
    #expect(presentation.isPresentationActive == true)
    #expect(backend.isAppAllowed("com.barwise.app") == true)
    #expect(backend.isAppAllowed("com.example.visible") == false)
    #expect(backend.isAppAllowed("com.example.hidden") == false)
    #expect(backend.currentSystemControl(.wifi) == .controlCenterInt(value: 8))

    // Mirroring stops -> Visible items and Wi-Fi return cleanly, Hidden stays hidden!
    signalProvider.emit(false)
    for _ in 0..<10 where presentation.isPresentationActive {
        await Task.yield()
    }
    #expect(presentation.isPresentationActive == false)
    #expect(backend.isAppAllowed("com.example.visible") == true)
    #expect(backend.isAppAllowed("com.example.hidden") == false)
    #expect(backend.currentSystemControl(.wifi) == .controlCenterInt(value: 18))
}

@Test
@MainActor
func inlineExpandAndOptionClickAndMidpointReorderWorkCleanly() throws {
    let paths = try makeTempPaths()
    defer { try? FileManager.default.removeItem(at: paths.dir) }

    let backend = MockVisibilityBackend(
        trackedApps: [
            makeTrackedApp("com.barwise.app", isAllowed: true),
            makeTrackedApp("com.example.a", isAllowed: true),
            makeTrackedApp("com.example.b", isAllowed: true)
        ],
        positions: [
            PositionEntry(key: "module:Clock", position: 0.0),
            PositionEntry(key: "status:com.example.a::Item-0", position: 210.5),
            PositionEntry(key: "status:com.example.b::Item-0", position: 210.5),
            PositionEntry(key: "status:com.example.c::Item-0", position: 250.0)
        ]
    )
    let ax = MockAccessibilityClient()
    let clock = MockClock()

    let visibility = VisibilityCoordinator(
        backend: backend,
        accessibility: ax,
        clock: clock,
        configPath: paths.configPath,
        journalPath: paths.journalPath
    )
    visibility.start()
    try visibility.updateDisplayRevealMode(displayID: "main", mode: .inlineExpand)
    try visibility.updateSection(target: .app(id: "com.example.a"), section: .hidden)
    try visibility.updateSection(target: .app(id: "com.example.b"), section: .alwaysHidden)

    // Standard click reveals Hidden, keeps AlwaysHidden hidden
    visibility.dispatch(.clickReveal(includeAlwaysHidden: false))
    #expect(backend.isAppAllowed("com.example.a") == true)
    #expect(backend.isAppAllowed("com.example.b") == false)

    // Option-click reveals AlwaysHidden too
    visibility.dispatch(.clickReveal(includeAlwaysHidden: true))
    #expect(backend.isAppAllowed("com.example.a") == true)
    #expect(backend.isAppAllowed("com.example.b") == true)

    // Reorder C between tied neighbors A (210.5) and B (210.5)
    let solved = try visibility.reorderSlot(
        movedKey: "status:com.example.c::Item-0",
        rightNeighbor: "status:com.example.a::Item-0",
        leftNeighbor: "status:com.example.b::Item-0"
    )
    #expect(solved.usedClusterRespace == true)
    let posA = try #require(backend.position(for: "status:com.example.a::Item-0"))
    let posC = try #require(backend.position(for: "status:com.example.c::Item-0"))
    let posB = try #require(backend.position(for: "status:com.example.b::Item-0"))
    #expect(posA < posC && posC < posB)
    #expect(backend.position(for: "module:Clock") == 0.0)
}

@Test
@MainActor
func stallDetectionSurfacesWarningByDefaultAndRateLimitsOptInAutoResync() async throws {
    let paths = try makeTempPaths()
    defer { try? FileManager.default.removeItem(at: paths.dir) }

    let backend = MockVisibilityBackend(
        trackedApps: [
            makeTrackedApp("com.barwise.app", isAllowed: true),
            makeTrackedApp("com.example.stalled", isAllowed: true)
        ]
    )
    let ax = MockAccessibilityClient()
    // Simulate MenuBarAgent failing to hide the item in AX
    ax.visibleItems = [AXMenuBarItemInfo(bundleID: "com.example.stalled", pid: 4242)]
    let clock = MockClock()

    let visibility = VisibilityCoordinator(
        backend: backend,
        accessibility: ax,
        clock: clock,
        configPath: paths.configPath,
        journalPath: paths.journalPath
    )
    visibility.start()
    try visibility.updateSection(target: .app(id: "com.example.stalled"), section: .hidden)

    // Advance 1.5s virtual time -> stall detected, NO silent daemon kill when autoResyncOnStall == false
    for _ in 0..<20 where clock.pendingWaiterCount == 0 {
        await Task.yield()
    }
    clock.advance(by: .milliseconds(1_500))
    for _ in 0..<20 where visibility.stallDetectedTargets.isEmpty {
        await Task.yield()
    }
    #expect(visibility.stallDetectedTargets == ["com.example.stalled"])
    #expect(backend.resyncCallCount == 0)

    // Manual re-sync clears stall warning and records cooldown timestamp
    let didResync = visibility.triggerMenuBarResync(forceManual: true)
    #expect(didResync == true)
    #expect(backend.resyncCallCount == 1)
    #expect(visibility.stallDetectedTargets.isEmpty)

    // Within 30s cooldown, non-forced auto-resync is blocked
    clock.advance(by: .seconds(10))
    #expect(visibility.triggerMenuBarResync(forceManual: false) == false)
    #expect(backend.resyncCallCount == 1)

    // After 30s cooldown expires, auto-resync is allowed again
    clock.advance(by: .seconds(21))
    #expect(visibility.triggerMenuBarResync(forceManual: false) == true)
    #expect(backend.resyncCallCount == 2)
}

@Test
func uniffiContractMapsProtectedTargetErrorCleanly() {
    let bridge = CoreBridge()
    let config = bridge.defaultLayoutConfig()
    do {
        _ = try bridge.setSection(
            config: config,
            target: .app(id: "com.barwise.app"),
            section: .hidden
        )
        Issue.record("Expected CoreBridgeError.protectedTarget")
    } catch let error as CoreBridgeError {
        guard case .protectedTarget(let target, _) = error else {
            Issue.record("Expected protectedTarget, got \(error)")
            return
        }
        #expect(target == "app:com.barwise.app")
    } catch {
        Issue.record("Unexpected error type: \(error)")
    }
}
