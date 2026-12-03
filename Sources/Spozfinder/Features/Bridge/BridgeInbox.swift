import AppKit
import Observation

/// Aufträge von anderen Apps (vor allem Bertfinity) über die Adresse `spozfinder://`.
///
///     spozfinder://reveal?path=/pfad/zum/ordner-oder-zur-datei
///     spozfinder://upload?path=/a&path=/b[&server=Name][&dir=/zielordner]
///
/// `reveal` öffnet einen Ordner bzw. markiert eine Datei. `upload` lädt nie direkt hoch,
/// sondern öffnet immer erst das Fenster „Auf Server hochladen“ zum Bestätigen.
/// Passwörter gehen nie über diese Adresse – sie bleiben im Schlüsselbund.
enum BridgeRequest {
    case reveal(URL)
    case upload(BridgeUpload)
}

struct BridgeUpload {
    let id = UUID()
    var urls: [URL]
    var serverName: String?
    var remoteDir: String?
    /// Pfade aus der Anfrage, die es nicht gibt oder die ungültig sind
    var rejected: [String]
}

@MainActor @Observable
final class BridgeInbox {
    static let shared = BridgeInbox()

    /// Wird bei jeder neuen Anfrage erhöht, damit das Hauptfenster reagiert.
    private(set) var revision = 0
    @ObservationIgnored private var pending: [BridgeRequest] = []

    func receive(_ url: URL) {
        guard let request = Self.parse(url) else { NSSound.beep(); return }
        pending.append(request)
        revision += 1
    }

    func take() -> [BridgeRequest] {
        defer { pending = [] }
        return pending
    }

    static func parse(_ url: URL) -> BridgeRequest? {
        guard url.scheme?.lowercased() == "spozfinder",
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let items = comps.queryItems ?? []
        func values(_ name: String) -> [String] { items.filter { $0.name == name }.compactMap(\.value) }

        switch (comps.host ?? "").lowercased() {
        case "reveal":
            guard let raw = values("path").first, let u = localURL(raw) else { return nil }
            return .reveal(u)
        case "upload":
            var urls: [URL] = []
            var rejected: [String] = []
            for raw in values("path").prefix(500) {
                if let u = localURL(raw) {
                    if !urls.contains(u) { urls.append(u) }
                } else {
                    rejected.append(raw)
                }
            }
            guard !urls.isEmpty || !rejected.isEmpty else { return nil }
            return .upload(BridgeUpload(urls: urls,
                                        serverName: values("server").first.flatMap(clean),
                                        remoteDir: values("dir").first.flatMap(clean),
                                        rejected: rejected))
        default:
            return nil
        }
    }

    /// Nur absolute, vorhandene Pfade ohne Steuerzeichen (~ ist erlaubt).
    private static func localURL(_ raw: String) -> URL? {
        guard let p = clean(raw) else { return nil }
        let expanded = (p as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { return nil }
        let u = URL(fileURLWithPath: expanded).standardizedFileURL
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    private static func clean(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, !t.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return t
    }
}
