import SwiftUI
import AppKit
import Darwin

// MARK: - SwiftUI-Panel

struct TerminalPanel: View {
    @Environment(AppState.self) private var app
    @AppStorage("terminalSyncWithPane") private var sync = true
    private let session = TerminalSession.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Toggle("Mit Ordner synchronisieren", isOn: $sync)
                    .toggleStyle(.checkbox)
                    .help("Beim Ordnerwechsel automatisch „cd“ ausführen, wenn die Shell bereit ist")
                if session.failed {
                    Label("Einfacher Modus (kein PTY)", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                } else if !session.isRunning {
                    Label("Shell beendet", systemImage: "stop.circle").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Leeren", systemImage: "clear") { session.clear() }
                Button("Neu starten", systemImage: "arrow.clockwise") { session.restart(in: app.activeDirectory) }
                Button("In Terminal.app öffnen", systemImage: "apple.terminal") { app.openTerminalApp(at: app.activeDirectory) }
            }
            .font(.caption)
            .buttonStyle(.borderless)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            Divider()
            if session.failed {
                FallbackCommandRunner()
            } else {
                TerminalHostView(session: session)
            }
        }
        .onAppear {
            session.startIfNeeded(in: app.activeDirectory)
            session.focus()
        }
        .onChange(of: app.activeDirectory) {
            if sync { session.syncDirectory(app.activeDirectory) }
        }
    }
}

private struct TerminalHostView: NSViewRepresentable {
    let session: TerminalSession

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        let scroll = session.scrollView
        scroll.removeFromSuperview()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: container.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

// MARK: - Session

@MainActor @Observable
final class TerminalSession {
    static let shared = TerminalSession()

    private(set) var isRunning = false
    private(set) var failed = false

    @ObservationIgnored let screen = TermScreen()
    @ObservationIgnored let textView: TerminalTextView
    @ObservationIgnored let scrollView: NSScrollView
    @ObservationIgnored private var masterFD: Int32 = -1
    @ObservationIgnored private var pid: pid_t = 0
    @ObservationIgnored private var readSource: DispatchSourceRead?
    @ObservationIgnored private var renderScheduled = false
    @ObservationIgnored private var lineLengths: [Int] = []
    @ObservationIgnored private var lastCursorRow = 0
    @ObservationIgnored private var typedSinceEnter = false
    @ObservationIgnored private var lastSyncedPath: String?
    @ObservationIgnored private var attrCache: [TermAttr: [NSAttributedString.Key: Any]] = [:]
    @ObservationIgnored private var cursorAttrs: [NSAttributedString.Key: Any] = [:]
    @ObservationIgnored private var started = false

    let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    let boldFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .bold)

