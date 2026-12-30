import AppKit
import SwiftUI
import HelperCore

/// Every Mac and agent at work, on one time ruler. It opens still, and runs only from Start to Stop while somebody can see it.
struct WatchPage: View {
    static let space = "watch.page"
    let store: DashStore
    @Environment(\.accessibilityReduceMotion) private var isStill
    @Environment(\.isStillPicture) private var isPicture
    var body: some View {
        let board = store.model.watchBoard
        GeometryReader { g in
            let room = WatchRoom(width: g.size.width, height: g.size.height, lanes: board.lanes.count)
            ZStack(alignment: .topLeading) {
                let isOpening = board.isEntering && !isStill && !isPicture
                // Its words are still going while the entrance begins, so Start is no cut.
                if board.phase == .rest || isOpening && board.from != nil { WatchRest(store: store, board: board, isLeaving: board.phase != .rest).zIndex(2) }
                if board.phase != .rest { WatchTimeline(store: store, board: board, room: room) }
                if isOpening { WatchOpening(board: board, room: room).frame(width: g.size.width, height: g.size.height).transition(.identity).zIndex(1) }
            }
            .frame(width: g.size.width, height: g.size.height, alignment: .topLeading).coordinateSpace(.named(Self.space))
        }
        .background(Look.ground)
        .background { WatchDoor(store: store, board: board) }
        .onChange(of: board.entrances) { if isStill || isPicture { board.entered() } }
        .onExitCommand { if board.isEntering { board.entered() } else if board.isBack { board.back() } else { board.pick(nil) } }
    }
}

/// Tells the board whether its page is chosen and can be seen, which Macs there are and what their chats are called. It draws nothing, so what it follows redraws nothing.
private struct WatchDoor: View {
    let store: DashStore, board: WatchBoard
    /// Agents of other Macs whose chat has no name here yet, and the Macs that can be asked for one.
    private struct Nameless: Equatable { var chats = Set<WatchChat>(), live = Set<String>() }
    private var nameless: Nameless {
        guard !store.model.isPreview, store.isSeen, board.isRunning, let f = store.model.fleet else { return Nameless() }
        return Nameless(chats: Set(board.nameless.filter { $0.mac != f.me }), live: Set(f.macs.filter { $0.state == .live }.map(\.id)))
    }
    var body: some View {
        WindowHome { [model = store.model] in if !model.isPreview { board.lives(in: $0) } }
            .onChange(of: store.isSeen, initial: true) { know(); board.seen($1) }
            .onChange(of: store.model.readAt) { know() }
            .onAppear { board.chosen(true) }.onDisappear { board.chosen(false) }
            .task(id: nameless) {
                guard !Task.isCancelled, board.isRunning else { return }
                let asked = nameless.chats.map { RunFact(mac: $0.mac, run: $0.run, provider: .claude) }; guard !asked.isEmpty else { return }      // only the Mac and the chat go out
                if await store.chats.reads.nameAway(asked, own: [:]), !Task.isCancelled, board.isRunning { know() }
            }
    }
    private func know() {
        guard !store.model.isPreview, store.isSeen, let f = DashFacts(store.model, now: store.clock()) else { return }
        let named = Dictionary(store.chats.newestLines().filter { !$0.isUntitled }.map { ($0.id, $0.title) }) { a, _ in a }.merging(store.chats.reads.away) { a, _ in a }
        board.know(Self.macs(f), titles: named); board.know(accounts: f.panel.accounts, isLeft: f.panel.panel.limits == .left)
        board.know(burns: WatchLimits.burns(store.model.fleet, kept: store.model.keptPaces, now: store.clock()))
    }
    /// In the owner's order, as in Settings.
    static func macs(_ f: DashFacts) -> [WatchMac] {
        f.panel.fleet.macs.map { m in let n = MacNow(m, f); return WatchMac(id: n.id, title: n.title, code: n.code, symbol: n.symbol, isMe: n.isMe, away: n.canAskLive ? nil : PanelWords.join([n.word, n.until ?? n.way])) }
    }
}
/// Tells which window the page stands in.
private struct WindowHome: NSViewRepresentable {
    let found: (NSWindow) -> Void
    func makeNSView(context: Context) -> Watcher { let v = Watcher(); v.found = found; return v }
    func updateNSView(_ v: Watcher, context: Context) { v.found = found }
    final class Watcher: NSView {
        var found: (NSWindow) -> Void = { _ in }
        override func viewDidMoveToWindow() { if let window { found(window) } }
    }
}

