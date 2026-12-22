import AVFAudio
import Darwin

enum G711 {
    static func encode(_ sample: Int16, alaw: Bool) -> UInt8 {
        let positive = sample >= 0
        let value = positive ? Int(sample) : -Int(sample) - (alaw ? 1 : 0)
        let magnitude = min(32767, value + (alaw ? 0 : 132))
        let exponent = max(0, Int.bitWidth - magnitude.leadingZeroBitCount - 8)
        let shift = alaw && exponent == 0 ? 4 : exponent + 3
        let raw = UInt8((exponent << 4) | ((magnitude >> shift) & 15))
        return raw ^ (alaw ? (positive ? 0xd5 : 0x55) : (positive ? 0xff : 0x7f))
    }

    static func decode(_ byte: UInt8, alaw: Bool) -> Int16 {
        let raw = Int(byte ^ (alaw ? 0x55 : 0xff))
        let exponent = (raw >> 4) & 7
        let mantissa = raw & 15
        let value: Int
        if alaw {
            value = ((mantissa << 4) + (exponent == 0 ? 8 : 264)) << max(0, exponent - 1)
        } else {
            value = (((mantissa << 3) + 132) << exponent) - 132
        }
        return Int16((raw & 128 != 0) == alaw ? value : -value)
    }
}

struct Media {
    let host: String
    let port: UInt16
    let payload: UInt8
    let opus: Bool

    // Opus is only negotiated with the Línea server, never with a carrier.
    init?(_ body: String, opus allowed: Bool = false) {
        let rows = body.split(whereSeparator: \.isNewline)
        let global = rows.prefix { !$0.hasPrefix("m=") }
        guard let index = rows.firstIndex(where: { $0.hasPrefix("m=audio ") }) else { return nil }
        let audio = rows[index]
        let section = rows.dropFirst(index + 1).prefix { !$0.hasPrefix("m=") }
        let local = section.first { $0.hasPrefix("c=IN IP4 ") }
        guard let address = local ?? global.first(where: { $0.hasPrefix("c=IN IP4 ") }) else { return nil }
        let fields = audio.split(separator: " ")
        guard fields.count >= 4, fields[2] == "RTP/AVP",
              let port = UInt16(fields[1]), port > 0 else { return nil }
        let formats = fields.dropFirst(3).compactMap { UInt8($0) }
        let dynamic = allowed ? formats.first { format in
            section.contains { $0.lowercased().hasPrefix("a=rtpmap:\(format) opus/48000") }
        } : nil
        guard let payload = dynamic ?? [8, 0].first(where: formats.contains) else { return nil }
        self.port = port
        self.payload = payload
        opus = dynamic != nil
        host = address.dropFirst(9).trimmingCharacters(in: .whitespaces)
    }
}

@MainActor
final class Voice {
    private let transport: RTPTransport
    var socket: Channel { transport.socket }
    private var sent = 0
    private var received = 0
    private var played = 0
    private var dropped = 0
    private var errors = 0
    private var nextReport = Date.distantFuture

    private func report() {
        print("[Linea] RTP pt=\(payload) tx=\(sent) rx=\(received) played=\(played) dropped=\(dropped) lost=\(jitter.lost) late=\(jitter.late) skipped=\(jitter.skipped) wait=\(jitter.target) reserve=\(reserve) dry=\(dry) errors=\(errors) alternatePort=\(transport.alternatePort) otherSources=\(transport.otherSources) running=\(engine?.isRunning == true) playing=\(player?.isPlaying == true)")
    }
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var generation = 0
    let format: AVAudioFormat
    var muted = false
    var payload: UInt8 = 8
    private var sequence = UInt16.random(in: .min ... .max)
    private var timestamp = UInt32.random(in: .min ... .max)
    private let source = UInt32.random(in: .min ... .max)
    private var samples: [Float] = []
    private var opus: Opus?
    private var jitter = JitterBuffer()
    private var concealer = Concealer()
    private var queued = 0
    private var reserve = 4
    private var dry = 0
    private var installed = false
    private var listening: Task<Void, Never>?

