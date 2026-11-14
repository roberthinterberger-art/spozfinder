import AppKit

enum Fmt {
    static let bytes: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }()
    static let date: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()
    static func size(_ v: Int64) -> String { bytes.string(fromByteCount: v) }
    static func date(_ d: Date) -> String { date.string(from: d) }
}

extension URL {
    static var desktopFolder: URL { FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0] }
    static var downloadsFolder: URL { FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0] }
    static var documentsFolder: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    var displayName: String {
        path == "/" ? (FileManager.default.displayName(atPath: "/")) : FileManager.default.displayName(atPath: path)
    }
    var isDirectoryURL: Bool {
        (try? resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
    }
    var isPackageURL: Bool {
        (try? resourceValues(forKeys: [.isPackageKey]))?.isPackage ?? false
    }
    /// Ordner, in den man hinein navigieren kann (keine Pakete wie .app)
    var isBrowsableFolder: Bool { isDirectoryURL && !isPackageURL }
}

/// Cache für Datei-Icons (NSWorkspace ist langsam)
@MainActor
final class IconCache {
    static let shared = IconCache()
    private let cache = NSCache<NSString, NSImage>()
    func icon(for url: URL) -> NSImage {
        let key = url.path as NSString
        if let img = cache.object(forKey: key) { return img }
        let img = NSWorkspace.shared.icon(forFile: url.path)
        cache.setObject(img, forKey: key)
        return img
    }
    func invalidate(_ url: URL) { cache.removeObject(forKey: url.path as NSString) }
}

/// Finder-Tag-Farben
enum FinderTag: String, CaseIterable, Identifiable {
    case rot = "Rot", orange = "Orange", gelb = "Gelb", gruen = "Grün", blau = "Blau", lila = "Lila", grau = "Grau"
    var id: String { rawValue }
    var color: NSColor {
        switch self {
        case .rot: .systemRed; case .orange: .systemOrange; case .gelb: .systemYellow
        case .gruen: .systemGreen; case .blau: .systemBlue; case .lila: .systemPurple; case .grau: .systemGray
        }
    }
    /// Englische Tag-Namen, falls das System auf Englisch läuft
    static func color(forTagName name: String) -> NSColor? {
        let map: [String: FinderTag] = ["red": .rot, "orange": .orange, "yellow": .gelb, "green": .gruen,
                                        "blue": .blau, "purple": .lila, "gray": .grau, "grey": .grau]
        if let t = FinderTag(rawValue: name) { return t.color }
        return map[name.lowercased()]?.color
    }
}
