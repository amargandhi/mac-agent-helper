import Foundation
import HelperCore

/// The app's own key and ssh-keygen's signatures over cards. The private key is never read by this code, printed or logged: only ssh-keygen opens it.
struct LinkSigner: Sendable {
    let folder: URL                     // this Mac's link folder, 0700
    var key: URL { folder.appending(path: "mah_ed25519") }
    static let tool = "/usr/bin/ssh-keygen"

    /// Makes the folder 0700 and the key once. Returns the public key line, or nil when there is none and none could be made.
    func ensureKey(uuid: String) async -> String? {
        let fm = FileManager.default
        do { try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) } catch { return nil }
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let pub = URL(fileURLWithPath: key.path + ".pub")
        if !fm.fileExists(atPath: key.path) {
            try? fm.removeItem(at: pub)             // a public half without its private half belongs to nothing
            let r = await Shell.run(Self.tool, ["-t", "ed25519", "-N", "", "-C", "mah:" + uuid, "-q", "-f", key.path], timeout: 20)
            guard r.ok, fm.fileExists(atPath: key.path) else { return nil }
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: key.path)
        if let t = try? String(contentsOf: pub, encoding: .utf8), let k = LinkCheck.mahKey(t.trimmingCharacters(in: .whitespacesAndNewlines)) { return k.line }
        let r = await Shell.run(Self.tool, ["-y", "-f", key.path], timeout: 10)
        guard r.ok, let k = LinkCheck.mahKey(r.out.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        try? Data((k.line + "\n").utf8).write(to: pub, options: .atomic)
        return k.line
    }

    /// The armoured signature over `data`, namespace mah-card.
    func sign(_ data: Data) async -> String? {
        let r = await Shell.run(Self.tool, ["-Y", "sign", "-f", key.path, "-n", LinkPaths.signNamespace], input: String(decoding: data, as: UTF8.self), timeout: 20)
        let s = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        return r.ok && s.hasPrefix("-----BEGIN SSH SIGNATURE-----") && s.hasSuffix("-----END SSH SIGNATURE-----") ? s + "\n" : nil
    }

    /// Does `sig` sign `data` with `key` for `identity` in the namespace mah-card? Uses an allowed_signers made from that one key.
    func verify(_ data: Data, sig: String, key: String, identity: String) async -> Bool {
        guard LinkCheck.isUUID(identity), let k = LinkCheck.mahKey(key), sig.hasPrefix("-----BEGIN SSH SIGNATURE-----") else { return false }
        let fm = FileManager.default, dir = folder.appending(path: "tmp").appending(path: UUID().uuidString)
        do { try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) } catch { return false }
        defer { try? fm.removeItem(at: dir) }
        let allowed = dir.appending(path: "allowed_signers"), s = dir.appending(path: "card.sig")
        do {
            try Data("\(identity) namespaces=\"\(LinkPaths.signNamespace)\" \(k.plain)\n".utf8).write(to: allowed)
            try Data(sig.utf8).write(to: s)
        } catch { return false }
        let r = await Shell.run(Self.tool, ["-Y", "verify", "-f", allowed.path, "-I", identity, "-n", LinkPaths.signNamespace, "-s", s.path], input: String(decoding: data, as: UTF8.self), timeout: 20)
        return r.ok
    }
}
