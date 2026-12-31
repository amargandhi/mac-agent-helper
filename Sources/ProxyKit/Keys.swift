import Foundation
import HelperCore
import LocalAuthentication
import Security

/// What a person's VPN file holds. Kept in the Keychain and read only to start the engine.
struct WireGuardFile: Codable, Sendable, Equatable, CustomStringConvertible {
    // Never let interpolation include the credentials.
    var description: String { "WireGuardFile" }
    var presharedKey: String?
    var privateKey: String, publicKey: String, addresses: [String], dns: [String], server: String, port: UInt16, mtu: Int?, keepAlive: Int?

    /// One of each family at most, without prefix lengths.
    var usableDNS: [String] { let mine = ownAddresses; return dns.map(Destination.plain).filter { d in mine.contains { $0.contains(":") == d.contains(":") } && !mine.contains(d) } }
    var ownAddresses: [String] { var out: [String] = []; for a in addresses.map(Destination.plain) where !out.contains(where: { $0.contains(":") == a.contains(":") }) { out.append(a) }; return out }

    /// The provider and the country, as the server's name says: "us-nyc.prod.surfshark.com". Shown before the VPN has been asked, so never as proof.
    var from: VPNFile {
        let host = server.lowercased(), parts = host.split(separator: "."), first = parts.first.map { $0.split(separator: "-") } ?? [], two = first.first.map(String.init) ?? ""
        let brands = ["surfshark": "Surfshark", "mullvad": "Mullvad", "protonvpn": "Proton VPN", "nordvpn": "NordVPN", "ivpn": "IVPN"]
        let code = Destination.isIP(host) || first.count < 2 || two.count != 2 ? nil : two == "uk" ? "GB" : two.uppercased()
        return .init(provider: parts.compactMap { brands[String($0)] }.first ?? "WireGuard", code: code.flatMap { c in Locale.Region.isoRegions.contains { $0.identifier == c } ? c : nil })
    }

    /// Refuses anything it does not know, such as commands to run.
    init(_ data: Data) throws {
        guard let text = String(data: data, encoding: .utf8) else { throw ProxyError.invalidFile }
        var section = "", f: [String: String] = [:]
        let allowed = ["[Interface]": ["PrivateKey", "Address", "DNS", "MTU", "ListenPort"], "[Peer]": ["Endpoint", "PublicKey", "PresharedKey", "AllowedIPs", "PersistentKeepalive"]]
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.prefix { $0 != "#" }.trimmingCharacters(in: .whitespaces); if line.isEmpty { continue }
            if line == "[Interface]" && section.isEmpty || line == "[Peer]" && section == "[Interface]" { section = line; continue }
            let pair = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard pair.count == 2, allowed[section]?.contains(pair[0]) == true, f[pair[0]] == nil, !pair[1].isEmpty else { throw ProxyError.invalidFile }
            f[pair[0]] = pair[1]
        }
        func key(_ k: String) throws -> String? { guard let v = f[k] else { return nil }; guard Data(base64Encoded: v)?.count == 32 else { throw ProxyError.invalidFile }; return v }
        func list(_ k: String) -> [String] { (f[k] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
        func number(_ k: String, _ r: ClosedRange<Int>) throws -> Int? { guard let v = f[k] else { return nil }; guard let n = Int(v), r.contains(n) else { throw ProxyError.invalidFile }; return n }
        guard let mine = try key("PrivateKey"), let theirs = try key("PublicKey"), let e = f["Endpoint"], !list("Address").isEmpty, !list("DNS").isEmpty else { throw ProxyError.invalidFile }
        for (name, most) in [("Address", true), ("AllowedIPs", true), ("DNS", false)] {
            for part in list(name) {
                let bits = part.components(separatedBy: "/")
                guard Destination.isIP(bits[0]), bits.count == 1 || most && bits.count == 2 && UInt8(bits[1]).map({ $0 <= (bits[0].contains(":") ? 128 : 32) }) == true else { throw ProxyError.invalidFile }
            }
        }
        // Names are looked up through the tunnel, so the file has to say where.
        // Everything goes to one server, so a file that only covers part of the internet would not do what it says.
        guard list("AllowedIPs").contains("0.0.0.0/0") else { throw ProxyError.invalidFile }
        let at = try Destination(authority: e)
        presharedKey = try key("PresharedKey")
        privateKey = mine; publicKey = theirs; addresses = list("Address"); dns = list("DNS"); server = at.host; port = at.port
        // The names are asked at one of these, through the tunnel, from an address of the same kind. The engine would refuse the file otherwise.
        mtu = try number("MTU", 1280...1500); keepAlive = try number("PersistentKeepalive", 0...65535); _ = try number("ListenPort", 0...65535)
        guard !usableDNS.isEmpty else { throw ProxyError.invalidFile }
    }
}
extension Login {
    /// One line, user:password.
    init(file data: Data) throws {
        guard let line = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .newlines), let colon = line.firstIndex(of: ":") else { throw ProxyError.invalidFile }
        user = String(line[..<colon]); password = String(line[line.index(after: colon)...])
        guard [user, password].allSatisfy({ (1...255).contains($0.utf8.count) && $0.rangeOfCharacter(from: .controlCharacters) == nil }) else { throw ProxyError.invalidFile }
    }
}

