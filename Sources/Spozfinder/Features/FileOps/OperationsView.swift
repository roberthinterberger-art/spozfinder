import SwiftUI

struct OperationsView: View {
    @Environment(AppState.self) private var app

    var body: some View {
        let ops = app.fileOps
        VStack(spacing: 0) {
            HStack {
                Text(ops.activeCount > 0 ? "\(ops.activeCount) laufend" : "Keine laufenden Vorgänge")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button { ops.undoLast() } label: {
                    Label(ops.undoTitle ?? "Rückgängig", systemImage: "arrow.uturn.backward")
                }
                .disabled(!ops.canUndo)
                Button { ops.clearFinished() } label: { Label("Erledigte entfernen", systemImage: "checkmark.circle") }
                    .disabled(ops.operations.allSatisfy(\.isRunning))
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .padding(.horizontal, 10).padding(.vertical, 4)
            Divider()
            if ops.operations.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.2.circlepath").font(.title2)
                    Text("Kopier-, Bewege- und Archiv-Vorgänge erscheinen hier.").font(.callout)
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(ops.operations) { op in
                    OperationRow(op: op)
                }
                .listStyle(.plain)
            }
        }
    }
}

private struct OperationRow: View {
    @Environment(AppState.self) private var app
    let op: FileOperation

    private static let timeFmt: DateComponentsFormatter = {
        let f = DateComponentsFormatter()
        f.unitsStyle = .abbreviated
        f.allowedUnits = [.hour, .minute, .second]
        f.maximumUnitCount = 2
        return f
    }()

    private var details: String {
        var parts: [String] = []
        if op.totalBytes > 0 {
            parts.append("\(Fmt.size(op.completedBytes)) von \(Fmt.size(op.totalBytes))")
        } else if op.totalFiles > 1 {
            parts.append("\(op.completedFiles) von \(op.totalFiles) Objekten")
        }
        if op.isRunning, op.bytesPerSecond > 0 { parts.append("\(Fmt.size(Int64(op.bytesPerSecond)))/s") }
        if let r = op.remainingSeconds, let s = Self.timeFmt.string(from: r) { parts.append("noch \(s)") }
        if !op.isRunning, let end = op.endDate, let s = Self.timeFmt.string(from: max(1, end.timeIntervalSince(op.startDate))) {
            parts.append("Dauer \(s)")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: op.kind.icon)
                .font(.title3)
                .foregroundStyle(statusColor)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(op.title).lineLimit(1).truncationMode(.middle)
                if op.isRunning {
                    if let f = op.fraction {
                        ProgressView(value: f).controlSize(.small)
                    } else {
                        ProgressView().progressViewStyle(.linear).controlSize(.small)
                    }
                }
                HStack(spacing: 6) {
                    Text(op.isRunning && !op.currentFile.isEmpty ? "\(op.phase) \(op.currentFile)" : op.phase)
                        .lineLimit(1).truncationMode(.middle)
                    if !details.isEmpty { Text("· \(details)") }
                }
                .font(.caption).foregroundStyle(.secondary)
                if let err = op.errorMessage {
                    Text(err).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
            if op.isRunning {
                Button { op.cancel() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Abbrechen")
            } else if op.status == .finished, let dest = op.destination {
                Button { app.activeTab.navigate(to: dest) } label: { Image(systemName: "arrow.right.circle") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Zum Ziel")
            }
        }
        .padding(.vertical, 3)
    }

    private var statusColor: Color {
        switch op.status {
        case .running: .accentColor
        case .finished: .green
        case .failed: .red
        case .cancelled: .secondary
        }
    }
}
