import SwiftUI

/// Suche nach Name, Inhalt oder über Spotlight, mit Filtern und Live-Ergebnissen.
struct SearchView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    let root: URL

    @ViewState private var searchRoot: URL?
    @ViewState private var options = SearchOptions()
    @ViewState private var minSizeText = ""
    @ViewState private var maxSizeText = ""
    @ViewState private var results: [SearchResult] = []
    @ViewState private var selection: Set<URL> = []
    @ViewState private var sortOrder: [KeyPathComparator<SearchResult>] = [KeyPathComparator(\SearchResult.name, comparator: .localizedStandard)]
    @ViewState private var isSearching = false
    @ViewState private var scanned = 0
    @ViewState private var startedAt: Date?
    @ViewState private var duration: TimeInterval?
    @ViewState private var task: Task<Void, Never>?
    @ViewState private var spotlight = SpotlightSearch()
    @ViewState private var showFilters = true
    @ViewState private var message: String?
    @FocusState private var queryFocused: Bool

    private var currentRoot: URL { searchRoot ?? root }

    var body: some View {
        VStack(spacing: 0) {
            header
            if showFilters { filters }
            Divider()
            resultTable
            Divider()
            footer
        }
        .frame(minWidth: 900, idealWidth: 960, minHeight: 600, idealHeight: 660)
        .onAppear { queryFocused = true }
        .onDisappear { cancel() }
    }

    // MARK: Kopf

    private var header: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(placeholder, text: $options.query)
                    .textFieldStyle(.roundedBorder)
                    .font(.title3)
                    .focused($queryFocused)
                    .onSubmit(start)
                Picker("", selection: $options.mode) {
                    ForEach(SearchMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                if isSearching {
                    Button("Abbrechen", action: cancel).keyboardShortcut(".", modifiers: .command)
                } else {
                    Button("Suchen", action: start)
                        .keyboardShortcut(.defaultAction)
                        .disabled(options.query.isEmpty)
                }
            }
            HStack(spacing: 6) {
                Text("Suchen in:").foregroundStyle(.secondary)
                Image(nsImage: IconCache.shared.icon(for: currentRoot)).resizable().frame(width: 16, height: 16)
                Text(currentRoot.path).lineLimit(1).truncationMode(.middle)
                    .help(currentRoot.path)
                Spacer()
                Button("Aktueller Ordner") { setRoot(app.activeDirectory) }.buttonStyle(.link)
                Button("Benutzerordner") { setRoot(FileManager.default.homeDirectoryForCurrentUser) }.buttonStyle(.link)
                Button("Volume „/“") { setRoot(URL(fileURLWithPath: "/")) }.buttonStyle(.link)
                Button("Ordner wählen …", action: chooseRoot)
                Button { withAnimation { showFilters.toggle() } } label: {
                    Image(systemName: "line.3.horizontal.decrease.circle" + (showFilters ? ".fill" : ""))
                }
                .buttonStyle(.borderless)
                .help("Filter ein/aus")
            }
            .font(.callout)
        }
        .padding(12)
    }

    private var placeholder: String {
        switch options.mode {
        case .name: "Dateiname …"
        case .content: "Text in Dateien …"
        case .spotlight: "Spotlight-Suche (Name oder Inhalt) …"
        }
    }

    // MARK: Filter

    private var filters: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                if options.mode != .spotlight {
                    Picker("Abgleich", selection: $options.nameMatch) {
                        ForEach(NameMatch.allCases) { Text($0.title).tag($0) }
                    }
                    .fixedSize()
                    Toggle("Groß/Klein", isOn: $options.caseSensitive).toggleStyle(.checkbox)
                }
                Picker("Art", selection: $options.kind) {
                    ForEach(KindFilter.allCases) { Text($0.title).tag($0) }
                }
                .fixedSize()
                Picker("Geändert", selection: $options.date) {
                    ForEach(DateFilter.allCases) { Text($0.title).tag($0) }
                }
                .fixedSize()
                Spacer()
            }
            HStack(spacing: 14) {
                HStack(spacing: 4) {
                    Text("Größe (MB)")
                    TextField("min", text: $minSizeText).frame(width: 60)
                    Text("–")
                    TextField("max", text: $maxSizeText).frame(width: 60)
                }
                if options.mode != .spotlight {
                    Stepper(options.maxDepth == 0 ? "Tiefe: unbegrenzt" : "Tiefe: \(options.maxDepth)",
                            value: $options.maxDepth, in: 0...50)
                        .fixedSize()
                }
                Toggle("Unsichtbare", isOn: $options.includeHidden).toggleStyle(.checkbox)
                if options.mode != .spotlight {
                    Toggle("Pakete durchsuchen", isOn: $options.searchPackages).toggleStyle(.checkbox)
                }
                if options.mode == .content {
                    HStack(spacing: 4) {
                        Text("max. Dateigröße")
                        TextField("", value: $options.contentMaxMB, format: .number).frame(width: 50)
                        Text("MB")
                    }
                }
                Spacer()
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    // MARK: Ergebnisse

    private var sortedResults: [SearchResult] { results.sorted(using: sortOrder) }

    private var resultTable: some View {
        Table(sortedResults, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Name", value: \.name, comparator: .localizedStandard) { r in
                HStack(spacing: 6) {
                    Image(nsImage: IconCache.shared.icon(for: r.url)).resizable().frame(width: 16, height: 16)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(r.name).lineLimit(1).truncationMode(.middle)
                        if let s = r.snippet {
                            Text(s).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
            }
            .width(min: 180, ideal: 300)
            TableColumn("Ordner", value: \.folder, comparator: .localizedStandard) { r in
                Text(r.folder).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head).help(r.url.path)
            }
            .width(min: 120, ideal: 280)
            TableColumn("Größe", value: \.sizeKey) { r in
                Text(r.isDirectory ? "–" : Fmt.size(r.size))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 60, ideal: 80)
            TableColumn("Geändert", value: \.modified) { r in
                Text(r.modified == .distantPast ? "–" : Fmt.date(r.modified)).foregroundStyle(.secondary)
            }
            .width(min: 110, ideal: 150)
        }
        .contextMenu(forSelectionType: URL.self) { urls in
            contextMenu(Array(urls))
        } primaryAction: { urls in
            if let u = urls.first { reveal(u) }
        }
        .overlay {
            if results.isEmpty {
                if isSearching {
                    ProgressView("Suche läuft …")
                } else if let message {
                    ContentUnavailableView(message, systemImage: "magnifyingglass")
                } else {
                    ContentUnavailableView("Suchbegriff eingeben und ↩ drücken", systemImage: "magnifyingglass")
                }
            }
        }
    }

    @ViewBuilder
    private func contextMenu(_ urls: [URL]) -> some View {
        if !urls.isEmpty {
            Button("Öffnen") { urls.forEach { NSWorkspace.shared.open($0) } }
            if let u = urls.first, urls.count == 1 {
                Button("Im Spozfinder zeigen") { reveal(u) }
                if u.isBrowsableFolder {
                    Button("In neuem Tab öffnen") { app.openInNewTab(u); dismiss() }
                }
            }
            Button("Im Finder zeigen") { app.revealInFinder(urls) }
            Button("Pfad kopieren") { app.copyPaths(urls) }
            Button("Quick Look") { QuickLookPanel.shared.toggle(urls: urls) }
            Button("Zum Drop Stack hinzufügen") { app.dropStack.add(urls) }
            Divider()
            Button("In den Papierkorb legen", role: .destructive) {
                app.fileOps.trash(urls)
                let set = Set(urls)
                results.removeAll { set.contains($0.url) }
                selection.subtract(set)
            }
        }
    }

    // MARK: Fußzeile

    private var footer: some View {
        HStack(spacing: 10) {
            if isSearching {
                ProgressView().controlSize(.small)
                if let startedAt {
                    TimelineView(.periodic(from: startedAt, by: 0.5)) { ctx in
                        Text(String(format: "%.1f s", ctx.date.timeIntervalSince(startedAt)))
                            .monospacedDigit()
                    }
                }
                if options.mode != .spotlight { Text("\(scanned) Objekte geprüft").monospacedDigit() }
            } else if let duration {
                Text(String(format: "Fertig in %.1f s", duration))
            }
            Text("\(results.count) Treffer").bold().monospacedDigit()
            if results.count >= options.resultLimit {
                Text("(Limit erreicht)").foregroundStyle(.orange)
            }
            if !selection.isEmpty { Text("\(selection.count) ausgewählt") }
            Spacer()
            Button("Im Spozfinder zeigen") { if let u = selection.first { reveal(u) } }
                .disabled(selection.count != 1)
            Button("Schließen") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(10)
    }

    // MARK: Aktionen

    private func setRoot(_ url: URL) {
        searchRoot = url
        if isSearching { start() }
    }

    private func chooseRoot() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = currentRoot
        panel.prompt = "Auswählen"
        if panel.runModal() == .OK, let u = panel.url { setRoot(u) }
    }

    private func parseMB(_ s: String) -> Double? {
        Double(s.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces))
    }

    private func start() {
        cancel()
        guard !options.query.isEmpty else { return }
        var opts = options
        opts.minSizeMB = parseMB(minSizeText)
        opts.maxSizeMB = parseMB(maxSizeText)
        if opts.mode != .spotlight,
           !TextMatcher(query: opts.query, match: opts.nameMatch, caseSensitive: opts.caseSensitive, anchored: true).isValid {
            message = "Ungültiger regulärer Ausdruck"
            results = []
            return
        }
        results = []
        selection = []
        scanned = 0
        duration = nil
        message = nil
        startedAt = Date()
        isSearching = true
        let rootURL = currentRoot

        if opts.mode == .spotlight {
            spotlight.start(root: rootURL, options: opts) { found in
                results = found
                finish()
            }
            return
        }

        let onBatch: @MainActor ([SearchResult]) -> Void = { batch in results.append(contentsOf: batch) }
        let onProgress: @MainActor (Int) -> Void = { n in scanned = n }
        let onDone: @MainActor () -> Void = { finish() }
        task = Task.detached(priority: .userInitiated) {
            await SearchEngine.run(root: rootURL, options: opts, onBatch: onBatch, onProgress: onProgress)
            let cancelled = Task.isCancelled
            await MainActor.run { if !cancelled { onDone() } }
        }
    }

    private func finish() {
        isSearching = false
        if let startedAt { duration = Date().timeIntervalSince(startedAt) }
        if results.isEmpty { message = "Keine Treffer" }
    }

    private func cancel() {
        task?.cancel()
        task = nil
        spotlight.stop()
        if isSearching { finish() }
    }

    private func reveal(_ url: URL) {
        let parent = url.deletingLastPathComponent().standardizedFileURL
        let tab = app.activeTab
        if tab.url == parent {
            tab.selection = [url.standardizedFileURL]
        } else {
            tab.navigate(to: parent, selecting: url)
        }
        dismiss()
    }
}
