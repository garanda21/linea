import Testing
@testable import Linea

@Test func endpoints() {
    #expect(Account.endpoint("sip.example.org:5060"))
    #expect(Account.endpoint("192.168.1.1"))
    for host in ["", "a:0", "a:65536", "sip:a", "a\r\nFrom:b", "a;b", "a..b"] {
        #expect(!Account.endpoint(host))
    }
}

@Test func accounts() {
    var lines = Lines()
    var first = Account(name: "Casa", domain: "example.org", user: "123", password: "test")
    #expect(first.valid)
    first.useProxy = true
    #expect(!first.valid)
    first.proxy = "proxy.example.org:5060"
    #expect(first.valid)
    lines.save(first)
    let second = Account(name: "Trabajo")
    lines.save(second)
    lines.save(first)
    #expect(lines.current == second)
    lines.remove(second.id)
    #expect(lines.current == first)
}

@Test func numbers() {
    #expect(Account.dialable("+34900000000"))
    #expect(!Account.dialable("1@other"))
    #expect(!Account.dialable("+"))
}

import Foundation
import Darwin

@Test func codec() {
    for law in [true, false] {
        for sample: Int16 in [-32000, -500, 0, 500, 32000] {
            let decoded = G711.decode(G711.encode(sample, alaw: law), alaw: law)
            #expect(abs(Int(sample) - Int(decoded)) <= 512)
        }
    }
}

enum Scenario { case call, probe, timeout, answer, decline, cancel, reuse }

