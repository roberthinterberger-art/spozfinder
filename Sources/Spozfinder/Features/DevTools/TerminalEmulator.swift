import AppKit

// MARK: - Bildschirm-Modell (minimaler VT100/xterm-Emulator)

struct TermAttr: Hashable {
    /// -1 = Standard, 0…255 = Palette, ≥ 0x1000000 = RGB (0x1RRGGBB)
    var fg: Int = -1
    var bg: Int = -1
    var bold = false
    var dim = false
    var italic = false
    var underline = false
    var inverse = false
}

struct TermCell {
    var ch: Character
    var attr: TermAttr
}

/// Zeilenpuffer mit Scrollback. Der „Bildschirm“ sind die letzten `rows` Zeilen.
final class TermScreen {
    var lines: [[TermCell]] = [[]]
    var row = 0
    var col = 0
    var cols = 80
    var rows = 24
    var attr = TermAttr()
    var cursorVisible = true
    var appCursorKeys = false
    var bracketedPaste = false
    /// Kleinste geänderte Zeile seit dem letzten Rendern
    var dirtyFrom: Int? = 0
    var maxScrollback = 10_000

    private var saved = (row: 0, col: 0)
    private var altSaved: (lines: [[TermCell]], row: Int, col: Int)?
    var isAltScreen: Bool { altSaved != nil }

    /// Antworten an das Programm (z. B. Cursor-Position)
    var respond: ((String) -> Void)?

    var screenTop: Int { max(0, lines.count - rows) }

    // Parser-Zustand
    private enum State { case ground, escape, csi, osc, oscEscape, charset }
    private var state = State.ground
    private var csiParams = ""
    private var pendingBytes: [UInt8] = []

    func markDirty(_ r: Int) { dirtyFrom = min(dirtyFrom ?? r, max(0, r)) }

    func reset() {
        lines = [[]]
        row = 0
        col = 0
        attr = TermAttr()
        altSaved = nil
        dirtyFrom = 0
    }

    private func ensureRow(_ r: Int) {
        while lines.count <= r { lines.append([]) }
    }

    private func trimScrollback() {
        guard !isAltScreen, lines.count > maxScrollback + 1000 else { return }
        let drop = lines.count - maxScrollback
        lines.removeFirst(drop)
        row = max(0, row - drop)
        dirtyFrom = 0
    }

    // MARK: Eingabe

    func feed(_ data: Data) {
        var bytes = pendingBytes
        bytes.append(contentsOf: data)
        pendingBytes = []
        // Unvollständige UTF-8-Sequenz am Ende zurückhalten
        var cut = bytes.count
        var back = 0
        var i = bytes.count - 1
        while i >= 0 && back < 4 {
            let b = bytes[i]
            if b & 0xC0 == 0x80 { back += 1; i -= 1; continue }
            if b & 0x80 != 0 {
                let need = b & 0xE0 == 0xC0 ? 2 : b & 0xF0 == 0xE0 ? 3 : b & 0xF8 == 0xF0 ? 4 : 1
                if back + 1 < need { cut = i }
            }
            break
        }
        if cut < bytes.count {
            pendingBytes = Array(bytes[cut...])
            bytes.removeLast(bytes.count - cut)
        }
        let text = String(decoding: bytes, as: UTF8.self)
        for scalar in text.unicodeScalars { process(scalar) }
        trimScrollback()
    }

    private func process(_ s: Unicode.Scalar) {
        let v = s.value
        switch state {
        case .ground:
            ground(s)
        case .escape:
            escape(s)
        case .csi:
            if (0x30...0x3F).contains(v) {
                csiParams.unicodeScalars.append(s)
            } else if (0x20...0x2F).contains(v) {
                // Zwischenzeichen ignorieren
            } else if (0x40...0x7E).contains(v) {
                executeCSI(Character(s))
                state = .ground
            } else if v == 0x1B {
                state = .escape
            } else if v < 0x20 {
                control(s)
            } else {
                state = .ground
            }
        case .osc:
            if v == 0x07 { state = .ground } else if v == 0x1B { state = .oscEscape }
        case .oscEscape:
            state = v == 0x5C ? .ground : .osc
            if v != 0x5C { state = .osc }
        case .charset:
            state = .ground
        }
    }

    private func ground(_ s: Unicode.Scalar) {
        let v = s.value
        if v == 0x1B { state = .escape; return }
        if v < 0x20 || v == 0x7F { control(s); return }
        put(s)
    }

