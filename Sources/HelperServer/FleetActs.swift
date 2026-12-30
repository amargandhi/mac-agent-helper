import Foundation
import HelperCore

/// One choice for several Macs. Each Mac still checks by itself who asks and what it can do. The shapes are in HelperCore/FleetSettings.swift.
extension Who {
    /// What the owner may change of another Mac's VPN from here: on or off, what goes through it, what happens when it drops, and which server by its name.
    /// Never a file, not even its name, and never what macOS asks an administrator for: those are for a person at that Mac.
    static func isVouchableVPN(_ args: Args) -> Bool {
        ["on", "off", "choose", "configure"].contains(args["action"]?.string) && (args["secret_file"] ?? .null) == .null
    }
}
extension FleetSettings.About {
    /// Which settings an act changes. nil: none of these.
    static func of(_ verb: String) -> Self? { switch verb { case "awake-set": .awake; case "vpn": .vpn; default: nil } }
}
extension Router {
    // MARK: Reading
    /// `fleet-settings`: how these settings stand on every Mac, from what is already known here. Nobody is asked, unless the conditions that they share are wanted.
    func settingsOfAll(_ args: Args, _ who: Who) async throws -> Answer {
        if let k = args.keys.sorted().first(where: { !["about", "choices"].contains($0) }) { throw Failure(.usage, "\(Say.quote(k, max: 30)) does not go with fleet-settings.", fix: "MacAgentHelper awake --on all") }
        guard who.viaPeer == nil else { throw Failure(.usage, "A question from another Mac cannot be passed on again.") }
        guard let about = FleetSettings.About(rawValue: try args.need("about", max: 20)) else { throw Failure(.usage, "about is awake or vpn.") }
        var f = await fleetSettings(about); if try args.flag("choices") == true, about == .awake { f.choices = await sharedChoices(f, who) }
        return Answer(req: "", outcome: f.macs.allSatisfy { $0.state == .ready } ? .complete : .partial, text: Say.fleet(f).joined(separator: "\n"), data: Wire.value(f))
    }
    func fleetSettings(_ about: FleetSettings.About) async -> FleetSettings { let all = await hub.fleet(); return FleetSettings(about, all.macs, me: all.me) }
    /// Each Mac knows its own drives, apps and devices, so each is asked, once, when a rule for all of them is made.
    private func sharedChoices(_ f: FleetSettings, _ who: Who) async -> [AwakeChoice] {
        guard let k = s.power as? AwakeService else { return [] }
        let others = f.macs.filter { !$0.isHere && $0.state == .ready }.map(\.id), mine = await k.choices(), sync = s.sync
        let far = await withTaskGroup(of: [AwakeChoice]?.self) { g in
            for id in others { g.addTask { try? (await sync.call(peer: id, verb: "awake", args: ["choices": true], caller: who.caller, timeout: 12)).data?["choices"].map { try Wire.decode([AwakeChoice].self, from: $0) } } }
            var out: [[AwakeChoice]] = []; for await c in g { if let c { out.append(c) } }; return out
        }
        return FleetSettings.shared([mine] + far)
    }

