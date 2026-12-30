import AppKit
import HelperCore

/// The one button about Tailscale: it opens Tailscale, where its owner signs in or switches it on. This app changes nothing there.
@MainActor public enum TailscaleApp {
    public static let download = URL(string: "https://tailscale.com/download/mac")!
    public enum Offer: String, Sendable { case open, get }
    /// nil: nothing to do, or nothing a button could do (only a command is there, and a person has no window for it).
    public static func offer(_ t: Tailnet?) -> Offer? {
        switch t?.state { case nil, .on, .starting, .unknown: nil; case .absent: .get; case .off, .signedOut, .waiting: t?.app == nil ? nil : .open }
    }
    /// Only for this Mac's own reading: the path of another Mac's app means nothing here.
    @discardableResult public static func act(_ t: Tailnet?) -> Bool {
        switch offer(t) {
        case .open: NSWorkspace.shared.open(URL(filePath: t!.app!))
        case .get: NSWorkspace.shared.open(download)
        case nil: false
        }
    }
}

/// The words for it, for any window. No address, no name of a network, no other Mac's node.
enum TailscaleSaid {
    static func line(_ t: Tailnet?) -> String? {
        guard let t else { return nil }; if t.copies > 1 { return say("Tailscale.two") }
        return switch t.state { case .on: say("Tailscale.on"); case .off: say("Tailscale.off"); case .signedOut: say("Tailscale.signedOut"); case .waiting: say("Tailscale.waiting"); case .starting: say("Tailscale.starting"); case .absent: say("Tailscale.absent"); case .unknown: say("Tailscale.unknown") }
    }
    /// Beside another Mac's name, and only when it is not reached the usual way.
    static func way(_ m: MacSnapshot?) -> String? { m?.state == .live && m?.way?.kind == .tailscale ? say("Tailscale.way") : nil }
}
enum HereSaid {
    static func until(_ m: MacSnapshot?, now: Date = Date()) -> String? { m?.here.flatMap { $0.holds(at: now) ? say("Here.until", When.at($0.until)) : nil } }
    /// The next whole hours, soonest first: what a person means by "until four".
    static func choices(_ now: Date = Date()) -> [Date] {
        guard let first = Calendar.current.nextDate(after: now.addingTimeInterval(1800), matching: DateComponents(minute: 0, second: 0), matchingPolicy: .nextTime) else { return [] }
        return [0, 1, 2, 3, 5, 7].map { first.addingTimeInterval($0 * 3600) }
    }
}
