import SwiftUI

/// Eine Spalte der Spaltenansicht: Inhalt eines Ordners, selbst beobachtet.
@MainActor @Observable
final class ColumnModel: Identifiable {
    let id = UUID()
    let url: URL
    private(set) var items: [FileItem] = []
    var selection: Set<URL> = []
    var showHidden: Bool { didSet { if oldValue != showHidden { reload() } } }
    private(set) var loaded = false

    @ObservationIgnored private var watcher: DirectoryWatcher?
    @ObservationIgnored private var debounce: Task<Void, Never>?

    init(url: URL, showHidden: Bool) {
        self.url = url
        self.showHidden = showHidden
        reload()
        watcher = DirectoryWatcher(url: url) { [weak self] in
            MainActor.assumeIsolated { self?.scheduleReload() }
        }
    }

    func reload() {
        let u = url, hidden = showHidden
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { DirectoryLoader.load(u, showHidden: hidden) }.value
            guard let self else { return }
            var list = (try? result.get()) ?? []
            list.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            self.items = list.filter(\.isFolder) + list.filter { !$0.isFolder }
            let existing = Set(self.items.map(\.url))
            let kept = self.selection.filter { existing.contains($0) }
            if kept != self.selection { self.selection = kept }
            self.loaded = true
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
}

/// Miller-Spalten wie im Finder.
struct ColumnBrowserView: View {
    @Environment(AppState.self) private var app
    let tab: TabState
    let side: PaneSide

    @ViewState private var columns: [ColumnModel] = []
    @ViewState private var previewURL: URL?
    @FocusState private var focusedColumn: Int?

    private let columnWidth: CGFloat = 220

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(Array(columns.enumerated()), id: \.element.id) { index, column in
                        columnView(column, index: index)
                            .frame(width: columnWidth)
                        Divider()
                    }
                    if let previewURL {
                        ColumnPreview(url: previewURL)
                            .frame(width: 260)
                            .id(previewURL)
                    }
                    Color.clear.frame(width: 1).id("end")
                }
                .frame(maxHeight: .infinity)
            }
            .onChange(of: columns.count) { scrollToEnd(proxy) }
            .onChange(of: previewURL) { scrollToEnd(proxy) }
        }
        .onAppear { reset() }
        .onChange(of: tab.url) { reset() }
        .onChange(of: tab.showHidden) {
            for c in columns { c.showHidden = tab.showHidden }
        }
        .onChange(of: tab.items) {
            // Tab hat neu geladen (z. B. nach Datei-Operation) → erste Spalte auffrischen
            columns.first?.reload()
        }
    }

    // MARK: Spalte

    @ViewBuilder
    private func columnView(_ column: ColumnModel, index: Int) -> some View {
        @Bindable var column = column
        List(selection: $column.selection) {
            ForEach(column.items) { [column, tab] item in
                Group {
                    if tab.renamingURL == item.url {
                        HStack(spacing: 6) {
                            Image(nsImage: IconCache.shared.icon(for: item.url))
                                .resizable().frame(width: 16, height: 16)
                            InlineRenameField(url: item.url, isFolder: item.isFolder) { name in
                                if let new = app.commitInlineRename(item.url, to: name, in: tab) {
                                    column.selection = [new]
                                }
                            } onCancel: {
                                tab.renamingURL = nil
                            }
                        }
                    } else {
                        ColumnRow(item: item,
                                  git: tab.gitInfo?.states[item.url],
                                  dimmed: app.clipboard.cutURLs.contains(item.url) || item.isHidden,
                                  isSoleSelection: { [weak column] in column?.selection == [item.url] },
                                  beginRename: { [weak tab] in
                                      app.activeSide = side
                                      tab?.renamingURL = item.url
                                  })
                    }
                }
                    .tag(item.url)
                    .itemProvider { FileDrag.provider(item.url) }
                    .dropDestination(for: URL.self) { urls, _ in
                        app.handleDrop(urls, into: item.isFolder ? item.url : column.url)
                    }
            }
        }
        .listStyle(.inset)
        .focused($focusedColumn, equals: index)
        .contextMenu(forSelectionType: URL.self) { urls in
            FileContextMenu(urls: Array(urls), tab: tab)
        } primaryAction: { urls in
            app.activeSide = side
            app.open(Array(urls), in: tab)
        }
        .dropDestination(for: URL.self) { urls, _ in app.handleDrop(urls, into: column.url) }
        .onChange(of: column.selection) { selectionChanged(at: index) }
        .onKeyPress(.leftArrow) { tab.renamingURL != nil ? .ignored : moveLeft(from: index) }
        .onKeyPress(.rightArrow) { tab.renamingURL != nil ? .ignored : moveRight(from: index) }
        .onKeyPress(.space) { [tab] in
            if tab.renamingURL != nil { return .ignored }
            QuickLookPanel.shared.toggle(urls: Array(column.selection)) { [weak tab] in tab.map { Array($0.selection) } ?? [] }
            return .handled
        }
        .onCopyCommand {
            let urls = Array(column.selection)
            app.clipboard.copy(urls)
            return urls.map { NSItemProvider(object: $0 as NSURL) }
        }
        .onCutCommand {
            let urls = Array(column.selection)
            app.clipboard.cut(urls)
            return urls.map { NSItemProvider(object: $0 as NSURL) }
        }
        .onPasteCommand(of: [.fileURL]) { _ in app.paste(into: column.url) }
        .onDeleteCommand { if tab.renamingURL == nil { app.trash(Array(column.selection)) } }
        .overlay {
            RemoteDropCatcher(app: app, fallback: column.url, items: { [weak column] in column?.items ?? [] })
        }
        .overlay {
            if column.loaded && column.items.isEmpty {
                Text("Leer").foregroundStyle(.tertiary).allowsHitTesting(false)
            }
        }
    }

    // MARK: Logik

    private func reset() {
        let root = ColumnModel(url: tab.url, showHidden: tab.showHidden)
        let parentSel = tab.selection.filter { $0.deletingLastPathComponent().standardizedFileURL == tab.url.standardizedFileURL }
        root.selection = parentSel
        columns = [root]
        previewURL = nil
        if parentSel.count == 1 { selectionChanged(at: 0) }
    }

    private func selectionChanged(at index: Int) {
        guard columns.indices.contains(index) else { return }
        app.activeSide = side
        let sel = columns[index].selection

        if sel.count == 1, let u = sel.first, u.isBrowsableFolder {
            // Bestehende nächste Spalte behalten, wenn sie schon diesen Ordner zeigt
            if columns.count > index + 1, columns[index + 1].url == u {
                if columns.count > index + 2 { columns.removeSubrange((index + 2)...) }
            } else {
                if columns.count > index + 1 { columns.removeSubrange((index + 1)...) }
                columns.append(ColumnModel(url: u, showHidden: tab.showHidden))
            }
            previewURL = nil
        } else {
            if columns.count > index + 1 { columns.removeSubrange((index + 1)...) }
            previewURL = sel.count == 1 ? sel.first : nil
        }

        // Tab-Auswahl = tiefste nicht-leere Auswahl
        if sel.isEmpty, index > 0 {
            tab.selection = columns[index - 1].selection
        } else {
            tab.selection = sel
        }
    }

    private func moveLeft(from index: Int) -> KeyPress.Result {
        guard index > 0 else { return .ignored }
        columns[index].selection = []
        focusedColumn = index - 1
        return .handled
    }

    private func moveRight(from index: Int) -> KeyPress.Result {
        guard columns.count > index + 1, let first = columns[index + 1].items.first else { return .ignored }
        columns[index + 1].selection = [first.url]
        focusedColumn = index + 1
        return .handled
    }

    private func scrollToEnd(_ proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo("end", anchor: .trailing) }
    }
}

