import Foundation

/// Inputs required to generate a self-contained Barwise diagnostic support report (`4.2`).
public struct DiagnosticReportInput: Sendable {
    public var appVersion: String
    public var buildNumber: String
    public var coreVersion: String
    public var targetArch: String
    public var osVersion: String
    public var generatedAtISO8601: String
    public var permissionSnapshot: PermissionHealthSnapshot
    public var loginItemStatus: LoginItemStatus
    public var isPaused: Bool
    public var isPresentationActive: Bool
    public var isDarkMode: Bool
    public var isReduceTransparencyEnabled: Bool
    public var displays: [ConnectedDisplayInfo]
    public var activeOverlaySummary: String
    public var journalSnapshot: JournalSnapshot?
    public var layoutConfig: LayoutConfig
    public var appearanceConfig: AppearanceConfig
    public var discoveredAppCount: Int
    public var preferredPositionCount: Int
    public var lastErrorMessage: String?
    public var recoveryNotice: String?
    public var unifiedLogs: String
    public var logSourceDescription: String
    public var homeDirectoryPath: String
    public var menuBarSpacingSnapshot: SystemSpacingSnapshot?
    public var menuBarSpacingStatus: SpacingStatusSummary?
    public var macOSVersion: MacOSVersion?
    public var accessibilityDiagnostics: AccessibilityRuntimeDiagnostics?
    public var eventTapDemandSummary: String?

    public init(
        appVersion: String,
        buildNumber: String,
        coreVersion: String,
        targetArch: String,
        osVersion: String,
        generatedAtISO8601: String,
        permissionSnapshot: PermissionHealthSnapshot,
        loginItemStatus: LoginItemStatus,
        isPaused: Bool,
        isPresentationActive: Bool,
        isDarkMode: Bool,
        isReduceTransparencyEnabled: Bool,
        displays: [ConnectedDisplayInfo],
        activeOverlaySummary: String,
        journalSnapshot: JournalSnapshot?,
        layoutConfig: LayoutConfig,
        appearanceConfig: AppearanceConfig,
        discoveredAppCount: Int,
        preferredPositionCount: Int,
        lastErrorMessage: String?,
        recoveryNotice: String?,
        unifiedLogs: String,
        logSourceDescription: String,
        homeDirectoryPath: String,
        menuBarSpacingSnapshot: SystemSpacingSnapshot? = nil,
        menuBarSpacingStatus: SpacingStatusSummary? = nil,
        macOSVersion: MacOSVersion? = nil,
        accessibilityDiagnostics: AccessibilityRuntimeDiagnostics? = nil,
        eventTapDemandSummary: String? = nil
    ) {
        self.appVersion = appVersion
        self.buildNumber = buildNumber
        self.coreVersion = coreVersion
        self.targetArch = targetArch
        self.osVersion = osVersion
        self.generatedAtISO8601 = generatedAtISO8601
        self.permissionSnapshot = permissionSnapshot
        self.loginItemStatus = loginItemStatus
        self.isPaused = isPaused
        self.isPresentationActive = isPresentationActive
        self.isDarkMode = isDarkMode
        self.isReduceTransparencyEnabled = isReduceTransparencyEnabled
        self.displays = displays
        self.activeOverlaySummary = activeOverlaySummary
        self.journalSnapshot = journalSnapshot
        self.layoutConfig = layoutConfig
        self.appearanceConfig = appearanceConfig
        self.discoveredAppCount = discoveredAppCount
        self.preferredPositionCount = preferredPositionCount
        self.lastErrorMessage = lastErrorMessage
        self.recoveryNotice = recoveryNotice
        self.unifiedLogs = unifiedLogs
        self.logSourceDescription = logSourceDescription
        self.homeDirectoryPath = homeDirectoryPath
        self.menuBarSpacingSnapshot = menuBarSpacingSnapshot
        self.menuBarSpacingStatus = menuBarSpacingStatus
        self.macOSVersion = macOSVersion
        self.accessibilityDiagnostics = accessibilityDiagnostics
        self.eventTapDemandSummary = eventTapDemandSummary
    }
}

