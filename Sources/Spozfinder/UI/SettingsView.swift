import SwiftUI

struct SettingsView: View {
    @AppStorage("showHiddenByDefault") private var showHidden = false
    @AppStorage("foldersFirst") private var foldersFirst = true
    @AppStorage("calculateFolderSizes") private var folderSizes = false
    @AppStorage("terminalShell") private var shell = "/bin/zsh"
    @AppStorage(FinderFavorites.liveReadKey) private var liveFavorites = false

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
            Section("Terminal") {
                TextField("Shell", text: $shell)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .padding()
    }
}