@Test(arguments: [Scenario.call, .probe, .timeout, .answer, .decline, .cancel, .reuse]) @MainActor func localCall(scenario: Scenario) async throws {
    let probe = scenario == .probe
    var failure: String?
    let server = try Channel()
    let line = Account(name: "Local", domain: "example.invalid", user: "123", password: "example",
                       useProxy: true, proxy: "127.0.0.1:\(server.port)")
    var connected = false
    var accepted = false
    let incoming = [Scenario.answer, .decline, .cancel, .reuse].contains(scenario)
    var online = false
    var callers: [String] = []
    var ended = false
    let session = try Session(line, probe || incoming ? "" : "555", listening: incoming) { event in
        if case .listening = event { online = true }
        if case .incoming(let caller) = event { callers.append(caller) }
        if case .ended = event { ended = true }
        if case .ended(let reason) = event { failure = reason }
        if case .registered = event { accepted = true }
        if case .connected = event { connected = true }
    }
    session.run()
    defer { session.close() }
    var peer = sockaddr_in()
    func next() async throws -> Message {
        for _ in 0..<150 {
            var bytes = [UInt8](repeating: 0, count: 8192)
            var size = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to: &peer) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(server.descriptor, &bytes, 8192, MSG_DONTWAIT, $0, &size)
                }
            }
            if count > 0 { return Message(String(decoding: bytes.prefix(count), as: UTF8.self)) }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw Channel.Failure()
    }
    let register = try await next()
    try server.link(peer)
    func respond(_ request: Message, _ code: Int, _ body: String = "") throws {
        var fields = ["SIP/2.0 \(code) Test"]
        for key in ["Via", "From", "To", "Call-ID", "CSeq"] {
            fields.append(key + ": " + request.field(key))
        }
        if scenario == .answer { fields.append("Expires: 1") }
        if code == 423 { fields.append("Min-Expires: 600") }
        fields.append(#"WWW-Authenticate: Digest realm="local", nonce="test", qop="auth""#)
        try server.send(Data(Message.pack(fields, body).utf8))
    }
    #expect(register.line == "REGISTER sip:example.invalid SIP/2.0")
    #expect(register.field("Contact").isEmpty == probe)
    if incoming {
        try respond(register, 200)
        for _ in 0..<100 where !online { try await Task.sleep(for: .milliseconds(10)) }
        #expect(online)
        if scenario == .reuse {
            let engine = Engine()
            var rejected = false
            engine.start(line, number: "555", using: session) { event in
                if case .ended(let reason) = event {
                    rejected = reason?.contains("403") == true
                    engine.stop()
                }
            }
            let first = try await next()
            #expect(first.line.hasPrefix("INVITE "))
            #expect(first.field("Contact") == register.field("Contact"))
            try respond(first, 403)
            let firstAck = try await next()
            #expect(firstAck.line.hasPrefix("ACK "))
            #expect(rejected && session.readyToDial)
            engine.start(line, number: "555", using: session) { event in
                if case .connected = event { connected = true }
            }
            let second = try await next()
            #expect(second.line.hasPrefix("INVITE "))
            #expect(second.field("Contact") == register.field("Contact"))
            #expect(second.field("Call-ID") != first.field("Call-ID"))
            try respond(second, 200, "v=0\r\nc=IN IP4 127.0.0.1\r\nm=audio 9000 RTP/AVP 8\r\n")
            let ack = try await next()
            #expect(connected && ack.line.hasPrefix("ACK "))
            engine.stop()
            let bye = try await next()
            #expect(bye.line.hasPrefix("BYE "))
            #expect(session.readyToDial)
        }
        if scenario == .answer {
            let renewal = try await next()
            #expect(renewal.field("Contact") == register.field("Contact"))
            #expect(renewal.field("Call-ID") == register.field("Call-ID"))
            #expect(renewal.field("CSeq") == "2 REGISTER")
            try respond(renewal, 200)
        }
        let from = "<sip:+34900000000@example.invalid>;tag=test"
        let to = "<sip:123@example.invalid>"
        func send(_ verb: String, _ recipient: String, _ body: String = "") throws {
            let fields = ["\(verb) sip:123@example.invalid SIP/2.0",
                          "Via: SIP/2.0/UDP 127.0.0.1;branch=z9hG4bK-1", "From: " + from,
                          "To: " + recipient, "Call-ID: incoming", "CSeq: 1 " + verb,
                          "Contact: <sip:test@127.0.0.1>", "Content-Type: application/sdp"]
            try server.send(Data(Message.pack(fields, body).utf8))
        }
        let offer = "v=0\r\nc=IN IP4 127.0.0.1\r\nm=audio 9000 RTP/AVP 8 0\r\n"
        try send("INVITE", to, offer)
        let ringing = try await next()
        #expect(ringing.code == 180)
        try send("INVITE", to, offer)
        let duplicate = try await next()
        #expect(duplicate.field("To") == ringing.field("To"))
        #expect(callers == ["+34900000000"])
        if scenario == .cancel {
            try send("CANCEL", to)
            let ok = try await next()
            let terminated = try await next()
            #expect(ok.code == 200 && terminated.code == 487)
            #expect(ended)
        } else if scenario == .decline {
            session.close()
            let busy = try await next()
            #expect(busy.code == 486)
        } else {
            try session.answer()
            let answer = try await next()
            #expect(answer.code == 200 && answer.body.contains("RTP/AVP 8\r\n"))
            try send("ACK", answer.field("To"))
            try send("BYE", answer.field("To"))
            let ok = try await next()
            #expect(ok.code == 200 && ended)
        }
        session.close()
        let unregister = try await next()
        #expect(unregister.field("Expires") == "0")
        #expect(unregister.field("Contact") == register.field("Contact"))
        return
    }
    if scenario == .timeout {
        try respond(register, 408)
        for _ in 0..<100 where failure == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(failure?.contains("408") == true)
        #expect(!connected)
        #expect(try server.receive() == nil)
        return
    }
    try respond(register, 401)
    let auth = try await next()
    #expect(auth.field("Authorization").contains("response="))
    if probe {
        try respond(auth, 200)
    } else {
        try respond(auth, 423)
        let adjusted = try await next()
        #expect(adjusted.field("Expires") == "600")
        try respond(adjusted, 200)
    }
    if probe {
        for _ in 0..<100 where !accepted { try await Task.sleep(for: .milliseconds(10)) }
        #expect(accepted)
        #expect(!connected)
        return
    }
    let invite = try await next()
    #expect(invite.line == "INVITE sip:555@example.invalid SIP/2.0")
    try respond(invite, 180)
    try respond(invite, 200, "v=0\r\nc=IN IP4 127.0.0.1\r\nm=audio 9000 RTP/AVP 8\r\n")
    let ack = try await next()
    #expect(ack.line.hasPrefix("ACK "))
    #expect(connected)
    session.close()
    let bye = try await next()
    #expect(bye.line.hasPrefix("BYE "))
    let release = try await next()
    #expect(release.field("Expires") == "0")
    #expect(release.field("Call-ID") == register.field("Call-ID"))
    #expect(release.field("Contact") == register.field("Contact"))
}

@Test func paste() {
    #expect(Account.pastedNumber("  +34 (612) 34-56.78  ") == "+34612345678")
    #expect(Account.pastedNumber("tel:91 123‑45–67") == "911234567")
    #expect(Account.pastedNumber("0034 612 345 678") == "0034612345678")
    #expect(Account.pastedNumber("*123#") == "*123#")
    for invalid in ["", "+", "123+4", "123 ext 4", "123\n456", "123;456", "123,456", String(repeating: "1", count: 33)] {
        #expect(Account.pastedNumber(invalid) == nil)
    }
}

@Test func registrationFreshness() {
    let time = Date()
    let result = RegistrationResult(outcome: .available, date: time)
    #expect(result.isRecent(at: time))
    #expect(!result.isRecent(at: time.addingTimeInterval(60)))
    #expect(!result.isRecent(at: time.addingTimeInterval(-1)))
    #expect(result.title != RegistrationResult(outcome: .registered).title)
}

