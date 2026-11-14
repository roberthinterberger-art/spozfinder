import Foundation
import UniformTypeIdentifiers

enum SearchMode: String, CaseIterable, Identifiable, Sendable {
    case name, content, spotlight
    var id: String { rawValue }
    var title: String {
        switch self { case .name: "Name"; case .content: "Inhalt"; case .spotlight: "Spotlight" }
    }
}

enum NameMatch: String, CaseIterable, Identifiable, Sendable {
    case contains, wildcard, regex
    var id: String { rawValue }
    var title: String {
        switch self { case .contains: "enthält"; case .wildcard: "Platzhalter (* ?)"; case .regex: "Regex" }
    }
}

enum KindFilter: String, CaseIterable, Identifiable, Sendable {
    case all, folders, files, images, videos, audio, documents, code, archives
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: "Alle Arten"; case .folders: "Ordner"; case .files: "Dateien"; case .images: "Bilder"
        case .videos: "Videos"; case .audio: "Audio"; case .documents: "Dokumente"; case .code: "Code"; case .archives: "Archive"
        }
    }

    func matches(isDirectory: Bool, type: UTType?) -> Bool {
        switch self {
        case .all: return true
        case .folders: return isDirectory
        case .files: return !isDirectory
        default: break
        }
        guard !isDirectory, let type else { return false }
        let targets: [UTType]
        switch self {
        case .images: targets = [.image]
        case .videos: targets = [.movie, .video, .audiovisualContent]
        case .audio: targets = [.audio]
        case .documents: targets = [.pdf, .text, .rtf, .presentation, .spreadsheet, .compositeContent,
                                    UTType("org.openxmlformats.wordprocessingml.document") ?? .data,
                                    UTType("com.microsoft.word.doc") ?? .data]
        case .code: targets = [.sourceCode, .script, .json, .xml, .html, .yaml, .propertyList, .shellScript]
        case .archives: targets = [.archive, .zip, .gzip, .bz2, UTType("org.tukaani.xz-archive") ?? .archive,
                                   UTType("org.7-zip.7-zip-archive") ?? .archive, .diskImage]
        default: targets = []
        }
        // Code-Dateien sind meist auch "text" – bei Dokumenten Code ausschließen
        if self == .documents, type.conforms(to: .sourceCode) { return false }
        return targets.contains { type.conforms(to: $0) }
    }
}

enum DateFilter: String, CaseIterable, Identifiable, Sendable {
    case any, today, week, month, year
    var id: String { rawValue }
    var title: String {
        switch self { case .any: "Beliebig"; case .today: "Heute"; case .week: "7 Tage"; case .month: "30 Tage"; case .year: "1 Jahr" }
    }
    var earliest: Date? {
        let cal = Calendar.current
        switch self {
        case .any: return nil
        case .today: return cal.startOfDay(for: Date())
        case .week: return Date().addingTimeInterval(-7 * 86_400)
        case .month: return Date().addingTimeInterval(-30 * 86_400)
        case .year: return Date().addingTimeInterval(-365 * 86_400)
        }
    }
}

struct SearchOptions: Sendable {
    var mode: SearchMode = .name
    var nameMatch: NameMatch = .contains
    var query = ""
    var caseSensitive = false
    var kind: KindFilter = .all
    var minSizeMB: Double?
    var maxSizeMB: Double?
    var date: DateFilter = .any
    var includeHidden = false
    var searchPackages = false
    var maxDepth = 0          // 0 = unbegrenzt
    var contentMaxMB: Double = 20
    var resultLimit = 20_000

    func passesFilters(isDirectory: Bool, type: UTType?, size: Int64, modified: Date?) -> Bool {
        guard kind.matches(isDirectory: isDirectory, type: type) else { return false }
        if !isDirectory {
            if let min = minSizeMB, Double(size) < min * 1_048_576 { return false }
            if let max = maxSizeMB, Double(size) > max * 1_048_576 { return false }
        } else if minSizeMB != nil {
            return false
        }
        if let earliest = date.earliest {
            guard let modified, modified >= earliest else { return false }
        }
        return true
    }
}

struct SearchResult: Identifiable, Hashable, Sendable {
    let url: URL
    var id: URL { url }
    let name: String
    let folder: String
    let size: Int64
    let modified: Date
    let isDirectory: Bool
    var snippet: String?

