import SwiftUI

/// Angaben für „Über Spozfinder“ – hier zentral anpassen.
enum AppInfo {
    static let name = "Spozfinder"
    static let author = "Robert Hinterberger"
    static let year = "2026"
    static let tagline = "Der Dateimanager mit Spatzenblick"
    static let description = "Ein schneller, aufgeräumter Dateimanager für macOS – mit zwei Fenstern, Tabs, Drop Stack, Terminal, Git, Suche, Stapel-Umbenennen und vielem mehr."

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }
    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
    }
    static var macOSVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }
}

struct AboutView: View {
    @Environment(\.openWindow) private var openWindow
    @AppStorage("helpTopic") private var helpTopic = "start"

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 128, height: 128)
                .shadow(color: .black.opacity(0.15), radius: 8, y: 4)

            VStack(spacing: 4) {
                Text(AppInfo.name)
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                Text(AppInfo.tagline)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text("Version \(AppInfo.version) (Build \(AppInfo.build))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            Text(AppInfo.description)
                .font(.callout)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 8)

            Divider()

            VStack(spacing: 6) {
                LabeledContent("Idee & Entwicklung") { Text(AppInfo.author).fontWeight(.semibold) }
                LabeledContent("Umgesetzt mit") { Text("Swift · SwiftUI · AppKit") }
                LabeledContent("Programmiert mit Unterstützung von") { Text("Claude Code") }
                LabeledContent("Systemvoraussetzung") { Text("macOS 14 oder neuer") }
                LabeledContent("Läuft auf") { Text("macOS \(AppInfo.macOSVersion)") }
            }
            .font(.callout)

            Divider()

            HStack(spacing: 10) {
                Button("Hilfe öffnen") { helpTopic = "start"; openWindow(id: "help") }
                Button("Tastenkürzel") { helpTopic = "shortcuts"; openWindow(id: "help") }
            }

            Text("© \(AppInfo.year) \(AppInfo.author). Kostenlos nutzbar, auch beruflich; nicht weiterverkaufen (PolyForm Shield 1.0.0).")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(28)
        .frame(width: 440)
    }
}
