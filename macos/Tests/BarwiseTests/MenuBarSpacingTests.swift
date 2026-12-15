import BarwiseKit
import Foundation
import Testing

private final class MockMenuBarSpacingBackend: MenuBarSpacingBackend, @unchecked Sendable {
    private let lock = NSLock()
    var snapshot: SystemSpacingSnapshot
    var failNextWriteWith: MenuBarSpacingBackendError?
    private(set) var writeCallCount: Int = 0

    init(
        currentHostSpacing: Int64? = nil,
        currentHostSelectionPadding: Int64? = nil,
        anyHostSpacing: Int64? = nil,
        anyHostSelectionPadding: Int64? = nil
    ) {
        self.snapshot = SystemSpacingSnapshot(
            currentHostSpacing: currentHostSpacing,
            currentHostSelectionPadding: currentHostSelectionPadding,
            anyHostSpacing: anyHostSpacing,
            anyHostSelectionPadding: anyHostSelectionPadding
        )
    }

    func readSystemSpacing() -> SystemSpacingSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return snapshot
    }

    func applySystemSpacing(
        spacingPt: Int64?,
        selectionPaddingPt: Int64?
    ) throws -> SystemSpacingSnapshot {
        lock.lock()
        defer { lock.unlock() }
        writeCallCount += 1
        if let err = failNextWriteWith {
            failNextWriteWith = nil
            throw err
        }
        snapshot.currentHostSpacing = spacingPt
        snapshot.currentHostSelectionPadding = selectionPaddingPt
        return snapshot
    }
}

private final class SpacingNoopVisibilityBackend: VisibilityBackend, @unchecked Sendable {
    func readTrackedApplications() throws -> [TrackedAppEntry] { [] }
    func applyTrackedAppPatches(_ patches: [TrackedAppPatch]) throws -> TrackedPatchResult {
        TrackedPatchResult(patchedBytes: Data(), changedKeys: [], unchangedKeys: [], notFoundTargets: [])
    }
    func readPreferredPositions() throws -> [PositionEntry] { [] }
    func applyPreferredPositionPatches(_ patches: [PositionEntry]) throws {}
    func readSystemControlBaseline(_ control: SystemControlId) throws -> SystemControlBaseline {
        .controlCenterInt(value: nil)
    }
    func setSystemControl(_ control: SystemControlId, visible: Bool) throws {}
    func restoreSystemControl(_ action: SystemControlRestoreAction) throws {}
    func resyncMenuBarAgent() throws {}
}

private final class SpacingNoopAccessibilityClient: AccessibilityClient, @unchecked Sendable {
    func isTrusted(prompt: Bool) -> Bool { true }
    func visibleExtraMenuBarItems() -> [AXMenuBarItemInfo] { [] }
    func startObservingMenuBarLayout(
        onLayoutChanged: @escaping @Sendable () -> Void,
        onMenuBarAgentRestarted: @escaping @Sendable () -> Void
    ) {}
    func stopObservingMenuBarLayout() {}
}

@Suite("Menu Bar Horizontal Item Spacing")
struct MenuBarSpacingTests {
    @MainActor
    private func makeFixture(
        backend: MockMenuBarSpacingBackend
    ) throws -> (
        tempDir: URL,
        visibility: VisibilityCoordinator,
        coordinator: MenuBarSpacingCoordinator
    ) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("barwise-spacing-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let visibility = VisibilityCoordinator(
            core: CoreBridge(),
            backend: SpacingNoopVisibilityBackend(),
            accessibility: SpacingNoopAccessibilityClient(),
            clock: MockClock(),
            configPath: dir.appendingPathComponent("layout-state.json").path,
            journalPath: dir.appendingPathComponent("recovery-journal.json").path,
            wallClockUnixMs: { 1_765_000_000_000 }
        )
        visibility.start()