    var sizeKey: Int64 { isDirectory ? -1 : size }
}

/// Text-Matcher für Namen und Inhalte.
struct TextMatcher: Sendable {
    private let regex: NSRegularExpression?
    private let needle: String
    private let caseSensitive: Bool
    let isValid: Bool

    init(query: String, match: NameMatch, caseSensitive: Bool, anchored: Bool) {
        self.needle = query
        self.caseSensitive = caseSensitive
        let opts: NSRegularExpression.Options = caseSensitive ? [] : [.caseInsensitive]
        switch match {
        case .contains:
            regex = nil
            isValid = true
        case .wildcard:
            var pattern = ""
            for ch in query {
                switch ch {
                case "*": pattern += ".*"
                case "?": pattern += "."
                default: pattern += NSRegularExpression.escapedPattern(for: String(ch))
                }
            }
            // Ohne Platzhalter wie "enthält" behandeln, sonst Namen vollständig matchen
            if anchored && (query.contains("*") || query.contains("?")) { pattern = "^" + pattern + "$" }
            regex = try? NSRegularExpression(pattern: pattern, options: opts)
            isValid = regex != nil
        case .regex:
            regex = try? NSRegularExpression(pattern: query, options: opts)
            isValid = regex != nil
        }
    }

    /// Bereich des ersten Treffers in `s`.
    func firstMatch(in s: String) -> Range<String.Index>? {
        if let regex {
            let ns = s as NSString
            guard let m = regex.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
            return Range(m.range, in: s)
        }
        return s.range(of: needle, options: caseSensitive ? [] : [.caseInsensitive, .diacriticInsensitive])
    }

    func matches(_ s: String) -> Bool { firstMatch(in: s) != nil }
}

enum SearchEngine {
    static let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey,
                                         .contentTypeKey, .isRegularFileKey]

    /// Dateisystem-Suche (Name/Inhalt). Liefert Ergebnisse in Batches.
    static func run(root: URL, options: SearchOptions,
                    onBatch: @escaping @MainActor ([SearchResult]) -> Void,
                    onProgress: @escaping @MainActor (Int) -> Void) async {
        let matcher = TextMatcher(query: options.query, match: options.nameMatch,
                                  caseSensitive: options.caseSensitive, anchored: options.mode == .name)
        guard matcher.isValid else { return }
        var enumOpts: FileManager.DirectoryEnumerationOptions = []
        if !options.includeHidden { enumOpts.insert(.skipsHiddenFiles) }
        if !options.searchPackages { enumOpts.insert(.skipsPackageDescendants) }
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                              options: enumOpts, errorHandler: { _, _ in true }) else { return }
        let rootPath = root.standardizedFileURL.path
        var buffer: [SearchResult] = []
        var lastFlush = Date()
        var scanned = 0
        var found = 0

        func flush() async {
            let batch = buffer
            buffer.removeAll(keepingCapacity: true)
            let count = scanned
            await MainActor.run {
                if !batch.isEmpty { onBatch(batch) }
                onProgress(count)
            }
            lastFlush = Date()
        }

        while let url = enumerator.nextObject() as? URL {
            if Task.isCancelled { break }
            scanned += 1
            if options.maxDepth > 0, enumerator.level >= options.maxDepth { enumerator.skipDescendants() }
            let v = try? url.resourceValues(forKeys: Set(keys))
            let isDir = (v?.isDirectory ?? false) && !(v?.isPackage ?? false)
            let size = Int64(v?.fileSize ?? 0)
            let modified = v?.contentModificationDate
            let name = url.lastPathComponent

            var snippet: String?
            switch options.mode {
            case .name, .spotlight:
                guard matcher.matches(name) else { continue }
            case .content:
                guard !isDir, v?.isRegularFile ?? false, Double(size) <= options.contentMaxMB * 1_048_576, size > 0 else { continue }
                guard let s = contentSnippet(url: url, matcher: matcher) else { continue }
                snippet = s
            }
            guard options.passesFilters(isDirectory: isDir, type: v?.contentType, size: size, modified: modified) else { continue }

            buffer.append(makeResult(url: url, rootPath: rootPath, isDir: isDir, size: size, modified: modified, snippet: snippet))
            found += 1
            if found >= options.resultLimit { break }
            if buffer.count >= 300 || Date().timeIntervalSince(lastFlush) > 0.25 { await flush() }
        }
        await flush()
    }

    static func makeResult(url: URL, rootPath: String, isDir: Bool, size: Int64, modified: Date?, snippet: String?) -> SearchResult {
        let parent = url.deletingLastPathComponent().standardizedFileURL.path
        var folder = parent
        if parent == rootPath { folder = "." }
        else if parent.hasPrefix(rootPath + "/") { folder = String(parent.dropFirst(rootPath.count + 1)) }
        else if rootPath == "/" { folder = parent }
        return SearchResult(url: url, name: url.lastPathComponent, folder: folder, size: size,
                            modified: modified ?? .distantPast, isDirectory: isDir, snippet: snippet)
    }

    /// Liest eine Textdatei und liefert die Trefferzeile (oder nil). Binärdateien werden übersprungen.
    static func contentSnippet(url: URL, matcher: TextMatcher) -> String? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        let head = data.prefix(8192)
        if head.contains(0) { return nil }
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { return nil }
        guard let r = matcher.firstMatch(in: text) else { return nil }
        let lineStart = text[..<r.lowerBound].lastIndex(of: "\n").map { text.index(after: $0) } ?? text.startIndex
        let lineEnd = text[r.upperBound...].firstIndex(of: "\n") ?? text.endIndex
        let lineNo = text[..<r.lowerBound].reduce(into: 1) { if $1 == "\n" { $0 += 1 } }
        var line = String(text[lineStart..<lineEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
        if line.count > 160 {
            // Ausschnitt um den Treffer
            let offset = text.distance(from: lineStart, to: r.lowerBound)
            let from = max(0, offset - 60)
            line = "…" + String(line.dropFirst(from).prefix(150)) + "…"
        }
        return "\(lineNo): \(line)"
    }
}

