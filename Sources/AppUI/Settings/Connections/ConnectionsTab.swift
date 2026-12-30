import AppKit
import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// How the Macs reach each other: the one thing that is wrong, if anything is, then the ways, each with its state and one next step, and iCloud by itself with what it carries and what it does not. How each Mac is reached now stands on Macs, once.
struct ConnectionsTab: View {
    @Environment(SettingsStore.self) private var store
    @Environment(SettingsNavigator.self) private var navigator
    /// Only the Macs whose word does not come through iCloud Drive. One that only lacks its key is named on the iCloud line, because everything else about it works.
    private var needs: [String: String] {
        guard let r = store.mailbox, r.on, [.ready, .waitingForMacs].contains(r.state) else { return [:] }
        return Dictionary(r.macs.filter { $0.state != .ready && $0.state != .needsKey }.map { ($0.id, ConnectWords.plain(ConnectWords.mail($0.state))) }) { $1 }
    }
    static func hasPeers(_ store: SettingsStore) -> Bool? { store.knowsPeers ? !store.peers.isEmpty : nil }

    var body: some View {
        SettingsPage {
            // What was switched on and cannot work until somebody does something, with the button for it.
            if let r = store.mailbox, r.on, r.isShut { SettingsCard { SettingsLine(ConnectWords.plain(ConnectWords.mail(r)), icon: { LineSymbol(Symbols.warning, .fast) }) { ICloudButton(r: r) } }.transition(.opacity) }
            SettingsCard(ConnectWords.ways) {
                if let added = Self.hasPeers(store) {
                    SettingsLine(ConnectWords.homeTitle, added ? ConnectWords.homeOn : ConnectWords.homeNone, icon: { LineSymbol("house") }) {
                        if added { DoneMark(SettingsWords.on, isNews: false) } else { Button(SettingsWords.findMacs) { navigator.tab = .macs; Task { await store.findMacs() } }.fixedSize() }
                    }
                } else if !store.isDown { WaitLine(SettingsWords.checkingHelper) }
                TailscaleLine().id(AppFind.tailscale)
                // What a Mac still needs before its status can be read, on a line of its own.
                ForEach(store.otherMacs.filter { needs[$0.id] != nil }) { m in SettingsLine(SettingsWords.mac(m.title), needs[m.id], icon: { MacIcon(m) }) { EmptyView() } }
            }
            // On its own: people look for iCloud by its name, and ask what is kept there.
            SettingsCard("iCloud") {
                MailLines()
                SettingsLine(say("Connect.icloud.does"), say("Connect.icloud.does.what"), icon: { LineSymbol("envelope") }) { EmptyView() }
                SettingsLine(say("Connect.icloud.not"), say("Connect.icloud.not.what"), icon: { LineSymbol("bubble.left.and.bubble.right") }) { EmptyView() }
            }.id(AppFind.iCloud)
            CarryCard()
        }
        .task(id: store.isWatched) { await store.watch("mailbox") }
        .task(id: store.isWatched) { await store.watch("carry") }
    }
}

extension SettingsStore {
    var mailbox: MailboxReport? { live["mailbox"].flatMap { try? Wire.decode(MailboxReport.self, from: $0) } }
    /// Notes are read here, so one that lies there is news. Off, or not known: it may be old.
    var readsNotes: Bool { mailbox?.on == true }
}
extension MailboxReport {
    /// iCloud Drive itself is out of reach.
    var isShut: Bool { state == .noDrive || state == .notAllowed }
}
private struct ICloudButton: View {
    let r: MailboxReport
    var body: some View { Button(ConnectWords.openICloud) { SystemSettings.open(r.state == .noDrive ? "com.apple.systempreferences.AppleIDSettings:icloud" : "com.apple.settings.PrivacySecurity.extension?Privacy_FilesAndFolders") }.fixedSize() }
}
/// Sealed notes in the owner's own iCloud Drive.
private struct MailLines: View {
    @Environment(SettingsStore.self) private var store
    @State private var asks = false
    private static let key = "mailbox", keyKey = "mailbox/key"
    var body: some View {
        let r = store.mailbox
        // Without iCloud Drive there is one thing to do. While it is on, that stands at the top of the page, and the row it is about has the same colour and its switch.
        let isShut = r?.isShut == true, isStuck = isShut && r?.on == true
        SettingsLine(ConnectWords.mail, [isStuck ? ConnectWords.mailAbout : r.map { $0.on ? ConnectWords.mail($0) : SettingsWords.off } ?? (store.isDown ? PanelWords.unknown : SettingsWords.checkingHelper), r.flatMap(ConnectWords.lacksKey)].compactMap(\.self).joined(separator: "\n"), keys: [Self.key, Self.keyKey], icon: { LineSymbol(isStuck ? "exclamationmark.icloud" : "icloud", isStuck ? .fast : .old) }) {
            HStack(spacing: 8) {
                if let r, isShut, !isStuck { ICloudButton(r: r) }
                if !isShut || isStuck {
                if r?.on == true, !isShut { MoreMenu(ConnectWords.mail) { Button(ConnectWords.newKey) { asks = true } } }
                HelperSwitch(ConnectWords.mail, value: r?.on == true) { on in
                    // Off is for every Mac as well: one that keeps writing notes nobody reads would be a surprise.
                    let ok = await store.run(Self.key, "mailbox", on ? ["action": "on", "every_mac": true] : ["action": "off", "on": "all"]) != nil
                    await store.look("mailbox"); if ok { store.clear(Self.key) }; return ok
                }
                .disabled(r == nil)
                }
            }
        }
        .help(ConnectWords.mailAbout)
        .confirmationDialog(ConnectWords.newKeyAsk, isPresented: $asks) { Button(ConnectWords.newKey) { Task { if await store.run(Self.keyKey, "mailbox", ["action": "new-key"]) != nil { store.clear(Self.keyKey) }; await store.look("mailbox") } } } message: { Text(ConnectWords.newKeyBody) }
    }
}

