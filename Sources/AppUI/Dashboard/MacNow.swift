import SwiftUI
import HelperCore
import HelperFacts

/// One Mac as a row says it: its picture, its name, how busy it is and how it is reached. The same on Overview and on its own page.
struct MacNow: Equatable, Identifiable {
    var id: String, title: String, given: String, code: String?, symbol: String, isMe: Bool, isLive: Bool, canAskLive: Bool
    /// Is it ready for agents, in the menu's words. `steps` puts them in order: 1 ready, 2 limited, 3 unavailable, nil not known.
    var answer = Room.Answer.unknown, steps: Int?, word: String, working: Int
    /// Why it is not ready: a few words for the row, and all of it for the tooltip. One that is away says since when in `way` instead.
    var why: String?, reason: String?
    /// The other way it is reached, or since when nothing came. Empty when it is on the same network, which goes without saying in a row.
    var way: String, until: String?, isTailscale = false
    /// The free space, when it is under what the owner keeps. A quiet line, never a warning.
    var low: String?, free: Int64?

    @MainActor static func all(_ f: DashFacts) -> [MacNow] {
        // Most room first, then the least work. One that is away keeps its place at the end.
        f.panel.fleet.macs.map { MacNow($0, f) }.sorted { a, b in
            a.isLive != b.isLive ? a.isLive : (a.steps ?? 4, a.working) != (b.steps ?? 4, b.working) ? (a.steps ?? 4, a.working) < (b.steps ?? 4, b.working) : a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
    }
    @MainActor init(_ m: MacSnapshot, _ f: DashFacts) {
        let p = f.panel; id = m.id; title = p.title(m.id); given = Text.safe(m.model, max: 40); code = m.modelCode; symbol = PanelFacts.symbol(m); isMe = m.id == p.fleet.me; isLive = p.live(m)
        canAskLive = isMe || !(m.life?.isAway ?? false)
        let (note, ready, level) = SeriesRules.roomNow(m, live: isLive, now: f.now), row = p.mac(m)
        steps = level; answer = ready.answer; word = answer.title
        if isLive { why = row.why; reason = answer == .yes ? nil : row.reason }
        working = note?.working ?? p.workingRuns([m]).count
        until = HereSaid.until(m, now: f.now); isTailscale = isLive && m.way?.kind == .tailscale
        if isLive { way = TailscaleSaid.way(m) ?? "" }
        else if let note { way = PanelWords.join([say("Home.wayMail"), PanelWords.when(note.at, now: f.now)]) }
        else { way = m.takenAt.timeIntervalSince1970 <= 0 ? PanelWords.neverReplied : isMe ? DashWords.lastUpdate(PanelWords.when(m.takenAt, now: f.now)) : DashWords.lastOn(PanelWords.when(m.takenAt, now: f.now)) }
        free = isLive ? m.drives.startupDisk?.knownFree : nil
        if isLive, let d = m.drives.startupDisk, let spare = d.knownSpare, spare < 0 { low = Figures.bytes(d.freeBytes) }
    }
    static func answer(_ all: [MacNow]) -> String? {
        switch SeriesRules.roomChoice(all.lazy.map { (live: $0.isLive, steps: $0.steps) }) {
        case .allFull: say("Home.allFull")
        case let .mostRoom(i): say("Home.mostRoom", all[i].title)
        case nil: nil
        }
    }
    var spoken: String { PanelWords.join([title, word, reason ?? why, working > 0 ? PanelWords.working(working) : nil, way.isEmpty ? nil : way, until]) }
}

/// A Mac in a list. Away it is fainter and says since when, once.
struct MacRow: View {
    let mac: MacNow, isChosen: Bool, key: String; var free: Int64?, isShort = false, reading: LivePoint? = nil, rename: ((String) async -> Bool)?
    let press: () -> Void
    var body: some View {
        let m = mac
        let count = reading?.working ?? m.working
        let partial = !m.isLive && reading != nil
        let cpu = reading?.cpu.map { PanelWords.join([DashWords.processor, DashWords.percent(Double($0))]) }
        let memory = reading?.memory.map { PanelWords.join([DashWords.memory, DashWords.percent(Double($0))]) }
        let words = PanelWords.join([partial ? nil : m.why, reading?.working != nil ? PanelWords.workingCount(count) : count > 0 ? PanelWords.working(count) : nil,
                                     cpu, memory, partial || m.way.isEmpty || isShort && m.isLive ? nil : m.way, isShort ? nil : m.until])
        ListRow(isChosen: isChosen, spoken: reading == nil ? m.spoken : PanelWords.join([m.title, partial ? nil : m.word, words]), press: press) {
            MacPicture(code: m.code, symbol: m.symbol, size: 28).away(!m.isLive && !partial)
        } name: {
            NameLabel(name: m.title, key: key, given: m.given, keep: rename, failed: say("Home.renameFailed"), press: press)
        } under: {
            HStack(spacing: 8) {
                if reading == nil { Text(words).lineLimit(1).changesWords(words) }
                else { Text(words).lineLimit(1).monospacedDigit() }
                Spacer(minLength: 0); if let free { HStack(spacing: 4) { Image(systemName: Symbols.internalDrive).imageScale(.small); Text(Figures.bytes(free)).monospacedDigit() }.fixedSize().accessibilityElement(children: .ignore).accessibilityLabel(MacsWords.freeOf(Figures.bytes(free))) }
            }
        } end: { if partial { Text(DashWords.unknown).font(ChartType.small).foregroundStyle(PanelLook.quiet) } else { ReadyMark(answer: m.answer, word: m.word).help(m.reason ?? "") } }
        .contextMenu { if rename != nil { Button(say("Home.rename")) { Renaming.shared.open = key } } }
    }
}
/// What a full drive gets: one line, and a button that opens the place where something can be done about it.
struct LowSpaceLine: View {
    let store: DashStore, mac: MacNow
    var body: some View {
        if let free = mac.low {
            HStack(spacing: 10) {
                Image(systemName: Symbols.internalDrive).foregroundStyle(PanelLook.quiet).frame(width: 24).accessibilityHidden(true)
                Text(say("Home.lowSpace", mac.title, free)).foregroundStyle(PanelLook.quiet).monospacedDigit().lineLimit(1)
                Spacer(minLength: 8)
                Button(say("Home.freeSpace")) { store.freeSpace(on: mac) }.controlSize(.small).fixedSize()
            }
            .font(ChartType.small).padding(.horizontal, 8).frame(minHeight: 28)
        }
    }
}

/// The window owns these tasks. Closing it, covering it or leaving the page removes them.
struct LiveWatch: View {
    let store: DashStore, macs: [MacNow], part: DashPart
    var body: some View {
        if store.isSeen, store.part == part, !store.model.isPreview {
            ForEach(macs.filter(\.canAskLive)) { mac in
                Color.clear.frame(width: 0, height: 0)
                    .task { await Self.follow(mac.id, isMe: mac.isMe, store.model, part) }
                    .onDisappear { store.model.liveWindows[mac.id]?.stale = true }
            }
        }
    }