/// The large button that starts it, in the colour of the live edge.
struct WatchStart: View {
    let action: () -> Void
    var isLarge = false
    @State private var isUnder = false
    @FocusState private var isFocused: Bool
    var body: some View {
        Button(action: action) {
            Label(WatchWords.start, systemImage: "waveform.path.ecg").font(.system(size: isLarge ? 15 : 13, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, isLarge ? 20 : 13).frame(height: isLarge ? 40 : 30)
                .background(WatchInk.button, in: .rect(cornerRadius: isLarge ? 10 : 7, style: .continuous)).brightness(isUnder ? 0.06 : 0)
        }
        .buttonStyle(.plain).onHover { isUnder = $0 }.focused($isFocused).focusEffectDisabled()
        .overlay { RoundedRectangle(cornerRadius: isLarge ? 13 : 10, style: .continuous).strokeBorder(WatchInk.sea, lineWidth: 2).padding(-4).opacity(isFocused ? 1 : 0) }
        .fixedSize()
    }
}

/// Before it starts: MAH, one line, one button and the Macs it will show. Nothing moves and nothing is asked for.
private struct WatchRest: View {
    let store: DashStore, board: WatchBoard
    /// It has begun. He and the Macs are in the entrance from its first moment on, and only the words are left here to go.
    var isLeaving = false
    var body: some View {
        let macs = board.macs
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            WatchFace(act: .ready, side: 128, ink: .primary, isStill: true).onGeometryChange(for: CGRect.self) { $0.frame(in: .named(WatchPage.space)) } action: { board.restFace = $0 }.opacity(isLeaving ? 0 : 1).padding(.bottom, 22)
            Group {
            Text(WatchWords.title).font(.system(size: 28, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Text(WatchWords.about).font(.system(size: 14)).foregroundStyle(PanelLook.quiet).multilineTextAlignment(.center).frame(maxWidth: 560).padding(.top, 6)
            WatchStart(action: { board.start() }, isLarge: true).padding(.top, 22)
            }
            .opacity(isLeaving ? 0 : 1).animation(.easeOut(duration: 0.14), value: isLeaving)
            HStack(alignment: .top, spacing: 36) {
                ForEach(macs.prefix(5)) { m in
                    VStack(spacing: 6) {
                        WatchMacView(symbol: m.symbol, answers: false).onGeometryChange(for: CGRect.self) { $0.frame(in: .named(WatchPage.space)) } action: { WatchPlaces.of(board).macs[m.id] = $0 }      // asleep: MAH wakes them after Start
                        Text(m.title).font(ChartType.small.weight(.medium)).lineLimit(1).truncationMode(.middle)
                        if let a = m.away { Text(a).font(ChartType.axis).foregroundStyle(PanelLook.quiet).lineLimit(1) }
                    }
                    .frame(maxWidth: 130).accessibilityElement(children: .combine)
                }
                if macs.count > 5 { Text("+" + Figures.number(macs.count - 5)).font(ChartType.small.weight(.medium)).frame(height: WatchMacView.high(56)).accessibilityLabel("+" + PanelWords.macCount(macs.count - 5)) }
            }
            .opacity(isLeaving ? 0 : 1).padding(.top, 44)
            Spacer(minLength: 24)
        }
        .padding(.horizontal, 24).frame(maxWidth: .infinity, maxHeight: .infinity).allowsHitTesting(!isLeaving).accessibilityHidden(isLeaving)
    }
}

/// The entrance over the page, told what has answered so far.
private struct WatchOpening: View {
    let board: WatchBoard, room: WatchRoom
    @State private var began = Date().timeIntervalSince1970
    var body: some View { let _ = board.beat; WatchEntrance(turn: board.entrances, scene: .init(board, room, began: began), rows: { WatchPlaces.of(board).rows }) { board.entered() }.accessibilityHidden(true) }
}
extension WatchLane {
    /// Whose icon stands on this Mac: the product of an agent at work there, before its sub-agents.
    var atWork: Brand? { let all = rows.filter { !$0.isEnded }, w = all.filter { !$0.needsPerson }; return (w.first { $0.parent == nil } ?? w.first ?? all.first)?.brands.app }
}
/// Where the Macs stood on the page before Start, and where their pictures stand in its rows. The entrance begins and ends with them there, so none of them jumps.
@MainActor final class WatchPlaces {
    var macs: [String: CGRect] = [:], rows: [String: CGRect] = [:]
    private static let all = NSMapTable<WatchBoard, WatchPlaces>.weakToStrongObjects()
    static func of(_ b: WatchBoard) -> WatchPlaces { if let p = all.object(forKey: b) { return p }; let p = WatchPlaces(); all.setObject(p, forKey: b); return p }
}
extension WatchScene {
    /// The board as the entrance shows it. `began`: when the entrance did, in Unix seconds.
    @MainActor init(_ board: WatchBoard, _ room: WatchRoom, began: Double) {
        self.init(); let lanes = board.lanes.map(\.lane)
        macs = lanes.prefix(WatchScene.mostMacs).map { l in
            // What had answered before this one began is there at once: in a replay, all of them.
            .init(id: l.id, title: l.title, code: l.code, symbol: l.symbol, agents: l.working ?? 0, arrived: l.isLive ? board.arrived[l.id].map { max(0, ($0 - began) * 1000) } : nil, brand: l.atWork, was: board.from == nil ? nil : WatchPlaces.of(board).macs[l.id])
        }
        moreMacs = max(0, lanes.count - WatchScene.mostMacs); from = board.from
        home = CGRect(x: room.left, y: (WatchRoom.head - (44 * FaceView.tall).rounded(.up)) / 2, width: 44, height: (44 * FaceView.tall).rounded(.up))
        plot = room.left + room.machine...room.left + room.machine + room.plot
    }
}

/// The page while it runs, and still after it was stopped.
private struct WatchTimeline: View {
    let store: DashStore, board: WatchBoard, given: WatchRoom
    init(store: DashStore, board: WatchBoard, room: WatchRoom) { self.store = store; self.board = board; given = room }
    @FocusState private var isFocused: Bool
    @State private var byKey = false
    @Environment(\.accessibilityReduceMotion) private var isStill
    @Environment(\.watchEnd) private var isAtEnd
    /// As high as the lines leave room for, and no higher than the agents need: the same on every Mac.
    private var room: WatchRoom { var r = given; r.rows = board.lanes.map { WatchChip.needs($0.face, given) }.max() ?? 1; return r }
    private static let detail = "watch.detail"
    var body: some View {
        let room = room
        ScrollViewReader { to in ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                WatchHead(board: board, room: room).frame(height: WatchRoom.head)
                Divider()
                WatchBar(board: board, room: room).frame(height: WatchRoom.bar)
                HStack(spacing: 0) {
                    Color.clear.frame(width: room.machine)
                    WatchTimes(board: board, width: room.plot).frame(width: room.plot)
                    Color.clear.frame(width: room.column)
                }
                .frame(height: WatchRoom.ruler)
                VStack(spacing: 0) { ForEach(board.lanes) { l in Divider(); WatchLaneView(store: store, board: board, state: l, room: room).frame(height: room.lane) }; Divider() }
                    .overlay(alignment: .topLeading) { WatchNeedle(board: board, width: room.plot, chips: room.chips).padding(.leading, room.machine).allowsHitTesting(false) }
                    .focusable().focused($isFocused).focusEffectDisabled()
                    .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.tint, lineWidth: 2).padding(-4).opacity(isFocused && byKey ? 1 : 0).allowsHitTesting(false) }
                    .onKeyPress(phases: [.down, .repeat], action: key)
                HStack { Text(WatchWords.hint); Spacer(minLength: 8) }.font(ChartType.small).foregroundStyle(PanelLook.quiet).lineLimit(1).frame(height: WatchRoom.foot)
                Divider()
                Group {
                    if room.isSmall {
                        VStack(alignment: .leading, spacing: 14) {
                            WatchDetail(store: store, board: board, isSmall: true).frame(maxWidth: .infinity, alignment: .topLeading).id(Self.detail)
                            Divider()
                            WatchLimits(store: store, board: board, most: room.accounts)
                        }
                    } else {
                        HStack(alignment: .top, spacing: 0) {
                            WatchDetail(store: store, board: board).padding(.trailing, 22).frame(width: (room.content * 0.52).rounded(), alignment: .topLeading)
                            Divider()
                            WatchLimits(store: store, board: board, most: room.accounts).padding(.leading, 22).frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                    }
                }
                .padding(.top, 14).padding(.bottom, 16).frame(minHeight: room.below, alignment: .top)
            }
            .frame(width: room.content).padding(.horizontal, room.left)
        }
        // In a small window the agent somebody chooses stands under the edge.
        .onChange(of: board.picked) { if room.isSmall, board.picked != nil { if isStill { to.scrollTo(Self.detail, anchor: .bottom) } else { withAnimation(Motion.flip) { to.scrollTo(Self.detail, anchor: .bottom) } } } }
        .defaultScrollAnchor(isAtEnd ? .bottom : nil)
        }
        .scrollBounceBehavior(.basedOnSize).monospacedDigit()
        .transaction { if board.isEntering || store.model.isPreview { $0.animation = nil } }
    }
    /// Left and right go through time, by one reading or with Option by a whole mark. Up and down go through the agents.
    private func key(_ k: KeyPress) -> KeyPress.Result {
        let by = k.modifiers.contains(.option) || k.modifiers.contains(.shift) ? 30.0 : 2.0
        switch k.key {
        case .leftArrow: board.step(-by)
        case .rightArrow: board.step(by)
        case .home: board.look(at: 0)
        case .end: board.back()
        case .upArrow: board.pickNext(-1)
        case .downArrow: board.pickNext(1)
        case .return: guard let r = board.row(board.picked), let c = r.chat else { return .ignored }; store.showChat(r.mac + "/" + c)
        default: return .ignored
        }
        byKey = true; return .handled
    }
}

