import AppKit
import ReplayKit
import SwiftUI

/// One click saves the replay of a graph in Downloads. The small menu beside it has a still image, the Share sheet and, where there is more than one, the graph it shows.
/// The card is asked for at the click and never before.
struct ReplaySaveButton: View {
    struct Pick: Identifiable {
        let metric: ReplayMetric, card: @MainActor () throws -> ReplayCard
        var id: ReplayMetric { metric }
        init(_ metric: ReplayMetric, card: @escaping @MainActor () throws -> ReplayCard) { self.metric = metric; self.card = card }
    }
    private let one: (@MainActor () throws -> ReplayCard)?, picks: [Pick], outside: ReplaySaver?
    @State private var own = ReplaySaver()
    @State private var picked: ReplayMetric?
    @State private var spot = ShareSpot()
    @Environment(\.accessibilityReduceMotion) private var isStill
    @AppStorage(ReplayChoices.mascotKey) private var showsMascot = ReplayChoices.showsMascot
    @AppStorage(ReplayChoices.formatKey) private var format = ReplayChoices.automatic

    init(card: @escaping @MainActor () throws -> ReplayCard) { one = card; picks = []; outside = nil }
    /// The first is what one click saves. `saver`: the place around it shows `ReplaySaveStatus` itself.
    init(picks: [Pick], saver: ReplaySaver? = nil) { one = nil; self.picks = picks; outside = saver }

    private var saver: ReplaySaver { outside ?? own }
    private var pick: Pick? { picks.first { $0.metric == picked } ?? picks.first }
    /// What one click makes, as Settings says. Until something is chosen there, with Reduce Motion it is the still image. The menu has both.
    private var usual: ReplayFormat { ReplayChoices.usual(format, isStill: isStill) }

    var body: some View {
        if let read = one ?? pick?.card {
            let card = ReplayChoices.card(read, showsMascot: showsMascot)
            HStack(spacing: 6) {
                if outside == nil, saver.phase != .idle { ReplaySaveStatus(saver: saver) }
                HStack(spacing: 0) {
                    main(card).background(ShareAnchor(spot: spot)).contextMenu { items(card) }
                    Menu { items(card) } label: { Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(PanelLook.quiet).frame(width: 18, height: 28).contentShape(.rect) }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help(ReplaySaveWords.options).accessibilityLabel(ReplaySaveWords.options)
                }
            }
            .onChange(of: saver.phase) { if case .ready = $1 { Task { offer() } } }
            .onChange(of: picks.first?.metric) { picked = nil }
            .onDisappear { saver.left() }
        }
    }
    /// One button in every state, so that the keyboard and VoiceOver stay on it.
    private func main(_ card: @escaping @MainActor () throws -> ReplayCard) -> some View {
        let (name, symbol) = switch saver.phase {
        case .making: (ReplaySaveWords.cancel, Symbols.close)
        case .ready: (ReplaySaveWords.shareReady, "square.and.arrow.up")
        default: (usual == .png ? ReplaySaveWords.still : ReplaySaveWords.save, "square.and.arrow.down")
        }
        return IconButton(name, symbol: symbol) {
            switch saver.phase { case .making: saver.cancel(byClick: NSEvent.doubleClickInterval); case .ready: offer(); default: saver.save(usual, card) }
        }
    }
    @ViewBuilder private func items(_ card: @escaping @MainActor () throws -> ReplayCard) -> some View {
        if case .failed(let p) = saver.phase { Text(ReplaySaveWords.problem(p)); Divider() }
        Group {
            Button(ReplaySaveWords.save) { saver.save(.gif, card) }
            Button(ReplaySaveWords.still) { saver.save(.png, card) }
            Button(ReplaySaveWords.share) { saver.share(usual, card) }
        }.disabled(saver.isMaking)
        if picks.count > 1 {
            Divider()
            Picker(ReplaySaveWords.graph, selection: Binding { pick?.metric ?? .tokens } set: { picked = $0 }) { ForEach(picks) { Text(ReplaySaveWords.title($0.metric)).tag($0.metric) } }.pickerStyle(.inline).disabled(saver.isMaking)
        }
        if let last = saver.last { Divider(); Button(SettingsWords.showInFinder) { NSWorkspace.shared.activateFileViewerSelecting([last]) } }
    }
    /// Only in the window the person is in. Otherwise the button waits for them.
    private func offer() { if case .ready(let url) = saver.phase { spot.show(url) { [saver] in if $0 { saver.handedOver() } else { saver.dropReady() } } } }
}

