import SwiftUI

/// Fenster „Auf Server hochladen“ für Aufträge von außen (`spozfinder://upload`).
/// Ablauf: Server und Zielordner wählen → Mac-Passwort/Touch ID → Spozfinder verbindet und
/// prüft, was ersetzt würde → erst nach einem zweiten Klick wird hochgeladen.
struct BridgeUploadSheet: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    let request: BridgeUpload

    private var store: RemoteServerStore { RemoteServerStore.shared }
    private var session: RemoteSession { RemoteSession.shared }

    @ViewState private var serverID: UUID?
    @ViewState private var dir = ""
    @ViewState private var phase: Phase = .choose

    private enum Phase: Equatable {
        case choose
        case working(String)
        case confirm(target: String, conflicts: [String])
        case failed(String)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "icloud.and.arrow.up")
                    .font(.system(size: 28))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Auf Server hochladen").font(.title3.bold())
                    Text("Eine andere App (zum Beispiel Bertfinity) möchte diese Objekte hochladen. Es passiert nichts, bevor du bestätigst.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            fileList

            if !request.rejected.isEmpty {
                Label(request.rejected.count == 1 ? "Ein Pfad wurde ignoriert, weil es ihn nicht gibt."
                                                  : "\(request.rejected.count) Pfade wurden ignoriert, weil es sie nicht gibt.",
                      systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
            }
            if let warning = privacyWarning {
                Label(warning, systemImage: "hand.raised")
                    .font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if store.servers.isEmpty {
                Text("Noch kein Server angelegt. Lege ihn zuerst im Inspector unter „Server“ an (+).")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                    GridRow {
                        Text("Server").gridColumnAlignment(.trailing)
                        Picker("", selection: $serverID) {
                            ForEach(store.servers) { s in Text(s.displayName).tag(Optional(s.id)) }
                        }
                        .labelsHidden()
                    }
                    GridRow {
                        Text("Zielordner")
                        TextField("", text: $dir, prompt: Text("Startordner des Servers"))
                    }
                    GridRow {
                        Color.clear.frame(width: 1, height: 1)
                        Text("Leer lassen für den Startordner. Ohne „/“ am Anfang zählt der Pfad ab deinem Ordner auf dem Server.")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .disabled(!canEdit)
            }

            phaseView

            HStack {
                Spacer()
                Button("Abbrechen", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                primaryButton
            }
        }
        .padding(20)
        .frame(width: 540)
        .onAppear(perform: preselect)
    }

    // MARK: Teile

    private var fileList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(request.urls, id: \.self) { u in
                    HStack(spacing: 8) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: u.path))
                            .resizable().frame(width: 18, height: 18)
                        Text(u.lastPathComponent).lineLimit(1)
                        Text((u.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                            .font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 40, maxHeight: 150)
        .fixedSize(horizontal: false, vertical: request.urls.count <= 5)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 6))
    }

    @ViewBuilder
    private var phaseView: some View {
        switch phase {
        case .choose:
            EmptyView()
        case .working(let text):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(text).font(.callout).foregroundStyle(.secondary)
            }
        case .failed(let text):
            Label(text, systemImage: "xmark.octagon")
                .font(.callout).foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        case .confirm(let target, let conflicts):
            VStack(alignment: .leading, spacing: 6) {
                Label("Ziel: \(serverName) · \(target)", systemImage: "checkmark.circle")
                    .font(.callout)
                if conflicts.isEmpty {
                    Text("Auf dem Server wird nichts ersetzt.").font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("Auf dem Server wird ersetzt: " + conflicts.prefix(8).joined(separator: ", ")
                         + (conflicts.count > 8 ? " … (\(conflicts.count) insgesamt)" : ""))
                        .font(.callout).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Auf dem Server gibt es keinen Papierkorb. Bei Ordnern werden die Dateien hineinkopiert; was nur auf dem Server liegt, bleibt erhalten.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder
    private var primaryButton: some View {
        switch phase {
        case .confirm(let target, let conflicts):
            // Absichtlich ohne Eingabetaste: Hochladen nur per Klick.
            Button(conflicts.isEmpty ? "Hochladen" : "Ersetzen und hochladen") { upload(to: target) }
        default:
            Button("Weiter …") { prepare() }
                .keyboardShortcut(.defaultAction)
                .disabled(!canEdit || selectedServer == nil || request.urls.isEmpty)
        }
    }

    // MARK: Ablauf

    private var canEdit: Bool {
        switch phase {
        case .choose, .failed: true
        default: false
        }
    }

    private var selectedServer: RemoteServer? { store.servers.first { $0.id == serverID } }
    private var serverName: String { selectedServer?.displayName ?? "" }

    /// Warnt, wenn persönliche oder versteckte Ordner dabei sind (z. B. ~/.ssh oder der ganze Benutzerordner).
    private var privacyWarning: String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        for u in request.urls {
            let p = u.path
            if p == "/" || p == home || home.hasPrefix(p + "/") {
                return "Achtung: Darunter ist dein ganzer Benutzerordner (oder mehr). Das ist sehr wahrscheinlich nicht gewollt."
            }
            if u.pathComponents.contains(where: { $0.hasPrefix(".") }) || p.hasPrefix(home + "/Library/") {
                return "Achtung: Darunter sind versteckte oder System-Dateien („\(u.lastPathComponent)“). Prüfe, ob das wirklich auf den Server soll."
            }
            // Ordner mit Geheimnissen oder Versionsverwaltung obenauf (z. B. .env, .git)
            let names = (try? FileManager.default.contentsOfDirectory(atPath: p)) ?? []
            if let hit = names.first(where: { $0 == ".git" || $0 == ".ssh" || $0.hasPrefix(".env") || $0.hasPrefix("id_rsa") || $0.hasPrefix("id_ed25519") }) {
                return "Achtung: „\(u.lastPathComponent)“ enthält „\(hit)“. Solche Dateien gehören meist nicht auf einen Webserver (Passwörter, Schlüssel, Git-Verlauf)."
            }
        }
        return nil
    }

    private func preselect() {
        dir = request.remoteDir ?? ""
        if let name = request.serverName?.lowercased(),
           let s = store.servers.first(where: { $0.displayName.lowercased() == name || $0.host.lowercased() == name }) {
            serverID = s.id
        } else if session.connected, let s = session.server, store.servers.contains(where: { $0.id == s.id }) {
            serverID = s.id
        } else {
            serverID = store.servers.first?.id
        }
    }

    private func prepare() {
        guard let server = selectedServer else { return }
        RemoteUnlock.shared.run(reason: "auf „\(server.displayName)“ hochladen") {
            Task { await connectAndCheck(server) }
        }
    }

    private func connectAndCheck(_ server: RemoteServer) async {
        if session.busy {
            phase = .failed("Der Server-Bereich ist gerade beschäftigt. Bitte kurz warten und noch einmal versuchen.")
            return
        }
        if !(session.connected && session.server?.id == server.id) {
            phase = .working("Verbinde mit \(server.host) …")
            session.connect(server)
            await waitUntilIdle()
            guard session.connected, session.server?.id == server.id else {
                phase = .failed(session.errorMessage ?? "Die Verbindung ist fehlgeschlagen.")
                return
            }
        }
        let d = dir.trimmingCharacters(in: .whitespaces)
        if d.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            phase = .failed("Der Zielordner enthält ungültige Zeichen.")
            return
        }
        var target = d.isEmpty ? session.start : (d.hasPrefix("/") ? d : RemoteClient.join(session.home, d))
        if target.count > 1, target.hasSuffix("/") { target.removeLast() }

        phase = .working("Prüfe den Zielordner …")
        if session.path != target {
            session.go(to: target)
            await waitUntilIdle()
            guard session.path == target else {
                phase = .failed("Den Zielordner „\(target)“ gibt es auf dem Server nicht (oder er ist nicht lesbar).")
                return
            }
        }
        let conflicts = await session.conflicts(for: request.urls, in: target)
        phase = .confirm(target: target, conflicts: conflicts)
    }

    private func waitUntilIdle() async {
        while session.busy { try? await Task.sleep(for: .milliseconds(100)) }
    }

    private func upload(to target: String) {
        guard session.connected, !session.busy else {
            phase = .failed("Die Verbindung ist inzwischen getrennt oder beschäftigt. Bitte noch einmal „Weiter“.")
            return
        }
        // Fortschritt ist im Inspector unter „Server“ zu sehen.
        UserDefaults.standard.set(true, forKey: "insp.remote")
        app.showInspector = true
        session.upload(request.urls, into: target)
        dismiss()
    }
}
