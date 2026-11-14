import SwiftUI

@MainActor @Observable
final class DiskUsageModel {
    let rootURL: URL
    private(set) var root: DUNode?
    var current: DUNode?
    private(set) var scanning = false
    private(set) var scanned = 0
    private(set) var version = 0
    var selectedID: String?

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var poll: Task<Void, Never>?

    init(rootURL: URL) { self.rootURL = rootURL }

    func scan() {
        cancel()
        scanning = true
        scanned = 0
        root = nil
        current = nil
        let counter = ScanCounter()
        let url = rootURL
        let job = Task.detached(priority: .userInitiated) { DiskUsageScanner.scan(url, counter: counter) }
        poll = Task { [weak self] in
            while !Task.isCancelled {
                self?.scanned = counter.value
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        task = Task { [weak self] in
            let node = await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
            guard let self else { return }
            self.poll?.cancel()
            self.scanned = counter.value
            self.scanning = false
            guard !Task.isCancelled else { return }
            self.root = node
            self.current = node
            self.version += 1
        }
    }

    func cancel() {
        task?.cancel()
        poll?.cancel()
        scanning = false
    }

    func zoom(into node: DUNode) {
        guard node.isDirectory, !node.children.isEmpty else { return }
        current = node
        selectedID = nil
    }

    func remove(_ node: DUNode) {
        node.removeFromParent()
        if selectedID == node.url.path { selectedID = nil }
        version += 1
    }
}

struct DiskUsageView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    let root: URL

    @ViewState private var model: DiskUsageModel?
    @ViewState private var hoverText = ""
    @ViewState private var volumeInfo: (free: Int64, total: Int64)?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let model, let current = model.current {
                HSplitView {
                    TreemapView(node: current, version: model.version, selectedID: model.selectedID,
                                hoverText: $hoverText,
                                onSelect: { model.selectedID = $0 },
                                onZoom: { model.zoom(into: $0) })
                        .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                    childList(model, current)
                        .frame(minWidth: 280, idealWidth: 330, maxWidth: 480)
                }
            } else if let model, model.scanning {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("\(model.scanned.formatted()) Dateien gescannt …").monospacedDigit()
                    Text(root.path).font(.caption).foregroundStyle(.secondary)
                    Button("Abbrechen") { model.cancel() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label("Kein Ergebnis", systemImage: "chart.pie")
                } actions: {
                    Button("Scannen") { model?.scan() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            footer
        }
        .frame(minWidth: 900, idealWidth: 1000, minHeight: 600, idealHeight: 680)
        .onAppear {
            if model == nil {
                let m = DiskUsageModel(rootURL: root)
                model = m
                m.scan()
            }
            let v = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
            if let free = v?.volumeAvailableCapacityForImportantUsage, let total = v?.volumeTotalCapacity {
                volumeInfo = (free, Int64(total))
            }
        }
        .onDisappear { model?.cancel() }
    }

    // MARK: Kopf mit Breadcrumb

    private var header: some View {
        HStack(spacing: 4) {
            Image(systemName: "chart.pie.fill").foregroundStyle(Color.accentColor)
            Text("Speicherplatz-Analyse").font(.headline)
            Divider().frame(height: 16).padding(.horizontal, 6)
            if let model, let current = model.current {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        ForEach(Array(current.ancestors.enumerated()), id: \.offset) { idx, node in
                            if idx > 0 { Image(systemName: "chevron.right").font(.system(size: 8)).foregroundStyle(.tertiary) }
                            Button(node.name) { model.current = node; model.selectedID = nil }
                                .buttonStyle(.plain)
                                .fontWeight(node === current ? .semibold : .regular)
                        }
                    }
                }
            }
            Spacer()
            if let model, model.current?.parent != nil {
                Button { if let p = model.current?.parent { model.current = p } } label: {
                    Label("Zurück", systemImage: "arrow.up")
                }
            }
            Button { model?.scan() } label: { Label("Neu scannen", systemImage: "arrow.clockwise") }
                .disabled(model?.scanning ?? true)
            Button("Fertig") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .padding(10)
    }

    // MARK: Liste

    private func childList(_ model: DiskUsageModel, _ current: DUNode) -> some View {
        let rows = DUDisplay.children(of: current)
        let total = max(current.size, 1)
        let selectedNode = rows.first { $0.id == model.selectedID }?.node
        return VStack(spacing: 0) {
            List(selection: Binding(get: { model.selectedID }, set: { model.selectedID = $0 })) {
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            if let n = row.node {
                                Image(nsImage: IconCache.shared.icon(for: n.url)).resizable().frame(width: 16, height: 16)
                            } else {
                                Image(systemName: "ellipsis.circle").frame(width: 16, height: 16)
                            }
                            Text(row.name).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(Fmt.size(row.size)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        HStack(spacing: 6) {
                            GeometryReader { geo in
                                let frac = Double(row.size) / Double(total)
                                ZStack(alignment: .leading) {
                                    Capsule().fill(.quaternary)
                                    Capsule().fill(color(for: row).gradient)
                                        .frame(width: max(2, geo.size.width * frac))
                                }
                            }
                            .frame(height: 5)
                            Text(String(format: "%.1f %%", Double(row.size) / Double(total) * 100))
                                .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                                .frame(width: 44, alignment: .trailing)
                        }
                    }
                    .padding(.vertical, 2)
                    .tag(row.id)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { if let n = row.node { model.zoom(into: n) } }
                    .simultaneousGesture(TapGesture().onEnded { model.selectedID = row.id })
                    .contextMenu { if let n = row.node { actions(for: n, model: model) } }
                }
            }
            Divider()
            HStack {
                if let n = selectedNode {
                    Menu("Aktionen") { actions(for: n, model: model) }
                        .fixedSize()
                    Spacer()
                    Text(n.isDirectory ? "\(n.fileCount.formatted()) Dateien" : "")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Doppelklick öffnet Ordner").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                }
            }
            .padding(8)
        }
    }

    @ViewBuilder
    private func actions(for n: DUNode, model: DiskUsageModel) -> some View {
        if n.isDirectory && !n.children.isEmpty {
            Button("Hineinzoomen") { model.zoom(into: n) }
        }
        Button("Im Finder zeigen") { app.revealInFinder([n.url]) }
        Button("In Spozfinder öffnen") {
            if n.isDirectory && !n.isPackage {
                app.navigate(to: n.url)
            } else {
                app.activeTab.navigate(to: n.url.deletingLastPathComponent(), selecting: n.url)
            }
            dismiss()
        }
        Button("Pfad kopieren") { app.copyPaths([n.url]) }
        Divider()
        Button("In den Papierkorb legen", role: .destructive) {
            app.fileOps.trash([n.url])
            model.remove(n)
        }
    }

    private func color(for row: DUDisplay) -> Color {
        let c = DUCategory.of(row)
        return Color(hue: c.hue, saturation: c.saturation, brightness: 0.8)
    }

    // MARK: Fuß

    private var footer: some View {
        HStack(spacing: 14) {
            if let r = model?.root {
                Text("Gesamt: \(Fmt.size(r.size))").fontWeight(.medium)
                Text("\(r.fileCount.formatted()) Dateien")
            }
            if let c = model?.current, c !== model?.root {
                Text("Ansicht: \(Fmt.size(c.size))")
            }
            Text(hoverText).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            Spacer()
            HStack(spacing: 8) {
                ForEach([DUCategory.folder, .image, .video, .audio, .document, .code, .archive, .app], id: \.label) { c in
                    HStack(spacing: 3) {
                        RoundedRectangle(cornerRadius: 2).fill(Color(hue: c.hue, saturation: c.saturation, brightness: 0.8))
                            .frame(width: 9, height: 9)
                        Text(c.label)
                    }
                }
            }
            .font(.caption2)
            if let v = volumeInfo {
                Text("Frei: \(Fmt.size(v.free)) von \(Fmt.size(v.total))")
            }
        }
        .font(.caption)
        .padding(.horizontal, 12)
        .frame(height: 30)
    }
}

// MARK: - Treemap

private struct TMRect {
    let rect: CGRect
    let display: DUDisplay
    let depth: Int
    let parentNode: DUNode?   // Ebene-1-Knoten (für Zoom)
    let color: Color
}

private struct TreemapView: View {
    let node: DUNode
    let version: Int
    let selectedID: String?
    @Binding var hoverText: String
    let onSelect: (String) -> Void
    let onZoom: (DUNode) -> Void

