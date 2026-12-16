import Foundation

/// Coordinates the standalone Liquid Glass Quick Keyboard Search palette (`2.5` / `D1`),
/// backed by Rust `barwise-core::search` (`nucleo-matcher`).
@MainActor
public final class SearchCoordinator {
    private let visibility: VisibilityCoordinator
    private let accessibility: any AccessibilityClient
    private let invocation: ItemInvocationCoordinator
    private let appDisplayNameProvider: (String) -> String

    public private(set) var isVisible = false
    public private(set) var query: String = ""
    public private(set) var matches: [SearchMatch] = []
    public private(set) var selectedIndex: Int = 0
    public private(set) var lastErrorMessage: String?

    public var onStateChanged: (() -> Void)?
    /// Optional provider returning currently running app bundle IDs so quit apps are omitted from Quick Search.
    public var runningBundleIDsProvider: (() -> Set<String>)?

    private var catalogByID: [String: BarwiseBarItem] = [:]
    private var searchableItems: [SearchableItem] = []

    public init(
        visibility: VisibilityCoordinator,
        accessibility: any AccessibilityClient,
        invocation: ItemInvocationCoordinator,
        appDisplayNameProvider: @escaping (String) -> String = BarwiseItemCatalog.defaultDisplayName(forBundleID:)
    ) {
        self.visibility = visibility
        self.accessibility = accessibility
        self.invocation = invocation
        self.appDisplayNameProvider = appDisplayNameProvider
    }

    public func toggle() {
        if isVisible {
            dismiss()
        } else {
            open()
        }
    }

    public func open() {
        query = ""
        selectedIndex = 0
        lastErrorMessage = nil
        isVisible = true
        rebuildIndexAndSearch()
    }

    public func dismiss() {
        guard isVisible else { return }
        isVisible = false
        onStateChanged?()
    }

    public func updateQuery(_ newQuery: String) {
        query = newQuery
        selectedIndex = 0
        runSearch()
    }

    public func moveSelectionDown() {
        guard !matches.isEmpty else { return }
        selectedIndex = (selectedIndex + 1) % matches.count
        onStateChanged?()
    }

    public func moveSelectionUp() {
        guard !matches.isEmpty else { return }
        selectedIndex = (selectedIndex - 1 + matches.count) % matches.count
        onStateChanged?()
    }

    public func selectIndex(_ index: Int) {
        guard matches.indices.contains(index) else { return }
        selectedIndex = index
        onStateChanged?()
    }

    public var selectedMatch: SearchMatch? {
        guard matches.indices.contains(selectedIndex) else { return nil }
        return matches[selectedIndex]
    }

    public func item(forMatchID id: String) -> BarwiseBarItem? {
        catalogByID[id]
    }

    /// Invokes the currently highlighted search match (`Return`) and dismisses the palette.
    @discardableResult
    public func invokeSelected(at anchorPoint: BarwisePoint) -> ItemInvocationResult? {
        guard let match = selectedMatch, let item = catalogByID[match.id] else {
            return nil
        }
        dismiss()
        return invocation.invoke(item: item, at: anchorPoint)
    }

    /// Quick section shortcut (`⌘1` Visible / `⌘2` Hidden / `⌘3` Always Hidden, Decision 6).
    @discardableResult
    public func moveSelected(to section: MenuBarSection) -> Bool {
        guard let match = selectedMatch else { return false }
        do {
            try visibility.updateSection(target: match.target, section: section)
            lastErrorMessage = nil
            rebuildIndexAndSearch()
            return true
        } catch {
            lastErrorMessage = error.localizedDescription
            onStateChanged?()
            return false
        }
    }

    public func rebuildIndexAndSearch() {
        let allItems = BarwiseItemCatalog.buildAllItems(
            visibility: visibility,
            accessibility: accessibility,
            appDisplayName: appDisplayNameProvider,
            runningBundleIDs: runningBundleIDsProvider?()
        )
        catalogByID = Dictionary(
            allItems.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        searchableItems = BarwiseItemCatalog.toSearchableItems(allItems)
        runSearch()
    }

    private func runSearch() {
        matches = visibility.core.fuzzySearchItems(
            query: query,
            items: searchableItems,
            limit: 25
        )
        if matches.isEmpty {
            selectedIndex = 0
        } else if selectedIndex >= matches.count {
            selectedIndex = matches.count - 1
        }
        onStateChanged?()
    }
}
