import AVFAudio
import Foundation
import Testing
@testable import Linea

private func packet(_ sequence: Int, source: UInt8 = 1) throws -> RTPFrame {
    let number = UInt16(truncatingIfNeeded: sequence)
    return try #require(RTPFrame(Data([128, 8, UInt8(number >> 8), UInt8(number & 255), 0, 0, 0, 0, 0, 0, 0, source, 0xd5])))
}

private func sequence(_ output: JitterBuffer.Output) -> Int? {
    if case .frame(let frame, _) = output { Int(frame.sequence) } else { nil }
}

private func isLost(_ output: JitterBuffer.Output) -> Bool {
    if case .lost = output { true } else { false }
}

@Test func jitterOrdersAndWraps() throws {
    var buffer = JitterBuffer()
    for number in [65534, 0, 65535, 1] { buffer.push(try packet(number)) }
    #expect((0..<4).map { _ in sequence(buffer.pull(starving: false)) } == [65534, 65535, 0, 1])
}

@Test func jitterConcealsLoss() throws {
    var buffer = JitterBuffer()
    for number in [10, 11, 13, 14] { buffer.push(try packet(number)) }
    #expect(sequence(buffer.pull(starving: false)) == 10)
    #expect(sequence(buffer.pull(starving: false)) == 11)
    #expect(isLost(buffer.pull(starving: false)))
    #expect(sequence(buffer.pull(starving: false)) == 13)
    #expect(buffer.target == JitterBuffer.range.lowerBound)
}

@Test func jitterGrowsWithDelayOnly() throws {
    for delayed in [true, false] {
        var buffer = JitterBuffer()
        for number in 0..<2 { buffer.push(try packet(number)) }
        for _ in 0..<2 { _ = buffer.pull(starving: false) }
        for _ in 0..<5 { #expect(isLost(buffer.pull(starving: true))) }
        #expect(!isLost(buffer.pull(starving: true)))
        let resumed = delayed ? 2 : 60
        for number in resumed..<(resumed + 10) { buffer.push(try packet(number)) }
        #expect(sequence(buffer.pull(starving: true)) == resumed)
        #expect(buffer.target == (delayed ? 7 : 2))
    }
}

// A burst after a long stall must not leave a permanent delay.
@Test func jitterCatchesUp() throws {
    var buffer = JitterBuffer()
    for number in 0..<80 { buffer.push(try packet(number)) }
    var last = 0
    for number in 80..<400 {
        buffer.push(try packet(number))
        last = sequence(buffer.pull(starving: false)) ?? last
    }
    #expect(399 - last <= 5)
    buffer.push(try packet(7, source: 2))
    buffer.push(try packet(8, source: 2))
    #expect(sequence(buffer.pull(starving: false)) == 7)
}

@Test func concealmentContinuesVoice() {
    var concealer = Concealer()
    let tone = (0..<960).map { 0.5 * sin(2 * Float.pi * 100 * Float($0) / 8000) }
    _ = concealer.hear(Array(tone[0..<480]))
    let filled = concealer.conceal(160)
    let expected = (0..<160).map { tone[480 + $0] * (1 - Float($0) / 480) }
    #expect(zip(filled, expected).allSatisfy { abs($0 - $1) < 0.05 })
    #expect(concealer.conceal(640).suffix(160).allSatisfy { $0 == 0 })
}

@Test func opusRoundTrip() throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1))
    let codec = try #require(Opus(format))
    var output: [Float] = []
    for frame in 0..<50 {
        let samples = (0..<160).map { 0.3 * sin(2 * Float.pi * 440 * Float(frame * 160 + $0) / 8000) }
        let data = try #require(codec.encode(samples))
        #expect(data.count <= 80)
        output += try #require(codec.decode(data))
    }
    let level = (output.suffix(4000).reduce(0) { $0 + $1 * $1 } / 4000).squareRoot()
    #expect(abs(level - 0.212) < 0.03)
    #expect(codec.decode(Data()) == nil)
}

@Test func opusOnlyWithServer() throws {
    let offer = "c=IN IP4 127.0.0.1\r\nm=audio 9000 RTP/AVP 107 8 0\r\na=rtpmap:107 opus/48000/2\r\n"
    let server = try #require(Media(offer, opus: true))
    #expect(server.opus && server.payload == 107)
    let carrier = try #require(Media(offer))
    #expect(!carrier.opus && carrier.payload == 8)
    let plain = try #require(Media("c=IN IP4 127.0.0.1\r\nm=audio 9000 RTP/AVP 8\r\n", opus: true))
    #expect(!plain.opus && plain.payload == 8)
}

@Test func playerReserveFollowsHardware() {
    #expect(Voice.reserve(0.005) == 4)
    #expect(Voice.reserve(0.023) == 4)
    #expect(Voice.reserve(0.064) == 8)
    #expect(Voice.reserve(0.2) == 10)
}
