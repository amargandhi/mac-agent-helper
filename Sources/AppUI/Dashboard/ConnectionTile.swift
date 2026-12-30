import SwiftUI
import HelperCore

/// How a Mac is connected, how fast that was when somebody last measured it, and what else can be measured from it.
struct ConnectionPicture: Equatable {
    struct Test: Equatable, Identifiable { var id: String, about: String, title: String, value: String, detail: String
        /// Where "down", or "read" of a drive, stands on the dial. nil: not measured.
        var share: Double? = nil, when = "", limit: String? = nil }
    struct Choice: Equatable, Identifiable { var id: String, title: String, kind: String, to: String? }
    var kind = Connection.Kind.unknown, title = ConnectionWords.unknown, detail: String?, tests: [Test] = [], choices: [Choice] = []

    /// nil from an older version, which did not say.
    init?(_ m: MacSnapshot, others: [MacSnapshot], now: Date) {
        guard let c = m.network?.connection else { return nil }
        kind = c.kind; title = c.kind.words
        detail = PanelWords.join([c.signal.flatMap { $0 == .unknown ? nil : $0.words }, c.linkMbps.map { say("Helper.link", Connection.rate($0)) }, c.since.map { ConnectionWords.since(PanelWords.when($0, now: now)) }]); if detail?.isEmpty == true { detail = nil }
        tests = (m.speeds ?? []).map { Self.test($0, now) }
        choices = [.init(id: "internet", title: ConnectionWords.internet, kind: "internet", to: nil)] + others.filter { $0.id != m.id }.map { .init(id: "mac/\($0.id)", title: ConnectionWords.to(Text.safe($0.title, max: 40)), kind: "mac", to: $0.id) }
            + m.drives.filter { $0.readOnly != true && $0.mountPath != nil }.map { .init(id: "drive/\($0.id)", title: Text.safe($0.label ?? $0.name, max: 40), kind: "drive", to: $0.id) }
    }
    static func test(_ r: SpeedResult, _ now: Date) -> Test {
        let to = r.toTitle.map { Text.safe($0, max: 40) }
        return Test(id: r.id, about: r.to.map { "\(r.kind.rawValue)/\($0)" } ?? r.kind.rawValue, title: r.kind == .internet ? ConnectionWords.internet : r.kind == .mac ? ConnectionWords.to(to ?? "") : to ?? ConnectionWords.drive, value: ConnectionWords.result(r), detail: PanelWords.join([PanelWords.when(r.at, now: now), r.kind == .drive && r.medium != "network" ? nil : ConnectionWords.ends(r), r.kind == .internet && r.figures.usedBytes > 0 ? Said("speed.used", .bytes(r.figures.usedBytes)).words() : nil, SpeedLimit.said(r)?.words() ?? SpeedLimit.words(r)]), share: SpeedScale.share(r.figures.down, r.kind), when: PanelWords.when(r.at, now: now), limit: SpeedLimit.said(r)?.words() ?? SpeedLimit.words(r))
    }
    static func symbol(_ k: Connection.Kind) -> String { switch k { case .wifi: "wifi"; case .ethernet: "cable.connector"; case .thunderbolt: "bolt.horizontal"; case .hotspot: "personalhotspot"; case .none: "wifi.slash"; case .unknown: "questionmark.circle" } }
}
extension MacRoute.Kind {
    var words: String { switch self { case .thunderbolt: Connection.Kind.thunderbolt.words; case .ethernet: Connection.Kind.ethernet.words; case .wifi: Connection.Kind.wifi.words; case .tailscale: "Tailscale"; case .other: Connection.Kind.unknown.words } }
    var symbol: String { switch self { case .thunderbolt: ConnectionPicture.symbol(.thunderbolt); case .ethernet: ConnectionPicture.symbol(.ethernet); case .wifi: ConnectionPicture.symbol(.wifi); case .tailscale: "network"; case .other: "questionmark.circle" } }
}
enum ConnectionWords {
    static func result(_ r: SpeedResult) -> String {
        let f = r.figures, none = say("Connection.result.notMeasured"), down = f.down.map { SpeedResult.rate($0, r.kind) } ?? none, up = f.up.map { SpeedResult.rate($0, r.kind) } ?? none
        if r.kind == .drive { return say("Connection.result.drive", down, up) }
        guard let t = f.roundTripMs.map({ ($0 < 10 ? "\(($0 * 10).rounded() / 10)" : "\(Int($0.rounded()))") + " ms" }) else { return r.kind == .mac ? say("Connection.result.mac.noTrip", down, up) : say("Connection.result.internet.noTrip", down, up) }
        return r.kind == .mac ? say("Connection.result.mac", down, up, t) : say("Connection.result.internet", down, up, t)
    }
    static let connection = say("Connection.connection"), unknown = say("Connection.unknown"), internet = say("Connection.internet"), drive = say("Connection.drive"), test = say("Connection.test"), testOne = say("Connection.testOne"), start = say("Connection.start"), anyway = say("Connection.anyway"), cancel = say("Connection.cancel"), testing = say("Connection.testing"), noTests = say("Connection.noTests"), asking = say("Connection.asking"), older = say("Connection.older")
    static let help = say("Connection.help"), runs = say("Connection.runs"), mac = say("Connection.mac"), from = say("Connection.from"), never = say("Connection.never"), unread = say("Connection.unread")
    static let screen = say("Connection.screen"), locked = say("Connection.locked"), charger = say("Connection.charger"), weak = say("Connection.weak"), restart = say("Connection.restart"), update = say("Connection.update"), restarts = say("Connection.restarts")
    static func fell(_ a: Int, _ b: Int) -> String { say("Connection.fell", a, b) }
    static let inUse = say("Connection.inUse")
    static func over(_ k: MacRoute.Kind) -> String { say("Connection.over", k.words) }
    /// What it went through: one word where both ends are alike, both where they are not.
    static func ends(_ r: SpeedResult) -> String? {
        if r.overTailscale == true { return MacRoute.Kind.tailscale.words }
        guard let a = r.here?.kind, let b = r.there?.kind, r.kind == .mac, a != b, a != .unknown, b != .unknown, b != .none else { return r.here?.kind.words }; return say("Connection.ends", a.words, b.words)
    }
    static func to(_ s: String) -> String { say("Connection.to", s) }
    static func since(_ s: String) -> String { say("Connection.since", s) }
}
extension MacsPicture {
    /// What can spoil work on this Mac is always said. The rest is only what is installed and when it last restarted.
    static func condition(_ c: MacCondition, _ now: Date) -> [Fact] {
        var f: [Fact] = []
        if c.screenLocked == true { f.append(.init(id: ConnectionWords.screen, value: ConnectionWords.locked, detail: c.since?["screen"].map { ConnectionWords.since(PanelWords.when($0, now: now)) }, level: .calm)) }
        if let w = c.weakCharge { f.append(.init(id: ConnectionWords.charger, value: ConnectionWords.weak, detail: ConnectionWords.fell(w.from, w.to), level: .fast)) }
        if let r = c.restartedAt { f.append(.init(id: ConnectionWords.restart, value: PanelWords.when(r, now: now), level: .calm)) }
        if let u = c.macUpdate { f.append(.init(id: ConnectionWords.update, value: Text.safe(u, max: 40), detail: ConnectionWords.restarts, level: .calm)) }
        return f
    }
}
struct ConnectionTile: View {
    let store: DashStore, picture: ConnectionPicture?
    var body: some View {
        Tile(ConnectionWords.connection) {
            if let p = picture {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: ConnectionPicture.symbol(p.kind)).foregroundStyle(PanelLook.quiet).frame(width: 20).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) { Text(p.title); if let d = p.detail { Text(d).font(PanelLook.note).foregroundStyle(PanelLook.quiet) } }
                }
                .accessibilityElement(children: .combine)
                if p.tests.isEmpty { TileNote(ConnectionWords.noTests) }
                ForEach(p.tests.prefix(3)) { t in
                    VStack(alignment: .leading, spacing: 1) { Text(t.title).font(PanelLook.note).foregroundStyle(PanelLook.quiet).lineLimit(1); Text(t.value).monospacedDigit(); Text(t.detail).font(PanelLook.note).foregroundStyle(PanelLook.quiet) }
                        .fixedSize(horizontal: false, vertical: true).accessibilityElement(children: .combine)
                }
            } else { TileNote(ConnectionWords.older) }
        } end: { SmallLink(ConnectionWords.test) { store.testSpeed(of: store.shownMac) }.help(ConnectionWords.help) }
    }
}
