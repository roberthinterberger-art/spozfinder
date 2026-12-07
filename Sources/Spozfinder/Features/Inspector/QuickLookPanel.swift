import AppKit
import Quartz

/// Steuert das systemweite Quick-Look-Panel.
/// Wird als Responder hinter das Hauptfenster gehängt, damit das Panel uns als Controller findet.
final class QuickLookPanel: NSResponder, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = QuickLookPanel()

    private var urls: [URL] = []
    private weak var hostWindow: NSWindow?
    /// Liefert die aktuelle Auswahl der Ansicht, aus der Quick Look geöffnet wurde.
    /// Damit folgt die Vorschau, wenn man mit den Pfeiltasten in der Liste weitergeht.
    private var selectionSource: (() -> [URL])?

    override init() { super.init() }
    required init?(coder: NSCoder) { fatalError("init(coder:) nicht unterstützt") }

    var isVisible: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && (QLPreviewPanel.shared()?.isVisible ?? false)
    }

    func toggle(urls: [URL], source: (() -> [URL])? = nil) {
        if isVisible {
            QLPreviewPanel.shared()?.orderOut(nil)
            return
        }
        show(urls: urls, source: source)
    }

    func show(urls: [URL], index: Int = 0, source: (() -> [URL])? = nil) {
        guard !urls.isEmpty else { NSSound.beep(); return }
        self.urls = urls
        self.selectionSource = source
        installInResponderChain()
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.updateController()
        if panel.dataSource !== self { panel.dataSource = self }
        if panel.delegate !== self { panel.delegate = self }
        panel.reloadData()
        panel.currentPreviewItemIndex = min(max(index, 0), urls.count - 1)
        panel.makeKeyAndOrderFront(nil)
    }

    /// Aktualisiert die Inhalte, falls das Panel offen ist (z. B. bei Auswahlwechsel).
    func update(urls: [URL]) {
        guard isVisible, !urls.isEmpty, urls != self.urls else { return }
        self.urls = urls
        QLPreviewPanel.shared()?.reloadData()
    }

    private func installInResponderChain() {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow,
              !(window is QLPreviewPanel) else { return }
        if hostWindow !== window {
            // Aus altem Fenster entfernen
            if let old = hostWindow, old.nextResponder === self { old.nextResponder = self.nextResponder }
            self.nextResponder = window.nextResponder
            window.nextResponder = self
            hostWindow = window
        } else if window.nextResponder !== self {
            self.nextResponder = window.nextResponder
            window.nextResponder = self
        }
    }

    // MARK: QLPreviewPanelController (informelles Protokoll)

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.delegate = self
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }

    // MARK: DataSource

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { urls.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        guard urls.indices.contains(index) else { return nil }
        return urls[index] as NSURL
    }

    // MARK: Delegate

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard let event, event.type == .keyDown else { return false }
        switch event.keyCode {
        case 49: // Leertaste
            panel.orderOut(nil)
            return true
        case 123 where urls.count > 1, 124 where urls.count > 1: // links/rechts: innerhalb einer Mehrfachauswahl blättern
            if event.keyCode == 123 {
                if panel.currentPreviewItemIndex > 0 { panel.currentPreviewItemIndex -= 1 }
            } else if panel.currentPreviewItemIndex < urls.count - 1 {
                panel.currentPreviewItemIndex += 1
            }
            return true
        case 123, 124, 125, 126:
            // Wie im Finder: Pfeiltasten bewegen die Auswahl in der Liste dahinter,
            // die Vorschau zeigt dann die neu ausgewählte Datei.
            return forwardToHost(event)
        case 53: // Esc
            panel.orderOut(nil)
            return true
        default:
            return false
        }
    }

    private func forwardToHost(_ event: NSEvent) -> Bool {
        guard let window = hostWindow, let responder = window.firstResponder else { return false }
        responder.keyDown(with: event)
        // Die Auswahl wird von SwiftUI gegebenenfalls erst im nächsten Durchlauf übernommen.
        DispatchQueue.main.async { [weak self] in self?.followSelection() }
        return true
    }

    private func followSelection() {
        guard let source = selectionSource else { return }
        let current = source()
        guard isVisible, !current.isEmpty, current != urls else { return }
        urls = current
        QLPreviewPanel.shared()?.reloadData()
        QLPreviewPanel.shared()?.currentPreviewItemIndex = 0
    }
}