/// Spotlight-Suche über NSMetadataQuery (läuft auf dem Main-Thread).
@MainActor
final class SpotlightSearch: NSObject {
    private var query: NSMetadataQuery?
    private var observers: [NSObjectProtocol] = []
    private var completion: (([SearchResult]) -> Void)?
    private var options = SearchOptions()
    private var rootPath = "/"

    func start(root: URL, options: SearchOptions, completion: @escaping ([SearchResult]) -> Void) {
        stop()
        self.options = options
        self.completion = completion
        self.rootPath = root.standardizedFileURL.path
        let q = NSMetadataQuery()
        let term = options.query
        let namePred = NSPredicate(format: "%K LIKE[cd] %@", NSMetadataItemFSNameKey, "*\(term)*")
        if options.mode == .spotlight {
            let contentPred = NSPredicate(format: "%K CONTAINS[cd] %@", "kMDItemTextContent", term)
            q.predicate = NSCompoundPredicate(orPredicateWithSubpredicates: [namePred, contentPred])
        } else {
            q.predicate = namePred
        }
        q.searchScopes = [root]
        observers.append(NotificationCenter.default.addObserver(
            forName: .NSMetadataQueryDidFinishGathering, object: q, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.finish() }
            })
        query = q
        if !q.start() { finish() }
    }

    private func finish() {
        guard let q = query else { return }
        q.disableUpdates()
        var results: [SearchResult] = []
        for i in 0..<q.resultCount {
            guard let item = q.result(at: i) as? NSMetadataItem,
                  let path = item.value(forAttribute: NSMetadataItemPathKey) as? String else { continue }
            let url = URL(fileURLWithPath: path)
            if !options.includeHidden, url.pathComponents.contains(where: { $0.hasPrefix(".") }) { continue }
            let v = try? url.resourceValues(forKeys: Set(SearchEngine.keys))
            let isDir = (v?.isDirectory ?? false) && !(v?.isPackage ?? false)
            let size = Int64(v?.fileSize ?? 0)
            guard options.passesFilters(isDirectory: isDir, type: v?.contentType, size: size,
                                        modified: v?.contentModificationDate) else { continue }
            results.append(SearchEngine.makeResult(url: url, rootPath: rootPath, isDir: isDir, size: size,
                                                   modified: v?.contentModificationDate, snippet: nil))
            if results.count >= options.resultLimit { break }
        }
        let c = completion
        stop()
        c?(results)
    }

    func stop() {
        query?.stop()
        query = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        completion = nil
    }
}
