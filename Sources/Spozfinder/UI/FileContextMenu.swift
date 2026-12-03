import SwiftUI

/// Kontextmenü für Dateien. `urls` leer → Menü für den Ordnerhintergrund.
struct FileContextMenu: View {
    @Environment(AppState.self) private var app
    let urls: [URL]
    let tab: TabState

    var body: some View {
        if urls.isEmpty {
            backgroundMenu
        } else {
            itemMenu
        }
    }

    @ViewBuilder private var backgroundMenu: some View {
        Button("Neuer Ordner …") { app.newFolder() }
        Button("Neue Datei …") { app.newFile() }
        Button("Einsetzen") { app.paste(into: tab.url) }
        Divider()
        Button("Terminal hier") { app.bottomPanel = .terminal }
        Button("In Terminal.app öffnen") { app.openTerminalApp(at: tab.url) }
        Button("Claude Code in Bertfinity") { app.openInBertfinity(tab.url) }
        Button("Hier suchen …") { app.sheet = .search(tab.url) }
        Button("Speicherplatz-Analyse …") { app.sheet = .diskUsage(tab.url) }
        Button("Duplikate finden …") { app.sheet = .duplicates(tab.url) }
        Divider()
        Button("Lesezeichen hinzufügen") { app.bookmarks.add(tab.url) }
        Button("Pfad kopieren") { app.copyPaths([tab.url]) }
        Button("Im Finder zeigen") { app.revealInFinder([tab.url]) }
        Toggle("Unsichtbare Dateien", isOn: Binding(get: { tab.showHidden }, set: { tab.showHidden = $0 }))
        Toggle("Ordner zuerst", isOn: Binding(get: { tab.foldersFirst }, set: { tab.foldersFirst = $0 }))
    }

    @ViewBuilder private var itemMenu: some View {
        let single = urls.count == 1 ? urls[0] : nil
        let folder = single.map(\.isBrowsableFolder) ?? false

        Button("Öffnen") { app.open(urls, in: tab) }
        if let u = single, !folder {
            Menu("Öffnen mit") {
                let apps = NSWorkspace.shared.urlsForApplications(toOpen: u)
                ForEach(apps.prefix(15), id: \.self) { appURL in
                    Button(appURL.deletingPathExtension().lastPathComponent) { app.open(u, withApp: appURL) }
                }
            }
            Button("Im Texteditor bearbeiten") { app.sheet = .textEditor(u) }
        }
        if let u = single, folder {
            Button("In neuem Tab öffnen") { app.openInNewTab(u) }
            Button("Im anderen Fenster öffnen") { app.openInOtherPane(u) }
        }
        Button("Quick Look") { QuickLookPanel.shared.toggle(urls: urls) }
        Divider()
        if let u = single { Button("Umbenennen …") { app.rename(u) } }
        if urls.count > 1 { Button("Stapel-Umbenennen …") { app.sheet = .batchRename(urls) } }
        Button("Duplizieren") { app.fileOps.duplicate(urls) }
        Button("Komprimieren") { app.fileOps.compress(urls) }
        if let u = single, FileOperationQueue.isArchive(u) {
            Button("Entpacken") { app.fileOps.extract(u) }
        }
        Divider()
        Button("Kopieren") { app.clipboard.copy(urls) }
        Button("Ausschneiden") { app.clipboard.cut(urls) }
        Button("Einsetzen") { app.paste(into: folder ? single! : tab.url) }
        if app.dualPane {
            Button("In anderes Fenster kopieren") { app.fileOps.copy(urls, to: app.otherPane.activeTab.url) }
            Button("In anderes Fenster bewegen") { app.fileOps.move(urls, to: app.otherPane.activeTab.url) }
        }
        Button("Zum Drop Stack hinzufügen") { app.dropStack.add(urls); app.bottomPanel = .dropStack }
        Button("Mit AirDrop senden …") { app.sendViaAirDrop(urls) }
        Divider()
        Menu("Tags") {
            ForEach(FinderTag.allCases) { tag in
                Button(tag.rawValue) { app.setTag(tag.rawValue, on: urls) }
            }
        }
        Button("Pfad kopieren") { app.copyPaths(urls) }
        Button("Im Finder zeigen") { app.revealInFinder(urls) }
        if let u = single {
            Button("Claude Code in Bertfinity") { app.openInBertfinity(u) }
        }
        if let u = single, folder {
            Button("Terminal hier öffnen") { app.openTerminalApp(at: u) }
            Button("Speicherplatz-Analyse …") { app.sheet = .diskUsage(u) }
            Button("Lesezeichen hinzufügen") { app.bookmarks.add(u) }
        }
        if urls.count == 2 { Button("Vergleichen …") { app.sheet = .compare(urls[0], urls[1]) } }
        Divider()
        Button("In den Papierkorb legen", role: .destructive) { app.trash(urls) }
    }
}
