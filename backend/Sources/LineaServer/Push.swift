import Crypto
import Foundation
import Vapor

/// Settings for the VoIP push service. Absent when no variable is set.
struct PushConfig: Sendable {
    let secret: String
    let signingKey: P256.Signing.PrivateKey
    let keyID: String
    let teamID: String
    let topic: String
    let deviceFile: String
    /// Production first: a token from the other environment gets BadDeviceToken and falls through.
    var hosts = ["https://api.push.apple.com", "https://api.sandbox.push.apple.com"]

    enum ConfigurationError: Error, CustomStringConvertible {
        case invalidPushConfiguration
        var description: String {
            "Invalid push settings: check LINEA_PUSH_KEY, APNS_KEY_FILE, APNS_KEY_ID, APNS_TEAM_ID and APNS_TOPIC (bundle ID plus .voip)"
        }
    }

    static func load(_ environment: [String: String]) throws -> PushConfig? {
        let keys = ["LINEA_KEY_FILE", "APNS_KEY_FILE", "APNS_KEY_ID", "APNS_TEAM_ID", "APNS_TOPIC"]
        guard keys.contains(where: { environment[$0]?.isEmpty == false }) else { return nil }
        func file(_ key: String) -> String? {
            environment[key].flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func identifier(_ key: String) -> String? {
            environment[key].flatMap { $0.wholeMatch(of: /[A-Z0-9]{10}/) == nil ? nil : $0 }
        }
        guard let secret = file("LINEA_KEY_FILE"), secret.count >= 32,
              let pem = file("APNS_KEY_FILE"), let key = try? P256.Signing.PrivateKey(pemRepresentation: pem),
              let keyID = identifier("APNS_KEY_ID"), let teamID = identifier("APNS_TEAM_ID"),
              let topic = environment["APNS_TOPIC"], topic.hasSuffix(".voip") else {
            throw ConfigurationError.invalidPushConfiguration
        }
        return PushConfig(secret: secret, signingKey: key, keyID: keyID, teamID: teamID,
                          topic: topic,
                          deviceFile: environment["LINEA_DEVICE_FILE"] ?? "/data/device")
    }

    /// Provider token for APNs: a JWT signed with ES256.
    func providerToken(at date: Date) throws -> String {
        func encode(_ data: Data) -> String {
            data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }
        let head = encode(Data(#"{"alg":"ES256","kid":"\#(keyID)"}"#.utf8))
        let claims = encode(Data(#"{"iss":"\#(teamID)","iat":\#(Int(date.timeIntervalSince1970))}"#.utf8))
        let signature = try signingKey.signature(for: Data((head + "." + claims).utf8))
        return head + "." + claims + "." + encode(signature.rawRepresentation)
    }
}

/// Keeps the token of the only iPhone and wakes it up for an incoming call.
actor PushService {
    enum Result: String { case sent, nodevice, failed }

    private let config: PushConfig
    private var issued: (token: String, date: Date)?
    private var preferred: String?

    init(_ config: PushConfig) { self.config = config }

    private var device: String? {
        (try? String(contentsOfFile: config.deviceFile, encoding: .utf8)).flatMap { Self.valid($0) ? $0 : nil }
    }

    static func valid(_ token: String) -> Bool {
        token.wholeMatch(of: /[0-9a-f]{64,200}/) != nil
    }

    /// Replaces the stored token; nil forgets the iPhone.
    func register(_ token: String?) throws {
        let current = device
        guard token != current else { return }
        if let token {
            try token.write(toFile: config.deviceFile, atomically: true, encoding: .utf8)
        } else {
            try FileManager.default.removeItem(atPath: config.deviceFile)
        }
        preferred = nil
    }

    func ring(_ call: UUID, client: any Client, logger: Logger) async -> Result {
        guard let device else { return .nodevice }
        let hosts = preferred.map { [$0] } ?? config.hosts
        var rejected = 0
        for host in hosts {
            do {
                let response = try await client.post(URI(string: host + "/3/device/" + device), headers: [
                    "authorization": "bearer " + (try providerToken()),
                    "apns-topic": config.topic, "apns-push-type": "voip", "apns-priority": "10",
                    // Let Apple retry while O2 is still ringing: a phone that is changing network
                    // misses a push that must be delivered at once or never.
                    "apns-expiration": "\(Int(Date().timeIntervalSince1970) + 30)", "content-type": "application/json"
                ]) {
                    // The caller number is not sent through Apple; the iPhone gets it over SIP.
                    $0.body = ByteBuffer(string: #"{"aps":{},"call":"\#(call.uuidString)"}"#)
                    $0.timeout = .seconds(3)
                }
                if response.status == .ok {
                    preferred = host
                    return .sent
                }
                struct Failure: Decodable { let reason: String }
                let reason = (try? response.content.decode(Failure.self, using: JSONDecoder()))?.reason ?? "unknown"
                logger.warning("APNs rejected the push", metadata: [
                    "status": "\(response.status.code)", "reason": "\(reason)"
                ])
                if reason == "ExpiredProviderToken" { issued = nil }
                guard ["BadDeviceToken", "Unregistered"].contains(reason) else { return .failed }
                rejected += 1
            } catch {
                logger.warning("APNs unreachable", metadata: ["error": "\(type(of: error))"])
                return .failed
            }
        }
        if rejected == hosts.count { try? register(nil) }
        return .nodevice
    }

    // Apple asks to reuse a provider token between 20 and 60 minutes.
    private func providerToken() throws -> String {
        if let issued, Date().timeIntervalSince(issued.date) < 45 * 60 { return issued.token }
        let date = Date()
        let token = try config.providerToken(at: date)
        issued = (token, date)
        return token
    }
}

/// Only Asterisk calls these routes, over loopback and with the shared key.
struct PushKeyMiddleware: AsyncMiddleware {
    let secret: String

    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        let given = SHA256.hash(data: Data((request.headers.first(name: "X-Linea-Key") ?? "").utf8))
        // Digest comparison is constant time.
        guard given == SHA256.hash(data: Data(secret.utf8)) else { throw Abort(.unauthorized) }
        return try await next.respond(to: request)
    }
}

func pushRoutes(_ app: Application, _ config: PushConfig) {
    let service = PushService(config)
    let routes = app.grouped(PushKeyMiddleware(secret: config.secret))
    // An empty token means the iPhone no longer wants calls.
    routes.post("device") { request async throws -> String in
        struct Body: Content { let token: String }
        let token = try request.content.decode(Body.self).token
        guard token.isEmpty || PushService.valid(token) else { throw Abort(.badRequest) }
        try await service.register(token.isEmpty ? nil : token)
        return token.isEmpty ? "removed" : "stored"
    }
    routes.post("calls") { request async throws -> String in
        struct Body: Content { let id: UUID }
        let call = try request.content.decode(Body.self).id
        return await service.ring(call, client: request.client, logger: request.logger).rawValue
    }
}
