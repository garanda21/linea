import Foundation
import Testing
@testable import Linea

@Test @MainActor func pushPayload() {
    let id = UUID()
    #expect(PushRegistry.call(["aps": [String: String](), "call": id.uuidString.lowercased()]) == id)
    // Still a call to report, whatever the payload says.
    _ = PushRegistry.call(["call": "nope"])
}

@Test @MainActor func pushedCallShowsTheNumberLater() {
    // An early localizedCallerName would override every later number.
    #expect(Phone.callUpdate(nil).localizedCallerName == nil)
    let update = Phone.callUpdate("600111222")
    #expect(update.remoteHandle?.type == .phoneNumber)
    #expect(update.remoteHandle?.value == "600111222")
    #expect(update.localizedCallerName == nil)
    #expect(Phone.callUpdate("Desconocido").localizedCallerName == "Desconocido")
}

@Test(arguments: [true, false]) @MainActor func pushTokenAnnouncement(enabled: Bool) async throws {
    let server = try Channel()
    var line = Account.server()
    line.domain = "127.0.0.1:\(server.port)"
    line.password = "fixture-password"
    let token = enabled ? String(repeating: "ab", count: 32) : nil
    let sending = Task { await PushAnnouncement.send(token, to: line) }

    func next() async throws -> Message {
        for _ in 0..<200 {
            if let data = try server.receive() { return Message(String(decoding: data, as: UTF8.self)) }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw Channel.Failure()
    }
    _ = fcntl(server.descriptor, F_SETFL, O_NONBLOCK)
    let first = try await next()
    #expect(first.line == "MESSAGE sip:push@\(line.domain) SIP/2.0")
    #expect(first.field("Authorization").isEmpty)
    let port = try #require(first.field("Via").firstMatch(of: /127\.0\.0\.1:([0-9]+)/).flatMap { UInt16($0.1) })
    var peer = sockaddr_in()
    peer.sin_family = sa_family_t(AF_INET)
    peer.sin_port = port.bigEndian
    peer.sin_addr.s_addr = inet_addr("127.0.0.1")
    try server.link(peer)
    func reply(_ message: Message, _ status: String, _ extra: [String] = []) throws {
        let fields = ["SIP/2.0 " + status, "Via: " + message.field("Via"), "Call-ID: " + message.field("Call-ID"),
                      "CSeq: " + message.field("CSeq")] + extra
        try server.send(Data(Message.pack(fields).utf8))
    }
    try reply(first, "401 Unauthorized", [#"WWW-Authenticate: Digest realm="asterisk", nonce="n", algorithm=MD5, qop="auth""#])
    var second = try await next()
    while second.field("CSeq") == first.field("CSeq") { second = try await next() }
    #expect(second.field("Authorization").contains(#"username="linea-iphone""#))
    #expect(second.body == (enabled ? token : "off"))
    try reply(second, "202 Accepted")
    #expect(await sending.value)
}

@Test @MainActor func pushTokenStaysAwayFromCarriers() async {
    #expect(await !PushAnnouncement.send("ab", to: Account(domain: "127.0.0.1", user: "u", password: "p")))
}
