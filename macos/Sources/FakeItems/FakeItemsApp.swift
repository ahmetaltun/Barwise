import AppKit
import SwiftUI

/// Deterministic macOS 27 VM test fixture (`1.5`) exposing all four menu bar item archetypes
/// under one bundle ID (`com.barwise.fakeitems`) with explicit `autosaveName`s:
/// 1. `FakeStatic`: static `NSMenu` with nested submenu + click counter
/// 2. `FakeDynamic`: dynamic `NSMenuDelegate` (`menuNeedsUpdate`) refreshing live timestamp & count
/// 3. `FakePopover`: custom `NSPopover` with interactive SwiftUI content
/// 4. `FakeWindow`: SwiftUI `MenuBarExtra(..., style: .window)`
@main
struct FakeItemsApp: App {
    @NSApplicationDelegateAdaptor(FakeItemsDelegate.self) var appDelegate
    @State private var windowCounter = 0

    var body: some Scene {
        MenuBarExtra("Fake Window", systemImage: "4.circle") {
            VStack(alignment: .leading, spacing: 10) {
                Text("FakeItems — MenuBarExtra(.window)")
                    .font(.headline)
                Text("Clicks: \(windowCounter)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Increment") { windowCounter += 1 }
                    Spacer()
                    Button("Quit FakeItems") {
                        NSApplication.shared.terminate(nil)
                    }
                }
            }
            .padding(14)
            .frame(width: 240)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class FakeItemsDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var staticItem: NSStatusItem?
    private var dynamicItem: NSStatusItem?
    private var popoverItem: NSStatusItem?

    private var staticClickCount = 0
    private var dynamicOpenCount = 0
    private var dynamicMenu: NSMenu?
    private var popover: NSPopover?
    private let popoverModel = FakePopoverModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStaticItem()
        setupDynamicItem()
        setupPopoverItem()
    }

    // 1. Static NSMenu with nested submenu
    private func setupStaticItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "FakeStatic"
        item.button?.image = NSImage(
            systemSymbolName: "1.circle",
            accessibilityDescription: "FakeItems Static Menu"
        )

        let menu = NSMenu(title: "FakeStatic")
        let header = NSMenuItem(title: "FakeItems — Static NSMenu", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        let actionItem = NSMenuItem(
            title: "Trigger Static Action",
            action: #selector(handleStaticAction(_:)),
            keyEquivalent: ""
        )
        actionItem.target = self
        menu.addItem(actionItem)

        let subParent = NSMenuItem(title: "Nested Submenu", action: nil, keyEquivalent: "")
        let sub = NSMenu(title: "Nested Submenu")
        let subAction = NSMenuItem(
            title: "Submenu Ping",
            action: #selector(handleStaticAction(_:)),
            keyEquivalent: ""
        )
        subAction.target = self
        sub.addItem(subAction)
        subParent.submenu = sub
        menu.addItem(subParent)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit FakeItems", action: #selector(quitApp(_:)), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        item.menu = menu
        staticItem = item
    }

    // 2. Dynamic NSMenu populated in menuNeedsUpdate
    private func setupDynamicItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "FakeDynamic"
        item.button?.image = NSImage(
            systemSymbolName: "2.circle",
            accessibilityDescription: "FakeItems Dynamic Menu"
        )

        let menu = NSMenu(title: "FakeDynamic")
        menu.delegate = self
        item.menu = menu
        dynamicMenu = menu
        dynamicItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === dynamicMenu else { return }
        dynamicOpenCount += 1
        menu.removeAllItems()

        let header = NSMenuItem(
            title: "FakeItems — Dynamic menuNeedsUpdate (#\(dynamicOpenCount))",
            action: nil,
            keyEquivalent: ""
        )
        header.isEnabled = false
        menu.addItem(header)

        let timestamp = ISO8601DateFormatter().string(from: Date())
        let tsItem = NSMenuItem(title: "Updated: \(timestamp)", action: nil, keyEquivalent: "")
        tsItem.isEnabled = false
        menu.addItem(tsItem)

        let staticCount = NSMenuItem(
            title: "Static actions triggered: \(staticClickCount)",
            action: nil,
            keyEquivalent: ""
        )
        staticCount.isEnabled = false
        menu.addItem(staticCount)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit FakeItems", action: #selector(quitApp(_:)), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    // 3. Custom NSPopover
    private func setupPopoverItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "FakePopover"
        item.button?.image = NSImage(
            systemSymbolName: "3.circle",
            accessibilityDescription: "FakeItems Popover"
        )
        item.button?.action = #selector(togglePopover(_:))
        item.button?.target = self

        let pop = NSPopover()
        pop.behavior = .transient
        pop.contentSize = NSSize(width: 240, height: 130)
        pop.contentViewController = NSHostingController(rootView: FakePopoverView(model: popoverModel))
        popover = pop
        popoverItem = item
    }

    @objc private func handleStaticAction(_ sender: Any?) {
        staticClickCount += 1
    }

    @objc private func togglePopover(_ sender: NSStatusBarButton) {
        guard let pop = popover else { return }
        if pop.isShown {
            pop.performClose(sender)
        } else {
            pop.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        }
    }

    @objc private func quitApp(_ sender: Any?) {
        NSApplication.shared.terminate(nil)
    }
}

@MainActor
private final class FakePopoverModel: ObservableObject {
    @Published var count = 0
}

private struct FakePopoverView: View {
    @ObservedObject var model: FakePopoverModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("FakeItems — NSPopover")
                .font(.headline)
            Text("Clicks: \(model.count)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack {
                Button("Increment") { model.count += 1 }
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 240)
    }
}
