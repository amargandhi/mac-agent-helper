import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// Shows its own progress in place, and cannot be pressed twice.
struct ActButton: View {
    let title: String, key: String, spoken: String?, isMain: Bool, action: () async -> Void
    @Environment(SettingsStore.self) private var store
    init(_ title: String, key: String, spoken: String? = nil, isMain: Bool = false, action: @escaping () async -> Void) { self.title = title; self.key = key; self.spoken = spoken; self.isMain = isMain; self.action = action }
    var body: some View {
        let isBusy = store.running.contains(key)
        Group { if isMain { button(isBusy).buttonStyle(.borderedProminent) } else { button(isBusy).buttonStyle(.bordered) } }
            .disabled(isBusy).fixedSize().accessibilityLabel(spoken ?? title).accessibilityValue(isBusy ? SettingsWords.running : "")
    }
    private func button(_ isBusy: Bool) -> some View {
        Button { Task { await action() } } label: { Text(title).opacity(isBusy ? 0 : 1).overlay { if isBusy { ProgressView().controlSize(.mini) } } }
    }
}
/// A choice on its way to the helper: seen at once, and gone if the helper says no. One made before the answer is not lost: it goes next, and the last one holds.
@MainActor @Observable final class OnItsWay<Value: Equatable> {
    private(set) var wanted: Value?
    @ObservationIgnored private var isSending = false
    /// `now`: what the helper has. Returns the work, for a test to wait for.
    @discardableResult func pick(_ v: Value, now: Value?, _ change: @escaping (Value) async -> Bool) -> Task<Void, Never>? {
        guard (wanted ?? now) != v else { return nil }
        wanted = v; guard !isSending else { return nil }; isSending = true
        return Task { while let w = wanted { _ = await change(w); if wanted == w { break } }; wanted = nil; isSending = false }
    }
}
/// A switch whose truth lives in the helper. It goes back if the helper says no.
struct HelperSwitch: View {
    let title: String, value: Bool, change: (Bool) async -> Bool
    @State private var sent = OnItsWay<Bool>()
    init(_ title: String, value: Bool, change: @escaping (Bool) async -> Bool) { self.title = title; self.value = value; self.change = change }
    var body: some View {
        Toggle(title, isOn: Binding { sent.wanted ?? value } set: { w in Motion.run(Motion.flip) { _ = sent.pick(w, now: value, change) } })
        .toggleStyle(.switch).labelsHidden().controlSize(.small)
    }
}
/// A menu of fixed choices whose truth lives in the helper.
struct HelperMenu<Value: Hashable>: View {
    let title: String, value: Value, choices: [(Value, String)], change: (Value) async -> Bool
    @State private var sent = OnItsWay<Value>()
    init(_ title: String, value: Value, choices: [(Value, String)], change: @escaping (Value) async -> Bool) { self.title = title; self.value = value; self.choices = choices; self.change = change }
    var body: some View {
        Picker(title, selection: Binding { sent.wanted ?? value } set: { sent.pick($0, now: value, change) }) { ForEach(choices, id: \.0) { Text($0.1).tag($0.0) } }
        .labelsHidden().fixedSize()
    }
}
enum Choices {
    /// Always includes the current value, so a setting made elsewhere is shown and not silently changed.
    static func of(_ list: [Int], and now: Int, _ words: (Int) -> String) -> [(Int, String)] { Set(list + [now]).sorted().map { ($0, words($0)) } }
}
/// One of several choices, as a whole line that can be pressed.
struct ChoiceLine: View {
    let title: String, detail: String?, isOn: Bool, isSome: Bool, isBusy: Bool, action: () -> Void
    @State private var isUnder = false
    @Environment(\.isEnabled) private var isEnabled
    init(_ title: String, _ detail: String? = nil, isOn: Bool, isSome: Bool = false, isBusy: Bool = false, action: @escaping () -> Void) { self.title = title; self.detail = detail; self.isOn = isOn; self.isSome = isSome; self.isBusy = isBusy; self.action = action }
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ZStack {
                    if isBusy { ProgressView().controlSize(.mini) }
                    else { Image(systemName: isSome ? "minus.circle.fill" : isOn ? "largecircle.fill.circle" : "circle").font(.system(size: 15)).foregroundStyle(isOn || isSome ? AnyShapeStyle(.tint) : AnyShapeStyle(PanelLook.quiet)).contentTransition(.symbolEffect(.replace)) }
                }
                .frame(width: PanelLook.icon)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(PanelLook.name)
                    if let detail { Text(detail).font(PanelLook.note).foregroundStyle(PanelLook.quiet).monospacedDigit().fixedSize(horizontal: false, vertical: true) }
                }
                Spacer(minLength: 0)
            }
            .frame(minHeight: 30).padding(.horizontal, SettingsLook.pad - 5).padding(.vertical, 6).opacity(isEnabled ? 1 : 0.55)
        }
        .buttonStyle(PanelRowStyle(isUnder: isUnder && isEnabled, isChosen: false)).onHover { isUnder = $0 }.padding(.horizontal, 5)
        .accessibilityLabel(SettingsWords.join(title, detail)).accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityValue(isBusy ? SettingsWords.running : isSome ? FleetWords.different : "")
    }
}
/// A menu behind "…", for what is done rarely.
struct MoreMenu<Content: View>: View {
    let name: String, content: Content
    init(_ name: String, @ViewBuilder content: () -> Content) { self.name = name; self.content = content() }
    var body: some View { Menu { content } label: { Image(systemName: Symbols.more).frame(width: 28, height: 28).contentShape(.rect) }.menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden).fixedSize().accessibilityLabel(SettingsWords.more(name)).help(SettingsWords.more) }
}
struct RemoveButton: View {
    let name: String, action: () -> Void
    var body: some View { Button(action: action) { Image(systemName: Symbols.remove).frame(width: 28, height: 28).contentShape(.rect) }.buttonStyle(.borderless).accessibilityLabel("\(SettingsWords.remove) \(name)").help(SettingsWords.remove) }
}
/// A button by name that copies at once. It says so in its own place for two seconds, and is as wide as the longer of its words.
struct CopyTextButton: View {
    let title: String, text: String
    @State private var copied = false
    @State private var failed = false
    var body: some View {
        HStack(spacing: 8) {
            if failed { Text(SettingsWords.copyFailed).font(PanelLook.note).foregroundStyle(PanelLook.text(.fast)) }
            Button { NSPasteboard.general.clearContents(); let ok = NSPasteboard.general.setString(text, forType: .string); failed = !ok; Motion.run(Motion.quick) { copied = ok }; if ok { AccessibilityNotification.Announcement(SettingsWords.copied).post() } } label: {
                ZStack { Text(title).opacity(copied ? 0 : 1); Label(SettingsWords.copied, systemImage: Symbols.chosen).opacity(copied ? 1 : 0).accessibilityHidden(!copied) }
            }
            .fixedSize().task(id: copied) { guard copied else { return }; try? await Task.sleep(for: .seconds(2)); if !Task.isCancelled { Motion.run(Motion.quick) { copied = false } } }
        }
    }
}
struct CopyButton: View {
    let text: String
    @State private var copied = false
    @State private var failed = false
    var body: some View {
        if failed { Text(SettingsWords.copyFailed).font(PanelLook.note).foregroundStyle(PanelLook.text(.fast)) }
        Button { NSPasteboard.general.clearContents(); copied = NSPasteboard.general.setString(text, forType: .string); failed = !copied } label: { Image(systemName: copied ? Symbols.chosen : Symbols.copy).contentTransition(.symbolEffect(.replace)).frame(width: 28, height: 28).contentShape(.rect) }
            .buttonStyle(.borderless).accessibilityLabel(copied ? SettingsWords.copied : SettingsWords.copy).help(SettingsWords.copy)
            .task(id: copied) { guard copied else { return }; try? await Task.sleep(for: .seconds(2)); copied = false }
    }
}