/// MAH, what all Macs do together, and the controls. It is laid out from what stands still (`WatchHeadFace`); the figures follow the readings by themselves.
private struct WatchHead: View {
    let board: WatchBoard, room: WatchRoom
    @Environment(\.accessibilityReduceMotion) private var isStill
    var body: some View {
        let h = board.head, isOn = board.isOn, minutes = board.layout.minutes
        let when = board.cursor.map { WatchWords.until($0) } ?? WatchWords.last(minutes)
        HStack(spacing: room.isSmall ? 10 : 14) {
            WatchFace(act: board.act, side: 44, ink: .primary, isStill: isStill).opacity(board.isEntering ? 0 : 1)
            VStack(alignment: .leading, spacing: 2) {
                if case .stopped(let t) = board.phase { Text(WatchWords.stopped(t)).font(.system(size: 13, weight: .semibold)).lineLimit(2).fixedSize(horizontal: false, vertical: true) }
                else if !h.hasLive { Text(WatchWords.awaitingSample).font(.system(size: 15, weight: .semibold)).foregroundStyle(PanelLook.quiet).lineLimit(2) }
                else { HStack(spacing: 5) { Circle().fill(WatchInk.sea).frame(width: 7, height: 7); Text(WatchWords.live).font(.system(size: 15, weight: .semibold)).foregroundStyle(WatchInk.sea) } }
                if case .live = board.phase, board.lanes.count > 1 { Text(h.answering.map { say("DashStore.ofMacsReplying", $0, board.lanes.count) } ?? PanelWords.macCount(board.lanes.count)).font(ChartType.small).foregroundStyle(PanelLook.quiet).lineLimit(2).fixedSize(horizontal: false, vertical: true) }
            }
            .frame(width: room.isSmall ? 74 : 104, alignment: .leading)
            HStack(spacing: 0) {
                WatchFigure(board: board, name: DashWords.working, note: h.subagents.flatMap { $0 > 0 && !room.isSmall ? room.isWide ? say("Count.subagents", $0) : "+" + Figures.number($0) : nil }, help: h.subagents.flatMap { $0 > 0 ? say("Count.subagents", $0) : nil }, isPart: h.isWorkingPart) { s, _ in s.working.map(Figures.number) ?? WatchWords.none }
                Spacer(minLength: 10)
                HStack(alignment: .bottom, spacing: 12) {
                    WatchFigure(board: board, name: WatchWords.rate, tint: .sea, isPart: h.isPart) { s, isPart in s.rate.map { WatchWords.perSecond($0, isPart: isPart) } ?? WatchWords.none }.layoutPriority(1)
                    if room.width >= 940 { WatchPulse(board: board).frame(width: room.isWide ? min(150, room.content * 0.11) : 72, height: 28).padding(.bottom, 3).accessibilityHidden(true) }
                }
                Spacer(minLength: 10)
                WatchFigure(board: board, name: PanelWords.join([DashWords.tokens, room.isSmall ? nil : when]), help: when, isPart: h.isPart) { s, isPart in WatchWords.tokens(s.sum, isPart: isPart) }
                Spacer(minLength: 10)
                WatchFigure(board: board, name: PanelWords.join([DashWords.cost, room.isWide ? when : nil]), help: PanelWords.join([DashWords.cost, when]), isPart: h.isPart) { s, isPart in WatchWords.money(s.sum, isPart: isPart) }
            }
            .frame(maxWidth: .infinity)
            HStack(spacing: 6) {
                WatchChoices(board: board)
                if board.phase == .live, !isStill { Button(WatchWords.replay, systemImage: "arrow.counterclockwise") { board.replay() }.labelStyle(.iconOnly).buttonStyle(.borderless).frame(width: 28, height: 28).help(WatchWords.replay) }
                if isOn { Button(WatchWords.stop, systemImage: "stop.fill") { board.stop() }.controlSize(.large).fixedSize() } else { WatchStart { board.start() } }
            }
            .padding(.leading, room.isSmall ? 0 : 10)
        }
        .accessibilityElement(children: .contain)
    }
}
private struct WatchFigure: View {
    let board: WatchBoard, name: String; var note: String?, tint = WatchTint.plain, help: String?
    /// Not every Mac is in it. Then it says so, unless nothing is known at all or the figure says it already.
    var isPart = false
    let value: @MainActor (WatchSummary, Bool) -> String
    private static let sign = "≥ "
    private static func least(_ v: String, _ isPart: Bool) -> Bool { isPart && v != WatchWords.none || v.hasPrefix(sign) }
    private static func bare(_ v: String) -> String { v.hasPrefix(sign) ? String(v.dropFirst(sign.count)) : v }
    private var said: String { let v = value(board.summary, isPart); return Self.least(v, isPart) ? Self.sign + Self.bare(v) : v }
    var body: some View {
        let _ = board.hear(), v = value(board.summary, isPart), isLeast = isPart && v != WatchWords.none, about = PanelWords.join([help, isLeast ? DashWords.partCounted : nil])
        VStack(alignment: .leading, spacing: 1) {
            Text(name).font(ChartType.small).foregroundStyle(PanelLook.quiet).lineLimit(1).minimumScaleFactor(0.8)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                WatchSaid(board, .init(size: 25, weight: .semibold, tint: tint, least: 0.7)) { said }
                if let note { Text(note).font(ChartType.small.weight(.medium)).foregroundStyle(PanelLook.quiet) }
            }
        }
        .help(about).accessibilityElement(children: .ignore).accessibilityLabel(PanelWords.join([name, help])).accessibilityValue(PanelWords.join([Self.least(v, isPart) ? UsageText.least(Self.bare(v)) : v, isLeast ? DashWords.partCounted : nil]))
    }
}

