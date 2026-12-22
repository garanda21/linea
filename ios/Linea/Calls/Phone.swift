import AVFAudio
import CallKit
import Observation
import UIKit

@MainActor @Observable
final class Phone: NSObject, @preconcurrency CXProviderDelegate {
    private let vault = Vault()
    private let archive = CallArchive(directory: .applicationSupportDirectory.appending(path: "History"))
    private(set) var records: [CallRecord] = []
    private var historyLoaded = false
    private var initiated = Date()

    func replaceHistory(_ updated: [CallRecord]) {
        guard historyLoaded else { return }
        do {
            try archive.save(updated)
            records = updated
        } catch { self.error = "No se pudo guardar el historial." }
    }

    private let provider: CXProvider
    private let controller = CXCallController()
    private let engine = Engine()
    private var id: UUID?
    private var started = false
    private var timeout: Task<Void, Never>?
    private(set) var loading = true
    private var reading = false
    private(set) var ready = false
    private(set) var saving = false
    private(set) var lines = Lines()
    var results: [UUID: RegistrationResult] = [:]
    private var registering = false
    var error: String?
    var number = ""
    var active: Bool { id != nil }
    private(set) var connected: Date?
    private(set) var status = ""
    private(set) var muted = false
    private(set) var speaker = false

    override init() {
        let config = CXProviderConfiguration()
        config.maximumCallGroups = 1
        config.maximumCallsPerCallGroup = 1
        config.supportedHandleTypes = [.phoneNumber]
        config.includesCallsInRecents = false
        provider = CXProvider(configuration: config)
        super.init()
        provider.setDelegate(self, queue: .main)
        push.updated = { [weak self] in self?.announce() }
        push.incoming = { [weak self] in self?.pushed($0) }
        push.start()
    }

    private let push = PushRegistry()
    private var announced: (account: Account, token: String)?
    private var announcing: Task<Void, Never>?
    private var retiring: Task<Void, Never>?
    /// The home server knows how to wake this iPhone.
    var wakes: Bool { announced != nil && announced?.account == lines.current }
    /// A pushed call whose SIP INVITE has not arrived yet.
    private var awaiting = false
    private var awaitingLimit: Task<Void, Never>?
    private var pendingAnswer: CXAnswerCallAction?
    private var wakeTask = UIBackgroundTaskIdentifier.invalid

    private func announce() {
        guard ready, receiving, let line = lines.current, line.kind == .server, line.valid,
              let token = push.token, announced?.account != line || announced?.token != token else { return }
        announcing?.cancel()
        announcing = Task { [weak self, retiring] in
            await retiring?.value
            guard await PushAnnouncement.send(token, to: line), !Task.isCancelled,
                  let self, self.receiving, self.lines.current == line else { return }
            print("[Linea] Push token announced")
            self.announced = (line, token)
        }
    }

    /// Stops the pushes of an account that is no longer in use.
    private func retire(_ line: Account?) {
        guard let line, line.kind == .server else { return }
        announcing?.cancel()
        announced = nil
        retiring = Task { _ = await PushAnnouncement.send(nil, to: line) }
    }

    /// Rings at once, as iOS requires, and registers to receive the actual call.
    private func pushed(_ uuid: UUID) {
        guard !active else {
            provider.reportNewIncomingCall(with: uuid, update: CXCallUpdate()) { [weak self] _ in
                Task { @MainActor in self?.provider.reportCall(with: uuid, endedAt: Date(), reason: .unanswered) }
            }
            return
        }
        stopListener()
        probe.cancel()
        awaiting = true
        wakeTask = UIApplication.shared.beginBackgroundTask { [weak self] in
            MainActor.assumeIsolated { self?.endWakeTask() }
        }
        report(nil, uuid: uuid)
        status = "Conectando con casa…"
        limitWait(.seconds(15), "No se pudo conectar con el servidor de casa. Comprueba la red o la VPN.")
        Task { [weak self] in
            guard let self else { return }
            var line = self.lines.current
            if !self.ready { line = await self.vault.lockedServer() }
            guard self.id == uuid else { return }
            guard let line, line.kind == .server, self.receiving else { self.finish(); return }
            if !self.historyLoaded, let saved = try? self.archive.read() {
                self.records = saved
                self.historyLoaded = true
            }
            self.listen(line)
        }
    }

