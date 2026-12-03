import SwiftUI

struct MainWindow: View {
    @Environment(AppState.self) private var app
    @ViewState private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        @Bindable var app = app
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 170, ideal: 210, max: 320)
        } detail: {
            VSplitView {
                HSplitView {
                    PaneView(side: .left)
                        .frame(minWidth: 320)
                    if app.dualPane {
                        PaneView(side: .right)
                            .frame(minWidth: 320)
                    }
                }
                .frame(minHeight: 250)
                if let panel = app.bottomPanel {
                    BottomPanelView(panel: panel)
                        .frame(minHeight: 120, idealHeight: 230)
                }
            }
            .inspector(isPresented: $app.showInspector) {
                InspectorView()
                    .inspectorColumnWidth(min: 220, ideal: 280, max: 480)
            }
        }
        .searchable(text: Binding(get: { app.activeTab.filterText },
                                  set: { app.activeTab.filterText = $0 }),
                    placement: .toolbar, prompt: "Filtern")
        .toolbar { toolbarContent }
        .navigationTitle(app.activeTab.title)
        .navigationSubtitle(app.activeTab.url.path)
        .sheet(item: $app.sheet) { sheet in
            sheetView(sheet).environment(app)
        }
        .overlay(alignment: .top) {
            if app.showCommandPalette {
                ZStack(alignment: .top) {
                    Color.black.opacity(0.15)
                        .ignoresSafeArea()
                        .onTapGesture { app.showCommandPalette = false }
                    CommandPaletteView()
                        .padding(.top, 60)
                }
            }
        }
        .onChange(of: app.left.activeTab.url) { app.persistPaths() }
        .onChange(of: app.right.activeTab.url) { app.persistPaths() }
        .onChange(of: app.dualPane) { app.persistPaths() }
        // Aufträge von anderen Apps (spozfinder://…, z. B. aus Bertfinity)
        .onChange(of: BridgeInbox.shared.revision) { app.handleBridgeRequests() }
        .onAppear { app.handleBridgeRequests() }
        // Einmal am Tag bei GitHub nach einer neuen Version fragen (abschaltbar, siehe Updater)
        .task { await app.checkForUpdatesIfDue() }
    }

    @ViewBuilder
    private func sheetView(_ sheet: ActiveSheet) -> some View {
        switch sheet {
        case .prompt(let req): PromptSheet(request: req)
        case .batchRename(let urls): BatchRenameView(urls: urls)
        case .search(let root): SearchView(root: root)
        case .duplicates(let root): DuplicateFinderView(root: root)
        case .diskUsage(let root): DiskUsageView(root: root)
        case .compare(let a, let b): CompareView(left: a, right: b)
        case .textEditor(let url): TextEditorView(url: url)
        case .bridgeUpload(let r): BridgeUploadSheet(request: r)
        case .update: UpdateSheet()
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { app.activeTab.goBack() } label: { Label("Zurück", systemImage: "chevron.left") }
                .disabled(!app.activeTab.canGoBack)
                .help("Zurück (⌘[)")
            Button { app.activeTab.goForward() } label: { Label("Vorwärts", systemImage: "chevron.right") }
                .disabled(!app.activeTab.canGoForward)
                .help("Vorwärts (⌘])")
            Button { app.activeTab.goUp() } label: { Label("Hoch", systemImage: "arrow.up") }
                .help("Übergeordneter Ordner (⌘↑)")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Picker("Ansicht", selection: Binding(get: { app.activeTab.viewMode }, set: { app.activeTab.viewMode = $0 })) {
                ForEach(ViewMode.allCases) { m in Label(m.title, systemImage: m.icon).tag(m) }
            }
            .pickerStyle(.segmented)
            .help("Ansicht (⌘1/2/3)")

            Button { app.dualPane.toggle() } label: {
                Label("Zwei Fenster", systemImage: app.dualPane ? "rectangle.split.2x1.fill" : "rectangle.split.2x1")
            }.help("Zweites Fenster ein/aus (⇧⌘U)")

            Button { app.activeTab.showHidden.toggle() } label: {
                Label("Unsichtbare", systemImage: app.activeTab.showHidden ? "eye.fill" : "eye.slash")
            }.help("Unsichtbare Dateien (⇧⌘.)")

            Menu {
                Button("Neuer Ordner", systemImage: "folder.badge.plus") { app.newFolder() }
                Button("Neue Datei", systemImage: "doc.badge.plus") { app.newFile() }
                Divider()
                Button("Suchen …", systemImage: "magnifyingglass") { app.sheet = .search(app.activeDirectory) }
                Button("Stapel-Umbenennen …", systemImage: "character.cursor.ibeam") { app.sheet = .batchRename(app.selectedURLs) }
                Button("Speicherplatz-Analyse …", systemImage: "chart.pie") { app.sheet = .diskUsage(app.activeDirectory) }
                Button("Duplikate finden …", systemImage: "doc.on.doc") { app.sheet = .duplicates(app.activeDirectory) }
                Button("Vergleichen …", systemImage: "rectangle.split.2x1") { app.compare() }
            } label: {
                Label("Werkzeuge", systemImage: "wrench.and.screwdriver")
            }.help("Werkzeuge")

            ForEach(BottomPanel.allCases) { p in
                Button { app.toggleBottom(p) } label: { Label(p.title, systemImage: p.icon) }
                    .help(p.title)
                    .foregroundStyle(app.bottomPanel == p ? Color.accentColor : .primary)
            }

            Button { app.showCommandPalette.toggle() } label: { Label("Befehle", systemImage: "command") }
                .help("Befehlspalette (⌘K)")
            Button { app.showInspector.toggle() } label: { Label("Informationen", systemImage: "sidebar.right") }
                .help("Informationen (⌥⌘I)")
        }
    }
}

struct BottomPanelView: View {
    @Environment(AppState.self) private var app
    let panel: BottomPanel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                ForEach(BottomPanel.allCases) { p in
                    Button { app.bottomPanel = p } label: {
                        Label(p.title, systemImage: p.icon)
                            .font(.caption)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(p == panel ? Color.accentColor.opacity(0.2) : .clear, in: .rect(cornerRadius: 5))
                    }.buttonStyle(.plain)
                }
                Spacer()
                Button { app.bottomPanel = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).help("Schließen")
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(.bar)
            Divider()
            switch panel {
            case .terminal: TerminalPanel()
            case .dropStack: DropStackView()
            case .operations: OperationsView()
            }
        }
    }
}
