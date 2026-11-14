import AppKit

struct MovePair: Sendable {
    let original: URL
    let current: URL
}

/// Rückgängig-Eintrag
enum UndoEntry: Sendable {
    case moved([MovePair])      // original → aktueller Ort (Umbenennen/Bewegen)
    case created([URL])         // Kopieren/Duplizieren/Erstellen/Entpacken/Komprimieren
    case trashed([MovePair])    // original → Ort im Papierkorb

    var title: String {
        switch self {
        case .moved(let p): p.allSatisfy { $0.original.deletingLastPathComponent().path == $0.current.deletingLastPathComponent().path }
            ? "Umbenennen" : "Bewegen"
        case .created: "Erstellen/Kopieren"
        case .trashed: "In den Papierkorb legen"
        }
    }
}

private struct CopyPair: Sendable {
    let src: URL
    let dst: URL
    let replace: Bool
}

private enum ConflictChoice { case replace, keepBoth, skip, cancel }

/// Alle Dateivorgänge. Lange Arbeiten laufen auf Hintergrund-Threads.
@MainActor @Observable
final class FileOperationQueue {
    static let shared = FileOperationQueue()

    private(set) var operations: [FileOperation] = []
    private var undoStack: [UndoEntry] = []

    var activeCount: Int { operations.filter(\.isRunning).count }
    var canUndo: Bool { !undoStack.isEmpty }
    var undoTitle: String? { undoStack.last.map { "Rückgängig: \($0.title)" } }

    static func isArchive(_ url: URL) -> Bool {
        ["zip", "tar", "gz", "tgz", "bz2", "tbz", "tbz2", "xz", "txz", "7z", "rar"].contains(url.pathExtension.lowercased())
    }

    func clearFinished() { operations.removeAll { !$0.isRunning } }

    // MARK: Kopieren / Bewegen

    func copy(_ urls: [URL], to destination: URL) { transfer(urls, to: destination, move: false) }
    func move(_ urls: [URL], to destination: URL) { transfer(urls, to: destination, move: true) }

    private func transfer(_ urls: [URL], to destination: URL, move: Bool) {
        let sources = urls.map(\.standardizedFileURL)
        let dest = destination.standardizedFileURL
        guard !sources.isEmpty else { return }
        Task { @MainActor in
            guard let pairs = self.resolve(sources, into: dest, move: move), !pairs.isEmpty else { return }
            let verb = move ? "Bewege" : "Kopiere"
            let what = pairs.count == 1 ? "„\(pairs[0].src.lastPathComponent)“" : "\(pairs.count) Objekte"
            let op = FileOperation(kind: move ? .move : .copy, title: "\(verb) \(what) nach „\(dest.displayName)“", destination: dest)
            let touched = [dest] + (move ? Array(Set(pairs.map { $0.src.deletingLastPathComponent() })) : [])
            self.launch(op, touched: touched) { sink, token in
                try Self.performTransfer(pairs, move: move, sink: sink, token: token)
            }
        }
    }

    /// Zielnamen bestimmen und Konflikte klären (NSAlert). nil = abgebrochen.
    private func resolve(_ sources: [URL], into dest: URL, move: Bool) -> [CopyPair]? {
        var pairs: [CopyPair] = []
        var reserved = Set<String>()
        var applyAll: ConflictChoice?
        for (i, src) in sources.enumerated() {
            if dest.path == src.path || dest.path.hasPrefix(src.path + "/") {
                showError("„\(src.lastPathComponent)“ kann nicht in sich selbst \(move ? "bewegt" : "kopiert") werden.")
                continue
            }
            var target = dest.appendingPathComponent(src.lastPathComponent)
            var replace = false
            if target.path == src.path {
                if move { continue }                       // bereits dort
                target = FileEngine.uniqueURL(for: src, copySuffix: true, reserved: reserved)
            } else if FileEngine.itemExists(target) || reserved.contains(target.path.lowercased()) {
                if src.path.hasPrefix(target.path + "/") {
                    showError("„\(target.lastPathComponent)“ kann nicht ersetzt werden, weil es „\(src.lastPathComponent)“ enthält.")
                    continue
                }
                let choice: ConflictChoice
                if let all = applyAll { choice = all } else {
                    let (c, forAll) = askConflict(name: target.lastPathComponent, remaining: sources.count - i)
                    choice = c
                    if forAll { applyAll = c }
                }
                switch choice {
                case .cancel: return nil
                case .skip: continue
                case .keepBoth: target = FileEngine.uniqueURL(for: target, copySuffix: false, reserved: reserved)
                case .replace: replace = true
                }
            }
            reserved.insert(target.path.lowercased())
            pairs.append(CopyPair(src: src, dst: target, replace: replace))
        }
        return pairs
    }

