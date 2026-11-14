import Foundation
import UniformTypeIdentifiers

/// Knoten im Speicherbaum.
final class DUNode: Identifiable, @unchecked Sendable {
    var id: ObjectIdentifier { ObjectIdentifier(self) }
    let url: URL
    let name: String
    let isDirectory: Bool
    let isPackage: Bool
    var size: Int64 = 0
    var fileCount: Int = 0
    var children: [DUNode] = []
    weak var parent: DUNode?

    init(url: URL, name: String, isDirectory: Bool, isPackage: Bool) {
        self.url = url
        self.name = name
        self.isDirectory = isDirectory
        self.isPackage = isPackage
    }

    var ancestors: [DUNode] {
        var list: [DUNode] = []
        var n: DUNode? = self
        while let cur = n { list.insert(cur, at: 0); n = cur.parent }
        return list
    }

    /// Entfernt diesen Knoten und zieht seine Größe bei allen Vorfahren ab.
    func removeFromParent() {
        guard let p = parent else { return }
        p.children.removeAll { $0 === self }
        var n: DUNode? = p
        while let cur = n {
            cur.size -= size
            cur.fileCount -= fileCount
            n = cur.parent
        }
        parent = nil
    }
}

/// Thread-sicherer Zähler für den Fortschritt.
final class ScanCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return _value }
    func add(_ n: Int) { lock.lock(); _value += n; lock.unlock() }
}

enum DiskUsageScanner {
    private static let keys: [URLResourceKey] = [
        .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileSizeKey, .volumeIdentifierKey,
    ]

    /// Scannt synchron (in Hintergrund-Task aufrufen). Prüft `Task.isCancelled`.
    static func scan(_ root: URL, counter: ScanCounter) -> DUNode? {
        let rootVolume = (try? root.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
        let node = DUNode(url: root, name: root.displayName, isDirectory: true, isPackage: root.isPackageURL)
        var pending = 0
        build(node, rootVolume: rootVolume, counter: counter, pending: &pending)
        counter.add(pending)
        return Task.isCancelled ? nil : node
    }

    private static func build(_ node: DUNode, rootVolume: NSObject?, counter: ScanCounter, pending: inout Int) {
        if Task.isCancelled { return }
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: node.url, includingPropertiesForKeys: keys, options: []) else { return }
        let keySet = Set(keys)
        var children: [DUNode] = []
        children.reserveCapacity(urls.count)
        for u in urls {
            let v = try? u.resourceValues(forKeys: keySet)
            let isLink = v?.isSymbolicLink ?? false
            let isDir = (v?.isDirectory ?? false) && !isLink
            let child = DUNode(url: u, name: u.lastPathComponent, isDirectory: isDir, isPackage: v?.isPackage ?? false)
            child.parent = node
            if isDir {
                // Keine anderen Volumes (z. B. /Volumes) mitzählen
                if let rv = rootVolume, let cv = v?.volumeIdentifier as? NSObject, !rv.isEqual(cv) { continue }
                build(child, rootVolume: rootVolume, counter: counter, pending: &pending)
                if Task.isCancelled { return }
            } else {
                child.size = Int64(v?.totalFileAllocatedSize ?? v?.fileSize ?? 0)
                child.fileCount = 1
                pending += 1
                if pending >= 500 { counter.add(pending); pending = 0 }
            }
            node.size += child.size
            node.fileCount += child.fileCount
            children.append(child)
        }
        children.sort { $0.size > $1.size }
        node.children = children
    }
}

/// Anzeige-Eintrag (echter Knoten oder zusammengefasste „Sonstige“).
struct DUDisplay: Identifiable {
    let id: String
    let node: DUNode?
    let name: String
    let size: Int64
    let otherCount: Int

    var isOther: Bool { node == nil }

    /// Kinder ≥ 0,5 % einzeln, Rest als „Sonstige“.
    static func children(of node: DUNode, limit: Int = 300) -> [DUDisplay] {
        let threshold = max(Int64(Double(node.size) * 0.005), 1)
        var shown: [DUDisplay] = []
        var otherSize: Int64 = 0
        var otherCount = 0
        for c in node.children {
            if c.size >= threshold && shown.count < limit {
                shown.append(DUDisplay(id: c.url.path, node: c, name: c.name, size: c.size, otherCount: 0))
            } else {
                otherSize += c.size
                otherCount += 1
            }
        }
        if otherCount > 0 && otherSize > 0 {
            shown.append(DUDisplay(id: node.url.path + "/<sonstige>", node: nil,
                                   name: "Sonstige (\(otherCount))", size: otherSize, otherCount: otherCount))
        }
        return shown
    }
}

