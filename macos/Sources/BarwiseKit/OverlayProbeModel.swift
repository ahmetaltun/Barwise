import Foundation

/// Base `CGWindowLevel` values probed by the Phase 0 overlay HUD.
public enum OverlayProbeBaseLevel: String, CaseIterable, Sendable, Identifiable {
    case floating
    case mainMenu
    case status
    case popUpMenu

    public var id: String { rawValue }

    public var cgWindowLevel: Int32 {
        switch self {
        case .floating:
            return 3
        case .mainMenu:
            return 24
        case .status:
            return 25
        case .popUpMenu:
            return 101
        }
    }

    public var displayName: String {
        switch self {
        case .floating:
            return "Floating (3)"
        case .mainMenu:
            return "Main menu (24)"
        case .status:
            return "Status (25)"
        case .popUpMenu:
            return "Pop-up menu (101)"
        }
    }
}

/// Visual style rendered by the overlay probe backdrop.
public enum OverlayProbeStyle: String, CaseIterable, Sendable, Identifiable {
    case diagnosticTint
    case liquidGlass
    case solidDark
    case splitPills

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .diagnosticTint:
            return "Diagnostic tint (high contrast)"
        case .liquidGlass:
            return "Liquid Glass"
        case .solidDark:
            return "Solid dark"
        case .splitPills:
            return "Split pills"
        }
    }
}

/// Configuration for the Phase 0 overlay level probe.
///
/// `levelOffset` is clamped to `-10...10` and `opacity` to `0.1...1.0`,
/// both at initialization and by `clamped()`.
public struct OverlayProbeConfig: Equatable, Sendable {
    public var isEnabled: Bool
    public var baseLevel: OverlayProbeBaseLevel
    public var levelOffset: Int32
    public var style: OverlayProbeStyle
    public var opacity: Double

    public init(
        isEnabled: Bool = false,
        baseLevel: OverlayProbeBaseLevel = .mainMenu,
        levelOffset: Int32 = 0,
        style: OverlayProbeStyle = .diagnosticTint,
        opacity: Double = 0.85
    ) {
        self.isEnabled = isEnabled
        self.baseLevel = baseLevel
        self.levelOffset = Self.clampOffset(levelOffset)
        self.style = style
        self.opacity = Self.clampOpacity(opacity)
    }

    public var effectiveLevel: Int32 {
        baseLevel.cgWindowLevel + Self.clampOffset(levelOffset)
    }

    public var summaryText: String {
        let percent = Int((Self.clampOpacity(opacity) * 100).rounded())
        let state = isEnabled ? "enabled" : "disabled"
        return "\(baseLevel.displayName) \(levelOffset >= 0 ? "+" : "")\(levelOffset) = \(effectiveLevel), \(style.displayName), \(percent)% opacity, \(state)"
    }

    public func clamped() -> OverlayProbeConfig {
        OverlayProbeConfig(
            isEnabled: isEnabled,
            baseLevel: baseLevel,
            levelOffset: levelOffset,
            style: style,
            opacity: opacity
        )
    }

    static func clampOffset(_ value: Int32) -> Int32 {
        min(10, max(-10, value))
    }

    static func clampOpacity(_ value: Double) -> Double {
        min(1.0, max(0.1, value))
    }
}
