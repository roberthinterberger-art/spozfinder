import Foundation
import LocalAuthentication

/// Kommandozeile `Spozfinder --server …`: Lesezugriff auf Server für Claude (Bertfinity).
///
/// Sicherheitsregeln:
/// - Nur Server, bei denen in Spozfinder „Claude darf lesen“ eingeschaltet ist.
/// - Jeder Aufruf (außer `list`) fragt per Touch ID / Mac-Passwort nach.
/// - Nur lesen: auflisten und herunterladen. Kein Hochladen, Löschen, Umbenennen.
/// - Dateien mit Zugangsdaten (wp-config.php, .env, Schlüssel …) sind gesperrt.
/// - Passwörter werden nie ausgegeben; sie kommen aus dem Schlüsselbund.
enum RemoteCLI {
    static let usage = """
    Lesezugriff auf Server aus Spozfinder (nur Server mit „Claude darf lesen“):

      Spozfinder --server list
          Server zeigen, die gelesen werden dürfen
      Spozfinder --server ls "<Server>" [Pfad …]
          Ordner auflisten (ohne Pfad: Startordner)
      Spozfinder --server get "<Server>" <Pfad> <lokaler Ordner>
          Datei oder Ordner in einen vorhandenen lokalen Ordner laden (überschreibt nichts)

    Pfade ohne „/“ am Anfang gelten ab dem Startordner des Servers.
    Bei ls und get fragt macOS jedes Mal nach Touch ID oder dem Mac-Passwort.
    """

    /// Höchstzahl Dateien, die `get` bei einem Ordner lädt
    private static let maxFiles = 5000