    private func limitWait(_ duration: Duration, _ reason: String?) {
        awaitingLimit?.cancel()
        awaitingLimit = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, let self, self.awaiting else { return }
            self.finish(reason)
        }
    }

    private func endWakeTask() {
        guard wakeTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(wakeTask)
        wakeTask = .invalid
    }

    let probe = RegistrationProbe()
    private var foreground = ForegroundCheck()
    private var visible = false

    func activate() {
        visible = true
        // A push can launch the app while the iPhone, and so the keychain, is locked.
        if !ready { Task { await load() } }
        if ready && foreground.activate() { refresh() }
    }

    func background() {
        visible = false
        foreground.enteredBackground()
        if !active {
            suspendListener?.cancel()
            suspendListener = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, let self, !self.visible, !self.active else { return }
                self.stopListener()
            }
        }
        probe.cancel()
    }

    private var listener: Session?
    private var waitingToDial: UUID?
    private var retryListener: Task<Void, Never>?
    private var suspendListener: Task<Void, Never>?
    private(set) var listeningAccount: UUID?
    private(set) var caller: String?
    var receiving = UserDefaults.standard.object(forKey: "receiveCalls") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(receiving, forKey: "receiveCalls")
            if !receiving { retire(lines.current) }
            refresh()
        }
    }

    private func stopListener() {
        retryListener?.cancel()
        retryListener = nil
        suspendListener?.cancel()
        suspendListener = nil
        if let line = listener?.line, case .online = results[line.id]?.outcome {
            results[line.id] = nil
        }
        listener?.close()
        listener = nil
        listeningAccount = nil
    }

    func refresh() {
        guard !active else { return }
        stopListener()
        probe.cancel()
        guard visible, let line = lines.current, line.valid else { return }
        guard receiving else {
            probe.start(line) { [weak self] result in self?.results[line.id] = result }
            return
        }
        listen(line)
    }

    private func listen(_ line: Account) {
        listeningAccount = line.id
        do {
            listener = try Session(line, "", listening: true) { [weak self] event in
                guard let self, self.listener?.line == line else { return }
                switch event {
                case .listening(let until):
                    self.listeningAccount = nil
                    self.results[line.id] = RegistrationResult(outcome: .online(until))
                    if let uuid = self.waitingToDial, self.id == uuid {
                        self.beginDial(line, uuid: uuid)
                    }
                    // Registered but no INVITE: the caller hung up in the meantime.
                    if self.awaiting { self.limitWait(.seconds(5), nil) }
                    self.announce()
                case .incoming(let number):
                    self.reportIncoming(number)
                case .ended(let reason):
                    if self.caller != nil { self.finish(reason) }
                    else if self.active {
                        self.stopListener()
                        self.finish(reason ?? "Registro interrumpido.")
                    }
                    else { self.registrationFailed(line, reason ?? "Registro interrumpido.") }
                default: break
                }
            }
            listener?.run()
        } catch { registrationFailed(line, "No se pudo abrir la conexión SIP.") }
    }

    private func registrationFailed(_ line: Account, _ reason: String) {
        stopListener()
        results[line.id] = RegistrationResult(outcome: .failed(reason))
        guard visible, !reason.contains("401"), !reason.contains("407"), !reason.contains("403") else { return }
        retryListener = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            if !Task.isCancelled { self?.refresh() }
        }
    }

    private func reportIncoming(_ number: String) {
        if awaiting {
            awaiting = false
            awaitingLimit?.cancel()
            caller = number
            status = "Llamada entrante"
            if let id { provider.reportCall(with: id, updated: Self.callUpdate(number)) }
            if let action = pendingAnswer {
                pendingAnswer = nil
                self.provider(provider, perform: action)
            }
            return
        }
        guard !active, !saving else {
            stopListener()
            if !active { refresh() }
            return
        }
        suspendListener?.cancel()
        report(number, uuid: UUID())
    }

    /// nil: a pushed call whose number is not known yet. It gets no localizedCallerName because
    /// CallKit keeps that override and would hide the number and contact of later updates.
    static func callUpdate(_ number: String?) -> CXCallUpdate {
        let update = CXCallUpdate()
        guard let number else {
            update.remoteHandle = CXHandle(type: .generic, value: "Llamada entrante")
            return limited(update)
        }
        if Account.dialable(number) { update.remoteHandle = CXHandle(type: .phoneNumber, value: number) }
        else { update.localizedCallerName = "Desconocido" }
        return limited(update)
    }

    private static func limited(_ update: CXCallUpdate) -> CXCallUpdate {
        update.supportsHolding = false
        update.supportsDTMF = false
        update.supportsGrouping = false
        update.supportsUngrouping = false
        return update
    }

    private func report(_ number: String?, uuid: UUID) {
        initiated = Date()
        id = uuid
        caller = number ?? "Desconocido"
        started = true
        status = "Llamada entrante"
        provider.reportNewIncomingCall(with: uuid, update: Self.callUpdate(number)) { [weak self] failure in
            let rejected = failure != nil
            Task { @MainActor in
                guard let self else { return }
                if self.id != uuid {
                    if !rejected { self.provider.reportCall(with: uuid, endedAt: Date(), reason: .remoteEnded) }
                } else if rejected {
                    self.finish(report: false)
                }
            }
        }
    }

    func answer() {
        guard let id, caller != nil, connected == nil else { return }
        request(CXAnswerCallAction(call: id))
    }

    func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        guard let id, id == action.callUUID, caller != nil, connected == nil else { action.fail(); return }
        // Answered before the call arrived over SIP: complete it as soon as it does.
        if awaiting { pendingAnswer = action; return }
        Task {
            let allowed = await AVAudioApplication.requestRecordPermission()
            guard self.id == id, let listener else { action.fail(); return }
            guard allowed else {
                action.fail()
                finish("Permite el acceso al micrófono en Ajustes.")
                return
            }
            do {
                try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP])
                try listener.answer()
                guard self.id == id else { action.fail(); return }
                connected = Date()
                action.fulfill()
            } catch {
                action.fail()
                finish("No se pudo contestar la llamada.")
            }
        }
    }

    func load() async {
        guard !ready, !reading else { return }
        reading = true
        loading = true
        defer { reading = false; loading = false }
        do {
            lines = try await vault.read()
            do {
                records = try archive.read()
                historyLoaded = true
            } catch { self.error = "No se pudo abrir el historial." }
            ready = true
            if visible { activate() }
            announce()
        } catch { if visible { self.error = "No se pudo leer el llavero. Desbloquea el iPhone y vuelve a intentarlo." } }
    }

    func store(_ updated: Lines) async -> Bool {
        guard ready, !saving, !active else { return false }
        saving = true
        defer { saving = false }
        do {
            try await vault.write(updated)
            results = results.filter { id, _ in
                guard let original = lines.accounts.first(where: { $0.id == id }) else { return false }
                return updated.accounts.contains(original)
            }
            let changed = lines.current != updated.current
            if changed { retire(lines.current) }
            lines = updated
            if changed { refresh() }
            return true
        } catch { return false }
    }

    func select(_ account: Account) {
        var next = lines
        next.selected = account.id
        update(next)
    }

    func remove(_ account: Account) {
        var next = lines
        next.remove(account.id)
        update(next)
    }

    private func update(_ next: Lines) {
        Task {
            if !(await store(next)) { error = "No se pudo actualizar el llavero." }
        }
    }

    func call() {
        guard !active, !saving, lines.current?.valid == true, Account.dialable(number) else { return }
        probe.cancel()
        retryListener?.cancel()
        listener?.preparingOutgoing = true
        let uuid = UUID()
        initiated = Date()
        id = uuid
        status = "Preparando llamada…"
        Task {
            let allowed = await AVAudioApplication.requestRecordPermission()
            guard id == uuid else { return }
            guard allowed else { finish("Permite el acceso al micrófono en Ajustes."); return }
            request(CXStartCallAction(call: uuid, handle: CXHandle(type: .phoneNumber, value: number)))
        }
    }

    private func request(_ action: CXCallAction) {
        let uuid = action.callUUID
        let operation = String(describing: type(of: action))
        print("[Linea] CallKit request \(operation)")
        controller.request(CXTransaction(action: action)) { [weak self] failure in
            guard let failure else {
                print("[Linea] CallKit accepted \(operation)")
                return
            }
            let code = (failure as NSError).code
            print("[Linea] CallKit rejected \(operation) \((failure as NSError).domain) \(code)")
            Task { @MainActor in
                guard let self, self.id == uuid else { return }
                self.finish("iOS no pudo gestionar la llamada (CallKit \(code)).")
            }
        }
    }

    func end() {
        guard let id else { return }
        if started { request(CXEndCallAction(call: id)) } else { finish() }
    }

    func toggleMute() {
        if let id { request(CXSetMutedCallAction(call: id, muted: !muted)) }
    }

    func toggleSpeaker() {
        do {
            try AVAudioSession.sharedInstance().overrideOutputAudioPort(speaker ? .none : .speaker)
            speaker.toggle()
            print("[Linea] Speaker requested=\(speaker)")
        } catch { self.error = "No se pudo cambiar la salida de audio." }
    }

    func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        guard let id, id == action.callUUID, let line = lines.current else { action.fail(); return }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP])
        } catch {
            action.fail()
            finish("No se pudo configurar el audio.")
            return
        }
        started = true
        registering = true
        status = "Registrando cuenta…"
        provider.reportOutgoingCall(with: id, startedConnectingAt: Date())
        action.fulfill()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(90))
            guard !Task.isCancelled, self?.id == id else { return }
            self?.finish("Tiempo de espera agotado.")
        }
        if let listener, !listener.readyToDial {
            waitingToDial = id
        } else {
            beginDial(line, uuid: id)
        }
    }

    private func beginDial(_ line: Account, uuid id: UUID) {
        waitingToDial = nil
        engine.start(line, number: number, using: listener) { [weak self] event in
            guard let self, self.id == id else { return }
            switch event {
            case .registered, .incoming, .listening: break
            case .dialing:
                self.registering = false
                if self.listener == nil { self.results[line.id] = RegistrationResult(outcome: .registered) }
                self.status = "Llamando…"
            case .ringing: self.status = "Sonando…"
            case .connected:
                self.timeout?.cancel()
                self.connected = Date()
                self.provider.reportOutgoingCall(with: id, connectedAt: self.connected)
            case .ended(let reason):
                if self.registering, let reason {
                    self.results[line.id] = RegistrationResult(outcome: .failed(reason))
                }
                self.finish(reason)
            }
        }
    }

    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        guard id == action.callUUID else { action.fail(); return }
        finish(report: false, declined: caller != nil && connected == nil)
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        guard id == action.callUUID else { action.fail(); return }
        muted = action.isMuted
        print("[Linea] Microphone muted=\(muted)")
        if let listener, caller != nil { listener.voice.muted = muted } else { engine.mute(muted) }
        action.fulfill()
    }

    func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        print("[Linea] CallKit audio activated")
        if let listener, caller != nil {
            listener.activated = true
            listener.syncAudio()
        } else if active { engine.audio(true) }
    }

    func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        print("[Linea] CallKit audio deactivated")
        if let listener, caller != nil {
            listener.activated = false
            listener.syncAudio()
        } else { engine.audio(false) }
    }

    func providerDidReset(_ provider: CXProvider) { finish(report: false) }

    private func finish(_ message: String? = nil, report: Bool = true, declined: Bool = false) {
        guard let id else { return }
        awaiting = false
        awaitingLimit?.cancel()
        pendingAnswer?.fail()
        pendingAnswer = nil
        defer { endWakeTask() }
        if let line = lines.current ?? listener?.line {
            let item = CallRecord(id: id, account: line, number: caller ?? number, date: initiated,
                                  connected: connected, incoming: caller != nil, declined: declined,
                                  failed: message != nil)
            replaceHistory([item] + records)
        }
        self.id = nil
        listener?.preparingOutgoing = false
        waitingToDial = nil
        timeout?.cancel()
        if started {
            if caller != nil { stopListener() } else { engine.stop() }
            if report { provider.reportCall(with: id, endedAt: Date(), reason: message == nil ? .remoteEnded : .failed) }
        }
        caller = nil
        registering = false
        started = false
        connected = nil
        speaker = false
        muted = false
        if let message { error = message }
        if !visible { stopListener() }
        else if listener == nil { refresh() }
    }
}