    private func control(_ s: Unicode.Scalar) {
        switch s.value {
        case 0x0D: col = 0
        case 0x0A, 0x0B, 0x0C: lineFeed()
        case 0x08:
            if col >= cols { col = cols - 1 }
            col = max(0, col - 1)
            markDirty(row)
        case 0x09:
            let next = min(cols - 1, (col / 8 + 1) * 8)
            ensureRow(row)
            while lines[row].count < next { lines[row].append(TermCell(ch: " ", attr: TermAttr())) }
            col = next
            markDirty(row)
        default: break
        }
    }

    private func lineFeed() {
        markDirty(row)
        row += 1
        if isAltScreen && row >= rows {
            lines.removeFirst()
            row = rows - 1
            dirtyFrom = 0
        }
        ensureRow(row)
        markDirty(row)
    }

    private func put(_ s: Unicode.Scalar) {
        ensureRow(row)
        // Kombinierende Zeichen (z. B. NFD-Umlaute aus Dateinamen) an das vorige Zeichen hängen
        let cat = s.properties.generalCategory
        if cat == .nonspacingMark || cat == .enclosingMark || cat == .spacingMark || s.value == 0x200D || (0xFE00...0xFE0F).contains(s.value) {
            let c = min(col, lines[row].count) - 1
            if c >= 0 {
                var str = String(lines[row][c].ch)
                str.unicodeScalars.append(s)
                lines[row][c].ch = Character(str)
                markDirty(row)
                return
            }
        }
        if col >= cols {
            col = 0
            lineFeed()
        }
        let cell = TermCell(ch: Character(s), attr: attr)
        if col < lines[row].count {
            lines[row][col] = cell
        } else {
            while lines[row].count < col { lines[row].append(TermCell(ch: " ", attr: TermAttr())) }
            lines[row].append(cell)
        }
        col += 1
        markDirty(row)
    }

    private func escape(_ s: Unicode.Scalar) {
        state = .ground
        switch Character(s) {
        case "[": state = .csi; csiParams = ""
        case "]": state = .osc
        case "(", ")", "*", "+": state = .charset
        case "7": saved = (row - screenTop, col)
        case "8": restoreCursor()
        case "M":
            markDirty(row)
            if row > screenTop { row -= 1 } else if isAltScreen {
                lines.insert([], at: screenTop)
                if lines.count > rows { lines.removeLast() }
                dirtyFrom = 0
            }
        case "D": lineFeed()
        case "E": col = 0; lineFeed()
        case "c": reset()
        default: break
        }
    }

    private func restoreCursor() {
        markDirty(row)
        row = screenTop + saved.row
        col = saved.col
        ensureRow(row)
        markDirty(row)
    }

    // MARK: CSI

