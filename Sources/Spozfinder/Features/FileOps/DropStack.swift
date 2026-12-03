import Foundation

/// Ablage zum Sammeln von Dateien (bleibt über Neustarts erhalten).
@MainActor @Observable
final class DropStack {
    static let shared = DropStack()
    private static let key = "dropStack"

    var items: [URL] = [] { didSet { save() } }

    init() {
        items = (UserDefaults.standard.stringArray(forKey: Self.key) ?? [])
            .map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func add(_ urls: [URL]) {
        prune()
        for u in urls.filter(\.isFileURL).map(\.standardizedFileURL) where !items.contains(u) { items.append(u) }
    }
    func remove(_ url: URL) { items.removeAll { $0 == url } }
    func clear() { items.removeAll() }

    /// Nicht mehr existierende Dateien entfernen
    func prune() {
        let existing = items.filter { FileManager.default.fileExists(atPath: $0.path) }
        if existing.count != items.count { items = existing }
    }

    private func save() { UserDefaults.standard.set(items.map(\.path), forKey: Self.key) }
}
