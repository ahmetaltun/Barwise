import Foundation

/// Demand-driven passive `CGEventTap` mask level (`M-027` / macOS 27.3+ best practices).
///
/// Minimizing the active tap mask—and tearing the tap down completely when paused,
/// in Presentation Mode, or when all pointer triggers are disabled—eliminates unnecessary
/// background event monitoring and keeps Barwise's macOS 27.3 footprint as narrow as possible.
public enum EventTapDemand: Int, Equatable, Hashable, Comparable, Sendable {
    /// No `CGEventTap` or global `NSEvent` pointer monitor installed.
    case disabled = 0
    /// Passive `leftMouseDown | rightMouseDown` only (empty-space clicks or outside-click bar dismissal).
    case clickOnly = 1
    /// Passive `leftMouseDown | rightMouseDown | leftMouseDragged | leftMouseUp` (⌘-drag-in or active drag session; zero `mouseMoved`).
    case clickAndDrag = 2
    /// Passive `mouseMoved | leftMouseDown | rightMouseDown | leftMouseDragged | leftMouseUp` (hover triggers or pointer-leave bar auto-hide).
    case fullPointer = 3

    public static func < (lhs: EventTapDemand, rhs: EventTapDemand) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var includesMouseMoved: Bool {
        self == .fullPointer
    }

    public var diagnosticSummary: String {
        switch self {
        case .disabled:
            return "Disabled (zero event tap)"
        case .clickOnly:
            return "Click-Only (leftMouseDown/rightMouseDown)"
        case .clickAndDrag:
            return "Click & Drag (left/rightMouseDown/Dragged/Up; no mouseMoved)"
        case .fullPointer:
            return "Full Pointer (includes mouseMoved)"
        }
    }
}

/// Pure inputs used to compute Barwise's exact passive event-tap demand.
public struct EventTapPolicyInput: Equatable, Sendable {
    public var isAccessibilityTrusted: Bool
    public var isPaused: Bool
    public var isPresentationModeActive: Bool
    public var emptySpaceClickEnabled: Bool
    public var emptySpaceHoverEnabled: Bool
    public var hoverAnchorToReveal: Bool
    public var commandDragToDrawerEnabled: Bool
    public var isBarwiseBarVisible: Bool
    public var barwiseBarAutoHideOnPointerLeave: Bool
    public var isDragSessionActive: Bool

    public init(
        isAccessibilityTrusted: Bool,
        isPaused: Bool,
        isPresentationModeActive: Bool,
        emptySpaceClickEnabled: Bool,
        emptySpaceHoverEnabled: Bool,
        hoverAnchorToReveal: Bool,
        commandDragToDrawerEnabled: Bool,
        isBarwiseBarVisible: Bool,
        barwiseBarAutoHideOnPointerLeave: Bool,
        isDragSessionActive: Bool
    ) {
        self.isAccessibilityTrusted = isAccessibilityTrusted
        self.isPaused = isPaused
        self.isPresentationModeActive = isPresentationModeActive
        self.emptySpaceClickEnabled = emptySpaceClickEnabled
        self.emptySpaceHoverEnabled = emptySpaceHoverEnabled
        self.hoverAnchorToReveal = hoverAnchorToReveal
        self.commandDragToDrawerEnabled = commandDragToDrawerEnabled
        self.isBarwiseBarVisible = isBarwiseBarVisible
        self.barwiseBarAutoHideOnPointerLeave = barwiseBarAutoHideOnPointerLeave
        self.isDragSessionActive = isDragSessionActive
    }
}

/// Deterministic, host-testable policy choosing the narrowest `EventTapDemand` needed right now.
public enum EventTapPolicy {
    public static func demand(for input: EventTapPolicyInput) -> EventTapDemand {
        // Never hold an active event tap while Paused or in Presentation Mode (`M-027`).
        if input.isPaused || input.isPresentationModeActive {
            return .disabled
        }

        // Before Accessibility / System & App Protection Override is granted, only install
        // a temporary click-only NSEvent monitor while the Barwise Bar panel is open so
        // outside clicks dismiss it cleanly; stay completely off while idle.
        if !input.isAccessibilityTrusted {
            return input.isBarwiseBarVisible ? .clickOnly : .disabled
        }

        // Escalate to mouseMoved only when a hover trigger or pointer-leave auto-hide needs it.
        if input.emptySpaceHoverEnabled
            || input.hoverAnchorToReveal
            || (input.isBarwiseBarVisible && input.barwiseBarAutoHideOnPointerLeave)
        {
            return .fullPointer
        }

        // Two-way ⌘-drag needs mouseDown/Dragged/Up (MenuBarAgent may swallow initial mouseDown
        // during ⌘-drag, delivering leftMouseDragged first — `L-009`), with zero mouseMoved.
        if input.isDragSessionActive || input.commandDragToDrawerEnabled {
            return .clickAndDrag
        }

        // Empty-space right-click / Control+click menu is always active whenever Accessibility is granted
        // (along with optional empty-space left-click reveal and Barwise Bar outside-click dismissal),
        // needing only narrow click events (zero mouseMoved).
        return .clickOnly
    }

    /// Local `Esc` key monitor is needed strictly while a Barwise floating panel or drag is active.
    public static func needsLocalEscapeMonitor(
        isBarwiseBarVisible: Bool,
        isDragSessionActive: Bool
    ) -> Bool {
        isBarwiseBarVisible || isDragSessionActive
    }
}
