import AVFAudio

// Narrowband Opus through the system codec, one 20 ms packet at a time. The landline
// carries 8 kHz audio, so a wider band would only spend mobile data.
final class Opus {
    static let payload: UInt8 = 107
    static let clock: UInt32 = 960
    static let attributes = ["a=rtpmap:107 opus/48000/2",
                             "a=fmtp:107 maxplaybackrate=8000;sprop-maxcapturerate=8000;maxaveragebitrate=16000;stereo=0"]

    private let voice: AVAudioFormat
    private let packed: AVAudioFormat
    private let encoder: AVAudioConverter
    private let decoder: AVAudioConverter

    init?(_ voice: AVAudioFormat) {
        var layout = AudioStreamBasicDescription(
            mSampleRate: 8000, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0,
            mFramesPerPacket: 160, mBytesPerFrame: 0, mChannelsPerFrame: 1, mBitsPerChannel: 0, mReserved: 0)
        guard let packed = AVAudioFormat(streamDescription: &layout),
              let encoder = AVAudioConverter(from: voice, to: packed),
              let decoder = AVAudioConverter(from: packed, to: voice) else { return nil }
        encoder.bitRate = 16000
        self.voice = voice
        self.packed = packed
        self.encoder = encoder
        self.decoder = decoder
    }

    func encode(_ samples: [Float]) -> Data? {
        guard let input = AVAudioPCMBuffer(pcmFormat: voice, frameCapacity: UInt32(samples.count)),
              let channel = input.floatChannelData?[0] else { return nil }
        input.frameLength = input.frameCapacity
        for (i, sample) in samples.enumerated() { channel[i] = sample }
        let output = AVAudioCompressedBuffer(format: packed, packetCapacity: 1,
                                             maximumPacketSize: encoder.maximumOutputPacketSize)
        guard convert(encoder, input, output), output.packetCount == 1 else { return nil }
        return Data(bytes: output.data, count: Int(output.byteLength))
    }

    func decode(_ packet: Data) -> [Float]? {
        guard !packet.isEmpty else { return nil }
        let input = AVAudioCompressedBuffer(format: packed, packetCapacity: 1, maximumPacketSize: packet.count)
        packet.copyBytes(to: input.data.assumingMemoryBound(to: UInt8.self), count: packet.count)
        input.byteLength = UInt32(packet.count)
        input.packetCount = 1
        input.packetDescriptions?[0] = AudioStreamPacketDescription(
            mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(packet.count))
        guard let output = AVAudioPCMBuffer(pcmFormat: voice, frameCapacity: 160),
              convert(decoder, input, output), output.frameLength > 0,
              let channel = output.floatChannelData?[0] else { return nil }
        return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
    }

    private func convert(_ converter: AVAudioConverter, _ input: AVAudioBuffer, _ output: AVAudioBuffer) -> Bool {
        nonisolated(unsafe) var pending: AVAudioBuffer? = input
        var failure: NSError?
        let status = converter.convert(to: output, error: &failure) { _, state in
            defer { pending = nil }
            state.pointee = pending == nil ? .noDataNow : .haveData
            return pending
        }
        return status != .error && failure == nil
    }
}