    private func executeCSI(_ final: Character) {
        var raw = csiParams
        var priv: Character?
        if let f = raw.first, "?>=<".contains(f) { priv = f; raw.removeFirst() }
        let params = raw.split(separator: ";", omittingEmptySubsequences: false).map { Int($0) }
        func p(_ i: Int, _ def: Int) -> Int {
            guard i < params.count, let v = params[i], v != 0 else { return def }
            return v
        }
        func p0(_ i: Int) -> Int { i < params.count ? (params[i] ?? 0) : 0 }

        if priv == "?" {
            let on = final == "h"
            guard final == "h" || final == "l" else { return }
            for mode in params.compactMap({ $0 }) {
                switch mode {
                case 1: appCursorKeys = on
                case 25: cursorVisible = on; markDirty(row)
                case 2004: bracketedPaste = on
                case 47, 1047, 1049: setAltScreen(on)
                default: break
                }
            }
            return
        }
        if priv != nil { return }

        let top = screenTop
        switch final {
        case "m": sgr(params)
        case "K":
            ensureRow(row)
            switch p0(0) {
            case 0: if col < lines[row].count { lines[row].removeSubrange(col...) }
            case 1:
                let end = min(col, lines[row].count - 1)
                if end >= 0 { for i in 0...end { lines[row][i] = TermCell(ch: " ", attr: TermAttr()) } }
            default: lines[row] = []
            }
            markDirty(row)
        case "J":
            switch p0(0) {
            case 0:
                ensureRow(row)
                if col < lines[row].count { lines[row].removeSubrange(col...) }
                if lines.count > row + 1 { lines.removeSubrange((row + 1)...) }
                markDirty(row)
            case 1:
                for r in top..<row where r < lines.count { lines[r] = [] }
                dirtyFrom = 0
            default:
                // Bildschirm löschen: Inhalt komplett leeren, Cursor-Position relativ beibehalten
                let rel = row - top
                lines = isAltScreen ? Array(repeating: [], count: rows) : [[]]
                row = isAltScreen ? rel : 0
                if !isAltScreen && rel > 0 { row = 0 }
                ensureRow(row)
                dirtyFrom = 0
            }
        case "H", "f":
            markDirty(row)
            row = top + p(0, 1) - 1
            col = min(cols - 1, p(1, 1) - 1)
            ensureRow(row)
            markDirty(row)
        case "A": markDirty(row); row = max(top, row - p(0, 1)); markDirty(row)
        case "B": markDirty(row); row += p(0, 1); ensureRow(row); markDirty(row)
        case "C": col = min(cols - 1, col + p(0, 1)); markDirty(row)
        case "D": col = max(0, min(col, cols) - p(0, 1)); markDirty(row)
        case "E": markDirty(row); row += p(0, 1); col = 0; ensureRow(row); markDirty(row)
        case "F": markDirty(row); row = max(top, row - p(0, 1)); col = 0; markDirty(row)
        case "G", "`": col = min(cols - 1, p(0, 1) - 1); markDirty(row)
        case "d": markDirty(row); row = top + p(0, 1) - 1; ensureRow(row); markDirty(row)
        case "P":
            ensureRow(row)
            let n = min(p(0, 1), max(0, lines[row].count - col))
            if n > 0 { lines[row].removeSubrange(col..<(col + n)) }
            markDirty(row)
        case "@":
            ensureRow(row)
            if col <= lines[row].count {
                lines[row].insert(contentsOf: Array(repeating: TermCell(ch: " ", attr: TermAttr()), count: p(0, 1)), at: col)
                if lines[row].count > cols { lines[row].removeLast(lines[row].count - cols) }
            }
            markDirty(row)
        case "X":
            ensureRow(row)
            for i in col..<(col + p(0, 1)) where i < lines[row].count { lines[row][i] = TermCell(ch: " ", attr: TermAttr()) }
            markDirty(row)
        case "L":
            ensureRow(row)
            for _ in 0..<p(0, 1) {
                lines.insert([], at: row)
                if isAltScreen && lines.count > rows { lines.removeLast() }
            }
            dirtyFrom = min(dirtyFrom ?? row, row)
        case "M":
            for _ in 0..<p(0, 1) where row < lines.count {
                lines.remove(at: row)
                if isAltScreen { lines.append([]) }
            }
            ensureRow(row)
            dirtyFrom = min(dirtyFrom ?? row, row)
        case "s": saved = (row - top, col)
        case "u": restoreCursor()
        case "n":
            if p0(0) == 6 { respond?("\u{1B}[\(row - top + 1);\(col + 1)R") }
            else if p0(0) == 5 { respond?("\u{1B}[0n") }
        case "c": respond?("\u{1B}[?1;2c")
        default: break
        }
    }

    private func setAltScreen(_ on: Bool) {
        if on, altSaved == nil {
            altSaved = (lines, row, col)
            lines = Array(repeating: [], count: rows)
            row = 0
            col = 0
        } else if !on, let s = altSaved {
            lines = s.lines
            row = s.row
            col = s.col
            altSaved = nil
        }
        dirtyFrom = 0
    }

    private func sgr(_ params: [Int?]) {
        let ps = params.isEmpty ? [0] : params.map { $0 ?? 0 }
        var i = 0
        while i < ps.count {
            let v = ps[i]
            switch v {
            case 0: attr = TermAttr()
            case 1: attr.bold = true
            case 2: attr.dim = true
            case 3: attr.italic = true
            case 4: attr.underline = true
            case 7: attr.inverse = true
            case 22: attr.bold = false; attr.dim = false
            case 23: attr.italic = false
            case 24: attr.underline = false
            case 27: attr.inverse = false
            case 30...37: attr.fg = v - 30
            case 39: attr.fg = -1
            case 40...47: attr.bg = v - 40
            case 49: attr.bg = -1
            case 90...97: attr.fg = v - 90 + 8
            case 100...107: attr.bg = v - 100 + 8
            case 38, 48:
                var color: Int?
                if i + 2 < ps.count, ps[i + 1] == 5 {
                    color = ps[i + 2]
                    i += 2
                } else if i + 4 < ps.count, ps[i + 1] == 2 {
                    color = 0x1000000 | (ps[i + 2] & 0xFF) << 16 | (ps[i + 3] & 0xFF) << 8 | (ps[i + 4] & 0xFF)
                    i += 4
                }
                if let c = color { if v == 38 { attr.fg = c } else { attr.bg = c } }
            default: break
            }
            i += 1
        }
    }
}

