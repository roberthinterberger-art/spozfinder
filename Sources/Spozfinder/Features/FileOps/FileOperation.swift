import Foundation
import Darwin

enum FileOpKind: String, Sendable {
    case copy, move, trash, duplicate, compress, extract, undo

    var icon: String {
        switch self {
        case .copy: "doc.on.doc"
        case .move: "arrow.right.doc.on.clipboard"
        case .trash: "trash"
        case .duplicate: "plus.square.on.square"
        case .compress: "doc.zipper"
        case .extract: "archivebox"
        case .undo: "arrow.uturn.backward"
        }
    }
}

enum FileOpStatus: Sendable { case running, finished, failed, cancelled }

/// Ein einzelner (Hintergrund-)Vorgang mit Fortschritt.
@MainActor @Observable
final class FileOperation: Identifiable {
    let id = UUID()
    let kind: FileOpKind
    let title: String
    let destination: URL?
    var status: FileOpStatus = .running
    var phase = "Vorbereiten …"
    var totalBytes: Int64 = 0
    var completedBytes: Int64 = 0
    var totalFiles = 0
    var completedFiles = 0
    var currentFile = ""
    var errorMessage: String?
    var isIndeterminate = false
    let startDate = Date()
    var endDate: Date?
    let token = CancelToken()

    init(kind: FileOpKind, title: String, destination: URL?) {
        self.kind = kind
        self.title = title
        self.destination = destination
    }

    var isRunning: Bool { status == .running }

    /// 0…1 oder nil (unbestimmt)
    var fraction: Double? {
        if status == .finished { return 1 }
        if isIndeterminate { return nil }
        if totalBytes > 0 { return min(1, Double(completedBytes) / Double(totalBytes)) }
        if totalFiles > 0 { return min(1, Double(completedFiles) / Double(totalFiles)) }
        return nil
    }

    var bytesPerSecond: Double {
        let t = (endDate ?? Date()).timeIntervalSince(startDate)
        return t > 0.3 ? Double(completedBytes) / t : 0
    }

    var remainingSeconds: Double? {
        guard isRunning, bytesPerSecond > 0, totalBytes > completedBytes else { return nil }
        return Double(totalBytes - completedBytes) / bytesPerSecond
    }

    func cancel() { token.cancel() }
}

/// Thread-sicheres Abbruch-Signal; beendet ggf. einen laufenden Prozess (ditto/tar).
final class CancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var process: Process?

    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() {
        lock.withLock {
            cancelled = true
            if let p = process, p.isRunning { p.terminate() }
        }
    }

    func attach(_ p: Process?) {
        lock.withLock {
            process = p
            if cancelled, let p, p.isRunning { p.terminate() }
        }
    }

    func check() throws { if isCancelled { throw CancellationError() } }
}

/// Sammelt Fortschritt im Hintergrund und überträgt ihn gedrosselt auf den Main Actor.
final class ProgressSink: @unchecked Sendable {
    private struct Snapshot {
        var bytes: Int64 = 0, files = 0, totalBytes: Int64 = 0, totalFiles = 0
        var current = "", phase: String?, indeterminate = false
    }
    private let op: FileOperation
    private let lock = NSLock()
    private var s = Snapshot()
    private var last = Date.distantPast

    init(_ op: FileOperation) { self.op = op }

    func setTotals(bytes: Int64, files: Int) { lock.withLock { s.totalBytes = bytes; s.totalFiles = files }; flush(force: true) }
    func setPhase(_ p: String, indeterminate: Bool = false) {
        lock.withLock { s.phase = p; s.indeterminate = indeterminate }
        flush(force: true)
    }
    func beginFile(_ name: String) { lock.withLock { s.current = name }; flush() }
    func addBytes(_ n: Int64) { lock.withLock { s.bytes += n }; flush() }
    func fileDone() { lock.withLock { s.files += 1 }; flush() }

    func flush(force: Bool = false) {
        let snap: Snapshot? = lock.withLock {
            let now = Date()
            if !force && now.timeIntervalSince(last) < 0.08 { return nil }
            last = now
            return s
        }
        guard let snap else { return }
        let op = self.op
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                op.completedBytes = snap.bytes
                op.completedFiles = snap.files
                op.totalBytes = snap.totalBytes
                op.totalFiles = snap.totalFiles
                op.currentFile = snap.current
                op.isIndeterminate = snap.indeterminate
                if let p = snap.phase { op.phase = p }
            }
        }
    }
}

struct FileOpError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

// MARK: - copyfile mit Fortschritt

private final class CopyContext {
    let sink: ProgressSink
    let token: CancelToken
    var reported: Int64 = 0
    init(sink: ProgressSink, token: CancelToken) { self.sink = sink; self.token = token }
}

private let navigatorCopyCallback: copyfile_callback_t = { what, stage, state, _, _, ctx in
    guard let ctx else { return COPYFILE_CONTINUE }
    let c = Unmanaged<CopyContext>.fromOpaque(ctx).takeUnretainedValue()
    if c.token.isCancelled { return COPYFILE_QUIT }
    if what == COPYFILE_COPY_DATA && stage == COPYFILE_PROGRESS {
        var copied: off_t = 0
        if copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied) == 0 {
            let delta = Int64(copied) - c.reported
            if delta > 0 { c.sink.addBytes(delta); c.reported = Int64(copied) }
        }
    }
    return COPYFILE_CONTINUE
}

