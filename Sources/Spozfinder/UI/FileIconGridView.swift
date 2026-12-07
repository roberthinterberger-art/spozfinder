import SwiftUI

struct FileIconGridView: View {
    @Environment(AppState.self) private var app
    @Bindable var tab: TabState
    let side: PaneSide
    @ViewState private var anchor: URL?
    /// Zuletzt per Tastatur/Klick angesteuertes Objekt (Ausgangspunkt für Pfeiltasten).
    @ViewState private var lead: URL?
    @ViewState private var gridWidth: CGFloat = 0
    @FocusState private var focused: Bool
    @AppStorage("iconSize") private var iconSize: Double = 64

    private let gridPadding: CGFloat = 12
    private let gridSpacing: CGFloat = 8

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: iconSize + 36, maximum: iconSize + 60), spacing: gridSpacing)], spacing: 10) {
                        ForEach(tab.displayedItems) { item in
                            cell(item).id(item.url)
                        }
                    }
                    .padding(gridPadding)
                }
                .background(GeometryReader { g in
                    Color.clear
                        .onAppear { gridWidth = g.size.width }
                        .onChange(of: g.size.width) { gridWidth = g.size.width }
                })
                .contentShape(Rectangle())
                .onTapGesture { tab.selection = []; app.activeSide = side; focused = true }
                .contextMenu { FileContextMenu(urls: [], tab: tab) }
                .dropDestination(for: URL.self) { urls, _ in app.handleDrop(urls, into: tab.url) }
                .remoteDrop(into: tab.url, app: app)
                .focusable()
                .focusEffectDisabled()
                .focused($focused)
                .onKeyPress(.space) { [tab] in
                    if tab.renamingURL != nil { return .ignored }
                    QuickLookPanel.shared.toggle(urls: tab.selectedItems.map(\.url)) { [weak tab] in tab?.selectedItems.map(\.url) ?? [] }
                    return .handled
                }
                .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow]) { press in
                    if tab.renamingURL != nil { return .ignored }
                    guard press.modifiers.isDisjoint(with: [.command, .option, .control]) else { return .ignored }
                    guard let target = move(press.key, extend: press.modifiers.contains(.shift)) else { return .handled }
                    proxy.scrollTo(target)
                    return .handled
                }
            }
            HStack {
                Spacer()
                Image(systemName: "photo").font(.caption2)
                Slider(value: $iconSize, in: 32...160).frame(width: 120).controlSize(.mini)
                Image(systemName: "photo").font(.body)
            }
            .padding(.horizontal, 8).padding(.vertical, 2)
            .foregroundStyle(.secondary)
        }
    }

    private func cell(_ item: FileItem) -> some View {
        let selected = tab.selection.contains(item.url)
        return VStack(spacing: 4) {
            ThumbnailImage(url: item.url, size: iconSize)
                .frame(width: iconSize, height: iconSize)
            if tab.renamingURL == item.url {
                InlineRenameField(url: item.url, isFolder: item.isFolder, font: .caption, alignment: .center) { name in
                    app.commitInlineRename(item.url, to: name, in: tab)
                } onCancel: {
                    tab.renamingURL = nil
                }
            } else {
                Text(item.name)
                    .font(.caption)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .truncationMode(.middle)
                    .padding(.horizontal, 4)
                    .background(selected ? Color.accentColor : .clear, in: .rect(cornerRadius: 4))
                    .foregroundStyle(selected ? .white : .primary)
                    .slowClickRename(isSoleSelection: { [weak tab] in tab?.selection == [item.url] },
                                     begin: { [weak tab] in
                                         app.activeSide = side
                                         tab?.renamingURL = item.url
                                     })
            }
            if let g = tab.gitInfo?.states[item.url] {
                Text(g.letter).font(.caption2.bold()).foregroundStyle(g.color)
            }
        }
        .padding(6)
        .background(selected ? Color.accentColor.opacity(0.15) : .clear, in: .rect(cornerRadius: 8))
        .opacity(app.clipboard.cutURLs.contains(item.url) || item.isHidden ? 0.5 : 1)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { app.activeSide = side; app.open([item.url], in: tab) }
        .simultaneousGesture(TapGesture().onEnded { select(item) })
        .contextMenu {
            FileContextMenu(urls: selected ? tab.selectedItems.map(\.url) : [item.url], tab: tab)
        }
        .onDrag { FileDrag.provider(item.url) }
        .dropDestination(for: URL.self) { urls, _ in
            app.handleDrop(urls, into: item.isFolder ? item.url : tab.url)
        }
        .remoteDrop(into: item.url, app: app, enabled: item.isFolder)
    }

    /// Anzahl Spalten, die das adaptive Raster bei der aktuellen Breite zeigt.
    private var columnCount: Int {
        let usable = gridWidth - 2 * gridPadding + gridSpacing
        return max(1, Int(usable / (iconSize + 36 + gridSpacing)))
    }

    /// Bewegt die Auswahl wie im Finder: ←/→ ein Objekt, ↑/↓ eine Zeile. Mit Umschalt wird erweitert.
    private func move(_ key: KeyEquivalent, extend: Bool) -> URL? {
        let items = tab.displayedItems
        guard !items.isEmpty else { return nil }
        app.activeSide = side
        let start = lead.flatMap { l in tab.selection.contains(l) ? l : nil }
            ?? items.first(where: { tab.selection.contains($0.url) })?.url
        guard let start, let i = items.firstIndex(where: { $0.url == start }) else {
            // Nichts ausgewählt: wie im Finder beim ersten (bzw. letzten) Objekt beginnen
            let u = (key == .upArrow || key == .leftArrow) ? items.last!.url : items.first!.url
            tab.selection = [u]; anchor = u; lead = u
            return u
        }
        let cols = columnCount
        var j = i
        switch key {
        case .leftArrow: j = i - 1
        case .rightArrow: j = i + 1
        case .upArrow: j = i - cols
        case .downArrow: j = i + cols
        default: break
        }
        if j < 0 || j >= items.count {
            // ↓ in der vorletzten Zeile: zum letzten Objekt springen (wie im Finder)
            guard key == .downArrow, i / cols < (items.count - 1) / cols else { return nil }
            j = items.count - 1
        }
        let u = items[j].url
        if extend, let a = anchor, let ai = items.firstIndex(where: { $0.url == a }) {
            tab.selection = Set(items[min(ai, j)...max(ai, j)].map(\.url))
        } else {
            tab.selection = [u]
            anchor = u
        }
        lead = u
        return u
    }

    private func select(_ item: FileItem) {
        app.activeSide = side
        focused = true
        lead = item.url
        let mods = NSEvent.modifierFlags
        if mods.contains(.command) {
            if tab.selection.contains(item.url) { tab.selection.remove(item.url) } else { tab.selection.insert(item.url) }
            anchor = item.url
        } else if mods.contains(.shift), let a = anchor,
                  let i = tab.displayedItems.firstIndex(where: { $0.url == a }),
                  let j = tab.displayedItems.firstIndex(where: { $0.url == item.url }) {
            tab.selection = Set(tab.displayedItems[min(i, j)...max(i, j)].map(\.url))
        } else {
            tab.selection = [item.url]
            anchor = item.url
        }
    }
}

/// Vorschaubild über QuickLook-Thumbnails, mit Icon als Fallback.
struct ThumbnailImage: View {
    let url: URL
    let size: Double
    @ViewState private var image: NSImage?

    var body: some View {
        Image(nsImage: image ?? IconCache.shared.icon(for: url))
            .resizable()
            .aspectRatio(contentMode: .fit)
            .task(id: "\(url.path)-\(Int(size))") {
                image = await ThumbnailLoader.thumbnail(for: url, size: size)
            }
    }
}

import QuickLookThumbnailing

enum ThumbnailLoader {
    static func thumbnail(for url: URL, size: Double) async -> NSImage? {
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: size, height: size),
                                               scale: scale, representationTypes: .thumbnail)
        return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req).nsImage
    }
}
