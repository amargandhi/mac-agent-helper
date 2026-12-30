import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// Tailscale on this Mac, in one line. Never a warning: it is a second way, and only for whoever wants one.
struct TailscaleLine: View {
    @Environment(SettingsStore.self) private var store
    var body: some View {
        if let t = store.me?.tailnet, let line = TailscaleSaid.line(t) {
            SettingsLine(say("Tailscale.title"), t.state == .on && t.copies < 2 ? nil : ConnectWords.plain(line), icon: { LineSymbol(Symbols.tailscale) }) {
                if let o = TailscaleApp.offer(t) { Button(say(o == .open ? "Tailscale.open" : "Tailscale.get")) { TailscaleApp.act(t) }.fixedSize() } else if t.state == .on { DoneMark(SettingsWords.on, isNews: false) }
            }
            .help(line)
        }
    }
}
/// For the menu of a Mac, this one too: until when it stays.
struct HereMenu: View {
    let mac: MacSnapshot?, id: String
    @Environment(SettingsStore.self) private var store
    private var key: String { "here/" + id }
    private func tell(_ args: [String: JSONValue]) { Task { if await store.run(key, "here", args.merging(id == store.config?.macID ? [:] : ["on": .string(id), "on_exact": true]) { a, _ in a }) != nil { store.clear(key) } } }
    var body: some View {
        Menu(say("Here.set")) {
            Section(say("Here.note")) { ForEach(HereSaid.choices(), id: \.self) { d in Button(When.at(d)) { tell(["action": "say", "until": .string(d.ISO8601Format())]) } } }
        }
        .disabled(store.running.contains(key))
        if let until = HereSaid.until(mac) { Text(until); Button(say("Here.end")) { tell(["action": "end"]) } }
    }
}