    init() {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = .textBackgroundColor

        let tv = TerminalTextView(usingTextLayoutManager: false)
        tv.isEditable = false
        tv.isSelectable = true
        tv.isRichText = true
        tv.drawsBackground = true
        tv.backgroundColor = .textBackgroundColor
        tv.textContainerInset = NSSize(width: 4, height: 4)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.textContainer?.lineFragmentPadding = 0
        tv.layoutManager?.allowsNonContiguousLayout = true
        tv.minSize = .zero
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.font = font
        scroll.documentView = tv
        scroll.contentView.postsFrameChangedNotifications = true

        textView = tv
        scrollView = scroll

        tv.onInput = { [weak self] data in self?.userInput(data) }
        tv.onPaste = { [weak self] text in self?.paste(text) }
        tv.appCursorKeys = { [weak self] in self?.screen.appCursorKeys ?? false }
        screen.respond = { [weak self] s in self?.write(Data(s.utf8)) }

        NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: scroll.contentView,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateSize() }
        }
        cursorAttrs = [.font: font, .foregroundColor: NSColor.textBackgroundColor, .backgroundColor: NSColor.textColor.withAlphaComponent(0.75)]
    }

    // MARK: Start/Stop

    func startIfNeeded(in dir: URL) {
        guard !started else { return }
        start(in: dir)
    }

    func restart(in dir: URL) {
        stop()
        screen.reset()
        lineLengths = []
        textView.textStorage?.setAttributedString(NSAttributedString())
        failed = false
        start(in: dir)
        focus()
    }

    func focus() {
        DispatchQueue.main.async { [weak self] in
            guard let tv = self?.textView else { return }
            tv.window?.makeFirstResponder(tv)
        }
    }

    private func start(in dir: URL) {
        started = true
        updateSize(sendToPTY: false)
        let shell = UserDefaults.standard.string(forKey: "terminalShell").flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        let shellPath = FileManager.default.isExecutableFile(atPath: shell) ? shell : "/bin/zsh"

        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "Spozfinder"
        env["CLICOLOR"] = "1"
        if env["LANG"] == nil || !(env["LANG"] ?? "").contains("UTF-8") {
            let id = Locale.current.identifier.replacingOccurrences(of: "-", with: "_")
            env["LANG"] = (id.contains("_") ? id : "de_DE") + ".UTF-8"
        }
        env["PWD"] = dir.path
        env.removeValue(forKey: "OLDPWD")

        // Alles vor fork() vorbereiten: im Kindprozess nur async-signal-sichere Aufrufe.
        let args = [shellPath, "-l"]
        let argv = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(capacity: args.count + 1)
        for (i, a) in args.enumerated() { argv[i] = strdup(a) }
        argv[args.count] = nil
        let envList = env.map { "\($0.key)=\($0.value)" }
        let envp = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(capacity: envList.count + 1)
        for (i, e) in envList.enumerated() { envp[i] = strdup(e) }
        envp[envList.count] = nil
        let cwd = strdup(dir.path)
        let path = strdup(shellPath)
        defer {
            for i in 0..<args.count { free(argv[i]) }
            argv.deallocate()
            for i in 0..<envList.count { free(envp[i]) }
            envp.deallocate()
            free(cwd)
            free(path)
        }

        var ws = winsize(ws_row: UInt16(screen.rows), ws_col: UInt16(screen.cols), ws_xpixel: 0, ws_ypixel: 0)
        var master: Int32 = -1
        let child = forkpty(&master, nil, nil, &ws)
        if child < 0 {
            failed = true
            isRunning = false
            return
        }
        if child == 0 {
            // Kindprozess
            _ = chdir(cwd)
            _ = execve(path, argv, envp)
            _exit(127)
        }

        pid = child
        masterFD = master
        let flags = fcntl(master, F_GETFL)
        _ = fcntl(master, F_SETFL, flags | O_NONBLOCK)
        isRunning = true
        lastSyncedPath = dir.standardizedFileURL.path

        let src = DispatchSource.makeReadSource(fileDescriptor: master, queue: .main)
        src.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.readAvailable() }
        }
        readSource = src
        src.resume()
    }

    private func stop() {
        readSource?.cancel()
        readSource = nil
        if pid > 0 {
            kill(pid, SIGHUP)
            var status: Int32 = 0
            _ = waitpid(pid, &status, WNOHANG)
        }
        if masterFD >= 0 { close(masterFD) }
        masterFD = -1
        pid = 0
        isRunning = false
    }

    private func readAvailable() {
        guard masterFD >= 0 else { return }
        var buffer = [UInt8](repeating: 0, count: 65536)
        var collected = Data()
        while true {
            let n = buffer.withUnsafeMutableBytes { read(masterFD, $0.baseAddress, 65536) }
            if n > 0 {
                collected.append(contentsOf: buffer[0..<n])
                if collected.count > 1_000_000 { break }
                continue
            }
            if n == 0 || (n < 0 && errno != EAGAIN && errno != EINTR) {
                if !collected.isEmpty { screen.feed(collected) }
                childExited()
                return
            }
            break
        }
        if !collected.isEmpty {
            screen.feed(collected)
            scheduleRender()
        }
    }

    private func childExited() {
        readSource?.cancel()
        readSource = nil
        if pid > 0 {
            var status: Int32 = 0
            _ = waitpid(pid, &status, WNOHANG)
        }
        if masterFD >= 0 { close(masterFD) }
        masterFD = -1
        pid = 0
        isRunning = false
        screen.feed(Data("\r\n\u{1B}[2m[Prozess beendet – „Neu starten“ klicken]\u{1B}[0m\r\n".utf8))
        render()
    }

    // MARK: Ein-/Ausgabe

    private func write(_ data: Data) {
        guard masterFD >= 0 else { return }
        data.withUnsafeBytes { raw in
            guard var p = raw.baseAddress else { return }
            var left = raw.count
            var tries = 0
            while left > 0 && tries < 1000 {
                let n = Darwin.write(masterFD, p, left)
                if n > 0 {
                    left -= n
                    p = p.advanced(by: n)
                } else if n < 0 && (errno == EAGAIN || errno == EINTR) {
                    tries += 1
                    usleep(1000)
                } else {
                    break
                }
            }
        }
    }

    private func userInput(_ data: Data) {
        if !isRunning { return }
        for b in data {
            switch b {
            case 0x0D, 0x03, 0x04: typedSinceEnter = false
            case 0x15: typedSinceEnter = false
            case 0x20...0x7E, 0x80...0xFF: typedSinceEnter = true
            default: break
            }
        }
        write(data)
        scrollToBottom()
    }

    private func paste(_ text: String) {
        var t = text.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r")
        if screen.bracketedPaste { t = "\u{1B}[200~" + t + "\u{1B}[201~" }
        userInput(Data(t.utf8))
    }

    /// Shell idle = Shell selbst ist Vordergrund-Prozessgruppe und nichts halb getippt.
    var isIdle: Bool {
        guard isRunning, masterFD >= 0 else { return false }
        return tcgetpgrp(masterFD) == pid && !typedSinceEnter
    }

    func syncDirectory(_ dir: URL) {
        let path = dir.standardizedFileURL.path
        guard isRunning, path != lastSyncedPath, isIdle else { return }
        lastSyncedPath = path
        let quoted = "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        write(Data(" cd \(quoted)\r".utf8))
    }

    func clear() {
        screen.reset()
        lineLengths = []
        textView.textStorage?.setAttributedString(NSAttributedString())
        if isIdle { write(Data([0x0C])) } // Ctrl+L: Prompt neu zeichnen
        render()
        focus()
    }

    // MARK: Größe

    private func updateSize(sendToPTY: Bool = true) {
        let size = scrollView.contentSize
        let charWidth = ("M" as NSString).size(withAttributes: [.font: font]).width
        let lineHeight = textView.layoutManager?.defaultLineHeight(for: font) ?? 15
        let inset = textView.textContainerInset
        let cols = max(20, Int((size.width - inset.width * 2 - 2) / max(charWidth, 1)))
        let rows = max(5, Int((size.height - inset.height * 2) / max(lineHeight, 1)))
        guard cols != screen.cols || rows != screen.rows else { return }
        screen.cols = cols
        screen.rows = rows
        if sendToPTY, masterFD >= 0 {
            var ws = winsize(ws_row: UInt16(rows), ws_col: UInt16(cols), ws_xpixel: 0, ws_ypixel: 0)
            // TIOCSWINSZ = _IOW('t', 103, struct winsize)
            _ = ioctl(masterFD, 0x8008_7467, &ws)
            if pid > 0 { kill(pid, SIGWINCH) }
        }
    }

    // MARK: Darstellung

    private func scheduleRender() {
        guard !renderScheduled else { return }
        renderScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.renderScheduled = false
                self?.render()
            }
        }
    }

    private func attributes(_ a: TermAttr) -> [NSAttributedString.Key: Any] {
        if let c = attrCache[a] { return c }
        var fg = TermPalette.color(a.fg) ?? .textColor
        var bg = TermPalette.color(a.bg)
        if a.bold, a.fg >= 0, a.fg < 8 { fg = TermPalette.color(a.fg + 8) ?? fg }
        if a.inverse {
            let oldFg = fg
            fg = bg ?? .textBackgroundColor
            bg = oldFg
        }
        if a.dim { fg = fg.withAlphaComponent(0.6) }
        var d: [NSAttributedString.Key: Any] = [.font: a.bold ? boldFont : font, .foregroundColor: fg]
        if let bg { d[.backgroundColor] = bg }
        if a.underline { d[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if a.italic { d[.obliqueness] = 0.15 }
        attrCache[a] = d
        return d
    }

    private func renderLine(_ line: [TermCell], cursorCol: Int?) -> NSAttributedString {
        let out = NSMutableAttributedString()
        var cells = line
        if let c = cursorCol { while cells.count <= c { cells.append(TermCell(ch: " ", attr: TermAttr())) } }
        var i = 0
        while i < cells.count {
            let a = cells[i].attr
            if cursorCol == i {
                out.append(NSAttributedString(string: String(cells[i].ch), attributes: cursorAttrs))
                i += 1
                continue
            }
            var s = String(cells[i].ch)
            var j = i + 1
            while j < cells.count, cells[j].attr == a, cursorCol != j {
                s.append(cells[j].ch)
                j += 1
            }
            out.append(NSAttributedString(string: s, attributes: attributes(a)))
            i = j
        }
        return out
    }

    func render() {
        guard let storage = textView.textStorage else { return }
        let lines = screen.lines
        let showCursor = isRunning && screen.cursorVisible
        let cursorRow = min(screen.row, lines.count - 1)
        var from = min(screen.dirtyFrom ?? lines.count, lastCursorRow, cursorRow)
        from = max(0, min(from, lineLengths.count, lines.count - 1))
        if storage.length == 0 { from = 0 }
        screen.dirtyFrom = nil
        lastCursorRow = cursorRow

        let wasAtBottom = isScrolledToBottom()

        var offset = 0
        for k in 0..<min(from, lineLengths.count) { offset += lineLengths[k] + 1 }
        offset = min(offset, storage.length)

        let tail = NSMutableAttributedString()
        var newLengths: [Int] = []
        let newline = NSAttributedString(string: "\n", attributes: attributes(TermAttr()))
        for k in from..<lines.count {
            let col = showCursor && k == cursorRow ? min(screen.col, screen.cols - 1) : nil
            let rendered = renderLine(lines[k], cursorCol: col)
            newLengths.append(rendered.length)
            tail.append(rendered)
            if k < lines.count - 1 { tail.append(newline) }
        }
        storage.beginEditing()
        storage.replaceCharacters(in: NSRange(location: offset, length: storage.length - offset), with: tail)
        storage.endEditing()
        if lineLengths.count > from { lineLengths.removeSubrange(from...) }
        lineLengths.append(contentsOf: newLengths)

        if wasAtBottom { scrollToBottom() }
    }

    private func isScrolledToBottom() -> Bool {
        let visible = scrollView.contentView.bounds
        return visible.maxY >= textView.frame.height - 30
    }

    private func scrollToBottom() {
        textView.scrollToEndOfDocument(nil)
    }
}

// MARK: - Eingabe-View

final class TerminalTextView: NSTextView {
    var onInput: ((Data) -> Void)?
    var onPaste: ((String) -> Void)?
    var appCursorKeys: (() -> Bool)?
    private var marked = NSAttributedString()

    override var acceptsFirstResponder: Bool { true }

    private func send(_ s: String) { onInput?(Data(s.utf8)) }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods.contains(.command) {
            super.keyDown(with: event)
            return
        }
        let app = appCursorKeys?() ?? false
        let cursorPrefix = app ? "\u{1B}O" : "\u{1B}["
        let option = mods.contains(.option)
        switch event.keyCode {
        case 126: send(cursorPrefix + "A"); return
        case 125: send(cursorPrefix + "B"); return
        case 124: send(option ? "\u{1B}f" : cursorPrefix + "C"); return
        case 123: send(option ? "\u{1B}b" : cursorPrefix + "D"); return
        case 115: send("\u{1B}[H"); return
        case 119: send("\u{1B}[F"); return
        case 116: send("\u{1B}[5~"); return
        case 121: send("\u{1B}[6~"); return
        case 117: send("\u{1B}[3~"); return
        case 51: send(option ? "\u{1B}\u{7F}" : "\u{7F}"); return
        case 36, 76: send("\r"); return
        case 48: send(mods.contains(.shift) ? "\u{1B}[Z" : "\t"); return
        case 53: send("\u{1B}"); return
        default: break
        }
        if mods.contains(.control), let chars = event.charactersIgnoringModifiers?.lowercased(),
           let scalar = chars.unicodeScalars.first {
            let v = scalar.value
            var code: UInt8?
            if (0x61...0x7A).contains(v) { code = UInt8(v - 0x60) }
            else if v == 0x5B { code = 27 }        // [
            else if v == 0x5C { code = 28 }        // \
            else if v == 0x5D { code = 29 }        // ]
            else if v == 0x20 || v == 0x40 { code = 0 }
            else if v == 0x2F || v == 0x5F || v == 0x2D { code = 31 }
            if let code { onInput?(Data([code])); return }
        }
        // Normale Zeichen über das Eingabesystem (Akzente/Tottasten funktionieren so)
        interpretKeyEvents([event])
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        marked = NSAttributedString()
        let s = (string as? String) ?? (string as? NSAttributedString)?.string ?? ""
        if !s.isEmpty { send(s) }
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if let s = string as? NSAttributedString { marked = s }
        else if let s = string as? String { marked = NSAttributedString(string: s) }
    }

    override func unmarkText() { marked = NSAttributedString() }
    override func hasMarkedText() -> Bool { marked.length > 0 }
    override func markedRange() -> NSRange {
        marked.length > 0 ? NSRange(location: textStorage?.length ?? 0, length: 0) : NSRange(location: NSNotFound, length: 0)
    }

    override func doCommand(by selector: Selector) {
        switch selector {
        case #selector(insertNewline(_:)): send("\r")
        case #selector(deleteBackward(_:)): send("\u{7F}")
        case #selector(insertTab(_:)): send("\t")
        case #selector(cancelOperation(_:)): send("\u{1B}")
        default: break
        }
    }

    override func paste(_ sender: Any?) {
        if let s = NSPasteboard.general.string(forType: .string) {
            onPaste?(s)
        } else if let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self]) as? [URL], !urls.isEmpty {
            onPaste?(urls.map { "'" + $0.path.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " "))
        }
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)) { return true }
        return super.validateUserInterfaceItem(item)
    }

    // Dateien ins Terminal ziehen → Pfade einfügen
    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool { false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pb = sender.draggingPasteboard
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            onPaste?(urls.map { "'" + $0.path.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ") + " ")
            return true
        }
        if let s = pb.string(forType: .string) { onPaste?(s); return true }
        return false
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }
}

