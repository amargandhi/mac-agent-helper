import Foundation
import HelperCore
import HelperFacts

extension Router {
    private static let features = Capabilities(major: 1, minor: 0,
        features: [Capabilities.summary, Capabilities.revisions, Capabilities.icon, Capabilities.series, Capabilities.live, Capabilities.request, Capabilities.snooze],
        limits: ["live_points": 320, "series_names": 60, "request_id_bytes": 128])

    func link(_ args: Args) async throws -> Answer? {
        guard let word = args["link"] else { return nil }
        switch word.string {
        case "features": return Answer(req: "", data: .object(["link": Wire.value(Self.features)]))
        case "summary":
            let since = try args.text("since", max: 40)
            func unchanged(_ mark: String) -> Answer { Answer(req: "", text: "Unchanged.", data: .object(["unchanged": true, "revision": .string(mark)])) }
            if let since, await hub.isStill("summary", since) { return unchanged(since) }
            let (f, stamp, until) = await hub.stamped(), now = Date()
            var bytes = Wire.bytes(SummaryFacts.summary(f, now: now))
            guard bytes.last == 125 else { throw Failure(.failed, "The summary could not be created.", fix: "Try again.", retry: "safe") }
            bytes.removeLast(); bytes.append(contentsOf: ",\"link\":1}".utf8)
            let rev = Revision.of(bytes)
            let due = f.needs.compactMap(\.snoozedUntil).filter { $0 > now }.min()
            await hub.keep("summary", rev, stamp: stamp, until: min(until, due ?? until))
            return since == rev ? unchanged(rev) : Answer(req: "", raw: Revision.marked(bytes, rev))
        default: throw Failure(.usage, "Use features or summary after link.")
        }
    }
}
