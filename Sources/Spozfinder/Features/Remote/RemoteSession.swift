import AppKit
import Observation

/// Zustand der Server-Verbindung im rechten Bereich (bleibt beim Wechsel der Auswahl erhalten).
@MainActor @Observable
final class RemoteSession {
    static let shared = RemoteSession()

    private(set) var server: RemoteServer?
    private(set) var connected = false
    private(set) var path = "/"
    private(set) var home = "/"
    /// Startordner der aktuellen Verbindung (Einstellung des Servers, sonst der Home-Ordner)
    private(set) var start = "/"
    private(set) var entries: [RemoteEntry] = []
    var selection: Set<String> = []
    private(set) var busy = false
    private(set) var status = ""
    var errorMessage: String?

    /// Zugangsdaten der aktuellen Verbindung; jede Aktion bekommt daraus einen eigenen Client.
    private var credentials: (server: RemoteServer, password: String)?
    /// Wird bei jedem Trennen erhöht – Ergebnisse älterer Aktionen werden dann verworfen.
    private var generation = 0
    private var currentToken: RemoteCancelToken?

    var selectedEntries: [RemoteEntry] { entries.filter { selection.contains($0.id) } }
    var canGoUp: Bool { connected && path != "/" }

    // MARK: Verbinden

    func connect(_ server: RemoteServer) {
        disconnect()
        self.server = server
        credentials = (server, RemoteServerStore.shared.password(for: server))
        perform("Verbinde mit \(server.host) …") { [weak self] c in
            let home = try await c.homePath()
            let start = server.startPath.trimmingCharacters(in: .whitespaces)
            let target = start.isEmpty ? home : (start.hasPrefix("/") ? start : RemoteClient.join(home, start))
            let list = try await c.list(target)
            return { [weak self] in
                guard let self else { return }
                self.home = home
                self.start = target
                self.path = target
                self.entries = list
                self.connected = true
            }
        }
    }

    func disconnect() {
        generation += 1
        currentToken?.cancel()
        currentToken = nil
        credentials = nil
        connected = false
        entries = []
        selection = []
        path = "/"
        status = ""
        errorMessage = nil
        busy = false
    }

    // MARK: Blättern

    func open(_ entry: RemoteEntry) {
        guard entry.isDirectory else { return }
        go(to: RemoteClient.join(path, entry.name))
    }

    func goUp() { if canGoUp { go(to: RemoteClient.parent(path)) } }
    func goHome() { go(to: home) }
    func reload() { go(to: path, keepSelection: true) }

    func go(to target: String, keepSelection: Bool = false) {
        perform("Lade Ordner …") { [weak self] c in
            let list = try await c.list(target)
            return { [weak self] in
                guard let self else { return }
                self.path = target
                self.entries = list
                self.selection = keepSelection ? self.selection.intersection(list.map(\.id)) : []
            }
        }
    }

    // MARK: Übertragen

    /// Lädt die Einträge in den lokalen Ordner `dir`. Gleichnamiges wird nicht überschrieben.
    func download(_ items: [RemoteEntry], to dir: URL, completion: @escaping @MainActor () -> Void) {
        download(items.map { (RemoteClient.join(path, $0.name), $0.isDirectory) }, to: dir, completion: completion)
    }

    /// Lädt Server-Pfade (vollständig) in den lokalen Ordner `dir`.
    private func download(_ items: [(path: String, isDirectory: Bool)], to dir: URL,
                          completion: @escaping @MainActor () -> Void) {
        guard !items.isEmpty else { return }
        perform("Lade herunter …") { [weak self] c in
            for (i, e) in items.enumerated() {
                let target = Self.uniqueURL(in: dir, name: RemoteClient.name(e.path))
                try await c.download(e.path, isDirectory: e.isDirectory, to: target) { name in
                    Task { @MainActor in self?.progress("↓ \(i + 1)/\(items.count): \(name)") }
                }
            }
            return { completion() }
        }
    }

    // MARK: Ziehen vom Server nach links

    /// Interne Adresse für einen Server-Eintrag beim Ziehen. Sie ist nur für Spozfinder selbst
    /// sichtbar und enthält nie Zugangsdaten, nur Server-Kennung, Pfad und ob es ein Ordner ist.
    static let dragScheme = "spozfinder-remote"

    func dragURL(for e: RemoteEntry) -> URL? {
        guard connected, let server else { return nil }
        var c = URLComponents()
        c.scheme = Self.dragScheme
        c.host = server.id.uuidString
        c.path = RemoteClient.join(path, e.name)
        c.queryItems = [URLQueryItem(name: "dir", value: e.isDirectory ? "1" : "0")]
        return c.url
    }

    /// Nimmt nach links gezogene Server-Einträge an und lädt sie nach `dir`.
    /// Liefert false, wenn keine dabei waren oder die Verbindung inzwischen eine andere ist.
    func acceptDrop(_ urls: [URL], into dir: URL, completion: @escaping @MainActor () -> Void) -> Bool {
        let items: [(path: String, isDirectory: Bool)] = urls.compactMap { u in
            guard u.scheme == Self.dragScheme,
                  let c = URLComponents(url: u, resolvingAgainstBaseURL: false),
                  c.host?.lowercased() == server?.id.uuidString.lowercased(),
                  !c.path.isEmpty else { return nil }
            return (c.path, c.queryItems?.first { $0.name == "dir" }?.value == "1")
        }
        guard connected, !busy, !items.isEmpty else { return false }
        download(items, to: dir, completion: completion)
        return true
    }

