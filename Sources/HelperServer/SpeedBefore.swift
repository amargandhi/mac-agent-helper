import Foundation
import HelperCore

/// What is looked at again just before a speed test: a reading of a minute ago can be about another network, or another drive.
extension Router {
    /// How the other Mac is connected, asked at this moment. A hotspot it had when it last answered still counts. nil: not known.
    func connection(of id: String) async -> Connection? {
        _ = await hub.askNow([id])
        let m = await hub.fleet().macs.first { $0.id == id }, c = m?.network?.connection
        return m?.state == .live || c?.kind == .hotspot ? c : nil
    }
    func connectionHere() async -> Connection? {
        if await !hub.network.fresh(75) { await hub.refreshNetwork() }
        let n = await hub.network; return n.fresh(75) || n.value?.connection?.kind == .hotspot ? n.value?.connection : nil
    }
    static func isUnknown(_ c: Connection?) -> Bool { c == nil || c?.kind == .unknown }
    static func unknownWay(_ who: String) -> String { "Unable to check how \(who) is connected, so this could use mobile data." }

    /// Another drive of the same name can be at the same place by now. The list is read again, by each drive's own id, before anything is written.
    func readDrivesNow() async throws {
        let began = Date()
        for i in 0..<3 {
            if i > 0 { try await Task.sleep(for: .milliseconds(700)) }      // a look that was already going on
            await hub.refreshDrives()
            if let at = await hub.drives.at, at >= began, await hub.drives.fresh(75) { return }
        }
        throw Failure(.notMet, "The drives of this Mac are not read yet. Nothing was tested.", fix: "Try again in a minute.", retry: "safe")
    }
}
