import Foundation
import Darwin

struct RTPFrame {
    let payload: UInt8
    let sequence: UInt16
    let source: UInt32
    let samples: Data.SubSequence

    init?(_ packet: Data) {
        let start = packet.startIndex
        guard packet.count >= 12, packet[start] >> 6 == 2 else { return nil }
        let flags = packet[start]
        var offset = start + 12 + Int(flags & 15) * 4
        if flags & 0x10 != 0 {
            guard offset + 4 <= packet.endIndex else { return nil }
            let words = Int(packet[offset + 2]) * 256 + Int(packet[offset + 3])
            offset += 4 + words * 4
        }
        let padding = flags & 0x20 == 0 ? 0 : Int(packet[packet.endIndex - 1])
        guard offset < packet.endIndex - padding else { return nil }
        payload = packet[start + 1] & 127
        sequence = packet[(start + 2)..<(start + 4)].reduce(0) { $0 << 8 | UInt16($1) }
        source = packet[(start + 8)..<(start + 12)].reduce(0) { $0 << 8 | UInt32($1) }
        samples = packet[offset..<(packet.endIndex - padding)]
    }
}

// Receive only from the negotiated IP. The sender's source port can differ
// from the destination it advertises for our microphone stream.
@MainActor
final class RTPTransport {
    let socket: Channel
    private var destination = sockaddr_in()
    private(set) var alternatePort = false
    private(set) var otherSources = 0

    init() throws {
        var candidate = try Channel()
        for _ in 0..<12 where !candidate.port.isMultiple(of: 2) { candidate = try Channel() }
        socket = candidate
        guard fcntl(socket.descriptor, F_SETFL, O_NONBLOCK) == 0 else { throw Channel.Failure() }
    }

    func configure(_ media: Media) throws {
        destination.sin_family = sa_family_t(AF_INET)
        destination.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        destination.sin_port = media.port.bigEndian
        guard inet_pton(AF_INET, media.host, &destination.sin_addr) == 1,
              destination.sin_addr.s_addr != 0 else { throw Channel.Failure() }
    }

    func send(_ data: Data) throws {
        let sent = withUnsafePointer(to: destination) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                data.withUnsafeBytes {
                    sendto(socket.descriptor, $0.baseAddress, data.count, 0, address, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        guard sent == data.count else { throw Channel.Failure() }
    }

    func receive() throws -> Data? {
        var source = sockaddr_in()
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        var bytes = [UInt8](repeating: 0, count: 4096)
        let count = withUnsafeMutablePointer(to: &source) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                recvfrom(socket.descriptor, &bytes, 4096, 0, $0, &size)
            }
        }
        if count < 0 && errno == EAGAIN { return nil }
        guard count >= 0 else { throw Channel.Failure() }
        guard source.sin_addr.s_addr == destination.sin_addr.s_addr else {
            otherSources += 1
            return Data()
        }
        if source.sin_port != destination.sin_port { alternatePort = true }
        return Data(bytes.prefix(count))
    }
}
