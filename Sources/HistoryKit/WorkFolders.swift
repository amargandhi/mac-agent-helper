import Foundation
import HelperCore

extension HistoryEngine: WorkFolderListing {
    /// The folders chats ran in, the newest first, from what was already counted. Claude Code keeps the chats of one folder together and says the folder only inside them, so one of each is opened, and only its first lines.
    public func workFolders(days: Double, limit: Int) async -> [String] {
        try? await prepare()
        let from = Date().timeIntervalSince1970 - days * 86400
        guard let rows = try? await context.db.run("SELECT path,modified,iif(json_valid(CAST(mark AS TEXT)),json_extract(CAST(mark AS TEXT),'$.state.cwd'),NULL) cwd FROM usage_file WHERE modified>=? ORDER BY modified DESC", [.real(from)]) else { return [] }
        return await Task.detached(priority: .utility) {
            var out: [String] = [], seen: Set<String> = [], boxes: Set<String> = []
            for r in rows where out.count < limit {
                guard let path = r["path"]?.string else { continue }; var f = r["cwd"]?.string
                if f == nil, let p = path.range(of: "/projects/") {
                    guard let end = path[p.upperBound...].firstIndex(of: "/"), !path.contains("/subagents/"), boxes.insert(String(path[..<end])).inserted else { continue }; f = UsageStore.place(in: path)?.cwd
                }
                if let f, Clean.allowed(f), seen.insert(f).inserted { out.append(f) }
            }
            return out
        }.value
    }
}
