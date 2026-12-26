import SwiftUI
import UniformTypeIdentifiers

/// Ziehen vom Server-Bereich nach links.
///
/// Server-Einträge reisen mit einem eigenen Typ statt als `public.url`, damit andere Ablageziele
/// sie nicht für Dateien halten. Angenommen werden sie von `.remoteDrop(into:)` (Symbole,
/// Seitenleiste) und von `TableDropCatcher` (Liste, Spalten).
enum RemoteDrag {
    static let type = UTType(exportedAs: "local.spozfinder.remote-item")

    /// Nur für Spozfinder selbst sichtbar; andere Apps sehen nichts.
    static func provider(_ url: URL?, name: String) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.suggestedName = name
        if let url {
            let data = Data(url.absoluteString.utf8)
            provider.registerDataRepresentation(forTypeIdentifier: type.identifier,
                                                visibility: .ownProcess) { done in
                done(data, nil)
                return nil
            }
        }
        return provider
    }

    static func load(_ providers: [NSItemProvider], _ done: @escaping @MainActor ([URL]) -> Void) {
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []
        for p in providers where p.hasItemConformingToTypeIdentifier(type.identifier) {
            group.enter()
            _ = p.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                if let data, let s = String(data: data, encoding: .utf8), let u = URL(string: s) {
                    lock.lock(); urls.append(u); lock.unlock()
                }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            MainActor.assumeIsolated { if !urls.isEmpty { done(urls) } }
        }
    }
}

private struct RemoteDropModifier: ViewModifier {
    /// Direkt übergeben, NICHT per @Environment: Tabellenzellen werden von AppKit in eigenen
    /// NSHostingViews gezeichnet, dort fehlt die Umgebung zeitweise → Absturz (Crash 2026-12-03 21:01).
    let app: AppState
    let dest: URL
    let highlight: Bool
    @ViewState private var targeted = false

    func body(content: Content) -> some View {
        content
            .onDrop(of: [RemoteDrag.type], isTargeted: $targeted) { providers in
                RemoteDrag.load(providers) { urls in _ = app.handleDrop(urls, into: dest) }
                return true
            }
            .background {
                if highlight && targeted {
                    RoundedRectangle(cornerRadius: 4).fill(Color.accentColor.opacity(0.25))
                        .padding(.horizontal, -4)
                }
            }
    }
}

extension View {
    /// Nimmt vom Server-Bereich gezogene Einträge an und lädt sie nach `dest`.
    /// `enabled: false` lässt die Ansicht unverändert (z. B. Zeilen von Dateien statt Ordnern).
    @ViewBuilder
    func remoteDrop(into dest: URL, app: AppState, enabled: Bool = true, highlight: Bool = false) -> some View {
        if enabled { modifier(RemoteDropModifier(app: app, dest: dest, highlight: highlight)) } else { self }
    }
}

// MARK: - Ablagefläche über Tabellen

extension RemoteDrag {
    /// Läuft gerade ein Ziehen aus dem Server-Bereich? Nur dann fängt `TableDropCatcher` Maus-Treffer ab.
    @MainActor static var active = false
    @MainActor private static var watch: Timer?

    /// Beim Start eines Server-Ziehens aufrufen. Endet automatisch, sobald keine Maustaste mehr gedrückt ist.
    @MainActor static func began() {
        active = true
        watch?.invalidate()
        watch = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { t in
            MainActor.assumeIsolated {
                if NSEvent.pressedMouseButtons == 0 { active = false; t.invalidate(); watch = nil }
            }
        }
    }
}

/// Liegt als Overlay über einer SwiftUI-`Table`/`List` und nimmt dort ALLES Abgelegte an: Dateien
/// (aus Spozfinder, Finder, anderen Apps) und Server-Einträge.
///
/// Grund: `dropDestination` an Table, TableRow oder List stürzt in SwiftUI ab („Index out of range“ in
/// `AppKitOutlineTableCoordinator.validateDrop`, Crash-Reports 2026-12-03 und 2026-12-26). SwiftUI greift
/// dort ungeprüft auf eine Zeile zu, die es in den Daten nicht (mehr) gibt.
/// Diese Fläche sucht die Zeile unter dem Zeiger selbst heraus und lässt Klicks durch.
struct TableDropCatcher: NSViewRepresentable {
    let app: AppState
    /// Ordner, in den abgelegt wird, wenn nicht auf einen Unterordner gezielt wird
    let fallback: URL
    /// Die Zeilen der Tabelle, in derselben Reihenfolge wie angezeigt
    let items: () -> [FileItem]

    func makeNSView(context: Context) -> CatcherView {
        let v = CatcherView()
        v.registerForDraggedTypes([.fileURL, NSPasteboard.PasteboardType(RemoteDrag.type.identifier)])
        return v
    }

    func updateNSView(_ v: CatcherView, context: Context) {
        v.app = app; v.fallback = fallback; v.items = items
    }

