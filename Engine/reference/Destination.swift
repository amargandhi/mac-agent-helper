import Darwin
import Foundation
import HelperCore

enum ProxyError: Error {
    case malformed, unavailable, invalidFile, settings
}

struct Destination: Sendable, Equatable {
    let host: String
    let port: UInt16
    /// This Mac and the network it is on. A VPN cannot reach them, so they always connect directly.
    var isLocal: Bool {
        var v4 = in_addr(), v6 = in6_addr()
        if inet_pton(AF_INET, host, &v4) == 1 {
            let n = UInt32(bigEndian: v4.s_addr)
            return n >> 24 == 127 || n >> 24 == 10 || n >> 24 == 0 || n >> 20 == 0xAC1 || n >> 16 == 0xC0A8 || n >> 16 == 0xA9FE || n >> 22 == 0x191   // the last is 100.64/10, used by Tailscale
        }
        if inet_pton(AF_INET6, host, &v6) == 1 {
            let b = withUnsafeBytes(of: v6) { Array($0) }
            return b.dropLast().allSatisfy { $0 == 0 } || b[0] & 0xFE == 0xFC || b[0] == 0xFE && b[1] & 0xC0 == 0x80 || b[..<10].allSatisfy { $0 == 0 }
        }
        return !host.contains(".") || host.hasSuffix(".local") || host.hasSuffix(".localhost") || host.hasSuffix(".ts.net")
    }
    var isThisMac: Bool { host == "localhost" || host.hasSuffix(".localhost") || host == "::1" || host.hasPrefix("127.") || host == "0.0.0.0" }
    var authority: String { host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)" }

    init(_ host: String, _ port: UInt16) throws {
        let name = host.hasSuffix(".") ? String(host.dropLast()) : host
        guard port != 0, !name.isEmpty, name.utf8.count <= 253, !name.utf8.contains(0),
              Self.isIP(name) || name.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
                  (1...63).contains($0.count) && $0.first != "-" && $0.last != "-" &&
                  $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
              }) else { throw ProxyError.malformed }
        self.host = name.lowercased()
        self.port = port
    }

    init(authority: String, defaultPort: UInt16? = nil) throws {
        var name = authority
        var port = defaultPort
        if let i = name.lastIndex(of: ":"), !name.hasSuffix("]") {
            let digits = name[name.index(after: i)...]
            guard digits.allSatisfy({ $0.isNumber }), let n = UInt16(digits) else { throw ProxyError.malformed }
            port = n
            name = String(name[..<i])
        }
        if name.hasPrefix("["), name.hasSuffix("]") {
            name = String(name.dropFirst().dropLast())
            guard name.contains(":") else { throw ProxyError.malformed }
        } else if name.contains(":") { throw ProxyError.malformed }
        guard let port else { throw ProxyError.malformed }
        try self.init(name, port)
    }

    static func isIP(_ value: String) -> Bool {
        var v4 = in_addr(), v6 = in6_addr()
        return !value.utf8.contains(0) && (inet_pton(AF_INET, value, &v4) == 1 || inet_pton(AF_INET6, value, &v6) == 1)
    }
}

struct SplitRules: Sendable {
    let domains: [String]
    init(_ names: [String]) throws {
        guard !names.isEmpty else { throw ProxyError.malformed }
        domains = try names.map { try Destination($0.trimmingCharacters(in: .whitespaces), 1).host }
    }

    func matches(_ host: String) -> Bool {
        let name = (host.hasSuffix(".") ? String(host.dropLast()) : host).lowercased()
        return domains.contains { name == $0 || name.hasSuffix("." + $0) }
    }

    func pac(_ port: UInt16) -> String {
        let tests = domains.map { "h === '\($0)' || dnsDomainIs(h, '.\($0)')" }.joined(separator: " || ")
        return """
        function FindProxyForURL(url, host) {
          var h = host.toLowerCase().replace(/\\.$/, '');
          if (\(tests)) return "PROXY 127.0.0.1:\(port)";
          return "DIRECT";
        }
        """
    }
}
