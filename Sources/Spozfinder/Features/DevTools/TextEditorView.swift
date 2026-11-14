import SwiftUI
import AppKit

/// Zustand des Texteditors
@MainActor @Observable
final class TextEditorModel {
    let url: URL
    var loadError: String?
    var encoding: String.Encoding = .utf8
    var isDirty = false
    var line = 1
    var column = 1
    var lineCount = 0
    var charCount = 0
    var wrap = true
    var fontSize: CGFloat = 13
    var saveError: String?
    var initialText = ""
    @ObservationIgnored weak var textView: NSTextView?

    static let maxSize = 20 * 1024 * 1024

    init(url: URL) {
        self.url = url
        load()
    }

    var encodingName: String {
        switch encoding {
        case .utf8: "UTF-8"
        case .utf16: "UTF-16"
        case .utf16LittleEndian: "UTF-16 LE"
        case .utf16BigEndian: "UTF-16 BE"
        case .isoLatin1: "ISO Latin 1"
        case .windowsCP1252: "Windows-1252"
        case .macOSRoman: "Mac OS Roman"
        case .ascii: "ASCII"
        default: String.localizedName(of: encoding)
        }
    }

    func load() {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        if size > Self.maxSize {
            loadError = "Die Datei ist zu groß (\(Fmt.size(Int64(size)))). Der Editor öffnet Dateien bis 20 MB."
            return
        }
        guard let data = try? Data(contentsOf: url) else {
            loadError = "Die Datei konnte nicht gelesen werden."
            return
        }
        // Binärdatei? (NUL-Bytes in den ersten 8 KB, außer UTF-16 mit BOM)
        let head = data.prefix(8192)
        let hasBOM16 = head.starts(with: [0xFF, 0xFE]) || head.starts(with: [0xFE, 0xFF])
        if !hasBOM16 && head.contains(0) {
            loadError = "Das sieht nach einer Binärdatei aus – sie kann nicht als Text bearbeitet werden."
            return
        }
        if let s = String(data: data, encoding: .utf8) {
            encoding = .utf8
            initialText = s
        } else {
            var enc: String.Encoding = .utf8
            if let s = try? String(contentsOf: url, usedEncoding: &enc) {
                encoding = enc
                initialText = s
            } else if let s = String(data: data, encoding: .isoLatin1) {
                encoding = .isoLatin1
                initialText = s
            } else {
                loadError = "Unbekannte Zeichenkodierung."
                return
            }
        }
        updateCounts(initialText as NSString)
    }

    func updateCounts(_ s: NSString) {
        charCount = s.length
        var lines = 0
        var idx = 0
        while idx < s.length {
            lines += 1
            idx = NSMaxRange(s.lineRange(for: NSRange(location: idx, length: 0)))
        }
        if s.length == 0 || s.hasSuffix("\n") { lines += 1 }
        lineCount = max(lines, 1)
    }

    func updateCursor() {
        guard let tv = textView else { return }
        let s = tv.string as NSString
        let loc = min(tv.selectedRange().location, s.length)
        var l = 1
        var i = 0
        while i < loc {
            let r = s.lineRange(for: NSRange(location: i, length: 0))
            if NSMaxRange(r) > loc { break }
            l += 1
            i = NSMaxRange(r)
        }
        line = l
        column = loc - i + 1
    }

    @discardableResult
    func save() -> Bool {
        guard let tv = textView else { return false }
        do {
            guard let data = tv.string.data(using: encoding) else {
                saveError = "Der Text lässt sich nicht in \(encodingName) speichern."
                return false
            }
            // Über replaceItemAt sichern: bleibt atomar, erhält aber Tags/xattrs, Rechte und
            // Erstelldatum. Bei Symlinks wird das Ziel geschrieben, nicht der Link ersetzt.
            let fm = FileManager.default
            let target = url.resolvingSymlinksInPath()
            let tmpDir = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
            defer { try? fm.removeItem(at: tmpDir) }
            let tmp = tmpDir.appendingPathComponent(target.lastPathComponent)
            try data.write(to: tmp)
            _ = try fm.replaceItemAt(target, withItemAt: tmp)
            isDirty = false
            saveError = nil
            return true
        } catch {
            saveError = error.localizedDescription
            return false
        }
    }
}

struct TextEditorView: View {
    @Environment(\.dismiss) private var dismiss
    let url: URL
    @ViewState private var model: TextEditorModel?
    @ViewState private var confirmClose = false

