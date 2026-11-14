import Foundation

// MARK: - Regeln

enum RenameRuleKind: String, CaseIterable, Identifiable, Codable {
    case replace, insert, number, date, caseChange, remove, ext, whitespace
    var id: String { rawValue }
    var title: String {
        switch self {
        case .replace: "Ersetzen"
        case .insert: "Text einfügen"
        case .number: "Nummerieren"
        case .date: "Datum einfügen"
        case .caseChange: "Groß-/Kleinschreibung"
        case .remove: "Zeichen entfernen"
        case .ext: "Erweiterung"
        case .whitespace: "Leerzeichen"
        }
    }
    var icon: String {
        switch self {
        case .replace: "arrow.left.arrow.right"
        case .insert: "text.insert"
        case .number: "number"
        case .date: "calendar"
        case .caseChange: "textformat"
        case .remove: "delete.left"
        case .ext: "doc.badge.gearshape"
        case .whitespace: "space"
        }
    }
}

enum InsertPosition: String, CaseIterable, Identifiable, Codable {
    case prefix, suffix, index
    var id: String { rawValue }
    var title: String {
        switch self { case .prefix: "Am Anfang"; case .suffix: "Am Ende"; case .index: "An Position" }
    }
}

enum DateSource: String, CaseIterable, Identifiable, Codable {
    case modified, created, today
    var id: String { rawValue }
    var title: String {
        switch self { case .modified: "Änderungsdatum"; case .created: "Erstelldatum"; case .today: "Heute" }
    }
}

enum CaseStyle: String, CaseIterable, Identifiable, Codable {
    case lower, upper, title, sentence
    var id: String { rawValue }
    var title: String {
        switch self { case .lower: "alles klein"; case .upper: "ALLES GROSS"; case .title: "Wörter Groß"; case .sentence: "Satzanfang groß" }
    }
}

enum RemoveMode: String, CaseIterable, Identifiable, Codable {
    case first, last, range
    var id: String { rawValue }
    var title: String {
        switch self { case .first: "Erste n Zeichen"; case .last: "Letzte n Zeichen"; case .range: "Bereich" }
    }
}

enum ExtMode: String, CaseIterable, Identifiable, Codable {
    case change, remove, lower, upper
    var id: String { rawValue }
    var title: String {
        switch self { case .change: "Ändern in"; case .remove: "Entfernen"; case .lower: "klein"; case .upper: "GROSS" }
    }
}

enum WhitespaceMode: String, CaseIterable, Identifiable, Codable {
    case trim, collapse, replaceSpaces, toSpaces
    var id: String { rawValue }
    var title: String {
        switch self {
        case .trim: "Anfang/Ende trimmen"
        case .collapse: "Mehrfache zusammenfassen"
        case .replaceSpaces: "Leerzeichen ersetzen durch"
        case .toSpaces: "_ und - zu Leerzeichen"
        }
    }
}

struct RenameRule: Identifiable, Equatable, Codable {
    var id = UUID()
    var kind: RenameRuleKind
    var enabled = true

    // Ersetzen
    var find = ""
    var replaceWith = ""
    var useRegex = false
    var caseSensitive = false
    var onlyFirst = false
    // Einfügen
    var text = ""
    var insertPosition: InsertPosition = .suffix
    var insertIndex = 0
    // Nummerieren
    var start = 1
    var step = 1
    var padding = 2
    var numberPosition: InsertPosition = .suffix
    var numberIndex = 0
    var separator = " "
    // Datum
    var dateSource: DateSource = .modified
    var dateFormat = "yyyy-MM-dd"
    var datePosition: InsertPosition = .prefix
    var dateSeparator = "_"
    // Schreibweise
    var caseStyle: CaseStyle = .lower
    // Entfernen
    var removeMode: RemoveMode = .first
    var removeCount = 1
    var removeFrom = 0
    // Erweiterung
    var extMode: ExtMode = .change
    var newExtension = ""
    // Leerzeichen
    var wsMode: WhitespaceMode = .trim
    var wsReplacement = "_"

    init(kind: RenameRuleKind) { self.kind = kind }
}

struct RenameInput: Equatable {
    var url: URL
    var isDirectory: Bool
    var modified: Date?
    var created: Date?
    var name: String { url.lastPathComponent }

    init(url: URL, isDirectory: Bool = false, modified: Date? = nil, created: Date? = nil) {
        self.url = url
        self.isDirectory = isDirectory
        self.modified = modified
        self.created = created
    }
}

enum RenameIssue: Equatable {
    case empty, invalidCharacters, duplicate, exists, invalidRegex

    var message: String {
        switch self {
        case .empty: "Leerer Name"
        case .invalidCharacters: "Ungültige Zeichen (/ oder :)"
        case .duplicate: "Doppelter Zielname"
        case .exists: "Datei existiert bereits"
        case .invalidRegex: "Ungültiger regulärer Ausdruck"
        }
    }
}

