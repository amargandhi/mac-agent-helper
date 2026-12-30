import Foundation
import HelperCore

private typealias MountRow = statfs          // the type; the function has the same name

/// A drive that got another name in Finder, or came back as "Archive 1", is still the drive that was chosen. Only its lasting ID says so, never its name.
extension CopyDrive {
    /// Where the folder of this place is now. Nil: the drive is not here, or more than one says it is that drive.
    private static func found(_ r: StorageRoot, _ drive: String) -> String? {
        guard let rest = besideTheDrive(r.path) else { return nil }
        func text<T>(_ t: T) -> String { withUnsafeBytes(of: t) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }
        // The table macOS keeps: asking for it touches no drive that hangs.
        let n = getfsstat(nil, 0, MNT_NOWAIT); guard n > 0 else { return nil }; var all = [MountRow](repeating: MountRow(), count: Int(n) + 4); let got = getfsstat(&all, Int32(all.count * MemoryLayout<MountRow>.stride), MNT_NOWAIT)
        let here = all.prefix(Int(max(0, got))).filter { m in
            let at = text(m.f_mntonname); guard at.hasPrefix("/Volumes/"), at.split(separator: "/").count == 2, !at.hasPrefix("/Volumes/."), m.f_flags & UInt32(MNT_RDONLY) == 0 else { return false }
            if drive.lowercased().hasPrefix("net:") { let from = text(m.f_mntfromname), share = (from.split(separator: "@").last.map(String.init) ?? from).trimmingCharacters(in: ["/"]); return m.f_flags & UInt32(MNT_LOCAL) == 0 && "net:\(share.removingPercentEncoding ?? share)".lowercased() == drive.lowercased() }
            return m.f_flags & UInt32(MNT_LOCAL) != 0 && volume(at)?.lowercased() == drive.lowercased()
        }.map { text($0.f_mntonname) }
        guard here.count == 1 else { return nil }; var x = r; x.path = here[0] + rest; x.driveID = drive; return (try? identify(x)) != nil ? x.path : nil
    }
    /// What comes after the name of the drive. Nil: a folder on this Mac's own drive.
    static func besideTheDrive(_ path: String) -> String? { let p = path.split(separator: "/"); return path.hasPrefix("/Volumes/") && p.count >= 2 ? p.dropFirst(2).map { "/" + $0 }.joined() : nil }
    static func now(_ r: StorageRoot, _ drive: String, within seconds: Double = 5, on clock: Deadlines = .shared) async -> String? {
        await now(within: seconds, on: clock) { found(r, drive) }
    }
    static func now(within seconds: Double, on clock: Deadlines = .shared, _ work: @escaping @Sendable () -> String?) async -> String? {
        await withCheckedContinuation { c in
            let once = One(c, clock: clock)
            once.arm(clock.after(seconds) { once.say(nil) })
            OwnThread.run { once.say(work()) }
        }
    }
    private final class One: @unchecked Sendable {
        let lock = NSLock(); let clock: Deadlines; var c: CheckedContinuation<String?, Never>?; var token: UInt64?
        init(_ c: CheckedContinuation<String?, Never>, clock: Deadlines) { self.c = c; self.clock = clock }
        func arm(_ id: UInt64) { lock.lock(); let done = c == nil; if !done { token = id }; lock.unlock(); if done { clock.cancel(id) } }
        func say(_ p: String?) { lock.lock(); let k = c; c = nil; let id = token; token = nil; lock.unlock(); if let id { clock.cancel(id) }; k?.resume(returning: p) }
    }
}

extension CopiesEngine {
    /// Every place in use goes along with its drive. The same step can be taken again after it was cut off anywhere.
    func follow() async {
        let (plan, _) = await choices(), c = await context.config.value, ids = Set([plan.place, plan.backup, await state().active, await state(Self.second).active].compactMap(\.self)).subtracting([HistoryPlan.here])
        for r in c.roots where ids.contains(r.id) {
            guard let b = try? await ledger.bound(r.id), r.driveID == nil || r.driveID!.lowercased() == b.drive.lowercased(), let rest = CopyDrive.besideTheDrive(r.path), CopyDrive.besideTheDrive(b.path) == rest else { continue }
            var mine = r; mine.driveID = b.drive; let isHere = await answers(mine, 5); if isHere, b.path == r.path { continue }
            // Here, and noted under its old name: another part of the helper has changed the setting already.
            guard let p = isHere ? r.path : await CopyDrive.now(r, b.drive) else { continue }
            // Where a tool's own chats lie on that drive as well, every path of theirs has to change with the setting. StorageKit does that.
            if p != r.path { let used = (try? await context.db.run("SELECT 1 AS n FROM kv WHERE k LIKE 'storage/%' AND instr(v,?)>0 LIMIT 1", [.text("\"rootID\":\"\(r.id)\"")])) ?? [[:]]; guard used.isEmpty else { continue } }
            let new = CopyLedger.Bound(drive: b.drive, path: p), note = CopyRun.waiting(r.id, base).deletingLastPathComponent().appending(path: "drive")
            do {
                if !absent(note) { try WholeFile.save(Data((new.drive + "\n" + new.path).utf8), to: note) }
                try await context.db.run("UPDATE copies_place SET path=? WHERE place=?", [.text(p), .text(r.id)])
                if p != r.path { let id = r.id, old = r.path; try await context.config.update { c in if let i = c.roots.firstIndex(where: { $0.id == id && $0.path == old }) { c.roots[i].path = p } } }
            } catch { continue }          // looked at again the next time
        }
    }
}
