import AppKit

/// Entwickler-Hilfe für Bildschirmfotos (README, Releases) – ohne Erlaubnis zur Bildschirmaufnahme,
/// weil die App nur ihr eigenes Fenster abbildet. Nur aktiv, wenn beim Start gesetzt:
///   SPOZ_SNAPSHOT=/pfad/bild.png        Bild des Hauptfensters speichern und beenden
///   SPOZ_SNAPSHOT_SELECT=/pfad/datei    diese Datei vorher links auswählen (ihr Ordner wird geöffnet)
///   SPOZ_SNAPSHOT_DELAY=3               Sekunden warten, bis alles geladen ist
@MainActor
enum Snapshot {
    nonisolated static var isActive: Bool { !(ProcessInfo.processInfo.environment["SPOZ_SNAPSHOT"] ?? "").isEmpty }

    static func runIfRequested(_ app: AppState) async {
        let env = ProcessInfo.processInfo.environment
        guard let out = env["SPOZ_SNAPSHOT"], !out.isEmpty else { return }
        if let sel = env["SPOZ_SNAPSHOT_SELECT"], !sel.isEmpty {
            let file = URL(fileURLWithPath: sel)
            app.activeSide = .left
            app.left.activeTab.navigate(to: file.deletingLastPathComponent(), selecting: file)
            app.left.activeTab.selection = [file]   // auch wenn der Ordner schon offen war
        }
        let delay = Double(env["SPOZ_SNAPSHOT_DELAY"] ?? "") ?? 3
        try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        let windows = NSApp.windows.filter { $0.isVisible && $0.contentView != nil }
        // Das Hauptfenster trägt den Namen des aktuellen Ordners – daher einfach das größte Fenster.
        if let window = windows.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }),
           let view = window.contentView?.superview ?? window.contentView,
           let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
        }
        NSApp.terminate(nil)
    }
}
