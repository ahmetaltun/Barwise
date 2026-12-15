import Foundation

/// Coordinates horizontal (left/right) top menu bar item spacing (`NSStatusItemSpacing` &
/// `NSStatusItemSelectionPadding`) in per-host `NSGlobalDomain` (`ByHost/.GlobalPreferences`).
///
/// Key safety invariants:
/// - **First-write-wins baseline:** Captures exact pre-Barwise `currentHost` values (including `nil`)
///   into `spacing-baseline.json` before Barwise's first mutation.
/// - **Not reverted on Clean Quit / Pause:** macOS reads spacing when apps launch (or after Log Out),
///   so normal quit intentionally preserves the user's spacing. Reversion is explicit via
///   `restorePreBarwiseBaseline()` or `resetToNormalDefault()`.
/// - **Diff-guarded callbacks (`M-025`):** No-op refreshes never fire `onStateChanged`.
@MainActor
public final class MenuBarSpacingCoordinator {
    public let core: CoreBridge
    private let visibility: VisibilityCoordinator
    private let backend: any MenuBarSpacingBackend
    public let baselinePath: String
    private let wallClockUnixMs: @Sendable () -> UInt64

    public private(set) var config: MenuBarSpacingConfig
    public private(set) var writePlan: SpacingWritePlan
    public private(set) var systemSnapshot: SystemSpacingSnapshot
    public private(set) var baseline: SpacingBaseline?
    public private(set) var statusSummary: SpacingStatusSummary
    public private(set) var hasUnappliedSessionChanges: Bool = false
    public private(set) var lastErrorMessage: String?

    public var onStateChanged: (() -> Void)?

    private var hasPublishedState = false

    public init(
        core: CoreBridge = CoreBridge(),
        visibility: VisibilityCoordinator,
        backend: any MenuBarSpacingBackend,
        baselinePath: String,
        wallClockUnixMs: @escaping @Sendable () -> UInt64 = {
            UInt64(max(0, Date().timeIntervalSince1970 * 1000.0))
        }
    ) {
        self.core = core
        self.visibility = visibility
        self.backend = backend
        self.baselinePath = baselinePath
        self.wallClockUnixMs = wallClockUnixMs

        let initialConfig = visibility.config.menuBarSpacing
        let initialPlan = (try? core.computeSpacingWritePlan(config: initialConfig))
            ?? SpacingWritePlan(
                spacingPt: nil,
                selectionPaddingPt: nil,
                effectivePreviewSpacingPt: 16,
                effectivePreviewSelectionPaddingPt: 16
            )
        let emptySnapshot = SystemSpacingSnapshot(
            currentHostSpacing: nil,
            currentHostSelectionPadding: nil,
            anyHostSpacing: nil,
            anyHostSelectionPadding: nil
        )
        let initialSummary = (try? core.evaluateSpacingStatus(
            config: initialConfig,
            system: emptySnapshot,
            baseline: nil
        )) ?? SpacingStatusSummary(
            kind: .systemDefault,
            matchesDesired: true,
            hasAnyHostShadow: false,
            hasSavedBaseline: false,
            isTightClickTargetWarning: false,
            headline: "macOS Default (~16 pt)",
            detail: "Native macOS menu bar spacing is active."
        )

        self.config = initialConfig
        self.writePlan = initialPlan
        self.systemSnapshot = emptySnapshot
        self.statusSummary = initialSummary
    }

    public var baselineDisplayLabel: String? {
        core.formatSpacingBaselineLabel(baseline)
    }

    /// True when the saved pre-Barwise baseline already matches macOS Default (`nil` / `nil`),
    /// so UI can avoid showing redundant "Restore Original" and "Reset to Normal" buttons side by side.
    public var baselineMatchesMacOSDefault: Bool {
        guard let baseline else { return false }
        return baseline.originalSpacing == nil && baseline.originalSelectionPadding == nil
    }

    // MARK: - Lifecycle & Refresh

    public func start() {
        refreshSystemState()
    }

    /// Reads the persisted baseline and live macOS `currentHost` / `anyHost` spacing values
    /// without mutating any OS preferences.
    public func refreshSystemState() {
        let nextConfig = visibility.config.menuBarSpacing
        let nextSystem = backend.readSystemSpacing()
        let nextBaseline: SpacingBaseline?
        var nextError: String?

        do {
            nextBaseline = try core.loadSpacingBaseline(path: baselinePath)
        } catch {
            nextBaseline = baseline
            nextError = error.localizedDescription
        }

        publish(
            config: nextConfig,
            system: nextSystem,
            baseline: nextBaseline,
            unappliedChanges: hasUnappliedSessionChanges,
            error: nextError
        )
    }

    // MARK: - Presets & Full Customization

    /// Selects one of the 5 modes (`Tiny`, `Small`, `Normal`, `Wide`, `Custom`) and applies it.
    public func selectPreset(_ preset: MenuBarSpacingPreset) throws {
        let updated = try core.spacingConfig(forPreset: preset, current: config)
        try applyConfig(updated)
    }

    /// Applies fully customized left/right spacing and optional independent selection padding.
    public func applyCustomSpacing(
        spacingPt: UInt32,
        linkSelectionPadding: Bool,
        selectionPaddingPt: UInt32
    ) throws {
        let updated = try core.spacingConfigWithCustomValues(
            spacingPt: spacingPt,
            linkSelectionPadding: linkSelectionPadding,
            selectionPaddingPt: selectionPaddingPt
        )
        try applyConfig(updated)
    }