/// Pure, host-testable builder producing a self-contained plain-text diagnostic report (`4.2`).
///
/// Redacts the user's home directory path and macOS username while keeping bundle IDs,
/// system state, and `com.barwise.app` Unified Logs readable for troubleshooting.
public enum DiagnosticReportBuilder {
    public static func buildReport(_ input: DiagnosticReportInput) -> String {
        var lines: [String] = []
        lines.append("======================================================================")
        lines.append(" Barwise Diagnostic Report")
        lines.append("======================================================================")
        lines.append("Generated:            \(input.generatedAtISO8601)")
        lines.append("Barwise App Version:  \(input.appVersion) (build \(input.buildNumber))")
        lines.append("Rust Core Version:    \(input.coreVersion) (\(input.targetArch))")
        lines.append("macOS Version:        \(input.osVersion)")
        if let ver = input.macOSVersion {
            lines.append("macOS 27.3+ Mode:     \(ver.isMacOS27_3OrLater ? "Yes (\(ver.displayString))" : "No (\(ver.displayString))")")
        }
        lines.append("")

        lines.append("## Permissions & Health")
        lines.append("Overall Status:       \(input.permissionSnapshot.isHealthy ? "Healthy (All 3 Granted)" : input.permissionSnapshot.degradedBannerTitle)")
        lines.append("Accessibility:        \(input.permissionSnapshot.accessibilityTrustState.diagnosticSummary)")
        if let diag = input.accessibilityDiagnostics {
            let obsState = diag.isMenuBarAgentAttached
                ? "Attached"
                : (diag.hasAttemptedMenuBarAgentAttach ? "Not Attached (AXError=\(diag.lastObserverErrorCode.map(String.init) ?? "none"))" : "Pending")
            lines.append("MenuBarAgent Observer:\(obsState.isEmpty ? "" : " \(obsState)")")
            if !diag.deniedBundleIDs.isEmpty {
                lines.append("Denied AX Targets:    \(diag.deniedBundleIDs.joined(separator: ", "))")
            }
        }
        lines.append("controlcenter.plist:  \(input.permissionSnapshot.hasControlCenterPlistAccess ? "Granted" : "Missing")")
        lines.append("MenuBar.plist:        \(input.permissionSnapshot.hasMenuBarLayoutPlistAccess ? "Granted" : "Missing")")
        lines.append("Onboarding Completed: \(input.permissionSnapshot.hasCompletedOnboarding ? "Yes" : "No")")
        lines.append("Launch at Login:      \(input.loginItemStatus.displaySummary)")
        lines.append("")

        lines.append("## Runtime State")
        lines.append("Barwise Icon:         \(input.layoutConfig.hideMenuBarIcon ? "Hidden" : "Visible")")
        lines.append("Paused:               \(input.isPaused ? "Yes" : "No")")
        lines.append("Presentation Mode:    \(input.isPresentationActive ? "Active" : "Off") (Auto: \(input.layoutConfig.autoPresentationEnabled ? "On" : "Off"))")
        if let tapSummary = input.eventTapDemandSummary {
            lines.append("Event Tap Mode:       \(tapSummary)")
        }
        lines.append("⌘-Drag to Drawer:     \(input.layoutConfig.commandDragToDrawerEnabled ? "Enabled" : "Disabled")")
        lines.append("System Appearance:    \(input.isDarkMode ? "Dark" : "Light")")
        lines.append("Reduce Transparency:  \(input.isReduceTransparencyEnabled ? "Enabled (overlays covered by Window Server)" : "Off")")
        lines.append("Overlay Summary:      \(input.activeOverlaySummary)")
        lines.append("Discovered Apps:      \(input.discoveredAppCount)")
        lines.append("Preferred Positions:  \(input.preferredPositionCount)")
        if let err = input.lastErrorMessage, !err.isEmpty {
            lines.append("Last Error:           \(err)")
        }
        if let notice = input.recoveryNotice, !notice.isEmpty {
            lines.append("Recovery Notice:      \(notice)")
        }
        lines.append("")

        lines.append("## Connected Displays & Reveal Modes")
        lines.append("Default Reveal Mode:  \(revealModeLabel(input.layoutConfig.defaultRevealMode))")
        if input.displays.isEmpty {
            lines.append("  (No display metadata available)")
        } else {
            for display in input.displays {
                let overrideMode = input.layoutConfig.perDisplayRevealModes
                    .first(where: { $0.displayId == display.displayID })?.mode
                let modeText = overrideMode.map { "\(revealModeLabel($0)) (override)" }
                    ?? "\(revealModeLabel(input.layoutConfig.defaultRevealMode)) (default)"
                let notchText = display.hasNotch ? ", Notch" : ""
                let mainText = display.isMain ? ", Main" : ""
                lines.append("  - \(display.localizedName) [\(display.displayID)] \(display.widthPt)x\(display.heightPt) pt\(mainText)\(notchText) -> \(modeText)")
            }
        }
        let connectedIDs = Set(input.displays.map(\.displayID))
        let offlineOverrides = input.layoutConfig.perDisplayRevealModes.filter { !connectedIDs.contains($0.displayId) }
        if !offlineOverrides.isEmpty {
            lines.append("Offline Display Overrides:")
            for item in offlineOverrides {
                lines.append("  - \(item.displayId) -> \(revealModeLabel(item.mode))")
            }
        }
        lines.append("")

        lines.append("## Layout & Appearance Summary")
        let visibleCount = input.layoutConfig.rules.filter { $0.section == .visible }.count
        let hiddenCount = input.layoutConfig.rules.filter { $0.section == .hidden }.count
        let alwaysHiddenCount = input.layoutConfig.rules.filter { $0.section == .alwaysHidden }.count
        let frontmostCount = input.layoutConfig.rules.filter(\.showWhileFrontmost).count
        lines.append("Layout Schema:        v\(input.layoutConfig.schemaVersion)")
        lines.append("New App Default:      \(input.layoutConfig.newAppDefault == .hidden ? "Hidden" : "Visible")")
        lines.append("Rules:                \(input.layoutConfig.rules.count) total (Visible: \(visibleCount), Hidden: \(hiddenCount), Always Hidden: \(alwaysHiddenCount), Frontmost: \(frontmostCount))")
        lines.append("Empty-Space Triggers: Click=\(input.layoutConfig.emptySpaceTriggers.clickEnabled), Hover=\(input.layoutConfig.emptySpaceTriggers.hoverEnabled) (\(input.layoutConfig.emptySpaceTriggers.hoverDelayMs)ms), ContextMenu=AlwaysOn")
        lines.append("Appearance Schema:    v\(input.appearanceConfig.schemaVersion)")
        lines.append("Menu Bar Styling:     \(input.appearanceConfig.menuBarStylingEnabled ? "Enabled" : "Off") (Theme: \(input.appearanceConfig.activeThemeId), Override: \(input.appearanceConfig.activeStyleOverride != nil ? "Yes" : "No"))")
        lines.append("Custom Themes Saved:  \(input.appearanceConfig.customThemes.count)")
        lines.append("Barwise Bar Theme:    \(input.appearanceConfig.barwiseBarThemeMode == .custom ? "Custom" : "Match Menu Bar")")
        let spacingCfg = input.layoutConfig.menuBarSpacing
        lines.append("Menu Bar Spacing:     preset=\(spacingCfg.preset), customSpacing=\(spacingCfg.customSpacingPt)pt, linked=\(spacingCfg.linkSelectionPadding), customPadding=\(spacingCfg.customSelectionPaddingPt)pt")
        let barSpacing = CoreBridge().resolveBarwiseBarSpacing(config: input.layoutConfig)
        let barSpacingMode = barSpacing.matchesMenuBar ? "Match Menu Bar" : "Independent (\(barSpacing.activePreset))"
        lines.append("Barwise Bar Spacing:  \(barSpacingMode), effectiveSpacing=\(barSpacing.effectiveSpacingPt)pt, hoverPadding=\(barSpacing.effectiveHoverPaddingPt)pt")
        if let spacingSnap = input.menuBarSpacingSnapshot {
            let chS = spacingSnap.currentHostSpacing.map(String.init) ?? "unset"
            let chP = spacingSnap.currentHostSelectionPadding.map(String.init) ?? "unset"
            let ahS = spacingSnap.anyHostSpacing.map(String.init) ?? "unset"
            let ahP = spacingSnap.anyHostSelectionPadding.map(String.init) ?? "unset"
            lines.append("Live OS Spacing:      currentHost(spacing=\(chS), padding=\(chP)), anyHost(spacing=\(ahS), padding=\(ahP))")
        }
        if let spacingStatus = input.menuBarSpacingStatus {
            lines.append("Spacing Status:       \(spacingStatus.headline) (matches=\(spacingStatus.matchesDesired), baselineSaved=\(spacingStatus.hasSavedBaseline))")
        }
        if !input.layoutConfig.rules.isEmpty {
            lines.append("Configured Targets:")
            for rule in input.layoutConfig.rules {
                let targetLabel: String
                switch rule.target {
                case .app(let id):
                    targetLabel = "app:\(id)"
                case .systemControl(let control):
                    targetLabel = "sys:\(control)"
                }
                let fm = rule.showWhileFrontmost ? " [frontmost]" : ""
                lines.append("  - \(targetLabel) -> \(sectionLabel(rule.section))\(fm)")
            }
        }
        lines.append("")

        lines.append("## Atomic WAL Crash-Recovery Journal")
        if let snap = input.journalSnapshot {
            lines.append("Status:               \(snap.status == .open ? "Open (active mutations)" : "Cleanly Closed")")
            lines.append("Tracked Baselines:    \(snap.entryCount)")
            lines.append("Recent Crashes (60s): \(snap.recentCrashCount)")
        } else {
            lines.append("Status:               Not initialized")
        }
        lines.append("")

        lines.append("## Recent Unified Logs (\(input.logSourceDescription))")
        let trimmedLogs = input.unifiedLogs.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedLogs.isEmpty {
            lines.append("(No com.barwise.app log entries found in the selected window.)")
        } else {
            lines.append(trimmedLogs)
        }
        lines.append("")

        let rawReport = lines.joined(separator: "\n")
        return redactUserPaths(in: rawReport, homeDirectoryPath: input.homeDirectoryPath)
    }

