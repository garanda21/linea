import Crypto
import Foundation
import Testing
import VaporTesting
@testable import LineaServer

private let secret = String(repeating: "k", count: 64)
private let token = String(repeating: "ab", count: 32)
private let form = HTTPHeaders([("X-Linea-Key", secret), ("Content-Type", "application/x-www-form-urlencoded")])

private func fixture(hosts: [String] = []) -> PushConfig {
    PushConfig(secret: secret, signingKey: .init(), keyID: "KEY1234567", teamID: "TEAM123456",
               topic: "com.example.linea.voip",
               deviceFile: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path,
               hosts: hosts)
}

/// Records what a fake APNs host receives.
private actor Inbox {
    var requests: [(path: String, headers: HTTPHeaders, body: String)] = []
    func add(_ request: Request) {
        requests.append((request.url.path, request.headers, request.body.string ?? ""))
    }
}

@Test func providerTokenIsSigned() throws {
    let config = fixture()
    let parts = try config.providerToken(at: Date(timeIntervalSince1970: 1000)).split(separator: ".").map(String.init)
    #expect(parts.count == 3)
    func decode(_ text: String) throws -> Data {
        var value = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while value.count % 4 != 0 { value += "=" }
        return try #require(Data(base64Encoded: value))
    }
    #expect(try decode(parts[1]) == Data(#"{"iss":"TEAM123456","iat":1000}"#.utf8))
    let signature = try P256.Signing.ECDSASignature(rawRepresentation: decode(parts[2]))
    #expect(config.signingKey.publicKey.isValidSignature(signature, for: Data((parts[0] + "." + parts[1]).utf8)))
}

@Test func pushConfiguration() throws {
    #expect(try PushConfig.load([:]) == nil)
    #expect(throws: PushConfig.ConfigurationError.self) { try PushConfig.load(["APNS_KEY_ID": "KEY1234567"]) }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let key = folder.appendingPathComponent("key"), pem = folder.appendingPathComponent("apns.p8")
    try secret.write(to: key, atomically: true, encoding: .utf8)
    try P256.Signing.PrivateKey().pemRepresentation.write(to: pem, atomically: true, encoding: .utf8)
    var env = ["LINEA_KEY_FILE": key.path, "APNS_KEY_FILE": pem.path,
               "APNS_KEY_ID": "KEY1234567", "APNS_TEAM_ID": "TEAM123456"]
    #expect(throws: PushConfig.ConfigurationError.self) { try PushConfig.load(env) }
    env["APNS_TOPIC"] = "com.example.linea.voip"
    #expect(try PushConfig.load(env)?.topic == "com.example.linea.voip")
    env["APNS_KEY_ID"] = "short"
    #expect(throws: PushConfig.ConfigurationError.self) { try PushConfig.load(env) }
}

@Test func pushRoutesNeedTheKeyAndAValidToken() async throws {
    let config = fixture()
    defer { try? FileManager.default.removeItem(atPath: config.deviceFile) }
    try await withApp { app in
        pushRoutes(app, config)
        try await app.testing().test(.POST, "calls", body: ByteBuffer(string: "id=\(UUID())")) { response in
            #expect(response.status == .unauthorized)
        }
        try await app.testing().test(.POST, "device", headers: form, body: ByteBuffer(string: "token=../etc")) { response in
            #expect(response.status == .badRequest)
        }
        try await app.testing().test(.POST, "calls", headers: form, body: ByteBuffer(string: "id=\(UUID())")) { response in
            #expect(response.body.string == "nodevice")
        }
        try await app.testing().test(.POST, "device", headers: form, body: ByteBuffer(string: "token=\(token)")) { response in
            #expect(response.body.string == "stored")
        }
        #expect(try String(contentsOfFile: config.deviceFile, encoding: .utf8) == token)
        try await app.testing().test(.POST, "device", headers: form, body: ByteBuffer(string: "token=")) { response in
            #expect(response.body.string == "removed")
        }
        #expect(!FileManager.default.fileExists(atPath: config.deviceFile))
    }
}

@Test func pushFallsBackToTheOtherEnvironment() async throws {
    let inbox = Inbox()
    try await withApp { apple in
        apple.post("wrong", "3", "device", ":token") { request -> Response in
            await inbox.add(request)
            return Response(status: .badRequest, headers: ["content-type": "application/json"],
                            body: .init(string: #"{"reason":"BadDeviceToken"}"#))
        }
        apple.post("right", "3", "device", ":token") { request -> HTTPStatus in
            await inbox.add(request)
            return .ok
        }
        try await apple.asyncBoot()
        try await apple.http.server.shared.start(address: .hostname("127.0.0.1", port: 0))
        let port = try #require(apple.http.server.shared.localAddress?.port)
        let config = fixture(hosts: ["http://127.0.0.1:\(port)/wrong", "http://127.0.0.1:\(port)/right"])
        defer { try? FileManager.default.removeItem(atPath: config.deviceFile) }
        let service = PushService(config)
        try await service.register(token)
        let call = UUID()
        #expect(await service.ring(call, client: apple.client, logger: apple.logger) == .sent)
        // The working host is remembered.
        #expect(await service.ring(call, client: apple.client, logger: apple.logger) == .sent)
        let requests = await inbox.requests
        #expect(requests.map(\.path) == ["wrong", "right", "right"].map { "/\($0)/3/device/\(token)" })
        let push = try #require(requests.last)
        #expect(push.headers.first(name: "apns-push-type") == "voip")
        #expect(push.headers.first(name: "apns-topic") == "com.example.linea.voip")
        let expiration = push.headers.first(name: "apns-expiration").flatMap(TimeInterval.init) ?? 0
        #expect((20...31).contains(expiration - Date().timeIntervalSince1970))
        #expect(push.body == #"{"aps":{},"call":"\#(call.uuidString)"}"#)

        // A token rejected everywhere is forgotten.
        let stale = fixture(hosts: ["http://127.0.0.1:\(port)/wrong"])
        let other = PushService(stale)
        try await other.register(token)
        #expect(await other.ring(call, client: apple.client, logger: apple.logger) == .nodevice)
        #expect(!FileManager.default.fileExists(atPath: stale.deviceFile))
        await apple.http.server.shared.shutdown()
    }
}
