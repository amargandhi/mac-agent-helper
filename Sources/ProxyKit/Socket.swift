import Darwin
import Foundation

// Each object owns its descriptor until the last user releases it. Stop only
// shuts down sockets, so a concurrent worker can never close a reused fd.
final class Socket: @unchecked Sendable {
    let fd: Int32
    /// The program at the other end, once it was looked for. Only the thread that serves this connection asks.
    var asker: pid_t?

    init(_ fd: Int32) throws {
        guard fd >= 0 else { throw ProxyError.unavailable }
        self.fd = fd
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, 4)
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var timeout = timeval(tv_sec: 8, tv_usec: 0)
        for opt in [SO_RCVTIMEO, SO_SNDTIMEO] {
            setsockopt(fd, SOL_SOCKET, opt, &timeout, socklen_t(MemoryLayout<timeval>.size))
        }
    }

    deinit { close(fd) }
    func interrupt() { shutdown(fd, SHUT_RDWR) }

    static func listener(_ port: UInt16) throws -> (Socket, UInt16) {
        let socket = try Socket(Darwin.socket(AF_INET, SOCK_STREAM, 0))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(address.sin_len)
        var yes: Int32 = 1
        setsockopt(socket.fd, SOL_SOCKET, SO_REUSEADDR, &yes, 4)
        try withUnsafeMutablePointer(to: &address) { ptr in
            try ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { addr in
                guard bind(socket.fd, addr, length) == 0, listen(socket.fd, 64) == 0,
                      getsockname(socket.fd, addr, &length) == 0 else { throw ProxyError.unavailable }
            }
        }
        return (socket, UInt16(bigEndian: address.sin_port))
    }

    static func dial(_ target: Destination) throws -> Socket {
        var hints = addrinfo(), head: UnsafeMutablePointer<addrinfo>?
        hints.ai_socktype = SOCK_STREAM
        hints.ai_family = AF_UNSPEC
        guard getaddrinfo(target.host, String(target.port), &hints, &head) == 0, let first = head else {
            throw ProxyError.unavailable
        }
        defer { freeaddrinfo(first) }
        var node = head
        while let address = node?.pointee {
            node = address.ai_next
            let s = try Socket(Darwin.socket(address.ai_family, SOCK_STREAM, 0))
            guard fcntl(s.fd, F_SETFL, O_NONBLOCK) == 0 else { continue }
            if connect(s.fd, address.ai_addr, address.ai_addrlen) != 0 {
                guard errno == EINPROGRESS else { continue }
                var event = pollfd(fd: s.fd, events: Int16(POLLOUT), revents: 0)
                var error: Int32 = 0, size: socklen_t = 4
                guard poll(&event, 1, 4500) > 0,
                      getsockopt(s.fd, SOL_SOCKET, SO_ERROR, &error, &size) == 0, error == 0 else { continue }
            }
            guard fcntl(s.fd, F_SETFL, 0) == 0 else { continue }
            return s
        }
        throw ProxyError.unavailable
    }

    func send(_ text: String) throws { try send(Array(text.utf8)) }
    func send(_ bytes: [UInt8]) throws {
        try bytes.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let count = Darwin.send(fd, raw.baseAddress! + offset, raw.count - offset, 0)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw ProxyError.unavailable }
                offset += count
            }
        }
    }

    func read(_ amount: Int) throws -> [UInt8] {
        var result = [UInt8](repeating: 0, count: amount)
        try result.withUnsafeMutableBytes { raw in
            var offset = 0
            while offset < amount {
                let count = recv(fd, raw.baseAddress! + offset, amount - offset, 0)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw ProxyError.unavailable }
                offset += count
            }
        }
        return result
    }

    // Peek to leave any pipelined TLS bytes or request body on the socket.
    func header(prefix: [UInt8] = []) throws -> String {
        var bytes = prefix
        var buffer = [UInt8](repeating: 0, count: 4096)
        while bytes.count < 65536 {
            let n = recv(fd, &buffer, buffer.count, MSG_PEEK)
            guard n > 0 else { throw ProxyError.unavailable }
            for i in 0..<n {
                bytes.append(buffer[i])
                if buffer[i] == 10 && bytes.suffix(4).elementsEqual([13,10,13,10]) {
                    _ = try read(i + 1)
                    guard let text = String(bytes: bytes.dropLast(4), encoding: .utf8) else { throw ProxyError.malformed }
                    return text
                }
            }
            _ = try read(n)
        }
        throw ProxyError.malformed
    }
}
