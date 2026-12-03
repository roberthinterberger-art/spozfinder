import Foundation
import Security
import Observation

/// Übertragungsart eines Servers.
enum RemoteProtocol: String, Codable, CaseIterable, Identifiable, Sendable {
    case ftp, ftps, sftp

    var id: String { rawValue }
    var title: String {
        switch self {
        case .ftp: "FTP"
        case .ftps: "FTP mit TLS (FTPS)"
        case .sftp: "SFTP (SSH)"
        }
    }
    var defaultPort: Int { self == .sftp ? 22 : 21 }
}

/// Ein gespeicherter Server. Das Passwort liegt nicht hier, sondern im Schlüsselbund.
struct RemoteServer: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name = ""
    var proto: RemoteProtocol = .sftp
    var host = ""
    var port = 22
    var user = ""
    /// Ordner, der nach dem Verbinden geöffnet wird (leer = Startordner des Servers)
    var startPath = ""
    /// Nur FTPS: Zertifikat nicht prüfen (bei Webhostern mit Sammelzertifikat nötig)
    var allowInsecureTLS = false
    /// Claude (Bertfinity) darf über `Spozfinder --server` lesen – jedes Mal mit Touch ID.
    var claudeMayRead = false

    var displayName: String { name.isEmpty ? host : name }

    init() {}

    // Eigener Decoder, damit gespeicherte Server ohne neuere Felder weiter geladen werden.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        proto = try c.decodeIfPresent(RemoteProtocol.self, forKey: .proto) ?? .sftp
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? ""
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? proto.defaultPort
        user = try c.decodeIfPresent(String.self, forKey: .user) ?? ""
        startPath = try c.decodeIfPresent(String.self, forKey: .startPath) ?? ""
        allowInsecureTLS = try c.decodeIfPresent(Bool.self, forKey: .allowInsecureTLS) ?? false
        claudeMayRead = try c.decodeIfPresent(Bool.self, forKey: .claudeMayRead) ?? false
    }
}

/// Liste der gespeicherten Server (UserDefaults) + Passwörter (Schlüsselbund).
@MainActor @Observable
final class RemoteServerStore {
    static let shared = RemoteServerStore()
    nonisolated static let key = "remoteServers"

    var servers: [RemoteServer] = []

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let list = try? JSONDecoder().decode([RemoteServer].self, from: data) {
            servers = list
        }
    }

    func save(_ server: RemoteServer, password: String?) {
        if let i = servers.firstIndex(where: { $0.id == server.id }) {
            servers[i] = server
        } else {
            servers.append(server)
        }
        if let password { Keychain.set(password, account: server.id.uuidString) }
        persist()
    }

    func delete(_ server: RemoteServer) {
        servers.removeAll { $0.id == server.id }
        Keychain.delete(account: server.id.uuidString)
        persist()
    }

    func password(for server: RemoteServer) -> String {
        Keychain.get(account: server.id.uuidString) ?? ""
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(servers) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}

/// Kleiner Zugriff auf den macOS-Schlüsselbund (Eintragsart „Programmpasswort“).
enum Keychain {
    private static let service = "Spozfinder Server"

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func get(account: String) -> String? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func set(_ value: String, account: String) {
        if value.isEmpty { delete(account: account); return }
        let data = Data(value.utf8)
        let status = SecItemUpdate(query(account) as CFDictionary,
                                   [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var q = query(account)
            q[kSecValueData as String] = data
            q[kSecAttrLabel as String] = "Spozfinder Server"
            SecItemAdd(q as CFDictionary, nil)
        }
    }

    static func delete(account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }
}