struct RenameStep: Equatable {
    var from: URL
    var to: URL
}

// MARK: - Logik

enum BatchRenamer {

    /// Wendet alle aktiven Regeln auf alle Eingaben an und liefert die neuen Namen.
    static func newNames(for inputs: [RenameInput], rules: [RenameRule], protectExtension: Bool, now: Date = Date()) -> [String] {
        let active = rules.filter(\.enabled)
        var formatters: [UUID: DateFormatter] = [:]
        for r in active where r.kind == .date {
            let f = DateFormatter()
            f.locale = Locale(identifier: "de_DE")
            f.dateFormat = r.dateFormat.isEmpty ? "yyyy-MM-dd" : r.dateFormat
            formatters[r.id] = f
        }
        return inputs.enumerated().map { index, input in
            var (base, ext) = split(input.name, isDirectory: input.isDirectory)
            if !protectExtension {
                base = input.name
                ext = nil
            }
            for rule in active {
                if rule.kind == .ext {
                    if protectExtension {
                        ext = applyExt(rule, ext)
                    } else {
                        let (b, e) = split(base, isDirectory: input.isDirectory)
                        let newExt = applyExt(rule, e)
                        base = join(b, newExt)
                    }
                } else {
                    base = apply(rule, to: base, index: index, input: input, formatter: formatters[rule.id], now: now)
                }
            }
            return join(base, ext)
        }
    }

    static func split(_ name: String, isDirectory: Bool) -> (String, String?) {
        guard !isDirectory else { return (name, nil) }
        let ns = name as NSString
        let ext = ns.pathExtension
        // ".bashrc" hat keine Erweiterung
        guard !ext.isEmpty, ns.deletingPathExtension.isEmpty == false else { return (name, nil) }
        return (ns.deletingPathExtension, ext)
    }

    static func join(_ base: String, _ ext: String?) -> String {
        guard let ext, !ext.isEmpty else { return base }
        return base + "." + ext
    }

    static func applyExt(_ rule: RenameRule, _ ext: String?) -> String? {
        switch rule.extMode {
        case .change:
            let e = rule.newExtension.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            return e.isEmpty ? nil : e
        case .remove: return nil
        case .lower: return ext?.lowercased()
        case .upper: return ext?.uppercased()
        }
    }

    static func insert(_ text: String, into s: String, position: InsertPosition, index: Int) -> String {
        switch position {
        case .prefix: return text + s
        case .suffix: return s + text
        case .index:
            let i = max(0, min(index, s.count))
            let idx = s.index(s.startIndex, offsetBy: i)
            return String(s[..<idx]) + text + String(s[idx...])
        }
    }