/// Where the key is kept. Only its name is ever written anywhere else.
protocol KeyKeeping: Sendable {
    func save(_ d: Data, as name: String) throws
    func replace(_ d: Data, as name: String) throws
    func load(_ name: String) throws -> Data
    func has(_ name: String) -> Bool
    func remove(_ name: String)
    var names: [String] { get }
}
/// Apple calls this old, but has nothing new that stops the question about a locked Keychain. Asked through a protocol, so that it is said here once.
private protocol Hushing { static func hush() }
private enum Hush: Hushing { @available(macOS, deprecated: 10.10) static func hush() { _ = SecKeychainSetUserInteractionAllowed(false) } }

/// The login Keychain. macOS lets only this helper read the entry and asks the person about any other program.
struct Keychain: KeyKeeping, @unchecked Sendable {
    var keychain: SecKeychain? = nil         // for tests: a keychain of their own
    static let service = "Mac Agent Helper VPN"
    /// macOS shows its own questions for a login Keychain that is locked, whatever a single request asks for. So it is told once, for this whole program.
    private static let quiet: Void = (Hush.self as any Hushing.Type).hush()
    private func query(_ name: String) -> [CFString: Any] {
        Self.quiet
        var q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: Self.service, kSecAttrAccount: name]
        if let keychain { q[kSecMatchSearchList] = [keychain] }; return q
    }
    func save(_ d: Data, as name: String) throws {
        var q = query(name); q[kSecMatchSearchList] = nil; if let keychain { q[kSecUseKeychain] = keychain }
        q[kSecValueData] = d; q[kSecAttrLabel] = Self.service; q[kSecAttrDescription] = "VPN key"
        guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else { throw Failure(.failed, "macOS did not save the key in the Keychain. Nothing was added.", fix: "Sign in at the desktop on this Mac, then choose the file again.") }
    }
    func replace(_ d: Data, as name: String) throws {
        guard SecItemUpdate(query(name) as CFDictionary, [kSecValueData: d] as CFDictionary) == errSecSuccess else { throw Failure(.notMet, "macOS did not let the helper read the VPN key.", fix: "Choose the file again in the main window → VPN.") }
    }
    /// Never shows a question: a helper that waits for one would stop answering. If macOS wants to ask, the person chooses the file again.
    func load(_ name: String) throws -> Data {
        var q = query(name), out: CFTypeRef?; q[kSecReturnData] = true; let quiet = LAContext(); quiet.interactionNotAllowed = true; q[kSecUseAuthenticationContext] = quiet
        let st = SecItemCopyMatching(q as CFDictionary, &out)
        guard st == errSecSuccess, let d = out as? Data else {
            throw st == errSecItemNotFound ? Failure(.notFound, "The VPN key is not on this Mac.", fix: "Choose the file in the main window → VPN.") : Failure(.notMet, "macOS did not let the helper read the VPN key.", fix: "Choose the file again in the main window → VPN.")
        }
        return d
    }
    func has(_ name: String) -> Bool { SecItemCopyMatching(query(name) as CFDictionary, nil) == errSecSuccess }
    func remove(_ name: String) { SecItemDelete(query(name) as CFDictionary) }
    var names: [String] {
        var q = query(""), out: CFTypeRef?; q[kSecAttrAccount] = nil; q[kSecReturnAttributes] = true; q[kSecMatchLimit] = kSecMatchLimitAll
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return [] }
        return (out as? [[CFString: Any]] ?? []).compactMap { $0[kSecAttrAccount] as? String }
    }
}

