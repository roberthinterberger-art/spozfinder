import Foundation

/// Lesezeichen + zuletzt besuchte Ordner (in UserDefaults gespeichert)
@MainActor @Observable
final class BookmarkStore {
    private(set) var bookmarks: [URL] = []
    private(set) var recents: [URL] = []

    init() {
        let d = UserDefaults.standard
        bookmarks = (d.stringArray(forKey: "bookmarks") ?? []).map { URL(fileURLWithPath: $0) }
        recents = (d.stringArray(forKey: "recents") ?? []).map { URL(fileURLWithPath: $0) }
    }

    func add(_ url: URL) {
        guard !bookmarks.contains(url) else { return }
        bookmarks.append(url)
        save()
    }
    func remove(_ url: URL) { bookmarks.removeAll { $0 == url }; save() }
    func move(from: IndexSet, to: Int) { bookmarks.move(fromOffsets: from, toOffset: to); save() }

    func noteVisit(_ url: URL) {
        recents.removeAll { $0 == url }
        recents.insert(url, at: 0)
        if recents.count > 12 { recents.removeLast(recents.count - 12) }
        UserDefaults.standard.set(recents.map(\.path), forKey: "recents")
    }

    private func save() {
        UserDefaults.standard.set(bookmarks.map(\.path), forKey: "bookmarks")
    }
}
