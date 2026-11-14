import SwiftUI

/// Befehlspalette (⌘K). Wird als Overlay gezeigt, wenn `app.showCommandPalette`.
struct CommandPaletteView: View {
    @Environment(AppState.self) private var app
    @ViewState private var query = ""
    @ViewState private var selectedIndex = 0
    @FocusState private var focused: Bool

    private struct Entry: Identifiable {
        let id: String
        let title: String
        let subtitle: String?
        let icon: Image
        let shortcut: String?
        let commandID: String?
        let action: () -> Void
    }

    private static let recentsKey = "paletteRecentCommands"

    var body: some View {
        let results = computeResults()
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "command").foregroundStyle(.secondary)
                TextField("Befehl, Datei oder Pfad (/ oder ~) …", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($focused)
                    .onSubmit { run(results) }
                    .onKeyPress(.downArrow) {
                        if !results.isEmpty { selectedIndex = min(selectedIndex + 1, results.count - 1) }
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        selectedIndex = max(selectedIndex - 1, 0)
                        return .handled
                    }
                    .onKeyPress(.tab) {
                        // Pfad-Vervollständigung übernehmen
                        if isPathQuery, results.indices.contains(selectedIndex),
                           let sub = results[selectedIndex].subtitle {
                            query = abbreviate(sub) + "/"
                            selectedIndex = 0
                        }
                        return .handled
                    }
                    .onExitCommand { close() }
                    .onKeyPress(.escape) { close(); return .handled }
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.tertiary)
                }
            }
            .padding(14)

            if !results.isEmpty {
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(Array(results.enumerated()), id: \.element.id) { idx, entry in
                                row(entry, selected: idx == selectedIndex)
                                    .id(idx)
                                    .onTapGesture { execute(entry) }
                                    .onHover { if $0 { selectedIndex = idx } }
                            }
                        }
                        .padding(6)
                    }
                    .frame(maxHeight: 420)
                    .onChange(of: selectedIndex) { proxy.scrollTo(selectedIndex, anchor: .center) }
                }
            } else if !query.isEmpty {
                Divider()
                Text("Keine Treffer").foregroundStyle(.secondary).padding(12)
            }
        }
        .frame(width: 600)
        .fixedSize(horizontal: false, vertical: true)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.25), radius: 24, y: 10)
        .onAppear {
            query = ""
            selectedIndex = 0
            DispatchQueue.main.async { focused = true }
        }
        .onChange(of: query) { selectedIndex = 0 }
    }

    private func row(_ e: Entry, selected: Bool) -> some View {
        HStack(spacing: 10) {
            e.icon
                .resizable().scaledToFit()
                .frame(width: 18, height: 18)
                .foregroundStyle(selected ? .white : .secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(e.title).lineLimit(1)
                if let s = e.subtitle {
                    Text(s).font(.caption).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(selected ? .white.opacity(0.8) : .secondary)
                }
            }
            Spacer()
            if let sc = e.shortcut {
                Text(sc).font(.caption.monospaced())
                    .foregroundStyle(selected ? .white.opacity(0.85) : .secondary)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .foregroundStyle(selected ? .white : .primary)
        .background(selected ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
    }

    // MARK: - Ergebnisse

    private var isPathQuery: Bool { query.hasPrefix("/") || query.hasPrefix("~") }

    private func computeResults() -> [Entry] {
        if isPathQuery { return pathResults() }
        let commands = app.paletteCommands
        let recents = UserDefaults.standard.stringArray(forKey: Self.recentsKey) ?? []
        let q = query.trimmingCharacters(in: .whitespaces)

        if q.isEmpty {
            let byID = Dictionary(commands.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            var list = recents.compactMap { byID[$0] }
            let seen = Set(list.map(\.id))
            list += commands.filter { !seen.contains($0.id) }
            return list.prefix(12).map(entry)
        }

        var scored: [(Int, Entry)] = []
        for (i, c) in commands.enumerated() {
            guard var s = FuzzyMatcher.score(q, in: c.title) else { continue }
            if let r = recents.firstIndex(of: c.id) { s += max(0, 20 - r * 2) }
            scored.append((s * 1000 - i, entry(c)))
        }
        // Dateien im aktuellen Ordner
        for item in app.activeTab.items {
            guard let s = FuzzyMatcher.score(q, in: item.name) else { continue }
            let url = item.url
            let e = Entry(id: "file-\(url.path)", title: "Öffnen: \(item.name)", subtitle: url.path,
                          icon: Image(nsImage: IconCache.shared.icon(for: url)), shortcut: nil, commandID: nil) {
                app.open([url])
            }
            scored.append(((s - 5) * 1000, e))
        }
        return scored.sorted { $0.0 > $1.0 }.prefix(12).map(\.1)
    }

    private func entry(_ c: PaletteCommand) -> Entry {
        Entry(id: "cmd-\(c.id)", title: c.title, subtitle: nil, icon: Image(systemName: c.icon),
              shortcut: c.shortcut, commandID: c.id, action: c.action)
    }

    private func pathResults() -> [Entry] {
        let expanded = (query as NSString).expandingTildeInPath
        let fm = FileManager.default
        var results: [Entry] = []
        var isDir: ObjCBool = false

        // Exakter Pfad
        if fm.fileExists(atPath: expanded, isDirectory: &isDir) {
            let url = URL(fileURLWithPath: expanded)
            results.append(Entry(id: "path-exact", title: "Gehe zu \(abbreviate(url.path))", subtitle: url.path,
                                 icon: Image(nsImage: IconCache.shared.icon(for: url)), shortcut: "↩", commandID: nil) {
                goTo(url)
            })
        }

        // Vervollständigung: Elternordner + Präfix
        let parent: String
        let prefix: String
        if expanded.hasSuffix("/") {
            parent = expanded
            prefix = ""
        } else {
            parent = (expanded as NSString).deletingLastPathComponent
            prefix = (expanded as NSString).lastPathComponent
        }
        let parentURL = URL(fileURLWithPath: parent.isEmpty ? "/" : parent)
        let showHidden = prefix.hasPrefix(".")
        if let contents = try? fm.contentsOfDirectory(at: parentURL, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
                                                     options: showHidden ? [] : [.skipsHiddenFiles]) {
            let matches = contents
                .filter { $0.isBrowsableFolder }
                .filter { prefix.isEmpty || $0.lastPathComponent.lowercased().hasPrefix(prefix.lowercased()) }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            for url in matches.prefix(12) where url.standardizedFileURL.path != (expanded as NSString).standardizingPath {
                results.append(Entry(id: "path-\(url.path)", title: url.lastPathComponent, subtitle: url.path,
                                     icon: Image(nsImage: IconCache.shared.icon(for: url)), shortcut: "⇥", commandID: nil) {
                    goTo(url)
                })
            }
        }
        return Array(results.prefix(12))
    }

    private func goTo(_ url: URL) {
        if url.isBrowsableFolder {
            app.navigate(to: url)
        } else {
            app.activeTab.navigate(to: url.deletingLastPathComponent(), selecting: url)
        }
    }

    private func abbreviate(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

    // MARK: - Ausführen

    private func run(_ results: [Entry]) {
        guard results.indices.contains(selectedIndex) else {
            if results.isEmpty { NSSound.beep() }
            return
        }
        execute(results[selectedIndex])
    }

    private func execute(_ e: Entry) {
        if let id = e.commandID { noteRecent(id) }
        close()
        // Aktion nach dem Schließen ausführen (z. B. Sheets öffnen)
        DispatchQueue.main.async { e.action() }
    }

    private func noteRecent(_ id: String) {
        var r = UserDefaults.standard.stringArray(forKey: Self.recentsKey) ?? []
        r.removeAll { $0 == id }
        r.insert(id, at: 0)
        UserDefaults.standard.set(Array(r.prefix(8)), forKey: Self.recentsKey)
    }

    private func close() { app.showCommandPalette = false }
}

/// Einfaches Fuzzy-Matching: alle Zeichen der Suche müssen in Reihenfolge vorkommen.
enum FuzzyMatcher {
    static func score(_ query: String, in text: String) -> Int? {
        let q = Array(query.lowercased().filter { !$0.isWhitespace })
        guard !q.isEmpty else { return 0 }
        let t = Array(text.lowercased())
        let original = Array(text)
        var score = 0
        var qi = 0
        var lastMatch = -2
        for (ti, ch) in t.enumerated() where qi < q.count {
            guard ch == q[qi] else { continue }
            var s = 1
            let prev: Character? = ti > 0 ? original[ti - 1] : nil
            if ti == 0 { s += 8 }
            else if let p = prev, p == " " || p == "-" || p == "_" || p == "." || p == "/" || p == ":" { s += 6 }
            else if original[ti].isUppercase, let p = prev, p.isLowercase { s += 4 }
            if lastMatch == ti - 1 { s += 5 }
            score += s
            lastMatch = ti
            qi += 1
        }
        guard qi == q.count else { return nil }
        if text.lowercased().hasPrefix(String(q)) { score += 15 }
        else if text.lowercased().contains(String(q)) { score += 8 }
        score -= max(0, t.count - q.count) / 8
        return score
    }
}
