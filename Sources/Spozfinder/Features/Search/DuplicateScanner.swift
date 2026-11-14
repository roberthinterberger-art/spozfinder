import Foundation
import CryptoKit

struct DuplicateFile: Identifiable, Hashable, Sendable {
    let url: URL
    let size: Int64
    let modified: Date
    var id: URL { url }
}

struct DuplicateGroup: Identifiable, Sendable {
    let id: String          // SHA-256
    let size: Int64
    var files: [DuplicateFile]
    var wasted: Int64 { size * Int64(max(0, files.count - 1)) }
}

struct DuplicateProgress: Sendable {
    var phase: String
    var done: Int
    var total: Int          // 0 = unbekannt
    var fraction: Double? { total > 0 ? Double(done) / Double(total) : nil }
}

struct DuplicateScanOptions: Sendable {
    var minSize: Int64 = 1024
    var includeHidden = false
    var skipPackages = true
}

enum DuplicateScanner {
    static let prefixLength = 64 * 1024

    static func scan(root: URL, options: DuplicateScanOptions,
                     progress: @escaping @MainActor (DuplicateProgress) -> Void) async -> [DuplicateGroup] {
        var lastReport = Date.distantPast
        func report(_ p: DuplicateProgress, force: Bool = false) async {
            guard force || Date().timeIntervalSince(lastReport) > 0.1 else { return }
            lastReport = Date()
            await MainActor.run { progress(p) }
        }

        // Stufe 1: nach Größe gruppieren
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        var opts: FileManager.DirectoryEnumerationOptions = []
        if !options.includeHidden { opts.insert(.skipsHiddenFiles) }
        if options.skipPackages { opts.insert(.skipsPackageDescendants) }
        guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: opts,
                                                      errorHandler: { _, _ in true }) else { return [] }
        var bySize: [Int64: [DuplicateFile]] = [:]
        var count = 0
        while let url = en.nextObject() as? URL {
            if Task.isCancelled { return [] }
            guard let v = try? url.resourceValues(forKeys: Set(keys)),
                  v.isRegularFile == true, v.isSymbolicLink != true else { continue }
            let size = Int64(v.fileSize ?? 0)
            guard size > 0, size >= options.minSize else { continue }
            bySize[size, default: []].append(DuplicateFile(url: url, size: size, modified: v.contentModificationDate ?? .distantPast))
            count += 1
            await report(DuplicateProgress(phase: "Dateien sammeln", done: count, total: 0))
        }
        let sizeGroups = bySize.values.filter { $0.count > 1 }

        // Stufe 2: Hash der ersten 64 KB
        let stage2Total = sizeGroups.reduce(0) { $0 + $1.count }
        var done = 0
        var byPrefix: [String: [DuplicateFile]] = [:]
        for group in sizeGroups {
            for f in group {
                if Task.isCancelled { return [] }
                done += 1
                await report(DuplicateProgress(phase: "Schnell-Vergleich", done: done, total: stage2Total))
                guard let h = hash(f.url, limit: prefixLength) else { continue }
                byPrefix["\(f.size)-\(h)", default: []].append(f)
            }
        }
        let prefixGroups = byPrefix.values.filter { $0.count > 1 }

        // Stufe 3: voller SHA-256
        let stage3Total = prefixGroups.reduce(0) { $0 + $1.count }
        done = 0
        var byFull: [String: [DuplicateFile]] = [:]
        for group in prefixGroups {
            for f in group {
                if Task.isCancelled { return [] }
                done += 1
                await report(DuplicateProgress(phase: "Vollständiger Vergleich (SHA-256)", done: done, total: stage3Total))
                guard let h = hash(f.url, limit: nil) else { continue }
                byFull[h, default: []].append(f)
            }
        }
        await report(DuplicateProgress(phase: "Fertig", done: stage3Total, total: stage3Total), force: true)

        return byFull.compactMap { key, files -> DuplicateGroup? in
            guard files.count > 1, let first = files.first else { return nil }
            return DuplicateGroup(id: key, size: first.size, files: files.sorted { $0.url.path < $1.url.path })
        }
        .sorted { $0.wasted > $1.wasted }
    }

    /// SHA-256 der Datei (gestreamt). `limit` = nur die ersten n Bytes.
    static func hash(_ url: URL, limit: Int?) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        var remaining = limit ?? Int.max
        let chunk = 1 << 20
        while remaining > 0 {
            if Task.isCancelled { return nil }
            let n = min(chunk, remaining)
            guard let data = try? handle.read(upToCount: n), !data.isEmpty else { break }
            hasher.update(data: data)
            remaining -= data.count
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
