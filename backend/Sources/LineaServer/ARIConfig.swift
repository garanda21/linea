import Foundation
import Vapor

struct ARIConfig: Sendable {
    let endpoint: URI
    let username: String
    let password: String

    enum ConfigurationError: Error { case invalidARIConfiguration }

    static func load(_ environment: [String: String]) throws -> ARIConfig? {
        let keys = ["ARI_URL", "ARI_USERNAME", "ARI_PASSWORD_FILE"]
        guard keys.contains(where: { environment[$0]?.isEmpty == false }) else { return nil }
        guard let raw = environment["ARI_URL"], let url = URLComponents(string: raw),
              ["http", "https"].contains(url.scheme), let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              ["", "/"].contains(url.path),
              let user = environment["ARI_USERNAME"], !user.isEmpty, !user.contains(":"),
              let path = environment["ARI_PASSWORD_FILE"],
              let password = try? String(contentsOfFile: path, encoding: .utf8)
                  .trimmingCharacters(in: .newlines), !password.isEmpty else {
            throw ConfigurationError.invalidARIConfiguration
        }
        return ARIConfig(endpoint: URI(string: raw + (url.path.isEmpty ? "/" : "") + "ari/asterisk/info"),
                         username: user, password: password)
    }

    static func validInfo(_ data: Data) -> Bool {
        struct Info: Decodable {
            struct System: Decodable { let version: String }
            let system: System
        }
        guard let info = try? JSONDecoder().decode(Info.self, from: data) else { return false }
        return !info.system.version.isEmpty
    }
}
