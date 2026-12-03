import SwiftUI

/// Zentraler Zustand + alle Aktionen. Views lesen ihn per @Environment(AppState.self).
@MainActor @Observable
final class AppState {
    var left: PaneState
    var right: PaneState
    var activeSide: PaneSide = .left
    var dualPane = true
    var showSidebar = true
    var showInspector = true
    var bottomPanel: BottomPanel?
    var sheet: ActiveSheet?
    var showCommandPalette = false

    // Dienste (von Feature-Modulen implementiert)
    let fileOps = FileOperationQueue.shared
    let clipboard = FileClipboard.shared
    let dropStack = DropStack.shared
    let folderSizes = FolderSizeCache.shared
    let bookmarks = BookmarkStore()

    init() {
        let d = UserDefaults.standard
        let home = FileManager.default.homeDirectoryForCurrentUser
        let hidden = d.bool(forKey: "showHiddenByDefault")
        func restored(_ key: String, _ fallback: URL) -> URL {
            if let p = d.string(forKey: key), FileManager.default.fileExists(atPath: p) { return URL(fileURLWithPath: p) }
            return fallback
        }
        left = PaneState(url: restored("leftPath", home), showHidden: hidden)
        right = PaneState(url: restored("rightPath", .downloadsFolder), showHidden: hidden)
        if d.object(forKey: "dualPane") != nil { dualPane = d.bool(forKey: "dualPane") }
    }

    // MARK: Abgeleitete Werte

    var activePane: PaneState { activeSide == .left || !dualPane ? left : right }
    var otherPane: PaneState { activeSide == .left ? right : left }
    var activeTab: TabState { activePane.activeTab }
    var activeDirectory: URL { activeTab.url }
    var selectedItems: [FileItem] { activeTab.selectedItems }
    var selectedURLs: [URL] { selectedItems.map(\.url) }
    /// Auswahl oder – wenn leer – der aktuelle Ordner
    var selectionOrDirectory: [URL] { selectedURLs.isEmpty ? [activeDirectory] : selectedURLs }

    func pane(_ side: PaneSide) -> PaneState { side == .left ? left : right }

    func persistPaths() {
        let d = UserDefaults.standard
        d.set(left.activeTab.url.path, forKey: "leftPath")
        d.set(right.activeTab.url.path, forKey: "rightPath")
        d.set(dualPane, forKey: "dualPane")
    }

    // MARK: Navigation

    func navigate(to url: URL) {
        activeTab.navigate(to: url)
        bookmarks.noteVisit(url)
    }

    func open(_ urls: [URL], in tab: TabState? = nil) {
        let tab = tab ?? activeTab
        if urls.count == 1, let u = urls.first, u.isBrowsableFolder {
            tab.navigate(to: u)
            bookmarks.noteVisit(u)
            return
        }
        for u in urls { NSWorkspace.shared.open(u) }
    }

    func openSelection() { open(selectedURLs) }