    // MARK: Changing
    /// The Macs a list names, by id. nil: it is no list, so all of them.
    func macList(_ args: Args, _ cfg: Config) async throws -> Set<String>? {
        guard case .array(let l)? = args["on"] else { return nil }
        let names = l.compactMap(\.string); guard !names.isEmpty, names.count == l.count, names.count <= 50, names.allSatisfy({ !$0.isEmpty }) else { throw Failure(.usage, "on names one or more Macs. Nothing was done.", fix: "MacAgentHelper show macs --json lists the IDs.") }
        var out: Set<String> = []; let known = Set(cfg.peers.map(\.id) + [hub.macID]), exact = args["on_exact"]?.bool == true
        for n in names {
            let id = exact ? n : try await resolveMac(n)
            guard known.contains(id) else { throw Failure(.notFound, "That Mac is no longer set up. Nothing was changed.") }; out.insert(id)
        }
        return out
    }
    /// What means something on every Mac. A session, a rule or a drive belongs to one of them, and so does a VPN file.
    static func checkEverywhere(_ verb: String, _ args: Args) throws {
        func no(_ why: String) -> Failure { Failure(.usage, why + " Nothing was done.", fix: "Name one Mac with --on.") }
        switch verb {
        case "awake-set":
            let action = try args.need("action", max: 20), id = try args.text("id", max: 40) ?? ""
            if ["edit", "rule-edit", "rule-remove", "undo", "shortcut", "toggle", "saver", "lock"].contains(action) { throw no("\(Say.quote(action, max: 30)) is about one Mac.") }
            if ["end", "extend", "pause", "resume"].contains(action), !["auto", "timer", "rules", "sessions"].contains(id) { throw no("That is on one Mac only.") }
            if action == "set", settingName(args) == "drives" { throw no("Each Mac has its own drives.") }
        case "vpn":
            if ["allow", "restore"].contains(args["action"]?.string) { throw no("macOS asks for this on each Mac.") }
            if (args["secret_file"] ?? .null) != .null { throw no("Each Mac has its own VPN file.") }
        default: break
        }
    }
    /// One Mac's part of an act for several, and what became of it in one word.
    func part(_ id: String, _ verb: String, _ args: Args, _ mac: String, _ title: String, _ run: () async throws -> Answer) async -> Part {
        let was = await hub.fleet().macs.first { $0.id == mac }
        if let (r, text) = Self.needless(verb, args, was, mac) { return Part(id: mac, title: title, answer: Answer(req: id, text: text), result: r) }
        let a: Answer; do { a = try await run() } catch { a = Self.failed(id, error) }
        return Part(id: mac, title: title, answer: a, result: Self.result(verb, args, a, was))
    }
    /// What would mean nothing on that Mac, or would put its own VPN file out of use. Nothing is sent there.
    static func needless(_ verb: String, _ args: Args, _ m: MacSnapshot?, _ mac: String) -> (FleetResult, String)? {
        if verb == "awake-set", args["action"] == "set", ["battery", "low_power", "mains_only"].contains(settingName(args)), m?.awake?.report?.hasBattery == false { return (.noBattery, "No battery here, so nothing was changed.") }
        guard verb == "vpn", args["action"] == "configure", (args["kind"] ?? .null) != .null || (args["endpoint"] ?? .null) != .null else { return nil }
        if args["endpoint"]?.string == mac { return (.itself, "The VPN cannot go through the Mac it is for. Nothing was changed.") }
        if m?.proxy?.vpn?.file != nil, args["kind"] != "wireguard" { return (.keepsFile, "It has its own VPN file and keeps it. Nothing was changed.") }
        return nil
    }
    private static func settingName(_ args: Args) -> String? {
        (try? args.need("name", max: 20))?.replacingOccurrences(of: "-", with: "_")
    }
    /// Both generations understand display. All peers must receive the same arguments
    /// because the owner's confirmation covers one request mark, shared by every peer.
    static func sharedArguments(_ verb: String, _ args: Args) -> Args {
        guard verb == "awake-set", (try? args.need("action", max: 20)) == "set",
              settingName(args) == "screen", let value = args["value"]?.string?.lowercased(),
              value == "on" || value == "off" else { return args }
        var shared = args
        shared["name"] = "display"
        shared["value"] = .bool(value == "on")
        return shared
    }
    static func result(_ p: Part) -> FleetResult { p.result ?? result("", [:], p.answer, nil) }
    static func result(_ verb: String, _ args: Args, _ a: Answer, _ m: MacSnapshot?) -> FleetResult {
        guard let e = a.error else { return a.outcome == .unconfirmed ? .unconfirmed : .done }
        if e.fix == tooOld || e.code == .usage && e.message.hasPrefix("There is no command called") { return .older }
        if verb == "awake-set", args["action"] == "set", e.code == .usage, m?.awake?.report?.knowsWork == false, let n = settingName(args), AwakeReport.workNames.contains(n) { return .older }
        switch e.code {
        case .unconfirmed: return .unconfirmed
        case .peerDown, .appDown: return m?.life?.state == .asleep ? .asleep : .away
        case .ownerOnly, .notYours: return .refused
        case .notFound where verb == "vpn" && args["action"] == "choose": return .notInstalled
        default:
            if verb == "vpn", args["action"] == "on", let n = m?.proxy?.vpn.flatMap(FleetSettings.need) { return n == .file ? .needsFile : n == .setup ? .needsSetup : .failed }
            return .failed
        }
    }
    static let tooOld = "Update Mac Agent Helper on that Mac.", notAsked = "its owner did not ask for this."
    /// A Mac with an earlier version does not ask this one back, so it takes the owner for an agent.
    func vpnRefused(_ r: Answer, _ e: Failure, _ args: Args, on peer: String) async -> Answer {
        guard e.code == .ownerOnly, Who.isVouchable("vpn", args), !e.message.contains(Self.notAsked) else { return r }       // it asked, and got a no
        let title = Say.quote(await ctx.config.value.peers.first { $0.id == peer }?.title ?? peer, max: 30); var r = r
        r.error = Failure(.ownerOnly, "The VPN of \(title) can only be changed from here once it has this version. Nothing was changed.", fix: Self.tooOld); r.text = r.error!.message; return r
    }
    /// The answer of another Mac says how it stands now, so the picture here need not wait for the next round.
    func learn(_ verb: String, _ a: Answer, from peer: String) async {
        switch FleetSettings.About.of(verb) {
        case .awake: if let r = a.data?["awake"].flatMap({ try? Wire.decode(AwakeReport.self, from: $0) }) { await hub.learned(peer, awake: r) }
        case .vpn: if let r = a.data.flatMap({ try? Wire.decode(VPNReport.self, from: $0) }) { await hub.learned(peer, vpn: r) }
        case nil: break
        }
    }
}
extension Say {
    /// One line for each Mac that cannot say, then one for each setting.
    static func fleet(_ f: FleetSettings) -> [String] {
        let titles = Dictionary(f.macs.map { ($0.id, Text.safe($0.title, max: 30)) }) { a, _ in a }
        func word(_ v: JSONValue) -> String { v == .null ? "none" : v.bool.map { $0 ? "on" : "off" } ?? v.string.map { titles[$0] ?? Text.safe($0, max: 60) } ?? v.double.flatMap { Int(exactly: $0.rounded(.towardZero)) }.map { String($0) } ?? "unknown" }
        let away = f.macs.filter { $0.state != .ready }.map { m in "\(titles[m.id] ?? ""): " + (m.state == .older ? "an older version, so not known." : m.awake == nil && m.vpn == nil ? "no answer, so not known." : "\(m.state == .asleep ? "asleep" : "no answer"). Last known \(clock(m.at)).") }
        let need = f.macs.compactMap { m in m.need.map { "\(titles[m.id] ?? ""): " + ["file": "needs a VPN file of its own, added on that Mac.", "setup": "its VPN is not set up in full.", "permission": "macOS needs an administrator’s yes there."][$0.rawValue]! } }
        return away + need + f.values.map { v in
            v.id + ": " + (v.state == .unknown ? "not known" : v.state == .same ? word(v.macs[0].value) : "differs. " + v.macs.map { "\(titles[$0.mac] ?? ""): \(word($0.value))" }.joined(separator: ", ")) + "." }
    }
}
