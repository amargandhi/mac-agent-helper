import Foundation
import HelperCore

/// Every look at the disk by one scan goes through here: finding files, reading them, and asking whether a path is there. So one set of rules holds for all of it.
/// Each step of a path is checked before the disk is asked, links are followed one at a time by the same rules, and an opened file is checked again.
/// One scan uses it from one thread.
final class SetupReader: @unchecked Sendable {
    enum Got { case data([UInt8], real: String, edited: Date), missing, skipped, denied }
    enum There: Equatable { case file, folder, no, unknown }
    private enum Place { case at(String), missing, skip(String), denied }

    let places: SetupPlaces
    private let safe: SafePath, home: String, only: String?, until: Date, most: Int
    private(set) var skipped: [String: Int] = [:], denied: [String] = [], stopped: String?
    private(set) var opened: [String] = [], listed: [String] = []           // for tests: every folder listed and file opened, by its real path
    private var total = 0, texts: [String: (String, Date)] = [:], lists: [String: [Disk.Entry]?] = [:]
    static let maxFile = 1_000_000

    /// `only`: a folder the owner named. Nothing outside it is listed, opened or asked about.
    init(_ p: SetupPlaces, only: String? = nil, until: Date = .distantFuture, most: Int = 32_000_000) {
        places = p; safe = SafePath(home: p.home, personal: SafePath.personal + ["Library"]); home = Disk.real(p.home) ?? p.home; self.until = until; self.most = most
        self.only = only
    }
    /// A name that suggests a login, a key or a chat, anywhere in a path.
    static func isPrivate(_ component: some StringProtocol) -> Bool {
        let c = component.lowercased(), bare = c.drop { $0 == "." || $0 == "_" }
        return ["token", "credential", "secret", "password", "passwd", "passphrase", "keychain", "id_rsa", "id_ed25519", "netrc"].contains(where: c.contains) || ["auth", "oauth", "history", "session"].contains(where: bare.hasPrefix) || c.hasPrefix(".env") || c == ".ssh" || c == ".gnupg" || c == ".aws"
    }
    private func inside(_ p: String, _ d: String) -> Bool { p == d || p.hasPrefix(d + "/") }
    private func place(_ p: String) -> Place {
        guard let below = inside(p, places.home) ? p.dropFirst(places.home.count) : inside(p, home) ? p.dropFirst(home.count) : nil else { return .skip("outside the home folder") }
        guard !below.split(separator: "/").contains(where: Self.isPrivate) else { return .skip("with a private name") }
        do {
            guard let r = try safe.resolve(p) else { return .missing }
            guard inside(r, home) else { return .skip("outside the home folder") }
            guard !r.dropFirst(home.count).split(separator: "/").contains(where: Self.isPrivate) else { return .skip("with a private name") }
            if let only, !inside(r, only) { return .skip("outside the folder you named") }
            return .at(r)
        } catch .denied { return .denied } catch { return .skip(error.words) }
    }
    /// The real path of a place the rules allow, or why not. Used once, for the folder the owner named.
    func allowed(_ p: String) -> (real: String?, why: String?) { switch place(p) { case .at(let r): (r, nil); case .missing: (nil, nil); case .skip(let w): (nil, w); case .denied: (nil, SafePath.Refusal.denied.words) } }

    /// False when there is no time or room left. Asked between steps: nothing can stop a disk that hangs inside one.
    var going: Bool { if stopped == nil, Date() > until { stopped = "It ran out of time" }; return stopped == nil }
    private func skip(_ why: String) { skipped["place\(why.hasPrefix("a ") ? " that is" : "") \(why)", default: 0] += 1 }

    func list(_ dir: String) -> [Disk.Entry]? {
        guard going else { return nil }
        switch place(dir) {
        case .missing: return nil
        case .skip(let w): skip(w); return nil
        case .denied: denied.append(places.shown(dir)); return nil
        case .at(let r):
            if let known = lists[r] { return known }
            guard let s = Disk.info(r, follow: false), s.st_mode & S_IFMT == S_IFDIR else { return nil }
            listed.append(r); let got = Disk.list(r); if got == nil { denied.append(places.shown(dir)) }; lists[r] = .some(got); return got
        }
    }
    func there(_ p: String) -> There {
        guard going else { return .unknown }
        switch place(p) {
        case .missing: return .no
        case .skip, .denied: return .unknown
        case .at(let r): return Disk.info(r, follow: false).map { $0.st_mode & S_IFMT == S_IFDIR ? .folder : .file } ?? .no
        }
    }
    func bytes(_ p: String, kinds: [String], largest: Int = maxFile) -> Got {
        guard going else { return .skipped }
        switch place(p) {
        case .missing: return .missing
        case .skip(let w): skip(w); return .skipped
        case .denied: denied.append(places.shown(p)); return .denied
        case .at(let r):
            guard kinds.contains((r as NSString).pathExtension.lowercased()) else { skip("of another kind"); return .skipped }
            // The file that opened must be the one that was checked: not a link put there since, a folder or a pipe.
            let f = open(r, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC); guard f >= 0 else { if errno == ENOENT { return .missing }; denied.append(places.shown(p)); return .denied }
            defer { close(f) }
            var s = stat(), name = [CChar](repeating: 0, count: Int(MAXPATHLEN) + 1)
            guard fstat(f, &s) == 0, s.st_mode & S_IFMT == S_IFREG, fcntl(f, F_GETPATH, &name) == 0, String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self).lowercased() == r.lowercased() else { skip("of another kind"); return .skipped }
            guard s.st_size <= largest else { skip("over \(Text.bytes(Int64(largest)))"); return .skipped }
            guard total + Int(s.st_size) <= most else { stopped = "It had read \(Text.bytes(Int64(total))), the most for one scan"; return .skipped }
            opened.append(r); var d = [UInt8](repeating: 0, count: Int(s.st_size)), at = 0
            while at < d.count { let n = d.withUnsafeMutableBytes { read(f, $0.baseAddress! + at, $0.count - at) }; if n < 0 { if errno == EINTR { continue }; denied.append(places.shown(p)); return .denied }; if n == 0 { break }; at += n }
            total += at; return .data(Array(d.prefix(at)), real: r, edited: Disk.edited(s))
        }
    }
    /// A text file, read once however many times it is asked for.
    func text(_ p: String, kinds: [String] = ["md"]) -> (text: String, real: String, edited: Date)? {
        if case .at(let r) = place(p), let t = texts[r], kinds.contains((r as NSString).pathExtension.lowercased()) { return (t.0, r, t.1) }
        guard case .data(let d, let r, let e) = bytes(p, kinds: kinds) else { return nil }
        let t = String(decoding: d, as: UTF8.self); texts[r] = (t, e); return (t, r, e)
    }
}
