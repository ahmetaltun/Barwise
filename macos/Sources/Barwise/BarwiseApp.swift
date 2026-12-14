import AppKit

/// Phase 0 entry point: an accessory `NSApplication` with a status item.
@main
final class BarwiseApp {
    @MainActor
    static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        application.delegate = delegate
        application.run()
    }
}
