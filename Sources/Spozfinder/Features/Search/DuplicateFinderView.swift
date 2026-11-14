import SwiftUI

/// Findet identische Dateien (Größe → 64-KB-Hash → SHA-256) und räumt sie auf.
struct DuplicateFinderView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    let root: URL

    @ViewState private var scanRoot: URL?
    @ViewState private var options = DuplicateScanOptions()
    @ViewState private var minSizeKB: Double = 1
    @ViewState private var groups: [DuplicateGroup] = []
    @ViewState private var marked: Set<URL> = []
    @ViewState private var focused: URL?
    @ViewState private var progress: DuplicateProgress?
    @ViewState private var task: Task<Void, Never>?
    @ViewState private var hasScanned = false
    @ViewState private var confirmTrash = false
    @ViewState private var warning: String?

    private var currentRoot: URL { scanRoot ?? root }
    private var isScanning: Bool { task != nil }

    enum KeepRule: String, CaseIterable, Identifiable {
        case oldest, newest, shortestPath
        var id: String { rawValue }
        var title: String {
            switch self { case .oldest: "Älteste behalten"; case .newest: "Neueste behalten"; case .shortestPath: "Kürzesten Pfad behalten" }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if groups.isEmpty {
                placeholder.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    groupList.frame(minWidth: 480)
                    previewPane.frame(minWidth: 220, idealWidth: 260, maxWidth: 340)
                }
            }
            Divider()
            footer
        }
        .frame(minWidth: 860, idealWidth: 900, minHeight: 580, idealHeight: 640)
        .onDisappear { task?.cancel() }
        .alert("Markierte Dateien in den Papierkorb legen?", isPresented: $confirmTrash) {
            Button("In den Papierkorb", role: .destructive, action: trashMarked)
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("\(marked.count) Dateien (\(Fmt.size(markedSize))) werden in den Papierkorb verschoben.")
        }
    }

    // MARK: Kopf

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Duplikate finden", systemImage: "doc.on.doc").font(.headline)
                Spacer()
                if isScanning {
                    Button("Abbrechen") { task?.cancel(); task = nil; progress = nil }
                } else {
                    Button(hasScanned ? "Erneut suchen" : "Suche starten", action: scan)
                        .keyboardShortcut(.defaultAction)
                }
            }
            HStack(spacing: 6) {
                Image(nsImage: IconCache.shared.icon(for: currentRoot)).resizable().frame(width: 16, height: 16)
                Text(currentRoot.path).lineLimit(1).truncationMode(.middle)
                Button("Ordner wählen …", action: chooseRoot).controlSize(.small)
                Spacer()
                Text("Mindestgröße")
                TextField("", value: $minSizeKB, format: .number).frame(width: 60)
                Text("KB")
                Toggle("Unsichtbare", isOn: $options.includeHidden).toggleStyle(.checkbox)
                Toggle("Pakete ignorieren", isOn: $options.skipPackages).toggleStyle(.checkbox)
                    .help("Inhalte von Paketen (.app, .photoslibrary …) überspringen")
            }
            .font(.callout)
            .controlSize(.small)
            .disabled(isScanning)
            if let p = progress, isScanning {
                VStack(alignment: .leading, spacing: 2) {
                    if let f = p.fraction {
                        ProgressView(value: f)
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                    Text(p.total > 0 ? "\(p.phase): \(p.done) / \(p.total)" : "\(p.phase): \(p.done) Dateien")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
        .padding(12)
    }

    @ViewBuilder private var placeholder: some View {
        if isScanning {
            ProgressView("Suche läuft …")
        } else if hasScanned {
            ContentUnavailableView("Keine Duplikate gefunden", systemImage: "checkmark.seal",
                                   description: Text("In diesem Ordner gibt es keine identischen Dateien."))
        } else {
            ContentUnavailableView("Duplikate finden", systemImage: "doc.on.doc",
                                   description: Text("Ordner wählen und „Suche starten“ klicken."))
        }
    }

    // MARK: Liste

    private var groupList: some View {
        List(selection: $focused) {
            ForEach(groups) { group in
                let allMarked = group.files.allSatisfy { marked.contains($0.url) }
                Section {
                    ForEach(group.files) { file in
                        fileRow(file).tag(file.url)
                    }
                } header: {
                    HStack {
                        Text("\(group.files.count) × \(Fmt.size(group.size))")
                        Text("– verschwendet \(Fmt.size(group.wasted))").foregroundStyle(.secondary)
                        Spacer()
                        if allMarked {
                            Label("Alle markiert!", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                        }
                    }
                }
            }
        }
        .contextMenu(forSelectionType: URL.self) { urls in
            if let u = urls.first {
                Button("Öffnen") { NSWorkspace.shared.open(u) }
                Button("Im Spozfinder zeigen") { reveal(u) }
                Button("Im Finder zeigen") { app.revealInFinder(Array(urls)) }
                Button("Quick Look") { QuickLookPanel.shared.toggle(urls: Array(urls)) }
                Button("Pfad kopieren") { app.copyPaths(Array(urls)) }
            }
        } primaryAction: { urls in
            if let u = urls.first { NSWorkspace.shared.open(u) }
        }
    }

    private func fileRow(_ file: DuplicateFile) -> some View {
        HStack(spacing: 8) {
            Toggle("", isOn: Binding(
                get: { marked.contains(file.url) },
                set: { if $0 { marked.insert(file.url) } else { marked.remove(file.url) } }))
                .labelsHidden().toggleStyle(.checkbox)
            Image(nsImage: IconCache.shared.icon(for: file.url)).resizable().frame(width: 16, height: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(file.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    .strikethrough(marked.contains(file.url))
                Text(relativeFolder(file.url)).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.head)
            }
            Spacer()
            Text(Fmt.date(file.modified)).font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Vorschau

    @ViewBuilder private var previewPane: some View {
        if let u = focused, let file = groups.lazy.flatMap(\.files).first(where: { $0.url == u }) {
            VStack(spacing: 10) {
                ThumbnailImage(url: u, size: 180)
                    .frame(width: 180, height: 180)
                Text(u.lastPathComponent).font(.headline).multilineTextAlignment(.center).lineLimit(3)
                VStack(alignment: .leading, spacing: 4) {
                    LabeledContent("Größe", value: Fmt.size(file.size))
                    LabeledContent("Geändert", value: Fmt.date(file.modified))
                }
                .font(.callout)
                Text(u.deletingLastPathComponent().path)
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    .multilineTextAlignment(.center)
                HStack {
                    Button("Spozfinder") { reveal(u) }
                    Button("Finder") { app.revealInFinder([u]) }
                }
                .controlSize(.small)
                Spacer()
            }
            .padding()
        } else {
            Text("Datei auswählen für Vorschau")
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Fußzeile

    private var markedSize: Int64 {
        groups.flatMap(\.files).filter { marked.contains($0.url) }.reduce(0) { $0 + $1.size }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if !groups.isEmpty {
                let files = groups.reduce(0) { $0 + $1.files.count }
                let wasted = groups.reduce(Int64(0)) { $0 + $1.wasted }
                Text("\(groups.count) Gruppen · \(files) Dateien · \(Fmt.size(wasted)) verschwendet")
                    .foregroundStyle(.secondary)
                Menu("Automatisch markieren") {
                    ForEach(KeepRule.allCases) { rule in
                        Button(rule.title) { autoMark(rule) }
                    }
                    Divider()
                    Button("Markierungen aufheben") { marked = [] }
                }
                .fixedSize()
            }
            if let warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).lineLimit(1)
            }
            Spacer()
            if !marked.isEmpty {
                Text("\(marked.count) markiert (\(Fmt.size(markedSize)))").monospacedDigit()
            }
            Button("Markierte in den Papierkorb") {
                if let bad = groups.first(where: { g in g.files.allSatisfy { marked.contains($0.url) } }) {
                    warning = "In einer Gruppe (\(bad.files[0].url.lastPathComponent)) sind alle Dateien markiert – mindestens eine muss bleiben."
                } else {
                    warning = nil
                    confirmTrash = true
                }
            }
            .disabled(marked.isEmpty)
            Button("Schließen") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .font(.callout)
        .padding(10)
    }

    // MARK: Aktionen

    private func relativeFolder(_ url: URL) -> String {
        let parent = url.deletingLastPathComponent().standardizedFileURL.path
        let rootPath = currentRoot.standardizedFileURL.path
        if parent == rootPath { return "." }
        if parent.hasPrefix(rootPath + "/") { return String(parent.dropFirst(rootPath.count + 1)) }
        return parent
    }

    private func chooseRoot() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = currentRoot
        panel.prompt = "Auswählen"
        if panel.runModal() == .OK, let u = panel.url { scanRoot = u }
    }

    private func scan() {
        task?.cancel()
        groups = []
        marked = []
        focused = nil
        warning = nil
        hasScanned = false
        var opts = options
        opts.minSize = Int64(max(0, minSizeKB) * 1024)
        let rootURL = currentRoot
        let onProgress: @MainActor (DuplicateProgress) -> Void = { p in progress = p }
        let onDone: @MainActor ([DuplicateGroup]) -> Void = { result in
            groups = result
            hasScanned = true
            progress = nil
            task = nil
        }
        task = Task.detached(priority: .userInitiated) {
            let result = await DuplicateScanner.scan(root: rootURL, options: opts, progress: onProgress)
            let cancelled = Task.isCancelled
            await MainActor.run { if !cancelled { onDone(result) } }
        }
    }

    private func autoMark(_ rule: KeepRule) {
        var newMarked: Set<URL> = []
        for g in groups {
            let keep: DuplicateFile?
            switch rule {
            case .oldest: keep = g.files.min { $0.modified < $1.modified }
            case .newest: keep = g.files.max { $0.modified < $1.modified }
            case .shortestPath: keep = g.files.min { ($0.url.path.count, $0.url.path) < ($1.url.path.count, $1.url.path) }
            }
            for f in g.files where f.url != keep?.url { newMarked.insert(f.url) }
        }
        marked = newMarked
        warning = nil
    }

    private func trashMarked() {
        let urls = Array(marked)
        app.fileOps.trash(urls)
        let set = Set(urls)
        groups = groups.compactMap { g in
            var g = g
            g.files.removeAll { set.contains($0.url) }
            return g.files.count > 1 ? g : nil
        }
        marked = []
        if let f = focused, set.contains(f) { focused = nil }
    }

    private func reveal(_ url: URL) {
        let parent = url.deletingLastPathComponent().standardizedFileURL
        let tab = app.activeTab
        if tab.url == parent { tab.selection = [url.standardizedFileURL] }
        else { tab.navigate(to: parent, selecting: url) }
        dismiss()
    }
}
