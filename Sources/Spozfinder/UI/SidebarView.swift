import SwiftUI

struct SidebarView: View {
    @Environment(AppState.self) private var app
    @ViewState private var volumes: [URL] = SidebarView.mountedVolumes()

    @ViewState private var finderFavorites: [FinderFavorites.Item]? = FinderFavorites.initial

    /// Favoriten wie im Finder; Fallback auf Standardordner, falls nicht lesbar.
    private var favorites: [(String, String, URL)] {
        if let fav = finderFavorites, !fav.isEmpty { return fav.map { ($0.name, $0.icon, $0.url) } }
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            ("Benutzer", "house", home),
            ("Schreibtisch", "menubar.dock.rectangle", .desktopFolder),
            ("Dokumente", "doc", .documentsFolder),
            ("Downloads", "arrow.down.circle", .downloadsFolder),
            ("Programme", "square.grid.3x3", URL(fileURLWithPath: "/Applications")),
            ("Bilder", "photo", home.appendingPathComponent("Pictures")),
        ]
    }

    /// iCloud Drive + Papierkorb stehen wie im Finder in eigenen Bereichen.
    private var places: [(String, String, URL)] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var list: [(String, String, URL)] = []
        let icloud = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        if FileManager.default.fileExists(atPath: icloud.path) { list.append(("iCloud Drive", "icloud", icloud)) }
        list.append(("Papierkorb", "trash", home.appendingPathComponent(".Trash")))
        return list
    }

    var body: some View {
        List {
            Section("Favoriten") {
                ForEach(favorites, id: \.2) { name, icon, url in
                    row(name, icon: icon, url: url)
                }
            }
            Section("Orte") {
                airDropRow
                ForEach(places, id: \.2) { name, icon, url in
                    row(name, icon: icon, url: url)
                }
            }
            Section("Lesezeichen") {
                if app.bookmarks.bookmarks.isEmpty {
                    Text("Ordner hierher ziehen")
                        .font(.caption).foregroundStyle(.tertiary)
                }
                ForEach(app.bookmarks.bookmarks, id: \.self) { url in
                    row(url.displayName, icon: "bookmark", url: url)
                        .contextMenu {
                            Button("Entfernen") { app.bookmarks.remove(url) }
                            Button("Im anderen Fenster öffnen") { app.openInOtherPane(url) }
                        }
                }
                .onMove { app.bookmarks.move(from: $0, to: $1) }
            }
            .dropDestination(for: URL.self) { urls, _ in
                for u in urls where u.isBrowsableFolder { app.bookmarks.add(u) }; return true
            }
            Section("Geräte") {
                ForEach(volumes, id: \.self) { url in
                    HStack {
                        row(url.displayName, icon: url.path == "/" ? "internaldrive" : "externaldrive", url: url)
                        if url.path != "/" {
                            Spacer()
                            Button { eject(url) } label: { Image(systemName: "eject") }
                                .buttonStyle(.plain).help("Auswerfen")
                        }
                    }
                }
            }
            Section("Zuletzt besucht") {
                ForEach(app.bookmarks.recents.prefix(6), id: \.self) { url in
                    row(url.displayName, icon: "clock", url: url)
                }
            }
        }
        .listStyle(.sidebar)
        .onAppear {
            loadVolumes()
            loadFavorites()
        }
        // Änderungen im Finder übernehmen, sobald Spozfinder wieder aktiv wird
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in loadFavorites() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in loadVolumes() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in loadVolumes() }
    }

    /// AirDrop ist kein Ordner: Klick öffnet das AirDrop-Fenster des Finders,
    /// Dateien darauf ziehen schickt sie per AirDrop.
    private var airDropRow: some View {
        Button { app.openAirDropWindow() } label: {
            Label("AirDrop", systemImage: "dot.radiowaves.left.and.right")
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Öffnet AirDrop im Finder. Dateien hierher ziehen, um sie zu senden.")
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty else { return false }
            app.sendViaAirDrop(files); return true
        }
    }

    private func row(_ name: String, icon: String, url: URL) -> some View {
        let active = app.activeDirectory == url.standardizedFileURL
        return Button { app.navigate(to: url) } label: {
            Label(name, systemImage: icon)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fontWeight(active ? .semibold : .regular)
        .foregroundStyle(active ? Color.accentColor : .primary)
        .dropDestination(for: URL.self) { urls, _ in app.handleDrop(urls, into: url) }
        .remoteDrop(into: url, app: app)
        .contextMenu {
            Button("In neuem Tab öffnen") { app.openInNewTab(url) }
            Button("Im anderen Fenster öffnen") { app.openInOtherPane(url) }
            Button("Im Finder zeigen") { app.revealInFinder([url]) }
        }
    }

    private func loadFavorites() {
        Task.detached(priority: .utility) {
            let fav = FinderFavorites.load()
            await MainActor.run { if fav != finderFavorites { finderFavorites = fav } }
        }
    }

    private func loadVolumes() {
        let v = Self.mountedVolumes()
        if v != volumes { volumes = v }
    }

    static func mountedVolumes() -> [URL] {
        let keys: [URLResourceKey] = [.volumeIsBrowsableKey]
        let all = (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? [])
            .filter { (try? $0.resourceValues(forKeys: Set(keys)))?.volumeIsBrowsable ?? true }
        // Für Bildschirmfotos (Snapshot.swift) nur das Startvolume zeigen – keine fremden Laufwerksnamen.
        return Snapshot.isActive ? all.filter { $0.path == "/" } : all
    }

    private func eject(_ url: URL) {
        do { try NSWorkspace.shared.unmountAndEjectDevice(at: url) } catch { NSSound.beep() }
        loadVolumes()
    }
}
