import SwiftUI
import Quartz
import UniformTypeIdentifiers

/// Rechte Seitenleiste: Vorschau + Informationen zur Auswahl (oder zum aktuellen Ordner).
struct InspectorView: View {
    @Environment(AppState.self) private var app

    @AppStorage("insp.remote") private var remoteOpen = true

    var body: some View {
        Group {
            if remoteOpen {
                // Server-Bereich unten, Grenze mit der Maus verschiebbar
                VSplitView {
                    selectionInfo.frame(minHeight: 120)
                    RemotePanelView().frame(minHeight: 240, idealHeight: 340)
                }
            } else {
                VStack(spacing: 0) {
                    selectionInfo
                    Divider()
                    RemotePanelView()
                }
            }
        }
        .onChange(of: app.selectedURLs) {
            QuickLookPanel.shared.update(urls: app.selectedURLs)
        }
    }

    private var selectionInfo: some View {
        let items = app.selectedItems
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if items.count > 1 {
                    MultiSelectionSummary(items: items)
                } else {
                    let url = items.first?.url ?? app.activeDirectory
                    SingleItemInspector(url: url)
                        .id(url)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Quick-Look-Vorschau

struct QuickLookPreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let v = QLPreviewView(frame: .zero, style: .normal)!
        v.autostarts = false
        v.shouldCloseWithWindow = false
        v.previewItem = url as NSURL
        return v
    }

    func updateNSView(_ v: QLPreviewView, context: Context) {
        if (v.previewItem as? NSURL) as URL? != url {
            v.previewItem = url as NSURL
        }
    }

    static func dismantleNSView(_ v: QLPreviewView, coordinator: ()) {
        v.close()
    }
}

// MARK: - Einzelnes Objekt

private struct BasicInfo: Sendable {
    var name = ""
    var kind = ""
    var isDirectory = false
    var isPackage = false
    var size: Int64?
    var created: Date?
    var modified: Date?
    var accessed: Date?
    var owner = ""
    var group = ""
    var permissions: Int = 0
    var tags: [String] = []
    var childCount: Int?
    var defaultApp: URL?
    var contentType: UTType?

    static func load(_ url: URL) -> BasicInfo {
        var b = BasicInfo()
        let keys: Set<URLResourceKey> = [.nameKey, .localizedTypeDescriptionKey, .isDirectoryKey, .isPackageKey,
                                         .totalFileSizeKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey,
                                         .contentAccessDateKey, .tagNamesKey, .contentTypeKey]
        let v = try? url.resourceValues(forKeys: keys)
        b.name = v?.name ?? url.lastPathComponent
        b.kind = v?.localizedTypeDescription ?? ""
        b.isDirectory = v?.isDirectory ?? false
        b.isPackage = v?.isPackage ?? false
        b.size = (v?.totalFileSize ?? v?.fileSize).map(Int64.init)
        b.created = v?.creationDate
        b.modified = v?.contentModificationDate
        b.accessed = v?.contentAccessDate
        b.tags = v?.tagNames ?? []
        b.contentType = v?.contentType
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) {
            b.owner = attrs[.ownerAccountName] as? String ?? ""
            b.group = attrs[.groupOwnerAccountName] as? String ?? ""
            b.permissions = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        }
        if b.isDirectory && !b.isPackage {
            b.childCount = (try? FileManager.default.contentsOfDirectory(atPath: url.path))?.count
        }
        if !b.isDirectory || b.isPackage {
            b.defaultApp = NSWorkspace.shared.urlForApplication(toOpen: url)
        }
        return b
    }
}

struct SingleItemInspector: View {
    @Environment(AppState.self) private var app
    let url: URL

    @ViewState private var info: BasicInfo?
    @ViewState private var media: [(String, String)] = []
    @AppStorage("insp.general") private var openGeneral = true
    @AppStorage("insp.perms") private var openPerms = false
    @AppStorage("insp.tags") private var openTags = true
    @AppStorage("insp.media") private var openMedia = true
    @AppStorage("insp.hash") private var openHash = false
    @AppStorage("insp.preview") private var showPreview = true