    func open(_ url: URL, withApp app: URL) {
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    func openInNewTab(_ url: URL) { activePane.newTab(url) }

    func openInOtherPane(_ url: URL) {
        if !dualPane { dualPane = true }
        otherPane.activeTab.navigate(to: url.isBrowsableFolder ? url : url.deletingLastPathComponent())
    }

    func goToFolderPrompt() {
        sheet = .prompt(PromptRequest(title: "Gehe zu Ordner", message: "Pfad eingeben (~ wird unterstützt)",
                                      initial: activeDirectory.path, confirmTitle: "Öffnen") { [weak self] text in
            let path = (text as NSString).expandingTildeInPath
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { NSSound.beep(); return }
            let url = URL(fileURLWithPath: path)
            if isDir.boolValue { self?.navigate(to: url) }
            else { self?.activeTab.navigate(to: url.deletingLastPathComponent(), selecting: url) }
        })
    }

    // MARK: Fenster

    func switchActivePane() {
        guard dualPane else { return }
        activeSide = activeSide == .left ? .right : .left
    }

    func swapPanes() { swap(&left, &right) }

    func mirrorToOtherPane() {
        if !dualPane { dualPane = true }
        otherPane.activeTab.navigate(to: activeDirectory)
    }

    func toggleBottom(_ panel: BottomPanel) {
        bottomPanel = bottomPanel == panel ? nil : panel
    }

    // MARK: Datei-Aktionen

    func newFolder() {
        let dir = activeDirectory
        sheet = .prompt(PromptRequest(title: "Neuer Ordner", initial: "Neuer Ordner", confirmTitle: "Erstellen") { [weak self] name in
            guard let self, let url = self.fileOps.createFolder(in: dir, name: name) else { return }
            self.activeTab.selection = [url]
        })
    }

    func newFile() {
        let dir = activeDirectory
        sheet = .prompt(PromptRequest(title: "Neue Datei", initial: "Neue Datei.txt", confirmTitle: "Erstellen") { [weak self] name in
            guard let self, let url = self.fileOps.createFile(in: dir, name: name) else { return }
            self.activeTab.selection = [url]
        })
    }

    func renameSelection() {
        let urls = selectedURLs
        if urls.count > 1 { sheet = .batchRename(urls); return }
        guard let url = urls.first else { return }
        rename(url)
    }

    func rename(_ url: URL) {
        sheet = .prompt(PromptRequest(title: "Umbenennen", message: url.lastPathComponent,
                                      initial: url.lastPathComponent, confirmTitle: "Umbenennen") { [weak self] name in
            guard let self, name != url.lastPathComponent, let new = self.fileOps.rename(url, to: name) else { return }
            self.activeTab.selection = [new]
        })
    }

    /// Umbenennen direkt in der Zeile abschließen. Gibt die neue Adresse zurück.
    @discardableResult
    func commitInlineRename(_ url: URL, to name: String, in tab: TabState) -> URL? {
        tab.renamingURL = nil
        guard name != url.lastPathComponent, let new = fileOps.rename(url, to: name) else { return nil }
        tab.selection = [new]
        return new
    }

    func trash(_ urls: [URL]) { if !urls.isEmpty { fileOps.trash(urls) } }
    func trashSelection() { trash(selectedURLs) }
    func duplicateSelection() { if !selectedURLs.isEmpty { fileOps.duplicate(selectedURLs) } }
    func compressSelection() { if !selectedURLs.isEmpty { fileOps.compress(selectedURLs) } }

    func copyToOtherPane() {
        guard dualPane, !selectedURLs.isEmpty else { NSSound.beep(); return }
        fileOps.copy(selectedURLs, to: otherPane.activeTab.url)
    }

    func moveToOtherPane() {
        guard dualPane, !selectedURLs.isEmpty else { NSSound.beep(); return }
        fileOps.move(selectedURLs, to: otherPane.activeTab.url)
    }

    func paste(into dir: URL? = nil) { clipboard.paste(into: dir ?? activeDirectory, using: fileOps) }

    /// Drag & Drop: gleiches Volume → bewegen, sonst kopieren. ⌥ gedrückt → immer kopieren.
    func handleDrop(_ urls: [URL], into dest: URL) -> Bool {
        // Vom Server-Bereich gezogene Einträge: herunterladen statt kopieren
        if urls.contains(where: { $0.scheme == RemoteSession.dragScheme }) {
            let tab = activeTab
            return RemoteSession.shared.acceptDrop(urls, into: dest) { tab.reload() }
        }
        let dest = dest.standardizedFileURL
        // Über Pfade vergleichen: Ordner-URLs mit/ohne "/" am Ende wären sonst ungleich.
        let sources = urls.map(\.standardizedFileURL).filter {
            $0.deletingLastPathComponent().path != dest.path && $0.path != dest.path && !dest.path.hasPrefix($0.path + "/")
        }
        guard !sources.isEmpty else { return false }
        let forceCopy = NSEvent.modifierFlags.contains(.option)
        func volume(_ u: URL) -> URL? { (try? u.resourceValues(forKeys: [.volumeURLKey]))?.volume }
        let sameVolume = sources.allSatisfy { volume($0) == volume(dest) }
        if forceCopy || !sameVolume { fileOps.copy(sources, to: dest) } else { fileOps.move(sources, to: dest) }
        return true
    }

    func copyPaths(_ urls: [URL]) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
    }

