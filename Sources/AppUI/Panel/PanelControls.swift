import SwiftUI

/// The footer: the way to the window, then what is on, the settings and everything else. Every picture has a target of 28.
struct PanelControls: View {
    let store: PanelStore
    var body: some View {
        let p = store.controlsPart
        VStack(alignment: .leading, spacing: store.isShort ? 4 : 8) {
            // A graph can be the list itself, and the button that adds one can be gone: what went wrong with them is said here, whichever is there.
            ForEach(["graph", "awake", "vpn", "sync"] + (store.alertPart.alert == nil ? ["open"] : []), id: \.self) { PanelProblem(store: store, row: $0).padding(.horizontal, PanelLook.pad) }
            PanelUpdateLine(store: store)
            ViewThatFits(in: .horizontal) {
                bar(p, tight: false, showTimer: true)
                bar(p, tight: true, showTimer: true)
                bar(p, tight: true, showTimer: false)
            }
        }
        .padding(.horizontal, PanelLook.inset).padding(.vertical, store.isShort ? 5 : 8)
        .overlay(alignment: .top) { Rectangle().fill(.primary.opacity(0.12)).frame(height: 1).padding(.horizontal, PanelLook.edge) }
    }
    private func bar(_ p: PanelPicture.ControlsPart, tight: Bool, showTimer: Bool) -> some View {
        HStack(spacing: tight ? 0 : 4) {
            // The one thing most people come for next, so it is the only one with a ground of its own. Its edge stands under the edge of the list.
            PanelRow(store: store, stop: .window) { Text(PanelWords.openWindow).font(.system(size: 13, weight: .medium)).lineLimit(1).fixedSize().padding(.horizontal, tight ? 10 : 12).frame(minHeight: 28).background(.primary.opacity(0.1), in: .rect(cornerRadius: PanelLook.corner)) }
                .fixedSize().help("\(PanelWords.openWindow) ⌘D").padding(.leading, PanelLook.pad)
            Spacer(minLength: tight ? 4 : 0)
            ForEach(store.switches, id: \.self) { s in PanelSwitch(store: store, stop: s, control: s == .awake ? p.awake : s == .vpn ? p.vpn : p.sync, isBusy: store.actions.busy.contains(s == .awake ? "awake" : s == .vpn ? "vpn" : "sync"), tight: tight, showTimer: showTimer) }
            if !store.isInert { refresh }
            PanelFootButton(store: store, stop: .settings, name: PanelWords.settings, help: "\(PanelWords.settings) ⌘,") { Image(systemName: Symbols.settings).font(.system(size: 14)) }.fixedSize()
            PanelFootButton(store: store, stop: .more, name: PanelWords.more) { Image(systemName: Symbols.more).font(.system(size: 14, weight: .medium)) }.fixedSize()
            // In plain sight, as the last thing: the owner looked for it and did not find it in the menu of the three dots.
            PanelFootButton(store: store, stop: .quit, name: PanelWords.quit, help: "\(PanelWords.quit) ⌘Q") { Text(PanelWords.quitShort).font(.system(size: 13)).lineLimit(1).fixedSize().padding(.leading, tight ? 4 : 6).padding(.trailing, PanelLook.pad) }.fixedSize()      // its last letter stands under the figures
        }
    }
}
extension PanelControls {
    /// Beside the settings, as the other things that are done to the panel as a whole. While it reads, it turns, and readings that may be old say so over the footer.
    fileprivate var refresh: some View {
        let busy = store.refreshingUsage, label = say("Panel.refreshUsage")
        return PanelFootButton(store: store, stop: .refreshUsage, name: busy ? say("Panel.refreshingUsage") : label, help: PanelWords.join(["\(label) ⌘R", store.model.usageRefreshNote])) {
            Group { if busy { ProgressView().controlSize(.mini) } else { Image(systemName: Symbols.refresh).font(.system(size: 14, weight: .medium)) } }
        }
        .fixedSize().disabled(busy)
    }
}
/// A picture that answers under the pointer, at a press and for the keys. A menu opens under it.
struct PanelFootButton<Icon: View>: View {
    let store: PanelStore, stop: PanelStop, name: String; var help: String?
    @ViewBuilder let icon: Icon
    var body: some View {
        PanelRow(store: store, stop: stop) { icon.foregroundStyle(PanelLook.quiet).frame(minWidth: 28, minHeight: 28) }
            .help(help ?? name).onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { store.places[stop] = $0 }.accessibilityLabel(name)
    }
}
/// Keep awake, the VPN or sync, while it is on, has failed or was asked for. What it does now is its tooltip; a timer says how long.
struct PanelSwitch: View {
    let store: PanelStore, stop: PanelStop, control: PanelPicture.Control, isBusy: Bool
    var tight = false, showTimer = true
    var body: some View {
        let timer = showTimer ? control.timer : nil
        PanelFootButton(store: store, stop: stop, name: name, help: PanelWords.join([name, control.state]) + (control.help.isEmpty ? "" : "\n" + control.help)) {
            HStack(spacing: tight ? 4 : 5) {
                if stop == .awake { AwakeEye(isOpen: control.isOn, inks: control.level >= .fast ? nil : (PanelLook.on, PanelLook.quiet)).frame(width: 18, height: 18) } else { Image(part: control.part).font(.system(size: 14)) }
                if let t = timer { Text(t).font(PanelLook.second).foregroundStyle(PanelLook.quiet).monospacedDigit().lineLimit(1).fixedSize() }
            }
            .foregroundStyle(tint).padding(.horizontal, timer == nil ? 0 : tight ? 4 : 6)
        }
        .fixedSize().disabled(isBusy).opacity(isBusy ? 0.5 : 1).accessibilityValue(PanelWords.join([isBusy ? PanelWords.busyNow : control.state, control.help]))
    }
    private var name: String { stop == .awake ? PanelWords.keepAwake : control.title }
    private var tint: AnyShapeStyle { control.level >= .fast ? AnyShapeStyle(Look.warnText) : control.isOn ? AnyShapeStyle(PanelLook.on) : AnyShapeStyle(PanelLook.quiet) }
}