    var body: some View {
        VStack(spacing: 0) {
            if let model {
                toolbar(model)
                Divider()
                if let err = model.loadError {
                    ContentUnavailableView("Kann nicht bearbeitet werden", systemImage: "doc.questionmark",
                                           description: Text(err))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    CodeTextView(model: model)
                }
                Divider()
                statusBar(model)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 700, idealWidth: 900, minHeight: 450, idealHeight: 650)
        .onAppear { if model == nil { model = TextEditorModel(url: url) } }
        .interactiveDismissDisabled(model?.isDirty ?? false)
        .confirmationDialog("Änderungen an „\(url.lastPathComponent)“ sichern?", isPresented: $confirmClose) {
            Button("Sichern") { if model?.save() == true { dismiss() } }
            Button("Nicht sichern", role: .destructive) { dismiss() }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Ohne Sichern gehen die Änderungen verloren.")
        }
    }

    private func toolbar(_ m: TextEditorModel) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: IconCache.shared.icon(for: url)).resizable().frame(width: 18, height: 18)
            Text(url.lastPathComponent).font(.headline)
            if m.isDirty {
                Circle().fill(.orange).frame(width: 8, height: 8).help("Ungesicherte Änderungen")
            }
            Spacer()
            Button { m.textView?.window?.makeFirstResponder(m.textView); showFind(m) } label: {
                Label("Suchen", systemImage: "magnifyingglass")
            }
            .keyboardShortcut("f")
            .help("Suchen (⌘F)")
            Toggle(isOn: Binding(get: { m.wrap }, set: { m.wrap = $0 })) {
                Label("Umbruch", systemImage: "text.word.spacing")
            }
            .toggleStyle(.button)
            .help("Zeilenumbruch")
            Button { m.fontSize = max(8, m.fontSize - 1) } label: { Image(systemName: "textformat.size.smaller") }
                .keyboardShortcut("-")
                .help("Kleinere Schrift (⌘-)")
            Button { m.fontSize = min(40, m.fontSize + 1) } label: { Image(systemName: "textformat.size.larger") }
                .keyboardShortcut("+")
                .help("Größere Schrift (⌘+)")
            Divider().frame(height: 18)
            Button("Sichern") { m.save() }
                .keyboardShortcut("s")
                .disabled(!m.isDirty || m.loadError != nil)
            Button("Schließen") {
                if m.isDirty { confirmClose = true } else { dismiss() }
            }
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func statusBar(_ m: TextEditorModel) -> some View {
        HStack(spacing: 14) {
            if let e = m.saveError {
                Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            }
            Spacer()
            Text("Zeile \(m.line), Spalte \(m.column)")
            Text("\(m.lineCount) Zeilen")
            Text("\(m.charCount) Zeichen")
            Text(m.encodingName)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 24)
    }

    private func showFind(_ m: TextEditorModel) {
        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.showFindInterface.rawValue
        m.textView?.performTextFinderAction(item)
    }
}

/// NSTextView (TextKit 1) mit Zeilennummern
struct CodeTextView: NSViewRepresentable {
    let model: TextEditorModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        let tv = NSTextView(usingTextLayoutManager: false)
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isGrammarCheckingEnabled = false
        tv.smartInsertDeleteEnabled = false
        tv.textContainerInset = NSSize(width: 4, height: 6)
        tv.minSize = NSSize(width: 0, height: 0)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.autoresizingMask = [.width]
        tv.font = .monospacedSystemFont(ofSize: model.fontSize, weight: .regular)
        tv.string = model.initialText
        tv.delegate = context.coordinator
        scroll.documentView = tv

        let ruler = LineNumberRulerView(textView: tv)
        scroll.verticalRulerView = ruler
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true

