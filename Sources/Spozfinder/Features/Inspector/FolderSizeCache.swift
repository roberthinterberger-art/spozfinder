import Foundation

/// Rekursive Größenberechnung (synchron, für Hintergrund-Tasks).
enum FolderSizer {
    static let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileSizeKey, .isRegularFileKey]

    /// Summe der belegten Größe aller Dateien unter `url`. Prüft `Task.isCancelled`.
    static func size(of url: URL) -> Int64 {
        let keySet = Set(keys)
        if let v = try? url.resourceValues(forKeys: keySet), v.isRegularFile == true {
            return Int64(v.totalFileAllocatedSize ?? v.fileSize ?? 0)
        }
        guard let en = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }) else { return 0 }
        var total: Int64 = 0
        var n = 0
        while let obj = en.nextObject() {
            n += 1
            if n % 512 == 0 && Task.isCancelled { break }
            guard let u = obj as? URL, let v = try? u.resourceValues(forKeys: keySet),
                  v.isRegularFile == true else { continue }
            total += Int64(v.totalFileAllocatedSize ?? v.fileSize ?? 0)
        }
        return total
    }
}

/// Cache für Ordnergrößen mit begrenzter Parallelität.
@MainActor @Observable
final class FolderSizeCache {
    static let shared = FolderSizeCache()

    var sizes: [URL: Int64] = [:]
    /// URLs, die gerade berechnet werden oder warten
    private(set) var inProgress: Set<URL> = []

    @ObservationIgnored private var pending: [URL] = []
    @ObservationIgnored private var running: [URL: Task<Int64, Never>] = [:]
    @ObservationIgnored private var waiters: [URL: [CheckedContinuation<Int64, Never>]] = [:]
    @ObservationIgnored private let maxConcurrent = 3

    /// Größe asynchron berechnen (falls nicht im Cache)
    func request(_ url: URL) {
        guard sizes[url] == nil, !inProgress.contains(url) else { return }
        inProgress.insert(url)
        pending.append(url)
        pump()
    }

    /// Berechnet (oder liefert aus dem Cache) die Größe eines Ordners/einer Datei.
    func computeSize(_ url: URL) async -> Int64 {
        if let s = sizes[url] { return s }
        return await withCheckedContinuation { cont in
            waiters[url, default: []].append(cont)
            if inProgress.contains(url) {
                // Vorziehen, falls nur in der Warteschlange
                if let i = pending.firstIndex(of: url) { pending.remove(at: i); pending.insert(url, at: 0) }
            } else {
                inProgress.insert(url)
                pending.insert(url, at: 0)
            }
            pump()
        }
    }

    /// Verwirft die Größe von `url`, aller übergeordneten und untergeordneten Ordner
    /// (Abgleich über den Pfad, unabhängig von "/" am Ende). Neu berechnet wird bei der nächsten Anfrage.
    func invalidate(_ url: URL) {
        let p = url.standardizedFileURL.path
        let affected = sizes.keys.filter { key in
            let kp = key.standardizedFileURL.path
            return kp == p || p.hasPrefix(kp + "/") || kp.hasPrefix(p + "/")
        }
        for key in affected { sizes[key] = nil }
    }

    /// Alle wartenden und laufenden Berechnungen abbrechen.
    func cancelAll() {
        for (_, t) in running { t.cancel() }
        running.removeAll()
        for u in pending { finish(u, size: nil) }
        pending.removeAll()
    }

    func cancel(_ url: URL) {
        if let i = pending.firstIndex(of: url) {
            pending.remove(at: i)
            finish(url, size: nil)
        }
        running[url]?.cancel()
    }

    private func pump() {
        while running.count < maxConcurrent, !pending.isEmpty {
            let url = pending.removeFirst()
            let job = Task.detached(priority: .utility) { FolderSizer.size(of: url) }
            running[url] = job
            Task { [weak self] in
                let size = await job.value
                guard let self else { return }
                let cancelled = job.isCancelled
                self.running[url] = nil
                self.finish(url, size: cancelled ? nil : size)
                self.pump()
            }
        }
    }

    private func finish(_ url: URL, size: Int64?) {
        inProgress.remove(url)
        if let size { sizes[url] = size }
        for c in waiters.removeValue(forKey: url) ?? [] { c.resume(returning: size ?? 0) }
    }
}