    static func follow(_ mac: String, isMe: Bool, _ model: AppModel, _ page: DashPart) async {
        var window = model.liveWindows[mac], isRested = false
        while !Task.isCancelled {
            let began = ContinuousClock.now, round = model.here.round
            var pause = 0.25
            do {
                let part = try await model.live(mac, local: isMe, after: window?.cursor, isRested: isRested)
                guard !Task.isCancelled else { return }
                // A new snapshot arrived during this read. Do not advance the cursor
                // with a stale reply or hide a fresh sample with the same timestamp.
                if page == .now, model.here.isAway, round != model.here.round {
                    isRested = true
                    continue
                }
                let next = SeriesRules.merged(window, mac: mac, part: part)
                // Only a change is drawn. While a Mac is silent nothing here moves.
                if next != window { window = next; model.liveWindows[mac] = next }
            } catch {
                guard !Task.isCancelled else { return }
                var old = window ?? LiveWindow(mac: mac)
                old.stale = true; if old != window { window = old; model.liveWindows[mac] = old }
                if (error as? Failure)?.code == .usage { return }   // earlier helper
                // The helper keeps trying that Mac at its own pace. This only asks the helper.
                pause = Double(min(5, max(1, (error as? Failure)?.retryAfter ?? 4)))
            }
            // Overview draws them over the main picture, so while nobody is here they come with it and as seldom. The Live lines are followed as ever.
            // What the helper had kept may be old: then one from now first.
            if page == .now, model.here.isAway, isRested || window?.stale == false { isRested = await model.here.restWithPicture(since: round); if isRested { continue } }
            else { isRested = page == .now && model.here.isAway }
            do { try await Task.sleep(until: max(began + .milliseconds(500), .now + .seconds(pause)), tolerance: .milliseconds(100), clock: .continuous) }
            catch { return }
        }
    }
}

/// Synthetic counters for the picture harness. Every scene uses its own fixed clock.
enum LivePictures {
    static func windows(_ fleet: FleetSnapshot, _ now: Date) -> [String: LiveWindow] {
        var windows: [String: LiveWindow] = [:]
        for m in fleet.macs where m.state == .live && m.life?.isAway != true {
            var w = LiveWindow(mac: m.id)
            let local = m.id == fleet.me, jobs = m.agents.count(where: \.isWorking)
            w.every = local ? 2 : 4
            for age in stride(from: 600, through: 0, by: -w.every) {
                if !local && (220...268).contains(age) { continue }
                let x = Double(600 - age), phase = local ? x : x + 97
                let wave = sin(phase / 32) * 10 + sin(phase / 7) * 4 + sin(x / 2.7) * 2
                let busy = (58...155).contains(age) || (344...393).contains(age)
                let cpu = (local ? 46.0 : 23.0) + wave + (busy ? 27 : 0)
                let working = age < 50 ? jobs : busy ? jobs + 1 : max(0, jobs - 1)
                var p = LivePoint(at: now.addingTimeInterval(-Double(age)), cpu: cpu, memory: (local ? 79 : 42) + wave / 4,
                                  gpu: (local ? 21 : 54) - wave, working: working)
                p.step = w.every; p.down = Int(cpu * 24_000); p.up = Int(cpu * 2_300)
                w.add(p, detail: age == 0 ? LiveDetail(m.agents, connection: m.network?.connection) : nil)
            }
            windows[m.id] = w
        }
        return windows
    }
}

typealias LiveMetric = SeriesRules.LiveField

extension SeriesRules.LiveField {
    var title: String { self == .network ? DashWords.network : self == .memory ? DashWords.memoryColumn : measure?.title ?? DashWords.working }
    func words(_ n: Double) -> String {
        switch self {
        case .working: return Int(exactly: n).map(Figures.number) ?? DashWords.unknown
        case .network:
            return say("Dash.rate", n < 1000 ? Figures.size(n, .bytes, 0) :
                n < 1e6 ? Figures.size(n / 1000, .kilobytes, 0) : Figures.size(n / 1e6, .megabytes, 1))
        default: return DashWords.percent(n)
        }
    }
}

struct LiveTrace: Identifiable {
    typealias Sample = SeriesRules.SeriesSample
    let id: String, name: String, ink: Color, dashed: Bool, loading: Bool
    var value = "", spoken = "", note = "", runs: [[Sample]] = []
    @MainActor init(_ index: Int, _ mac: MacNow, _ window: LiveWindow?, _ metric: LiveMetric) {
        id = mac.id; name = mac.title; ink = MacInk.colour(index); dashed = MacInk.isDashed(index)
        loading = mac.canAskLive && window == nil
        guard let w = window else { note = mac.canAskLive ? DashWords.readingGraph : mac.way; return }
        runs = SeriesRules.liveRuns(w.points, metric)
        if let p = w.points.last, let n = metric.read(p) {
            value = metric.words(n); spoken = PanelWords.join([metric.title, value])
            if metric == .network, let down = p.down, let up = p.up {
                let d = metric.words(Double(down)), u = metric.words(Double(up))
                value = "↓\(d)  ↑\(u)"
                spoken = PanelWords.join([say("Live.down", d), say("Live.up", u)])
            }
        } else { value = DashWords.unknown; spoken = value }
        if w.stale || !mac.canAskLive {
            if let at = w.cursor ?? w.lastKnownAt {
                note = PanelWords.lastRead(Date(timeIntervalSince1970: at).formatted(Date.FormatStyle(locale: Figures.locale).hour().minute().second()))
            } else { note = mac.canAskLive ? DashWords.noReadingsSent : mac.way }
        } else {
            note = say("Live.every", Figures.pause(Double(w.every)))
        }
    }
    static func joins(_ a: LivePoint, _ b: LivePoint) -> Bool { SeriesRules.joins(a, b) }
}

/// Build the paths only on a reading or a resize. Between readings only their horizontal position changes.
struct LivePlot: View {
    let lines: [LiveTrace], metric: LiveMetric, now: Date, moves: Bool
    private var top: Double {
        guard metric == .working || metric == .network else { return 100 }
        let peak = lines.flatMap(\.runs).joined().map(\.value).max() ?? 0
        return metric == .working ? DayLine.countTop(peak) : TimeGraph.niceTop(peak)
    }
    var body: some View {
        let ceiling = top
        HStack(spacing: 8) {
            VStack(alignment: .trailing, spacing: 0) {
                Text(metric.words(ceiling))
                Spacer(); Text(metric.words(ceiling / 2))
                Spacer(); Text(metric.words(0))
            }.fixedSize(horizontal: true, vertical: false).padding(.bottom, 22)
            GeometryReader { proxy in
                let size = proxy.size
                let width = max(0, size.width - 4)  // leave the newest dot whole
                let layer = plot(size, width, ceiling)
                ZStack(alignment: .topLeading) {
                    VStack(spacing: 0) {
                        Divider(); Spacer(); Divider(); Spacer(); Divider()
                    }.padding(.top, 7).padding(.bottom, 29)
                    if moves {
                        TimelineView(.animation(minimumInterval: 0.125)) { frame in
                            let shift = -width * CGFloat(frame.date.timeIntervalSince(now) / LiveWindow.seconds)
                            layer.offset(x: shift); times(size, width, shift)
                        }
                    } else { layer; times(size, width, 0) }
                }
                .frame(width: size.width, height: size.height, alignment: .leading).clipped()
            }
        }
        .font(ChartType.small).monospacedDigit().foregroundStyle(PanelLook.quiet)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(PanelWords.join([metric.title, say("Live.recent"), metric == .network ? say("Live.combined") : nil]))
        .accessibilityValue(lines.map { PanelWords.join([$0.name, $0.spoken, $0.note]) }.joined(separator: ", "))
    }

