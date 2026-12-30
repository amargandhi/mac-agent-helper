import Foundation
import HelperCore

/// What a card may hold. Everything in a card is outside text: it reaches authorized_keys, known_hosts and ssh, so it is checked strictly first.
enum LinkCheck {
    /// The hardware ID in Apple's form: upper case, with hyphens.
    static func isUUID(_ s: String) -> Bool { UUID(uuidString: s)?.uuidString == s }
    /// A plain host name or IPv4 address. No patterns, no spaces, no commas, nothing ssh reads as an option.
    static func isHost(_ s: String) -> Bool {
        guard (1...253).contains(s.utf8.count), let f = s.utf8.first, f != UInt8(ascii: "-"), f != UInt8(ascii: ".") else { return false }
        return s.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 46 || $0 == 95 }
    }
    /// A login name for `<user>@<address>`.
    static func isUser(_ s: String) -> Bool {
        guard (1...64).contains(s.utf8.count), s.utf8.first != UInt8(ascii: "-") else { return false }
        return s.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 46 || $0 == 95 }
    }
    /// A path agentbar may be started by from authorized_keys: absolute, and nothing a shell or sshd would read as more than a name.
    static func isGatePath(_ s: String) -> Bool {
        guard s.hasPrefix("/"), (2...1024).contains(s.utf8.count) else { return false }
        return s.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 32 || $0 == 43 || $0 == 45 || $0 == 46 || $0 == 47 || $0 == 95 }
    }
    static func needsQuotes(_ s: String) -> Bool { s.utf8.contains(32) || s.utf8.contains(43) }

    struct Key: Equatable {
        var type: String, blob: String, comment: String?
        /// "type base64": what is compared and remembered.
        var plain: String { type + " " + blob }
        var line: String { comment.map { plain + " " + $0 } ?? plain }
    }
    static let hostKeyTypes: Set = ["ssh-ed25519", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521", "ssh-rsa", "sk-ssh-ed25519@openssh.com", "sk-ecdsa-sha2-nistp256@openssh.com"]
    /// One public key line. The base64 must decode, and the key inside must name the same type. A comment is kept only when it is plain.
    static func publicKey(_ s: String, types: Set<String>) -> Key? {
        guard s.utf8.count <= 8192, !s.contains(where: { $0.isNewline }) else { return nil }
        let w = s.split(separator: " ", omittingEmptySubsequences: true).map(String.init); guard w.count >= 2, types.contains(w[0]) else { return nil }
        let blob = w[1]
        guard (20...8000).contains(blob.utf8.count), blob.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 43 || $0 == 47 || $0 == 61 }),
              let d = Data(base64Encoded: blob), d.count > 4 else { return nil }
        let b = [UInt8](d), n = Int(b[0]) << 24 | Int(b[1]) << 16 | Int(b[2]) << 8 | Int(b[3])
        guard n == w[0].utf8.count, b.count >= 4 + n, Array(b[4..<(4 + n)]) == Array(w[0].utf8) else { return nil }
        let c = w.count == 3 ? w[2] : nil
        let plainComment = c.flatMap { c in (1...100).contains(c.utf8.count) && c.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 46 || $0 == 58 || $0 == 64 || $0 == 95 } ? c : nil }
        return Key(type: w[0], blob: blob, comment: plainComment)
    }
    static func mahKey(_ s: String) -> Key? { publicKey(s, types: ["ssh-ed25519"]) }

    /// A card from another Mac that may be used at all. Its signature is checked apart from this.
    static func card(_ c: LinkCard, file uuid: String) -> Bool {
        c.v >= 1 && c.uuid == uuid && isUUID(c.uuid) && isUser(c.user) && mahKey(c.mahKey) != nil
            && c.hostKeys.count <= 16 && c.hostKeys.allSatisfy { publicKey($0, types: hostKeyTypes) != nil }
            && c.hosts.count <= 16 && c.hosts.allSatisfy(isHost) && c.decisions.count <= 4096 && c.decisions.keys.allSatisfy(isUUID)
            && (c.sig?.utf8.count ?? 0) <= 4096
    }
}
