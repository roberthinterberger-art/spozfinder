import SwiftUI

struct FileListView: View {
    @Environment(AppState.self) private var app
    @Bindable var tab: TabState
    let side: PaneSide
    @AppStorage("calculateFolderSizes") private var calcFolderSizes = false

    var body: some View {
        // Server-Einträge nimmt eine AppKit-Fläche ÜBER der Tabelle an (siehe RemoteDropCatcher).
        table.overlay {
            RemoteDropCatcher(app: app, fallback: tab.url, items: { [weak tab] in tab?.displayedItems ?? [] })
        }
    }

    private var table: some View {
        Table(of: FileItem.self, selection: $tab.selection, sortOrder: $tab.sortOrder) {
            TableColumn("Name", value: \.name, comparator: .localizedStandard) { [tab] item in
                if tab.renamingURL == item.url {
                    HStack(spacing: 6) {
                        Image(nsImage: IconCache.shared.icon(for: item.url))
                            .resizable()
                            .frame(width: 16, height: 16)
                        InlineRenameField(url: item.url, isFolder: item.isFolder) { name in
                            app.commitInlineRename(item.url, to: name, in: tab)
                        } onCancel: {
                            tab.renamingURL = nil
                        }
                    }
                } else {
                    FileNameCell(item: item, git: tab.gitInfo?.states[item.url],
                                 dimmed: app.clipboard.cutURLs.contains(item.url) || item.isHidden,
                                 isSoleSelection: { [weak tab] in tab?.selection == [item.url] },
                                 beginRename: { [weak tab] in
                                     app.activeSide = side
                                     tab?.renamingURL = item.url
                                 })
                }
            }
            .width(min: 160, ideal: 320)

            TableColumn("Änderungsdatum", value: \.modifiedSortKey) { item in
                Text(item.modified.map(Fmt.date) ?? "–").foregroundStyle(.secondary)
            }
            .width(min: 110, ideal: 150)

            TableColumn("Größe", value: \.sizeSortKey) { item in
                Text(sizeText(item))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .onAppear { if item.isFolder && calcFolderSizes { app.folderSizes.request(item.url) } }
            }
            .width(min: 60, ideal: 80)

            TableColumn("Art", value: \.kind) { item in
                Text(item.kind).foregroundStyle(.secondary)
            }
            .width(min: 70, ideal: 120)

            TableColumn("Erstellt", value: \.createdSortKey) { item in
                Text(item.created.map(Fmt.date) ?? "–").foregroundStyle(.secondary)
            }
            .width(min: 90, ideal: 140)
        } rows: {
            ForEach(tab.displayedItems) { item in
                TableRow(item)
                    .itemProvider { FileDrag.provider(item.url) }
                    .dropDestination(for: URL.self) { urls in
                        _ = app.handleDrop(urls, into: item.isFolder ? item.url : tab.url)
                    }
            }
        }
        .contextMenu(forSelectionType: URL.self) { urls in
            FileContextMenu(urls: Array(urls), tab: tab)
        } primaryAction: { urls in
            app.activeSide = side
            app.open(Array(urls), in: tab)
        }
        .onCopyCommand {
            app.activeSide = side
            let urls = tab.selectedItems.map(\.url)
            app.clipboard.copy(urls)
            return urls.map { NSItemProvider(object: $0 as NSURL) }
        }
        .onCutCommand {
            app.activeSide = side
            let urls = tab.selectedItems.map(\.url)
            app.clipboard.cut(urls)
            return urls.map { NSItemProvider(object: $0 as NSURL) }
        }
        .onPasteCommand(of: [.fileURL]) { _ in
            app.paste(into: tab.url)
        }
        .onDeleteCommand { if tab.renamingURL == nil { app.trash(tab.selectedItems.map(\.url)) } }
        .onKeyPress(.space) { [tab] in
            if tab.renamingURL != nil { return .ignored }
            QuickLookPanel.shared.toggle(urls: tab.selectedItems.map(\.url)) { [weak tab] in tab?.selectedItems.map(\.url) ?? [] }
            return .handled
        }
        .onKeyPress(.return) {
            if tab.renamingURL != nil { return .ignored }
            // Wie im Finder: Enter = Umbenennen
            guard tab.selection.count == 1, let u = tab.selection.first else { return .ignored }
            app.activeSide = side
            tab.renamingURL = u
            return .handled
        }
        .dropDestination(for: URL.self) { urls, _ in app.handleDrop(urls, into: tab.url) }
        .overlay {
            if tab.displayedItems.isEmpty && !tab.isLoading {
                Text(tab.filterText.isEmpty ? "Leerer Ordner" : "Keine Treffer")
                    .foregroundStyle(.tertiary)
                    .allowsHitTesting(false)
            }
        }
    }

    private func sizeText(_ item: FileItem) -> String {
        if item.isFolder {
            if let s = app.folderSizes.sizes[item.url] { return Fmt.size(s) }
            return "–"
        }
        return item.size.map(Fmt.size) ?? "–"
    }
}

struct FileNameCell: View {
    let item: FileItem
    var git: GitFileState?
    var dimmed = false
    var isSoleSelection: (() -> Bool)?
    var beginRename: (() -> Void)?

    var body: some View {
        HStack(spacing: 6) {
            Image(nsImage: IconCache.shared.icon(for: item.url))
                .resizable()
                .frame(width: 16, height: 16)
            Text(item.name)
                .lineLimit(1)
                .truncationMode(.middle)
                .slowClickRename(isSoleSelection: { isSoleSelection?() ?? false },
                                 begin: { beginRename?() })
            if item.isSymlink {
                Image(systemName: "arrow.turn.up.right").font(.caption2).foregroundStyle(.secondary)
            }
            ForEach(item.tags, id: \.self) { tag in
                if let c = FinderTag.color(forTagName: tag) {
                    Circle().fill(Color(nsColor: c)).frame(width: 8, height: 8).help(tag)
                }
            }
            Spacer(minLength: 0)
            if let git {
                Text(git.letter)
                    .font(.caption.monospaced().bold())
                    .foregroundStyle(git.color)
                    .help("Git-Status")
            }
        }
        .opacity(dimmed ? 0.5 : 1)
    }
}