/// Which readings stand beside each Mac and in the plot, in the person's order, and how many minutes are shown.
private struct WatchChoices: View {
    @Bindable var board: WatchBoard
    @State private var isOpen = false
    var body: some View {
        Button(WatchWords.choose, systemImage: "slider.horizontal.3") { isOpen = true }.labelStyle(.iconOnly).buttonStyle(.borderless).frame(width: 28, height: 28).help(WatchWords.choose)
            .keyboardPopover(isPresented: $isOpen, arrowEdge: .bottom) { WatchChooser(board: board) }
    }
}
struct WatchChooser: View {
    @Bindable var board: WatchBoard
    var body: some View {
        let on = board.layout.readings
        VStack(alignment: .leading, spacing: 10) {
            Text(WatchWords.choose).font(.headline).accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                ForEach(board.layout.all) { r in
                    let i = on.firstIndex(of: r)
                    HStack(spacing: 8) {
                        Toggle(isOn: Binding { i != nil } set: { _ in board.layout.turn(r) }) { HStack(spacing: 6) { if let c = WatchInk.color(r) { Circle().fill(c).frame(width: 7, height: 7) }; Text(WatchWords.title(r)) } }.disabled(i != nil && on.count == 1)
                        Spacer(minLength: 20)
                        Button(say("Settings.moveUp"), systemImage: "chevron.up") { board.layout.move(r, by: -1) }.disabled(i == nil || i == 0)
                        Button(say("Settings.moveDown"), systemImage: "chevron.down") { board.layout.move(r, by: 1) }.disabled(i == nil || i == on.count - 1)
                    }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).frame(height: 28).contentShape(.rect).accessibilityElement(children: .contain).accessibilityLabel(WatchWords.title(r))
                    // Dragged onto another one it takes that one's place.
                    .draggable(r.rawValue).dropDestination(for: String.self) { all, _ in guard let x = all.first.flatMap(WatchReading.init) else { return false }; board.layout.move(x, to: r); return true }
                }
            }
            if board.known.count > 1 {
                Divider()
                Text(say("Dash.macs")).font(.system(size: 12, weight: .semibold)).accessibilityAddTraits(.isHeader)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(board.known) { m in
                        let isOn = !board.layout.off.contains(m.id)
                        Toggle(isOn: Binding { isOn } set: { _ in board.layout.turn(m.id, of: board.known.map(\.id)) }) { Text(m.title).lineLimit(1).truncationMode(.middle) }.disabled(isOn && board.known.count { !board.layout.off.contains($0.id) } == 1).frame(height: 24)
                    }
                }
            }
            Divider()
            Picker(DashWords.period, selection: $board.layout.minutes) { ForEach(WatchLayout.spans, id: \.self) { Text(Figures.span(Double($0) * 60)).tag($0) } }.pickerStyle(.segmented)
            HStack { Spacer(); Button(say("Settings.restore")) { board.layout = WatchLayout() }.controlSize(.small).disabled(board.layout == WatchLayout()) }
        }
        .toggleStyle(.checkbox).padding(16).frame(width: 300)
    }
}

