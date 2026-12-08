import Foundation

/// Ein Eintrag in einem Server-Ordner.
struct RemoteEntry: Identifiable, Hashable, Sendable {
    var name: String
    var isDirectory: Bool
    var isLink = false
    var size: Int64?
    var dateText = ""
    var id: String { name }
}

struct RemoteError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Hält den gerade laufenden Hilfsprozess, damit „Abbrechen“ ihn beenden kann.
final class RemoteCancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }
    func reset() { lock.withLock { cancelled = false } }

    func cancel() {
        lock.withLock {
            cancelled = true
            if let p = process, p.isRunning { p.terminate() }
        }
    }

    fileprivate func attach(_ p: Process) -> Bool {
        lock.withLock {
            if cancelled { return false }
            process = p
            return true
        }
    }
    fileprivate func detach() { lock.withLock { process = nil } }
}

/// Spricht mit dem Server über Bordmittel von macOS:
/// FTP/FTPS über `curl`, SFTP über `sftp` (OpenSSH). Das Passwort wird nie als
/// Befehlszeilen-Argument übergeben (dort wäre es für andere Prozesse sichtbar).
struct RemoteClient: Sendable {
    let server: RemoteServer
    let password: String
    let token: RemoteCancelToken

    // MARK: Öffentliche Befehle

    /// Meldet sich an und liefert den Startordner des Servers.
    func homePath() async throws -> String {
        switch server.proto {
        case .sftp:
            let out = try await sftp(["pwd"])
            if let line = out.split(separator: "\n").first(where: { $0.hasPrefix("Remote working directory:") }) {
                return String(line.dropFirst("Remote working directory:".count)).trimmingCharacters(in: .whitespaces)
            }
            return "/"
        case .ftp, .ftps:
            // curl schickt nach dem Anmelden selbst PWD; die Antwort steht im ausführlichen Protokoll.
            let r = try await curl(["url": ftpBaseURL + "/"], extraArgs: ["-v"], output: "/dev/null")
            if let range = r.stderr.range(of: #"257 "[^"]*""#, options: .regularExpression) {
                return String(r.stderr[range].dropFirst(5).dropLast())
            }
            return "/"
        }
    }

