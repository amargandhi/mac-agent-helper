import Foundation
import HelperCore

/// Another Mac over Tailscale: the same SSH entry as at home, with only the address changed. So the user, the key and the known identity are the same ones.
struct TailWay: Hashable {
    var address: String, over: String          // over: the owner's SSH name for that Mac
    static let mark = "tailscale/"             // no SSH name can hold a slash, so this is never taken for one
    var host: String { Self.mark + address + "/" + over }
    init?(address: String, over: String) { guard Self.isTailnet(address), Quote.isPlainHost(over) else { return nil }; self.address = address; self.over = over }
    init?(_ host: String) {
        guard host.hasPrefix(Self.mark) else { return nil }
        let p = host.dropFirst(Self.mark.count).split(separator: "/", omittingEmptySubsequences: false).map(String.init); guard p.count == 2 else { return nil }
        self.init(address: p[0], over: p[1])
    }
    static func label(_ host: String) -> String { TailWay(host) != nil ? "Tailscale" : CableWay(host) != nil ? "Thunderbolt" : Text.safe(host, max: 40) }
    /// 100.64.0.0/10 and fd7a:115c:a1e0::/48 only. Nothing else that a command prints is ever called.
    static func isTailnet(_ four: in_addr) -> Bool { UInt32(bigEndian: four.s_addr) >> 22 == (100 << 2 | 1) }
    static func isTailnet(_ six: in6_addr) -> Bool { withUnsafeBytes(of: six) { $0.starts(with: [0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0]) } }
    static func isTailnet(_ a: String) -> Bool {
        var four = in_addr(), six = in6_addr()
        if inet_pton(AF_INET, a, &four) == 1 { return isTailnet(four) }
        return inet_pton(AF_INET6, a, &six) == 1 && isTailnet(six)
    }
    /// What ssh is told besides. `alias`: the name the owner's known_hosts has that Mac under. A key that is not there already is never taken.
    func options(alias: String) -> [String] { ["-o", "HostName=\(address)", "-o", "HostKeyAlias=\(alias)", "-o", "StrictHostKeyChecking=yes", "-o", "ProxyCommand=none"] }
    /// The name that ssh would look a Mac up under, from what `ssh -G` says.
    static func alias(_ said: String) -> String? {
        var v: [Substring: String] = [:]; for l in said.split(separator: "\n") { let w = l.split(separator: " ", maxSplits: 1); if w.count == 2, v[w[0]] == nil { v[w[0]] = String(w[1]) } }
        if let a = v["hostkeyalias"], a != "none", Quote.isPlainHost(a) { return a }
        guard let h = v["hostname"], Quote.isPlainHost(h) else { return nil }; let port = v["port"] ?? "22"
        return port == "22" ? h.lowercased() : "[\(h.lowercased())]:\(port)"
    }
}

struct TailNode: Sendable, Equatable {
    var id: String, name: String, address: String, online: Bool, isMac: Bool, isOwn: Bool     // isOwn: the same person signed it in
    var direct: String?                        // the address it is spoken to directly. A home one means that it is at home
}
struct TailReading: Sendable { var tailnet: Tailnet, nodes: [TailNode] = [] }
protocol TailnetReading: Sendable { func read() async -> TailReading }
/// For tests and stand-ins, which must never ask the real one.
struct NoTailscale: TailnetReading { func read() async -> TailReading { .init(tailnet: .init(.absent)) } }

/// Asks Tailscale's own command, and only `status`. Names and emails of people on the tailnet are in the answer and are not kept.
struct TailscaleCommand: TailnetReading {
    struct Place: Sendable { var tool: String, kind: Tailnet.Kind, app: String?, service: String? }       // service: a file that is there only while that copy runs
    var places: [Place] = Self.usual, limit: TimeInterval = 5
    static let usual: [Place] = ["/Applications", NSHomeDirectory() + "/Applications"].map { .init(tool: $0 + "/Tailscale.app/Contents/MacOS/Tailscale", kind: .app, app: $0 + "/Tailscale.app", service: nil) }
        + ["/opt/homebrew/opt/tailscale/bin/tailscale", "/usr/local/opt/tailscale/bin/tailscale", NSHomeDirectory() + "/go/bin/tailscale"].map { .init(tool: $0, kind: $0.contains("/opt/tailscale/") ? .brew : .other, app: nil, service: "/var/run/tailscaled.socket") }