    /// Ordner bekommen keine große Vorschau – Quick Look zeigt dort nur ein riesiges Ordnersymbol.
    private var isPlainFolder: Bool {
        let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return (v?.isDirectory ?? false) && !(v?.isPackage ?? false)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showPreview && !isPlainFolder {
                QuickLookPreview(url: url)
                    .frame(height: 220)
                    .frame(maxWidth: .infinity)
                    .clipShape(.rect(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(.separator))
            }

            HStack(spacing: 8) {
                Image(nsImage: IconCache.shared.icon(for: url))
                    .resizable().frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(info?.name ?? url.lastPathComponent)
                        .font(.headline).lineLimit(2).textSelection(.enabled)
                    Text(info?.kind ?? "").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if !isPlainFolder {
                    Button { showPreview.toggle() } label: {
                        Image(systemName: showPreview ? "eye" : "eye.slash")
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Vorschau ein/aus")
                }
            }

            if let info {
                DisclosureGroup("Allgemein", isExpanded: $openGeneral) { general(info) }
                DisclosureGroup("Rechte", isExpanded: $openPerms) {
                    PermissionsEditor(url: url, owner: info.owner, group: info.group, initial: info.permissions)
                }
                DisclosureGroup("Tags", isExpanded: $openTags) { tags(info) }
                if !media.isEmpty {
                    DisclosureGroup("Medien-Infos", isExpanded: $openMedia) {
                        InfoGrid(rows: media)
                    }
                }
                if !info.isDirectory {
                    DisclosureGroup("Prüfsummen", isExpanded: $openHash) {
                        ChecksumSection(url: url)
                    }
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: url) {
            let u = url
            let loaded = await Task.detached(priority: .userInitiated) { BasicInfo.load(u) }.value
            info = loaded
            if loaded.isDirectory && !loaded.isPackage { app.folderSizes.request(u) }
            media = await MediaInfo.load(u, type: loaded.contentType, size: loaded.size ?? 0, isDirectory: loaded.isDirectory)
        }
    }

    @ViewBuilder private func general(_ info: BasicInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            InfoGrid(rows: [
                ("Art", info.kind),
                ("Größe", sizeText(info)),
            ] + (info.childCount.map { [("Inhalt", "\($0) Objekte")] } ?? []) + [
                ("Erstellt", info.created.map(Fmt.date) ?? "–"),
                ("Geändert", info.modified.map(Fmt.date) ?? "–"),
                ("Geöffnet", info.accessed.map(Fmt.date) ?? "–"),
            ])
            Text("Pfad").font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .top) {
                Text(url.path)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button { app.copyPaths([url]) } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.borderless).help("Pfad kopieren")
            }
            if let appURL = info.defaultApp {
                Text("Öffnen mit").font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Image(nsImage: IconCache.shared.icon(for: appURL)).resizable().frame(width: 18, height: 18)
                    Text(appURL.deletingPathExtension().lastPathComponent).font(.callout)
                    Spacer()
                    Button("Öffnen") { NSWorkspace.shared.open(url) }.controlSize(.small)
                }
            }
        }
        .padding(.top, 4)
    }

    private func sizeText(_ info: BasicInfo) -> String {
        if info.isDirectory {
            if let s = app.folderSizes.sizes[url] { return Fmt.size(s) }
            return app.folderSizes.inProgress.contains(url) ? "Wird berechnet …" : "–"
        }
        guard let s = info.size else { return "–" }
        return "\(Fmt.size(s)) (\(s.formatted()) Byte)"
    }

    @ViewBuilder private func tags(_ info: BasicInfo) -> some View {
        HStack(spacing: 8) {
            ForEach(FinderTag.allCases) { tag in
                let active = info.tags.contains(tag.rawValue)
                Button {
                    app.setTag(tag.rawValue, on: [url])
                    var t = info.tags
                    if let i = t.firstIndex(of: tag.rawValue) { t.remove(at: i) } else { t.append(tag.rawValue) }
                    self.info?.tags = t
                } label: {
                    ZStack {
                        Circle().fill(Color(nsColor: tag.color)).frame(width: 16, height: 16)
                        if active {
                            Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                        }
                    }
                }
                .buttonStyle(.plain)
                .help(tag.rawValue)
            }
        }
        .padding(.top, 4)
        let others = info.tags.filter { FinderTag(rawValue: $0) == nil }
        if !others.isEmpty {
            Text(others.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Zweispaltige Schlüssel/Wert-Tabelle
struct InfoGrid: View {
    let rows: [(String, String)]
    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                GridRow {
                    Text(row.0).foregroundStyle(.secondary)
                        .gridColumnAlignment(.trailing)
                    Text(row.1).textSelection(.enabled)
                        .lineLimit(3)
                }
                .font(.caption)
            }
        }
        .padding(.top, 4)
    }
}

