import Foundation
import HelperCore

struct MacProbe: Sendable, Equatable {
    var uuid: String; var name: String, model: String? = nil      // Apple's code, such as "Mac16,10"
    static let script = PeerScripts.probe
    /// Goes on only on the Mac that was asked for, whose id is the first word. 96: another Mac answered, and nothing was run.
    static let onlyOn = PeerScripts.onlyOn
    static func ask(_ host: String, _ link: PeerTransport) async -> MacProbe? {
        let left = Shell.remaining(8)
        guard left > 0 else { return nil }
        return parse(await link.run(host, PeerScripts.probing, input: nil, timeout: left))
    }
    /// Reuse a working connection first. Looking for a Mac must never ask for an agent
    /// approval or a security-key touch. Adding it still uses the owner's normal SSH setup.
    static let discoveryOptions = SSHTransport.quiet + [
        "-o", "ForwardAgent=no", "-o", "ClearAllForwardings=yes", "-o", "IdentityAgent=none",
        "-o", "PKCS11Provider=none", "-o", "PubkeyAcceptedAlgorithms=-sk-*"
    ]
    static func discover(_ host: String, _ link: PeerTransport) async -> MacProbe? {
        guard !Task.isCancelled, Quote.isPlainHost(host) else { return nil }
        guard link is SSHTransport else {
            guard await link.open(host, timeout: 10).ok, !Task.isCancelled else { return nil }
            return await ask(host, link)
        }
        let command = PeerScripts.probing
        let open = await link.runIfOpen(host, command, input: nil, timeout: 8)
        guard !Task.isCancelled else { return nil }
        if open.status != 255 || open.timedOut { return parse(open) }
        let args = discoveryOptions + ["-T", host, Quote.command(command)]
        return parse(LinkReply(await Shell.run("/usr/bin/ssh", args, env: ["SSH_ASKPASS_REQUIRE": "never"], timeout: 10)))
    }
    static func thisMac() async -> String? { parse(LinkReply(await Shell.run("/bin/sh", ["-c", script], timeout: 8)))?.uuid }
    private static func parse(_ r: LinkReply) -> MacProbe? {
        let l = r.out.split(separator: "\n").map(String.init); guard r.ok, l.count >= 2, UUID(uuidString: l[0]) != nil else { return nil }
        return .init(uuid: l[0], name: Text.safe(l[1], max: 40), model: l.count > 2 && l[2].contains("Mac") ? Text.safe(l[2], max: 24) : nil)
    }
}

/// Finds the owner's other Macs. It only tries names on his own networks, so his servers are never contacted.
enum Discovery {
    typealias Host = (name: String, address: String)
    typealias Found = (index: Int, host: Host, mac: MacProbe)

    static func find(_ link: PeerTransport, already: [PeerSpec], home: String = NSHomeDirectory()) async -> [PeerSpec] {
        guard !Task.isCancelled else { return [] }
        return await Shell.$endsWithCaller.withValue(true) {
            async let near = SSHDiscoveryBrowser.nearby()
            async let mine = MacProbe.thisMac()
            let known = Set(already.flatMap(\.hosts).map(key))
            let aliases = await localConfigHosts(home, besides: known)
            let hosts = candidates(aliases: aliases, nearby: await near, known: known)
            guard let own = await mine, !Task.isCancelled, !hosts.isEmpty else { return [] }
            let found = await withTaskGroup(of: Found?.self) { group in
                for (index, host) in hosts.enumerated() {
                    _ = group.addTaskUnlessCancelled {
                        guard !Task.isCancelled, let mac = await MacProbe.discover(host.name, link),
                              !Task.isCancelled else { return nil }
                        return (index, host, mac)
                    }
                }
                var answers: [Found] = []
                for await answer in group { if let answer { answers.append(answer) } }
                return answers
            }
            guard !Task.isCancelled else { return [] }
            let exclude = Set((already.compactMap(\.uuid) + [own]).map { $0.uppercased() })
            return peers(found, excluding: exclude, networks: interfacePrefixes(), taken: Set(already.map(\.id)))
        }
    }

    private static func key(_ name: String) -> String {
        name.hasSuffix(".") ? String(name.dropLast()).lowercased() : name.lowercased()
    }

    /// Reserve half of a busy search for Bonjour. Configured aliases for the same destination
    /// keep their login settings and count towards the nearby share. Either source can fill spare slots.
    static func candidates(aliases: [Host], nearby: [String], known: Set<String>) -> [Host] {
        var names = Set(known.map(key)), addresses = names
        var preferred: [Host] = [], other: [Host] = []
        var local = Set(nearby.compactMap(bonjourHost))
        for h in aliases where Quote.isPlainHost(h.name) && isPrivateAddress(h.address) {
            let name = key(h.name), address = key(h.address)
            guard !names.contains(name), !addresses.contains(address) else { continue }
            names.insert(name); addresses.insert(address)
            if local.remove(address) != nil { preferred.append(h) } else { other.append(h) }
        }
        for name in local.sorted() where !names.contains(name) && !addresses.contains(name) {
            preferred.append((name, name))
        }
        var ranked = Array(preferred.prefix(12))
        ranked.append(contentsOf: other.prefix(24 - ranked.count))
        ranked.append(contentsOf: preferred.dropFirst(12).prefix(24 - ranked.count))
        return ranked
    }