    func revealInFinder(_ urls: [URL]) { NSWorkspace.shared.activateFileViewerSelecting(urls) }

    /// Sendet Dateien über das AirDrop-Fenster von macOS (dort wählt man das Gerät aus).
    func sendViaAirDrop(_ urls: [URL]) {
        guard !urls.isEmpty, let service = NSSharingService(named: .sendViaAirDrop),
              service.canPerform(withItems: urls) else { NSSound.beep(); return }
        service.perform(withItems: urls)
    }

    /// AirDrop ist kein Ordner: öffnet das AirDrop-Fenster des Finders (Geräte in der Nähe, Sichtbarkeit).
    func openAirDropWindow() {
        let airDrop = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app/Contents/Applications/AirDrop.app")
        NSWorkspace.shared.openApplication(at: airDrop, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if error != nil { DispatchQueue.main.async { NSSound.beep() } }
        }
    }

    func openTerminalApp(at dir: URL) {
        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.open([dir], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Öffnet einen Ordner (oder eine Datei) in Bertfinity – dort startet Claude Code mit dem
    /// Bertfinity-Team. Bei einer Datei öffnet Bertfinity ihren Ordner und fügt sie als @Verweis ein.
    /// Ist Bertfinity nicht installiert, startet Claude Code wie bisher in Terminal.app.
    func openInBertfinity(_ url: URL) {
        if let bf = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.bertfinity.app") {
            NSWorkspace.shared.open([url], withApplicationAt: bf, configuration: NSWorkspace.OpenConfiguration())
        } else {
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            openClaudeCode(at: isDir ? url : url.deletingLastPathComponent())
        }
    }

    // MARK: Aufträge von anderen Apps

    /// Arbeitet Anfragen über `spozfinder://` ab (zeigen, hochladen).
    func handleBridgeRequests() {
        let requests = BridgeInbox.shared.take()
        guard !requests.isEmpty else { return }
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true }) ?? NSApp.mainWindow {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        for request in requests {
            switch request {
            case .reveal(let url): reveal(url)
            case .upload(let upload): sheet = .bridgeUpload(upload)
            }
        }
    }

    /// Öffnet einen Ordner bzw. den Ordner einer Datei und markiert die Datei.
    func reveal(_ url: URL) {
        if url.isBrowsableFolder {
            navigate(to: url)
        } else {
            let dir = url.deletingLastPathComponent()
            if dir.standardizedFileURL.path == activeDirectory.standardizedFileURL.path {
                activeTab.selection = [url]
            } else {
                activeTab.navigate(to: dir, selecting: url)
            }
        }
    }

