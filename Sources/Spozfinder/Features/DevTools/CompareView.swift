import SwiftUI
import CryptoKit

struct CompareView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    let left: URL
    let right: URL

    @ViewState private var a: URL?
    @ViewState private var b: URL?

    var body: some View {
        let l = a ?? left
        let r = b ?? right
        VStack(spacing: 0) {
            header(l, r)
            Divider()
            Group {
                let lDir = l.isBrowsableFolder
                let rDir = r.isBrowsableFolder
                if lDir && rDir {
                    FolderCompareView(left: l, right: r)
                } else if !lDir && !rDir {
                    FileCompareView(left: l, right: r)
                } else {
                    ContentUnavailableView("Nicht vergleichbar", systemImage: "rectangle.split.2x1.slash",
                                           description: Text("Bitte zwei Ordner oder zwei Dateien auswählen."))
                }
            }
            .id("\(l.path)|\(r.path)")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                Spacer()
                Button("Schließen") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(10)
        }
        .frame(minWidth: 860, idealWidth: 1000, minHeight: 520, idealHeight: 650)
    }

    private func header(_ l: URL, _ r: URL) -> some View {
        HStack(spacing: 8) {
            pathLabel(l)
            Button {
                let old = l
                a = r
                b = old
            } label: { Image(systemName: "arrow.left.arrow.right") }
                .help("Seiten tauschen")
            pathLabel(r)
        }
        .padding(10)
    }

    private func pathLabel(_ u: URL) -> some View {
        HStack(spacing: 6) {
            Image(nsImage: IconCache.shared.icon(for: u)).resizable().frame(width: 18, height: 18)
            Text((u.path as NSString).abbreviatingWithTildeInPath)
                .lineLimit(1).truncationMode(.middle)
                .font(.callout)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
    }
}

// MARK: - Ordnervergleich

enum CompareStatus: Int, CaseIterable, Identifiable {
    case onlyLeft, onlyRight, different, same
    var id: Int { rawValue }
    var title: String {
        switch self { case .onlyLeft: "Nur links"; case .onlyRight: "Nur rechts"; case .different: "Unterschiedlich"; case .same: "Gleich" }
    }
    var icon: String {
        switch self { case .onlyLeft: "arrow.left.square.fill"; case .onlyRight: "arrow.right.square.fill"; case .different: "exclamationmark.square.fill"; case .same: "checkmark.square.fill" }
    }
    var color: Color {
        switch self { case .onlyLeft: .blue; case .onlyRight: .purple; case .different: .orange; case .same: .green }
    }
}

struct CompareFileInfo: Sendable {
    var size: Int64
    var date: Date
    var isDir: Bool
}

struct CompareEntry: Identifiable, Sendable {
    var id: String { rel }
    let rel: String
    let status: CompareStatus
    let left: CompareFileInfo?
    let right: CompareFileInfo?
    var isDir: Bool { left?.isDir ?? right?.isDir ?? false }
    /// +1 = links neuer, -1 = rechts neuer, 0 = gleich/unbekannt
    var newer: Int {
        guard let l = left, let r = right else { return 0 }
        if l.date.timeIntervalSince(r.date) > 2 { return 1 }
        if r.date.timeIntervalSince(l.date) > 2 { return -1 }
        return 0
    }
}

