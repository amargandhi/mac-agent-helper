import Foundation
import HelperCore

/// Putting the app on another Mac. `MacAgentHelper install --on NAME` runs the installer itself. It asks here first, and says here when it is done.
extension Router {
    func install(_ id: String, _ args: Args, _ who: Who) async throws -> Answer {
        if let k = args.keys.sorted().first(where: { !["on", "owner_said", "replace_newer", "installed"].contains($0) }) { throw Failure(.usage, "\(Say.quote(k, max: 30)) does not go with install. Nothing was done.") }
        let name = try args.need("on", max: 200), done = try args.flag("installed") ?? false, newer = try args.flag("replace_newer") ?? false
        guard !name.hasPrefix("-"), name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "_.@-".contains($0)) }) else { throw Failure(.usage, "Give a Mac on the list or one plain SSH name. Nothing was done.") }
        let c = await ctx.config.value, shown = Say.quote(name, max: 40), known = c.peers.first { $0.id == name } ?? c.peers.first { $0.hosts.contains(name) }
        guard name != c.macID else { throw Failure(.usage, "That is this Mac. Nothing was done.", fix: "MacAgentHelper install") }
        guard done else {
            await hub.log("mac", "\(Say.tool(who.agent)) may install the app on \(shown)\(newer ? ", over a newer version" : "").")
            return Answer(req: id, text: "The app may be installed on \(shown). Nothing was changed.", data: .object(["allowed": true]))
        }
        // Its helper answers now, so the list gets the ID and the name that Mac gives itself. Its chats stay where they are until somebody chooses.
        let r = known == nil ? try await s.sync.addPeer(PeerSpec(id: "", title: "", hosts: [name]), PeerAdd()) : nil, p = r?.peer ?? known!, title = Say.quote(p.title, max: 40)
        await hub.refreshConfig(); await hub.log("mac", "The app was installed on \(title)\(r?.isNew == true ? ", which was added to the list" : "")."); Task(executorPreference: Lanes.work) { await self.hub.refreshPeers() }
        return Answer(req: id, text: r?.isNew == true ? "\(title) was added. Its chats are not copied here." : "\(title) is on the list.", data: Wire.value(p), next: ["MacAgentHelper setup --on \(p.id)"])
    }
    /// Taking the app away from this Mac. The remover in the app does it, and asks here first. Only a person gets this far, see `checkAccess`.
    func uninstall(_ id: String, _ args: Args) async throws -> Answer {
        if let k = args.keys.sorted().first { throw Failure(.usage, "\(Say.quote(k, max: 30)) does not go with uninstall. Nothing was done.") }
        await hub.log("mac", "The owner asked to remove Mac Agent Helper from this Mac.")
        return Answer(req: id, text: "Mac Agent Helper may be removed from this Mac. Nothing was changed.", data: .object(["allowed": true]))
    }
}
