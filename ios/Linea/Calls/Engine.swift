import Foundation

@MainActor
final class Engine {
    enum Event {
        case listening(Date), incoming(String), registered, dialing, ringing, connected, ended(String?)
    }
    private var session: Session?
    func start(_ account: Account, number: String, using listener: Session? = nil, notify: @escaping (Event) -> Void) {
        do {
            session = try Session(account, number, borrowing: listener, notify)
            session?.run()
        } catch { notify(.ended("No se pudo abrir la conexión SIP.")) }
    }

    func audio(_ enabled: Bool) {
        session?.activated = enabled
        session?.syncAudio()
    }

    func mute(_ muted: Bool) { session?.voice.muted = muted }
    func stop() {
        session?.close()
        session = nil
    }
}

@MainActor
final class Session {
    let line: Account
    let target: String
    let checking: Bool
    let listening: Bool
    private var inbound: IncomingDialog?
    private var renewal = Date.distantFuture
    private var bound = false
    var preparingOutgoing = false
    private var borrowed = false
    private weak var owner: Session?
    var readyToDial: Bool {
        listening && bound && !finished && !borrowed && inbound == nil && registrationDeadline == nil
    }

    private var registrationAuth: [String: Challenge] = [:]
    let notify: (Engine.Event) -> Void
    let signal: Channel
    let voice: Voice
    var activated = false
    var media: Media?
    private var task: Task<Void, Never>?
    private let tag = UUID().uuidString
    private let registration = UUID().uuidString
    private let dialog = UUID().uuidString
    private var callID: String
    private var sequence = 0
    private var branch = ""
    private var method = "REGISTER"
    private var attempts = 0
    private var challenges: [String: Challenge] = [:]
    private var to = ""
    private var remote = ""
    private var routes: [String] = []
    private var packet = Data()
    private var interval = 0.5
    private var retry = Date.distantFuture
    private var registrationDeadline: ContinuousClock.Instant?
    private var expires = 120
    private var established = false
    private var finished = false
    private var sent = false
    private var lastAck = Data()

    init(_ line: Account, _ number: String, listening: Bool = false, borrowing listener: Session? = nil, _ notify: @escaping (Engine.Event) -> Void) throws {
        self.listening = listening
        checking = number.isEmpty && !listening
        self.line = line
        self.notify = notify
        callID = registration
        target = "sip:" + number.replacingOccurrences(of: "#", with: "%23") + "@" + line.domain
        voice = try Voice()
        if let listener {
            guard listener.line == line, listener.readyToDial, !number.isEmpty else { throw Channel.Failure() }
            signal = listener.signal
            owner = listener
            listener.borrowed = true
            method = "INVITE"
            callID = dialog
        } else {
            signal = try Channel(tcp: line.tcp)
        }
    }

    private var registrar: String { line.server.isEmpty ? line.domain : line.server }
    private var identity: String { "sip:\(line.user)@\(line.domain)" }
    private var transport: String { line.tcp ? "TCP" : "UDP" }
    private var local: String { "\(signal.address):\(signal.port)" }
    private var contact: String { "<sip:\(line.user)@\(local);transport=\(transport.lowercased())>" }
    private var from: String {
        let display = line.caller.isEmpty || method == "REGISTER" ? "" : "\"\(line.caller)\" "
        return "\(display)<\(identity)>;tag=\(tag)"
    }
    private var opus: Bool { line.kind == .server }
    private var offer: String {
        let ip = signal.address
        return (["v=0", "o=- 1 1 IN IP4 \(ip)", "s=Linea", "c=IN IP4 \(ip)", "t=0 0",
                "m=audio \(voice.socket.port) RTP/AVP \(opus ? "\(Opus.payload) " : "")8 0"]
            + (opus ? Opus.attributes : [])
            + ["a=rtpmap:8 PCMA/8000", "a=rtpmap:0 PCMU/8000", "a=ptime:20", "a=sendrecv", ""]).joined(separator: "\r\n")
    }

