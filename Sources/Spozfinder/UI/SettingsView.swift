import SwiftUI

struct SettingsView: View {
    @AppStorage("showHiddenByDefault") private var showHidden = false
    @AppStorage("foldersFirst") private var foldersFirst = true
    @AppStorage("calculateFolderSizes") private var folderSizes = false
    @AppStorage("terminalShell") private var shell = "/bin/zsh"
    @AppStorage(FinderFavorites.liveReadKey) private var liveFavorites = false
    @AppStorage(RemoteUnlock.minutesKey) private var unlockMinutes = 15
    @AppStorage(Updater.enabledKey) private var checkUpdates = true
    @Environment(AppState.self) private var app

    var body: some View {
        Form {
            Section("Anzeige") {
                Toggle("Unsichtbare Dateien standardmäßig zeigen", isOn: $showHidden)
                Toggle("Ordner zuerst sortieren", isOn: $foldersFirst)
                Toggle("Ordnergrößen in der Liste berechnen", isOn: $folderSizes)
            }
            Section {
                Toggle("Finder-Favoriten direkt lesen", isOn: $liveFavorites)
            } header: {
                Text("Finder-Favoriten")
            } footer: {
                Text("Braucht „Festplattenvollzugriff“ für Spozfinder (Systemeinstellungen › Datenschutz & Sicherheit). Ohne diese Erlaubnis schaltet sich die Option nach dem ersten Versuch wieder aus, und Spozfinder nutzt die gespeicherte Kopie (scripts/sync_favorites.sh).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Picker("Mac-Passwort erneut abfragen nach", selection: $unlockMinutes) {
                    Text("jedem Mal").tag(0)
                    Text("5 Minuten").tag(5)
                    Text("15 Minuten").tag(15)
                    Text("1 Stunde").tag(60)
                    Text("4 Stunden").tag(240)
                }
            } header: {
                Text("Server-Zugänge")
            } footer: {
                Text("Gespeicherte Server öffnen sich erst nach Eingabe des Mac-Passworts (oder Touch ID). Nach einem Neustart von Spozfinder wird immer neu gefragt.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Terminal") {
                TextField("Shell", text: $shell)
            }
            Section {
                Toggle("Automatisch nach Updates suchen", isOn: $checkUpdates)
                Button("Jetzt suchen …") { app.checkForUpdates() }
            } header: {
                Text("Updates")
            } footer: {
                Text("Einmal am Tag fragt Spozfinder bei GitHub nach, ob es eine neue Version gibt. Dabei wird nichts über dich oder deine Dateien übertragen.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .padding()
    }
}