/// What the colours are, and the way back to now.
private struct WatchBar: View {
    let board: WatchBoard, room: WatchRoom
    var body: some View {
        HStack(spacing: 14) {
            ForEach(board.layout.readings.filter(\.hasLine)) { r in
                HStack(spacing: 5) { Circle().fill(WatchInk.color(r) ?? .primary).frame(width: 7, height: 7); Text(WatchWords.title(r)) }.accessibilityElement(children: .combine)
            }
            Spacer(minLength: 8)
            if let t = board.cursor {
                Text(WatchWords.at(t)).foregroundStyle(.primary).fontWeight(.medium)
                Button { board.back() } label: { Text(WatchWords.back).font(ChartType.small.weight(.semibold)).foregroundStyle(WatchInk.sea).padding(.horizontal, 9).frame(height: 22).background(WatchInk.sea.opacity(0.13), in: .capsule) }.buttonStyle(.plain)
            }
        }
        .font(ChartType.small).foregroundStyle(PanelLook.quiet).lineLimit(1)
    }
}
private struct WatchTimes: View {
    let board: WatchBoard, width: CGFloat
    var body: some View {
        WatchRuler(board: board).accessibilityHidden(true).contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { board.look(at: $0.location.x / width) })
    }
}
/// One line through all Macs: the live edge, or the moment somebody looks at.
private struct WatchNeedle: View {
    let board: WatchBoard, width: CGFloat, chips: CGFloat
    var body: some View {
        let x = board.cursor.map { width * CGFloat(board.span.x($0)) } ?? width, isOn = board.head.hasLive || board.isBack
        ZStack(alignment: .topLeading) {
            if board.isBack {
                WatchInk.sea.opacity(0.06).frame(width: max(0, x))
                // The lanes are the same height. Leave the agent names and rates clear under each plot.
                VStack(spacing: 0) {
                    ForEach(board.lanes) { _ in Rectangle().fill(WatchInk.sea).padding(.bottom, chips) }
                }
                .frame(width: 1.5).offset(x: x - 0.75)
            } else {
                Rectangle().fill(isOn ? WatchInk.sea : PanelLook.quiet).frame(width: 1.5).offset(x: x - 0.75)
            }
            RoundedRectangle(cornerRadius: 1.5).fill(isOn ? WatchInk.sea : PanelLook.quiet).frame(width: 8, height: 8).rotationEffect(.degrees(45)).offset(x: x - 4, y: -4)
        }
        .frame(width: width, alignment: .topLeading).accessibilityHidden(true)
    }
}