        let coordinator = MenuBarSpacingCoordinator(
            core: CoreBridge(),
            visibility: visibility,
            backend: backend,
            baselinePath: dir.appendingPathComponent("spacing-baseline.json").path,
            wallClockUnixMs: { 1_765_000_000_000 }
        )
        coordinator.start()
        return (dir, visibility, coordinator)
    }

    @Test("Presets (Tiny, Small, Normal, Wide) and Custom linked/unlinked values apply and persist")
    @MainActor
    func presetsAndCustomValuesApplyAndPersist() throws {
        let backend = MockMenuBarSpacingBackend()
        let (dir, visibility, coordinator) = try makeFixture(backend: backend)
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(coordinator.config.preset == .normal)
        #expect(coordinator.statusSummary.kind == .systemDefault)

        try coordinator.selectPreset(.tiny)
        #expect(backend.readSystemSpacing().currentHostSpacing == 4)
        #expect(backend.readSystemSpacing().currentHostSelectionPadding == 4)
        #expect(coordinator.statusSummary.kind == .applied)
        #expect(coordinator.hasUnappliedSessionChanges == true)

        try coordinator.selectPreset(.small)
        #expect(backend.readSystemSpacing().currentHostSpacing == 8)
        #expect(backend.readSystemSpacing().currentHostSelectionPadding == 8)

        try coordinator.selectPreset(.wide)
        #expect(backend.readSystemSpacing().currentHostSpacing == 24)
        #expect(backend.readSystemSpacing().currentHostSelectionPadding == 24)

        // Switching to Custom from Wide seeds custom slider at 24 pt
        try coordinator.selectPreset(.custom)
        #expect(coordinator.config.preset == .custom)
        #expect(coordinator.config.customSpacingPt == 24)
        #expect(coordinator.config.linkSelectionPadding == true)

        // Fully custom unlinked left/right spacing & selection padding
        try coordinator.applyCustomSpacing(
            spacingPt: 5,
            linkSelectionPadding: false,
            selectionPaddingPt: 11
        )
        #expect(backend.readSystemSpacing().currentHostSpacing == 5)
        #expect(backend.readSystemSpacing().currentHostSelectionPadding == 11)
        #expect(visibility.config.menuBarSpacing.customSpacingPt == 5)
        #expect(visibility.config.menuBarSpacing.customSelectionPaddingPt == 11)

        // Reset to Normal deletes both currentHost keys cleanly
        try coordinator.resetToNormalDefault()
        #expect(backend.readSystemSpacing().currentHostSpacing == nil)
        #expect(backend.readSystemSpacing().currentHostSelectionPadding == nil)
        #expect(coordinator.statusSummary.kind == .systemDefault)

        // Out-of-bounds value (> 32 pt) rejected cleanly
        #expect(throws: CoreBridgeError.self) {
            try coordinator.applyCustomSpacing(
                spacingPt: 40,
                linkSelectionPadding: true,
                selectionPaddingPt: 40
            )
        }
    }

    @Test("First-write-wins baseline restores exact pre-Barwise state and survives clean quit")
    @MainActor
    func firstWriteWinsBaselineAndCleanQuitPreservation() throws {
        // User originally had custom spacing 12 / padding 10 before Barwise ran
        let backend = MockMenuBarSpacingBackend(
            currentHostSpacing: 12,
            currentHostSelectionPadding: 10
        )
        let (dir, visibility, coordinator) = try makeFixture(backend: backend)
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(coordinator.baseline == nil)

        try coordinator.selectPreset(.small)
        try coordinator.selectPreset(.tiny)

        #expect(coordinator.baseline?.originalSpacing == 12)
        #expect(coordinator.baseline?.originalSelectionPadding == 10)
        #expect(backend.readSystemSpacing().currentHostSpacing == 4)

        // Clean quit (e.g. during Log Out to apply spacing) MUST NOT revert spacing!
        visibility.handleCleanQuit()
        #expect(backend.readSystemSpacing().currentHostSpacing == 4)
        #expect(backend.readSystemSpacing().currentHostSelectionPadding == 4)

        // Explicit Restore Original returns exact 12 / 10 pre-Barwise values and clears baseline
        try coordinator.restorePreBarwiseBaseline()
        #expect(backend.readSystemSpacing().currentHostSpacing == 12)
        #expect(backend.readSystemSpacing().currentHostSelectionPadding == 10)
        #expect(coordinator.baseline == nil)
        #expect(coordinator.config.preset == .custom)
        #expect(coordinator.config.customSpacingPt == 12)
        #expect(coordinator.config.customSelectionPaddingPt == 10)
    }

    @Test("Write verification error, anyHost shadow warning, diff-guarded refresh, and diagnostics")
    @MainActor
    func errorShadowDiffGuardAndDiagnostics() throws {
        let backend = MockMenuBarSpacingBackend(
            currentHostSpacing: nil,
            currentHostSelectionPadding: nil,
            anyHostSpacing: 6,
            anyHostSelectionPadding: 6
        )
        let (dir, visibility, coordinator) = try makeFixture(backend: backend)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Global anyHost override detected without mutating anyHost
        #expect(coordinator.statusSummary.kind == .globalShadowWarning)
        #expect(coordinator.statusSummary.hasAnyHostShadow == true)

        // Diff-guard: redundant refresh emits zero notifications (M-025)
        var notifyCount = 0
        coordinator.onStateChanged = { notifyCount += 1 }
        coordinator.refreshSystemState()
        #expect(notifyCount == 0)

        // Simulated write verification failure surfaces actionable error without changing config
        backend.failNextWriteWith = .verificationMismatch(
            expectedSpacing: 8,
            actualSpacing: nil,
            expectedPadding: 8,
            actualPadding: nil
        )
        #expect(throws: MenuBarSpacingBackendError.self) {
            try coordinator.selectPreset(.small)
        }
        #expect(visibility.config.menuBarSpacing.preset == .normal)

        // Diagnostic report includes live spacing state
        let report = DiagnosticReportBuilder.buildReport(
            DiagnosticReportInput(
                appVersion: "1.0.0",
                buildNumber: "100",
                coreVersion: "1.0.0",
                targetArch: "aarch64-apple-darwin",
                osVersion: "macOS 27.2.1",
                generatedAtISO8601: "2026-12-15T00:00:00Z",
                permissionSnapshot: PermissionHealthSnapshot(
                    isAccessibilityGranted: true,
                    hasControlCenterPlistAccess: true,
                    hasMenuBarLayoutPlistAccess: true,
                    hasCompletedOnboarding: true
                ),
                loginItemStatus: .enabled,
                isPaused: false,
                isPresentationActive: false,
                isDarkMode: true,
                isReduceTransparencyEnabled: false,
                displays: [],
                activeOverlaySummary: "0 / 1",
                journalSnapshot: nil,
                layoutConfig: visibility.config,
                appearanceConfig: CoreBridge().defaultAppearanceConfig(),
                discoveredAppCount: 0,
                preferredPositionCount: 0,
                lastErrorMessage: nil,
                recoveryNotice: nil,
                unifiedLogs: "",
                logSourceDescription: "test",
                homeDirectoryPath: "/Users/test",
                menuBarSpacingSnapshot: coordinator.systemSnapshot,
                menuBarSpacingStatus: coordinator.statusSummary
            )
        )
        #expect(report.contains("Menu Bar Spacing:"))
        #expect(report.contains("Barwise Bar Spacing:"))
        #expect(report.contains("Live OS Spacing:"))
        #expect(report.contains("anyHost(spacing=6, padding=6)"))
    }

    @Test("Floating Barwise Bar matches Menu Bar spacing by default, supports Independent presets/custom, and updates unified tile geometry live")
    @MainActor
    func floatingBarwiseBarSpacingMatchIndependentAndUnifiedGeometry() throws {
        final class MockScreenProvider: ScreenProviding, @unchecked Sendable {
            func activeDisplayGeometry() -> DisplayMenuBarGeometry {
                DisplayMenuBarGeometry(
                    displayId: "main",
                    screenBounds: BarwiseRect(x: 0, y: 0, width: 1512, height: 982),
                    menuBarHeight: 30,
                    notchRect: nil,
                    isFullscreenHidden: false
                )
            }
            func displayGeometry(containing point: BarwisePoint) -> DisplayMenuBarGeometry {
                activeDisplayGeometry()
            }
            func anchorStatusItemFrame() -> BarwiseRect? {
                BarwiseRect(x: 1200, y: 0, width: 28, height: 30)
            }
            func currentMouseLocation() -> BarwisePoint {
                BarwisePoint(x: 1210, y: 15)
            }
        }

        let backend = MockMenuBarSpacingBackend()
        let (dir, visibility, spacingCoordinator) = try makeFixture(backend: backend)
        defer { try? FileManager.default.removeItem(at: dir) }

        let secondaryBar = SecondaryBarCoordinator(
            visibility: visibility,
            accessibility: SpacingNoopAccessibilityClient(),
            screens: MockScreenProvider(),
            clock: MockClock()
        )
        visibility.onStateDidChange = { [weak secondaryBar] in
            secondaryBar?.syncFromVisibility()
        }

        // Default mode is MatchMenuBar -> Normal (16 pt)
        #expect(visibility.config.barwiseBar.spacingMode == .matchMenuBar)
        #expect(secondaryBar.resolvedSpacing.matchesMenuBar == true)
        #expect(secondaryBar.resolvedSpacing.effectiveSpacingPt == 16)
        #expect(secondaryBar.resolvedSpacing.effectiveHoverPaddingPt == 16)

        // Unified tile width: iconSize (22) + spacing (16) = 38 pt (no hardcoded 42pt floor)
        #expect(
            BarwiseBarLayoutMetrics.tileWidth(
                for: visibility.config.barwiseBar,
                resolvedSpacing: secondaryBar.resolvedSpacing
            ) == 38.0
        )

        // Changing top Menu Bar Item Spacing to Tiny (4 pt) automatically tightens floating Barwise Bar
        try spacingCoordinator.selectPreset(.tiny)
        #expect(secondaryBar.resolvedSpacing.matchesMenuBar == true)
        #expect(secondaryBar.resolvedSpacing.effectiveSpacingPt == 4)
        #expect(
            BarwiseBarLayoutMetrics.tileWidth(
                for: visibility.config.barwiseBar,
                resolvedSpacing: secondaryBar.resolvedSpacing
            ) == 26.0
        )

        // Switching floating Barwise Bar to Independent Custom (6 pt spacing / 14 pt hover highlight)
        var barCfg = visibility.config.barwiseBar
        barCfg.spacingMode = .independent
        barCfg.independentSpacing = try CoreBridge().spacingConfigWithCustomValues(
            spacingPt: 6,
            linkSelectionPadding: false,
            selectionPaddingPt: 14
        )
        try visibility.updateBarwiseBarConfig(barCfg)

        #expect(secondaryBar.resolvedSpacing.matchesMenuBar == false)
        #expect(secondaryBar.resolvedSpacing.effectiveSpacingPt == 6)
        #expect(secondaryBar.resolvedSpacing.effectiveHoverPaddingPt == 14)
        #expect(
            BarwiseBarLayoutMetrics.tileWidth(
                for: visibility.config.barwiseBar,
                resolvedSpacing: secondaryBar.resolvedSpacing
            ) == 28.0
        )
        #expect(
            BarwiseBarLayoutMetrics.hoverHighlightWidth(
                for: visibility.config.barwiseBar,
                resolvedSpacing: secondaryBar.resolvedSpacing
            ) == 36.0
        )

        // Live preview override updates panel sizing immediately without mutating persisted config
        visibility.dispatch(.clickReveal(includeAlwaysHidden: false))
        let widthBeforePreview = secondaryBar.estimatedPanelSize(itemCount: 4).width
        secondaryBar.setLiveSpacingPreview(
            ResolvedBarwiseBarSpacing(
                effectiveSpacingPt: 24,
                effectiveHoverPaddingPt: 24,
                matchesMenuBar: false,
                activePreset: .wide
            )
        )
        let widthDuringPreview = secondaryBar.estimatedPanelSize(itemCount: 4).width
        #expect(widthDuringPreview > widthBeforePreview)
        #expect(visibility.config.barwiseBar.independentSpacing.customSpacingPt == 6)
        secondaryBar.setLiveSpacingPreview(nil)
        #expect(secondaryBar.estimatedPanelSize(itemCount: 4).width == widthBeforePreview)
    }
}
