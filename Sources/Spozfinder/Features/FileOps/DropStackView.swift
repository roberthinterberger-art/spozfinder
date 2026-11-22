import SwiftUI

struct DropStackView: View {
    @Environment(AppState.self) private var app
    @ViewState private var targeted = false

    var body: some View {
        let stack = app.dropStack
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("\(stack.items.count) Objekt\(stack.items.count == 1 ? "" : "e")")
                    .font(.caption).foregroundStyle(.secondary)
                Button {
                    app.fileOps.copy(stack.items, to: app.activeDirectory)
                } label: { Label("Alle hierher kopieren", systemImage: "doc.on.doc") }
                Button {
                    let items = stack.items
                    app.fileOps.move(items, to: app.activeDirectory)
                    stack.clear()
                } label: { Label("Alle hierher bewegen", systemImage: "arrow.right.doc.on.clipboard") }
                Button(role: .destructive) { stack.clear() } label: { Label("Leeren", systemImage: "xmark.bin") }
                Spacer(minLength: 0)
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .disabled(stack.items.isEmpty)
            .padding(8)
            .frame(width: 180, alignment: .leading)

            Divider()

            Group {
                if stack.items.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "tray.and.arrow.down").font(.title2)
                        Text("Dateien hierher ziehen, um sie zu sammeln –\ndanach gesammelt kopieren oder bewegen.")
                            .font(.callout).multilineTextAlignment(.center)
                    }
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 10) {
                            ForEach(stack.items, id: \.self) { url in
                                DropStackItemView(url: url)
                            }
                        }
                        .padding(8)
                    }
                }
            }
            .background(targeted ? Color.accentColor.opacity(0.12) : .clear)
        }
        .dropDestination(for: URL.self) { urls, _ in
            stack.add(urls)
            return true
        } isTargeted: { targeted = $0 }
        .onAppear { stack.prune() }
    }
}

private struct DropStackItemView: View {
    @Environment(AppState.self) private var app
    let url: URL
    @ViewState private var hover = false

    private var sizeText: String {
        let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .fileSizeKey])
        if v?.isDirectory == true && v?.isPackage != true { return "Ordner" }
        return v?.fileSize.map { Fmt.size(Int64($0)) } ?? ""
    }

    var body: some View {
        VStack(spacing: 3) {
            ThumbnailImage(url: url, size: 52)
                .frame(width: 52, height: 52)
            Text(url.lastPathComponent)
                .font(.caption).lineLimit(1).truncationMode(.middle)
            Text(sizeText).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(width: 92)
        .padding(4)
        .background(hover ? Color.secondary.opacity(0.12) : .clear, in: .rect(cornerRadius: 6))
        .overlay(alignment: .topTrailing) {
            if hover {
                Button { app.dropStack.remove(url) } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain).help("Entfernen")
            }
        }
        .onHover { hover = $0 }
        .help(url.path)
        .onTapGesture(count: 2) { NSWorkspace.shared.open(url) }
        .onDrag { FileDrag.provider(url) }
        .contextMenu {
            Button("Öffnen") { NSWorkspace.shared.open(url) }
            Button("Im Finder zeigen") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Button("Hierher navigieren") {
                app.activeTab.navigate(to: url.deletingLastPathComponent(), selecting: url)
            }
            Divider()
            Button("Entfernen") { app.dropStack.remove(url) }
        }
    }
}
