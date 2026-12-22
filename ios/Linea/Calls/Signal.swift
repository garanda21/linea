import Foundation
import CryptoKit

struct Message {
    let line: String
    let fields: [String]
    let body: String
    var code: Int { Int(line.split(separator: " ").dropFirst().first ?? "") ?? 0 }

    init(_ raw: String) {
        let sections = raw.components(separatedBy: "\r\n\r\n")
        let lines = sections[0].components(separatedBy: "\r\n")
        line = lines[0]
        fields = Array(lines.dropFirst())
        body = sections.dropFirst().first ?? ""
    }

    func values(_ name: String) -> [String] {
        fields.compactMap {
            guard $0.lowercased().hasPrefix(name.lowercased() + ":") else { return nil }
            return $0.dropFirst(name.count + 1).trimmingCharacters(in: .whitespaces)
        }
    }

    func field(_ name: String) -> String { values(name).first ?? "" }

    var contact: String? {
        let value = field("Contact")
        guard let start = value.range(of: "sip:") else { return nil }
        return String(value[start.lowerBound...].prefix { $0 != ">" && $0 != " " })
    }

    static func pack(_ headers: [String], _ body: String = "") -> String {
        (headers + ["Content-Length: \(body.utf8.count)", "", body]).joined(separator: "\r\n")
    }
}

struct Challenge {
    let realm: String
    let nonce: String
    let algorithm: String
    let qop: Bool
    let opaque: String?
    var count = 0

    init?(_ value: String) {
        guard value.lowercased().hasPrefix("digest ") else { return nil }
        var values: [String: String] = [:]
        for match in value.matches(of: /([\w-]+)\s*=\s*(?:"([^"]*)"|([^,\s]+))/) {
            values[match.1.lowercased()] = String(match.2 ?? match.3 ?? "")
        }
        guard let realm = values["realm"], let nonce = values["nonce"] else { return nil }
        self.realm = realm
        self.nonce = nonce
        algorithm = values["algorithm"]?.uppercased() ?? "MD5"
        guard ["MD5", "SHA-256"].contains(algorithm) else { return nil }
        qop = values["qop"] != nil
        if let options = values["qop"], !options.split(separator: ",").contains(where: {
            $0.trimmingCharacters(in: .whitespaces) == "auth"
        }) { return nil }
        opaque = values["opaque"]
    }

    mutating func header(_ account: Account, method: String, uri: String) -> String {
        func hash(_ input: String) -> String {
            let bytes = Data(input.utf8)
            let result = algorithm == "MD5" ? Array(Insecure.MD5.hash(data: bytes)) : Array(SHA256.hash(data: bytes))
            return result.map { String(format: "%02x", $0) }.joined()
        }
        let user = account.auth.isEmpty ? account.user : account.auth
        count += 1
        let nc = String(format: "%08x", count)
        let client = UUID().uuidString
        let first = hash("\(user):\(realm):\(account.password)")
        let second = hash("\(method):\(uri)")
        let options = qop ? "\(nc):\(client):auth:" : ""
        let response = hash("\(first):\(nonce):\(options)\(second)")
        let escaped = user.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        var header = #"Digest username="\#(escaped)", realm="\#(realm)", nonce="\#(nonce)", uri="\#(uri)", response="\#(response)", algorithm=\#(algorithm)"#
        if qop { header += #", qop=auth, nc=\#(nc), cnonce="\#(client)""# }
        if let opaque { header += #", opaque="\#(opaque)""# }
        return header
    }
}