    init() throws {
        transport = try RTPTransport()
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1) else { throw Channel.Failure() }
        self.format = format
    }

    func start(_ media: Media, onFailure: @escaping @MainActor () -> Void) throws {
        guard listening == nil else { return }
        try transport.configure(media)
        nextReport = Date().addingTimeInterval(2)
        payload = media.payload
        if media.opus {
            opus = Opus(format)
            guard opus != nil else { throw Channel.Failure() }
        }
        listening = Task { [weak self] in
            // Let CallKit finish switching from the ringtone to the call route.
            try? await Task.sleep(for: .milliseconds(120))
            var recovery = AudioRecovery()
            while !Task.isCancelled {
                guard let self else { return }
                if engine?.isRunning != true || player?.isPlaying != true {
                    if engine != nil {
                        print("[Linea] Audio stopped during active call")
                        resetGraph()
                    }
                    guard let delay = recovery.nextDelay() else {
                        onFailure()
                        return
                    }
                    if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
                    guard !Task.isCancelled else { return }
                    do {
                        try buildGraph()
                        print("[Linea] Audio start running=\(engine?.isRunning == true) playing=\(player?.isPlaying == true)")
                    } catch {
                        print("[Linea] Audio setup error code=\((error as NSError).code)")
                        resetGraph()
                        continue
                    }
                }
                if engine?.isRunning == true {
                    recovery.running()
                    drain()
                }
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
    }

    private func buildGraph() throws {
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        self.engine = engine
        self.player = player
        let input = engine.inputNode
        try input.setVoiceProcessingEnabled(true)
        let hardware = input.outputFormat(forBus: 0)
        guard hardware.sampleRate > 0, hardware.channelCount > 0 else { throw Channel.Failure() }
        engine.attach(player)
        try engine.connectNode(player, to: engine.mainMixerNode, format: format)
        try input.installAudioTap(onBus: 0, bufferSize: 960, format: hardware, tapProvider: capture(generation))
        installed = true
        engine.prepare()
        try engine.start()
        reserve = Self.reserve(AVAudioSession.sharedInstance().ioBufferDuration)
        try player.playAudio()
    }

    // Frames to keep scheduled: two hardware buffers plus margin for this 10 ms loop.
    nonisolated static func reserve(_ hardware: TimeInterval) -> Int {
        min(10, max(4, Int((hardware * 2 / 0.02).rounded(.up)) + 1))
    }

    private func resetGraph() {
        generation &+= 1
        if installed { engine?.inputNode.removeTap(onBus: 0) }
        installed = false
        if player?.engine != nil { player?.stop() }
        engine?.stop()
        player = nil
        engine = nil
        samples.removeAll()
        queued = 0
        count = 0
        phase = 0
        sum = 0
    }

    nonisolated private func capture(_ token: Int) -> @Sendable (AVReadOnlyAudioPCMBuffer, AVAudioTime) -> Void {
        { [weak self] buffer, _ in
            guard case .float(let channel) = buffer.channelData(0) else { return }
            let floats = channel.withUnsafeBufferPointer { Array($0) }
            let rate = buffer.format.sampleRate
            Task { @MainActor in
                guard self?.generation == token else { return }
                self?.transmit(floats, rate: rate)
            }
        }
    }

    private var phase = 0.0
    private var sum: Float = 0
    private var count = 0

    private func transmit(_ floats: [Float], rate: Double) {
        guard installed else { return }
        for sample in floats {
            phase += 8000
            sum += sample
            count += 1
            if phase >= rate {
                let value = muted ? 0 : min(1, max(-1, sum / Float(count)))
                samples.append(value)
                sum = 0
                count = 0
                phase -= rate
            }
        }
        while samples.count >= 160 {
            var packet = Data([0x80, payload])
            for value in [UInt32(sequence), timestamp, source].enumerated() {
                packet.append(contentsOf: withUnsafeBytes(of: value.element.bigEndian) { $0.suffix(value.offset == 0 ? 2 : 4) })
            }
            let frame = Array(samples.prefix(160))
            samples.removeFirst(160)
            if let opus {
                guard let data = opus.encode(frame) else { errors += 1; continue }
                packet.append(data)
            } else {
                packet.append(contentsOf: frame.map { G711.encode(Int16($0 * 32767), alaw: payload == 8) })
            }
            do {
                try transport.send(packet)
                sent += 1
            } catch { errors += 1 }
            sequence &+= 1
            timestamp &+= opus == nil ? 160 : Opus.clock
        }
    }

    private func drain() {
        if Date() >= nextReport {
            report()
            nextReport = Date().addingTimeInterval(5)
        }
        for _ in 0..<100 {
            do {
                guard let data = try transport.receive() else { break }
                guard let frame = RTPFrame(data), [0, 8].contains(frame.payload)
                        || (opus != nil && frame.payload == payload) else {
                    dropped += 1
                    continue
                }
                received += 1
                if received == 1 { print("[Linea] RTP first incoming pt=\(frame.payload)") }
                jitter.push(frame)
            } catch { errors += 1; break }
        }
        // Only invent audio when the player is about to run dry.
        while queued < reserve {
            switch jitter.pull(starving: queued < reserve - 1) {
            case .frame(let frame, let spliced):
                if let samples = decode(frame) {
                    play(concealer.hear(samples, spliced: spliced))
                } else {
                    errors += 1
                    play(concealer.conceal(160))
                }
            case .lost: play(concealer.conceal(160))
            case .empty: return
            }
        }
    }

    private func decode(_ frame: RTPFrame) -> [Float]? {
        guard frame.payload == 8 || frame.payload == 0 else { return opus?.decode(Data(frame.samples)) }
        return frame.samples.map { Float(G711.decode($0, alaw: frame.payload == 8)) / 32768 }
    }

    private func play(_ samples: [Float]) {
        let token = generation
        guard let player, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(samples.count)),
              let channel = buffer.floatChannelData?[0] else { dropped += 1; return }
        buffer.frameLength = buffer.frameCapacity
        for (i, sample) in samples.enumerated() { channel[i] = sample }
        if queued == 0, played > 0 { dry += 1 }
        queued += 1
        // Consumed, not played back: the latter also waits for the speaker latency, so the
        // player would run out of audio while old buffers still count as queued.
        player.scheduleBuffer(buffer, completionCallbackType: .dataConsumed) { [weak self] _ in
            Task { @MainActor in
                guard self?.generation == token else { return }
                self?.queued -= 1
                self?.played += 1
            }
        }
    }

    func stop() {
        listening?.cancel()
        if listening != nil { report() }
        listening = nil
        resetGraph()
    }
}

struct AudioRecovery {
    private var attempts = 0
    private var stableSince: ContinuousClock.Instant?

    mutating func nextDelay() -> Int? {
        stableSince = nil
        let delays = [0, 250, 500, 1000, 1500]
        guard attempts < delays.count else { return nil }
        defer { attempts += 1 }
        return delays[attempts]
    }

    mutating func running(at now: ContinuousClock.Instant = .now) {
        guard let stableSince else { self.stableSince = now; return }
        if now - stableSince >= .seconds(5) { attempts = 0 }
    }
}