    private func askConflict(name: String, remaining: Int) -> (ConflictChoice, Bool) {
        let alert = NSAlert()
        alert.messageText = "„\(name)“ existiert bereits am Zielort."
        alert.informativeText = "Ersetzen legt das vorhandene Objekt in den Papierkorb."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Beide behalten")
        alert.addButton(withTitle: "Ersetzen")
        alert.addButton(withTitle: "Überspringen")
        alert.addButton(withTitle: "Abbrechen")
        if remaining > 1 {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "Für alle anwenden"
        }
        let r = alert.runModal()
        let forAll = alert.suppressionButton?.state == .on
        switch r {
        case .alertFirstButtonReturn: return (.keepBoth, forAll)
        case .alertSecondButtonReturn: return (.replace, forAll)
        case .alertThirdButtonReturn: return (.skip, forAll)
        default: return (.cancel, false)
        }
    }

    nonisolated private static func performTransfer(_ pairs: [CopyPair], move: Bool, sink: ProgressSink, token: CancelToken) throws -> UndoEntry? {
        let fm = FileManager.default
        sink.setPhase("Größe wird berechnet …", indeterminate: true)
        // Auf demselben Volume reicht ein schnelles Umbenennen.
        let fast = pairs.map { move && FileEngine.volume(of: $0.src) == FileEngine.volume(of: $0.dst.deletingLastPathComponent()) }
        var totalBytes: Int64 = 0, totalFiles = 0
        var sizes: [(Int64, Int)] = []
        for (i, p) in pairs.enumerated() {
            try token.check()
            let m = fast[i] ? (Int64(0), 1) : FileEngine.measure(p.src, token: token)
            sizes.append(m)
            totalBytes += m.0
            totalFiles += m.1
        }
        sink.setTotals(bytes: totalBytes, files: totalFiles)
        sink.setPhase(move ? "Bewegen …" : "Kopieren …")

        var moved: [MovePair] = []
        var created: [URL] = []
        for (i, p) in pairs.enumerated() {
            try token.check()
            if p.replace, FileEngine.itemExists(p.dst) {
                try fm.trashItem(at: p.dst, resultingItemURL: nil)
            }
            if fast[i] {
                sink.beginFile(p.src.lastPathComponent)
                try fm.moveItem(at: p.src, to: p.dst)
                sink.fileDone()
                moved.append(MovePair(original: p.src, current: p.dst))
            } else {
                do {
                    try FileEngine.copyTree(p.src, p.dst, sink: sink, token: token)
                } catch {
                    try? fm.removeItem(at: p.dst)   // unvollständige Kopie entfernen
                    throw error
                }
                if move {
                    try fm.removeItem(at: p.src)
                    moved.append(MovePair(original: p.src, current: p.dst))
                } else {
                    created.append(p.dst)
                }
            }
        }
        return move ? .moved(moved) : .created(created)
    }

    // MARK: Papierkorb

    func trash(_ urls: [URL]) {
        let items = urls.map(\.standardizedFileURL)
        guard !items.isEmpty else { return }
        let what = items.count == 1 ? "„\(items[0].lastPathComponent)“" : "\(items.count) Objekte"
        let op = FileOperation(kind: .trash, title: "\(what) in den Papierkorb", destination: nil)
        launch(op, touched: Array(Set(items.map { $0.deletingLastPathComponent() }))) { sink, token in
            sink.setTotals(bytes: 0, files: items.count)
            sink.setPhase("In den Papierkorb …")
            var done: [MovePair] = []
            for u in items {
                try token.check()
                sink.beginFile(u.lastPathComponent)
                var out: NSURL?
                do {
                    try FileManager.default.trashItem(at: u, resultingItemURL: &out)
                } catch {
                    throw FileOpError(message: "„\(u.lastPathComponent)“ konnte nicht in den Papierkorb gelegt werden: \(error.localizedDescription)")
                }
                if let t = out as URL? { done.append(MovePair(original: u, current: t)) }
                sink.fileDone()
            }
            return done.isEmpty ? nil : .trashed(done)
        }
    }

    // MARK: Duplizieren