    func run() {
        task = Task { [weak self] in
            guard let self else { return }
            do {
                if owner != nil {
                    print("[Linea] SIP using active registration")
                    notify(.dialing)
                } else {
                    try await signal.connect(line.useProxy ? line.proxy : registrar)
                }
                try Task.checkCancellation()
                try sendRequest()
                while !Task.isCancelled {
                    // The outbound dialog is the only socket reader until it ends.
                    if borrowed {
                        try await Task.sleep(for: .milliseconds(100))
                        continue
                    }
                    for message in try signal.messages() where !finished && !borrowed { try handle(message) }
                    if finished || Task.isCancelled { return }
                    if listening { try maintainListener() }
                    if let registrationDeadline, ContinuousClock.now >= registrationDeadline, !finished {
                        finished = true
                        notify(.ended("El servidor no respondió al registro en 32 segundos. Comprueba la red y el proxy antes de volver a llamar."))
                        return
                    }
                    if retry <= Date(), !finished {
                        try signal.send(packet)
                        interval = min(4, interval * 2)
                        retry = Date().addingTimeInterval(interval)
                    }
                    try await Task.sleep(for: .milliseconds(established || listening ? 90 : 30))
                }
            } catch {
                if !Task.isCancelled { notify(.ended("No se pudo comunicar con el servidor SIP. Comprueba la red, el puerto y el proxy.")) }
            }
        }
    }

    private func headers(_ verb: String, uri: String, recipient: String, via: String) -> [String] {
        ["\(verb) \(uri) SIP/2.0", "Via: SIP/2.0/\(transport) \(local);branch=\(via);rport",
         "Max-Forwards: 70", "From: \(from)", "To: \(recipient)", "Call-ID: \(callID)",
         "CSeq: \(sequence) \(verb)"] + routes.map { "Route: \($0)" }
    }

    private func sendRequest() throws {
        sequence += 1
        branch = "z9hG4bK" + UUID().uuidString
        let registering = method == "REGISTER"
        let uri = registering ? "sip:" + registrar : target
        to = "<\(registering ? identity : target)>"
        var fields = headers(method, uri: uri, recipient: to, via: branch)
        // A REGISTER without Contact queries bindings without replacing another phone.
        if !checking {
            fields.append("Contact: " + contact)
            fields.append(registering ? "Expires: \(expires)" : "Content-Type: application/sdp")
        }
        for key in Array(challenges.keys) {
            if let value = challenges[key]?.header(line, method: method, uri: uri) {
                fields.append(key + ": " + value)
            }
        }
        packet = Data(Message.pack(fields, registering ? "" : offer).utf8)
        print("[Linea] SIP send \(method == "REGISTER" && expires == 0 ? "unregister" : method)")
        try signal.send(packet)
        sent = true
        registrationDeadline = registering ? .now + .seconds(32) : nil
        interval = 0.5
        retry = line.tcp ? .distantFuture : Date().addingTimeInterval(interval)
    }

    private func receive(_ request: Message) throws {
        guard let verb = request.line.split(separator: " ").first, !request.field("Via").isEmpty else { return }
        func reply(_ code: String) throws {
            try signal.send(IncomingDialog.response(to: request, status: code, tag: inbound?.tag))
        }
        switch verb {
        case "INVITE":
            if preparingOutgoing { try reply("486 Busy Here"); return }
            if let inbound {
                if inbound.matches(request) { try signal.send(inbound.lastResponse) }
                else { print("[Linea] SIP additional INVITE"); try reply("486 Busy Here") }
                return
            }
            guard !request.field("Call-ID").isEmpty, !request.field("From").isEmpty,
                  !request.field("To").isEmpty, request.contact != nil,
                  request.field("CSeq").hasSuffix(" INVITE") else { try reply("400 Bad Request"); return }
            guard !request.field("To").contains(";tag=") else { try reply("481 Call Does Not Exist"); return }
            guard let audio = Media(request.body, opus: opus) else { try reply("488 Not Acceptable Here"); return }
            var dialog = IncomingDialog(invite: request, media: audio)
            dialog.lastResponse = IncomingDialog.response(to: request, status: "180 Ringing", tag: dialog.tag, contact: contact)
            try signal.send(dialog.lastResponse)
            inbound = dialog
            retry = .distantFuture
            registrationDeadline = nil
            print("[Linea] SIP incoming INVITE")
            notify(.incoming(dialog.caller))
        case "CANCEL":
            guard let inbound, inbound.matches(request) else { try reply("481 Call Does Not Exist"); return }
            try reply("200 OK")
            if !inbound.answered {
                try signal.send(IncomingDialog.response(to: inbound.invite, status: "487 Request Terminated", tag: inbound.tag))
                finished = true
                notify(.ended(nil))
            }
        case "ACK":
            if let dialog = inbound, dialog.answered, dialog.matches(request),
               request.field("To").contains(";tag=" + dialog.tag) {
                print("[Linea] SIP incoming ACK")
                inbound?.acknowledged = true
            }
        case "BYE":
            guard let inbound, inbound.answered, request.field("Call-ID") == inbound.identifier,
                  request.field("To").contains(";tag=" + inbound.tag) else { try reply("481 Call Does Not Exist"); return }
            try reply("200 OK")
            finished = true
            notify(.ended(nil))
        case "OPTIONS": try reply("200 OK")
        default: try reply("501 Not Implemented")
        }
    }

