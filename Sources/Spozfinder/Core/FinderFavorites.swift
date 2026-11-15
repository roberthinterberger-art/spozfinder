import Foundation

/// Liest die Favoriten der Finder-Seitenleiste (gleiche Reihenfolge, ausgeblendete werden übersprungen).
/// Quelle: ~/Library/Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.FavoriteItems.sfl*
enum FinderFavorites {
    struct Item: Hashable {
        let name: String
        let icon: String
        let url: URL
    }

    /// Beim Start einmal synchron gelesen (klein, wenige ms), damit die Seitenleiste
    /// nicht direkt nach dem ersten Zeichnen umgebaut wird.
    static let initial: [Item]? = load()

    /// Gespeicherte Kopie der Finder-Favoriten (Pfade). Nötig, weil macOS einer normal
    /// gestarteten App das Lesen der Finder-Datei verweigert (Datenschutz). Die Kopie wird per
    /// `Spozfinder --sync-favorites` aus dem Terminal erzeugt (das Terminal darf die Datei lesen).
    static let snapshotKey = "finderFavoritesSnapshot"

    /// Einstellung: Finder-Datei direkt lesen (nur sinnvoll mit Festplattenvollzugriff).
    /// Standard aus – jeder blockierte Versuch löst sonst die macOS-Meldung „Datenzugriff blockiert“ aus.
    static let liveReadKey = "readFinderFavoritesLive"

    /// Live lesen, wenn eingeschaltet und erlaubt (dann Kopie aktualisieren) – sonst gespeicherte Kopie.
    /// Schlägt das Live-Lesen fehl, wird die Einstellung wieder ausgeschaltet, damit macOS
    /// nicht bei jedem Aktivieren der App erneut warnt.
    static func load() -> [Item]? {
        if UserDefaults.standard.bool(forKey: liveReadKey) {
            if let live = loadLive() {
                saveSnapshot(live)
                return live
            }
            UserDefaults.standard.set(false, forKey: liveReadKey)
        }
        return loadSnapshot()
    }

    static func saveSnapshot(_ items: [Item]) {
        UserDefaults.standard.set(items.map(\.url.path), forKey: snapshotKey)
    }

    static func loadSnapshot() -> [Item]? {
        guard let paths = UserDefaults.standard.stringArray(forKey: snapshotKey) else { return nil }
        return paths.map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
            .map { item(for: $0) }
    }

    static func item(for url: URL) -> Item {
        let std = url.standardizedFileURL
        return Item(name: displayName(std), icon: icon(for: std), url: std)
    }

    /// Kommandozeile: `Spozfinder --sync-favorites` – liest die Finder-Favoriten und speichert sie.
    /// Gibt den Exit-Code zurück.
    static func syncFromCommandLine() -> Int32 {
        guard let live = loadLive() else {
            print("Fehler: Die Finder-Favoriten konnten nicht gelesen werden (keine Berechtigung?).")
            print("Bitte aus dem Terminal starten oder dem Terminal den Festplattenvollzugriff erlauben.")
            return 1
        }
        saveSnapshot(live)
        UserDefaults.standard.synchronize()
        print("\(live.count) Finder-Favoriten in Spozfinder übernommen:")
        for i in live { print("  • \(i.name)") }
        return 0
    }

    static func loadLive() -> [Item]? {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.apple.sharedfilelist")
        // Neueste Formatversion zuerst
        let candidates = ["sfl4", "sfl3", "sfl2"].map {
            dir.appendingPathComponent("com.apple.LSSharedFileList.FavoriteItems.\($0)")
        }
        guard let file = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }),
              let data = try? Data(contentsOf: file),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let objects = plist["$objects"] as? [Any],
              let top = plist["$top"] as? [String: Any], let rootRef = top["root"]
        else { return nil }

        let archive = KeyedArchive(objects: objects)
        guard let root = archive.decode(rootRef) as? [String: Any],
              let items = root["items"] as? [Any] else { return nil }

        var result: [Item] = []
        for case let entry as [String: Any] in items {
            let props = entry["CustomItemProperties"] as? [String: Any] ?? [:]
            if let hidden = props["com.apple.LSSharedFileList.ItemIsHidden"] as? NSNumber, hidden.boolValue { continue }
            guard let bookmark = entry["Bookmark"] as? Data else { continue }
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                                     relativeTo: nil, bookmarkDataIsStale: &stale),
                  FileManager.default.fileExists(atPath: url.path) else { continue }
            result.append(item(for: url))
        }
        return result
    }

    private static func displayName(_ url: URL) -> String {
        url.displayName.trimmingCharacters(in: .whitespaces)
    }

    private static func icon(for url: URL) -> String {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.standardizedFileURL
        func user(_ d: FileManager.SearchPathDirectory) -> URL? { fm.urls(for: d, in: .userDomainMask).first?.standardizedFileURL }
        switch url {
        case home: return "house"
        case URL(fileURLWithPath: "/Applications").standardizedFileURL: return "square.grid.3x3"
        case user(.desktopDirectory): return "menubar.dock.rectangle"
        case user(.downloadsDirectory): return "arrow.down.circle"
        case user(.documentDirectory): return "doc"
        case user(.picturesDirectory): return "photo"
        case user(.musicDirectory): return "music.note"
        case user(.moviesDirectory): return "film"
        default: return "folder"
        }
    }
}

/// Minimaler Decoder für NSKeyedArchiver-Plists (Dictionaries/Arrays/Werte).
private struct KeyedArchive {
    let objects: [Any]

    private func uid(_ o: Any) -> Int? {
        // CFKeyedArchiverUID hat keine öffentliche API; der Wert steht in der Beschreibung: "{value = 5}"
        let d = String(describing: o)
        guard d.contains("CFKeyedArchiverUID"), let r = d.range(of: "value = ") else { return nil }
        return Int(d[r.upperBound...].prefix { $0.isNumber })
    }

    func decode(_ o: Any, depth: Int = 0) -> Any {
        guard depth < 32 else { return o }
        var v = o
        if let i = uid(o), i < objects.count { v = objects[i] }
        if let s = v as? String, s == "$null" { return NSNull() }
        guard let dict = v as? [String: Any] else { return v }
        if let keys = dict["NS.keys"] as? [Any], let vals = dict["NS.objects"] as? [Any] {
            var r: [String: Any] = [:]
            for (k, val) in zip(keys, vals) { r[String(describing: decode(k, depth: depth + 1))] = decode(val, depth: depth + 1) }
            return r
        }
        if let vals = dict["NS.objects"] as? [Any] { return vals.map { decode($0, depth: depth + 1) } }
        var r: [String: Any] = [:]
        for (k, val) in dict where k != "$class" { r[k] = decode(val, depth: depth + 1) }
        return r
    }
}
