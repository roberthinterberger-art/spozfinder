import AppKit

/// Finder-kompatible Datei-Zwischenablage mit Ausschneiden-Modus.
@MainActor @Observable
final class FileClipboard {
    static let shared = FileClipboard()

    private var cutSet: Set<URL> = []
    @ObservationIgnored private var verifiedChangeCount = -1
    @ObservationIgnored private var verifiedValid = false

    private var pasteboard: NSPasteboard { .general }

    /// Ausgeschnittene Dateien (gültig, solange die Zwischenablage noch genau diese Dateien enthält)
    var cutURLs: Set<URL> {
        get { isCutValid ? cutSet : [] }
        set { cutSet = Set(newValue.map(\.standardizedFileURL)); verifiedChangeCount = -1 }
    }

    func copy(_ urls: [URL]) {
        write(urls)
        cutSet = []
    }

    func cut(_ urls: [URL]) {
        write(urls)
        cutSet = Set(urls.map(\.standardizedFileURL))
        verifiedChangeCount = -1
    }

    var canPaste: Bool {
        pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    }

    func pasteboardURLs() -> [URL] {
        (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    func paste(into directory: URL, using queue: FileOperationQueue) {
        let urls = pasteboardURLs()
        guard !urls.isEmpty else { NSSound.beep(); return }
        if isCutValid && Set(urls.map(\.standardizedFileURL)) == cutSet {
            queue.move(urls, to: directory)
            cutSet = []
            pasteboard.clearContents()   // wie im Finder: nach dem Bewegen nicht erneut einsetzbar
        } else {
            queue.copy(urls, to: directory)
        }
    }

    private func write(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        pasteboard.clearContents()
        pasteboard.writeObjects(urls.map { $0 as NSURL })
    }

    /// SwiftUI schreibt bei ⌘C/⌘X ggf. erneut ins Pasteboard (changeCount ändert sich) –
    /// daher wird zusätzlich der Inhalt verglichen und das Ergebnis pro changeCount gecacht.
    private var isCutValid: Bool {
        guard !cutSet.isEmpty else { return false }
        let cc = pasteboard.changeCount
        if cc != verifiedChangeCount {
            verifiedChangeCount = cc
            verifiedValid = Set(pasteboardURLs().map(\.standardizedFileURL)) == cutSet
        }
        return verifiedValid
    }
}