    func answer() throws {
        guard var dialog = inbound, !dialog.answered, !finished else { throw Channel.Failure() }
        let ip = signal.address
        let pt = dialog.media.payload
        let codec = dialog.media.opus
            ? Opus.attributes.map { $0.replacing(":\(Opus.payload) ", with: ":\(pt) ") }
            : ["a=rtpmap:\(pt) \(pt == 8 ? "PCMA" : "PCMU")/8000"]
        let body = (["v=0", "o=- 1 1 IN IP4 \(ip)", "s=Linea", "c=IN IP4 \(ip)", "t=0 0",
                    "m=audio \(voice.socket.port) RTP/AVP \(pt)"]
            + codec + ["a=ptime:20", "a=sendrecv", ""]).joined(separator: "\r\n")
        dialog.lastResponse = IncomingDialog.response(to: dialog.invite, status: "200 OK", tag: dialog.tag,
                                                      contact: contact, body: body)
        try signal.send(dialog.lastResponse)
        print("[Linea] SIP answer sent pt=\(pt)")
        dialog.answered = true
        dialog.retry = Date().addingTimeInterval(0.5)
        dialog.deadline = Date().addingTimeInterval(32)
        inbound = dialog
        media = dialog.media
        syncAudio()
    }

    private func maintainListener() throws {
        if var dialog = inbound {
            guard !dialog.acknowledged else { return }
            if Date() >= dialog.deadline {
                notify(.ended(dialog.answered ? "No se recibió la confirmación SIP." : nil))
            } else if dialog.answered && Date() >= dialog.retry {
                try signal.send(dialog.lastResponse)
                dialog.interval = min(4, dialog.interval * 2)
                dialog.retry = Date().addingTimeInterval(dialog.interval)
                inbound = dialog
            }
        } else if Date() >= renewal {
            renewal = .distantFuture
            attempts = 0
            try sendRequest()
        }
    }

