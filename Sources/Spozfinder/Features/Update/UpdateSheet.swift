import SwiftUI

/// Fenster „Update“: Suchen, Neuigkeiten zeigen, Aktualisieren.
struct UpdateSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    private var updater: Updater { Updater.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch updater.phase {
            case .idle, .checking:
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Suche nach Updates …")
                }
                buttons { Button("Abbrechen", role: .cancel) { dismiss() } }

            case .upToDate:
                header("Spozfinder ist aktuell", "Du hast die neueste Version (\(AppInfo.version)).")
                buttons { Button("OK") { dismiss() }.keyboardShortcut(.defaultAction) }

            case .available(let r):
                header("\(r.title) ist da", "Du hast Version \(AppInfo.version).")
                if !r.notes.isEmpty {
                    ScrollView {
                        Text(r.notes).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 220)
                    .padding(8)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                }
                let blocker = updater.selfInstallBlocker(for: r)
                if let blocker {
                    Text(blocker).font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("Spozfinder lädt die neue Version, prüft die Signatur, legt die alte App in den Papierkorb und startet neu.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Diese Version überspringen") { updater.skip(r); dismiss() }
                    Spacer()
                    Button("Später", role: .cancel) { dismiss() }
                    if blocker == nil {
                        Button("Jetzt aktualisieren") { Task { await updater.install(r) } }
                            .keyboardShortcut(.defaultAction)
                    } else {
                        Button("Downloadseite öffnen") { openURL(r.page); dismiss() }
                            .keyboardShortcut(.defaultAction)
                    }
                }

            case .working(let text):
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(text)
                }

            case .failed(let message, let r):
                header("Update hat nicht geklappt", message)
                buttons {
                    Button("Schließen", role: .cancel) { dismiss() }
                    Button("Downloadseite öffnen") { openURL(r?.page ?? Updater.releasesPage); dismiss() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 460)
        .interactiveDismissDisabled(isWorking)
    }

    private var isWorking: Bool {
        if case .working = updater.phase { return true } else { return false }
    }

    private func header(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func buttons<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack { Spacer(); content() }
    }
}
