import Foundation
import Darwin

struct Credentials: Sendable {
    let user: String
    let password: String
}

typealias Dial = @Sendable (Destination) throws -> Socket

struct Upstream: Sendable {
    let endpoint: Destination
    let http: Bool
    var credentials: Credentials? = nil
    var ready: @Sendable () -> Bool = { true }

    var authorization: String? {
        guard http, let credentials else { return nil }
        let basic = Data("\(credentials.user):\(credentials.password)".utf8).base64EncodedString()
        return "Proxy-Authorization: Basic \(basic)"
    }

    func connect(_ target: Destination, dial: Dial = { try Socket.dial($0) }) throws -> Socket {
        guard ready() else { throw ProxyError.unavailable }
        let socket = try dial(endpoint)
        if http {
            var request = "CONNECT \(target.authority) HTTP/1.1\r\nHost: \(target.authority)\r\n"
            if let authorization { request += authorization + "\r\n" }
            try socket.send(request + "\r\n")
            let status = try socket.header().components(separatedBy: "\r\n")[0].split(separator: " ")
            guard status.count >= 2, status[0].hasPrefix("HTTP/"), status[1] == "200" else {
                throw ProxyError.unavailable
            }
        } else {
            try negotiate(socket)
            var address = [UInt8](), v4 = in_addr(), v6 = in6_addr()
            if inet_pton(AF_INET, target.host, &v4) == 1 {
                address = [1] + withUnsafeBytes(of: v4) { Array($0) }
            } else if inet_pton(AF_INET6, target.host, &v6) == 1 {
                address = [4] + withUnsafeBytes(of: v6) { Array($0) }
            } else {
                address = [3, UInt8(target.host.utf8.count)] + target.host.utf8
            }
            try socket.send([5,1,0] + address + [UInt8(target.port >> 8), UInt8(target.port & 255)])
            guard try socket.read(3) == [5,0,0] else { throw ProxyError.unavailable }
            // SOCKS servers commonly return a bound port of zero.
            switch try socket.read(1)[0] {
            case 1: _ = try socket.read(6)
            case 4: _ = try socket.read(18)
            case 3: _ = try socket.read(Int(socket.read(1)[0]) + 2)
            default: throw ProxyError.malformed
            }
        }
        return socket
    }

    private func negotiate(_ socket: Socket) throws {
        if let credentials {
            let user = Array(credentials.user.utf8), password = Array(credentials.password.utf8)
            guard (1...255).contains(user.count), (1...255).contains(password.count) else { throw ProxyError.invalidFile }
            try socket.send([5,1,2])
            guard try socket.read(2) == [5,2] else { throw ProxyError.unavailable }
            try socket.send([1,UInt8(user.count)] + user + [UInt8(password.count)] + password)
            guard try socket.read(2) == [1,0] else { throw ProxyError.unavailable }
        } else {
            try socket.send([5,1,0])
            guard try socket.read(2) == [5,0] else { throw ProxyError.unavailable }
        }
    }
}