    private func handle(_ message: Message) throws {
        if message.code == 0 {
            if listening { try receive(message); return }
            if message.line.hasPrefix("ACK ") || message.field("Via").isEmpty { return }
            let bye = message.line.hasPrefix("BYE ") && message.field("Call-ID") == dialog && established
            let ok = bye || message.line.hasPrefix("OPTIONS ")
            let fields = ["Via", "From", "To", "Call-ID", "CSeq"].flatMap { key in
                message.values(key).map { key + ": " + $0 }
            }
            try signal.send(Data(Message.pack([ok ? "SIP/2.0 200 OK" : "SIP/2.0 486 Busy Here"] + fields).utf8))
            if bye {
                finished = true
                notify(.ended(nil))
            }
            return
        }
        if listening && (inbound != nil || registrationDeadline == nil) { return }
        guard message.field("Call-ID") == callID,
              message.field("CSeq") == "\(sequence) \(method)",
              message.field("Via").contains(branch) else { return }
        let code = message.code
        print("[Linea] SIP \(method) response \(code)")
        if established {
            if (200..<300).contains(code) { try signal.send(lastAck) }
            return
        }
        if method == "INVITE" || code >= 200 { retry = .distantFuture }
        if code < 200 {
            if code == 180 || code == 183 { notify(.ringing) }
            return
        }
        if method == "INVITE" {
            if code < 300 {
                to = message.field("To")
                remote = message.contact ?? target
                routes = message.values("Record-Route").reversed()
                established = true
            }
            let ack = headers("ACK", uri: established ? remote : target, recipient: message.field("To"),
                              via: established ? "z9hG4bK" + UUID().uuidString : branch)
            lastAck = Data(Message.pack(ack).utf8)
            try signal.send(lastAck)
        }
        if code == 401 || code == 407 {
            let proxy = code == 407
            guard attempts < 3, let challenge = Challenge(message.field(proxy ? "Proxy-Authenticate" : "WWW-Authenticate")) else {
                finished = true
                notify(.ended("Error de autenticación SIP (\(code)). Revisa las credenciales y el método de autenticación."))
                return
            }
            challenges[proxy ? "Proxy-Authorization" : "Authorization"] = challenge
            attempts += 1
            try sendRequest()
        } else if code == 423, method == "REGISTER", !checking, expires == 120,
                  let minimum = Int(message.field("Min-Expires")), (121...3600).contains(minimum) {
            expires = minimum
            try sendRequest()
        } else if code == 408 {
            finished = true
            let reason = method == "REGISTER"
                ? "El registro ha agotado el tiempo de espera (SIP 408). Espera unos segundos y comprueba la red antes de volver a llamar."
                : "La llamada ha agotado el tiempo de espera (SIP 408)."
            notify(.ended(reason))
        } else if code >= 300 {
            finished = true
            if code == 403 && method == "INVITE" {
                let cause = message.field("Reason").firstMatch(of: /(?i)cause=([0-9]{1,3})\b/).map { String($0.1) }
                let detail = cause.map { ", causa " + $0 } ?? ""
                print("[Linea] SIP forbidden" + detail)
                notify(.ended("El operador rechazó la llamada (SIP 403" + detail + ")."))
                return
            }
            notify(.ended(code == 486 ? "La línea está ocupada." : "El servidor rechazó \(method) (SIP \(code))."))
        } else if method == "REGISTER" {
            if listening {
                registrationDeadline = nil
                let binding = message.values("Contact").first { $0.contains(local) }
                let requested = binding?.lowercased().firstMatch(of: /;expires=([0-9]+)/).flatMap { Int($0.1) }
                let lifetime = min(requested ?? Int(message.field("Expires")) ?? expires, expires)
                guard lifetime > 0 else {
                    finished = true
                    notify(.ended("El servidor no ha mantenido el registro."))
                    return
                }
                bound = true
                renewal = Date().addingTimeInterval(Double(lifetime) * 0.75)
                notify(.listening(Date().addingTimeInterval(Double(lifetime))))
                return
            }
            if checking {
                finished = true
                notify(.registered)
                return
            }
            bound = true
            registrationAuth = challenges
            method = "INVITE"
            callID = dialog
            attempts = 0
            challenges.removeAll()
            notify(.dialing)
            try sendRequest()
        } else {
            guard let audio = Media(message.body, opus: opus) else {
                notify(.ended("El servidor no ha negociado audio G.711."))
                return
            }
            media = audio
            notify(.connected)
            syncAudio()
        }
    }

    func syncAudio() {
        guard activated else { voice.stop(); return }
        guard let media else { return }
        do {
            try voice.start(media) { [weak self] in
                guard let self, self.activated else { return }
                self.notify(.ended("El motor de audio se detuvo y no se pudo recuperar."))
            }
        }
        catch { notify(.ended("No se pudo iniciar el audio de la llamada.")) }
    }

    func close() {
        task?.cancel()
        task = nil
        voice.stop()
        defer {
            owner?.borrowed = false
            owner = nil
        }
        if listening {
            if !finished, let inbound {
                let packet = inbound.answered ? inbound.bye(local: local, transport: transport)
                    : IncomingDialog.response(to: inbound.invite, status: "486 Busy Here", tag: inbound.tag)
                try? signal.send(packet)
            }
            if bound {
                bound = false
                expires = 0
                try? sendRequest()
            }
            finished = true
            return
        }
        defer {
            // Release only this socket's binding, never another handset's contact.
            if bound {
                bound = false
                challenges = registrationAuth
                routes = []
                method = "REGISTER"
                callID = registration
                expires = 0
                try? sendRequest()
            }
        }
        guard !finished, sent, method == "INVITE" else { return }
        finished = true
        if established { sequence += 1 }
        let fields = headers(established ? "BYE" : "CANCEL", uri: established ? remote : target,
                             recipient: to, via: established ? "z9hG4bK" + UUID().uuidString : branch)
        try? signal.send(Data(Message.pack(fields).utf8))
    }
}
