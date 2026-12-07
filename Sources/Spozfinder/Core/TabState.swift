import SwiftUI

/// Ein Tab = ein Ordner mit Verlauf, Auswahl, Sortierung und Ansicht.
@MainActor @Observable
final class TabState: Identifiable {
    let id = UUID()
    private(set) var url: URL
    var items: [FileItem] = [] { didSet { updateDisplay() } }
    private(set) var displayedItems: [FileItem] = []
    var selection: Set<URL> = []
    /// Objekt, das gerade direkt in der Zeile umbenannt wird.
    var renamingURL: URL?
    var sortOrder: [KeyPathComparator<FileItem>] = [KeyPathComparator(\FileItem.name, comparator: .localizedStandard)] {
        didSet { updateDisplay() }
    }
    var filterText = "" { didSet { updateDisplay() } }
    var foldersFirst = UserDefaults.standard.object(forKey: "foldersFirst") as? Bool ?? true { didSet { updateDisplay() } }
    var showHidden: Bool { didSet { if oldValue != showHidden { reload() } } }
    var viewMode: ViewMode = .list
    var isLoading = false
    var errorMessage: String?
    var gitInfo: GitInfo?
    private(set) var backStack: [URL] = []
    private(set) var forwardStack: [URL] = []

    @ObservationIgnored private var watcher: DirectoryWatcher?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var debounce: Task<Void, Never>?

    init(url: URL, showHidden: Bool = false) {
        self.url = url.standardizedFileURL
        self.showHidden = showHidden
        startWatching()
        reload()
    }

    var title: String { url.displayName }
    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }
    /// Ausgewählte Objekte in Anzeige-Reihenfolge. Auswahl außerhalb der Liste
    /// (z. B. tiefere Spalten in der Spaltenansicht) wird hinten angehängt.
    var selectedItems: [FileItem] {
        let shown = displayedItems.filter { selection.contains($0.url) }
        guard shown.count != selection.count else { return shown }
        let known = Set(shown.map(\.url))
        return shown + selection.subtracting(known).sorted { $0.path < $1.path }.map(FileItem.init(url:))
    }

    // MARK: Navigation

    func navigate(to newURL: URL, selecting: URL? = nil) {
        let target = newURL.standardizedFileURL
        guard target.path != url.path else { reload(); return }
        backStack.append(url)
        forwardStack.removeAll()
        apply(target, selecting: selecting)
    }

    func goBack() {
        guard let prev = backStack.popLast() else { return }
        forwardStack.append(url)
        apply(prev, selecting: nil)
    }

    func goForward() {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(url)
        apply(next, selecting: nil)
    }

    func goUp() {
        let parent = url.deletingLastPathComponent()
        guard parent.path != url.path else { return }
        navigate(to: parent, selecting: url)
    }

    private func apply(_ target: URL, selecting: URL?) {
        url = target
        renamingURL = nil
        selection = selecting.map { [$0.standardizedFileURL] } ?? []
        filterText = ""
        items = []
        gitInfo = nil
        startWatching()
        reload()
    }

    // MARK: Laden

    func reload() {
        let target = url
        let hidden = showHidden
        loadTask?.cancel()
        isLoading = true
        loadTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                DirectoryLoader.load(target, showHidden: hidden)
            }.value
            guard let self, !Task.isCancelled, self.url == target else { return }
            switch result {
            case .success(let loaded):
                self.items = loaded
                self.errorMessage = nil
            case .failure(let error):
                self.items = []
                self.errorMessage = error.localizedDescription
            }
            // Auswahl über den Pfad abgleichen (Ordner-URLs mit/ohne "/" am Ende sind sonst ungleich,
            // z. B. nach Umbenennen/Neu anlegen). Auswahl außerhalb dieses Ordners (tiefere Spalten) bleibt.
            let byPath = Dictionary(self.items.map { ($0.url.path, $0.url) }, uniquingKeysWith: { a, _ in a })
            let dirPath = target.path
            let newSelection = Set(self.selection.compactMap { sel -> URL? in
                if let match = byPath[sel.path] { return match }
                return sel.deletingLastPathComponent().path == dirPath ? nil : sel
            })
            if newSelection != self.selection { self.selection = newSelection }
            self.isLoading = false
            let git = await GitService.shared.info(for: target)
            if self.url == target { self.gitInfo = git }
        }
    }

    private func startWatching() {
        watcher = DirectoryWatcher(url: url) { [weak self] in
            MainActor.assumeIsolated { self?.scheduleReload() }
        }
    }

    private func scheduleReload() {
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            self?.reload()
        }
    }

    private func updateDisplay() {
        var list = items
        let q = filterText.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty {
            list = list.filter { $0.name.localizedCaseInsensitiveContains(q) }
        }
        list = Self.sorted(list, by: sortOrder)
        if foldersFirst {
            list = list.filter(\.isFolder) + list.filter { !$0.isFolder }
        }
        displayedItems = list
    }

    /// Schnellwege für Name, Datum und Größe: `sort(using:)` mit KeyPathComparator ist bei großen
    /// Ordnern (20.000 Dateien) um ein Vielfaches langsamer als der direkte Vergleich und hält dabei
    /// die Oberfläche an. Gleiches Ergebnis; `.localizedStandard` ist derselbe Vergleich wie im Finder.
    private static func sorted(_ list: [FileItem], by order: [KeyPathComparator<FileItem>]) -> [FileItem] {
        guard order.count == 1 else { return list.sorted(using: order) }
        let forward = order[0].order == .forward
        func by<T: Comparable>(_ key: (FileItem) -> T) -> [FileItem] {
            forward ? list.sorted { key($0) < key($1) } : list.sorted { key($0) > key($1) }
        }
        switch order[0].keyPath {
        case \FileItem.name:
            let wanted: ComparisonResult = forward ? .orderedAscending : .orderedDescending
            return list.sorted { $0.name.localizedStandardCompare($1.name) == wanted }
        case \FileItem.modifiedSortKey: return by(\.modifiedSortKey)
        case \FileItem.createdSortKey: return by(\.createdSortKey)
        case \FileItem.sizeSortKey: return by(\.sizeSortKey)
        default: return list.sorted(using: order)
        }
    }
}

/// Eine Seite (links/rechts) mit mehreren Tabs.
@MainActor @Observable
final class PaneState {
    var tabs: [TabState]
    var activeTabID: UUID

    init(url: URL, showHidden: Bool) {
        let t = TabState(url: url, showHidden: showHidden)
        tabs = [t]
        activeTabID = t.id
    }

    var activeTab: TabState { tabs.first { $0.id == activeTabID } ?? tabs[0] }

    func newTab(_ url: URL? = nil) {
        let current = activeTab
        let t = TabState(url: url ?? current.url, showHidden: current.showHidden)
        t.viewMode = current.viewMode
        tabs.append(t)
        activeTabID = t.id
    }

    func closeTab(_ id: UUID) {
        guard tabs.count > 1, let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs.remove(at: idx)
        if activeTabID == id { activeTabID = tabs[min(idx, tabs.count - 1)].id }
    }
}
