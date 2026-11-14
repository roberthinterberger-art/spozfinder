import SwiftUI

struct SettingsView: View {
    @AppStorage("showHiddenByDefault") private var showHidden = false
    @AppStorage("foldersFirst") private var foldersFirst = true
    @AppStorage("calculateFolderSizes") private var folderSizes = false
    @AppStorage("terminalShell") private var shell = "/bin/zsh"

    var body: some View {
        Form {
            Section("Anzeige") {
                Toggle("Unsichtbare Dateien standardmäßig zeigen", isOn: $showHidden)
                Toggle("Ordner zuerst sortieren", isOn: $foldersFirst)
                Toggle("Ordnergrößen in der Liste berechnen", isOn: $folderSizes)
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