// MARK: - Rechte

struct PermissionsEditor: View {
    let url: URL
    let owner: String
    let group: String
    let initial: Int
    @ViewState private var mode: Int = 0
    @ViewState private var loaded = false

    private let classes = [("Besitzer", 6), ("Gruppe", 3), ("Andere", 0)]
    private let bits = [("Lesen", 4), ("Schreiben", 2), ("Ausführen", 1)]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            InfoGrid(rows: [("Besitzer", owner), ("Gruppe", group), ("Oktal", String(format: "%03o", mode & 0o777))])
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                GridRow {
                    Text("")
                    ForEach(bits, id: \.1) { Text($0.0).font(.caption2).foregroundStyle(.secondary) }
                }
                ForEach(classes, id: \.1) { cls in
                    GridRow {
                        Text(cls.0).font(.caption)
                        ForEach(bits, id: \.1) { bit in
                            let mask = bit.1 << cls.1
                            Toggle("", isOn: Binding(
                                get: { mode & mask != 0 },
                                set: { on in apply(on ? mode | mask : mode & ~mask) }))
                            .labelsHidden()
                            .toggleStyle(.checkbox)
                        }
                    }
                }
            }
        }
        .padding(.top, 4)
        .onAppear { if !loaded { mode = initial; loaded = true } }
    }

    private func apply(_ newMode: Int) {
        do {
            try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: newMode)], ofItemAtPath: url.path)
            mode = newMode
        } catch {
            NSSound.beep()
        }
    }
}

// MARK: - Mehrfachauswahl

struct MultiSelectionSummary: View {
    @Environment(AppState.self) private var app
    let items: [FileItem]
    @ViewState private var total: Int64?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: -14) {
                ForEach(items.prefix(5)) { item in
                    Image(nsImage: IconCache.shared.icon(for: item.url))
                        .resizable().frame(width: 40, height: 40)
                        .shadow(radius: 1)
                }
            }
            Text("\(items.count) Objekte ausgewählt").font(.headline)

            let folders = items.filter(\.isFolder).count
            InfoGrid(rows: [
                ("Dateien", "\(items.count - folders)"),
                ("Ordner", "\(folders)"),
                ("Gesamt", total.map(Fmt.size) ?? "Wird berechnet …"),
            ])

            Divider()
            Text("Arten").font(.caption).foregroundStyle(.secondary)
            let kinds = Dictionary(grouping: items, by: \.kind).map { ($0.key, $0.value.count) }
                .sorted { $0.1 > $1.1 }
            InfoGrid(rows: kinds.map { ($0.1.formatted(), $0.0) })

            Divider()
            Text("Tags für alle").font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                ForEach(FinderTag.allCases) { tag in
                    Button { app.setTag(tag.rawValue, on: items.map(\.url)) } label: {
                        Circle().fill(Color(nsColor: tag.color)).frame(width: 16, height: 16)
                    }
                    .buttonStyle(.plain).help("\(tag.rawValue) umschalten")
                }
            }

            Divider()
            ForEach(items.prefix(30)) { item in
                HStack(spacing: 6) {
                    Image(nsImage: IconCache.shared.icon(for: item.url)).resizable().frame(width: 14, height: 14)
                    Text(item.name).font(.caption).lineLimit(1).truncationMode(.middle)
                }
            }
            if items.count > 30 {
                Text("… und \(items.count - 30) weitere").font(.caption).foregroundStyle(.secondary)
            }
        }
        .task(id: items.map(\.url)) {
            total = nil
            var sum: Int64 = 0
            for item in items {
                if Task.isCancelled { return }
                if item.isDirectory {
                    sum += await app.folderSizes.computeSize(item.url)
                } else {
                    sum += item.size ?? 0
                }
            }
            total = sum
        }
    }
}
