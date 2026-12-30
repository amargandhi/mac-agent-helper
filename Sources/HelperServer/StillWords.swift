import Foundation
import HelperCore

/// What is said of a part that stands still or is off, and of what was put right. Neon's words, 27 December 2026. In three languages in the project’s own notes.
public enum StillWords {
    static func name(_ part: String) -> String {
        switch part {
        case "host", "network", "condition", "readings": "this Mac's readings"
        case "agents": "active agents"
        case "tokens": "token counts"
        case "chats", "index", "shared", "record", "thin": "reading chats"
        case "accounts": "account limits"
        case "peers", "sync", "usage-peers", "macs": "other Macs"
        case "drives", "storage": "drives"
        case "copies", "small": "saved chats"
        case "vpn": "VPN status"
        case "awake": "keep awake"
        default: "prices and versions"
        }
    }
    static func lines(_ m: MacSnapshot) -> [String] {
        if StartLog.Part.allCases.allSatisfy({ p in m.still?.contains { $0.off == true && $0.part == p.id } == true }) {
            return ["The app closed several times in a row. For now, it only answers and shows what it already knows, and is not collecting anything new. It will try again on its own after 15 minutes. Nothing that was saved has been lost."]
        }
        var said: Set<String> = []
        return (m.still ?? []).compactMap { s in
            let n = name(s.part); guard said.insert(n).inserted else { return nil }
            if s.off == true { return "The app closed three times in a row while the part for \(n) was working, so that part stays off. The rest of the app is still working. The app will try it again on its own after 15 minutes." }
            guard let d = s.upTo else { return "The part for \(n) has paused. It is not known how recent the details are. The rest of the app is still working." }
            return "The part for \(n) has paused. What is shown goes up to \(Say.clock(d)). The rest of the app is still working."
        }
    }
    static func restarted(_ part: String, minutes: Int) -> String { "The part for \(name(part)) did not respond for \(minutes) minutes, so the app started again on its own. Nothing was interrupted." }
    public static func repaired(_ r: DatabaseCare.Repair) -> String {
        let next = r.cut.contains("kv") || r.cut.contains("setup_choice") ? "Review chat sharing, backups, iCloud status and agent access in Settings." : "Nothing needs doing."
        if r.fromBackup > 0, let d = r.backupAt { return "The app's own records were damaged and have been repaired, restoring \(r.fromBackup) entries using the saved copy from \(Say.clock(d)). Anything recorded after that may be missing. \(next) Your chats were never touched." }
        return "The app's own records were damaged and have been repaired, keeping \(r.rows) entries. \(next) Your chats were never touched."
    }
    public static func settings(from d: Date) -> String { "The app's settings were missing or damaged. The settings from \(Say.clock(d)) are being used again. Chat sharing, notifications and updates are off. Review them in Settings." }
}