    static func peers(_ found: [Found], excluding ids: Set<String>, networks: Set<String>, taken: Set<String> = []) -> [PeerSpec] {
        let valid = found.filter { !ids.contains($0.mac.uuid.uppercased()) }
        let groups = Dictionary(grouping: valid) { $0.mac.uuid.uppercased() }
        // Two Macs can have the same computer name. Setup keys its rows by ID, even before adding them.
        let owners = Dictionary(grouping: valid) { Text.slug($0.mac.name) }.mapValues { Set($0.map { $0.mac.uuid.uppercased() }) }
        return groups.values.compactMap { group -> PeerSpec? in
            let order = group.sorted {
                let a = isNear($0.host.address, networks), b = isNear($1.host.address, networks)
                return a != b ? a : $0.index < $1.index
            }
            guard let first = order.first else { return nil }
            let title = first.mac.name, slug = Text.slug(title)
            let clashes = slug.isEmpty || taken.contains(slug) || (owners[slug]?.count ?? 0) > 1
            let id = clashes ? (slug.isEmpty ? "mac" : slug) + "-" + Text.shortHash(first.mac.uuid) : slug
            return PeerSpec(id: id, title: title, hosts: order.map { $0.host.name }, modelCode: first.mac.model)
        }.sorted { $0.title != $1.title ? $0.title < $1.title : $0.hosts.lexicographicallyPrecedes($1.hosts) }
    }

    static func names(inConfig text: String) -> [String] {
        var o: [String] = [], seen = Set<String>()
        for line in text.split(whereSeparator: \.isNewline) {
            let w = line.trimmingCharacters(in: .whitespaces).split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "=" }).map(String.init)
            guard w.first?.lowercased() == "host" else { continue }
            for h in w.dropFirst().prefix(while: { !$0.hasPrefix("#") }) where !h.contains("*") && !h.contains("?") && !h.hasPrefix("!") && Quote.isPlainHost(h) && seen.insert(key(h)).inserted { o.append(h) }
        }
        return o
    }
    private static func localConfigHosts(_ home: String, besides known: Set<String>) async -> [Host] {
        guard !Task.isCancelled, let t = try? String(contentsOfFile: home + "/.ssh/config", encoding: .utf8) else { return [] }
        // Alias expansion runs alongside Bonjour, with one time budget even for a long SSH config.
        let end = ContinuousClock.now + .seconds(Shell.remaining(2.5))
        return await Shell.$deadline.withValue(end) {
            var result: [Host] = [], addresses = known
            for h in names(inConfig: t) where !known.contains(key(h)) {
                guard !Task.isCancelled, result.count < 24, ContinuousClock.now < end else { break }
                let config = await Shell.run("/usr/bin/ssh", SSHTransport.quiet + ["-G", h], timeout: 3)
                guard config.ok, let line = config.out.split(separator: "\n").first(where: { $0.hasPrefix("hostname ") }) else { continue }
                let address = key(String(line.dropFirst(9)))
                if isPrivateAddress(address), addresses.insert(address).inserted { result.append((h, address)) }
            }
            return result
        }
    }

    /// Only the SRV target is a host. The service display name, login and port are never SSH arguments.
    static func bonjourHost(_ target: String) -> String? {
        let name = key(target)
        guard name.hasSuffix(".local"), validDomain(name) else { return nil }
        return name
    }

    private static func validDomain(_ name: String) -> Bool {
        guard Quote.isPlainHost(name), !name.contains("@"), !name.contains(":") else { return false }
        return name.split(separator: ".", omittingEmptySubsequences: false).allSatisfy {
            (1...63).contains($0.utf8.count) && $0.first != "-" && $0.last != "-"
        }
    }

    /// Home, VPN and .local names only. A public address is a server until the owner says otherwise.
    static func isPrivateAddress(_ a: String) -> Bool {
        let l = key(a)
        if l.hasSuffix(".local") || l.hasSuffix(".ts.net") { return validDomain(l) }
        let pieces = l.split(separator: ".", omittingEmptySubsequences: false)
        guard pieces.count == 4, pieces.allSatisfy({ $0.allSatisfy(\.isNumber) && ($0.count == 1 || $0.first != "0") }) else { return false }
        let p = pieces.compactMap { UInt8($0) }
        guard p.count == 4 else { return false }
        return p[0] == 10 || (p[0] == 192 && p[1] == 168) || (p[0] == 172 && (16...31).contains(p[1])) || (p[0] == 100 && (64...127).contains(p[1]))
    }
    private static func isNear(_ a: String, _ nets: Set<String>) -> Bool { a.lowercased().hasSuffix(".local") || nets.contains(a.split(separator: ".").prefix(3).joined(separator: ".")) }
    static func interfacePrefixes() -> Set<String> {
        var o: Set<String> = [], p: UnsafeMutablePointer<ifaddrs>?; guard getifaddrs(&p) == 0 else { return o }; defer { freeifaddrs(p) }
        var c = p
        while let i = c?.pointee { c = i.ifa_next
            // en*: real network cards. VPN interfaces (utun) are the long way round.
            guard String(cString: i.ifa_name).hasPrefix("en"), let a = i.ifa_addr, a.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            var h = [CChar](repeating: 0, count: 64); getnameinfo(a, socklen_t(a.pointee.sa_len), &h, 64, nil, 0, NI_NUMERICHOST)
            o.insert(String(cString: h).split(separator: ".").prefix(3).joined(separator: "."))
        }
        return o
    }
}
