import SwiftUI
import HelperCore
import struct SwiftUI.Text

// Linking Macs through iCloud, as the set-up and the Macs page show it. Design: the project’s own notes, "Screens".
// The helper's `links` answer is kept in `SettingsStore.live`, like the other reports a page watches.

extension SettingsStore {
    /// The newest `links` answer. nil: not read yet, the helper did not answer, or it is older than linking.
    var links: LinkStatus? { live[Self.linksVerb].flatMap { try? Wire.decode(LinkStatus.self, from: $0) } }
    nonisolated static let linksVerb = "links"
    /// Removes a Mac, lets it in again, or trusts its new key. nil when it worked. The helper's own sentence comes back as `said` when it has one.
    func link(_ verb: String, mac: String) async -> Failure? {
        guard !model.isPreview else { return nil }
        do {
            let a = try await model.reply(to: model.request(verb, ["mac": .string(mac)]), timeout: AppModel.patience(verb))
            await look(Self.linksVerb); Task { await model.refreshAfterChange() }
            if let e = a.error { return LinkWords.failure(e, a.data) }
            if a.outcome == .notDone { return Failure(.failed, LinkWords.said(a.data) ?? (a.text.isEmpty ? SettingsWords.notDone : HelperCore.Text.safe(a.text, max: 300))) }
            return nil
        } catch { return Self.failure(error) }
    }
}
enum LinkLook {
    /// Ready is the only state that is good. Unknown is never shown as ready.
    static func level(_ s: LinkMac.State) -> PanelPicture.Level {
        switch s { case .ready, .joining: .calm; case .needsRemoteLogin, .away: .fast; case .keyChanged, .badCard: .critical; case .removed, .unknown: .old }
    }
    static func symbol(_ s: LinkMac.State) -> String {
        switch s {
        case .ready: Symbols.confirmed; case .joining: "arrow.triangle.2.circlepath"; case .needsRemoteLogin: "lock"; case .away: "moon.zzz"
        case .keyChanged: "key"; case .badCard: Symbols.warning; case .removed: "minus.circle"; case .unknown: "questionmark.circle"
        }
    }
    static func level(_ f: LinkStatus.Folder) -> PanelPicture.Level { switch f { case .denied, .noICloud: .critical; case .off, .missing: .fast; case .ok, .unknown: .old } }
    /// The Mac's own picture when its model is known.
    @MainActor static func icon(_ m: LinkMac) -> some View { MacIcon(m.macID, m.title, code: m.modelCode) }
}
/// A Mac's state as a small badge: a mark and the words. The mark is only decoration, so VoiceOver reads the words.
struct LinkBadge: View {
    let state: LinkMac.State
    /// Joining, but waiting for the owner to allow it.
    var waiting = false
    private var words: String { waiting ? LinkWords.waiting : LinkWords.state(state) }
    var body: some View {
        let level = LinkLook.level(state)
        Label { Text(words).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: LinkLook.symbol(state)).foregroundStyle(level == .old ? AnyShapeStyle(PanelLook.quiet) : PanelLook.fill(level)) }
            .font(PanelLook.note).foregroundStyle(PanelLook.text(level)).labelStyle(.titleAndIcon)
            .accessibilityElement(children: .ignore).accessibilityLabel(words)
    }
}
/// One Mac found through its card, with its state. Set-up shows only that; the Macs page adds what can be done about it.
struct LinkMacLine: View {
    let mac: LinkMac, acts: Bool
    @Environment(SettingsStore.self) private var store
    @State private var busy: String?
    @State private var problem: Failure?
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                LinkLook.icon(mac).frame(width: PanelLook.icon).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) { Text(SettingsWords.mac(mac.title)).font(PanelLook.name).lineLimit(2); LinkBadge(state: mac.state, waiting: mac.isWaiting) }
                    .accessibilityElement(children: .combine)
                Spacer(minLength: 12)
                if acts { actions }
            }
            .frame(minHeight: 30)
            if let problem { ProblemNote(problem).padding(.leading, PanelLook.icon + 10) }
        }
        .padding(.horizontal, SettingsLook.pad).padding(.vertical, 6)
        .help(mac.why.map { HelperCore.Text.safe($0, max: 200) } ?? "")      // the helper's own sentence, for whoever looks closer
    }
    @ViewBuilder private var actions: some View {
        HStack(spacing: 8) {
            switch mac.state {
            case .joining where mac.isWaiting: act(LinkWords.allow, "link-readd", spoken: LinkWords.allowVoice(mac.title), isMain: true); act(LinkWords.remove, "link-remove", spoken: LinkWords.removeVoice(mac.title))
            case .removed: act(LinkWords.readd, "link-readd", spoken: LinkWords.readdVoice(mac.title), isMain: true)
            case .keyChanged: act(LinkWords.remove, "link-remove", spoken: LinkWords.removeVoice(mac.title)); act(LinkWords.trust, "link-readd", spoken: LinkWords.trustVoice(mac.title))
            default: act(LinkWords.remove, "link-remove", spoken: LinkWords.removeVoice(mac.title))
            }
        }
    }
    private func act(_ title: String, _ verb: String, spoken: String, isMain: Bool = false) -> some View {
        let isBusy = busy == verb
        return Group {
            let b = Button { Task { await run(verb) } } label: { Text(title).opacity(isBusy ? 0 : 1).overlay { if isBusy { ProgressView().controlSize(.mini) } } }
            if isMain { b.buttonStyle(.borderedProminent) } else { b.buttonStyle(.bordered) }
        }
        .fixedSize().disabled(busy != nil).accessibilityLabel(spoken).accessibilityValue(isBusy ? SettingsWords.running : "")
    }
    private func run(_ verb: String) async {
        guard busy == nil else { return }
        busy = verb; problem = nil; defer { busy = nil }
        problem = await store.link(verb, mac: mac.id)
        if let p = problem, store.model.isWatched { AccessibilityNotification.Announcement(HelperCore.Text.safe(p.message, max: 200)).post() }
    }
}
/// Remote Login on this Mac: a line with the way to System Settings while it is off, and a tick once the port answers.
/// Asked every 2 seconds while the line shows and somebody can see Settings. Not known shows nothing.
struct RemoteLoginLine: View {
    @Environment(SettingsStore.self) private var store
    @State private var wasOff = false
    var body: some View {
        let here = store.links?.remoteLoginHere
        Group {
            if here == false {
                SettingsLine(LinkWords.remoteLoginOff, level: .fast, icon: { LineSymbol("network.slash", .fast) }) {
                    Button(LinkWords.remoteLoginOpen) { SystemSettings.open("com.apple.Sharing-Settings.extension") }.fixedSize()
                }
            } else if here == true, wasOff {
                SettingsLine(LinkWords.remoteLoginOn, icon: { Image(systemName: Symbols.confirmed).font(.system(size: 15)).foregroundStyle(Look.good).accessibilityHidden(true) }) { EmptyView() }
                    .transition(.opacity)
            }
        }
        .task(id: [here == false, store.isWatched]) {
            guard here == false else { return }
            wasOff = true
            guard Self.asks(here: here, isWatched: store.isWatched, isPreview: store.model.isPreview) else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2), tolerance: .milliseconds(300)); guard !Task.isCancelled else { return }
                await store.look(SettingsStore.linksVerb)
            }
        }
        .onChange(of: here) { if here == true, wasOff { AccessibilityNotification.Announcement(LinkWords.remoteLoginOn).post() } }
    }
    /// Only while it is off and Settings is in sight. A hidden window asks nothing; it asks again once it is seen.
    static func asks(here: Bool?, isWatched: Bool, isPreview: Bool) -> Bool { here == false && (isWatched || isPreview) }
}
/// The linking switch, the folder when it is not well, the extra names, and every Mac with a card. For the Macs page.
struct LinkingCard: View {
    @Environment(SettingsStore.self) private var store
    var body: some View {
        let s = store.links, field = store.field("macs.icloud"), on = field?.value?.bool ?? s?.on
        SettingsCard(note: on == nil ? nil : LinkWords.switchNote) {
            if let on {
                SettingsLine(LinkWords.switchTitle, keys: [SettingsStore.key("macs.icloud")], icon: { LineSymbol("icloud") }) {
                    HelperSwitch(LinkWords.switchTitle, value: on) { v in let ok = await store.choose(["macs.icloud": .bool(v)]); await store.look(SettingsStore.linksVerb); return ok }
                        .disabled(field?.mayChange != true)
                }
            }
            // Off is said by the switch itself.
            if let f = s?.folder, f != .ok, f != .off || s?.on == true {
                SettingsLine(LinkWords.folder(f), level: LinkLook.level(f), icon: { LineSymbol(f == .missing ? "icloud.and.arrow.up" : "icloud.slash", LinkLook.level(f)) }) { EmptyView() }
            }
            if store.field("macs.extra_names") != nil { ExtraNames() }
            ForEach(s?.macs ?? []) { LinkMacLine(mac: $0, acts: true) }
        }
        .task { await store.watch(SettingsStore.linksVerb) }
    }
}
/// More names this Mac can be reached by, one per line. Saved when the field is left.
private struct ExtraNames: View {
    @Environment(SettingsStore.self) private var store
    @State private var text = ""
    @FocusState private var isHere: Bool
    private static let id = "macs.extra_names"
    private var now: [String] {
        switch store.field(Self.id)?.value { case .array(let a)?: a.compactMap(\.string); case .string(let s)?: Self.lines(s); default: [] }
    }
    private static func lines(_ s: String) -> [String] { s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
    var body: some View {
        let f = store.field(Self.id)
        VStack(alignment: .leading, spacing: 6) {
            SettingsLine(LinkWords.extraNames, LinkWords.extraNamesNote, keys: [SettingsStore.key(Self.id)], icon: { LineSymbol("signpost.right.and.left") }) { EmptyView() }
            TextEditor(text: $text).font(.body.monospaced()).autocorrectionDisabled().scrollContentBackground(.hidden).focused($isHere)
                .frame(minHeight: 44, maxHeight: 88).padding(4).background(.background, in: .rect(cornerRadius: 6)).overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.separator) }
                .accessibilityLabel(LinkWords.extraNames).accessibilityHint(LinkWords.extraNamesNote)
                .padding(.leading, SettingsLook.toText).padding(.trailing, SettingsLook.pad).padding(.bottom, 8)
        }
        .disabled(f?.mayChange != true)
        .onAppear { text = now.joined(separator: "\n") }
        .onChange(of: now) { if !isHere { text = now.joined(separator: "\n") } }
        .onChange(of: isHere) { if !isHere { save() } }
    }
    private func save() {
        let next = Self.lines(text); guard next != now else { return }
        Task { if await !store.choose([Self.id: .array(next.map(JSONValue.string))]) { text = now.joined(separator: "\n") } }
    }
}
