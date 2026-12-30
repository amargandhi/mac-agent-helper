import Foundation

enum VPNKind: String, CaseIterable, Identifiable {
    case none, wireguard, socks5, http, ssh
    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: SettingsWords.choose
        case .wireguard: SettingsWords.wireguard
        case .socks5: SettingsWords.socks
        case .http: SettingsWords.http
        case .ssh: SettingsWords.anotherMac
        }
    }

    var takesAddress: Bool { self == .socks5 || self == .http }
}

enum VPNRules {
    /// Accepts host:port, [ipv6]:port. Returns why not, or nil when it is fine.
    static func problem(withAddress text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespaces)
        if text.contains("@") { return SettingsWords.noPassword }
        if text.contains("/") { return SettingsWords.serverOnly }
        guard let colon = text.lastIndex(of: ":"), colon != text.startIndex, let port = Int(text[text.index(after: colon)...]), (1...65535).contains(port) else {
            return SettingsWords.serverOnly
        }
        return nil
    }

    /// One plain domain from what was typed: "https://API.example.com/x" becomes "api.example.com".
    static func domain(from text: String) -> String? {
        var text = text.trimmingCharacters(in: .whitespaces).lowercased()
        if let scheme = text.range(of: "://") { text = String(text[scheme.upperBound...]) }
        text = String(text.prefix { $0 != "/" && $0 != ":" })
        while text.hasPrefix("*.") || text.hasPrefix(".") { text = String(text.drop { $0 == "*" || $0 == "." }) }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2, parts.allSatisfy({ part in !part.isEmpty && !part.hasPrefix("-") && !part.hasSuffix("-") && part.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" } }) else { return nil }
        return text
    }
}
