import SwiftUI
import HelperCore
import struct SwiftUI.Text

struct VPNTab: View {
    @Environment(SettingsStore.self) private var store
    private var status: ProxyStatus? { store.me?.proxy }
    var body: some View {
        let target = store.aim, r = store.live[target.key("vpn-state")]
        AimedPage(about: .vpn) {
            if let id = target.far {
                RemoteVPN(id: id, r: r)
            } else if let r, let c = r["choices"], c != .null {
                if r["state"] == "not_set_up" { VPNPurpose() } else { VPNLiveNow(r: r) }
                // What goes through it is asked once there is a way through: the file first, then its apps and websites come in, Claude chosen.
                if r["state"] == "not_set_up" { VPNFirst().transition(.opacity) } else { ChosenCards(r: r).transition(.opacity) }
                if r["on"]?.bool == true { ChosenCheck(r: r).transition(.opacity) }
                Deeper { VPNChoices(live: r); VPNLeft(r: r); VPNTerms(r: r) }
            } else if let r { VPNLiveNow(r: r); VPNChoices(live: r); VPNExit(r: r); VPNApps(r: r) } else {
                VPNNow()
                VPNChoices()
                if status.map({ $0.state != .notConfigured }) == true { inUse }
                SitesCard()
            }
        }
        .moves(Motion.move, value: [r?["state"] == "not_set_up", r?["on"]?.bool == true])      // what belongs to it comes and goes with it, not in one frame
    }
    private var inUse: some View {
        SettingsCard {
            SettingsLine(SettingsWords.exit, status?.checkedAt.map { say("VPNTab.checked", When.ago($0)) } ?? SettingsWords.exitDetail, keys: ["vpn-check"], icon: { LineSymbol("globe") }) {
                ActButton(SettingsWords.checkExit, key: "vpn-check") { await store.run("vpn-check", "vpn", ["action": "status"]) }.disabled(status?.state != .on)
            }
            SettingsLine(SettingsWords.coveredApps, status.map { $0.covers.isEmpty ? SettingsWords.noCovered : SettingsWords.list($0.covers.map { HelperCore.Text.safe($0, max: 30) }) }, icon: { LineSymbol("app") }) { EmptyView() }
        }
    }
}
enum VPNWords {
    static func state(_ p: ProxyStatus) -> String {
        let by = p.provider.map { HelperCore.Text.safe($0, max: 40) }
        return switch p.state {
        case .on: SettingsWords.join(SettingsWords.on, by)
        case .starting: SettingsWords.join(PanelWords.connecting, by)
        case .failed: p.blockIfDown ? SettingsWords.vpnFailedOpen : SettingsWords.exitUnseen
        case .off: SettingsWords.join(SettingsWords.off, by)
        case .notConfigured: SettingsWords.vpnNotSetUp
        }
    }
}
/// Nothing is set up yet: the one thing to do first, and where it comes from.
private struct VPNFirst: View {
    var body: some View {
        SettingsCard {
            ImportLine(title: say("Settings.vpn.file.title"), detail: say("Settings.vpn.file.what"), isNew: true, isSafe: true, isMain: true, inOneStep: true) { _ in }
            VPNFileHelp()
        }
    }
}
struct VPNFileHelp: View {
    @State private var showsHow = false
    @Environment(\.showsDeeper) private var shows
    var body: some View {
        let open = showsHow || shows
        VStack(alignment: .leading, spacing: 0) {
            MoreLine(isOpen: open, FleetWords.how) { showsHow.toggle() }
            if open { Text(FleetWords.steps).font(PanelLook.note).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true).padding(.leading, SettingsLook.toText).padding(.trailing, SettingsLook.pad).padding(.bottom, 10).transition(.opacity) }
        }
    }
}
/// What the VPN will do for a person, before there is one: the chosen ones go through the shield, all else goes past it.
private struct VPNPurpose: View {
    @Environment(SettingsStore.self) private var store
    var body: some View {
        VStack(spacing: 12) {
            VPNPaths()
            VStack(spacing: 4) {
                Text(say("Settings.vpn.first.title")).font(.title2.weight(.semibold)).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                Text(say("Settings.vpn.first.what")).foregroundStyle(PanelLook.quiet).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 540)
            }
            if let p = store.problems[SettingsStore.key("vpn.on")] { ProblemNote(p) }
        }
        .frame(maxWidth: .infinity).padding(.vertical, 8)
    }
}
/// Two ways out of this Mac, drawn: Claude and a browser through the shield, another app straight on. Nothing in it can be pressed.
private struct VPNPaths: View {
    private struct Way: Shape { var y: [CGFloat]
        func path(in r: CGRect) -> Path { Path { p in p.move(to: .init(x: r.minX, y: y[0])); p.addCurve(to: .init(x: r.maxX, y: y[1]), control1: .init(x: r.midX, y: y[0]), control2: .init(x: r.midX, y: y[1])) } } }
    var body: some View {
        HStack(spacing: 8) {
            VStack(spacing: 12) {
                ProviderIcon(provider: .claude, size: 28)
                if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari") { Image(nsImage: NSWorkspace.shared.icon(forFile: u.path)).resizable().frame(width: 30, height: 30) } else { LineSymbol("globe").frame(width: 28, height: 28) }
                ProviderIcon(provider: .codex, size: 28).opacity(0.55)
            }
            ZStack {
                ForEach([[14, 34], [55, 34]] as [[CGFloat]], id: \.self) { y in Way(y: y).stroke(.tint, style: StrokeStyle(lineWidth: 1.5, lineCap: .round)) }
            }
            .frame(width: 60, height: 110)
            Image(part: .vpn).font(.system(size: 30, weight: .medium)).foregroundStyle(.tint).frame(width: 40, height: 110).offset(y: -21)
            Way(y: [34, 55]).stroke(.tint, style: StrokeStyle(lineWidth: 1.5, lineCap: .round)).frame(width: 60, height: 110)
            LineSymbol("globe").frame(width: 28, height: 110)
        }
        .overlay { Way(y: [96, 55]).stroke(.primary.opacity(0.3), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [3, 4])).padding(.leading, 36).padding(.trailing, 36) }
        .accessibilityHidden(true)
    }
}
/// On or off, first and largest.
struct VPNNow: View {
    @Environment(SettingsStore.self) private var store
    var body: some View {
        let s = store.me?.proxy, failed = s?.state == .failed, isOn = s?.state == .on || s?.state == .starting || failed, key = SettingsStore.key("vpn.on")
        VStack(alignment: .leading, spacing: 6) {
            NowHeader(failed ? Part.vpnProblem.name : s?.state == .on ? Part.vpn.name : Part.vpnOff.name, s.map { failed ? SettingsWords.vpnFailed : $0.state == .on ? SettingsWords.on : $0.state == .starting ? PanelWords.connecting : $0.state == .off ? SettingsWords.off : PanelWords.notSetUp } ?? SettingsWords.unknown,
                      s.map { $0.state == .on || $0.state == .starting ? SettingsWords.join($0.provider.map { HelperCore.Text.safe($0, max: 40) }, $0.exitIP == nil ? SettingsWords.exitUnseen : nil) : $0.state == .off ? $0.provider.map { HelperCore.Text.safe($0, max: 40) } ?? "" : VPNWords.state($0) } ?? "", level: failed ? (s?.blockIfDown == true ? .critical : .fast) : s?.state == .on ? .calm : .old) {
                HelperSwitch(SettingsWords.vpnScope, value: isOn) { await store.choose(["vpn.on": .bool($0)]) }.controlSize(.regular).disabled(s == nil || s?.state == .notConfigured)
            }
            if let p = store.problems[key] { ProblemNote(p) }
        }
    }
}
extension SettingsStore {
    /// One change for a new kind and the part it needs: the helper refuses either alone.
    func saveVPN(_ field: String, _ v: String, as kind: VPNKind?) async -> Bool { await choose([field: .string(v)].merging(kind.map { ["vpn.kind": .string($0.rawValue)] } ?? [:]) { $1 }, key: Self.key(field)) }
}
/// How this Mac reaches the VPN, whose traffic goes through it, and what happens when it drops. The set-up shows the same lines.
struct VPNChoices: View {
    var live: JSONValue? = nil
    @Environment(SettingsStore.self) private var store
    /// Picked here but not saved: a new kind is saved together with its server or file, because it does not work without one.
    @State private var picked: VPNKind?
    private var saved: VPNKind { store.field("vpn.kind")?.value?.string.flatMap(VPNKind.init) ?? .none }
    private var kind: VPNKind { picked ?? saved }
    private func pick(_ k: VPNKind) { if k == saved { picked = nil } else if k == .none { picked = nil; Task { await store.choose(["vpn.kind": "none"]) } } else { picked = k } }
    private func save(_ field: String, _ v: String) async { if await store.saveVPN(field, v, as: picked) { picked = nil } }
    var body: some View {
        SettingsCard(SettingsWords.connection) {
            if let f = store.field("vpn.kind") {
                SettingsLine(f.title, picked == nil ? f.what : SettingsWords.kindNotSaved(kind), level: picked == nil ? .calm : .fast, keys: [SettingsStore.key("vpn.kind")], icon: { LineSymbol("lock.shield") }) {
                    Picker(f.title, selection: Binding { kind } set: { pick($0) }) { ForEach(f.choices ?? [], id: \.title) { c in if let k = c.value.string.flatMap(VPNKind.init) { Text(HelperCore.Text.safe(c.title, max: 40)).tag(k) } } }.labelsHidden().fixedSize().disabled(!f.mayChange || store.running.contains(SettingsStore.key("vpn.kind")))
                }
            }
            switch kind {
            // The file is the first thing to do here, so it needs no kind chosen before it.
            case .none where live == nil || live?["state"] == "not_set_up": EmptyView()
            case .none, .wireguard: ImportLine(title: SettingsWords.connectionFile, detail: SettingsWords.importDetail, isNew: kind == .none || picked != nil, isSafe: live != nil, inOneStep: live?["choices"] != nil) { picked = nil } save: { await save("vpn.file", $0) }
            case .socks5, .http: ServerLine(isNew: picked != nil) { await save("vpn.server", $0) }; if picked == nil { ImportLine(title: SettingsWords.signInFile, detail: SettingsWords.signInFileDetail, isNew: false, isSafe: live != nil) { await save("vpn.file", $0) } }
            case .ssh:
                SettingsLine(SettingsWords.anotherMac, SettingsWords.macAwake, keys: [SettingsStore.key("vpn.server")], icon: { LineSymbol(Part.macs.name) }) {
                    let now = picked == nil ? store.field("vpn.server")?.value?.string ?? "" : ""
                    HelperMenu(SettingsWords.chooseMac, value: now, choices: (now.isEmpty || !store.peers.contains { $0.id == now } ? [(now, now.isEmpty ? SettingsWords.chooseMac : now)] : []) + store.peers.map { ($0.id, HelperCore.Text.safe($0.title, max: 40)) }) { await save("vpn.server", $0); return true }
                }
            }
        }
        if let live { if live["choices"].map({ $0 == .null }) ?? true { RouteCard(r: live) } else { SettingsCard(note: ChosenWords.whileAway) { FieldLine("vpn.if_down", symbol: "network.slash", title: SettingsWords.ifDrops) } } } else if saved != .none { SettingsCard { FieldLine("vpn.vendors"); FieldLine("vpn.if_down") } }
    }
}
/// Only a person can bring in a file, because it holds a key. The helper keeps it in the Keychain and gives back a name for it.
/// A helper that does not send the full VPN report yet would keep it in a plain file, so it is not offered one.
private struct ImportLine: View {
    let title: String, detail: String, isNew: Bool, isSafe: Bool
    var isMain = false
    /// Added, chosen and tried by the helper at once.
    var inOneStep = false, done: () -> Void = {}
    let save: (String) async -> Void
    @State private var answer: JSONValue?
    @Environment(SettingsStore.self) private var store
    private var name: String? { isNew ? nil : store.field("vpn.file")?.value?.string }
    var body: some View {
        SettingsLine(title, ChosenWords.file(answer) ?? name.map { inOneStep ? store.live["vpn-state"]?["file"]?.words("provider", max: 40) ?? HelperCore.Text.safe($0, max: 60) : HelperCore.Text.safe($0, max: 60) } ?? (isSafe ? detail : SettingsWords.importLater), level: ["silent", "refused"].contains(answer?["answer"]?.string) ? .fast : .calm, keys: ["vpn-import", SettingsStore.key("vpn.file")], icon: { LineSymbol(title == SettingsWords.signInFile ? "lock.document" : "doc.badge.gearshape") }) {
            HStack(spacing: 8) { if name != nil { DoneMark(SettingsWords.imported) }; if isSafe { ActButton(SettingsWords.importFile, key: "vpn-import", isMain: isMain) { await bringIn() } } }
        }
    }
    private func bringIn() async {
        guard let u = await FilePicker.file(message: SettingsWords.importMessage, prompt: SettingsWords.useFile), let a = await store.run("vpn-import", "vpn-import", await VPNImport.args(u).merging(inOneStep ? ["use": true] : [:]) { $1 }, reloads: inOneStep) else { return }
        if inOneStep { answer = a.data; done(); await store.look("vpn-state"); return }
        guard let n = a.data?["secret_file"]?.string else { return store.fail("vpn-import", Failure(.failed, SettingsWords.importUnclear, fix: SettingsWords.importAgain)) }
        await save(n)
    }
}
private struct ServerLine: View {
    let isNew: Bool, save: (String) async -> Void
    @Environment(SettingsStore.self) private var store
    @State private var text = ""
    @FocusState private var isHere: Bool
    private var now: String { isNew ? "" : store.field("vpn.server")?.value?.string ?? "" }
    private var problem: String? { text.isEmpty || isHere ? nil : VPNRules.problem(withAddress: text) }
    var body: some View {
        SettingsLine(SettingsWords.server, problem, level: problem == nil ? .calm : .fast, keys: [SettingsStore.key("vpn.server")], icon: { LineSymbol("server.rack") }) {
            TextField(SettingsWords.server, text: $text, prompt: Text(SettingsWords.serverExample)).labelsHidden().autocorrectionDisabled().frame(width: 210).focused($isHere).onSubmit(send)
        }
        .onAppear { text = now }.onChange(of: now) { if !isHere { text = now } }.onChange(of: isHere) { if !isHere { send() } }
    }
    private func send() { let t = text.trimmingCharacters(in: .whitespaces); if t != now, VPNRules.problem(withAddress: t) == nil { Task { await save(t) } } }
}
/// The sites behind the vendors, for the few who need another one.
private struct SitesCard: View {
    @Environment(SettingsStore.self) private var store
    @State private var isOpen = false
    @State private var new = ""
    private let key = "vpn-domains"
    private static let standard = ProxyConfig().domains
    @State private var asks = false
    private var saved: [String] { store.config?.proxy.domains ?? [] }
    var body: some View {
        if store.config != nil {
            SettingsCard {
                SettingsLine(SettingsWords.sites, SettingsWords.join(SettingsWords.siteCount(saved.count), SettingsWords.sitesDetail), keys: [key], icon: { LineSymbol("list.bullet") }) {
                    Button(isOpen ? SettingsWords.close : SettingsWords.edit) { Motion.run(Motion.move) { isOpen.toggle() } }
                }
                if isOpen {
                    ForEach(saved, id: \.self) { d in SettingsLine(d) { RemoveButton(name: d) { Task { await save(saved.filter { $0 != d }) } }.disabled(saved.count == 1) } }
                    HStack {
                        TextField(SettingsWords.addSite, text: $new, prompt: Text(SettingsWords.siteExample)).labelsHidden().autocorrectionDisabled().onSubmit(add)
                        Button(SettingsWords.add, action: add).disabled(VPNRules.domain(from: new) == nil)
                        if Set(saved) != Set(Self.standard) { Button(SettingsWords.restoreList) { asks = true } }
                    }
                    .padding(.horizontal, SettingsLook.pad).padding(.vertical, 6)
                }
            }
            .disabled(store.running.contains(key))
            .confirmationDialog(SettingsWords.replaceSites, isPresented: $asks) { Button(SettingsWords.replaceSitesButton) { Task { await save(Self.standard) } } } message: { Text(SettingsWords.replaceSitesBody) }
        }
    }
    /// What was typed stays until it is saved.
    private func add() { guard let d = VPNRules.domain(from: new) else { return }; Task { if saved.contains(d) { new = "" } else if await save(saved + [d]) { new = "" } } }
    @discardableResult private func save(_ d: [String]) async -> Bool { await store.run(key, "vpn", ["action": "configure", "domains": .array(d.map { .string($0) })]) != nil }
}
/// What `vpn-import` is sent for a file the person chose. macOS lets the app open it, because the person chose it here, but not the helper: so the app reads it and sends its bytes.
/// A file it cannot read, or one too large to be a VPN file, goes by its path, and the helper says what is wrong with it.
enum VPNImport {
    static let most = 65536
    static func args(_ u: URL) async -> [String: JSONValue] {
        let path = u.path(percentEncoded: false)
        guard let d = try? await AppModel.offMain({ try read(u) }) else { return ["path": .string(path)] }
        return ["content": .string(d.base64EncodedString()), "name": .string(u.lastPathComponent)]
    }
    /// At most one byte more than may be sent, so a larger file is known as one.
    static func read(_ u: URL) throws -> Data? {
        let h = try FileHandle(forReadingFrom: u); defer { try? h.close() }
        guard let d = try h.read(upToCount: most + 1), !d.isEmpty, d.count <= most else { return nil }
        return d
    }
}
