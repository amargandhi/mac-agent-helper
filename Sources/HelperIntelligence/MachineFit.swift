import Foundation
import HelperCore

/// Judge a saved snapshot without contacting the Mac or starting a job.
package enum MachineFit {
    package struct Verdict: Sendable {
        package let answer: Room.Answer
        package let why: [String]
        package init(answer: Room.Answer, why: [String]) { self.answer = answer; self.why = why }
    }

    /// The answer that everybody gives, and on top of it only what this job writes to the startup disk.
    package static func verdict(_ m: MacSnapshot, wantGB: Double = 0, bytes: Int64? = nil) -> Verdict {
        let base = m.readiness, want = bytes ?? Int64((wantGB * 1e9).rounded(.up))
        if m.state == .live, m.host != nil, let d = m.drives.startupDisk, d.spaceKnown != false, d.spareBytes >= 0, short(d, want) {
            return .init(answer: .no, why: Array((["only \(Text.bytes(d.spareBytes)) usable above its minimum"] + (base.answer == .no ? base.why : [])).prefix(2)))
        }
        return .init(answer: base.answer, why: base.why)
    }
    /// Exactly full to the minimum still fits. No bytes asked for only needs the minimum itself.
    package static func short(_ d: DriveInfo, _ want: Int64) -> Bool { let (left, over) = d.spareBytes.subtractingReportingOverflow(want); return over || left < 0 }

    /// A job whose needs are known. Any other name is only judged by room.
    package enum Job: String, Sendable { case xcode, build = "ios-build", simulator = "ios-simulator"
        package var needs: [(id: String, title: String)] { [("xcode/xcode", "Xcode"), ("xcode/licence", "The Xcode licence"), ("xcode/first-launch", "Xcode set-up")] + (self == .simulator ? [("xcode/simulators", "An iOS simulator")] : []) }
        /// Checked every ten minutes on each Mac, and given a minute to arrive.
        package static let counts: TimeInterval = 660
        /// Something known to stop the job comes first, then no room, then whatever is not known. Only then can it be yes or tight.
        package func verdict(_ m: MacSnapshot, _ room: Verdict, _ now: Date) -> Verdict {
            var stops: [String] = [], unknown: [String] = []
            for n in needs {
                // Fit accepts older Xcode checks, but keeps CanCheck's tolerance for a clock ahead.
                guard let c = m.can?.first(where: { $0.id == n.id }),
                      (-CanCheck.counts...Self.counts).contains(now.timeIntervalSince(c.at)) else { unknown.append("\(n.title) was not checked lately"); continue }
                switch c.last ?? c.answer {
                case .no: stops.append(["xcode/xcode": "Xcode is not ready to use", "xcode/licence": "the Xcode licence is not accepted", "xcode/first-launch": "Xcode has not finished setting itself up"][n.id] ?? "no simulator system is installed")
                case .unknown: unknown.append("\(n.title) could not be checked")
                case .yes: if n.id == "xcode/simulators" { if let ids = c.ids { if !ids.contains(where: { $0.hasPrefix("com.apple.CoreSimulator.SimRuntime.iOS-") }) { stops.append("no iOS simulator is installed") } } else { unknown.append("\(n.title) could not be checked") } }
                }
            }
            if m.host?.readings?.isSimulatorStarting(at: now) == true { stops.append("a simulator is starting") }
            if !stops.isEmpty { return .init(answer: .no, why: Array((stops + (room.answer == .no ? room.why : [])).prefix(2))) }
            if room.answer == .no || room.answer == .unknown { return room }
            return unknown.isEmpty ? room : .init(answer: .unknown, why: Array(unknown.prefix(1)))
        }
    }
}
