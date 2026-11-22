import AppKit
import UniformTypeIdentifiers

/// Liefert beim Ziehen echte Dateipfade (public.file-url) – wie der Finder.
/// SwiftUI legt auf macOS beim Ziehen nach außen nur eine allgemeine Adresse
/// (public.url) oder gar nichts in die Zieh-Ablage – damit kann z. B. das Terminal
/// nichts anfangen. Deshalb schreiben wir die Pfade zusätzlich selbst hinein.
enum FileDrag {
    static func provider(_ url: URL) -> NSItemProvider {
        let p = NSItemProvider()
        let data = url.absoluteURL.absoluteString.data(using: .utf8)
        p.registerDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier, visibility: .all) { done in
            done(data, nil)
            return nil
        }
        p.suggestedName = url.lastPathComponent

        // Erst nach dem Start der Zieh-Sitzung schreiben (die leert die Ablage vorher).
        // Bei mehreren gezogenen Dateien wird der Block pro Datei aufgerufen → anhängen.
        if NSEvent.pressedMouseButtons & 1 != 0 {
            DispatchQueue.main.async {
                let pb = NSPasteboard(name: .drag)
                let existing = pb.readObjects(forClasses: [NSURL.self],
                                              options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
                if !existing.contains(url.standardizedFileURL) && !existing.contains(url) {
                    pb.writeObjects([url as NSURL])
                }
            }
        }
        return p
    }
}
