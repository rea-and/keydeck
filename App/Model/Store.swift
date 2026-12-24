import Foundation
import KeydeckCore
import Security

enum Role: String, Codable {
    case main, receiver
}

/// A paired receiver as last seen, so the layout stays complete while it is away.
struct KnownMac: Codable, Equatable, Identifiable {
    var id: MacID
    var name: String
    var desktop = Desktop(displays: [])
    var hardwareAddresses: [String] = []
}

struct Settings: Codable, Equatable {
    var deviceID = MacID()
    var role: Role?
    var macs: [KnownMac] = []
    /// Positions of the receivers for each arrangement of this Mac's own displays, so that
    /// unplugging a monitor and plugging it back in restores the layout.
    var layouts: [String: [String: CGPoint]] = [:]
    var shortcuts = Shortcuts()
    var sharesClipboard = true
    var locksTogether = true
    var wakesTogether = true
}

/// Keeps settings in the user defaults and pairing secrets in the keychain.
@MainActor
final class Store {
    private let defaults: UserDefaults
    private let service: String

    init() {
        #if DEBUG
        // Lets two copies run side by side on one Mac while developing.
        if let profile = Rehearsal.profile {
            defaults = UserDefaults(suiteName: "com.rea-and.keydeck.\(profile)")!
            service = "com.rea-and.keydeck.\(profile)"
            return
        }
        #endif
        defaults = .standard
        service = "com.rea-and.keydeck"
    }

    func loadSettings() -> Settings {
        if let data = defaults.data(forKey: "settings"),
           let settings = try? JSONDecoder().decode(Settings.self, from: data) { return settings }
        let fresh = Settings()
        save(fresh)
        return fresh
    }

    func save(_ settings: Settings) {
        defaults.set(try? JSONEncoder().encode(settings), forKey: "settings")
    }

    func loadPairings() -> [Pairing] {
        var result: CFTypeRef?
        let request = query.merging([kSecReturnData: true]) { $1 }
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return [] }
        return (try? JSONDecoder().decode([Pairing].self, from: data)) ?? []
    }

    func save(_ pairings: [Pairing]) -> Bool {
        guard let data = try? JSONEncoder().encode(pairings) else { return false }
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        return SecItemAdd(query.merging([kSecValueData: data]) { $1 } as CFDictionary, nil) == errSecSuccess
    }

    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "pairings",
         kSecAttrLabel: "Keydeck pairings"]
    }
}
