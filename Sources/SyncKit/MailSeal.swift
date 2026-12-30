import CryptoKit
import Foundation
import HelperCore
import LocalAuthentication
import Security

/// The one key of the owner's Macs, and what is made from it. Nothing here writes the key anywhere.
struct MailKey: Sendable {
    let bytes: Data
    init() { bytes = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }
    init?(_ d: Data) { guard d.count == 32 else { return nil }; bytes = d }
    private func made(_ what: String) -> SymmetricKey { HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: bytes), salt: Data("agent-helper.mailbox.1".utf8), info: Data(what.utf8), outputByteCount: 32) }
    private func short(_ what: String, _ n: Int) -> String { made(what).withUnsafeBytes { $0.prefix(n).map { String(format: "%02x", $0) }.joined() } }
    /// Says which key it is without saying what it is.
    var id: String { short("id", 16) }
    /// A Mac's file name. Without the key it does not say which Mac it is.
    func file(_ mac: String) -> String { short("file " + mac.uppercased(), 12) + ".note" }
    /// Tells two Macs whether they use the same Apple Account, without naming it.
    func account(_ s: String) -> String { short("account " + s, 8) }

    enum Trouble: Error { case notANote, otherKey, broken }
    private static let mark = MailPlace.mark, room = 1024, around = 5 + 16 + 28       // what stands around the text: the beginning, which key, and the seal
    /// Every note is filled up to the next kilobyte, so its size says little about what a Mac is doing.
    func seal(_ note: MailNote, from mac: String) throws -> Data {
        var plain = try Wire.encoder().encode(note); plain.append(Data(repeating: 0x20, count: Self.room - (plain.count + Self.around) % Self.room))
        let head = Self.mark + Data(id.prefix(16).utf8)
        guard let box = try AES.GCM.seal(plain, using: made("seal " + mac.uppercased()), authenticating: head + Data(file(mac).utf8)).combined else { throw Trouble.broken }
        return head + box
    }
    func open(_ d: Data, from mac: String) throws -> MailNote {
        guard d.count > Self.mark.count + 16, d.count <= MailPlace.most, d.starts(with: Self.mark) else { throw Trouble.notANote }
        let head = d.prefix(Self.mark.count + 16); guard head.dropFirst(Self.mark.count) == Data(id.prefix(16).utf8) else { throw Trouble.otherKey }
        do {
            let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: d.dropFirst(head.count)), using: made("seal " + mac.uppercased()), authenticating: head + Data(file(mac).utf8))
            return try Wire.decoder().decode(MailNote.self, from: plain)
        } catch { throw Trouble.broken }
    }
}

/// Which key it is, without the key. The same rule on every Mac says which of two keys stays: the later round, then the earlier one made.
struct MailKeyFact: Codable, Sendable, Equatable {
    var id: String, round: Int, made: Int64
    func beats(_ o: MailKeyFact) -> Bool { round != o.round ? round > o.round : made != o.made ? made < o.made : id < o.id }
    var args: [String: JSONValue] { ["id": .string(id), "round": .number(Double(round)), "made": .number(Double(made))] }
    init(id: String, round: Int, made: Int64) { self.id = id; self.round = round; self.made = made }
    init?(_ a: JSONValue) {
        guard let id = a["id"]?.string, id.wholeMatch(of: #/[0-9a-f]{32}/#) != nil, let r = a["round"]?.double.flatMap(Int.init(exactly:)), (1..<1 << 50).contains(r), let m = a["made"]?.double.flatMap(Int64.init(exactly:)), m > 0 else { return nil }
        self.init(id: id, round: r, made: m)
    }
}

protocol MailKeyKeeping: Sendable {
    func save(_ k: Data, as id: String) throws
    /// nil: it is not there. Throws when macOS did not let it be read.
    func load(_ id: String) throws -> Data?
    func remove(_ id: String)
}
private protocol MailHushing { static func hush() }
private enum MailHush: MailHushing { @available(macOS, deprecated: 10.10) static func hush() { _ = SecKeychainSetUserInteractionAllowed(false) } }
/// The login Keychain, as for the VPN key: only the helper may read it, and macOS is never let to ask a question for it.
struct MailKeychain: MailKeyKeeping {
    static let service = "Mac Agent Helper Mailbox"
    private static let quiet: Void = (MailHush.self as any MailHushing.Type).hush()
    private func query(_ id: String) -> [CFString: Any] { Self.quiet; return [kSecClass: kSecClassGenericPassword, kSecAttrService: Self.service, kSecAttrAccount: id] }
    func save(_ k: Data, as id: String) throws {
        var q = query(id); q[kSecValueData] = k; q[kSecAttrLabel] = Self.service; q[kSecAttrDescription] = "Mailbox key"
        let st = SecItemAdd(q as CFDictionary, nil)
        guard st == errSecSuccess || st == errSecDuplicateItem else { throw Failure(.failed, "The Keychain did not save the mailbox key.") }
    }
    func load(_ id: String) throws -> Data? {
        var q = query(id), out: CFTypeRef?; q[kSecReturnData] = true; let c = LAContext(); c.interactionNotAllowed = true; q[kSecUseAuthenticationContext] = c
        let st = SecItemCopyMatching(q as CFDictionary, &out); if st == errSecItemNotFound { return nil }
        guard st == errSecSuccess, let d = out as? Data else { throw Failure(.notMet, "The Keychain did not give the mailbox key.") }
        return d
    }
    func remove(_ id: String) { SecItemDelete(query(id) as CFDictionary) }
}
