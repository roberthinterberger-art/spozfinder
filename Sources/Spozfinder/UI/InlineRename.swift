import SwiftUI
import AppKit

// MARK: - Langsamer Doppelklick wie im Finder

/// Erkennt „auf ein schon ausgewähltes Objekt klicken, kurz warten“ und startet dann
/// das Umbenennen direkt in der Zeile. Arbeitet über einen lokalen Ereignis-Monitor,
/// damit Auswahl, Ziehen und Doppelklick der Tabellen unangetastet bleiben.
@MainActor
final class SlowClickRenamer {
    static let shared = SlowClickRenamer()

    /// Unsichtbare Markierungen über den Namen (schwach gehalten).
    fileprivate let targets = NSHashTable<RenameHitView>.weakObjects()
    private var monitor: Any?
    private var generation = 0

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .rightMouseDown, .keyDown, .scrollWheel]) { [weak self] event in
            self?.handle(event)
            return event
        }
    }

    private func handle(_ event: NSEvent) {
        generation += 1   // jedes weitere Ereignis bricht ein wartendes Umbenennen ab
        guard event.type == .leftMouseDown, event.clickCount == 1,
              event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
              let window = event.window, window.isKeyWindow,
              let hit = target(at: event.locationInWindow, in: window),
              hit.isSoleSelection?() == true else { return }
        let gen = generation
        let begin = hit.begin
        DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval + 0.05) { [weak self, weak hit] in
            guard let self, gen == self.generation, let hit, hit.window != nil,
                  hit.isSoleSelection?() == true else { return }
            begin?()
        }
    }

    private func target(at point: NSPoint, in window: NSWindow) -> RenameHitView? {
        for view in targets.allObjects where view.window === window && !view.isHiddenOrHasHiddenAncestor {
            let p = view.convert(point, from: nil)
            if view.bounds.contains(p) { return view }
        }
        return nil
    }
}

/// Liegt über dem Namen, lässt aber alle Klicks durch.
final class RenameHitView: NSView {
    var isSoleSelection: (() -> Bool)?
    var begin: (() -> Void)?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct RenameHitArea: NSViewRepresentable {
    let isSoleSelection: () -> Bool
    let begin: () -> Void

    func makeNSView(context: Context) -> RenameHitView {
        let v = RenameHitView()
        SlowClickRenamer.shared.install()
        SlowClickRenamer.shared.targets.add(v)
        return v
    }

    func updateNSView(_ v: RenameHitView, context: Context) {
        v.isSoleSelection = isSoleSelection
        v.begin = begin
    }
}

extension View {
    /// Macht diesen Namen per langsamem Doppelklick umbenennbar.
    func slowClickRename(isSoleSelection: @escaping () -> Bool, begin: @escaping () -> Void) -> some View {
        overlay(RenameHitArea(isSoleSelection: isSoleSelection, begin: begin))
    }
}

// MARK: - Eingabefeld in der Zeile

/// Textfeld, das den Namen ersetzt. ↩ übernimmt, Esc bricht ab, Wegklicken übernimmt (wie im Finder).
struct InlineRenameField: View {
    let url: URL
    var isFolder = false
    var font: Font = .body
    var alignment: TextAlignment = .leading
    let onCommit: (String) -> Void
    let onCancel: () -> Void

    @ViewState private var text = ""
    @ViewState private var finished = false
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.plain)
            .font(font)
            .multilineTextAlignment(alignment)
            .padding(.horizontal, 2)
            .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 3))
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.accentColor, lineWidth: 1.5))
            .focused($focused)
            .onSubmit { finish(commit: true) }
            .onExitCommand { finish(commit: false) }
            .onChange(of: focused) { if !focused { finish(commit: true) } }
            .onAppear {
                text = url.lastPathComponent
                DispatchQueue.main.async {
                    focused = true
                    // Wie im Finder: nur den Namen ohne Endung markieren
                    DispatchQueue.main.async { selectBaseName() }
                }
            }
    }

    private func selectBaseName() {
        guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView else { return }
        let name = url.lastPathComponent as NSString
        let ext = url.pathExtension
        var length = name.length
        if !ext.isEmpty && !isFolder { length -= (ext as NSString).length + 1 }
        editor.setSelectedRange(NSRange(location: 0, length: max(0, length)))
    }

    private func finish(commit: Bool) {
        guard !finished else { return }
        finished = true
        let name = text.trimmingCharacters(in: .whitespaces)
        if commit && !name.isEmpty && name != url.lastPathComponent { onCommit(name) } else { onCancel() }
    }
}