// MARK: - Fallback ohne PTY

private struct FallbackCommandRunner: View {
    @Environment(AppState.self) private var app
    @ViewState private var command = ""
    @ViewState private var output = ""
    @ViewState private var process: Process?
    @ViewState private var history: [String] = []
    @ViewState private var historyIndex = 0

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    Text(output)
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                    Color.clear.frame(height: 1).id("end")
                }
                .onChange(of: output) { proxy.scrollTo("end") }
            }
            Divider()
            HStack {
                Text((app.activeDirectory.path as NSString).abbreviatingWithTildeInPath + " $")
                    .font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
                TextField("Befehl", text: $command)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, design: .monospaced))
                    .onSubmit(run)
                    .onKeyPress(.upArrow) {
                        guard !history.isEmpty else { return .handled }
                        historyIndex = max(0, historyIndex - 1)
                        command = history[historyIndex]
                        return .handled
                    }
                    .onKeyPress(.downArrow) {
                        guard !history.isEmpty else { return .handled }
                        historyIndex = min(history.count, historyIndex + 1)
                        command = historyIndex < history.count ? history[historyIndex] : ""
                        return .handled
                    }
                if process != nil {
                    Button("Abbrechen") { process?.interrupt() }
                }
            }
            .padding(6)
        }
    }

    private func run() {
        let cmd = command.trimmingCharacters(in: .whitespaces)
        guard !cmd.isEmpty, process == nil else { return }
        history.append(cmd)
        historyIndex = history.count
        command = ""
        output += "$ \(cmd)\n"
        if cmd == "clear" { output = ""; return }
        if cmd.hasPrefix("cd ") || cmd == "cd" {
            let arg = cmd == "cd" ? "~" : String(cmd.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            let path = (arg as NSString).expandingTildeInPath
            let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : app.activeDirectory.appendingPathComponent(path)
            if url.isBrowsableFolder { app.navigate(to: url) } else { output += "cd: Ordner nicht gefunden\n" }
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-c", cmd]
        p.currentDirectoryURL = app.activeDirectory
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            guard !d.isEmpty else { return }
            let s = String(decoding: d, as: UTF8.self)
                .replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
            DispatchQueue.main.async { output += s }
        }
        p.terminationHandler = { _ in
            DispatchQueue.main.async {
                pipe.fileHandleForReading.readabilityHandler = nil
                process = nil
            }
        }
        do {
            try p.run()
            process = p
        } catch {
            output += "Fehler: \(error.localizedDescription)\n"
        }
    }
}
