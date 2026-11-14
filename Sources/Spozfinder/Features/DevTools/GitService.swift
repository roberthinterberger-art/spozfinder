import SwiftUI

enum GitFileState: Sendable {
    case modified, added, deleted, untracked, renamed, conflicted, ignored
    var letter: String {
        switch self { case .modified: "M"; case .added: "A"; case .deleted: "D"; case .untracked: "?"; case .renamed: "R"; case .conflicted: "U"; case .ignored: "!" }
    }
    var color: Color {
        switch self { case .modified: .orange; case .added: .green; case .deleted: .red; case .untracked: .blue; case .renamed: .purple; case .conflicted: .pink; case .ignored: .gray }
    }
    /// Höher = wichtiger (für Ordner-Aggregation)
    var priority: Int {
        switch self {
        case .conflicted: 5
        case .modified, .deleted, .renamed: 4
        case .added: 3
        case .untracked: 2
        case .ignored: 1
        }
    }
    /// Für Ordner: aggregierter Zustand
    var aggregated: GitFileState {
        switch self {
        case .conflicted: .conflicted
        case .modified, .deleted, .renamed: .modified
        case .added: .added
        case .untracked: .untracked
        case .ignored: .ignored
        }
    }
}

struct GitInfo: Sendable {
    var root: URL
    var branch: String
    /// Status pro Datei/Ordner-URL im aktuellen Verzeichnis (Ordner aggregiert)
    var states: [URL: GitFileState]
    var ahead: Int = 0
    var behind: Int = 0
}

/// Roh-Status eines Repositories (gecacht, damit mehrere Tabs nicht doppelt laufen)
struct GitRepoStatus: Sendable {
    var root: String
    var branch: String
    var ahead: Int
    var behind: Int
    /// Pfad relativ zum Root → Status
    var entries: [(String, GitFileState)]
}

final class GitService: Sendable {
    static let shared = GitService()
    private let cache = GitCache()

    static let gitPath = "/usr/bin/git"

    /// Liefert nil, wenn `directory` nicht in einem Git-Repository liegt.
    func info(for directory: URL) async -> GitInfo? {
        guard FileManager.default.isExecutableFile(atPath: Self.gitPath) else { return nil }
        guard let status = await cache.status(for: directory) else { return nil }
        return Self.makeInfo(status: status, directory: directory)
    }

    // MARK: - Abbildung auf direkte Kinder

    static func makeInfo(status: GitRepoStatus, directory: URL) -> GitInfo {
        let realDir = directory.resolvingSymlinksInPath().standardizedFileURL.path
        let root = status.root
        var rel: String
        if realDir == root {
            rel = ""
        } else if realDir.hasPrefix(root.hasSuffix("/") ? root : root + "/") {
            rel = String(realDir.dropFirst(root.count))
            while rel.hasPrefix("/") { rel.removeFirst() }
        } else {
            rel = ""
        }
        let prefix = rel.isEmpty ? "" : rel + "/"

        var byChild: [String: (state: GitFileState, isNested: Bool)] = [:]
        for (path, state) in status.entries {
            guard prefix.isEmpty || path.hasPrefix(prefix) else { continue }
            let rest = String(path.dropFirst(prefix.count))
            guard !rest.isEmpty else { continue }
            let parts = rest.split(separator: "/", omittingEmptySubsequences: true)
            guard let first = parts.first else { continue }
            let nested = parts.count > 1 || rest.hasSuffix("/")
            let s = nested ? state.aggregated : state
            let key = String(first)
            if let existing = byChild[key] {
                if s.priority > existing.state.priority { byChild[key] = (s, nested || existing.isNested) }
            } else {
                byChild[key] = (s, nested)
            }
        }

        // contentsOfDirectory liefert je nach Eingabe /private/tmp/… oder /tmp/…,
        // daher Schlüssel für alle Varianten des Basis-Pfads (mit/ohne Slash) anlegen.
        let bases = baseVariants(of: directory)
        var states: [URL: GitFileState] = [:]
        for (name, entry) in byChild {
            for base in bases {
                states[base.appendingPathComponent(name, isDirectory: true)] = entry.state
                states[base.appendingPathComponent(name, isDirectory: false)] = entry.state
            }
        }
        return GitInfo(root: URL(fileURLWithPath: root, isDirectory: true), branch: status.branch,
                       states: states, ahead: status.ahead, behind: status.behind)
    }

