import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// How fast is the connection of a Mac, to the internet, to another Mac or to a drive? One line for each, with the last result and a way to measure it again.
struct SpeedTab: View {
    @Environment(SettingsStore.self) private var store
    @Environment(SettingsNavigator.self) private var navigator
    var body: some View {
        let macs = store.model.fleet?.macs ?? [], id = macs.contains { $0.id == navigator.mac } ? navigator.mac! : store.myID, mac = macs.first { $0.id == id }
        let picture = mac.flatMap { $0.state == .live ? ConnectionPicture($0, others: macs, now: Date()) : nil }
        SettingsPage {
            if macs.count > 1 {
                SettingsCard { SettingsLine(ConnectionWords.from, icon: { MacIcon(id, mac?.title ?? "") }) { Picker(ConnectionWords.mac, selection: Binding { id } set: { navigator.mac = $0; store.speedAsked = nil }) { ForEach(macs) { Text(HelperCore.Text.safe($0.title, max: 40)).tag($0.id) } }.labelsHidden().fixedSize().disabled(store.running.contains(SettingsStore.speedKey)) } }
            }
            if let p = picture {
                SettingsCard(ConnectionWords.connection) { SettingsLine(p.title, p.detail, icon: { LineSymbol(ConnectionPicture.symbol(p.kind)) }) { EmptyView() } }
                SettingsCard(ConnectionWords.test) { ForEach(p.choices) { SpeedLine(mac: id, choice: $0, last: p.tests.last(about: $0.id), drives: mac?.drives ?? [], past: store.speedPast[id]?.about($0.id) ?? [], routes: store.speedRoutes[id]?.routes(to: $0) ?? []).id("\(id)/\($0.id)") } }
                    .task(id: "\(id) \(p.tests.first?.id ?? "")") { async let routes: Void = store.readSpeedRoutes(id); await store.readPastSpeeds(id); await routes }
            } else { SettingsCard { SettingsLine(ConnectionWords.unknown, mac?.state == .live ? ConnectionWords.older : ConnectionWords.unread, icon: { LineSymbol("wifi.slash") }) { EmptyView() } } }
        }
    }
}
private struct SpeedLine: View {
    let mac: String, choice: ConnectionPicture.Choice, last: ConnectionPicture.Test?, drives: [DriveInfo], past: [SpeedResult], routes: [MacRoute]
    @Environment(SettingsStore.self) private var store
    var body: some View {
        let asked = store.speedAsked.flatMap { $0.mac == mac && $0.choice.id == choice.id ? $0 : nil }, used = routes.count > 1 ? routes.first(where: \.inUse) : nil, isBusy = store.running.contains(SettingsStore.speedKey)
        VStack(alignment: .leading, spacing: 0) {      // one part of the card, so no hairline cuts the question from what it is about
        // The line itself is about the way in use, and the others stand under it. With only one there is nothing to tell apart.
        SpeedHead(choice.title, used.map { $0.last.map { ConnectionPicture.test($0, Date()) } } ?? last, isTesting: asked?.isTesting == true && asked?.route == nil, icon: {
            switch choice.kind {
            case "internet": LineSymbol("globe")
            case "mac": MacIcon(choice.to ?? "", choice.title)
            default: LineSymbol(drives.first { $0.id == choice.to }.map(\.kindSymbol) ?? Symbols.externalDrive)
            }
        }) {
            let past = used.map { u in past.filter { $0.route == u.kind } } ?? past; if past.count > 1 { PastSpeeds(all: past) }
            if asked == nil { Button(ConnectionWords.testOne) { Task { await store.askSpeed(mac, choice) } }.disabled(isBusy).accessibilityLabel("\(ConnectionWords.testOne), \(choice.title)") }
        }
        if routes.count > 1 {
            ForEach(routes) { r in
                SpeedRouteLine(route: r, isTesting: asked?.isTesting == true && asked?.route == r.kind) {
                    if asked == nil, !r.inUse, r.kind.isLocal { Button(ConnectionWords.testOne) { Task { await store.askSpeed(mac, choice, over: r.kind) } }.disabled(isBusy).accessibilityLabel("\(ConnectionWords.testOne), \(choice.title), \(r.kind.words)") }
                }
            }
        }
        // What it will use is said before it starts, and a phone's data only by a button that says so.
        if let a = asked {
            // Under the name, and its buttons where the one was that asked for it.
            VStack(alignment: .leading, spacing: 4) {
                VStack(alignment: .leading, spacing: 6) {
                if let f = store.problems[SettingsStore.speedKey] { ProblemNote(f) }
                Text(a.plan.map(\.words) ?? ConnectionWords.asking).font(PanelLook.note).foregroundStyle(a.plan?.refused == nil ? PanelLook.quiet : Look.warnText).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, SettingsLook.toText).padding(.trailing, SettingsLook.pad)
                CardFoot {
                    Button(ConnectionWords.cancel) { Task { await store.cancelSpeed() } }.keyboardShortcut(.cancelAction).disabled(a.isStopping)
                    ActButton(a.plan?.refused == nil ? ConnectionWords.start : ConnectionWords.anyway, key: SettingsStore.speedKey, isMain: a.plan?.refused == nil) { await store.startSpeed() }.disabled(a.plan == nil)
                }
            }
        }
        }
    }
}
/// One of several ways to the same Mac: what it is, whether it is the one in use, and its last speed. The figures of the one in use stand in the line above.
private struct SpeedRouteLine<Control: View>: View {
    let route: MacRoute, isTesting: Bool, control: Control
    init(route: MacRoute, isTesting: Bool, @ViewBuilder control: () -> Control) { self.route = route; self.isTesting = isTesting; self.control = control() }
    var body: some View {
        let last = route.last.map { ConnectionPicture.test($0, Date()) }
        HStack(spacing: 8) {
            Image(systemName: route.kind.symbol).foregroundStyle(PanelLook.quiet).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) { Text(route.kind.words); if route.inUse { Text(ConnectionWords.inUse).foregroundStyle(PanelLook.quiet) } }
                if !route.inUse { Text(isTesting ? ConnectionWords.testing : last.map { PanelWords.join([$0.value, $0.when, $0.limit]) } ?? ConnectionWords.never).font(PanelLook.note).foregroundStyle(PanelLook.quiet).monospacedDigit().fixedSize(horizontal: false, vertical: true) }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 12); control
        }
        .padding(.leading, SettingsLook.toText).padding(.trailing, SettingsLook.pad).padding(.vertical, 3)
    }
}
private extension [MacRoutes] { func routes(to c: ConnectionPicture.Choice) -> [MacRoute] { c.kind == "mac" ? first { $0.to == c.to }?.routes ?? [] : [] } }
private extension DriveInfo {
    var kindSymbol: String { switch kind { case .internal: Symbols.internalDrive; case .external: medium == .hdd ? Symbols.hardDisk : Symbols.externalDrive; case .network: Symbols.networkDrive } }
}
extension [ConnectionPicture.Test] { func last(about id: String) -> Element? { first { $0.about == id } } }
extension [SpeedResult] {
    /// Oldest first, as many as a small picture can show.
    func about(_ id: String) -> [SpeedResult] { filter { r in (r.to.map { "\(r.kind.rawValue)/\($0)" } ?? r.kind.rawValue) == id }.sorted { $0.at < $1.at }.suffix(PastSpeeds.most) }
}
extension SpeedPlan {
    /// In the reader's language where the helper sent codes this app has words for.
    var words: String {
        let own = said?.map { $0.words() } ?? [], whole = own.isEmpty || own.contains(nil) ? text : Beside.sentences(own)
        return Beside.sentences([refusedSaid?.words() ?? refused, whole, route.flatMap { own.isEmpty || own.contains(nil) || $0 == .other ? nil : ConnectionWords.over($0) }])
    }
}