    static func apply(_ rule: RenameRule, to s: String, index: Int, input: RenameInput, formatter: DateFormatter?, now: Date) -> String {
        switch rule.kind {
        case .replace:
            guard !rule.find.isEmpty else { return s }
            if rule.useRegex {
                let opts: NSRegularExpression.Options = rule.caseSensitive ? [] : [.caseInsensitive]
                guard let re = try? NSRegularExpression(pattern: rule.find, options: opts) else { return s }
                let ns = s as NSString
                if rule.onlyFirst {
                    guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return s }
                    let rep = re.replacementString(for: m, in: s, offset: 0, template: rule.replaceWith)
                    return ns.replacingCharacters(in: m.range, with: rep)
                }
                return re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: ns.length), withTemplate: rule.replaceWith)
            }
            let opts: String.CompareOptions = rule.caseSensitive ? [] : [.caseInsensitive]
            if rule.onlyFirst {
                guard let r = s.range(of: rule.find, options: opts) else { return s }
                return s.replacingCharacters(in: r, with: rule.replaceWith)
            }
            return s.replacingOccurrences(of: rule.find, with: rule.replaceWith, options: opts)

        case .insert:
            return insert(rule.text, into: s, position: rule.insertPosition, index: rule.insertIndex)

        case .number:
            let n = rule.start + index * rule.step
            var num = String(abs(n))
            if num.count < rule.padding { num = String(repeating: "0", count: rule.padding - num.count) + num }
            if n < 0 { num = "-" + num }
            let piece: String
            switch rule.numberPosition {
            case .prefix: piece = num + rule.separator
            case .suffix: piece = rule.separator + num
            case .index: piece = num
            }
            return insert(piece, into: s, position: rule.numberPosition, index: rule.numberIndex)

        case .date:
            let date: Date?
            switch rule.dateSource {
            case .modified: date = input.modified
            case .created: date = input.created
            case .today: date = now
            }
            guard let date, let formatter else { return s }
            let d = formatter.string(from: date)
            let piece: String
            switch rule.datePosition {
            case .prefix: piece = d + rule.dateSeparator
            case .suffix: piece = rule.dateSeparator + d
            case .index: piece = d
            }
            return insert(piece, into: s, position: rule.datePosition, index: 0)

        case .caseChange:
            switch rule.caseStyle {
            case .lower: return s.lowercased()
            case .upper: return s.uppercased()
            case .title: return s.capitalized
            case .sentence:
                let lower = s.lowercased()
                guard let first = lower.first else { return s }
                return first.uppercased() + lower.dropFirst()
            }

        case .remove:
            let n = max(0, rule.removeCount)
            switch rule.removeMode {
            case .first: return String(s.dropFirst(n))
            case .last: return String(s.dropLast(n))
            case .range:
                let from = max(0, min(rule.removeFrom, s.count))
                let to = min(s.count, from + n)
                let a = s.index(s.startIndex, offsetBy: from)
                let b = s.index(s.startIndex, offsetBy: to)
                return String(s[..<a]) + String(s[b...])
            }

        case .whitespace:
            switch rule.wsMode {
            case .trim: return s.trimmingCharacters(in: .whitespaces)
            case .collapse: return s.replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
            case .replaceSpaces: return s.replacingOccurrences(of: " ", with: rule.wsReplacement)
            case .toSpaces:
                return s.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
            }

        case .ext:
            return s
        }
    }

    static func regexError(in rules: [RenameRule]) -> Bool {
        rules.contains { $0.enabled && $0.kind == .replace && $0.useRegex && !$0.find.isEmpty
            && (try? NSRegularExpression(pattern: $0.find)) == nil }
    }

    /// Prüft die neuen Namen. `exists` ist injizierbar (Tests).
    static func issues(for inputs: [RenameInput], newNames: [String],
                       exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> [RenameIssue?] {
        let sourcePaths = Set(inputs.map { $0.url.standardizedFileURL.path.lowercased() })
        var counts: [String: Int] = [:]
        let targets = zip(inputs, newNames).map { input, name in
            input.url.deletingLastPathComponent().appendingPathComponent(name).standardizedFileURL
        }
        for t in targets { counts[t.path.lowercased(), default: 0] += 1 }

        return zip(zip(inputs, newNames), targets).map { pair, target in
            let (input, name) = pair
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || name == "." || name == ".." { return .empty }
            if name.contains("/") || name.contains(":") { return .invalidCharacters }
            if counts[target.path.lowercased(), default: 0] > 1 { return .duplicate }
            if name != input.name, !sourcePaths.contains(target.path.lowercased()), exists(target) { return .exists }
            return nil
        }
    }

    /// Erzeugt eine sichere Reihenfolge von Umbenennungen. Ketten und Tausch (A→B, B→A)
    /// und reine Groß/Klein-Änderungen laufen über temporäre Namen.
    static func plan(_ renames: [(URL, String)]) -> [RenameStep] {
        struct Pending { var src: URL; var dst: URL; var finalAfterTemp: Bool }
        var pending: [Pending] = []
        var steps: [RenameStep] = []
        var deferred: [RenameStep] = []

        for (url, name) in renames {
            let src = url.standardizedFileURL
            let dst = src.deletingLastPathComponent().appendingPathComponent(name).standardizedFileURL
            guard src.path != dst.path else { continue }
            if src.path.lowercased() == dst.path.lowercased() {
                // Nur Groß/Klein: über Temp-Namen, der Rest wird am Ende erledigt
                let tmp = tempURL(for: src)
                steps.append(RenameStep(from: src, to: tmp))
                deferred.append(RenameStep(from: tmp, to: dst))
            } else {
                pending.append(Pending(src: src, dst: dst, finalAfterTemp: false))
            }
        }

        var occupied = Set(pending.map { $0.src.path.lowercased() })
        while !pending.isEmpty {
            var progressed = false
            var i = 0
            while i < pending.count {
                let p = pending[i]
                if !occupied.contains(p.dst.path.lowercased()) {
                    steps.append(RenameStep(from: p.src, to: p.dst))
                    occupied.remove(p.src.path.lowercased())
                    pending.remove(at: i)
                    progressed = true
                } else {
                    i += 1
                }
            }
            if !progressed, var p = pending.first {
                // Zyklus: ersten Eintrag auf Temp-Namen ausweichen
                let tmp = tempURL(for: p.src)
                steps.append(RenameStep(from: p.src, to: tmp))
                occupied.remove(p.src.path.lowercased())
                occupied.insert(tmp.path.lowercased())
                p.src = tmp
                pending[0] = p
            }
        }
        return steps + deferred
    }

    static func tempURL(for url: URL) -> URL {
        url.deletingLastPathComponent()
            .appendingPathComponent(".spozfinder-rename-\(UUID().uuidString.prefix(8))-\(url.lastPathComponent)")
    }
}
