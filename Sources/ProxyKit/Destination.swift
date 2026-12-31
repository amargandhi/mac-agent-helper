import Darwin
import Foundation
import HelperCore

enum ProxyError: Error {
    case malformed, unavailable, invalidFile, settings, turnedDown, full     // turnedDown: the server answered, and said no. full: this app, or all apps, have as many connections through the VPN as they may
    case notAllowed     // macOS refused to open a file for this process (EPERM, EACCES): a folder the person allowed for the app, not for the helper
}

struct Destination: Sendable, Equatable {
    let host: String
    let port: UInt16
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

    /// An address in its shortest usual form, without a prefix length.
    static func plain(_ value: String) -> String {
        let s = value.components(separatedBy: "/")[0]; var v6 = in6_addr(), b = [CChar](repeating: 0, count: 46)
        return inet_pton(AF_INET6, s, &v6) == 1 && inet_ntop(AF_INET6, &v6, &b, 46) != nil ? String(cString: b) : s
    }
    static func isIP(_ value: String) -> Bool {
        var v4 = in_addr(), v6 = in6_addr()
        return !value.utf8.contains(0) && (inet_pton(AF_INET, value, &v4) == 1 || inet_pton(AF_INET6, value, &v6) == 1)
    }
}

struct SplitRules: Sendable, Equatable {
    let domains: [String]
    static let none = SplitRules()
    private init() { domains = [] }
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
        if domains.isEmpty { return "function FindProxyForURL(url, host) { return \"DIRECT\"; }\n" }
        return """
        function FindProxyForURL(url, host) {
          var h = host.toLowerCase().replace(/\\.$/, '');
          if (\(tests)) return "PROXY 127.0.0.1:\(port)";
          return "DIRECT";
        }
        """
    }
}