/// The last tests of one thing beside each other, oldest first. Each has a column for what came in and one for what went out, from zero, so two of them can be compared by eye.
struct PastSpeeds: View {
    static let most = 12
    let all: [SpeedResult]
    var body: some View {
        let top = all.flatMap { [$0.figures.down ?? 0, $0.figures.up ?? 0] }.max() ?? 0
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(all) { r in HStack(alignment: .bottom, spacing: 1) { column(r.figures.down, top, Look.blue); column(r.figures.up, top, Look.blue.opacity(0.45)) }.help("\(PanelWords.when(r.at, now: Date())): \(ConnectionWords.result(r))") }
        }
        .frame(height: 28, alignment: .bottom)
        .accessibilityElement(children: .ignore).accessibilityLabel(all.map { "\(PanelWords.when($0.at, now: Date())): \(ConnectionWords.result($0))" }.joined(separator: ". "))
    }
    /// What was not measured leaves its place empty.
    @ViewBuilder private func column(_ v: Double?, _ top: Double, _ c: Color) -> some View { UnevenRoundedRectangle(topLeadingRadius: 1.5, topTrailingRadius: 1.5).fill(v == nil ? .clear : c).frame(width: 4, height: top > 0 ? max(1, 28 * (v ?? 0) / top) : 1) }
}