    func read() async -> TailReading {
        let f = FileManager.default, here = places.filter { f.isExecutableFile(atPath: $0.tool) }; guard !here.isEmpty else { return .init(tailnet: .init(.absent)) }
        // A command without its service speaks for the app, so it is no second copy.
        let copies = max(1, here.filter { $0.service.map(f.fileExists(atPath:)) ?? true }.count), app = here.compactMap(\.app).first
        var best: TailReading?
        for p in here {
            if p.service.map(f.fileExists(atPath:)) == false, best != nil { continue }
            let r = await Shell.run(p.tool, ["status", "--json"], env: ["TAILSCALE_BE_CLI": "1"], timeout: limit, most: 8_000_000)
            var got = Self.parse(r); got.tailnet.kind = p.kind; got.tailnet.app = app; got.tailnet.copies = copies
            if best.map({ Self.rank(got.tailnet.state) > Self.rank($0.tailnet.state) }) ?? true { best = got }
            if got.tailnet.state == .on { break }
        }
        return best!
    }
    private static func rank(_ s: Tailnet.State) -> Int { [.absent, .unknown, .off, .signedOut, .waiting, .starting, .on].firstIndex(of: s)! }

    private struct Said: Decodable {
        struct Node: Decodable { var ID: String?, HostName: String?, OS: String?, UserID: Int64?, TailscaleIPs: [String]?, Online: Bool?, CurAddr: String? }
        var BackendState: String?; var `Self`: Node?; var Peer: [String: Node]?
    }
    static func parse(_ r: ShellResult) -> TailReading {
        guard !r.timedOut, let i = r.out.firstIndex(of: "{"), let s = try? JSONDecoder().decode(Said.self, from: Data(r.out[i...].utf8)), let state = s.BackendState else {
            let e = (r.err + r.out).lowercased()
            return .init(tailnet: .init(!r.timedOut && ["failed to connect", "not running", "is stopped", "is tailscale running"].contains(where: e.contains) ? .off : .unknown))
        }
        func address(_ n: Said.Node?) -> String? { let a = (n?.TailscaleIPs ?? []).filter(TailWay.isTailnet); return a.first { $0.contains(".") } ?? a.first }
        let word: Tailnet.State = switch state { case "Running": .on; case "Stopped", "NoState": .off; case "NeedsLogin": .signedOut; case "NeedsMachineAuth": .waiting; case "Starting": .starting; default: .unknown }
        guard word == .on else { return .init(tailnet: .init(word)) }
        let me = s.`Self`, nodes = (s.Peer ?? [:]).values.compactMap { n -> TailNode? in
            guard let id = n.ID, isID(id), let a = address(n) else { return nil }
            return .init(id: id, name: Text.safe(n.HostName ?? "", max: 60), address: a, online: n.Online == true, isMac: n.OS == "macOS", isOwn: n.UserID != nil && n.UserID == me?.UserID, direct: n.CurAddr.flatMap(ip))
        }.sorted { $0.id < $1.id }
        return .init(tailnet: .init(.on, node: me?.ID.flatMap { isID($0) ? $0 : nil }), nodes: nodes)
    }
    static func isID(_ s: String) -> Bool { (1...80).contains(s.utf8.count) && s.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 } }
    private static func ip(_ s: String) -> String? { s.isEmpty ? nil : s.lastIndex(of: ":").map { String(s[..<$0]).trimmingCharacters(in: CharacterSet(charactersIn: "[]")) } }
}

