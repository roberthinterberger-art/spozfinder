import SwiftUI

enum PaneSide { case left, right }

enum ViewMode: String, CaseIterable, Identifiable {
    case list, icons, columns
    var id: String { rawValue }
    var title: String {
        switch self { case .list: "Liste"; case .icons: "Symbole"; case .columns: "Spalten" }
    }
    var icon: String {
        switch self { case .list: "list.bullet"; case .icons: "square.grid.2x2"; case .columns: "rectangle.split.3x1" }
    }
}

enum BottomPanel: String, CaseIterable, Identifiable {
    case terminal, dropStack, operations
    var id: String { rawValue }
    var title: String {
        switch self { case .terminal: "Terminal"; case .dropStack: "Drop Stack"; case .operations: "Vorgänge" }
    }
    var icon: String {
        switch self { case .terminal: "terminal"; case .dropStack: "tray.full"; case .operations: "arrow.triangle.2.circlepath" }
    }
}

/// Einfache Texteingabe (Neuer Ordner, Umbenennen, Gehe zu …)
struct PromptRequest {
    var title: String
    var message: String = ""
    var initial: String = ""
    var confirmTitle: String = "OK"
    var onCommit: (String) -> Void
}

/// Modale Fenster. Jedes Feature-Modul liefert die passende View.
enum ActiveSheet: Identifiable {
    case prompt(PromptRequest)
    case batchRename([URL])
    case search(URL)
    case duplicates(URL)
    case diskUsage(URL)
    case compare(URL, URL)
    case textEditor(URL)
    case bridgeUpload(BridgeUpload)
    case update

    var id: String {
        switch self {
        case .prompt(let r): "prompt-\(r.title)"
        case .batchRename(let u): "rename-\(u.count)"
        case .search(let u): "search-\(u.path)"
        case .duplicates(let u): "dup-\(u.path)"
        case .diskUsage(let u): "disk-\(u.path)"
        case .compare(let a, let b): "cmp-\(a.path)-\(b.path)"
        case .textEditor(let u): "edit-\(u.path)"
        case .bridgeUpload(let r): "upload-\(r.id)"
        case .update: "update"
        }
    }
}

/// Eintrag in der Befehlspalette (⌘K)
struct PaletteCommand: Identifiable {
    let id: String
    let title: String
    let icon: String
    var shortcut: String? = nil
    let action: () -> Void
}