    static func baseVariants(of directory: URL) -> [URL] {
        var paths = Set<String>()
        for p in [directory.path, directory.standardizedFileURL.path, directory.resolvingSymlinksInPath().path] {
            paths.insert(p)
            if p.hasPrefix("/private/") { paths.insert(String(p.dropFirst(8))) }
            else if ["/tmp", "/var", "/etc"].contains(where: { p == $0 || p.hasPrefix($0 + "/") }) { paths.insert("/private" + p) }
        }
        return paths.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    // MARK: - Parser

    static func parsePorcelain(_ data: Data, root: String) -> GitRepoStatus {
        let fields = data.split(separator: 0, omittingEmptySubsequences: true)
            .map { String(decoding: $0, as: UTF8.self) }
        var branch = "?"
        var ahead = 0, behind = 0
        var entries: [(String, GitFileState)] = []
        var i = 0
        while i < fields.count {
            let f = fields[i]
            i += 1
            if f.hasPrefix("## ") {
                (branch, ahead, behind) = parseBranch(String(f.dropFirst(3)))
                continue
            }
            guard f.count >= 4 else { continue }
            let chars = Array(f)
            let x = chars[0], y = chars[1]
            let path = String(chars[3...])
            if x == "R" || x == "C" { i += 1 } // Originalpfad überspringen
            let state: GitFileState
            let xy = String([x, y])
            if ["DD", "AU", "UD", "UA", "DU", "AA", "UU"].contains(xy) {
                state = .conflicted
            } else if x == "?" {
                state = .untracked
            } else if x == "!" {
                state = .ignored
            } else if x == "R" || y == "R" || x == "C" {
                state = .renamed
            } else if x == "D" || y == "D" {
                state = .deleted
            } else if x == "A" && (y == " " || y == "A") {
                state = .added
            } else {
                state = .modified
            }
            entries.append((path, state))
        }
        return GitRepoStatus(root: root, branch: branch, ahead: ahead, behind: behind, entries: entries)
    }

    static func parseBranch(_ s: String) -> (String, Int, Int) {
        var head = s
        var ahead = 0, behind = 0
        if let open = s.lastIndex(of: "["), s.hasSuffix("]") {
            let inside = s[s.index(after: open)..<s.index(before: s.endIndex)]
            for part in inside.split(separator: ",") {
                let p = part.trimmingCharacters(in: .whitespaces)
                if p.hasPrefix("ahead ") { ahead = Int(p.dropFirst(6)) ?? 0 }
                if p.hasPrefix("behind ") { behind = Int(p.dropFirst(7)) ?? 0 }
            }
            head = String(s[..<open]).trimmingCharacters(in: .whitespaces)
        }
        if head.hasPrefix("No commits yet on ") { return (String(head.dropFirst(18)), ahead, behind) }
        if head.hasPrefix("Initial commit on ") { return (String(head.dropFirst(18)), ahead, behind) }
        if head.hasPrefix("HEAD (no branch)") { return ("HEAD (losgelöst)", ahead, behind) }
        if let r = head.range(of: "...") { head = String(head[..<r.lowerBound]) }
        return (head, ahead, behind)
    }
}

// MARK: - Cache + Prozess

actor GitCache {
    private struct Entry { var date: Date; var status: GitRepoStatus? }
    private var byDirectory: [String: Entry] = [:]
    private var byRoot: [String: Entry] = [:]
    private var inFlight: [String: Task<GitRepoStatus?, Never>] = [:]
    private let ttl: TimeInterval = 2

    func status(for directory: URL) async -> GitRepoStatus? {
        let dirKey = directory.resolvingSymlinksInPath().standardizedFileURL.path
        let now = Date()
        if let e = byDirectory[dirKey], now.timeIntervalSince(e.date) < ttl { return e.status }

        // Root bestimmen (bekannte Roots zuerst prüfen)
        for (root, e) in byRoot where now.timeIntervalSince(e.date) < ttl {
            if dirKey == root || dirKey.hasPrefix(root + "/") {
                byDirectory[dirKey] = Entry(date: e.date, status: e.status)
                return e.status
            }
        }
        if let t = inFlight[dirKey] { return await t.value }

        let task = Task<GitRepoStatus?, Never>.detached {
            guard let top = await GitProcess.run(["-C", dirKey, "rev-parse", "--show-toplevel"]),
                  top.status == 0 else { return nil }
            let root = String(decoding: top.output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !root.isEmpty else { return nil }
            guard let st = await GitProcess.run(["-C", root, "status", "--porcelain=v1", "-b", "-z", "--untracked-files=normal"]),
                  st.status == 0 else { return nil }
            let realRoot = URL(fileURLWithPath: root).resolvingSymlinksInPath().standardizedFileURL.path
            return GitService.parsePorcelain(st.output, root: realRoot)
        }
        inFlight[dirKey] = task
        let result = await task.value
        inFlight[dirKey] = nil
        let entry = Entry(date: Date(), status: result)
        byDirectory[dirKey] = entry
        if let r = result { byRoot[r.root] = entry }
        if byDirectory.count > 200 { byDirectory.removeAll() }
        return result
    }
}

enum GitProcess {
    struct Result: Sendable { var status: Int32; var output: Data }

    /// Führt git asynchron aus, mit Timeout. Blockiert nie den Main Thread.
    static func run(_ args: [String], timeout: TimeInterval = 3) async -> Result? {
        await withCheckedContinuation { (cont: CheckedContinuation<Result?, Never>) in
            DispatchQueue.global(qos: .utility).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: GitService.gitPath)
                p.arguments = args
                var env = ProcessInfo.processInfo.environment
                env["GIT_OPTIONAL_LOCKS"] = "0"
                env["GIT_TERMINAL_PROMPT"] = "0"
                env["LC_ALL"] = "C"
                p.environment = env
                let out = Pipe()
                p.standardOutput = out
                p.standardError = FileHandle.nullDevice
                p.standardInput = FileHandle.nullDevice
                do { try p.run() } catch { cont.resume(returning: nil); return }
                let timer = DispatchWorkItem { if p.isRunning { p.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                timer.cancel()
                cont.resume(returning: Result(status: p.terminationStatus, output: data))
            }
        }
    }
}