    /// The times move with the line. One stands only while all of it is on the plot, so no edge ever cuts through a figure.
    private func times(_ size: CGSize, _ width: CGFloat, _ shift: CGFloat) -> some View {
        let end = now.timeIntervalSince1970, interval = size.width < 430 ? 180.0 : 120.0
        let first = ((end - LiveWindow.seconds) / interval).rounded(.up) * interval
        return ZStack {
            ForEach(Array(stride(from: first, through: end + interval, by: interval)), id: \.self) { at in
                let text = PanelWords.clock(Date(timeIntervalSince1970: at)), half = ChartType.width(text) / 2
                let x = width * CGFloat(1 - (end - at) / LiveWindow.seconds) + shift
                Text(text).font(ChartType.axis).fixedSize().position(x: x, y: size.height - 8).opacity(x >= half && x + half <= size.width ? 1 : 0)
            }
        }
    }
    private func plot(_ size: CGSize, _ width: CGFloat, _ top: Double) -> some View {
        let end = now.timeIntervalSince1970, height = size.height - 36
        func x(_ at: Double) -> CGFloat { width * CGFloat(1 - (end - at) / LiveWindow.seconds) }
        let strokes = lines.map { line -> (Path, Color, Bool, CGPoint?) in
            var path = Path(), last: CGPoint?
            for run in line.runs {
                for (i, sample) in run.enumerated() {
                    let point = CGPoint(x: x(sample.at), y: 7 + height * CGFloat(1 - sample.value / top))
                    if i == 0 { path.move(to: point) }
                    path.addLine(to: point); last = point
                }
            }
            return (path, line.ink, line.dashed, last)
        }
        return ZStack(alignment: .topLeading) {
            ForEach(Array(strokes.enumerated()), id: \.offset) { _, s in
                s.0.stroke(s.1, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round, dash: s.2 ? [6, 4] : []))
                if let p = s.3 {
                    Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)).fill(s.1)
                }
            }
        }
        .frame(width: size.width * 1.5, height: size.height, alignment: .topLeading).oneDrawing()
    }
}