enum FolderComparer {
    static func scan(_ root: URL, includeHidden: Bool) -> [String: CompareFileInfo] {
        var result: [String: CompareFileInfo] = [:]
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey]
        var opts: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if !includeHidden { opts.insert(.skipsHiddenFiles) }
        guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: opts) else { return [:] }
        let rootPath = root.standardizedFileURL.path
        let rootLen = rootPath.hasSuffix("/") ? rootPath.count : rootPath.count + 1
        for case let url as URL in en {
            if Task.isCancelled { break }
            let v = try? url.resourceValues(forKeys: Set(keys))
            let path = url.standardizedFileURL.path
            guard path.count > rootLen else { continue }
            let rel = String(path.dropFirst(rootLen))
            let isDir = (v?.isDirectory ?? false) && !(v?.isPackage ?? false)
            result[rel] = CompareFileInfo(size: Int64(v?.fileSize ?? 0), date: v?.contentModificationDate ?? .distantPast, isDir: isDir)
        }
        return result
    }

    static func compare(left: URL, right: URL, includeHidden: Bool, byContent: Bool) -> [CompareEntry] {
        let l = scan(left, includeHidden: includeHidden)
        let r = scan(right, includeHidden: includeHidden)
        var entries: [CompareEntry] = []
        var skipPrefixes: [String] = []
        let all = Set(l.keys).union(r.keys).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        for rel in all {
            if Task.isCancelled { return [] }
            if skipPrefixes.contains(where: { rel.hasPrefix($0) }) { continue }
            let li = l[rel], ri = r[rel]
            switch (li, ri) {
            case let (li?, nil):
                entries.append(CompareEntry(rel: rel, status: .onlyLeft, left: li, right: nil))
                if li.isDir { skipPrefixes.append(rel + "/") }
            case let (nil, ri?):
                entries.append(CompareEntry(rel: rel, status: .onlyRight, left: nil, right: ri))
                if ri.isDir { skipPrefixes.append(rel + "/") }
            case let (li?, ri?):
                if li.isDir && ri.isDir { continue }
                if li.isDir != ri.isDir {
                    entries.append(CompareEntry(rel: rel, status: .different, left: li, right: ri))
                    if li.isDir || ri.isDir { skipPrefixes.append(rel + "/") }
                    continue
                }
                let status: CompareStatus
                if li.size != ri.size {
                    status = .different
                } else if byContent {
                    let h1 = FileHasher.sha256(left.appendingPathComponent(rel))
                    let h2 = FileHasher.sha256(right.appendingPathComponent(rel))
                    status = (h1 != nil && h1 == h2) ? .same : .different
                } else {
                    status = abs(li.date.timeIntervalSince(ri.date)) <= 2 ? .same : .different
                }
                entries.append(CompareEntry(rel: rel, status: status, left: li, right: ri))
            default: break
            }
        }
        return entries
    }
}