    static func runFromCommandLine() -> Never {
        let args = Array(CommandLine.arguments.drop { $0 != "--server" }.dropFirst())
        final class Box: @unchecked Sendable { var code: Int32 = 1 }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            box.code = await run(args)
            done.signal()
        }
        done.wait()
        exit(box.code)
    }

    private static func run(_ args: [String]) async -> Int32 {
        guard let cmd = args.first else { out(usage); return 0 }
        do {
            switch cmd {
            case "list":
                try listServers()
            case "ls":
                guard args.count >= 2 else { throw RemoteError(message: usage) }
                try await ls(server: try readableServer(args[1]), paths: Array(args.dropFirst(2)))
            case "get":
                guard args.count == 4 else { throw RemoteError(message: usage) }
                try await get(server: try readableServer(args[1]), path: args[2], localDir: args[3])
            case "help", "-h", "--help":
                out(usage)
            default:
                throw RemoteError(message: "Unbekannter Befehl „\(cmd)“.\n\n" + usage)
            }
            return 0
        } catch {
            FileHandle.standardError.write(Data(("Fehler: " + error.localizedDescription + "\n").utf8))
            return 1
        }
    }

    // MARK: Befehle

    private static func listServers() throws {
        let all = loadServers()
        let readable = all.filter(\.claudeMayRead)
        if readable.isEmpty {
            out("Kein Server freigegeben. In Spozfinder: Server bearbeiten → „Claude darf lesen“ einschalten.")
        }
        for s in readable {
            out("\(s.displayName)\t\(s.proto.title)\t\(s.host)\(s.startPath.isEmpty ? "" : "\tStartordner: \(s.startPath)")")
        }
        let hidden = all.count - readable.count
        if hidden > 0 { out("(\(hidden) weitere Server ohne Lese-Freigabe)") }
    }

    private static func ls(server: RemoteServer, paths: [String]) async throws {
        let what = paths.isEmpty ? "den Startordner" : paths.map { "„\($0)“" }.joined(separator: ", ")
        try await authenticate("Claude möchte auf „\(server.displayName)“ \(what) auflisten (nur lesen).")
        let client = makeClient(server)
        let base = try await startFolder(server, client)
        for (i, p) in (paths.isEmpty ? [""] : paths).enumerated() {
            let path = resolve(p, base: base)
            if let reason = blockedReason(path) { throw RemoteError(message: "\(path): \(reason)") }
            if i > 0 { out("") }
            out("Ordner: \(path)")
            for e in try await client.list(path) {
                let full = RemoteClient.join(path, e.name)
                let kind = e.isLink ? "Verweis" : (e.isDirectory ? "Ordner" : "Datei")
                let size = e.size.map { String($0) } ?? "-"
                let mark = blockedReason(full) != nil ? "\t(gesperrt)" : ""
                out("\(kind)\t\(size)\t\(e.dateText)\t\(e.name)\(e.isDirectory ? "/" : "")\(mark)")
            }
        }
    }

    private static func get(server: RemoteServer, path rawPath: String, localDir: String) async throws {
        var isDir: ObjCBool = false
        let dir = URL(fileURLWithPath: (localDir as NSString).expandingTildeInPath).standardizedFileURL
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else {
            throw RemoteError(message: "Lokaler Ordner „\(localDir)“ existiert nicht.")
        }
        try await authenticate("Claude möchte von „\(server.displayName)“ „\(rawPath)“ nach „\(dir.lastPathComponent)“ laden (nur lesen).")
        let client = makeClient(server)
        let path = resolve(rawPath, base: try await startFolder(server, client))
        if let reason = blockedReason(path) { throw RemoteError(message: "\(path): \(reason)") }

        // Ist es ein Ordner? Dazu im Elternordner nachsehen.
        let parent = RemoteClient.parent(path)
        let name = RemoteClient.name(path)
        guard let entry = try await client.list(parent).first(where: { $0.name == name }) else {
            throw RemoteError(message: "„\(path)“ gibt es auf dem Server nicht.")
        }
        let target = uniqueURL(in: dir, name: name)
        var count = 0
        var skipped: [String] = []
        if entry.isDirectory {
            try await download(folder: path, to: target, client: client, count: &count, skipped: &skipped)
        } else {
            try await client.download(path, isDirectory: false, to: target) { _ in }
            count = 1
        }
        out("Geladen: \(count) Datei(en) nach \(target.path)")
        if !skipped.isEmpty {
            out("Gesperrt und nicht geladen: " + skipped.joined(separator: ", "))
        }
    }

    /// Lädt einen Ordner Datei für Datei, damit gesperrte Dateien sicher draußen bleiben.
    private static func download(folder: String, to local: URL, client: RemoteClient,
                                 count: inout Int, skipped: inout [String]) async throws {
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        for e in try await client.list(folder) {
            let full = RemoteClient.join(folder, e.name)
            if blockedReason(full) != nil { skipped.append(full); continue }
            if e.isLink { continue }   // Verweise nicht folgen (Schleifen, Ziele außerhalb)
            if e.isDirectory {
                try await download(folder: full, to: local.appendingPathComponent(e.name),
                                   client: client, count: &count, skipped: &skipped)
            } else {
                count += 1
                if count > maxFiles {
                    throw RemoteError(message: "Mehr als \(maxFiles) Dateien – abgebrochen. Bitte einen kleineren Ordner wählen.")
                }
                try await client.download(full, isDirectory: false,
                                          to: local.appendingPathComponent(e.name)) { _ in }
            }
        }
    }

    // MARK: Sperrliste

    /// Liefert einen Grund, wenn der Pfad Zugangsdaten enthalten könnte, sonst nil.
    static func blockedReason(_ path: String) -> String? {
        let parts = path.split(separator: "/").map { $0.lowercased() }
        for part in parts {
            if [".ssh", ".git", ".gnupg", ".aws", ".config"].contains(part) {
                return "Ordner mit Zugangsdaten ist gesperrt"
            }
        }
        guard let name = parts.last else { return nil }
        let names = ["configuration.php", "settings.php", "config.inc.php", "localsettings.php",
                     "local.xml", "env.php", "parameters.yml", "secrets.yml", "credentials.json",
                     ".htpasswd", ".netrc", ".pgpass", ".my.cnf", "authorized_keys", "known_hosts"]
        let exts = ["pem", "key", "p12", "pfx", "keystore", "jks", "kdbx", "ppk"]
        if name.contains("wp-config") || name.hasPrefix(".env") || names.contains(name)
            || name.hasPrefix("id_rsa") || name.hasPrefix("id_ed25519") || name.hasPrefix("id_ecdsa")
            || name.hasPrefix("id_dsa") || exts.contains((name as NSString).pathExtension) {
            return "Datei kann Zugangsdaten enthalten und ist gesperrt"
        }
        return nil
    }

    // MARK: Hilfen

    private static func loadServers() -> [RemoteServer] {
        guard let data = UserDefaults.standard.data(forKey: RemoteServerStore.key) else { return [] }
        return (try? JSONDecoder().decode([RemoteServer].self, from: data)) ?? []
    }

    private static func readableServer(_ name: String) throws -> RemoteServer {
        let all = loadServers()
        let matches = all.filter { $0.displayName.caseInsensitiveCompare(name) == .orderedSame }
        guard let s = matches.first else {
            throw RemoteError(message: "Server „\(name)“ nicht gefunden. „Spozfinder --server list“ zeigt die freigegebenen.")
        }
        guard s.claudeMayRead else {
            throw RemoteError(message: "Für „\(s.displayName)“ ist Lesen nicht freigegeben. Der Nutzer kann es in Spozfinder beim Server einschalten („Claude darf lesen“).")
        }
        return s
    }

    private static func makeClient(_ s: RemoteServer) -> RemoteClient {
        RemoteClient(server: s, password: Keychain.get(account: s.id.uuidString) ?? "", token: RemoteCancelToken())
    }

    private static func startFolder(_ s: RemoteServer, _ c: RemoteClient) async throws -> String {
        let start = s.startPath.trimmingCharacters(in: .whitespaces)
        if start.hasPrefix("/") { return start }
        let home = try await c.homePath()
        return start.isEmpty ? home : RemoteClient.join(home, start)
    }

    /// Macht einen Pfad absolut und löst „.“ und „..“ auf.
    private static func resolve(_ p: String, base: String) -> String {
        let raw = p.hasPrefix("/") ? p : RemoteClient.join(base, p)
        var parts: [Substring] = []
        for part in raw.split(separator: "/") {
            if part == "." { continue }
            if part == ".." { _ = parts.popLast(); continue }
            parts.append(part)
        }
        return "/" + parts.joined(separator: "/")
    }

    private static func authenticate(_ reason: String) async throws {
        let context = LAContext()
        context.localizedCancelTitle = "Ablehnen"
        var err: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else { return }
        do {
            try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        } catch {
            throw RemoteError(message: "Der Nutzer hat den Zugriff nicht freigegeben.")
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

    private static func out(_ s: String) {
        FileHandle.standardOutput.write(Data((s + "\n").utf8))
    }
}
