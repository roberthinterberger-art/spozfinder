import SwiftUI

/// Eine Fensterhälfte: Tabs, Pfadleiste, Inhalt, Statuszeile.
struct PaneView: View {
    @Environment(AppState.self) private var app
    let side: PaneSide

    private var pane: PaneState { app.pane(side) }
    private var isActive: Bool { app.activeSide == side || !app.dualPane }

    var body: some View {
        let tab = pane.activeTab
        VStack(spacing: 0) {
            TabBar(pane: pane, isActive: isActive)
            PathBar(tab: tab)
            Divider()
            Group {
                if let err = tab.errorMessage {
                    ContentUnavailableView("Ordner nicht lesbar", systemImage: "lock.trianglebadge.exclamationmark",
                                           description: Text(err))
                } else {
                    switch tab.viewMode {
                    case .list: FileListView(tab: tab, side: side)
                    case .icons: FileIconGridView(tab: tab, side: side)
                    case .columns: ColumnBrowserView(tab: tab, side: side)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            StatusBar(tab: tab)
        }
        .overlay(alignment: .top) {
            Rectangle()
                .fill(isActive && app.dualPane ? Color.accentColor : .clear)
                .frame(height: 2)
        }
        .simultaneousGesture(TapGesture().onEnded { app.activeSide = side })
        .onChange(of: tab.selection) {
            guard !tab.selection.isEmpty, app.activeSide != side else { return }
            DispatchQueue.main.async { app.activeSide = side }
        }
        .id(tab.id)
    }
}

struct TabBar: View {
    @Environment(AppState.self) private var app
    let pane: PaneState
    let isActive: Bool

    var body: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 1) {
                    ForEach(pane.tabs) { tab in
                        let selected = tab.id == pane.activeTabID
                        HStack(spacing: 4) {
                            Image(nsImage: IconCache.shared.icon(for: tab.url))
                                .resizable().frame(width: 14, height: 14)
                            Text(tab.title).lineLimit(1).font(.callout)
                            if pane.tabs.count > 1 {
                                Button { pane.closeTab(tab.id) } label: {
                                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                                }
                                .buttonStyle(.plain).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .frame(minWidth: 90, maxWidth: 200)
                        .background(selected ? Color(nsColor: .controlBackgroundColor) : Color.clear)
                        .overlay(alignment: .bottom) {
                            if selected { Rectangle().fill(isActive ? Color.accentColor : .secondary).frame(height: 2) }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { pane.activeTabID = tab.id }
                        .dropDestination(for: URL.self) { urls, _ in app.handleDrop(urls, into: tab.url) }
                        .contextMenu {
                            Button("Tab schließen") { pane.closeTab(tab.id) }.disabled(pane.tabs.count < 2)
                            Button("Tab duplizieren") { pane.newTab(tab.url) }
                            Button("Lesezeichen hinzufügen") { app.bookmarks.add(tab.url) }
                        }
                    }
                }
            }
            Button { pane.newTab() } label: { Image(systemName: "plus") }
                .buttonStyle(.plain).padding(.horizontal, 8).help("Neuer Tab (⌘T)")
        }
        .frame(height: 26)
        .background(.bar)
    }
}

/// Klickbare Pfad-Brotkrumen; Doppelklick → Pfad eintippen.
/// Jeder Ordner lässt sich wegziehen (z. B. ins Terminal, in eine andere App oder einen anderen Ordner).
struct PathBar: View {
    @Environment(AppState.self) private var app
    let tab: TabState
    @ViewState private var editing = false
    @ViewState private var text = ""
    @FocusState private var focused: Bool

    private var components: [URL] {
        var list: [URL] = []
        var u = tab.url
        while true {
            list.insert(u, at: 0)
            let parent = u.deletingLastPathComponent()
            if parent.path == u.path || u.path == "/" { break }
            u = parent
        }
        return list
    }

    var body: some View {
        HStack(spacing: 2) {
            if editing {
                TextField("Pfad", text: $text)
                    .textFieldStyle(.plain)
                    .font(.callout.monospaced())
                    .focused($focused)
                    .onSubmit {
                        let path = (text as NSString).expandingTildeInPath
                        if FileManager.default.fileExists(atPath: path) { tab.navigate(to: URL(fileURLWithPath: path)) } else { NSSound.beep() }
                        editing = false
                    }
                    .onExitCommand { editing = false }
                    .onChange(of: focused) { if !focused { editing = false } }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        ForEach(Array(components.enumerated()), id: \.offset) { idx, url in
                            if idx > 0 {
                                Image(systemName: "chevron.right").font(.system(size: 8)).foregroundStyle(.tertiary)
                            }
                            Button { tab.navigate(to: url) } label: {
                                HStack(spacing: 3) {
                                    Image(nsImage: IconCache.shared.icon(for: url)).resizable().frame(width: 14, height: 14)
                                    Text(url.displayName).font(.callout)
                                }
                                .padding(.horizontal, 4).padding(.vertical, 2)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .onDrag { FileDrag.provider(url) }
                            .dropDestination(for: URL.self) { urls, _ in app.handleDrop(urls, into: url) }
                        }
                    }
                }
                Spacer(minLength: 0)
                Button {
                    text = tab.url.path
                    editing = true
                    focused = true
                } label: { Image(systemName: "pencil") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Pfad eingeben")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 26)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            text = tab.url.path
            editing = true
            focused = true
        }
    }
}

struct StatusBar: View {
    let tab: TabState
    @ViewState private var freeSpace: Int64?

    var body: some View {
        let sel = tab.selectedItems
        let selSize = sel.compactMap(\.size).reduce(0, +)
        HStack(spacing: 10) {
            if tab.isLoading { ProgressView().controlSize(.mini) }
            Text("\(tab.displayedItems.count) Objekte")
            if !sel.isEmpty {
                Text("\(sel.count) ausgewählt" + (selSize > 0 ? " (\(Fmt.size(selSize)))" : ""))
            }
            if let git = tab.gitInfo {
                Label(git.branch, systemImage: "arrow.triangle.branch")
                    .foregroundStyle(.orange)
                if git.ahead > 0 || git.behind > 0 { Text("↑\(git.ahead) ↓\(git.behind)") }
            }
            Spacer()
            if let free = freeSpace { Text("\(Fmt.size(free)) verfügbar") }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(.bar)
        .task(id: tab.url) {
            let v = try? tab.url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            freeSpace = v?.volumeAvailableCapacityForImportantUsage
        }
    }
}
