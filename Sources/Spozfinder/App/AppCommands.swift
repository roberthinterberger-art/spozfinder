import SwiftUI

/// Menüleiste mit Tastenkürzeln. Alle Aktionen laufen über AppState.
struct AppCommands: Commands {
    let app: AppState
    @Environment(\.openWindow) private var openWindow

    private func openHelp(_ topic: String) {
        UserDefaults.standard.set(topic, forKey: "helpTopic")
        openWindow(id: "help")
    }

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("Über Spozfinder") { openWindow(id: "about") }
            Button("Nach Updates suchen …") { app.checkForUpdates() }
        }

        CommandGroup(replacing: .help) {
            Button("Spozfinder-Hilfe") { openHelp("start") }
                .keyboardShortcut("?", modifiers: .command)
            Button("Tastenkürzel") { openHelp("shortcuts") }
            Divider()
            Button("Tipps & Probleme") { openHelp("troubleshooting") }
            Button("Über Spozfinder") { openWindow(id: "about") }
        }

        CommandGroup(after: .newItem) {
            Button("Neuer Tab") { app.activePane.newTab() }
                .keyboardShortcut("t")
            Button("Tab schließen") { app.activePane.closeTab(app.activePane.activeTabID) }
                .keyboardShortcut("w", modifiers: [.command, .option])
            Divider()
            Button("Neuer Ordner …") { sheetAction { app.newFolder() } }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("Neue Datei …") { sheetAction { app.newFile() } }
                .keyboardShortcut("n", modifiers: [.command, .option])
            Divider()
            Button("Umbenennen …") { fileAction { app.renameSelection() } }
                .keyboardShortcut(.return, modifiers: [.command, .shift])
            Button("Duplizieren") { fileAction { app.duplicateSelection() } }
                .keyboardShortcut("d")
            Button("Komprimieren") { app.compressSelection() }
            Button("In den Papierkorb legen") { fileAction(text: #selector(NSResponder.deleteToBeginningOfLine(_:))) { app.trashSelection() } }
                .keyboardShortcut(.delete, modifiers: .command)
            Divider()
            Button("In anderes Fenster kopieren") { fileAction { app.copyToOtherPane() } }
                .keyboardShortcut(KeyEquivalent(Character(UnicodeScalar(0xF708)!)), modifiers: [])
            Button("In anderes Fenster bewegen") { fileAction { app.moveToOtherPane() } }
                .keyboardShortcut(KeyEquivalent(Character(UnicodeScalar(0xF709)!)), modifiers: [])
        }

        CommandMenu("Gehe zu") {
            Button("Zurück") { fileAction { app.activeTab.goBack() } }
                .keyboardShortcut("[")
            Button("Vorwärts") { fileAction { app.activeTab.goForward() } }
                .keyboardShortcut("]")
            Button("Übergeordneter Ordner") { fileAction(text: #selector(NSResponder.moveToBeginningOfDocument(_:))) { app.activeTab.goUp() } }
                .keyboardShortcut(.upArrow, modifiers: .command)
            Button("Öffnen") { fileAction(text: #selector(NSResponder.moveToEndOfDocument(_:))) { app.openSelection() } }
                .keyboardShortcut(.downArrow, modifiers: .command)
            Divider()
            Button("Benutzerordner") { app.navigate(to: FileManager.default.homeDirectoryForCurrentUser) }
                .keyboardShortcut("h", modifiers: [.command, .shift])
            Button("Schreibtisch") { app.navigate(to: .desktopFolder) }
                .keyboardShortcut("d", modifiers: [.command, .shift])
            Button("Downloads") { app.navigate(to: .downloadsFolder) }
                .keyboardShortcut("l", modifiers: [.command, .option])
            Button("Programme") { app.navigate(to: URL(fileURLWithPath: "/Applications")) }
                .keyboardShortcut("a", modifiers: [.command, .shift])
            Divider()
            Button("Gehe zu Ordner …") { sheetAction { app.goToFolderPrompt() } }
                .keyboardShortcut("g", modifiers: [.command, .shift])
            Button("Befehlspalette …") { sheetAction { app.showCommandPalette.toggle() } }
                .keyboardShortcut("k")
        }

        CommandMenu("Werkzeuge") {
            Button("Suchen …") { sheetAction { app.sheet = .search(app.activeDirectory) } }
                .keyboardShortcut("f")
            Button("Stapel-Umbenennen …") { sheetAction { app.sheet = .batchRename(app.selectedURLs) } }
                .keyboardShortcut("r", modifiers: [.command, .option])
            Button("Speicherplatz-Analyse …") { sheetAction { app.sheet = .diskUsage(app.activeDirectory) } }
                .keyboardShortcut("u", modifiers: [.command, .option])
            Button("Duplikate finden …") { sheetAction { app.sheet = .duplicates(app.activeDirectory) } }
            Button("Ordner/Dateien vergleichen …") { sheetAction { app.compare() } }
                .keyboardShortcut("c", modifiers: [.command, .option, .shift])
            Divider()
            Button("Terminal ein/aus") { app.toggleBottom(.terminal) }
                .keyboardShortcut("j", modifiers: [.command])
            Button("Drop Stack ein/aus") { app.toggleBottom(.dropStack) }
                .keyboardShortcut("s", modifiers: [.command, .option])
            Button("Vorgänge ein/aus") { app.toggleBottom(.operations) }
            Divider()
            Button("Quick Look") { fileAction { app.quickLook() } }
                .keyboardShortcut("y")
        }

        CommandGroup(after: .toolbar) {
            Button("Als Liste") { app.activeTab.viewMode = .list }
                .keyboardShortcut("1")
            Button("Als Symbole") { app.activeTab.viewMode = .icons }
                .keyboardShortcut("2")
            Button("Als Spalten") { app.activeTab.viewMode = .columns }
                .keyboardShortcut("3")
            Divider()
            Button("Unsichtbare Dateien ein/aus") { app.activeTab.showHidden.toggle() }
                .keyboardShortcut(".", modifiers: [.command, .shift])
            Button("Zweites Fenster ein/aus") { app.dualPane.toggle() }
                .keyboardShortcut("u", modifiers: [.command, .shift])
            Button("Seiten tauschen") { app.swapPanes() }
            Button("Anderes Fenster auf gleichen Ordner") { app.mirrorToOtherPane() }
                .keyboardShortcut("=", modifiers: [.command, .option])
            Button("Aktives Fenster wechseln") { app.switchActivePane() }
                .keyboardShortcut(.tab, modifiers: .option)
            Button("Informationen ein/aus") { app.showInspector.toggle() }
                .keyboardShortcut("i", modifiers: [.command, .option])
            Divider()
        }
    }

    /// Befehle, die ein Sheet öffnen, nicht ausführen, solange schon ein Sheet offen ist –
    /// sonst würde z. B. der Texteditor mit ungesicherten Änderungen ohne Rückfrage ersetzt.
    @MainActor
    private func sheetAction(_ action: () -> Void) {
        if NSApp.keyWindow?.sheetParent != nil || app.sheet != nil { NSSound.beep(); return }
        action()
    }

    /// Datei-Kürzel nicht auslösen, während in einem Textfeld/Terminal getippt wird oder ein Sheet offen ist.
    /// Menü-Shortcuts haben in macOS Vorrang vor Textfeldern – sonst würde z. B. ⌘⌫ im Filterfeld
    /// die markierten Dateien in den Papierkorb legen. `text`: Ersatz-Aktion für Textfelder.
    @MainActor
    private func fileAction(text: Selector? = nil, _ action: () -> Void) {
        let window = NSApp.keyWindow
        if window?.sheetParent != nil || window?.firstResponder is NSText {
            if let text { NSApp.sendAction(text, to: nil, from: nil) }
            return
        }
        action()
    }
}