    /// Öffnet Terminal.app im Ordner und startet dort Claude Code (`claude`).
    /// Läuft über ein temporäres .command-Skript – so braucht Spozfinder keine Automations-Erlaubnis.
    /// Nach dem Beenden von Claude bleibt eine normale Shell im Ordner offen.
    func openClaudeCode(at dir: URL) {
        let quoted = "'" + dir.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let script = """
        #!/bin/bash
        export PATH="$HOME/.local/bin:$HOME/.claude/local:/opt/homebrew/bin:/usr/local/bin:$PATH"
        cd \(quoted) || exit 1
        clear
        if command -v claude >/dev/null 2>&1; then
          claude
        else
          echo "Claude Code (Befehl „claude“) wurde nicht gefunden."
        fi
        rm -f "$0"
        exec "${SHELL:-/bin/zsh}" -l
        """
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("Claude Code – \(dir.lastPathComponent)-\(UUID().uuidString.prefix(6)).command")
        do {
            try script.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
            let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
            NSWorkspace.shared.open([file], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
        } catch {
            NSSound.beep()
        }
    }

    func quickLook() { QuickLookPanel.shared.toggle(urls: selectedURLs) { [weak self] in self?.selectedURLs ?? [] } }

    func setTag(_ tag: String, on urls: [URL]) {
        for url in urls {
            var tags = (try? url.resourceValues(forKeys: [.tagNamesKey]))?.tagNames ?? []
            if let i = tags.firstIndex(of: tag) { tags.remove(at: i) } else { tags.append(tag) }
            try? (url as NSURL).setResourceValue(tags, forKey: .tagNamesKey)
        }
        activeTab.reload()
    }

    func compare() {
        let sel = selectedURLs
        if sel.count == 2 { sheet = .compare(sel[0], sel[1]); return }
        let other = otherPane.activeTab
        if sel.count == 1, other.selectedItems.count == 1 { sheet = .compare(sel[0], other.selectedItems[0].url); return }
        sheet = .compare(left.activeTab.url, right.activeTab.url)
    }

    // MARK: Updates

    /// Menü „Nach Updates suchen …“: Fenster sofort zeigen, Ergebnis erscheint darin.
    func checkForUpdates() {
        Updater.shared.phase = .checking
        sheet = .update
        Task { await Updater.shared.check(manual: true) }
    }

    /// Beim Start: nur melden, wenn wirklich eine neue Version da ist und nichts anderes offen ist.
    func checkForUpdatesIfDue() async {
        try? await Task.sleep(for: .seconds(3))
        if await Updater.shared.checkIfDue(), sheet == nil { sheet = .update }
    }

    // MARK: Befehlspalette

    var paletteCommands: [PaletteCommand] {
        var c: [PaletteCommand] = [
            .init(id: "newTab", title: "Neuer Tab", icon: "plus.square.on.square", shortcut: "⌘T") { self.activePane.newTab() },
            .init(id: "newFolder", title: "Neuer Ordner", icon: "folder.badge.plus", shortcut: "⇧⌘N") { self.newFolder() },
            .init(id: "newFile", title: "Neue Datei", icon: "doc.badge.plus", shortcut: "⌥⌘N") { self.newFile() },
            .init(id: "goto", title: "Gehe zu Ordner …", icon: "arrow.right.circle", shortcut: "⇧⌘G") { self.goToFolderPrompt() },
            .init(id: "up", title: "Übergeordneter Ordner", icon: "arrow.up", shortcut: "⌘↑") { self.activeTab.goUp() },
            .init(id: "search", title: "Suchen", icon: "magnifyingglass", shortcut: "⌘F") { self.sheet = .search(self.activeDirectory) },
            .init(id: "batchRename", title: "Stapel-Umbenennen", icon: "character.cursor.ibeam", shortcut: "⌥⌘R") { self.sheet = .batchRename(self.selectedURLs) },
            .init(id: "disk", title: "Speicherplatz-Analyse", icon: "chart.pie", shortcut: "⌥⌘U") { self.sheet = .diskUsage(self.activeDirectory) },
            .init(id: "dups", title: "Duplikate finden", icon: "doc.on.doc") { self.sheet = .duplicates(self.activeDirectory) },
            .init(id: "compare", title: "Vergleichen", icon: "rectangle.split.2x1") { self.compare() },
            .init(id: "terminal", title: "Terminal ein/aus", icon: "terminal", shortcut: "⌘J") { self.toggleBottom(.terminal) },
            .init(id: "terminalApp", title: "In Terminal.app öffnen", icon: "apple.terminal") { self.openTerminalApp(at: self.activeDirectory) },
            .init(id: "claudeCode", title: "Claude Code in Bertfinity", icon: "sparkles") { self.openInBertfinity(self.selectedURLs.first ?? self.activeDirectory) },
            .init(id: "dropStack", title: "Drop Stack ein/aus", icon: "tray.full", shortcut: "⌥⌘S") { self.toggleBottom(.dropStack) },
            .init(id: "ops", title: "Vorgänge anzeigen", icon: "arrow.triangle.2.circlepath") { self.toggleBottom(.operations) },
            .init(id: "hidden", title: "Unsichtbare Dateien ein/aus", icon: "eye", shortcut: "⇧⌘.") { self.activeTab.showHidden.toggle() },
            .init(id: "dual", title: "Zweites Fenster ein/aus", icon: "rectangle.split.2x1", shortcut: "⇧⌘U") { self.dualPane.toggle() },
            .init(id: "swap", title: "Seiten tauschen", icon: "arrow.left.arrow.right") { self.swapPanes() },
            .init(id: "mirror", title: "Anderes Fenster auf gleichen Ordner", icon: "equal.square", shortcut: "⌥⌘=") { self.mirrorToOtherPane() },
            .init(id: "inspector", title: "Informationen ein/aus", icon: "info.circle", shortcut: "⌥⌘I") { self.showInspector.toggle() },
            .init(id: "bookmark", title: "Ordner zu Lesezeichen hinzufügen", icon: "bookmark") { self.bookmarks.add(self.activeDirectory) },
            .init(id: "copyPath", title: "Pfad kopieren", icon: "doc.on.clipboard") { self.copyPaths(self.selectionOrDirectory) },
            .init(id: "reveal", title: "Im Finder zeigen", icon: "macwindow") { self.revealInFinder(self.selectionOrDirectory) },
            .init(id: "airdropWindow", title: "AirDrop-Fenster öffnen", icon: "dot.radiowaves.left.and.right") { self.openAirDropWindow() },
            .init(id: "paste", title: "Einsetzen", icon: "doc.on.clipboard.fill", shortcut: "⌘V") { self.paste() },
            .init(id: "undo", title: "Letzten Vorgang widerrufen", icon: "arrow.uturn.backward") { self.fileOps.undoLast() },
            .init(id: "update", title: "Nach Updates suchen", icon: "arrow.down.circle") { self.checkForUpdates() },
        ]
        for mode in ViewMode.allCases {
            c.append(.init(id: "view-\(mode.rawValue)", title: "Ansicht: \(mode.title)", icon: mode.icon) { self.activeTab.viewMode = mode })
        }
        if !selectedURLs.isEmpty {
            c += [
                .init(id: "copyOther", title: "In anderes Fenster kopieren", icon: "doc.on.doc", shortcut: "F5") { self.copyToOtherPane() },
                .init(id: "moveOther", title: "In anderes Fenster bewegen", icon: "arrow.right.doc.on.clipboard", shortcut: "F6") { self.moveToOtherPane() },
                .init(id: "rename", title: "Umbenennen", icon: "pencil", shortcut: "⇧⌘↩") { self.renameSelection() },
                .init(id: "dup", title: "Duplizieren", icon: "plus.square.on.square", shortcut: "⌘D") { self.duplicateSelection() },
                .init(id: "zip", title: "Komprimieren", icon: "doc.zipper") { self.compressSelection() },
                .init(id: "trash", title: "In den Papierkorb", icon: "trash", shortcut: "⌘⌫") { self.trashSelection() },
                .init(id: "airdrop", title: "Mit AirDrop senden", icon: "dot.radiowaves.left.and.right") { self.sendViaAirDrop(self.selectedURLs) },
                .init(id: "toStack", title: "Zum Drop Stack hinzufügen", icon: "tray.and.arrow.down") { self.dropStack.add(self.selectedURLs) },
                .init(id: "ql", title: "Quick Look", icon: "eye.circle", shortcut: "Leertaste") { self.quickLook() },
            ]
        }
        for (i, url) in bookmarks.bookmarks.enumerated() {
            c.append(.init(id: "bm-\(i)", title: "Gehe zu: \(url.displayName)", icon: "bookmark.fill") { self.navigate(to: url) })
        }
        for url in bookmarks.recents {
            c.append(.init(id: "recent-\(url.path)", title: "Zuletzt: \(url.path)", icon: "clock") { self.navigate(to: url) })
        }
        return c
    }
}
