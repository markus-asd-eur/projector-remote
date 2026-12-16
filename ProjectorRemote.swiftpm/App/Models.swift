import Foundation
import Security
import SwiftUI

enum ControlProtocol: String, Codable, CaseIterable, Identifiable {
    case escvp = "ESC/VP.net"
    case pjlink = "PJLink"

    var id: String { rawValue }

    var defaultPort: UInt16 {
        switch self {
        case .escvp: return 3629
        case .pjlink: return 4352
        }
    }

    var blurb: String {
        switch self {
        case .escvp:
            return "Epson's own protocol. Full remote: inputs, menu keys, volume, freeze."
        case .pjlink:
            return "Industry standard. Power, inputs, blank. Works with most brands too."
        }
    }

    var passwordHint: String {
        switch self {
        case .escvp:
            return "Leave empty unless the projector asks. Older models use the Monitor password, newer ones the Web Control password."
        case .pjlink:
            return "The PJLink password from the projector's network menu, if set."
        }
    }
}

struct Projector: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var host: String
    var proto: ControlProtocol = .escvp
    /// nil means the protocol default.
    var port: UInt16?

    var effectivePort: UInt16 { port ?? proto.defaultPort }

    /// Stored in the Keychain, not in UserDefaults.
    var password: String { Keychain.get(id.uuidString) ?? "" }
}

@MainActor
final class ProjectorStore: ObservableObject {
    @Published private(set) var projectors: [Projector] = []
    private let defaultsKey = "projectors.v1"

    init() {
        load()
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let list = try? JSONDecoder().decode([Projector].self, from: data) else { return }
        projectors = list
    }

    private func save() {
        if let data = try? JSONEncoder().encode(projectors) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }

    func upsert(_ projector: Projector, password: String) {
        Keychain.set(password, for: projector.id.uuidString)
        if let i = projectors.firstIndex(where: { $0.id == projector.id }) {
            projectors[i] = projector
        } else {
            projectors.append(projector)
        }
        save()
    }

    func delete(at offsets: IndexSet) {
        for i in offsets {
            Keychain.set(nil, for: projectors[i].id.uuidString)
        }
        projectors.remove(atOffsets: offsets)
        save()
    }

    func delete(_ projector: Projector) {
        if let i = projectors.firstIndex(where: { $0.id == projector.id }) {
            delete(at: IndexSet(integer: i))
        }
    }

    func move(from source: IndexSet, to destination: Int) {
        projectors.move(fromOffsets: source, toOffset: destination)
        save()
    }

    func contains(host: String) -> Bool {
        projectors.contains { $0.host == host }
    }

    func projector(id: UUID) -> Projector? {
        projectors.first { $0.id == id }
    }
}

enum Keychain {
    private static let service = "ProjectorRemote"

    static func set(_ value: String?, for account: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(base as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
