import SwiftUI

/// Stapel-Umbenennen mit verkettbaren Regeln und Live-Vorschau.
struct BatchRenameView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    let urls: [URL]

    @ViewState private var inputs: [RenameInput] = []
    @ViewState private var rules: [RenameRule] = [RenameRule(kind: .replace)]
    @ViewState private var protectExtension = true
    @ViewState private var onlyChanged = false
    @ViewState private var errorMessage: String?
    @ViewState private var isApplying = false

    private struct PreviewRow: Identifiable {
        let id: URL
        let old: String
        let new: String
        let issue: RenameIssue?
        var changed: Bool { old != new }
    }

    private var preview: [PreviewRow] {
        let names = BatchRenamer.newNames(for: inputs, rules: rules, protectExtension: protectExtension)
        let issues = BatchRenamer.issues(for: inputs, newNames: names)
        let regexBad = BatchRenamer.regexError(in: rules)
        return inputs.indices.map { i in
            PreviewRow(id: inputs[i].url, old: inputs[i].name, new: names[i],
                       issue: regexBad ? .invalidRegex : issues[i])
        }
    }

    var body: some View {
        let rows = preview
        let changedCount = rows.filter(\.changed).count
        let issueCount = rows.filter { $0.issue != nil && $0.changed }.count
            + (BatchRenamer.regexError(in: rules) ? 1 : 0)

        VStack(spacing: 0) {
            HStack {
                Label("Stapel-Umbenennen", systemImage: "character.cursor.ibeam").font(.headline)
                Spacer()
                Text("\(inputs.count) Objekte").foregroundStyle(.secondary)
            }
            .padding(12)
            Divider()
            HSplitView {
                rulesPane
                    .frame(minWidth: 300, idealWidth: 330, maxWidth: 420)
                previewPane(rows)
                    .frame(minWidth: 380)
            }
            Divider()
            HStack {
                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                } else if issueCount > 0 {
                    Label("\(issueCount) Konflikt(e)", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                } else {
                    Text("\(changedCount) Namen werden geändert").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Abbrechen", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Umbenennen") { apply(rows) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(changedCount == 0 || issueCount > 0 || isApplying)
            }
            .padding(12)
        }
        .frame(minWidth: 820, idealWidth: 860, minHeight: 560, idealHeight: 600)
        .onAppear(perform: loadInputs)
    }

    // MARK: Regeln

    private var rulesPane: some View {
        VStack(spacing: 0) {
            HStack {
                Menu {
                    ForEach(RenameRuleKind.allCases) { kind in
                        Button { rules.append(RenameRule(kind: kind)) } label: { Label(kind.title, systemImage: kind.icon) }
                    }
                } label: { Label("Regel hinzufügen", systemImage: "plus") }
                    .fixedSize()
                Spacer()
                Button("Zurücksetzen") { rules = [RenameRule(kind: .replace)] }
                    .buttonStyle(.link)
            }
            .padding(8)
            List {
                ForEach($rules) { $rule in
                    RuleEditor(rule: $rule,
                               onDelete: { rules.removeAll { $0.id == rule.id } },
                               onMove: { delta in move(rule.id, by: delta) })
                }
                .onMove { rules.move(fromOffsets: $0, toOffset: $1) }
            }
            .listStyle(.inset)
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Erweiterung schützen", isOn: $protectExtension)
                    .help("Regeln wirken nur auf den Namen ohne Erweiterung")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
    }

    private func move(_ id: UUID, by delta: Int) {
        guard let i = rules.firstIndex(where: { $0.id == id }) else { return }
        let j = i + delta
        guard rules.indices.contains(j) else { return }
        rules.swapAt(i, j)
    }

    // MARK: Vorschau

    private func previewPane(_ rows: [PreviewRow]) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("Vorschau").font(.subheadline.bold())
                Spacer()
                Toggle("Nur geänderte", isOn: $onlyChanged).toggleStyle(.checkbox)
            }
            .padding(8)
            Table(onlyChanged ? rows.filter(\.changed) : rows) {
                TableColumn("Alter Name") { row in
                    HStack(spacing: 6) {
                        Image(nsImage: IconCache.shared.icon(for: row.id)).resizable().frame(width: 16, height: 16)
                        Text(row.old).lineLimit(1).truncationMode(.middle)
                    }
                }
                TableColumn("") { row in
                    Image(systemName: "arrow.right").foregroundStyle(row.changed ? .primary : .tertiary)
                }
                .width(18)
                TableColumn("Neuer Name") { row in
                    HStack(spacing: 4) {
                        Text(row.new)
                            .lineLimit(1).truncationMode(.middle)
                            .fontWeight(row.changed ? .semibold : .regular)
                            .foregroundStyle(row.issue != nil && row.changed ? Color.red
                                             : row.changed ? Color.accentColor : Color.secondary)
                        if let issue = row.issue, row.changed {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                                .help(issue.message)
                        }
                    }
                }
            }
        }
    }

    // MARK: Aktionen

    private func loadInputs() {
        let source: [URL] = urls.isEmpty ? app.activeTab.displayedItems.map(\.url) : urls
        inputs = source.map { url in
            let item = FileItem(url: url)
            return RenameInput(url: url, isDirectory: item.isDirectory && !item.isPackage,
                               modified: item.modified, created: item.created)
        }
    }

    private func apply(_ rows: [PreviewRow]) {
        isApplying = true
        defer { isApplying = false }
        let renames = rows.filter(\.changed).map { ($0.id, $0.new) }
        let steps = BatchRenamer.plan(renames)
        var renamed: [URL] = []
        for step in steps {
            guard let result = app.fileOps.rename(step.from, to: step.to.lastPathComponent) else {
                errorMessage = "Fehler bei „\(step.from.lastPathComponent)“ – Vorgang abgebrochen."
                app.activeTab.reload()
                return
            }
            if !renamed.isEmpty { app.fileOps.mergeLastTwoMoves() }   // ein Undo-Schritt für den ganzen Stapel
            renamed.append(result)
        }
        let finalTargets = Set(renames.map { $0.0.deletingLastPathComponent().appendingPathComponent($0.1).standardizedFileURL })
        app.activeTab.reload()
        app.activeTab.selection = Set(renamed.map(\.standardizedFileURL).filter { finalTargets.contains($0) })
        dismiss()
    }
}