    func list(_ path: String) async throws -> [RemoteEntry] {
        let text: String
        switch server.proto {
        case .sftp: text = try await sftp(["cd \(q(path))", "ls -la"])
        case .ftp, .ftps:
            // „LIST -a“ zeigt auch versteckte Dateien (.htaccess); nicht jeder Server kennt das.
            let url = ftpURL(path, directory: true)
            if let r = try? await curl(["url": url, "request": "LIST -a"]) {
                text = r.stdout
            } else {
                try checkCancel()
                text = try await curl(["url": url]).stdout
            }
        }
        return Self.parseListing(text)
            .filter { $0.name != "." && $0.name != ".." }
            .sorted {
                if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
    }

    /// Lädt eine Datei oder einen ganzen Ordner nach `local` (Zielpfad inkl. Name).
    func download(_ remote: String, isDirectory: Bool, to local: URL, progress: @Sendable (String) -> Void) async throws {
        switch server.proto {
        case .sftp:
            progress(Self.name(remote))
            _ = try await sftp([(isDirectory ? "get -r " : "get ") + "\(q(remote)) \(q(local.path))"])
        case .ftp, .ftps:
            if isDirectory {
                try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
                for e in try await list(remote) {
                    try checkCancel()
                    try await download(Self.join(remote, e.name), isDirectory: e.isDirectory,
                                       to: local.appendingPathComponent(e.name), progress: progress)
                }
            } else {
                progress(Self.name(remote))
                _ = try await curl(["url": ftpURL(remote, directory: false)], output: local.path)
            }
        }
    }

    /// Lädt eine lokale Datei oder einen Ordner in den Server-Ordner `remoteDir` hoch.
    func upload(_ local: URL, into remoteDir: String, progress: @Sendable (String) -> Void) async throws {
        let target = Self.join(remoteDir, local.lastPathComponent)
        let isDir = (try? local.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
        switch server.proto {
        case .sftp:
            progress(local.lastPathComponent)
            // Ordner nicht mit „put -r“ (das nimmt auch .DS_Store mit), sondern selbst durchgehen:
            // „-mkdir“ (Fehler ignorieren, falls es den Ordner schon gibt) und „put“ je Datei.
            var commands: [String] = []
            if isDir {
                try sftpUploadCommands(local, to: target, into: &commands)
            } else {
                commands = ["put \(q(local.path)) \(q(target))"]
            }
            _ = try await sftp(commands)
        case .ftp, .ftps:
            if isDir {
                try await quote(["*MKD \(target)"])   // * = Fehler ignorieren (Ordner gibt es schon)
                let children = try FileManager.default.contentsOfDirectory(at: local, includingPropertiesForKeys: nil)
                for child in children where !Self.skipOnUpload(child.lastPathComponent) {
                    try checkCancel()
                    try await upload(child, into: target, progress: progress)
                }
            } else {
                progress(local.lastPathComponent)
                _ = try await curl(["url": ftpURL(target, directory: false), "upload-file": local.path],
                                   extraArgs: ["--ftp-create-dirs"])
            }
        }
    }

    /// Mac-Verwaltungsdateien und der Projektstand von Bertfinity (.bertfinity), die auf einem Server nichts zu suchen haben.
    static func skipOnUpload(_ name: String) -> Bool {
        name == ".DS_Store" || name.hasPrefix("._") || name == ".bertfinity"
    }

    /// Baut die sftp-Befehle, um den Ordner `local` als `remote` hochzuladen.
    private func sftpUploadCommands(_ local: URL, to remote: String, into commands: inout [String]) throws {
        commands.append("-mkdir \(q(remote))")
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        let children = try FileManager.default.contentsOfDirectory(at: local, includingPropertiesForKeys: keys)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for child in children where !Self.skipOnUpload(child.lastPathComponent) {
            let values = try? child.resourceValues(forKeys: Set(keys))
            let target = Self.join(remote, child.lastPathComponent)
            if values?.isDirectory == true {
                try sftpUploadCommands(child, to: target, into: &commands)
            } else if values?.isSymbolicLink == true {
                // Verweise auf Ordner überspringen (Schleifengefahr), auf Dateien: Ziel hochladen
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: child.path, isDirectory: &isDir), !isDir.boolValue {
                    commands.append("put \(q(child.path)) \(q(target))")
                }
            } else {
                commands.append("put \(q(child.path)) \(q(target))")
            }
        }
    }

    func makeDirectory(_ path: String) async throws {
        switch server.proto {
        case .sftp: _ = try await sftp(["mkdir \(q(path))"])
        case .ftp, .ftps: try await quote(["MKD \(path)"])
        }
    }

    func rename(_ from: String, to: String) async throws {
        switch server.proto {
        case .sftp: _ = try await sftp(["rename \(q(from)) \(q(to))"])
        case .ftp, .ftps: try await quote(["RNFR \(from)", "RNTO \(to)"])
        }
    }

    /// Löscht eine Datei oder einen Ordner samt Inhalt.
    func delete(_ path: String, isDirectory: Bool, progress: @Sendable (String) -> Void) async throws {
        progress(Self.name(path))
        if isDirectory {
            for e in try await list(path) {
                try checkCancel()
                try await delete(Self.join(path, e.name), isDirectory: e.isDirectory && !e.isLink, progress: progress)
            }
        }
        switch server.proto {
        case .sftp: _ = try await sftp([(isDirectory ? "rmdir " : "rm ") + q(path)])
        case .ftp, .ftps: try await quote([(isDirectory ? "RMD " : "DELE ") + path])
        }
    }

    // MARK: Pfade

    static func join(_ dir: String, _ name: String) -> String {
        dir.hasSuffix("/") ? dir + name : dir + "/" + name
    }

    static func parent(_ path: String) -> String {
        let parts = path.split(separator: "/")
        return parts.count <= 1 ? "/" : "/" + parts.dropLast().joined(separator: "/")
    }

    static func name(_ path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    // MARK: Auflistung lesen

    /// Versteht die Unix-Form (`drwxr-xr-x 2 user group 4096 Jan 1 12:00 Name`)
    /// und die Windows/IIS-Form (`01-31-24  03:15PM  <DIR>  Name`).
    static func parseListing(_ text: String) -> [RemoteEntry] {
        var result: [RemoteEntry] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = String(raw)
            if line.hasPrefix("sftp>") || line.hasPrefix("total ") { continue }
            let fields = line.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: true)
            if let first = fields.first, first.count >= 10, "dl-cbps".contains(first.first!), fields.count == 9 {
                var name = String(fields[8])
                let isLink = first.first == "l"
                if isLink, let r = name.range(of: " -> ") { name = String(name[..<r.lowerBound]) }
                // Bei Links nehmen wir „Ordner“ an, wenn kein Punkt im Namen ist – genauer geht es ohne Nachfrage nicht.
                let isDir = first.first == "d" || (isLink && !name.contains("."))
                result.append(RemoteEntry(name: name, isDirectory: isDir, isLink: isLink,
                                          size: isDir ? nil : Int64(fields[4]),
                                          dateText: "\(fields[5]) \(fields[6]) \(fields[7])"))
                continue
            }
            let w = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            if w.count == 4, w[0].contains("-"), w[1].hasSuffix("M") {
                let isDir = w[2] == "<DIR>"
                result.append(RemoteEntry(name: String(w[3]), isDirectory: isDir,
                                          size: isDir ? nil : Int64(w[2]), dateText: "\(w[0]) \(w[1])"))
            }
        }
        return result
    }