        model.textView = tv
        context.coordinator.applyWrap(model.wrap, scroll: scroll, textView: tv)
        context.coordinator.lastWrap = model.wrap
        context.coordinator.lastFontSize = model.fontSize
        DispatchQueue.main.async {
            tv.window?.makeFirstResponder(tv)
            tv.setSelectedRange(NSRange(location: 0, length: 0))
            model.updateCursor()
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? NSTextView else { return }
        let c = context.coordinator
        if c.lastWrap != model.wrap {
            c.lastWrap = model.wrap
            c.applyWrap(model.wrap, scroll: scroll, textView: tv)
        }
        if c.lastFontSize != model.fontSize {
            c.lastFontSize = model.fontSize
            tv.font = .monospacedSystemFont(ofSize: model.fontSize, weight: .regular)
            scroll.verticalRulerView?.needsDisplay = true
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        let model: TextEditorModel
        var lastWrap = true
        var lastFontSize: CGFloat = 13
        init(model: TextEditorModel) { self.model = model }

        func applyWrap(_ wrap: Bool, scroll: NSScrollView, textView tv: NSTextView) {
            guard let container = tv.textContainer else { return }
            if wrap {
                scroll.hasHorizontalScroller = false
                tv.isHorizontallyResizable = false
                container.widthTracksTextView = true
                let w = scroll.contentSize.width
                tv.frame.size.width = w
                container.containerSize = NSSize(width: w, height: CGFloat.greatestFiniteMagnitude)
            } else {
                scroll.hasHorizontalScroller = true
                tv.isHorizontallyResizable = true
                container.widthTracksTextView = false
                container.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            }
            tv.layoutManager?.ensureLayout(for: container)
            tv.sizeToFit()
            scroll.verticalRulerView?.needsDisplay = true
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            model.isDirty = true
            model.updateCounts(tv.string as NSString)
            tv.enclosingScrollView?.verticalRulerView?.needsDisplay = true
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            model.updateCursor()
        }
    }
}

/// Zeilennummern am linken Rand (TextKit 1)
final class LineNumberRulerView: NSRulerView {
    private weak var textView: NSTextView?
    /// Zeichen-Offsets der Zeilenanfänge (bei Textänderung neu berechnet)
    private var lineStarts: [Int] = [0]
    private var linesDirty = true

    init(textView: NSTextView) {
        self.textView = textView
        super.init(scrollView: textView.enclosingScrollView, orientation: .verticalRuler)
        clientView = textView
        ruleThickness = 40
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: NSView.boundsDidChangeNotification,
                                               object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(textChanged), name: NSText.didChangeNotification,
                                               object: textView)
    }

    required init(coder: NSCoder) { fatalError("init(coder:) nicht unterstützt") }

    deinit { NotificationCenter.default.removeObserver(self) }

    @objc private func refresh() { needsDisplay = true }
    @objc private func textChanged() { linesDirty = true; needsDisplay = true }

    private func rebuildLines(_ s: NSString) {
        var starts = [0]
        let len = s.length
        if len > 0 {
            let buffer = UnsafeMutablePointer<unichar>.allocate(capacity: len)
            defer { buffer.deallocate() }
            s.getCharacters(buffer, range: NSRange(location: 0, length: len))
            for i in 0..<len where buffer[i] == 10 { starts.append(i + 1) }
        }
        lineStarts = starts
        linesDirty = false
    }

    /// Index der Zeile, die `offset` enthält (0-basiert)
    private func lineIndex(for offset: Int) -> Int {
        var lo = 0, hi = lineStarts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if lineStarts[mid] <= offset { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer else { return }
        let string = tv.string as NSString
        if linesDirty || (lineStarts.last ?? 0) > string.length { rebuildLines(string) }

        NSColor.textBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.maxX - 1, y: bounds.minY, width: 1, height: bounds.height).fill()

        let fontSize = max(9, (tv.font?.pointSize ?? 13) - 2)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]
        let digits = max(3, String(lineStarts.count).count)
        let needed = ceil(CGFloat(digits) * fontSize * 0.65 + 14)
        if abs(needed - ruleThickness) > 1 { ruleThickness = needed; return }

        let inset = tv.textContainerOrigin.y
        let relativeY = convert(NSPoint.zero, from: tv).y
        func draw(_ n: Int, _ lineRect: NSRect) {
            let label = "\(n)" as NSString
            let size = label.size(withAttributes: attrs)
            let y = relativeY + lineRect.minY + inset + (lineRect.height - size.height) / 2
            label.draw(at: NSPoint(x: ruleThickness - size.width - 6, y: y), withAttributes: attrs)
        }

        if string.length == 0 {
            draw(1, NSRect(x: 0, y: 0, width: 10, height: (tv.font?.boundingRectForFont.height ?? 16)))
            return
        }

        let visibleRect = tv.visibleRect
        let glyphRange = lm.glyphRange(forBoundingRect: visibleRect, in: tc)
        let charRange = lm.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        var line = lineIndex(for: charRange.location)
        while line < lineStarts.count {
            let start = lineStarts[line]
            if start > NSMaxRange(charRange) || start >= string.length { break }
            let glyphIdx = lm.glyphIndexForCharacter(at: start)
            let lineRect = lm.lineFragmentRect(forGlyphAt: glyphIdx, effectiveRange: nil)
            draw(line + 1, lineRect)
            line += 1
        }
        // Letzte leere Zeile nach abschließendem Umbruch
        if string.hasSuffix("\n"), lineStarts.last == string.length {
            let r = lm.extraLineFragmentRect
            if r.height > 0, r.minY <= visibleRect.maxY { draw(lineStarts.count, r) }
        }
    }
}