    @ViewState private var hovered: Int?

    var body: some View {
        GeometryReader { geo in
            let rects = layout(in: CGRect(origin: .zero, size: geo.size).insetBy(dx: 4, dy: 4))
            Canvas { ctx, _ in
                for (i, r) in rects.enumerated() {
                    let shape = Path(roundedRect: r.rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: r.depth == 1 ? 4 : 2)
                    ctx.fill(shape, with: .color(r.color))
                    if i == hovered {
                        ctx.fill(shape, with: .color(.white.opacity(0.25)))
                    }
                    if r.display.id == selectedID {
                        ctx.stroke(shape, with: .color(.accentColor), lineWidth: 3)
                    } else {
                        ctx.stroke(shape, with: .color(.black.opacity(0.25)), lineWidth: 0.5)
                    }
                    // Beschriftung
                    if r.depth == 1, r.rect.width > 50, r.rect.height > 16 {
                        let text = Text("\(r.display.name)  \(Fmt.size(r.display.size))")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.white)
                        var c = ctx
                        c.clip(to: Path(r.rect.insetBy(dx: 3, dy: 1)))
                        c.draw(text, at: CGPoint(x: r.rect.minX + 5, y: r.rect.minY + 2), anchor: .topLeading)
                    } else if r.depth == 2, r.rect.width > 60, r.rect.height > 28 {
                        let text = Text(r.display.name).font(.system(size: 10)).foregroundColor(.white.opacity(0.9))
                        var c = ctx
                        c.clip(to: Path(r.rect.insetBy(dx: 2, dy: 2)))
                        c.draw(text, at: CGPoint(x: r.rect.midX, y: r.rect.midY), anchor: .center)
                    }
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let p):
                    let idx = hit(rects, p)
                    if idx != hovered {
                        hovered = idx
                        if let idx {
                            let r = rects[idx]
                            let prefix = r.depth == 2 ? "\(r.parentNode?.name ?? "") › " : ""
                            hoverText = "\(prefix)\(r.display.name) — \(Fmt.size(r.display.size))"
                        } else {
                            hoverText = ""
                        }
                    }
                case .ended:
                    hovered = nil
                    hoverText = ""
                }
            }
            .onTapGesture(count: 2, coordinateSpace: .local) { p in
                guard let idx = hit(rects, p) else { return }
                let r = rects[idx]
                if let target = r.parentNode ?? r.display.node { onZoom(target) }
            }
            .onTapGesture(count: 1, coordinateSpace: .local) { p in
                guard let idx = hit(rects, p) else { return }
                let r = rects[idx]
                // Klick auf Ordner → hineinzoomen, sonst auswählen
                if r.depth == 1, let n = r.display.node, n.isDirectory, !n.children.isEmpty {
                    onZoom(n)
                } else if r.depth == 2, let p = r.parentNode {
                    onSelect(p.url.path)
                } else {
                    onSelect(r.display.id)
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    /// Innerster Treffer zuerst (Ebene 2 liegt hinter Ebene 1 im Array)
    private func hit(_ rects: [TMRect], _ p: CGPoint) -> Int? {
        rects.indices.reversed().first { rects[$0].rect.contains(p) }
    }

    private func layout(in rect: CGRect) -> [TMRect] {
        _ = version
        var out: [TMRect] = []
        let level1 = DUDisplay.children(of: node).filter { $0.size > 0 }
        let frames = Treemap.squarify(level1.map { Double($0.size) }, in: rect)
        for (i, d) in level1.enumerated() {
            let f = frames[i]
            let cat = DUCategory.of(d)
            let baseBrightness = 0.55 + 0.15 * Double(i % 3) / 2
            out.append(TMRect(rect: f, display: d, depth: 1, parentNode: nil,
                              color: Color(hue: cat.hue, saturation: cat.saturation, brightness: baseBrightness)))
            // Ebene 2: Inhalt von Ordnern andeuten
            if let n = d.node, n.isDirectory, !n.children.isEmpty, f.width > 40, f.height > 36 {
                let inner = CGRect(x: f.minX + 3, y: f.minY + 17, width: f.width - 6, height: f.height - 20)
                let level2 = DUDisplay.children(of: n, limit: 60).filter { $0.size > 0 }
                let sub = Treemap.squarify(level2.map { Double($0.size) }, in: inner)
                for (j, c) in level2.enumerated() where sub[j].width >= 2 && sub[j].height >= 2 {
                    let cc = DUCategory.of(c)
                    out.append(TMRect(rect: sub[j], display: c, depth: 2, parentNode: n,
                                      color: Color(hue: cc.hue, saturation: cc.saturation * 0.9,
                                                   brightness: 0.7 + 0.1 * Double(j % 3) / 2)))
                }
            }
        }
        return out
    }
}