    final class CatcherView: NSView {
        var app: AppState?
        var fallback: URL?
        var items: () -> [FileItem] = { [] }
        private var highlight: NSRect?

        override func hitTest(_ point: NSPoint) -> NSView? {
            RemoteDrag.active ? super.hitTest(point) : nil
        }

        /// Tabelle, die unter dem Punkt liegt (Fensterkoordinaten)
        private func table(at windowPoint: NSPoint) -> NSTableView? {
            guard let root = window?.contentView else { return nil }
            var found: NSTableView?
            func walk(_ v: NSView) {
                if let t = v as? NSTableView, !t.isHiddenOrHasHiddenAncestor,
                   let clip = t.enclosingScrollView,
                   clip.bounds.contains(clip.convert(windowPoint, from: nil)),
                   self.bounds.contains(self.convert(windowPoint, from: nil)) {
                    found = t
                }
                for s in v.subviews where found == nil { walk(s) }
            }
            walk(root)
            return found
        }

        /// Zielordner und (falls Unterordner) dessen Zeilenrechteck in eigenen Koordinaten
        private func target(for info: NSDraggingInfo) -> (URL, NSRect?)? {
            guard let fallback else { return nil }
            let p = info.draggingLocation
            guard let t = table(at: p) else { return (fallback, nil) }
            let row = t.row(at: t.convert(p, from: nil))
            let list = items()
            // Zeigt die Tabelle noch einen alten Stand, wäre die Zeile womöglich ein anderer Ordner.
            guard t.numberOfRows == list.count, row >= 0, row < list.count, list[row].isFolder else { return (fallback, nil) }
            let rect = convert(t.rect(ofRow: row), from: t).intersection(bounds)
            return (list[row].url, rect)
        }

        private func update(_ info: NSDraggingInfo) -> NSDragOperation {
            autoscroll(info)
            guard let (_, rect) = target(for: info) else { return [] }
            let mask = info.draggingSourceOperationMask
            let isRemote = info.draggingPasteboard.availableType(from: [Self.remoteType]) != nil
            let operation: NSDragOperation = isRemote ? .copy
                : [.generic, .move, .copy].first { mask.contains($0) } ?? []
            let shown = operation.isEmpty ? nil : rect
            if shown != highlight { highlight = shown; needsDisplay = true }
            return operation
        }

        /// Am oberen und unteren Rand weiterblättern (macht sonst die Tabelle selbst).
        private func autoscroll(_ info: NSDraggingInfo) {
            guard let t = table(at: info.draggingLocation), let scroll = t.enclosingScrollView else { return }
            let clip = scroll.contentView
            let visible = t.visibleRect
            let y = t.convert(info.draggingLocation, from: nil).y
            let edge: CGFloat = 20
            let step: CGFloat = y < visible.minY + edge ? -8 : (y > visible.maxY - edge ? 8 : 0)
            guard step != 0 else { return }
            var b = clip.bounds
            b.origin.y += step
            let origin = clip.constrainBoundsRect(b).origin
            guard origin != clip.bounds.origin else { return }
            clip.scroll(to: origin)
            scroll.reflectScrolledClipView(clip)
        }

        private static let remoteType = NSPasteboard.PasteboardType(RemoteDrag.type.identifier)

        /// Dateien aus der Zieh-Ablage. SwiftUIs eigene Einträge können leer sein, `FileDrag` schreibt
        /// die Pfade deshalb zusätzlich hinein → leere und doppelte weglassen.
        private func fileURLs(_ pb: NSPasteboard) -> [URL] {
            let found = pb.readObjects(forClasses: [NSURL.self],
                                       options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            var seen = Set<String>()
            return found.map { ($0 as NSURL).filePathURL ?? $0 }
                .filter { $0.isFileURL && $0.path.hasPrefix("/") && seen.insert($0.standardizedFileURL.path).inserted }
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { update(sender) }
        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { update(sender) }
        override func draggingExited(_ sender: NSDraggingInfo?) { highlight = nil; needsDisplay = true }
        override func draggingEnded(_ sender: NSDraggingInfo) { highlight = nil; needsDisplay = true }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            defer { highlight = nil; needsDisplay = true; RemoteDrag.active = false }
            guard let app, let (dest, _) = target(for: sender) else { return false }
            let pb = sender.draggingPasteboard
            let remote = (pb.pasteboardItems ?? []).compactMap { $0.data(forType: Self.remoteType) }
                .compactMap { String(data: $0, encoding: .utf8) }
                .compactMap { URL(string: $0) }
            let urls = remote.isEmpty ? fileURLs(pb) : remote
            return !urls.isEmpty && app.handleDrop(urls, into: dest)
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let highlight else { return }
            NSColor.controlAccentColor.withAlphaComponent(0.25).setFill()
            NSBezierPath(roundedRect: highlight.insetBy(dx: 2, dy: 0), xRadius: 4, yRadius: 4).fill()
        }
    }
}