struct SpeedAsked: Equatable {
    var mac: String, choice: ConnectionPicture.Choice, route: MacRoute.Kind? = nil, plan: SpeedPlan? = nil, isTesting = false, isStopping = false
    func isSame(_ o: SpeedAsked?) -> Bool { mac == o?.mac && choice == o?.choice && route == o?.route }
    func args(me: String) -> [String: JSONValue] { var o: [String: JSONValue] = ["kind": .string(choice.kind)]; o["to"] = choice.to.map { .string($0) }; o["route"] = route.map { .string($0.rawValue) }; if mac != me { o["on"] = .string(mac) }; return o }
}
extension SettingsStore {
    static let speedKey = "speed"
    /// Asks what a test would use. Nothing is measured yet.
    func askSpeed(_ mac: String, _ c: ConnectionPicture.Choice, over route: MacRoute.Kind? = nil) async {
        let a = SpeedAsked(mac: mac, choice: c, route: route); speedAsked = a
        if model.isPreview, c.kind == "mac" {
            let k = route ?? PreviewData.speedRoutes(mac).first { $0.to == c.to }?.routes.first(where: \.inUse)?.kind; speedAsked?.plan = SpeedPlan(kind: .mac, seconds: 10, maxBytes: 2 * SpeedCaps.macBytes(over: k), text: "")
            speedAsked?.plan?.said = [Said("speed.plan.mac", .bytes(SpeedCaps.macBytes(over: k)), .text(c.to ?? ""), .count(10))]; speedAsked?.plan?.route = k; return
        }
        if model.isPreview { speedAsked?.plan = SpeedPlan(kind: .internet, seconds: 12, maxBytes: nil, text: "Uses as much internet as it can for 12 seconds. The last test used 875 MB."); speedAsked?.plan?.said = [Said("speed.plan.internet", .count(12)), Said("speed.plan.last", .bytes(874_960_880))]; return }
        let r = await run(Self.speedKey, "speed", a.args(me: myID).merging(["plan": true]) { $1 }, reloads: false); guard a.isSame(speedAsked) else { return }
        speedAsked?.plan = r?.data.flatMap { try? Wire.decode(SpeedPlan.self, from: $0) }
    }
    func startSpeed() async {
        guard let a = speedAsked, let p = a.plan else { return }; var q = a.args(me: myID); if p.refused != nil { q["hotspot"] = true }
        speedAsked?.isTesting = true; let done = await run(Self.speedKey, "speed-test", q) != nil; guard a.isSame(speedAsked) else { return }
        let stopped = speedAsked?.isStopping == true; speedAsked?.isTesting = false; speedAsked?.isStopping = false
        if stopped { clear(Self.speedKey) }; if done || stopped { speedAsked = nil }
    }
    /// Before it starts this only closes the question. A test that runs is stopped, and the question closes when it has ended.
    func cancelSpeed() async {
        guard let a = speedAsked, a.isTesting else { speedAsked = nil; return }; guard !a.isStopping else { return }
        speedAsked?.isStopping = true; var q: [String: JSONValue] = ["stop": true]; if a.mac != myID { q["on"] = .string(a.mac) }
        if (try? await ask("speed-test", q)) == nil { speedAsked?.isStopping = false }
    }
    /// Which ways lead to the other Macs, asked when the page opens and after a test. The helper decides all of it.
    func readSpeedRoutes(_ mac: String) async {
        if model.isPreview { speedRoutes[mac] = PreviewData.speedRoutes(mac); return }
        var q: [String: JSONValue] = ["routes": true]; if mac != myID { q["on"] = .string(mac) }
        if let d = try? await ask("speed", q).data, let all = try? Wire.decode([MacRoutes].self, from: d) { speedRoutes[mac] = all }
    }
    /// What the pictures show. It stays as it was when that Mac does not answer.
    func readPastSpeeds(_ mac: String) async {
        if model.isPreview { speedPast[mac] = PreviewData.pastSpeeds(mac); return }
        var q: [String: JSONValue] = ["limit": 100]; if mac != myID { q["on"] = .string(mac) }
        if let d = try? await ask("speed", q).data, let all = try? Wire.decode([SpeedResult].self, from: d) { speedPast[mac] = all }
    }
}
