import SwiftUI

@main
struct SpozfinderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @ViewState private var app = AppState()

    init() {
        // Kommandozeilen-Modus: Finder-Favoriten übernehmen und beenden
        if CommandLine.arguments.contains("--sync-favorites") {
            exit(FinderFavorites.syncFromCommandLine())
        }
        // Kommandozeilen-Modus: Lesezugriff auf Server für Claude (siehe RemoteCLI)
        if CommandLine.arguments.contains("--server") {
            RemoteCLI.runFromCommandLine()
        }
    }

    var body: some Scene {
        Window("Spozfinder", id: "main") {
            MainWindow()
                .environment(app)
                .frame(minWidth: 900, minHeight: 560)
                .task { await Snapshot.runIfRequested(app) }
        }
        .defaultSize(width: 1500, height: 900)
        .windowToolbarStyle(.unified)
        .commands { AppCommands(app: app) }

        Window("Spozfinder-Hilfe", id: "help") {
            HelpView()
        }
        .defaultSize(width: 980, height: 700)

        Window("Über Spozfinder", id: "about") {
            AboutView()
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)

        Settings {
            SettingsView()
                .environment(app)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    /// Adressen `spozfinder://…` von anderen Apps (siehe BridgeInbox)
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            for url in urls { BridgeInbox.shared.receive(url) }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