/// Saved chats of a Mac that is away go home through another one.
private struct CarryCard: View {
    @Environment(SettingsStore.self) private var store
    private static let key = "carry"
    private var report: CarryReport? { store.live["carry"].flatMap { try? Wire.decode(CarryReport.self, from: $0) } }
    private func tell(_ args: [String: JSONValue], key: String = key) async -> Bool {
        let ok = await store.run(key, "carry-set", args) != nil; if ok { store.clear(key) }; await store.look("carry"); return ok
    }
    /// The Mac that was chosen before, else one that is at home now.
    private func first(_ r: CarryReport) -> String? { r.through?.id ?? (r.choices.first { c in store.otherMacs.contains { $0.id == c.id && $0.state == .live } } ?? r.choices.first)?.id }
    var body: some View {
        if let r = report, !r.choices.isEmpty || !r.guests.isEmpty {
            SettingsCard {
                SettingsLine(ConnectWords.carry, [ConnectWords.plain(ConnectWords.carry(r)), ConnectWords.tries(r)].compactMap(\.self).joined(separator: "\n"), keys: [Self.key, "carry/through", "carry/send"], icon: { LineSymbol("shippingbox") }) {
                    HStack(spacing: 8) {
                    if r.plan.on {
                        if r.state == .left || r.state == .waiting && store.otherMacs.contains(where: { $0.id == r.through?.id && $0.state == .live }) { ActButton(ConnectWords.send, key: "carry/send") { _ = await tell(["action": "send"], key: "carry/send") } }
                        HelperMenu(ConnectWords.through, value: r.through?.id ?? "", choices: r.choices.map { ($0.id, SettingsWords.mac($0.title, max: 24)) }) { id in await tell(["action": "set", "through": .string(id)], key: "carry/through") }
                    }
                    HelperSwitch(ConnectWords.carry, value: r.plan.on) { on in await tell(["action": "set", "on_carry": .bool(on)].merging(on ? first(r).map { ["through": .string($0)] } ?? [:] : [:]) { $1 }) }.disabled(r.choices.isEmpty)
                    }
                }
                .help(ConnectWords.carryAbout)
                if r.plan.on, r.state == .sending { CarryBar(p: r.progress) { ActButton(ConnectWords.stop, key: "carry/send") { _ = await tell(["action": "stop"], key: "carry/send") } } }
                if r.plan.on, r.isSame == false { InfoNote(say("Carry.other_place", SettingsWords.mac(r.through?.title ?? ""))).padding(.leading, SettingsLook.toText).padding(.trailing, SettingsLook.pad).padding(.vertical, 8) }
            }
            if r.plan.on || !r.guests.isEmpty {
                Deeper {
                    SettingsCard {
                        if r.plan.on {
                            SettingsLine(ConnectWords.limit, keys: ["carry/limit"], icon: { LineSymbol("speedometer") }) {
                                HelperMenu(ConnectWords.limit, value: r.plan.limitMBps ?? 0, choices: Self.speeds(r.plan.limitMBps)) { v in await tell(["action": "set", "limit_mbps": v == 0 ? .null : .number(v)], key: "carry/limit") }
                            }
                        }
                        SettingsLine(ConnectWords.spool, keys: ["carry/spool"], icon: { LineSymbol("tray") }) {
                            HelperMenu(ConnectWords.spool, value: r.plan.spoolGB, choices: Set([1, 2, 5, 10, 25, r.plan.spoolGB]).sorted().map { ($0, $0.formatted(.number.locale(Figures.locale)) + " GB") }) { v in await tell(["action": "set", "spool_gb": .number(v)], key: "carry/spool") }
                        }
                    }
                    if !r.guests.isEmpty {
                        SettingsCard(ConnectWords.guests) {
                            ForEach(r.guests) { g in
                                SettingsLine(SettingsWords.mac(g.title), g.placed.files > 0 ? SettingsWords.join(SettingsWords.files(g.placed.files), g.lastAt.map { When.at($0) }) : nil, keys: ["carry/" + g.id], icon: { MacIcon(g.id, g.title) }) {
                                    HelperSwitch(SettingsWords.mac(g.title), value: g.on) { on in await tell(["action": "take", "mac": .string(g.id), "value": .bool(on)], key: "carry/" + g.id) }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    private static func speeds(_ now: Double?) -> [(Double, String)] {
        Set([1, 2, 5, 10, 25] + [now ?? 5]).sorted().map { ($0, Figures.bytes(Int64($0 * 1e6)) + "/s") } + [(0, ConnectWords.noLimit)]
    }
}
/// How far it is, moving with each file, and the way to stop it at its end.
private struct CarryBar<Stop: View>: View {
    let p: CarryProgress?
    @ViewBuilder let stop: Stop
    var body: some View {
        let done = p.map { $0.ofBytes > 0 ? min(1, Double($0.bytes) / Double($0.ofBytes)) : 0 } ?? 0
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                ProgressView(value: done).moves(Motion.move, value: done)
                if let p { Text("\(Figures.bytes(p.bytes)) / \(Figures.bytes(p.ofBytes))").font(PanelLook.note).foregroundStyle(PanelLook.quiet).monospacedDigit().fixedSize() }
            }
            .accessibilityElement(children: .combine).accessibilityLabel(ConnectWords.carry)
            stop
        }
        .padding(.leading, SettingsLook.toText).padding(.trailing, SettingsLook.pad).padding(.vertical, 8)
    }
}