    /// Lädt lokale Dateien/Ordner hoch, in `remoteDir` (Standard: aktueller Server-Ordner).
    func upload(_ urls: [URL], into remoteDir: String? = nil) {
        guard !urls.isEmpty else { return }
        let dir = remoteDir ?? path
        let current = path
        perform("Lade hoch …") { [weak self] c in
            for (i, u) in urls.enumerated() {
                try await c.upload(u, into: dir) { name in
                    Task { @MainActor in self?.progress("↑ \(i + 1)/\(urls.count): \(name)") }
                }
            }
            let list = try await c.list(current)
            return { [weak self] in
                guard let self else { return }
                self.entries = list
                self.selection = dir == current
                    ? Set(urls.map(\.lastPathComponent)).intersection(list.map(\.id)) : []
            }
        }
    }

    /// Namen, die beim Hochladen in `remoteDir` schon existieren würden (fragt bei Unterordnern den Server).
    func conflicts(for urls: [URL], in remoteDir: String?) async -> [String] {
        var existing = Set(entries.map { $0.name.lowercased() })
        if let remoteDir, remoteDir != path, let creds = credentials {
            let c = RemoteClient(server: creds.server, password: creds.password, token: RemoteCancelToken())
            existing = Set(((try? await c.list(remoteDir)) ?? []).map { $0.name.lowercased() })
        }
        return urls.map(\.lastPathComponent).filter { existing.contains($0.lowercased()) }
    }

    // MARK: Ändern

    /// Prüft einen neuen Namen; liefert eine Fehlermeldung oder nil.
    private func invalidName(_ name: String) -> String? {
        if name.isEmpty || name == "." || name == ".." || name.contains("/") {
            return "„\(name)“ ist als Name nicht erlaubt."
        }
        if entries.contains(where: { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }) {
            return "Den Namen „\(name)“ gibt es in diesem Ordner schon."
        }
        return nil
    }

    func makeFolder(named name: String) {
        if let msg = invalidName(name) { errorMessage = msg; return }
        let target = RemoteClient.join(path, name)
        let current = path
        perform("Erstelle Ordner …") { [weak self] c in
            try await c.makeDirectory(target)
            let list = try await c.list(current)
            return { [weak self] in
                self?.entries = list
                self?.selection = [name]
            }
        }
    }

    func rename(_ entry: RemoteEntry, to newName: String) {
        guard newName != entry.name else { return }
        // Nur Groß/Kleinschreibung geändert ist erlaubt, sonst kein vorhandener Name (würde überschrieben).
        if newName.lowercased() != entry.name.lowercased(), let msg = invalidName(newName) {
            errorMessage = msg; return
        }
        let from = RemoteClient.join(path, entry.name), to = RemoteClient.join(path, newName)
        let current = path
        perform("Benenne um …") { [weak self] c in
            try await c.rename(from, to: to)
            let list = try await c.list(current)
            return { [weak self] in
                self?.entries = list
                self?.selection = [newName]
            }
        }
    }

    func delete(_ items: [RemoteEntry]) {
        guard !items.isEmpty else { return }
        let base = path
        perform("Lösche …") { [weak self] c in
            for e in items {
                try await c.delete(RemoteClient.join(base, e.name), isDirectory: e.isDirectory && !e.isLink) { name in
                    Task { @MainActor in self?.progress("Lösche \(name)") }
                }
            }
            let list = try await c.list(base)
            return { [weak self] in
                self?.entries = list
                self?.selection = []
            }
        }
    }

    func clearStatus() { if !busy { status = "" } }

    func cancel() {
        currentToken?.cancel()
        status = "Abgebrochen"
    }

    /// Adresse zum Weitergeben, z. B. sftp://benutzer@host:22/pfad/datei
    func addressString(for entry: RemoteEntry?) -> String {
        guard let s = server else { return "" }
        let scheme = s.proto == .sftp ? "sftp" : "ftp"
        let user = s.user.isEmpty ? "" : "\(s.user)@"
        let p = entry.map { RemoteClient.join(path, $0.name) } ?? path
        return "\(scheme)://\(user)\(s.host):\(s.port)\(p)"
    }

    // MARK: Hilfen

    private func progress(_ text: String) { if busy { status = text } }

    /// Führt eine Server-Aktion aus. `work` liefert die Änderungen am Zustand zurück; sie werden nur
    /// übernommen, wenn die Verbindung inzwischen nicht getrennt oder gewechselt wurde.
    private func perform(_ message: String,
                         _ work: @escaping (RemoteClient) async throws -> (@MainActor () -> Void)) {
        guard let creds = credentials else { return }
        guard !busy else { NSSound.beep(); return }
        let token = RemoteCancelToken()
        let gen = generation
        currentToken = token
        busy = true
        errorMessage = nil
        status = message
        let client = RemoteClient(server: creds.server, password: creds.password, token: token)
        Task { @MainActor in
            var apply: (@MainActor () -> Void)?
            var failure: String?
            var cancelled = false
            do {
                apply = try await work(client)
            } catch {
                if error is CancellationError || token.isCancelled { cancelled = true }
                else { failure = error.localizedDescription }
            }
            guard gen == self.generation else { return }   // inzwischen getrennt/neu verbunden
            apply?()
            self.status = cancelled ? "Abgebrochen" : ""
            self.errorMessage = failure
            self.busy = false
            self.currentToken = nil
        }
    }

    private static func uniqueURL(in dir: URL, name: String) -> URL {
        var url = dir.appendingPathComponent(name)
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return url }
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        var n = 2
        repeat {
            url = dir.appendingPathComponent(ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)")
            n += 1
        } while fm.fileExists(atPath: url.path)
        return url
    }
}