private struct ColumnRow: View {
    let item: FileItem
    var git: GitFileState?
    var dimmed: Bool
    var isSoleSelection: () -> Bool
    var beginRename: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(nsImage: IconCache.shared.icon(for: item.url))
                .resizable().frame(width: 16, height: 16)
            Text(item.name).lineLimit(1).truncationMode(.middle)
                .slowClickRename(isSoleSelection: isSoleSelection, begin: beginRename)
            ForEach(item.tags, id: \.self) { tag in
                if let c = FinderTag.color(forTagName: tag) {
                    Circle().fill(Color(nsColor: c)).frame(width: 7, height: 7)
                }
            }
            Spacer(minLength: 0)
            if let git {
                Text(git.letter).font(.caption2.monospaced().bold()).foregroundStyle(git.color)
            }
            if item.isFolder {
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .opacity(dimmed ? 0.5 : 1)
    }
}

/// Vorschauspalte für eine ausgewählte Datei.
private struct ColumnPreview: View {
    let url: URL
    @ViewState private var item: FileItem?

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                ThumbnailImage(url: url, size: 180)
                    .frame(width: 180, height: 180)
                    .padding(.top, 16)
                Text(url.lastPathComponent)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                if let item {
                    Text(item.kind).font(.caption).foregroundStyle(.secondary)
                    InfoGrid(rows: [
                        ("Größe", item.size.map(Fmt.size) ?? "–"),
                        ("Erstellt", item.created.map(Fmt.date) ?? "–"),
                        ("Geändert", item.modified.map(Fmt.date) ?? "–"),
                    ])
                }
                Button("Quick Look") { QuickLookPanel.shared.toggle(urls: [url]) }
                    .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
        }
        .task(id: url) {
            let u = url
            item = await Task.detached { FileItem(url: u) }.value
        }
    }
}
