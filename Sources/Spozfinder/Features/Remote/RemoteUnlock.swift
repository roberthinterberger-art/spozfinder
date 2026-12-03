import Foundation
import LocalAuthentication
import Observation

/// Schützt gespeicherte Server-Zugänge: Vor dem Öffnen oder Bearbeiten fragt macOS nach dem
/// Mac-Passwort (oder Touch ID). Die Freigabe gilt eine einstellbare Zeit und nur, solange
/// Spozfinder läuft – nach einem Neustart wird wieder gefragt.
@MainActor @Observable
final class RemoteUnlock {
    static let shared = RemoteUnlock()
    static let minutesKey = "remoteUnlockMinutes"

    private(set) var unlockedUntil: Date?

    /// Minuten, die eine Freigabe gilt (0 = jedes Mal fragen)
    var minutes: Int {
        let v = UserDefaults.standard.object(forKey: Self.minutesKey) as? Int
        return v ?? 15
    }

    var isUnlocked: Bool {
        guard let until = unlockedUntil else { return false }
        return until > Date()
    }

    func lock() { unlockedUntil = nil }

    /// Führt `action` aus, nachdem sich der Benutzer ausgewiesen hat (falls nötig).
    func run(reason: String, _ action: @escaping @MainActor () -> Void) {
        if isUnlocked { action(); return }
        let context = LAContext()
        context.localizedCancelTitle = "Abbrechen"
        var err: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else {
            // Kein Passwort am Mac eingerichtet – dann gibt es nichts abzufragen.
            action(); return
        }
        Task { @MainActor in
            do {
                try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
                let m = minutes
                unlockedUntil = m > 0 ? Date().addingTimeInterval(TimeInterval(m * 60)) : nil
                action()
            } catch {
                // Abgebrochen oder falsch – nichts tun.
            }
        }
    }
}