/// What this Mac knows of Tailscale and of which Mac is which on it.
actor TailnetBook {
    private let reader: TailnetReading, db: Database
    private var last: (reading: TailReading, at: Date, own: [String])?, asking: Task<TailReading, Never>?, nodes: [String: String]?, no: [String: Date] = [:], turn = 0
    private let own: @Sendable () -> [String]
    init(_ reader: TailnetReading, db: Database, own: @escaping @Sendable () -> [String] = TailnetBook.ownAddresses) { self.reader = reader; self.db = db; self.own = own }

    static let fresh: TimeInterval = 60
    static let still: TimeInterval = 290
    /// Off or signed out, and no address: signing in gives this Mac one, and that is seen without starting a program.
    static let away: TimeInterval = 3600
    /// The addresses on a tailnet that this Mac has now. Tailscale takes them away when it is turned off or signed out, and macOS says so in microseconds, without starting a program.
    static let ownAddresses: @Sendable () -> [String] = {
        var first: UnsafeMutablePointer<ifaddrs>?; guard getifaddrs(&first) == 0 else { return [] }; defer { freeifaddrs(first) }
        var all: Set<String> = [], text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        for i in sequence(first: first, next: { $0?.pointee.ifa_next }) {
            guard let i, let a = i.pointee.ifa_addr else { continue }
            let fam = Int32(a.pointee.sa_family), len = Int(a.pointee.sa_len)
            if fam == AF_INET, len >= MemoryLayout<sockaddr_in>.size {
                var addr = UnsafeRawPointer(a).loadUnaligned(as: sockaddr_in.self).sin_addr
                guard TailWay.isTailnet(addr), inet_ntop(AF_INET, &addr, &text, socklen_t(text.count)) != nil else { continue }
                all.insert(String(cString: i.pointee.ifa_name) + " " + String(cString: text))
            } else if fam == AF_INET6, len >= MemoryLayout<sockaddr_in6>.size {
                var addr = UnsafeRawPointer(a).loadUnaligned(as: sockaddr_in6.self).sin6_addr
                guard TailWay.isTailnet(addr), inet_ntop(AF_INET6, &addr, &text, socklen_t(text.count)) != nil else { continue }
                all.insert(String(cString: i.pointee.ifa_name) + " " + String(cString: text))
            }
        }
        return all.sorted()
    }
    /// `still`: nobody needs to know which other Macs are on the tailnet. Then a reading of "on" holds for five minutes, or until this Mac's own address on it changes.
    /// "Off" and "signed out" hold for an hour, whoever asks, until this Mac has an address on one.
    func reading(fresh: Bool = false, still: Bool = false) async -> TailReading {
        if !fresh, let l = last {
            let age = Date().timeIntervalSince(l.at); if (0..<Self.fresh).contains(age) { return l.reading }
            // Both copies would say the same again, and there is no way to another Mac to miss. Whoever wants the word itself of now asks `fresh`.
            if [.off, .signedOut].contains(l.reading.tailnet.state), (0..<Self.away).contains(age), l.own.isEmpty, own().isEmpty { return l.reading }
            if still, l.reading.tailnet.state == .on, (0..<Self.still).contains(age), !l.own.isEmpty, own() == l.own { return l.reading }
        }
        if let t = asking { return await t.value }
        let r = reader, t = Task { await r.read() }, mine = turn, had = own(); asking = t; let v = await t.value
        if turn == mine { asking = nil; last = (v, Date(), had) }; return v
    }
    /// The last reading, without asking.
    var known: TailReading? { last?.reading }
    func age(by s: Double) { last?.at -= s }        // for tests
    func forget() { turn += 1; last = nil; asking = nil; no = no.filter { Date().timeIntervalSince($0.value) < 3600 } }

    /// Which Mac a node is comes from that Mac's own helper, over a connection already checked. Kept, so that it is known when that Mac is away.
    private func bound() async -> [String: String] {
        if let nodes { return nodes }
        let v = ((try? await db.get("tailnet.nodes")) ?? nil).flatMap { try? JSONDecoder().decode([String: String].self, from: Data($0.utf8)) } ?? [:]
        if nodes == nil { nodes = v }; return nodes!
    }
    func learn(_ uuid: String, _ node: String?) async {
        guard let node, TailscaleCommand.isID(node) else { return }; var n = await bound(); guard n[uuid] != node else { return }
        for (u, x) in n where x == node { n[u] = nil }; n[uuid] = node; nodes = n
        if let d = try? JSONEncoder().encode(n) { try? await db.set("tailnet.nodes", String(decoding: d, as: UTF8.self)) }
    }
    func forget(_ uuid: String) async { var n = await bound(); guard n.removeValue(forKey: uuid) != nil else { return }; nodes = n; if let d = try? JSONEncoder().encode(n) { try? await db.set("tailnet.nodes", String(decoding: d, as: UTF8.self)) } }

    func node(_ p: PeerSpec) async -> TailNode? {
        guard let u = p.uuid, let id = await bound()[u] else { return nil }; return known?.nodes.first { $0.id == id }
    }
    /// The nodes that lead to this Mac: the one its helper named, or else at most two of the owner's own Macs whose identity is then checked like any other.
    /// One that Tailscale says is away is not tried.
    func ways(_ p: PeerSpec) async -> [TailNode] {
        guard let u = p.uuid else { return [] }; let r = await reading(); guard r.tailnet.state == .on else { return [] }
        let b = await bound(); if let id = b[u], let n = r.nodes.first(where: { $0.id == id }) { return n.online ? [n] : [] }
        let taken = Set(b.values), names = Set([p.id, p.title].map(Text.slug) + p.hosts.map { Text.slug(String($0.split(separator: ".").first ?? "")) })
        let free = r.nodes.filter { n in n.online && n.isMac && n.isOwn && !taken.contains(n.id) && no[u + n.id].map { Date().timeIntervalSince($0) >= 3600 } ?? true }
        return Array((free.filter { names.contains(Text.slug($0.name)) } + free.filter { !names.contains(Text.slug($0.name)) }).prefix(2))
    }
    /// That node was tried and is not this Mac, or did not say. It is left alone for an hour.
    func refuse(_ p: PeerSpec, address: String) async { guard let u = p.uuid, let n = known?.nodes.first(where: { $0.address == address }), await bound()[u] != n.id else { return }; no[u + n.id] = Date() }
    func accept(_ p: PeerSpec, address: String) async { if let u = p.uuid, let n = known?.nodes.first(where: { $0.address == address }) { await learn(u, n.id) } }
}
