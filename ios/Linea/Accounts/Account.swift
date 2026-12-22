import Foundation

struct Account: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = ""
    var domain = ""
    var server = ""
    var user = ""
    var password = ""
    var auth = ""
    var caller = ""
    var useProxy = false
    var proxy = ""
    var tcp = false
    var kind = Kind.carrier

    /// carrier: the app registers with the operator directly.
    /// server: the app registers with the home Asterisk, which holds the operator line.
    enum Kind: String, Codable { case carrier, server }

    static let serverUser = "linea-iphone"

    /// A server-mode account: fixed internal user, UDP, no proxy or caller name.
    static func server() -> Account {
        Account(name: "Servidor Línea", user: serverUser, kind: .server)
    }

    static func endpoint(_ value: String) -> Bool {
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count <= 2, let host = parts.first, !host.isEmpty, host.count <= 253,
              host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
                  $0.wholeMatch(of: /[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?/) != nil
              }) else { return false }
        return parts.count == 1 || (parts[1].wholeMatch(of: /[0-9]+/) != nil && (UInt16(parts[1]) ?? 0) > 0)
    }

    var valid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        Self.endpoint(domain) && (server.isEmpty || Self.endpoint(server)) &&
        (!useProxy || Self.endpoint(proxy)) &&
        user.wholeMatch(of: /[A-Za-z0-9+_.-]{1,128}/) != nil &&
        !password.isEmpty && [auth, caller, password].allSatisfy {
            $0.utf8.count <= 256 && $0.rangeOfCharacter(from: .controlCharacters) == nil
        } && !caller.contains("\"") && !caller.contains("\\")
    }

    static func pastedNumber(_ input: String) -> String? {
        guard input.utf8.count <= 256 else { return nil }
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasPrefix("tel:") { text.removeFirst(4) }
        guard !text.contains(where: \.isNewline) else { return nil }
        let number = text.filter { !$0.isWhitespace && !"().-‐‑‒–—−".contains($0) }
        guard number.count <= 32, dialable(number) else { return nil }
        return number
    }

    static func dialable(_ number: String) -> Bool {
        number.wholeMatch(of: /\+?[0-9*#]{1,32}/) != nil
    }
}

extension Account {
    private enum CodingKeys: String, CodingKey {
        case id, name, domain, server, user, password, auth, caller, useProxy, proxy, tcp, kind
    }

    // Accounts saved before server mode have no kind; they are carrier accounts.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        domain = try c.decode(String.self, forKey: .domain)
        server = try c.decode(String.self, forKey: .server)
        user = try c.decode(String.self, forKey: .user)
        password = try c.decode(String.self, forKey: .password)
        auth = try c.decode(String.self, forKey: .auth)
        caller = try c.decode(String.self, forKey: .caller)
        useProxy = try c.decode(Bool.self, forKey: .useProxy)
        proxy = try c.decode(String.self, forKey: .proxy)
        tcp = try c.decode(Bool.self, forKey: .tcp)
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .carrier
    }
}
