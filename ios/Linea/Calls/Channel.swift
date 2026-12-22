import Foundation
import Darwin

// Socket access stays on the signalling actor. DNS resolution runs off the UI thread.
@MainActor
final class Channel {
    let descriptor: Int32
    let tcp: Bool
    var buffer = Data()
    var local = sockaddr_in()
    var address: String { String(cString: inet_ntoa(local.sin_addr)) }
    var port: UInt16 { UInt16(bigEndian: local.sin_port) }
    struct Failure: Error {}

    init(tcp: Bool = false) throws {
        self.tcp = tcp
        descriptor = socket(AF_INET, tcp ? SOCK_STREAM : SOCK_DGRAM, 0)
        guard descriptor >= 0 else { throw Failure() }
        var yes: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &yes, 4)
        local.sin_family = sa_family_t(AF_INET)
        local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafePointer(to: local) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0 else { throw Failure() }
        refresh()
    }

    deinit { close(descriptor) }

    func refresh() {
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &local) { ptr in
            _ = ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(descriptor, $0, &size)
            }
        }
    }

    func connect(_ endpoint: String) async throws {
        let parts = endpoint.components(separatedBy: ":")
        let tcp = tcp
        let target = try await Task.detached {
            var hints = addrinfo()
            hints.ai_family = AF_INET
            hints.ai_socktype = tcp ? SOCK_STREAM : SOCK_DGRAM
            var list: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(parts[0], parts.count == 2 ? parts[1] : "5060", &hints, &list) == 0,
                  let list else { throw Failure() }
            defer { freeaddrinfo(list) }
            return list.pointee.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
        }.value
        try Task.checkCancellation()
        try link(target)
        if tcp {
            for _ in 0..<500 {
                try await Task.sleep(for: .milliseconds(20))
                var fd = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
                if poll(&fd, 1, 0) > 0 {
                    guard fd.revents == POLLOUT else { throw Failure() }
                    refresh()
                    return
                }
            }
            throw Failure()
        }
    }

    func link(_ target: sockaddr_in) throws {
        _ = fcntl(descriptor, F_SETFL, O_NONBLOCK)
        let result = withUnsafePointer(to: target) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0 || (tcp && errno == EINPROGRESS) else { throw Failure() }
        refresh()
    }

    func send(_ data: Data) throws {
        let sent = data.withUnsafeBytes { Darwin.send(descriptor, $0.baseAddress, data.count, 0) }
        guard sent == data.count else { throw Failure() }
    }

    func receive() throws -> Data? {
        var bytes = [UInt8](repeating: 0, count: 16384)
        let count = recv(descriptor, &bytes, bytes.count, 0)
        if count < 0 && errno == EAGAIN { return nil }
        guard count > 0 else { throw Failure() }
        return Data(bytes.prefix(count))
    }

    func messages() throws -> [Message] {
        var result: [Message] = []
        while let packet = try receive() {
            if !tcp {
                result.append(Message(String(decoding: packet, as: UTF8.self)))
            } else {
                buffer.append(packet)
                if buffer.count > 65536 { throw Failure() }
                while buffer.starts(with: [13,10]) { buffer.removeFirst(2) }
                while let boundary = buffer.range(of: Data("\r\n\r\n".utf8)) {
                    let head = Message(String(decoding: buffer[..<boundary.lowerBound], as: UTF8.self))
                    guard let length = Int(head.field("Content-Length")), (0...65536).contains(length) else { throw Failure() }
                    let end = boundary.upperBound + length
                    guard buffer.endIndex >= end else { break }
                    result.append(Message(String(decoding: buffer[..<end], as: UTF8.self)))
                    buffer.removeSubrange(..<end)
                }
            }
            if result.count >= 16 { break }
        }
        return result
    }
}