// MARK: - Regel-Editor

private struct RuleEditor: View {
    @Binding var rule: RenameRule
    let onDelete: () -> Void
    let onMove: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Toggle("", isOn: $rule.enabled).labelsHidden().toggleStyle(.checkbox)
                Image(systemName: rule.kind.icon).foregroundStyle(.secondary).frame(width: 16)
                Picker("", selection: $rule.kind) {
                    ForEach(RenameRuleKind.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                Spacer()
                Button { onMove(-1) } label: { Image(systemName: "chevron.up") }.buttonStyle(.borderless)
                Button { onMove(1) } label: { Image(systemName: "chevron.down") }.buttonStyle(.borderless)
                Button(action: onDelete) { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                    .help("Regel entfernen")
            }
            Group { fields }
                .disabled(!rule.enabled)
                .opacity(rule.enabled ? 1 : 0.5)
                .controlSize(.small)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private var fields: some View {
        switch rule.kind {
        case .replace:
            TextField("Suchen", text: $rule.find)
            TextField("Ersetzen durch", text: $rule.replaceWith)
            HStack {
                Toggle("Regex", isOn: $rule.useRegex)
                Toggle("Groß/Klein", isOn: $rule.caseSensitive)
                Toggle("Nur erstes", isOn: $rule.onlyFirst)
            }
            .toggleStyle(.checkbox)
            if rule.useRegex {
                Text("Gruppen im Ersatz: $1, $2 …").font(.caption2).foregroundStyle(.secondary)
            }
        case .insert:
            TextField("Text", text: $rule.text)
            positionPicker($rule.insertPosition, index: $rule.insertIndex)
        case .number:
            HStack {
                Stepper("Start \(rule.start)", value: $rule.start, in: -9999...999_999)
                Stepper("Schritt \(rule.step)", value: $rule.step, in: -100...100)
            }
            HStack {
                Stepper("Stellen \(rule.padding)", value: $rule.padding, in: 1...8)
                TextField("Trennzeichen", text: $rule.separator).frame(width: 70)
            }
            positionPicker($rule.numberPosition, index: $rule.numberIndex)
        case .date:
            Picker("Quelle", selection: $rule.dateSource) {
                ForEach(DateSource.allCases) { Text($0.title).tag($0) }
            }
            HStack {
                TextField("Format", text: $rule.dateFormat)
                Menu("Vorlagen") {
                    ForEach(["yyyy-MM-dd", "yyyyMMdd", "yyyy-MM-dd_HH-mm-ss", "dd.MM.yyyy", "yyyy", "yyyy-MM"], id: \.self) { f in
                        Button(f) { rule.dateFormat = f }
                    }
                }
                .fixedSize()
            }
            HStack {
                Picker("", selection: $rule.datePosition) {
                    Text("Am Anfang").tag(InsertPosition.prefix)
                    Text("Am Ende").tag(InsertPosition.suffix)
                }
                .labelsHidden().pickerStyle(.segmented)
                TextField("Trenner", text: $rule.dateSeparator).frame(width: 60)
            }
        case .caseChange:
            Picker("", selection: $rule.caseStyle) {
                ForEach(CaseStyle.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden()
        case .remove:
            Picker("", selection: $rule.removeMode) {
                ForEach(RemoveMode.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            HStack {
                if rule.removeMode == .range {
                    Stepper("Ab Position \(rule.removeFrom)", value: $rule.removeFrom, in: 0...255)
                }
                Stepper("Anzahl \(rule.removeCount)", value: $rule.removeCount, in: 0...255)
            }
        case .ext:
            HStack {
                Picker("", selection: $rule.extMode) {
                    ForEach(ExtMode.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                if rule.extMode == .change {
                    TextField("z. B. jpg", text: $rule.newExtension)
                }
            }
        case .whitespace:
            Picker("", selection: $rule.wsMode) {
                ForEach(WhitespaceMode.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            if rule.wsMode == .replaceSpaces {
                TextField("Ersatz", text: $rule.wsReplacement)
            }
        }
    }

    private func positionPicker(_ pos: Binding<InsertPosition>, index: Binding<Int>) -> some View {
        HStack {
            Picker("", selection: pos) {
                ForEach(InsertPosition.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            if pos.wrappedValue == .index {
                Stepper("\(index.wrappedValue)", value: index, in: 0...255).fixedSize()
            }
        }
    }
}
