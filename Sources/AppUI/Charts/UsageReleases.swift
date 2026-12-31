import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// Selected public announcements, recorded as calendar days. No network lookup, telemetry or inference from private history.
struct UsageRelease: Identifiable, Equatable {
    let provider: Provider
    let name: String
    let day: Int
    var id: String { name }
    init(_ provider: Provider, _ name: String, _ day: Int) {
        self.provider = provider; self.name = name; self.day = day
    }
    static let known: [UsageRelease] = [
        .init(.claude, "Claude Opus 4.6", 20260205),
        .init(.codex, "GPT-5.3-Codex", 20260205),
        .init(.claude, "Claude Sonnet 4.6", 20260217),
        .init(.antigravity, "Gemini 3.1 Pro", 20260219),
        .init(.codex, "GPT-5.4", 20260305),
        .init(.claude, "Claude Opus 4.7", 20260416),
        .init(.codex, "GPT-5.5", 20260423),
        .init(.antigravity, "Gemini 3.5 Flash", 20260519),
        .init(.claude, "Claude Opus 4.8", 20260528),
        .init(.claude, "Claude Sonnet 5", 20260630),
        .init(.codex, "GPT-5.6", 20260709),
        .init(.claude, "Claude Opus 5", 20260724),
        .init(.codex, "GPT-6 Astra", 20260903),
        .init(.claude, "Claude Opus 5.5", 20260922),
        .init(.codex, "GPT-6 Sol", 20260922),
        .init(.codex, "GPT-6 Luna", 20260922),
        .init(.claude, "Claude Sonnet 5.5", 20260928),
        .init(.codex, "GPT-6.1 Sol", 20260929),
        .init(.claude, "Claude Haiku 5.5", 20261007),
        .init(.codex, "GPT-6.2 Astra", 20261117),
        .init(.codex, "GPT-6.2 Sol", 20261117),
        .init(.antigravity, "Gemini 4 Neon", 20261118),
        .init(.codex, "GPT-6.3 Astra", 20261211),
        .init(.claude, "Claude Opus 5.6", 20261221),
        .init(.claude, "Claude Sonnet 5.6", 20261221)
    ]

    struct Mark: Equatable, Identifiable {
        let index: Int, date: Date
        var models: [UsageRelease]
        var names: [String] { models.map(\.name) }
        var id: Int { index }
        var label: String { names.joined(separator: " · ") }
    }

    static func marks(_ bars: [UsageBar], query: UsageQuery, zone: TimeZone) -> [Mark] {
        guard let start = bars.first?.from, let end = bars.last?.to else { return [] }
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        let first = c.startOfDay(for: start)
        var result: [Mark] = []
        for release in known {
            if let p = query.provider, release.provider != p { continue }
            if let ps = query.providers, !ps.contains(release.provider) { continue }
            if let model = query.model, !release.matches(model) { continue }
            let day = release.day
            guard let date = c.date(from: DateComponents(year: day / 10000, month: day / 100 % 100, day: day % 100)),
                  date >= first, date < end,
                  let index = bars.firstIndex(where: { c.isDate($0.from, inSameDayAs: date) }) else { continue }
            if result.last?.index == index {
                result[result.count - 1].models.append(release)
            } else {
                result.append(Mark(index: index, date: date, models: [release]))
            }
        }
        return result
    }

    func matches(_ model: String) -> Bool {
        func words(_ string: String) -> [Substring] {
            string.lowercased().split { !$0.isLetter && !$0.isNumber }
        }
        let actual = words(model), expected = words(name)
        guard actual.starts(with: expected) else { return false }
        // A date suffix is an alias. A further version component is a different release.
        guard let next = actual.dropFirst(expected.count).first else { return true }
        return next.first?.isNumber != true || next.count >= 4
    }
}

struct UsageReleaseButton: View {
    @Bindable var store: DashStore
    let marks: [UsageRelease.Mark], stops: [Double]
    @State private var open = false
    var body: some View {
        Button { open.toggle() } label: {
            Label(say("Usage.announcements"), systemImage: store.showsReleases ? "flag.fill" : "flag")
                .font(ChartType.small)
        }.buttonStyle(.borderless)
        .keyboardPopover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(say("Usage.showReleases"), isOn: $store.showsReleases).toggleStyle(.switch)
                Text(say("Usage.releaseHint")).foregroundStyle(.secondary).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Divider()
                if marks.isEmpty {
                    Text(say("Usage.noReleases")).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(marks.reversed()) { mark in
                            Button {
                                store.showsReleases = true
                                store.usageCursor.pinned = stops[mark.index]
                                open = false
                            } label: {
                                HStack(alignment: .firstTextBaseline, spacing: 10) {
                                    Text(mark.date.formatted(Figures.date.day().month(.abbreviated).year()))
                                        .monospacedDigit().foregroundStyle(.secondary)
                                    Spacer(minLength: 0)
                                    Text(verbatim: mark.names.joined(separator: "\n")).multilineTextAlignment(.trailing)
                                }.padding(.vertical, 4).contentShape(.rect)
                            }.buttonStyle(.plain)
                        }
                    }
                }.frame(height: min(250, CGFloat(marks.reduce(0) { $0 + $1.names.count }) * 32))
            }.padding(16).frame(width: 336)
        }
    }
}
