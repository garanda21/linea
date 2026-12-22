import Foundation

/// Tells the home server where to send VoIP pushes, in an authenticated SIP MESSAGE.
@MainActor
enum PushAnnouncement {
    /// A nil token asks the server to stop. Returns whether the server accepted it.
    static func send(_ token: String?, to line: Account, timeout: Duration = .seconds(6)) async -> Bool {
        guard line.kind == .server, let signal = try? Channel(tcp: false),
              (try? await signal.connect(line.server.isEmpty ? line.domain : line.server)) != nil else { return false }
        let uri = "sip:push@" + line.domain
        let identity = "sip:\(line.user)@\(line.domain)"
        let call = UUID().uuidString, tag = UUID().uuidString
        let deadline = ContinuousClock.now + timeout
        var challenge: Challenge?
        for sequence in 1...2 {
            var fields = ["MESSAGE \(uri) SIP/2.0",
                          "Via: SIP/2.0/UDP \(signal.address):\(signal.port);branch=z9hG4bK\(UUID().uuidString);rport",
                          "Max-Forwards: 70", "From: <\(identity)>;tag=\(tag)", "To: <\(uri)>",
                          "Call-ID: \(call)", "CSeq: \(sequence) MESSAGE", "Content-Type: text/plain"]
            if let header = challenge?.header(line, method: "MESSAGE", uri: uri) {
                fields.append("Authorization: " + header)
            }
            let packet = Data(Message.pack(fields, token ?? "off").utf8)
            var interval = Duration.milliseconds(500), retry = ContinuousClock.now
            var response: Message?
            while response == nil {
                guard ContinuousClock.now < deadline, !Task.isCancelled else { return false }
                if ContinuousClock.now >= retry {
                    guard (try? signal.send(packet)) != nil else { return false }
                    retry = .now + interval
                    interval *= 2
                }
                guard let messages = try? signal.messages() else { return false }
                response = messages.first {
                    $0.code >= 200 && $0.field("Call-ID") == call && $0.field("CSeq") == "\(sequence) MESSAGE"
                }
                if response == nil { try? await Task.sleep(for: .milliseconds(30)) }
            }
            guard let response else { return false }
            if response.code < 300 { return true }
            guard response.code == 401, let next = Challenge(response.field("WWW-Authenticate")) else { return false }
            challenge = next
        }
        return false
    }
}
