import Foundation
import Security

struct Lines: Codable {
    var accounts: [Account] = []
    var selected: UUID?
    var current: Account? { accounts.first { $0.id == selected } }

    mutating func save(_ account: Account) {
        if let index = accounts.firstIndex(where: { $0.id == account.id }) {
            accounts[index] = account
        } else {
            accounts.append(account)
            selected = account.id
        }
    }

    mutating func remove(_ id: UUID) {
        accounts.removeAll { $0.id == id }
        if selected == id { selected = accounts.first?.id }
    }
}

actor Vault {
    private func query(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Bundle.main.bundleIdentifier ?? "Linea",
         kSecAttrAccount as String: name]
    }
    private let lines = "lines-v1"
    private let server = "server-v1"

    func read() throws -> Lines {
        guard let data = try data(lines) else { return Lines() }
        let saved = try JSONDecoder().decode(Lines.self, from: data)
        try? mirror(saved)
        return saved
    }

    func write(_ updated: Lines) throws {
        try store(updated, as: lines, access: kSecAttrAccessibleWhenUnlockedThisDeviceOnly)
        try mirror(updated)
    }

    /// The home server account, readable while the iPhone is locked to take a pushed call.
    /// Operator credentials stay behind the unlock requirement.
    func lockedServer() -> Account? {
        guard let data = try? data(server) else { return nil }
        return try? JSONDecoder().decode(Account.self, from: data)
    }

    private func mirror(_ updated: Lines) throws {
        if let account = updated.current, account.kind == .server {
            try store(account, as: server, access: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly)
        } else {
            let status = SecItemDelete(query(server) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure() }
        }
    }

    private func data(_ name: String) throws -> Data? {
        var request = query(name)
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw Failure() }
        return data
    }

    private func store(_ value: some Encodable, as name: String, access: CFString) throws {
        let query = query(name)
        let values: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(value),
            kSecAttrAccessible as String: access
        ]
        var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(values) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure() }
    }

    struct Failure: Error {}
}