    /// Replaces user home paths (e.g. `/Users/alice`) with `~` while leaving bundle IDs intact.
    public static func redactUserPaths(in text: String, homeDirectoryPath: String) -> String {
        var sanitized = text
        let trimmedHome = homeDirectoryPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !trimmedHome.isEmpty {
            let normalizedHome = "/" + trimmedHome
            sanitized = sanitized.replacingOccurrences(of: normalizedHome, with: "~")
        }

        // Also catch any standard `/Users/<segment>` occurrences in log lines or file URLs.
        if let regex = try? NSRegularExpression(pattern: "/Users/[^/\\s\"'\\)\\],;:]+", options: []) {
            let range = NSRange(sanitized.startIndex..., in: sanitized)
            sanitized = regex.stringByReplacingMatches(in: sanitized, options: [], range: range, withTemplate: "~")
        }

        return sanitized
    }

    private static func revealModeLabel(_ mode: RevealMode) -> String {
        switch mode {
        case .barwiseBar: return "Barwise Bar"
        case .inlineExpand: return "Inline Expand"
        }
    }

    private static func sectionLabel(_ section: MenuBarSection) -> String {
        switch section {
        case .visible: return "Visible"
        case .hidden: return "Hidden"
        case .alwaysHidden: return "Always Hidden"
        }
    }
}
