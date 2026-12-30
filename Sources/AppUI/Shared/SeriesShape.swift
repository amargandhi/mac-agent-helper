import Foundation
import HelperCore

/// What a Mac was doing, as recorded in `state/<mac>`.
enum MacState: Int, Sendable { case noReply = 0, idle, working, waiting, fault, noRecord = -1
    init(_ v: Double?) { self = v.flatMap { MacState(rawValue: Int($0.rounded())) } ?? .noRecord }   // no sample is not the same as no reply, which is 0
    var words: String {
        switch self { case .noReply: say("SeriesShape.noReply.noReply"); case .idle: say("SeriesShape.idle.onNoAgents"); case .working: say("SeriesShape.working.agentsWorking"); case .waiting: say("SeriesShape.waiting.waitingForYou"); case .fault: say("SeriesShape.fault.fault"); case .noRecord: say("SeriesShape.noRecord.nothingRecorded") }
    }
}
struct StateSpan: Equatable, Sendable { var from: Date; var to: Date; var state: MacState }

enum SeriesShape {
    /// Samples further apart than this were not taken in between, so nothing may be drawn there.
    static func maxGap(_ p: [SeriesPoint]) -> TimeInterval {
        let steps = zip(p.dropFirst(), p).map { $0.at.timeIntervalSince($1.at) }.sorted()
        return max(600, (steps.isEmpty ? 0 : steps[steps.count / 2]) * 3)
    }

    /// Joined-up spans covering all of `from...to`. Time with no samples is "nothing recorded", never idle.
    static func spans(_ all: [SeriesPoint], from: Date, to: Date) -> [StateSpan] {
        var out: [StateSpan] = []
        func add(_ a: Date, _ b: Date, _ s: MacState) {
            let a = max(a, from), b = min(b, to); guard b > a else { return }
            if let l = out.last, l.state == s { out[out.count - 1].to = b } else { out.append(.init(from: a, to: b, state: s)) }
        }
        let p = all.sorted { $0.at < $1.at }, gap = maxGap(p)
        guard let first = p.first else { return [.init(from: from, to: to, state: .noRecord)] }
        add(from, first.at, .noRecord)
        for (i, x) in p.enumerated() {
            let next = i + 1 < p.count ? p[i + 1].at : to
            let end = next.timeIntervalSince(x.at) > gap ? x.at.addingTimeInterval(gap / 3) : next
            add(x.at, end, MacState(x.value)); add(end, next, .noRecord)
        }
        return out
    }

    /// Unbroken runs of real values. Breaks at nil, at a long silence and, when asked, at a limit reset.
    static func runs(_ all: [SeriesPoint], breakAtReset: Bool = false) -> [[(at: Date, value: Double)]] {
        let p = all.sorted { $0.at < $1.at }, gap = maxGap(p)
        var out: [[(at: Date, value: Double)]] = [], run: [(at: Date, value: Double)] = []
        for x in p {
            guard let v = x.value else { if !run.isEmpty { out.append(run); run = [] }; continue }
            if let l = run.last, x.at.timeIntervalSince(l.at) > gap || (breakAtReset && l.value - v > 5) { out.append(run); run = [] }
            run.append((x.at, v))
        }
        if !run.isEmpty { out.append(run) }
        return out
    }
}
