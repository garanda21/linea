import Foundation

struct IncomingDialog {
    let invite: Message
    let media: Media
    let tag = UUID().uuidString
    var answered = false
    var acknowledged = false
    var lastResponse = Data()
    var retry = Date.distantFuture
    var interval = 0.5
    var deadline = Date().addingTimeInterval(60)

    var identifier: String { invite.field("Call-ID") }
    var recipient: String { invite.field("To") + ";tag=" + tag }
    var caller: String {
        let from = invite.field("From")
        guard !invite.field("Privacy").lowercased().contains("id"),
              let start = from.firstMatch(of: /(?:sips?|tel):/)?.range,
              let user = from[start.upperBound...].split(whereSeparator: { "@;>".contains($0) }).first,
              let number = Account.pastedNumber(String(user)) else { return "Desconocido" }
        return number
    }

    func matches(_ request: Message) -> Bool {
        request.field("Call-ID") == identifier &&
        request.field("From") == invite.field("From") &&
        request.field("CSeq").split(separator: " ").first == invite.field("CSeq").split(separator: " ").first
    }

    static func response(to request: Message, status: String, tag: String? = nil,
                         contact: String? = nil, body: String = "") -> Data {
        var fields = ["SIP/2.0 " + status]
        fields += request.values("Via").map { "Via: " + $0 }
        fields += request.values("Record-Route").map { "Record-Route: " + $0 }
        var to = request.field("To")
        if let tag, !to.contains(";tag=") { to += ";tag=" + tag }
        fields += ["From: " + request.field("From"), "To: " + to,
                   "Call-ID: " + request.field("Call-ID"), "CSeq: " + request.field("CSeq")]
        if let contact { fields.append("Contact: " + contact) }
        if !body.isEmpty { fields.append("Content-Type: application/sdp") }
        return Data(Message.pack(fields, body).utf8)
    }

    func bye(local: String, transport: String) -> Data {
        let fields = ["BYE \(invite.contact ?? "") SIP/2.0",
                      "Via: SIP/2.0/\(transport) \(local);branch=z9hG4bK\(UUID().uuidString);rport",
                      "Max-Forwards: 70", "From: " + recipient, "To: " + invite.field("From"),
                      "Call-ID: " + identifier, "CSeq: 1 BYE"]
        return Data(Message.pack(fields + invite.values("Record-Route").map { "Route: " + $0 }).utf8)
    }
}