    /// Applies the currently saved `LayoutConfig.menuBarSpacing` to macOS `ByHost/.GlobalPreferences`
    /// (used for "Sync Now" or after `.barwise.json` Full Config import).
    public func applyCurrentConfigToSystem() throws {
        try applyConfig(visibility.config.menuBarSpacing)
    }

    /// Applies `updated` cleanly: captures first-write-wins baseline, writes `currentHost` defaults,
    /// verifies read-back, and persists into `LayoutConfig`.
    public func applyConfig(_ updated: MenuBarSpacingConfig) throws {
        let plan = try core.computeSpacingWritePlan(config: updated)
        let preWriteSnapshot = backend.readSystemSpacing()

        let capturedBaseline = try core.captureSpacingBaselineIfAbsent(
            path: baselinePath,
            snapshot: preWriteSnapshot,
            nowUnixMs: wallClockUnixMs()
        )

        let postWriteSnapshot = try backend.applySystemSpacing(
            spacingPt: plan.spacingPt,
            selectionPaddingPt: plan.selectionPaddingPt
        )

        try visibility.updateMenuBarSpacing(updated)

        let changed = preWriteSnapshot.currentHostSpacing != postWriteSnapshot.currentHostSpacing
            || preWriteSnapshot.currentHostSelectionPadding != postWriteSnapshot.currentHostSelectionPadding
        publish(
            config: updated,
            system: postWriteSnapshot,
            baseline: capturedBaseline,
            unappliedChanges: hasUnappliedSessionChanges || changed,
            error: nil
        )
    }

    /// Restores the exact pre-Barwise `currentHost` spacing captured before Barwise's first edit
    /// (including deleting both keys if they were originally unset) and clears the baseline.
    public func restorePreBarwiseBaseline() throws {
        let currentBaseline = try core.loadSpacingBaseline(path: baselinePath) ?? baseline
        let targetSpacing = currentBaseline?.originalSpacing
        let targetPadding = currentBaseline?.originalSelectionPadding

        let preWriteSnapshot = backend.readSystemSpacing()
        let postWriteSnapshot = try backend.applySystemSpacing(
            spacingPt: targetSpacing,
            selectionPaddingPt: targetPadding
        )

        try core.clearSpacingBaseline(path: baselinePath)

        let nextConfig = configMatchingValues(
            spacingPt: targetSpacing,
            selectionPaddingPt: targetPadding
        )
        try visibility.updateMenuBarSpacing(nextConfig)

        let changed = preWriteSnapshot.currentHostSpacing != postWriteSnapshot.currentHostSpacing
            || preWriteSnapshot.currentHostSelectionPadding != postWriteSnapshot.currentHostSelectionPadding
        publish(
            config: nextConfig,
            system: postWriteSnapshot,
            baseline: nil,
            unappliedChanges: hasUnappliedSessionChanges || changed,
            error: nil
        )
    }

    /// Resets spacing to `Normal` (deletes both `currentHost` keys so native macOS ~16 pt applies).
    public func resetToNormalDefault() throws {
        let normal = core.defaultMenuBarSpacingConfig()
        try applyConfig(normal)
    }

    // MARK: - Helpers

    private func configMatchingValues(
        spacingPt: Int64?,
        selectionPaddingPt: Int64?
    ) -> MenuBarSpacingConfig {
        guard let spacingPt else {
            return core.defaultMenuBarSpacingConfig()
        }
        let clampedSpacing = UInt32(max(0, min(32, spacingPt)))
        let effectivePadding = selectionPaddingPt.map { UInt32(max(0, min(32, $0))) } ?? clampedSpacing
        let linked = (clampedSpacing == effectivePadding)

        if linked {
            switch clampedSpacing {
            case 4:
                return MenuBarSpacingConfig(
                    preset: .tiny,
                    customSpacingPt: 4,
                    linkSelectionPadding: true,
                    customSelectionPaddingPt: 4
                )
            case 8:
                return MenuBarSpacingConfig(
                    preset: .small,
                    customSpacingPt: 8,
                    linkSelectionPadding: true,
                    customSelectionPaddingPt: 8
                )
            case 24:
                return MenuBarSpacingConfig(
                    preset: .wide,
                    customSpacingPt: 24,
                    linkSelectionPadding: true,
                    customSelectionPaddingPt: 24
                )
            default:
                break
            }
        }

        return MenuBarSpacingConfig(
            preset: .custom,
            customSpacingPt: clampedSpacing,
            linkSelectionPadding: linked,
            customSelectionPaddingPt: effectivePadding
        )
    }

    private func publish(
        config nextConfig: MenuBarSpacingConfig,
        system nextSystem: SystemSpacingSnapshot,
        baseline nextBaseline: SpacingBaseline?,
        unappliedChanges nextUnapplied: Bool,
        error nextError: String?
    ) {
        let nextPlan = (try? core.computeSpacingWritePlan(config: nextConfig)) ?? writePlan
        let nextSummary = (try? core.evaluateSpacingStatus(
            config: nextConfig,
            system: nextSystem,
            baseline: nextBaseline
        )) ?? statusSummary

        let changed = !hasPublishedState
            || config != nextConfig
            || writePlan != nextPlan
            || systemSnapshot != nextSystem
            || baseline != nextBaseline
            || statusSummary != nextSummary
            || hasUnappliedSessionChanges != nextUnapplied
            || lastErrorMessage != nextError

        config = nextConfig
        writePlan = nextPlan
        systemSnapshot = nextSystem
        baseline = nextBaseline
        statusSummary = nextSummary
        hasUnappliedSessionChanges = nextUnapplied
        lastErrorMessage = nextError
        hasPublishedState = true

        if changed {
            onStateChanged?()
        }
    }
}