struct Keys: Sendable {
    let keeper: any KeyKeeping
    static let most = 65536
    static let unopened = Failure(.usage, "That file could not be opened. Nothing was added.", fix: "Choose the .conf file from your VPN provider.")
    /// macOS would not let the helper open it: the person's choice in the app's Open window is the app's, not the helper's. The command line meets this; the app sends the bytes.
    static let notAllowed = Failure(.notMet, "macOS did not let the helper open the VPN file. Nothing was added.", fix: "Allow it in System Settings, Privacy & Security, Files & Folders.")
    /// Reads the file once. The original is not moved, copied or changed.
    func add(_ source: URL) throws -> String {
        let data: Data
        do { data = try PrivateFile.read(source, requirePrivate: false, limit: Self.most) } catch ProxyError.notAllowed { throw Self.notAllowed } catch { throw Self.unopened }
        return try add(data, kind: source.pathExtension)
    }
    /// The bytes of a file the app read after the person chose it there. `kind`: the extension of its name, which tells a WireGuard file from a login.
    func add(_ data: Data, kind: String) throws -> String {
        guard !data.isEmpty, data.count <= Self.most else { throw Self.unopened }
        let name: String, value: Data
        if let w = try? WireGuardFile(data) { name = "wireguard-"; value = try JSONEncoder().encode(w) }
        else if kind.lowercased() != "conf", let l = try? Login(file: data) { name = "login-"; value = try JSONEncoder().encode(l) }
        else { let (m, f) = Self.why(data); throw Failure(.usage, m + " Nothing was added.", fix: f) }
        let full = name + UUID().uuidString.prefix(8).lowercased(); try keeper.save(value, as: full); return full
    }
    /// What is wrong with it, from its form alone. Never repeats anything that is in it.
    static func why(_ d: Data) -> (String, String) {
        let t = String(decoding: d, as: UTF8.self), low = t.lowercased(), fresh = "Choose the WireGuard .conf file from your VPN provider."
        func has(_ k: String) -> String? { t.components(separatedBy: .newlines).first { $0.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix(k) }?.split(separator: "=", maxSplits: 1).last.map { $0.trimmingCharacters(in: .whitespaces) } }
        if !low.contains("[interface]"), low.contains("<ca>") || low.components(separatedBy: .newlines).contains(where: { $0.hasPrefix("remote ") || $0 == "client" }) { return ("That is an OpenVPN file.", "Download the WireGuard one instead.") }
        guard low.contains("[interface]"), low.contains("[peer]") else { return ("That is not a WireGuard file.", fresh) }
        // A provider can only put the key in once, right after it was made.
        guard let k = has("privatekey"), Data(base64Encoded: k)?.count == 32 else { return ("The file has no key in it.", "Make a new key pair at your VPN provider, then download the file again.") }
        if has("allowedips").map({ !$0.contains("0.0.0.0/0") }) ?? true { return ("The file covers only part of the internet.", fresh) }
        return ("That is not a VPN file this app can use.", fresh)
    }
    func wireguard(_ name: String) throws -> WireGuardFile { try read(name) }
    /// A login goes with one server, the first it is chosen for. The Keychain keeps which, so neither a request nor an edited settings file can send it to another.
    func login(_ name: String, for server: Destination) throws -> Login {
        var l: Login = try read(name); let at = server.authority.lowercased()
        if l.server == nil { l.server = at; try keeper.replace(JSONEncoder().encode(l), as: name) }
        guard l.server == at else { throw Failure(.notMet, "That login was added for another server.", fix: "Ask the owner to add it again for this server.") }
        return l
    }
    private func read<T: Decodable>(_ name: String) throws -> T {
        let d = try keeper.load(name)
        do { return try JSONDecoder().decode(T.self, from: d) } catch { throw Failure(.usage, "The saved file is of another kind.", fix: "Choose the file in the main window → VPN.") }
    }
}