/// What became of it, in as many words as there is room for.
struct ReplaySaveStatus: View {
    let saver: ReplaySaver
    var body: some View {
        Group {
            switch saver.phase {
            case .idle: EmptyView()
            case .making: fits(ReplaySaveWords.making) { ProgressView().controlSize(.small) }
            case .ready: fits(ReplaySaveWords.ready) { Image(systemName: Symbols.confirmed).foregroundStyle(PanelLook.quiet) }
            case .failed(let p): fits(ReplaySaveWords.problem(p)) { Image(systemName: Symbols.warning).foregroundStyle(PanelLook.text(.fast)) }
            case .saved(let url):
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { line(ReplaySaveWords.saved) { tick }; finder(url) }
                    HStack(spacing: 8) { tick.help(ReplaySaveWords.saved).accessibilityLabel(ReplaySaveWords.saved); finder(url) }
                    tick.help(ReplaySaveWords.saved).accessibilityLabel(ReplaySaveWords.saved)
                }
                // Its way to Finder stays in the menu.
                .task(id: url) { try? await Task.sleep(for: .seconds(10)); if !Task.isCancelled { saver.settle() } }
            }
        }
        .font(ChartType.small).transition(.opacity).moves(Motion.quick, value: saver.phase)
    }
    private var tick: some View { Image(systemName: Symbols.chosen).foregroundStyle(PanelLook.quiet) }
    private func finder(_ url: URL) -> some View { Button(SettingsWords.showInFinder) { NSWorkspace.shared.activateFileViewerSelecting([url]) }.buttonStyle(.link).fixedSize() }
    private func line(_ s: String, @ViewBuilder _ mark: () -> some View) -> some View { HStack(spacing: 6) { mark(); Text(s).fixedSize().foregroundStyle(PanelLook.quiet) }.accessibilityElement(children: .ignore).accessibilityLabel(s) }
    /// On one line, on a few, or as its mark alone, which says it to the pointer and to VoiceOver.
    private func fits(_ s: String, @ViewBuilder _ mark: () -> some View) -> some View {
        ViewThatFits(in: .horizontal) {
            line(s, mark)
            HStack(alignment: .top, spacing: 6) { mark(); Text(s).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true).frame(width: 190, alignment: .leading) }.accessibilityElement(children: .ignore).accessibilityLabel(s)
            mark().help(s).accessibilityElement(children: .ignore).accessibilityLabel(s)
        }
    }
}

/// Where the Share sheet comes out of. It is macOS's own, and nothing leaves the Mac unless the person chooses where to.
@MainActor private final class ShareSpot: NSObject, NSSharingServicePickerDelegate {
    weak var view: NSView?
    private var picker: NSSharingServicePicker?, done: (Bool) -> Void = { _ in }
    /// `done`: whether a service was chosen.
    func show(_ url: URL, done: @escaping (Bool) -> Void) {
        guard picker == nil, let view, let w = view.window, w.isVisible, w.isKeyWindow else { return }
        let p = NSSharingServicePicker(items: [url]); p.delegate = self; self.done = done; picker = p
        p.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }
    nonisolated func sharingServicePicker(_ p: NSSharingServicePicker, didChoose service: NSSharingService?) {
        MainActor.assumeIsolated { picker = nil; let d = done; done = { _ in }; d(service != nil) }
    }
}
private struct ShareAnchor: NSViewRepresentable {
    let spot: ShareSpot
    func makeNSView(context: Context) -> NSView { let v = NSView(); spot.view = v; return v }
    func updateNSView(_ v: NSView, context: Context) { spot.view = v }
}