    // MARK: SFTP

    /// Setzt einen Pfad für die sftp-Befehlszeile in Anführungszeichen.
    private func q(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Zeilenumbrüche in Namen (z. B. von einem manipulierten Server) würden in der
    /// Befehlsliste für sftp/curl eine neue Zeile beginnen – bei sftp könnte „!befehl“ dann
    /// ein Programm auf diesem Mac starten. Solche Namen werden deshalb abgelehnt.
    private static func rejectLineBreaks(_ parts: [String]) throws {
        if parts.contains(where: { $0.unicodeScalars.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\0" }) }) {
            throw RemoteError(message: "Der Name enthält einen Zeilenumbruch und kann nicht sicher übertragen werden.")
        }
    }

    private func sftp(_ commands: [String]) async throws -> String {
        try Self.rejectLineBreaks(commands)
        var args = ["-o", "BatchMode=no",                 // muss vor -b stehen, sonst kein Passwort möglich
                    "-o", "StrictHostKeyChecking=accept-new",
                    "-o", "ConnectTimeout=20",
                    "-o", "NumberOfPasswordPrompts=1",
                    "-o", "ServerAliveInterval=15",
                    "-b", "-", "-P", String(server.port)]
        // Ohne Sprachangabe (Start aus Dock/Finder) gibt sftp Umlaute maskiert aus.
        var env: [String: String] = ["LC_ALL": "en_US.UTF-8"]
        if !password.isEmpty {
            env["SSH_ASKPASS"] = try Self.askpassScript().path
            env["SSH_ASKPASS_REQUIRE"] = "force"
            env["SPOZ_REMOTE_PW"] = password
        } else {
            args = ["-o", "PasswordAuthentication=no"] + args  // nur Schlüssel
        }
        args.append("--")   // Ziel nie als Option deuten
        args.append(server.user.isEmpty ? server.host : "\(server.user)@\(server.host)")
        // „@“ vor jedem Befehl unterdrückt das Echo „sftp> …“
        // („-“ = Fehler ignorieren muss davor stehen: „-@mkdir“.)
        let input = commands.map { $0.hasPrefix("-") ? "-@" + $0.dropFirst() : "@" + $0 }
            .joined(separator: "\n") + "\n"
        let r = try await run("/usr/bin/sftp", args, stdin: input, env: env)
        if r.status != 0 { throw RemoteError(message: Self.sftpMessage(r.stderr)) }
        return r.stdout
    }

    /// Hilfsskript, das ssh nach dem Passwort fragt; es liest das Passwort aus der Umgebung.
    private static func askpassScript() throws -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Spozfinder", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("askpass.sh")
        let body = "#!/bin/sh\nprintf '%s\\n' \"$SPOZ_REMOTE_PW\"\n"
        if (try? String(contentsOf: url, encoding: .utf8)) != body {
            try body.write(to: url, atomically: true, encoding: .utf8)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    private static func sftpMessage(_ err: String) -> String {
        let e = err.lowercased()
        if e.contains("permission denied") && (e.contains("publickey") || e.contains("password")) {
            return "Anmeldung abgelehnt – Benutzername oder Passwort stimmt nicht."
        }
        if e.contains("could not resolve hostname") { return "Server nicht gefunden – Adresse prüfen." }
        if e.contains("connection refused") { return "Der Server lehnt die Verbindung ab – Port prüfen." }
        if e.contains("timed out") { return "Zeitüberschreitung – der Server antwortet nicht." }
        if e.contains("host key verification failed") || e.contains("remote host identification has changed") {
            return "Der Schlüssel des Servers hat sich geändert (Eintrag in ~/.ssh/known_hosts prüfen)."
        }
        if e.contains("no such file") { return "Datei oder Ordner nicht gefunden." }
        if e.contains("permission denied") { return "Keine Berechtigung auf dem Server." }
        let lines = err.split(whereSeparator: \.isNewline).map(String.init)
            .filter { !$0.hasPrefix("Warning: Permanently added") && !$0.isEmpty }
        return lines.last ?? "Unbekannter Fehler"
    }

    // MARK: FTP

    private var ftpBaseURL: String {
        // %2F = absolute Pfade ab der Server-Wurzel
        "ftp://\(server.host):\(server.port)/%2F"
    }

    private func ftpURL(_ path: String, directory: Bool) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~!$&'()*+,=:@"))
        let parts = path.split(separator: "/").map {
            String($0).addingPercentEncoding(withAllowedCharacters: allowed) ?? String($0)
        }
        var url = ftpBaseURL
        if !parts.isEmpty { url += "/" + parts.joined(separator: "/") }
        if directory { url += "/" }
        return url
    }

    /// Führt reine FTP-Befehle aus (MKD, DELE, RMD, RNFR/RNTO).
    private func quote(_ commands: [String]) async throws {
        _ = try await curl(["url": ftpBaseURL + "/"], quotes: commands, output: "/dev/null")
    }

    /// curl liest alle Angaben (auch Benutzer + Passwort) über die Standardeingabe.
    private func curl(_ options: [String: String], quotes: [String] = [], extraArgs: [String] = [],
                      output: String? = nil) async throws -> (stdout: String, stderr: String) {
        try Self.rejectLineBreaks(Array(options.values) + quotes + [output ?? ""])
        func c(_ s: String) -> String {
            "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        var config = "user = \(c(server.user.isEmpty ? "anonymous:" : "\(server.user):\(password)"))\n"
        for (k, v) in options { config += "\(k) = \(c(v))\n" }
        for qc in quotes { config += "quote = \(c(qc))\n" }
        if let output { config += "output = \(c(output))\n" }

        var args = ["-q", "-sS", "--connect-timeout", "20", "--ftp-pasv",
                    "--speed-limit", "1", "--speed-time", "60"]   // hängende Übertragung nach 60 s abbrechen + extraArgs
        if server.proto == .ftps {
            args.append("--ssl-reqd")
            if server.allowInsecureTLS { args.append("-k") }
        }
        args += ["-K", "-"]
        // LibreSSL kann die TLS-Sitzung für die Datenverbindung wiederverwenden; viele Server verlangen das.
        let r = try await run("/usr/bin/curl", args, stdin: config, env: ["CURL_SSL_BACKEND": "libressl"])
        if r.status != 0 { throw RemoteError(message: Self.curlMessage(r.status, r.stderr)) }
        return (r.stdout, r.stderr)
    }

    private static func curlMessage(_ code: Int32, _ err: String) -> String {
        switch code {
        case 6: return "Server nicht gefunden – Adresse prüfen."
        case 7: return "Keine Verbindung zum Server – Adresse und Port prüfen."
        case 28: return "Zeitüberschreitung – der Server antwortet nicht."
        case 67: return "Anmeldung abgelehnt – Benutzername oder Passwort stimmt nicht."
        case 9: return "Zugriff auf den Ordner verweigert."
        case 78: return "Datei oder Ordner nicht gefunden."
        case 25: return "Hochladen abgelehnt (keine Schreibrechte?)."
        case 21: return "Der Server hat den Befehl abgelehnt (keine Berechtigung oder Name schon vergeben?)."
        case 35, 60: return "TLS-Problem – in den Servereinstellungen „Zertifikat nicht prüfen“ einschalten."
        case 64: return "Der Server bietet kein TLS an – Protokoll „FTP“ wählen."
        default:
            let line = err.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
            return line.isEmpty ? "Fehler (curl \(code))" : line.replacingOccurrences(of: "curl: ", with: "")
        }
    }

    // MARK: Prozesse

    private func checkCancel() throws {
        if token.isCancelled { throw CancellationError() }
    }

    private func run(_ exe: String, _ args: [String], stdin: String, env: [String: String]) async throws
        -> (status: Int32, stdout: String, stderr: String) {
        try checkCancel()
        let token = self.token
        let result: (Int32, Data, Data) = await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                signal(SIGPIPE, SIG_IGN)
                let p = Process()
                p.executableURL = URL(fileURLWithPath: exe)
                p.arguments = args
                var e = ProcessInfo.processInfo.environment
                for (k, v) in env { e[k] = v }
                p.environment = e
                let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
                p.standardInput = inPipe
                p.standardOutput = outPipe
                p.standardError = errPipe
                guard token.attach(p) else { cont.resume(returning: (-2, Data(), Data())); return }
                do { try p.run() } catch {
                    token.detach()
                    cont.resume(returning: (-1, Data(), Data(error.localizedDescription.utf8)))
                    return
                }
                try? inPipe.fileHandleForWriting.write(contentsOf: Data(stdin.utf8))
                try? inPipe.fileHandleForWriting.close()
                var errData = Data()
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.global().async {
                    errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                group.wait()
                p.waitUntilExit()
                token.detach()
                cont.resume(returning: (p.terminationStatus, outData, errData))
            }
        }
        try checkCancel()
        return (result.0, String(decoding: result.1, as: UTF8.self), String(decoding: result.2, as: UTF8.self))
    }
}