enum FileEngine {
    static func itemExists(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    static func volume(of url: URL) -> URL? {
        var u = url
        while !itemExists(u) && u.path != "/" { u = u.deletingLastPathComponent() }
        return (try? u.resourceValues(forKeys: [.volumeURLKey]))?.volume
    }

    /// Bytes + Dateien eines Objekts (rekursiv)
    static func measure(_ url: URL, token: CancelToken) -> (Int64, Int) {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .isDirectoryKey, .isSymbolicLinkKey]
        guard let v = try? url.resourceValues(forKeys: Set(keys)) else { return (0, 1) }
        if v.isDirectory != true || v.isSymbolicLink == true { return (Int64(v.fileSize ?? 0), 1) }
        var bytes: Int64 = 0, files = 0
        if let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: []) {
            for case let u as URL in e {
                if token.isCancelled { break }
                let rv = try? u.resourceValues(forKeys: Set(keys))
                if rv?.isDirectory != true || rv?.isSymbolicLink == true {
                    bytes += Int64(rv?.fileSize ?? 0)
                    files += 1
                }
            }
        }
        return (bytes, max(files, 1))
    }

    /// Kopiert Datei/Ordner rekursiv (APFS-Clone wenn möglich) mit Byte-Fortschritt.
    static func copyTree(_ src: URL, _ dst: URL, sink: ProgressSink, token: CancelToken) throws {
        try token.check()
        let v = try src.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
        if v.isDirectory == true && v.isSymbolicLink != true {
            try FileManager.default.createDirectory(at: dst, withIntermediateDirectories: false)
            let children = try FileManager.default.contentsOfDirectory(at: src, includingPropertiesForKeys: nil, options: [])
            for c in children {
                try copyTree(c, dst.appendingPathComponent(c.lastPathComponent), sink: sink, token: token)
            }
            _ = copyfile(src.path, dst.path, nil, copyfile_flags_t(COPYFILE_ACL | COPYFILE_STAT | COPYFILE_XATTR))
        } else {
            sink.beginFile(src.lastPathComponent)
            try copyFile(src, dst, size: Int64(v.fileSize ?? 0), sink: sink, token: token)
            sink.fileDone()
        }
    }

    private static func copyFile(_ src: URL, _ dst: URL, size: Int64, sink: ProgressSink, token: CancelToken) throws {
        let ctx = CopyContext(sink: sink, token: token)
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }
        let ptr = Unmanaged.passUnretained(ctx).toOpaque()
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(navigatorCopyCallback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), ptr)
        let rc = withExtendedLifetime(ctx) {
            copyfile(src.path, dst.path, state, copyfile_flags_t(COPYFILE_CLONE))
        }
        if rc != 0 {
            let err = errno
            try? FileManager.default.removeItem(at: dst)
            try token.check()
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err),
                          userInfo: [NSLocalizedDescriptionKey: "„\(src.lastPathComponent)“ konnte nicht kopiert werden (\(String(cString: strerror(err))))."])
        }
        if size > ctx.reported { sink.addBytes(size - ctx.reported) }
    }

    /// Externes Programm ausführen (abbrechbar).
    static func run(_ exe: String, _ args: [String], cwd: URL? = nil, stdout: FileHandle? = nil, token: CancelToken) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        if let cwd { p.currentDirectoryURL = cwd }
        let errPipe = Pipe()
        p.standardError = errPipe
        p.standardOutput = stdout ?? FileHandle.nullDevice
        try p.run()
        token.attach(p)
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        token.attach(nil)
        try token.check()
        if p.terminationStatus != 0 {
            let msg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw FileOpError(message: msg.isEmpty ? "\((exe as NSString).lastPathComponent) ist fehlgeschlagen (Code \(p.terminationStatus))." : msg)
        }
    }

    // MARK: Namen

    static func splitName(_ url: URL) -> (base: String, ext: String) {
        let name = url.lastPathComponent
        let isPlainFolder = url.hasDirectoryPath || (itemExists(url) && url.isDirectoryURL && !url.isPackageURL)
        let ext = isPlainFolder ? "" : url.pathExtension
        if ext.isEmpty || name.hasPrefix(".") && name.dropFirst().contains(".") == false { return (name, "") }
        return (String(name.dropLast(ext.count + 1)), ext)
    }

    /// Freien Namen finden. `copySuffix`: „Name Kopie“, „Name Kopie 2“ – sonst „Name 2“, „Name 3“.
    /// Bei `copySuffix == false` wird zuerst der Originalname probiert.
    static func uniqueURL(for url: URL, copySuffix: Bool, reserved: Set<String> = []) -> URL {
        let dir = url.deletingLastPathComponent()
        var (base, ext) = splitName(url)
        func free(_ u: URL) -> Bool { !itemExists(u) && !reserved.contains(u.path.lowercased()) }
        func make(_ name: String) -> URL {
            dir.appendingPathComponent(ext.isEmpty ? name : "\(name).\(ext)", isDirectory: url.hasDirectoryPath)
        }
        if copySuffix {
            if let r = base.range(of: #" Kopie( \d+)?$"#, options: .regularExpression) { base.removeSubrange(r) }
            let first = make("\(base) Kopie")
            if free(first) { return first }
            var n = 2
            while true { let u = make("\(base) Kopie \(n)"); if free(u) { return u }; n += 1 }
        } else {
            if free(url) { return url }
            var n = 2
            if let r = base.range(of: #" \d+$"#, options: .regularExpression),
               let num = Int(base[r].trimmingCharacters(in: .whitespaces)) {
                n = num + 1
                base.removeSubrange(r)
            }
            while true { let u = make("\(base) \(n)"); if free(u) { return u }; n += 1 }
        }
    }

    static func isValidName(_ name: String) -> Bool {
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !t.isEmpty && !t.contains("/") && t != "." && t != ".."
    }
}