    func duplicate(_ urls: [URL]) {
        var reserved = Set<String>()
        var pairs: [CopyPair] = []
        for u in urls.map(\.standardizedFileURL) {
            let t = FileEngine.uniqueURL(for: u, copySuffix: true, reserved: reserved)
            reserved.insert(t.path.lowercased())
            pairs.append(CopyPair(src: u, dst: t, replace: false))
        }
        guard !pairs.isEmpty else { return }
        let what = pairs.count == 1 ? "„\(pairs[0].src.lastPathComponent)“" : "\(pairs.count) Objekte"
        let op = FileOperation(kind: .duplicate, title: "Dupliziere \(what)", destination: pairs[0].src.deletingLastPathComponent())
        launch(op, touched: Array(Set(pairs.map { $0.dst.deletingLastPathComponent() }))) { [pairs] sink, token in
            try Self.performTransfer(pairs, move: false, sink: sink, token: token)
        }
    }

    // MARK: Komprimieren / Entpacken

    func compress(_ urls: [URL]) {
        let items = urls.map(\.standardizedFileURL)
        guard let first = items.first else { return }
        let dir = first.deletingLastPathComponent()
        let name = items.count == 1 ? "\(first.lastPathComponent).zip" : "Archiv.zip"
        let out = FileEngine.uniqueURL(for: dir.appendingPathComponent(name), copySuffix: false)
        let op = FileOperation(kind: .compress, title: "Komprimiere \(items.count == 1 ? "„\(first.lastPathComponent)“" : "\(items.count) Objekte") → \(out.lastPathComponent)", destination: dir)
        launch(op, touched: [dir]) { sink, token in
            sink.setPhase("Komprimieren …", indeterminate: true)
            sink.beginFile(out.lastPathComponent)
            do {
                if items.count == 1 {
                    try FileEngine.run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", first.path, out.path], token: token)
                } else {
                    let staging = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                              appropriateFor: dir, create: true)
                    defer { try? FileManager.default.removeItem(at: staging) }
                    for u in items {
                        try token.check()
                        try FileManager.default.copyItem(at: u, to: staging.appendingPathComponent(u.lastPathComponent))
                    }
                    try FileEngine.run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", staging.path, out.path], token: token)
                }
            } catch {
                try? FileManager.default.removeItem(at: out)
                throw error
            }
            return .created([out])
        }
    }

    func extract(_ url: URL) {
        let archive = url.standardizedFileURL
        let name = archive.lastPathComponent.lowercased()
        let dir = archive.deletingLastPathComponent()
        let tarSuffixes = [".tar", ".tar.gz", ".tgz", ".tar.bz2", ".tbz", ".tbz2", ".tar.xz", ".txz"]
        let isZip = name.hasSuffix(".zip")
        let isTar = tarSuffixes.contains { name.hasSuffix($0) }
        let single: String? = name.hasSuffix(".gz") ? "/usr/bin/gzip" : name.hasSuffix(".bz2") ? "/usr/bin/bzip2"
            : name.hasSuffix(".xz") ? "/usr/bin/xz" : nil
        guard isZip || isTar || single != nil else {
            NSWorkspace.shared.open(archive)   // 7z, rar … → Standard-Programm
            return
        }
        // Basisname ohne Archiv-Endungen
        var base = archive.lastPathComponent
        for s in (tarSuffixes + [".zip", ".gz", ".bz2", ".xz"]).sorted(by: { $0.count > $1.count }) where base.lowercased().hasSuffix(s) {
            base = String(base.dropLast(s.count)); break
        }
        if base.isEmpty { base = "Archiv" }

        let op = FileOperation(kind: .extract, title: "Entpacke „\(archive.lastPathComponent)“", destination: dir)
        launch(op, touched: [dir]) { [base] sink, token in
            let fm = FileManager.default
            sink.setPhase("Entpacken …", indeterminate: true)
            sink.beginFile(archive.lastPathComponent)

            if !isZip && !isTar, let tool = single {
                guard fm.isExecutableFile(atPath: tool) else { throw FileOpError(message: "\(tool) ist nicht installiert.") }
                let out = FileEngine.uniqueURL(for: dir.appendingPathComponent(base), copySuffix: false)
                fm.createFile(atPath: out.path, contents: nil)
                let handle = try FileHandle(forWritingTo: out)
                do {
                    try FileEngine.run(tool, ["-dc", archive.path], stdout: handle, token: token)
                    try handle.close()
                } catch {
                    try? handle.close()
                    try? fm.removeItem(at: out)
                    throw error
                }
                return .created([out])
            }

            let folder = FileEngine.uniqueURL(for: dir.appendingPathComponent(base, isDirectory: true), copySuffix: false)
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            do {
                if isZip {
                    try FileEngine.run("/usr/bin/ditto", ["-x", "-k", archive.path, folder.path], token: token)
                } else {
                    try FileEngine.run("/usr/bin/tar", ["-xf", archive.path, "-C", folder.path], token: token)
                }
            } catch {
                try? fm.removeItem(at: folder)
                throw error
            }
            // Aufräumen + doppelte Verschachtelung vermeiden
            try? fm.removeItem(at: folder.appendingPathComponent("__MACOSX"))
            let content = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: []))?
                .filter { $0.lastPathComponent != ".DS_Store" } ?? []
            if content.count == 1 {
                // Inhalt erst auf einen Temp-Namen heben, dann den (jetzt leeren) Hilfsordner entfernen –
                // so wird aus „sub.zip“ mit Ordner „sub“ wieder „sub“ und nicht „sub 2“.
                let inner = content[0]
                let tmp = dir.appendingPathComponent(".spozfinder-extract-\(UUID().uuidString)")
                if (try? fm.moveItem(at: inner, to: tmp)) != nil {
                    try? fm.removeItem(at: folder)
                    let target = FileEngine.uniqueURL(for: dir.appendingPathComponent(inner.lastPathComponent), copySuffix: false)
                    if (try? fm.moveItem(at: tmp, to: target)) != nil { return .created([target]) }
                    // Fallback: zurück in den Hilfsordner (bzw. neu anlegen), nichts verlieren
                    try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
                    try? fm.moveItem(at: tmp, to: folder.appendingPathComponent(inner.lastPathComponent))
                }
            }
            return .created([folder])
        }
    }

    // MARK: Erstellen / Umbenennen (synchron)

    @discardableResult func createFolder(in directory: URL, name: String) -> URL? {
        guard FileEngine.isValidName(name) else { NSSound.beep(); return nil }
        let u = FileEngine.uniqueURL(for: directory.appendingPathComponent(name.trimmingCharacters(in: .whitespaces), isDirectory: true),
                                     copySuffix: false)
        do {
            try FileManager.default.createDirectory(at: u, withIntermediateDirectories: false)
        } catch { showError(error.localizedDescription); return nil }
        pushUndo(.created([u]))
        return u.standardizedFileURL
    }

    @discardableResult func createFile(in directory: URL, name: String) -> URL? {
        guard FileEngine.isValidName(name) else { NSSound.beep(); return nil }
        let u = FileEngine.uniqueURL(for: directory.appendingPathComponent(name.trimmingCharacters(in: .whitespaces)), copySuffix: false)
        guard FileManager.default.createFile(atPath: u.path, contents: Data()) else {
            showError("Die Datei „\(u.lastPathComponent)“ konnte nicht erstellt werden.")
            return nil
        }
        pushUndo(.created([u]))
        return u.standardizedFileURL
    }

    @discardableResult func rename(_ url: URL, to newName: String) -> URL? {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard FileEngine.isValidName(name) else { NSSound.beep(); return nil }
        let src = url.standardizedFileURL
        let target = src.deletingLastPathComponent().appendingPathComponent(name)
        if target.path == src.path { return src }
        let caseOnly = target.path.lowercased() == src.path.lowercased()
        if !caseOnly && FileEngine.itemExists(target) {
            NSSound.beep()
            showError("„\(name)“ existiert bereits. Bitte einen anderen Namen wählen.")
            return nil
        }
        do {
            if caseOnly {
                let tmp = src.deletingLastPathComponent().appendingPathComponent(".spozfinder-rename-\(UUID().uuidString)")
                try FileManager.default.moveItem(at: src, to: tmp)
                try FileManager.default.moveItem(at: tmp, to: target)
            } else {
                try FileManager.default.moveItem(at: src, to: target)
            }
        } catch {
            showError(error.localizedDescription)
            return nil
        }
        pushUndo(.moved([MovePair(original: src, current: target)]))
        return target
    }

    // MARK: Undo

    func undoLast() {
        guard let entry = undoStack.popLast() else { NSSound.beep(); return }
        let op = FileOperation(kind: .undo, title: "Rückgängig: \(entry.title)", destination: nil)
        var touched: [URL] = []
        switch entry {
        case .moved(let p), .trashed(let p):
            touched = p.flatMap { [$0.original.deletingLastPathComponent(), $0.current.deletingLastPathComponent()] }
        case .created(let u):
            touched = u.map { $0.deletingLastPathComponent() }
        }
        launch(op, touched: Array(Set(touched)), recordUndo: false) { sink, token in
            let fm = FileManager.default
            sink.setPhase("Rückgängig …")
            var problems: [String] = []
            switch entry {
            case .moved(let pairs), .trashed(let pairs):
                sink.setTotals(bytes: 0, files: pairs.count)
                for p in pairs.reversed() {
                    try token.check()
                    sink.beginFile(p.current.lastPathComponent)
                    if p.original.path.lowercased() == p.current.path.lowercased() {
                        // Nur Groß-/Kleinschreibung geändert → über temporären Namen zurück
                        do {
                            let tmp = p.current.deletingLastPathComponent().appendingPathComponent(".spozfinder-undo-\(UUID().uuidString)")
                            try fm.moveItem(at: p.current, to: tmp)
                            try fm.moveItem(at: tmp, to: p.original)
                        } catch { problems.append(error.localizedDescription) }
                    } else if FileEngine.itemExists(p.original) {
                        problems.append("„\(p.original.lastPathComponent)“ existiert bereits.")
                    } else {
                        do {
                            try fm.createDirectory(at: p.original.deletingLastPathComponent(), withIntermediateDirectories: true)
                            try fm.moveItem(at: p.current, to: p.original)
                        } catch { problems.append(error.localizedDescription) }
                    }
                    sink.fileDone()
                }
            case .created(let urls):
                sink.setTotals(bytes: 0, files: urls.count)
                for u in urls {
                    try token.check()
                    sink.beginFile(u.lastPathComponent)
                    if FileEngine.itemExists(u) {
                        do { try fm.trashItem(at: u, resultingItemURL: nil) } catch { problems.append(error.localizedDescription) }
                    }
                    sink.fileDone()
                }
            }
            if !problems.isEmpty { throw FileOpError(message: problems.joined(separator: "\n")) }
            return nil
        }
    }

    /// Fasst die letzten beiden Umbenennen/Bewegen-Einträge zu einem Undo-Schritt zusammen.
    /// Wird vom Stapel-Umbenennen nach jedem Schritt aufgerufen, damit „Rückgängig“ die ganze
    /// Kette (inkl. temporärer Namen) in umgekehrter Reihenfolge zurückdreht.
    func mergeLastTwoMoves() {
        guard undoStack.count >= 2,
              case .moved(let a) = undoStack[undoStack.count - 2],
              case .moved(let b) = undoStack[undoStack.count - 1] else { return }
        undoStack.removeLast(2)
        undoStack.append(.moved(a + b))
    }

    private func pushUndo(_ e: UndoEntry) {
        undoStack.append(e)
        if undoStack.count > 50 { undoStack.removeFirst(undoStack.count - 50) }
    }

    // MARK: Ausführung

    private func launch(_ op: FileOperation, touched: [URL], recordUndo: Bool = true,
                        work: @escaping @Sendable (ProgressSink, CancelToken) throws -> UndoEntry?) {
        operations.insert(op, at: 0)
        if operations.count > 100 { operations.removeLast(operations.count - 100) }
        let sink = ProgressSink(op)
        let token = op.token
        DispatchQueue.global(qos: .userInitiated).async {
            let result: Result<UndoEntry?, Error>
            do { result = .success(try work(sink, token)) } catch { result = .failure(error) }
            sink.flush(force: true)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.finish(op, result, touched: touched, recordUndo: recordUndo)
                }
            }
        }
    }

    private func finish(_ op: FileOperation, _ result: Result<UndoEntry?, Error>, touched: [URL], recordUndo: Bool) {
        op.endDate = Date()
        switch result {
        case .success(let undo):
            op.status = .finished
            op.phase = "Fertig"
            op.isIndeterminate = false
            op.completedBytes = op.totalBytes
            op.completedFiles = op.totalFiles
            if recordUndo, let undo { pushUndo(undo) }
        case .failure(let error):
            if op.token.isCancelled || error is CancellationError {
                op.status = .cancelled
                op.phase = "Abgebrochen"
            } else {
                op.status = .failed
                op.phase = "Fehlgeschlagen"
                op.errorMessage = error.localizedDescription
                NSSound.beep()
            }
        }
        for u in touched { FolderSizeCache.shared.invalidate(u.standardizedFileURL) }
    }

    private func showError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Vorgang nicht möglich"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.runModal()
    }
}