enum FileHasher {
    static func sha256(_ url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256()
        while true {
            let chunk = autoreleasepool { h.readData(ofLength: 1 << 20) }
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

private struct FolderCompareView: View {
    @Environment(AppState.self) private var app
    let left: URL
    let right: URL

    @ViewState private var entries: [CompareEntry] = []
    @ViewState private var loading = false
    @ViewState private var visible: Set<CompareStatus> = [.onlyLeft, .onlyRight, .different]
    @ViewState private var includeHidden = false
    @ViewState private var byContent = false
    @ViewState private var filter = ""
    @ViewState private var selection: Set<String> = []
    @ViewState private var scanTask: Task<Void, Never>?

    private var shown: [CompareEntry] {
        entries.filter { visible.contains($0.status) && (filter.isEmpty || $0.rel.localizedCaseInsensitiveContains(filter)) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                ForEach(CompareStatus.allCases) { s in
                    Toggle(isOn: Binding(get: { visible.contains(s) }, set: { on in
                        if on { visible.insert(s) } else { visible.remove(s) }
                    })) {
                        Label("\(s.title) (\(entries.filter { $0.status == s }.count))", systemImage: s.icon)
                            .foregroundStyle(s.color)
                    }
                    .toggleStyle(.checkbox)
                }
                Spacer()
                Toggle("Unsichtbare", isOn: $includeHidden).toggleStyle(.checkbox)
                Toggle("Inhalt vergleichen (Hash)", isOn: $byContent).toggleStyle(.checkbox)
                TextField("Filter", text: $filter).textFieldStyle(.roundedBorder).frame(width: 140)
                Button { rescan() } label: { Image(systemName: "arrow.clockwise") }.help("Neu vergleichen")
            }
            .font(.callout)
            .padding(.horizontal, 10).padding(.vertical, 6)
            Divider()

            ZStack {
                Table(shown, selection: $selection) {
                    TableColumn("") { e in
                        Image(systemName: e.status.icon).foregroundStyle(e.status.color).help(e.status.title)
                    }
                    .width(22)
                    TableColumn("Pfad") { e in
                        HStack(spacing: 4) {
                            Image(systemName: e.isDir ? "folder" : "doc").foregroundStyle(.secondary)
                            Text(e.rel).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    .width(min: 200, ideal: 360)
                    TableColumn("Links") { e in infoText(e.left, newer: e.newer == 1) }
                        .width(min: 140, ideal: 190)
                    TableColumn("Rechts") { e in infoText(e.right, newer: e.newer == -1) }
                        .width(min: 140, ideal: 190)
                    TableColumn("Aktionen") { e in
                        HStack(spacing: 6) {
                            Button { copy([e], toRight: false) } label: { Image(systemName: "arrow.left") }
                                .disabled(e.right == nil || e.status == .same)
                                .help("← nach links kopieren")
                            Button { copy([e], toRight: true) } label: { Image(systemName: "arrow.right") }
                                .disabled(e.left == nil || e.status == .same)
                                .help("→ nach rechts kopieren")
                            if e.status == .different && !e.isDir {
                                Button { compareFiles(e) } label: { Image(systemName: "text.magnifyingglass") }
                                    .help("Dateien vergleichen")
                            }
                        }
                        .buttonStyle(.borderless)
                    }
                    .width(90)
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    let sel = entries.filter { ids.contains($0.rel) }
                    Button("→ Nach rechts kopieren") { copy(sel.filter { $0.left != nil }, toRight: true) }
                    Button("← Nach links kopieren") { copy(sel.filter { $0.right != nil }, toRight: false) }
                    Divider()
                    if let e = sel.first, sel.count == 1 {
                        if e.left != nil { Button("Links im Finder zeigen") { app.revealInFinder([left.appendingPathComponent(e.rel)]) } }
                        if e.right != nil { Button("Rechts im Finder zeigen") { app.revealInFinder([right.appendingPathComponent(e.rel)]) } }
                    }
                }
                if loading {
                    ProgressView("Vergleiche …").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                } else if entries.isEmpty {
                    Text("Keine Dateien gefunden").foregroundStyle(.secondary)
                } else if shown.isEmpty {
                    Text(visible.contains(.same) ? "Keine Treffer" : "Keine Unterschiede 🎉").foregroundStyle(.secondary)
                }
            }

            Divider()
            HStack {
                let toRight = entries.filter { $0.status == .onlyLeft || ($0.status == .different && $0.newer == 1) }
                let toLeft = entries.filter { $0.status == .onlyRight || ($0.status == .different && $0.newer == -1) }
                Button("← Alle neueren synchronisieren (\(toLeft.count))") { copy(toLeft, toRight: false) }
                    .disabled(toLeft.isEmpty)
                Spacer()
                if !selection.isEmpty { Text("\(selection.count) ausgewählt").foregroundStyle(.secondary) }
                Spacer()
                Button("Alle neueren synchronisieren → (\(toRight.count))") { copy(toRight, toRight: true) }
                    .disabled(toRight.isEmpty)
            }
            .padding(.horizontal, 10).padding(.top, 8)
        }
        .onAppear { rescan() }
        .onChange(of: includeHidden) { rescan() }
        .onChange(of: byContent) { rescan() }
        .onChange(of: app.fileOps.activeCount) {
            if app.fileOps.activeCount == 0 { rescan() }
        }
        .onDisappear { scanTask?.cancel() }
    }

    private func infoText(_ i: CompareFileInfo?, newer: Bool) -> some View {
        Group {
            if let i {
                HStack(spacing: 4) {
                    if !i.isDir { Text(Fmt.size(i.size)).monospacedDigit() }
                    Text(Fmt.date(i.date)).foregroundStyle(newer ? Color.orange : .secondary)
                    if newer { Image(systemName: "star.fill").font(.caption2).foregroundStyle(.orange).help("Neuer") }
                }
                .font(.caption)
            } else {
                Text("—").foregroundStyle(.tertiary)
            }
        }
    }

    private func rescan() {
        scanTask?.cancel()
        loading = true
        let l = left, r = right, hidden = includeHidden, content = byContent
        scanTask = Task {
            let result = await Task.detached(priority: .userInitiated) {
                FolderComparer.compare(left: l, right: r, includeHidden: hidden, byContent: content)
            }.value
            guard !Task.isCancelled else { return }
            entries = result
            selection = selection.filter { id in result.contains { $0.rel == id } }
            loading = false
        }
    }

    private func copy(_ list: [CompareEntry], toRight: Bool) {
        let srcRoot = toRight ? left : right
        let dstRoot = toRight ? right : left
        // Nach Zielordner gruppieren
        var groups: [URL: [URL]] = [:]
        for e in list {
            guard (toRight ? e.left : e.right) != nil else { continue }
            let src = srcRoot.appendingPathComponent(e.rel)
            let parentRel = (e.rel as NSString).deletingLastPathComponent
            let dstDir = parentRel.isEmpty ? dstRoot : dstRoot.appendingPathComponent(parentRel, isDirectory: true)
            groups[dstDir, default: []].append(src)
        }
        for (dir, srcs) in groups {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            app.fileOps.copy(srcs, to: dir)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { rescan() }
    }

    private func compareFiles(_ e: CompareEntry) {
        app.sheet = nil
        let l = left.appendingPathComponent(e.rel), r = right.appendingPathComponent(e.rel)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { app.sheet = .compare(l, r) }
    }
}

// MARK: - Dateivergleich

enum DiffKind { case same, added, removed, changed }

struct DiffRow: Identifiable {
    let id: Int
    let leftNo: Int?
    let left: String?
    let rightNo: Int?
    let right: String?
    let kind: DiffKind
}

enum TextDiff {
    static func loadText(_ url: URL) -> String? {
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= 10 * 1024 * 1024,
              let data = try? Data(contentsOf: url) else { return nil }
        if data.prefix(8192).contains(0) { return nil }
        if let s = String(data: data, encoding: .utf8) { return s }
        var enc: String.Encoding = .utf8
        if let s = try? String(contentsOf: url, usedEncoding: &enc) { return s }
        return String(data: data, encoding: .isoLatin1)
    }

    static func lines(_ s: String) -> [String] {
        var l = s.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        if l.last == "" { l.removeLast() }
        return l
    }

    static func diff(_ a: [String], _ b: [String]) -> [DiffRow] {
        let d = b.difference(from: a)
        var removed = Set<Int>()
        var inserted = Set<Int>()
        for c in d {
            switch c {
            case .remove(let o, _, _): removed.insert(o)
            case .insert(let o, _, _): inserted.insert(o)
            }
        }
        var rows: [DiffRow] = []
        var i = 0, j = 0
        while i < a.count || j < b.count {
            let rem = i < a.count && removed.contains(i)
            let ins = j < b.count && inserted.contains(j)
            if rem && ins {
                rows.append(DiffRow(id: rows.count, leftNo: i + 1, left: a[i], rightNo: j + 1, right: b[j], kind: .changed))
                i += 1; j += 1
            } else if rem {
                rows.append(DiffRow(id: rows.count, leftNo: i + 1, left: a[i], rightNo: nil, right: nil, kind: .removed))
                i += 1
            } else if ins {
                rows.append(DiffRow(id: rows.count, leftNo: nil, left: nil, rightNo: j + 1, right: b[j], kind: .added))
                j += 1
            } else if i < a.count && j < b.count {
                rows.append(DiffRow(id: rows.count, leftNo: i + 1, left: a[i], rightNo: j + 1, right: b[j], kind: .same))
                i += 1; j += 1
            } else {
                break
            }
        }
        return rows
    }
}

private struct FileCompareView: View {
    let left: URL
    let right: URL

    private enum Result {
        case text([DiffRow], blocks: [Int])
        case binary(lSize: Int64, rSize: Int64, lHash: String, rHash: String)
        case error(String)
    }

    @ViewState private var result: Result?
    @ViewState private var currentBlock = -1
    @ViewState private var hideSame = false

    var body: some View {
        Group {
            switch result {
            case nil:
                ProgressView("Vergleiche …").frame(maxWidth: .infinity, maxHeight: .infinity)
            case .error(let msg):
                ContentUnavailableView("Fehler", systemImage: "exclamationmark.triangle", description: Text(msg))
            case let .binary(ls, rs, lh, rh):
                binaryView(ls, rs, lh, rh)
            case let .text(rows, blocks):
                textView(rows, blocks: blocks)
            }
        }
        .task { await load() }
    }

    private func load() async {
        let l = left, r = right
        let res: Result = await Task.detached(priority: .userInitiated) {
            if let ta = TextDiff.loadText(l), let tb = TextDiff.loadText(r) {
                let rows = TextDiff.diff(TextDiff.lines(ta), TextDiff.lines(tb))
                var blocks: [Int] = []
                for (k, row) in rows.enumerated() where row.kind != .same {
                    if k == 0 || rows[k - 1].kind == .same { blocks.append(k) }
                }
                return .text(rows, blocks: blocks)
            }
            func size(_ u: URL) -> Int64 { Int64((try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
            guard let h1 = FileHasher.sha256(l), let h2 = FileHasher.sha256(r) else {
                return .error("Dateien konnten nicht gelesen werden.")
            }
            return .binary(lSize: size(l), rSize: size(r), lHash: h1, rHash: h2)
        }.value
        result = res
    }

    private func binaryView(_ ls: Int64, _ rs: Int64, _ lh: String, _ rh: String) -> some View {
        let same = lh == rh
        return VStack(spacing: 16) {
            Image(systemName: same ? "checkmark.seal.fill" : "xmark.seal.fill")
                .font(.system(size: 48))
                .foregroundStyle(same ? .green : .orange)
            Text(same ? "Die Dateien sind identisch" : "Die Dateien sind verschieden").font(.title2)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                GridRow { Text(""); Text("Größe").bold(); Text("SHA-256").bold() }
                GridRow { Text("Links").bold(); Text(Fmt.size(ls)); Text(lh).font(.caption.monospaced()).textSelection(.enabled) }
                GridRow { Text("Rechts").bold(); Text(Fmt.size(rs)); Text(rh).font(.caption.monospaced()).textSelection(.enabled) }
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func textView(_ rows: [DiffRow], blocks: [Int]) -> some View {
        let added = rows.filter { $0.kind == .added }.count
        let removed = rows.filter { $0.kind == .removed }.count
        let changed = rows.filter { $0.kind == .changed }.count
        let display = hideSame ? rows.filter { $0.kind != .same } : rows
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                if blocks.isEmpty {
                    Label("Inhalt identisch", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Text("\(blocks.count) Unterschiede").bold()
                    Text("+\(added)").foregroundStyle(.green)
                    Text("−\(removed)").foregroundStyle(.red)
                    Text("~\(changed)").foregroundStyle(.orange)
                }
                Spacer()
                Toggle("Nur Unterschiede", isOn: $hideSame).toggleStyle(.checkbox)
                Button { currentBlock = max(0, currentBlock - 1) } label: { Label("Vorheriger", systemImage: "chevron.up") }
                    .disabled(blocks.isEmpty || currentBlock <= 0)
                    .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                Button { currentBlock = min(blocks.count - 1, currentBlock + 1) } label: { Label("Nächster Unterschied", systemImage: "chevron.down") }
                    .disabled(blocks.isEmpty || currentBlock >= blocks.count - 1)
                    .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            }
            .font(.callout)
            .padding(.horizontal, 10).padding(.vertical, 6)
            Divider()
            ScrollViewReader { proxy in
                ScrollView([.vertical]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(display) { row in
                            DiffRowView(row: row, highlighted: blocks.indices.contains(currentBlock) && blocks[currentBlock] == row.id)
                                .id(row.id)
                        }
                    }
                }
                .onChange(of: currentBlock) {
                    guard blocks.indices.contains(currentBlock) else { return }
                    withAnimation { proxy.scrollTo(blocks[currentBlock], anchor: .top) }
                }
            }
        }
    }
}

private struct DiffRowView: View {
    let row: DiffRow
    let highlighted: Bool

    var body: some View {
        HStack(spacing: 0) {
            side(no: row.leftNo, text: row.left, bg: leftColor)
            Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1)
            side(no: row.rightNo, text: row.right, bg: rightColor)
        }
        .font(.system(size: 11.5, design: .monospaced))
        .overlay(alignment: .leading) {
            if highlighted { Rectangle().fill(Color.accentColor).frame(width: 3) }
        }
    }

    private var leftColor: Color {
        switch row.kind { case .removed: .red.opacity(0.18); case .changed: .orange.opacity(0.18); case .added: .gray.opacity(0.08); case .same: .clear }
    }
    private var rightColor: Color {
        switch row.kind { case .added: .green.opacity(0.18); case .changed: .orange.opacity(0.18); case .removed: .gray.opacity(0.08); case .same: .clear }
    }

    private func side(no: Int?, text: String?, bg: Color) -> some View {
        HStack(spacing: 6) {
            Text(no.map(String.init) ?? "")
                .foregroundStyle(.tertiary)
                .frame(width: 44, alignment: .trailing)
            Text(text.map { $0.replacingOccurrences(of: "\t", with: "    ") } ?? "")
                .lineLimit(1)
                .truncationMode(.tail)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(bg)
    }
}