// MARK: - Farben

enum TermPalette {
    static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { ap in
            ap.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }

    static let base: [NSColor] = [
        dynamic(light: NSColor(white: 0.0, alpha: 1), dark: NSColor(white: 0.35, alpha: 1)),         // schwarz
        dynamic(light: NSColor(srgbRed: 0.76, green: 0.12, blue: 0.10, alpha: 1), dark: .systemRed),  // rot
        dynamic(light: NSColor(srgbRed: 0.10, green: 0.55, blue: 0.12, alpha: 1), dark: .systemGreen),// grün
        dynamic(light: NSColor(srgbRed: 0.65, green: 0.50, blue: 0.0, alpha: 1), dark: .systemYellow),// gelb
        dynamic(light: NSColor(srgbRed: 0.10, green: 0.25, blue: 0.80, alpha: 1), dark: .systemBlue), // blau
        dynamic(light: NSColor(srgbRed: 0.65, green: 0.15, blue: 0.65, alpha: 1), dark: .systemPink), // magenta
        dynamic(light: NSColor(srgbRed: 0.05, green: 0.55, blue: 0.60, alpha: 1), dark: .systemTeal), // cyan
        dynamic(light: NSColor(white: 0.55, alpha: 1), dark: NSColor(white: 0.85, alpha: 1)),         // weiß
        dynamic(light: NSColor(white: 0.40, alpha: 1), dark: NSColor(white: 0.55, alpha: 1)),         // hell schwarz
        dynamic(light: NSColor(srgbRed: 0.90, green: 0.20, blue: 0.20, alpha: 1), dark: NSColor(srgbRed: 1, green: 0.45, blue: 0.42, alpha: 1)),
        dynamic(light: NSColor(srgbRed: 0.20, green: 0.65, blue: 0.20, alpha: 1), dark: NSColor(srgbRed: 0.45, green: 0.90, blue: 0.45, alpha: 1)),
        dynamic(light: NSColor(srgbRed: 0.75, green: 0.60, blue: 0.0, alpha: 1), dark: NSColor(srgbRed: 1, green: 0.90, blue: 0.40, alpha: 1)),
        dynamic(light: NSColor(srgbRed: 0.25, green: 0.40, blue: 0.95, alpha: 1), dark: NSColor(srgbRed: 0.45, green: 0.62, blue: 1, alpha: 1)),
        dynamic(light: NSColor(srgbRed: 0.80, green: 0.25, blue: 0.80, alpha: 1), dark: NSColor(srgbRed: 1, green: 0.50, blue: 1, alpha: 1)),
        dynamic(light: NSColor(srgbRed: 0.10, green: 0.65, blue: 0.70, alpha: 1), dark: NSColor(srgbRed: 0.45, green: 0.95, blue: 1, alpha: 1)),
        dynamic(light: NSColor(white: 0.25, alpha: 1), dark: NSColor(white: 1, alpha: 1)),
    ]

    static func color(_ idx: Int) -> NSColor? {
        if idx < 0 { return nil }
        if idx >= 0x1000000 {
            return NSColor(srgbRed: CGFloat((idx >> 16) & 0xFF) / 255, green: CGFloat((idx >> 8) & 0xFF) / 255,
                           blue: CGFloat(idx & 0xFF) / 255, alpha: 1)
        }
        if idx < 16 { return base[idx] }
        if idx < 232 {
            let n = idx - 16
            let steps: [CGFloat] = [0, 95, 135, 175, 215, 255]
            return NSColor(srgbRed: steps[n / 36] / 255, green: steps[(n / 6) % 6] / 255, blue: steps[n % 6] / 255, alpha: 1)
        }
        if idx < 256 {
            let g = CGFloat(8 + (idx - 232) * 10) / 255
            return NSColor(srgbRed: g, green: g, blue: g, alpha: 1)
        }
        return nil
    }
}