/// Squarified-Treemap-Layout (Bruls, Huizing, van Wijk).
enum Treemap {
    static func squarify(_ values: [Double], in rect: CGRect) -> [CGRect] {
        var result = [CGRect](repeating: .zero, count: values.count)
        let total = values.reduce(0, +)
        guard total > 0, rect.width > 0, rect.height > 0 else { return result }
        let scale = Double(rect.width * rect.height) / total
        let areas = values.map { $0 * scale }
        var remaining = rect
        var i = 0
        while i < areas.count {
            let side = Double(min(remaining.width, remaining.height))
            guard side > 0 else { break }
            var row = [areas[i]]
            var j = i + 1
            while j < areas.count {
                let candidate = row + [areas[j]]
                if worst(candidate, side) <= worst(row, side) { row = candidate; j += 1 } else { break }
            }
            let rowSum = row.reduce(0, +)
            if remaining.width >= remaining.height {
                let w = CGFloat(rowSum / Double(remaining.height))
                var y = remaining.minY
                for (k, a) in row.enumerated() {
                    let h = CGFloat(a) / w
                    result[i + k] = CGRect(x: remaining.minX, y: y, width: w, height: h)
                    y += h
                }
                remaining = CGRect(x: remaining.minX + w, y: remaining.minY,
                                   width: max(remaining.width - w, 0), height: remaining.height)
            } else {
                let h = CGFloat(rowSum / Double(remaining.width))
                var x = remaining.minX
                for (k, a) in row.enumerated() {
                    let w = CGFloat(a) / h
                    result[i + k] = CGRect(x: x, y: remaining.minY, width: w, height: h)
                    x += w
                }
                remaining = CGRect(x: remaining.minX, y: remaining.minY + h,
                                   width: remaining.width, height: max(remaining.height - h, 0))
            }
            i = j
        }
        return result
    }

    private static func worst(_ row: [Double], _ side: Double) -> Double {
        let s = row.reduce(0, +)
        guard let mx = row.max(), let mn = row.min(), s > 0, mn > 0 else { return .infinity }
        let s2 = s * s, w2 = side * side
        return max(w2 * mx / s2, s2 / (w2 * mn))
    }
}

/// Farbkategorien nach Dateityp
enum DUCategory {
    case folder, image, video, audio, archive, code, document, app, other

    static func of(_ d: DUDisplay) -> DUCategory {
        guard let n = d.node else { return .other }
        if n.isPackage && n.url.pathExtension == "app" { return .app }
        if n.isDirectory { return .folder }
        let ext = n.url.pathExtension.lowercased()
        guard let t = UTType(filenameExtension: ext) else { return .other }
        if t.conforms(to: .image) { return .image }
        if t.conforms(to: .movie) || t.conforms(to: .video) { return .video }
        if t.conforms(to: .audio) { return .audio }
        if t.conforms(to: .archive) || ["zip", "dmg", "iso", "rar", "7z", "gz", "xz", "pkg"].contains(ext) { return .archive }
        if t.conforms(to: .sourceCode) || t.conforms(to: .json) || t.conforms(to: .xml) { return .code }
        if t.conforms(to: .text) || t.conforms(to: .pdf) || t.conforms(to: .presentation) || t.conforms(to: .spreadsheet) { return .document }
        return .other
    }

    var hue: Double {
        switch self {
        case .folder: 0.58; case .image: 0.33; case .video: 0.78; case .audio: 0.92
        case .archive: 0.08; case .code: 0.5; case .document: 0.15; case .app: 0.02; case .other: 0.0
        }
    }
    var saturation: Double { self == .other ? 0 : 0.55 }
    var label: String {
        switch self {
        case .folder: "Ordner"; case .image: "Bilder"; case .video: "Videos"; case .audio: "Audio"
        case .archive: "Archive"; case .code: "Code"; case .document: "Dokumente"; case .app: "Programme"; case .other: "Sonstiges"
        }
    }
}