@Test func foregroundRegistration() {
    var lifecycle = ForegroundCheck()
    let cold = lifecycle.activate()
    let afterAlert = lifecycle.activate()
    lifecycle.enteredBackground()
    let resumed = lifecycle.activate()
    let repeated = lifecycle.activate()
    #expect([cold, afterAlert, resumed, repeated] == [true, false, true, false])
}

@Test func localHistory() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let archive = CallArchive(directory: directory)
    defer { try? FileManager.default.removeItem(at: directory) }
    let line = Account(name: "Prueba", password: "secret-not-for-history")
    let now = Date()
    func record(_ incoming: Bool, answered: Bool = false, declined: Bool = false) -> CallRecord {
        CallRecord(id: UUID(), account: line, number: "555", date: now, connected: answered ? now : nil,
                   incoming: incoming, declined: declined, failed: false, end: now.addingTimeInterval(32))
    }
    try archive.save([record(true), record(true, declined: true), record(true, answered: true),
                      record(false, answered: true), record(false)])
    let stored = try CallArchive(directory: directory).read()
    #expect(stored.map(\.kind) == [.missed, .declined, .incoming, .outgoing, .unanswered])
    #expect(stored[2].seconds == 32)
    #expect(!String(decoding: try JSONEncoder().encode(stored), as: UTF8.self).contains(line.password))
    try archive.save([])
    #expect(try archive.read().isEmpty)
}

@Test func audioSDPScope() throws {
    let body = "v=0\r\nc=IN IP4 192.0.2.1\r\nm=audio 9000 RTP/AVP 0 8\r\nc=IN IP4 192.0.2.2\r\nm=video 9002 RTP/AVP 96\r\nc=IN IP4 192.0.2.3\r\n"
    let audio = try #require(Media(body))
    #expect(audio.host == "192.0.2.2" && audio.port == 9000 && audio.payload == 8)
}

@Test func audioPacket() throws {
    let bytes = Data([0xb1,136,0,1,0,0,0,0,0,0,0,1,0,0,0,2,0,1,0,1,1,2,3,4,0xd5,0x55,0,2])
    let frame = try #require(RTPFrame(bytes))
    #expect(frame.payload == 8 && Array(frame.samples) == [0xd5,0x55])
    #expect(RTPFrame(bytes.prefix(19)) == nil)
}

@Test @MainActor func asymmetricRTP() async throws {
    let receiver = try RTPTransport()
    let sender = try RTPTransport()
    let target = try RTPTransport()
    func address(_ port: UInt16) throws -> Media {
        try #require(Media("c=IN IP4 127.0.0.1\r\nm=audio \(port) RTP/AVP 8\r\n"))
    }
    try receiver.configure(address(target.socket.port))
    try sender.configure(address(receiver.socket.port))
    try target.configure(address(receiver.socket.port))
    let packet = Data([128,8,0,1,0,0,0,0,0,0,0,1,0xd5])
    try sender.send(packet)
    try await Task.sleep(for: .milliseconds(30))
    #expect(try receiver.receive() == packet)
    #expect(receiver.alternatePort)
    try receiver.send(packet)
    try await Task.sleep(for: .milliseconds(30))
    #expect(try target.receive() == packet)
    #expect(try sender.receive() == nil)
}

@Test func audioRecovery() {
    var policy = AudioRecovery()
    let now = ContinuousClock.now
    let initial = policy.nextDelay()
    #expect(initial == 0)
    for _ in 0..<4 {
        policy.running(at: now)
        let delay = policy.nextDelay()
        #expect((delay ?? 0) > 0)
    }
    let exhausted = policy.nextDelay()
    #expect(exhausted == nil)
    policy.running(at: now)
    policy.running(at: now + .seconds(6))
    let reset = policy.nextDelay()
    #expect(reset == 0)
}

@Test func accountsWithoutKindDecodeAsCarrier() throws {
    var saved = Account(name: "Casa", domain: "example.org", user: "123", password: "test")
    saved.kind = .server
    var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as! [String: Any]
    #expect(object["kind"] as? String == "server")
    object.removeValue(forKey: "kind")
    let old = try JSONDecoder().decode(Account.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(old.kind == .carrier)
    #expect(old.user == "123")
}

@Test func serverAccountTemplate() {
    var line = Account.server()
    #expect(line.kind == .server)
    #expect(line.user == Account.serverUser)
    #expect(!line.tcp && !line.useProxy)
    line.domain = "192.168.1.10:5080"
    line.password = String(repeating: "a", count: 32)
    #expect(line.valid)
}
