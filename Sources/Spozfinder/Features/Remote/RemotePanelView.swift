import SwiftUI
import UniformTypeIdentifiers

/// Bereich „Server“ in der rechten Seitenleiste: FTP/FTPS/SFTP wie in Cyberduck.
struct RemotePanelView: View {
    @Environment(AppState.self) private var app
    @AppStorage("insp.remote") private var isOpen = true
    private var session: RemoteSession { RemoteSession.shared }
    private var store: RemoteServerStore { RemoteServerStore.shared }

    @ViewState private var editing: RemoteServer?
    @ViewState private var confirmDelete: [RemoteEntry] = []
    @ViewState private var pendingUpload: PendingUpload?
    @ViewState private var dropTargeted = false
    /// Server-Unterordner, über dem gerade Dateien schweben
    @ViewState private var rowDropTarget: String?

    var body: some View {
        VStack(spacing: 0) {
            header
            if isOpen {
                Divider()
                serverList
                if session.connected {
                    Divider()
                    browser
                }
                statusBar
            }
        }
        .sheet(item: $editing) { server in
            RemoteServerEditor(server: server, isNew: !store.servers.contains { $0.id == server.id }) { saved in
                if session.server?.id == saved.id, session.connected { session.connect(saved) }
            }
        }
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { !confirmDelete.isEmpty },
                                                               set: { if !$0 { confirmDelete = [] } }),
                            presenting: confirmDelete) { items in
            Button("Auf dem Server löschen", role: .destructive) { session.delete(items) }
            Button("Abbrechen", role: .cancel) {}
        } message: { _ in
            Text("Das lässt sich nicht widerrufen – es gibt auf dem Server keinen Papierkorb.")
        }
        .confirmationDialog(replaceTitle, isPresented: Binding(get: { pendingUpload != nil },
                                                                set: { if !$0 { pendingUpload = nil } }),
                            presenting: pendingUpload) { p in
            Button("Ersetzen") { session.upload(p.urls, into: p.dir) }
            Button("Abbrechen", role: .cancel) {}
        } message: { p in
            Text(p.conflicts.prefix(5).joined(separator: ", ")
                 + "\n\nBei Ordnern werden die Dateien hineinkopiert; was nur auf dem Server liegt, bleibt erhalten.")
        }
    }

    // MARK: Kopfzeile

    private var header: some View {
        HStack(spacing: 6) {
            Button { withAnimation(.snappy(duration: 0.2)) { isOpen.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .foregroundStyle(.secondary)
                    Image(systemName: "server.rack")
                    Text("Server").font(.headline)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            Spacer(minLength: 4)
            if isOpen {
                if RemoteUnlock.shared.isUnlocked {
                    Button { RemoteUnlock.shared.lock() } label: { Image(systemName: "lock.open") }
                        .buttonStyle(.borderless).help("Zugänge wieder sperren")
                }
                Button { editing = RemoteServer() } label: { Image(systemName: "plus") }
                    .buttonStyle(.borderless).help("Neuer Server")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
    }

    // MARK: Gespeicherte Server

    private var serverList: some View {
        Group {
            if store.servers.isEmpty {
                VStack(spacing: 8) {
                    Text("Noch kein Server angelegt.").font(.callout).foregroundStyle(.secondary)
                    Button("Server hinzufügen …") { editing = RemoteServer() }
                        .controlSize(.small)
                }
                .frame(maxWidth: .infinity)
                .padding()
            } else {
                // Alle Server untereinander, ein Klick verbindet. Bei offener Verbindung bleibt die
                // Liste kompakt oben stehen, darunter die Dateien.
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(store.servers) { s in serverRow(s) }
                    }
                    .padding(.horizontal, 6).padding(.vertical, 4)
                }
                .frame(maxHeight: session.connected ? min(CGFloat(store.servers.count) * 40 + 8, 132) : .infinity)
                .fixedSize(horizontal: false, vertical: session.connected && store.servers.count <= 3)
            }
        }
    }

    private func serverRow(_ s: RemoteServer) -> some View {
        let isCurrent = session.server?.id == s.id
        let isActive = isCurrent && session.connected
        let isConnecting = isCurrent && !session.connected && session.busy
        return HStack(spacing: 8) {
            Image(systemName: s.proto == .sftp ? "lock.shield" : (s.proto == .ftps ? "lock" : "network"))
                .foregroundStyle(isActive ? Color.accentColor : .secondary).frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(s.displayName).lineLimit(1).fontWeight(isActive ? .semibold : .regular)
                Text("\(s.proto == .sftp ? "SFTP" : s.proto == .ftps ? "FTPS" : "FTP") · \(s.user.isEmpty ? "" : s.user + "@")\(s.host)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if isConnecting {
                ProgressView().controlSize(.mini)
            } else if isActive {
                Circle().fill(.green).frame(width: 7, height: 7).help("Verbunden")
                Button { session.disconnect() } label: { Image(systemName: "eject") }
                    .buttonStyle(.borderless).help("Trennen")
            }
            Button { edit(s) } label: { Image(systemName: "pencil") }
                .buttonStyle(.borderless).help("Bearbeiten")
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(isActive ? Color.accentColor.opacity(0.15) : .clear, in: .rect(cornerRadius: 6))
        .contentShape(.rect)
        .onTapGesture { if !isActive && !session.busy { connect(s) } }
        .help(isActive ? "Verbunden" : "Klicken zum Verbinden")
        .contextMenu {
            if isActive {
                Button("Trennen") { session.disconnect() }
            } else {
                Button("Verbinden") { connect(s) }.disabled(session.busy)
            }
            Button("Bearbeiten …") { edit(s) }
            Divider()
            Button("Entfernen", role: .destructive) {
                if isCurrent { session.disconnect() }
                store.delete(s)
            }
        }
    }

    // MARK: Dateien auf dem Server

    private var browser: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Button { session.goUp() } label: { Image(systemName: "arrow.up") }
                    .disabled(!session.canGoUp).help("Übergeordneter Ordner")
                Button { session.goHome() } label: { Image(systemName: "house") }
                    .help("Startordner")
                Text(session.path)
                    .font(.caption.monospaced())
                    .lineLimit(1).truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(session.path)
                Button { session.reload() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Neu laden")
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .disabled(session.busy)

            // Abgelegt wird auf einem Behälter UM die Liste: Die Zeilen selbst nehmen keine Drops an.
            // (List nimmt auf macOS gar keine an, Table mit TableRow.dropDestination stürzt beim
            // Darüberziehen in SwiftUI ab – „Index out of range“ in validateDrop.)
            VStack(spacing: 0) {
                Table(of: RemoteEntry.self,
                      selection: Binding(get: { session.selection }, set: { session.selection = $0 })) {
                    TableColumn("Name") { e in row(e) }
                } rows: {
                    ForEach(session.entries) { e in
                        // Nur Ziehen NACH außen an der Zeile. Ablegen auf Zeilen (TableRow.dropDestination)
                        // stürzt in SwiftUI ab, deshalb nimmt der Zeileninhalt selbst Drops an (siehe row).
                        TableRow(e).itemProvider { dragProvider(for: e) }
                    }
                }
                .tableStyle(.inset)
                .tableColumnHeaders(.hidden)
                .contextMenu(forSelectionType: String.self) { ids in
                    contextMenu(for: session.entries.filter { ids.contains($0.id) })
                } primaryAction: { ids in
                    let items = session.entries.filter { ids.contains($0.id) }
                    if items.count == 1, items[0].isDirectory {
                        session.open(items[0])
                    } else {
                        download(items)
                    }
                }
            }
            .onDrop(of: [.fileURL],
                    isTargeted: Binding(get: { dropTargeted }, set: { dropTargeted = $0 })) { providers in
                Self.loadFileURLs(providers) { urls in startUpload(urls, into: nil) }
                return true
            }
            .overlay {
                if dropTargeted {
                    RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor, lineWidth: 2).padding(2)
                }
            }
            .overlay {
                if session.entries.isEmpty && !session.busy {
                    Text("Ordner ist leer").font(.callout).foregroundStyle(.tertiary)
                }
            }

            Divider()
            HStack(spacing: 6) {
                Button { startUpload(app.selectedURLs, into: nil) } label: {
                    Label("Hochladen", systemImage: "arrow.up.circle")
                }
                .disabled(app.selectedURLs.isEmpty)
                .help("Die links ausgewählten Objekte in diesen Server-Ordner laden")
                Button { download(session.selectedEntries) } label: {
                    Label("Laden", systemImage: "arrow.down.circle")
                }
                .disabled(session.selection.isEmpty)
                .help("Auswahl in den aktiven Ordner (\(app.activeDirectory.lastPathComponent)) laden")
                Spacer(minLength: 0)
                Button { newFolder() } label: { Image(systemName: "folder.badge.plus") }
                    .help("Neuer Ordner auf dem Server")
                Button { confirmDelete = session.selectedEntries } label: { Image(systemName: "trash") }
                    .disabled(session.selection.isEmpty)
                    .help("Auf dem Server löschen")
            }
            .labelStyle(.titleAndIcon)
            .controlSize(.small)
            .buttonStyle(.borderless)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .disabled(session.busy)
        }
    }

    @ViewBuilder
    private func row(_ e: RemoteEntry) -> some View {
        let content = HStack(spacing: 6) {
            Image(nsImage: Self.icon(for: e)).resizable().frame(width: 16, height: 16)
            Text(e.name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            if let size = e.size {
                Text(Fmt.size(size)).font(.caption).foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .help("\(e.name)\n\(e.dateText)")
        if e.isDirectory {
            // Auf einen Server-Unterordner ablegen = dort hinein hochladen
            content
                .onDrop(of: [.fileURL], isTargeted: Binding(
                    get: { rowDropTarget == e.id },
                    set: { rowDropTarget = $0 ? e.id : (rowDropTarget == e.id ? nil : rowDropTarget) })) { providers in
                    let dir = RemoteClient.join(session.path, e.name)
                    Self.loadFileURLs(providers) { urls in startUpload(urls, into: dir) }
                    return true
                }
                .background {
                    if rowDropTarget == e.id {
                        RoundedRectangle(cornerRadius: 4).fill(Color.accentColor.opacity(0.25))
                            .padding(.horizontal, -4)
                    }
                }
        } else {
            content
        }
    }

    /// Ziehen eines Server-Eintrags nach links: Spozfinder lädt ihn dort hinein.
    /// Die Adresse ist nur für Spozfinder selbst sichtbar (andere Apps sehen nichts).
    private func dragProvider(for e: RemoteEntry) -> NSItemProvider {
        MainActor.assumeIsolated { RemoteDrag.began() }
        return RemoteDrag.provider(session.dragURL(for: e), name: e.name)
    }

    @ViewBuilder
    private func contextMenu(for items: [RemoteEntry]) -> some View {
        if !items.isEmpty {
            Button("In „\(app.activeDirectory.lastPathComponent)“ laden") { download(items) }
            if items.count == 1 {
                if items[0].isDirectory { Button("Öffnen") { session.open(items[0]) } }
                Button("Umbenennen …") { rename(items[0]) }
                Button("Adresse kopieren") { copy(session.addressString(for: items[0])) }
            }
            Divider()
            Button("Löschen …", role: .destructive) { confirmDelete = items }
        } else {
            Button("Neuer Ordner …") { newFolder() }
            Button("Neu laden") { session.reload() }
            Button("Adresse kopieren") { copy(session.addressString(for: nil)) }
        }
    }

    // MARK: Statuszeile

    @ViewBuilder
    private var statusBar: some View {
        if session.busy || !session.status.isEmpty || session.errorMessage != nil {
            Divider()
            HStack(spacing: 6) {
                if session.busy { ProgressView().controlSize(.mini) }
                if let err = session.errorMessage {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(err).font(.caption).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(session.status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if session.busy {
                    Button("Abbrechen") { session.cancel() }.controlSize(.mini)
                } else {
                    Button { session.errorMessage = nil; session.clearStatus() } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless).controlSize(.mini)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
        }
    }

    // MARK: Aktionen

    /// Gespeicherte Zugänge nur nach Mac-Passwort (bzw. Touch ID) öffnen.
    private func connect(_ s: RemoteServer) {
        RemoteUnlock.shared.run(reason: "die Verbindung zu „\(s.displayName)“ öffnen") {
            session.connect(s)
        }
    }

    private func edit(_ s: RemoteServer) {
        RemoteUnlock.shared.run(reason: "den Zugang „\(s.displayName)“ bearbeiten") {
            editing = s
        }
    }

    /// Holt die Dateipfade aus abgelegten Objekten (Finder, Spozfinder-Liste).
    private static func loadFileURLs(_ providers: [NSItemProvider], completion: @escaping @MainActor ([URL]) -> Void) {
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            _ = p.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                if let data, let u = URL(dataRepresentation: data, relativeTo: nil), u.isFileURL {
                    lock.lock(); urls.append(u); lock.unlock()
                }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            let result = urls
            MainActor.assumeIsolated { completion(result) }
        }
    }

    private func startUpload(_ urls: [URL], into dir: String?) {
        let local = urls.filter(\.isFileURL)
        guard !local.isEmpty else { return }
        Task {
            let conflicts = await session.conflicts(for: local, in: dir)
            if conflicts.isEmpty {
                session.upload(local, into: dir)
            } else {
                pendingUpload = PendingUpload(urls: local, dir: dir, conflicts: conflicts)
            }
        }
    }

    private func download(_ items: [RemoteEntry]) {
        guard !items.isEmpty else { return }
        let tab = app.activeTab
        session.download(items, to: app.activeDirectory) { tab.reload() }
    }

    private func newFolder() {
        app.sheet = .prompt(PromptRequest(title: "Neuer Ordner auf dem Server", initial: "Neuer Ordner",
                                          confirmTitle: "Erstellen") { name in
            session.makeFolder(named: name)
        })
    }

    private func rename(_ e: RemoteEntry) {
        app.sheet = .prompt(PromptRequest(title: "Umbenennen", message: "Neuer Name für „\(e.name)“:",
                                          initial: e.name, confirmTitle: "Umbenennen") { name in
            session.rename(e, to: name)
        })
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    private var deleteTitle: String {
        confirmDelete.count == 1 ? "„\(confirmDelete[0].name)“ auf dem Server löschen?"
                                 : "\(confirmDelete.count) Objekte auf dem Server löschen?"
    }

    private var replaceTitle: String {
        let n = pendingUpload?.conflicts.count ?? 0
        return n == 1 ? "Eine Datei mit diesem Namen gibt es auf dem Server schon. Ersetzen?"
                      : "\(n) Objekte gibt es auf dem Server schon. Ersetzen?"
    }

    private static func icon(for e: RemoteEntry) -> NSImage {
        if e.isDirectory { return NSWorkspace.shared.icon(for: .folder) }
        let ext = (e.name as NSString).pathExtension
        return NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data)
    }
}

struct PendingUpload {
    var urls: [URL]
    var dir: String?
    var conflicts: [String]
}

// MARK: - Server anlegen / bearbeiten

struct RemoteServerEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ViewState var server: RemoteServer
    let isNew: Bool
    var onSave: (RemoteServer) -> Void

    @ViewState private var password = ""
    @ViewState private var portText = ""

    init(server: RemoteServer, isNew: Bool, onSave: @escaping (RemoteServer) -> Void) {
        _server = .init(initialValue: server)
        self.isNew = isNew
        self.onSave = onSave
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isNew ? "Neuer Server" : "Server bearbeiten").font(.headline)
            Form {
                TextField("Name", text: $server.name, prompt: Text("z. B. Meine Webseite"))
                Picker("Protokoll", selection: $server.proto) {
                    ForEach(RemoteProtocol.allCases) { Text($0.title).tag($0) }
                }
                .onChange(of: server.proto) { old, new in
                    if Int(portText) == old.defaultPort || portText.isEmpty { portText = String(new.defaultPort) }
                }
                TextField("Server", text: $server.host, prompt: Text("ftp.beispiel.de"))
                TextField("Port", text: $portText)
                TextField("Benutzer", text: $server.user)
                SecureField("Passwort", text: $password,
                            prompt: Text(server.proto == .sftp ? "leer = SSH-Schlüssel" : ""))
                TextField("Startordner", text: $server.startPath, prompt: Text("optional, z. B. /html"))
                if server.proto == .ftps {
                    Toggle("Zertifikat nicht prüfen", isOn: $server.allowInsecureTLS)
                        .help("Nötig bei manchen Webhostern, deren Zertifikat nicht zur Serveradresse passt")
                }
                Toggle("Claude darf lesen", isOn: $server.claudeMayRead)
                    .help("Claude in Bertfinity darf Ordner auflisten und Dateien herunterladen – nie hochladen oder löschen. Jedes Mal mit Touch ID bzw. Mac-Passwort. Dateien mit Zugangsdaten (wp-config.php, .env, Schlüssel) bleiben gesperrt.")
            }
            .formStyle(.columns)
            Text("Das Passwort wird im macOS-Schlüsselbund gespeichert.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                if !isNew {
                    Button("Entfernen", role: .destructive) {
                        if RemoteSession.shared.server?.id == server.id { RemoteSession.shared.disconnect() }
                        RemoteServerStore.shared.delete(server)
                        dismiss()
                    }
                }
                Spacer()
                Button("Abbrechen", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Sichern und verbinden" : "Sichern", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(cleanHost.isEmpty || cleanHost.hasPrefix("-") || server.user.hasPrefix("-"))
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear {
            password = isNew ? "" : RemoteServerStore.shared.password(for: server)
            portText = String(server.port)
        }
    }

    /// Nimmt auch eingefügte Adressen wie „sftp://ftp.beispiel.de/“ an.
    private var cleanHost: String {
        var h = server.host.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["sftp://", "ftps://", "ftp://"] where h.lowercased().hasPrefix(prefix) {
            h = String(h.dropFirst(prefix.count))
        }
        if let slash = h.firstIndex(of: "/") { h = String(h[..<slash]) }
        return h
    }

    private func save() {
        var s = server
        s.host = cleanHost
        s.user = s.user.trimmingCharacters(in: .whitespaces)
        s.port = Int(portText.trimmingCharacters(in: .whitespaces)) ?? s.proto.defaultPort
        RemoteServerStore.shared.save(s, password: password)
        dismiss()
        if isNew {
            RemoteSession.shared.connect(s)
        } else {
            onSave(s)
        }
    }
}
