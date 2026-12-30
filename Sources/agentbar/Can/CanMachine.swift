import Darwin
import Foundation
import HelperCore

/// What is the same for every agent on this Mac.
extension CanProbe {
    // MARK: Xcode
    func xcode() -> [CanCheck] {
        let sel = run("/usr/bin/xcode-select", ["-p"]), dir = sel.out.trimmingCharacters(in: .whitespacesAndNewlines)
        let apps = ((try? FileManager.default.contentsOfDirectory(atPath: "/Applications")) ?? []).filter { $0.hasPrefix("Xcode") && $0.hasSuffix(".app") }.sorted()
        func version(_ app: String) -> String { (NSDictionary(contentsOfFile: app + "/Contents/Info.plist")?["CFBundleShortVersionString"] as? String).map { Text.safe($0, max: 20) } ?? "version unknown" }
        guard !sel.timedOut else { return [CanCheck("xcode", "xcode", "Xcode", .unknown, late, next: "xcode-select -p")] }
        guard sel.ok, let r = dir.range(of: ".app/Contents/Developer") else {
            // Only that one folder is the Command Line Tools. Anything else is somebody's own choice, and what it holds is not known.
            if sel.ok, dir != "/Library/Developer/CommandLineTools" { return [CanCheck("xcode", "xcode", "Xcode", .unknown, "Developer tools are selected at \(quoted(dir)), which this check does not know.", next: "xcodebuild -version")] }
            if let a = apps.first { return [CanCheck("xcode", "xcode", "Xcode", .no, "Xcode \(version("/Applications/" + a)) is installed, but \(sel.ok ? "the Command Line Tools are" : "nothing is") selected.", next: Self.useOnce(a))] }
            return [CanCheck("xcode", "xcode", "Xcode", .no, sel.ok ? "The Command Line Tools are selected and no Xcode is in Applications. An iOS build needs Xcode." : "No Apple developer tools are selected, and no Xcode is in Applications.", next: "Ask the owner to install Xcode.")]
        }
        let app = String(dir[..<r.lowerBound]) + ".app", others = apps.filter { "/Applications/" + $0 != app }.map { "\(Text.safe($0, max: 40)) \(version("/Applications/" + $0))" }
        let build = dir + "/usr/bin/xcodebuild"
        return Self.together([
            { CanCheck("xcode", "xcode", "Xcode", .yes, "\(version(app)) is selected, at \(app).\(others.isEmpty ? "" : " Also here: \(others.joined(separator: ", ")).")") },
            { let l = run(build, ["-license", "check"]), refused = !l.ok && !l.timedOut && (l.status == 69 || l.out.lowercased().contains("license"))
                return CanCheck("xcode", "licence", "Xcode licence", l.ok ? .yes : refused ? .no : .unknown, l.timedOut ? late : l.ok ? "Accepted." : refused ? "Not accepted, so builds will stop." : "The licence check failed.", next: l.ok ? nil : !refused ? "xcodebuild -license check" : "Only the owner can accept it: sudo xcodebuild -license") },
            { let f = run(build, ["-checkFirstLaunchStatus"]); return CanCheck("xcode", "first-launch", "Xcode set-up", f.timedOut ? .unknown : f.ok ? .yes : .no, f.timedOut ? late : f.ok ? "Finished." : "Xcode has not finished setting itself up.", next: f.ok ? nil : f.timedOut ? "xcodebuild -checkFirstLaunchStatus" : "Ask the owner to open Xcode once.") },
            {
                let s = run(dir + "/usr/bin/simctl", ["list", "-j", "runtimes"])
                guard s.ok, let j = try? JSONSerialization.jsonObject(with: Data(s.out.utf8)) as? [String: Any], let all = j["runtimes"] as? [[String: Any]] else { return CanCheck("xcode", "simulators", "Simulators", .unknown, s.timedOut ? late : "simctl gave no list.", next: "xcrun simctl list runtimes") }
                let ready = all.filter { $0["isAvailable"] as? Bool == true }, ids = ready.compactMap { ($0["identifier"] as? String).map { Text.safe($0, max: 80) } }.sorted()
                let names = Set(ready.compactMap { ($0["name"] as? String).map { Text.safe($0, max: 30) } }).sorted()
                var c = names.isEmpty ? CanCheck("xcode", "simulators", "Simulators", .no, "No simulator system is installed.", next: "Ask the owner before downloading one: xcodebuild -downloadPlatform iOS. It is several GB.") : CanCheck("xcode", "simulators", "Simulators", .yes, "\(names.joined(separator: ", ")).")
                c.ids = ids; return c
            }
        ])
    }

    /// How to use an Xcode that is not selected, for one command. The name is somebody's own, so it is quoted for the shell, and left out when showing it would change it.
    static func useOnce(_ app: String) -> String {
        let shown = Text.safe(app, max: 60); guard shown == app else { return "Set DEVELOPER_DIR to the Contents/Developer folder inside that Xcode, for one command. That needs no sudo." }
        return "DEVELOPER_DIR='/Applications/\(shown.replacingOccurrences(of: "'", with: "'\\''"))/Contents/Developer' xcodebuild … uses it for one command, without sudo."
    }

    // MARK: Drives. The kernel's own list is read without touching any drive. Each network drive is then tried by a program that can be left behind.
    static func mounts() -> [statfs] {
        let n = getfsstat(nil, 0, MNT_NOWAIT); guard n > 0 else { return [] }
        var list = Array(repeating: statfs(), count: Int(n) + 8)
        let got = getfsstat(&list, Int32(list.count * MemoryLayout<statfs>.stride), MNT_NOWAIT)
        return Array(list.prefix(max(0, Int(got))))
    }
    static func text<T>(_ t: T) -> String { withUnsafeBytes(of: t) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }
    static let noDrives = "No network or external drive is mounted."
    func drives() -> [CanCheck] {
        let shown = Self.mounts().filter { $0.f_flags & UInt32(MNT_DONTBROWSE) == 0 && $0.f_flags & UInt32(MNT_ROOTFS) == 0 && !["autofs", "devfs"].contains(Self.text($0.f_fstypename)) }
        if shown.isEmpty { return [.none("drives", "Network and external drives", Self.noDrives)] }
        // Asked once for all of them, before any is tried.
        let earlier = shares && shown.contains { $0.f_flags & UInt32(MNT_LOCAL) == 0 } ? Self.earlierLooks() : ""
        return Self.together(shown.map { m in { var c = one(m, earlier); c.place = Self.text(m.f_mntonname); return c } })
    }
    private func one(_ m: statfs, _ earlier: String?) -> CanCheck {
        let path = Self.text(m.f_mntonname), name = (path as NSString).lastPathComponent, title = "Drive " + quoted(name)
        if m.f_flags & UInt32(MNT_LOCAL) != 0 { return CanCheck("drives", name, title, .yes, "\(Text.bytes(Int64(m.f_bavail) * Int64(m.f_bsize))) free, on this Mac\(m.f_flags & UInt32(MNT_RDONLY) != 0 ? ", read only" : "").") }
        guard shares else { return CanCheck("drives", name, title, .unknown, "A network drive. Only Mac Agent Helper asks it whether it answers, and that is not running.", next: "Open Mac Agent Helper.") }
        guard let earlier else { return CanCheck("drives", name, title, .unknown, "This Mac did not say whether an earlier check of it is still waiting, so it was not tried.") }
        return network(drive: path, id: name, title: title, earlier: earlier)
    }
    func network(drive path: String, id: String, title: String, look: String = "/usr/bin/stat", earlier: String = "") -> CanCheck {
        let dead = "Do not open or list it: the command could hang. Ask the owner to reconnect it. More: MacAgentHelper guide drive"
        if Self.stillWaiting(path, in: earlier) { return CanCheck("drives", id, title, .no, "Mounted but not answering. An earlier check of it is still waiting.", next: dead) }
        // A name nobody has asked for before: macOS cannot answer that from memory, as it does for df. Asking about a name opens nothing, so macOS has no question for the owner.
        let asked = run(look, ["-f", "%z", path + "/.agentbar-" + UUID().uuidString.prefix(8)])
        if asked.timedOut { return CanCheck("drives", id, title, .no, "Mounted but not answering. \(late)", next: dead) }
        // Only the exact end of the message counts: a name on the drive can hold the same words.
        guard asked.status == 1, asked.out.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix(": " + String(cString: strerror(ENOENT))) else { return CanCheck("drives", id, title, .no, "Mounted, but it gave an error: \(quoted(asked.out.components(separatedBy: ": ").last ?? "")).", next: dead) }
        let r = run("/bin/df", ["-k", path])
        if r.timedOut { return CanCheck("drives", id, title, .no, "Mounted but not answering. \(late)", next: dead) }
        guard r.ok, let row = r.out.split(separator: "\n").last?.split(separator: " "), row.count > 4 else { return CanCheck("drives", id, title, .no, "Mounted, but it gave an error: \(quoted(r.out)).", next: dead) }
        let numbers = row.compactMap { Int64($0) }; return CanCheck("drives", id, title, .yes, "Answers. \(numbers.count > 2 ? Text.bytes(numbers[2] * 1024) + " free" : "Free space unknown"), on the network.")
    }
    /// A check of this drive that was told to stop and could not. It is proof enough, and starting another would only add to it.
    static func stillWaiting(_ path: String, in ps: String) -> Bool {
        ps.split(separator: "\n").contains { $0.split(separator: " ").first == "1" && $0.contains(" " + path + "/.agentbar-") }
    }
    /// Checks that were left behind, one a line as `ps` prints them. `ps` itself is not used: it asks every program for its arguments, and on a
    /// very busy Mac it hung for over a minute. Here only this owner's own `stat` programs without a parent are asked. nil when macOS did not say in time.
    static func earlierLooks(_ name: String = "stat", within seconds: Double = 1) -> String? {
        final class Box: @unchecked Sendable { let lock = NSLock(), done = DispatchSemaphore(value: 0); var text: String? }
        let box = Box()
        Thread.detachNewThread {
            let n = proc_listallpids(nil, 0); var pids = [Int32](repeating: 0, count: Int(max(0, n)) + 256), lines: [String] = [], sure = n > 0
            let got = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.stride)); if got <= 0 { sure = false }
            var s = proc_bsdshortinfo(); let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
            for p in pids.prefix(Int(max(0, got))) where p > 1 && proc_pidinfo(p, PROC_PIDT_SHORTBSDINFO, 0, &s, size) == size {
                guard s.pbsi_ppid == 1, s.pbsi_uid == getuid(), text(s.pbsi_comm) == name else { continue }
                if let a = arguments(p) { lines.append("1 " + a.joined(separator: " ")) } else if kill(p, 0) == 0 { sure = false }
            }
            let all = sure ? lines.joined(separator: "\n") : nil; box.lock.withLock { box.text = all }; box.done.signal()
        }
        return box.done.wait(timeout: .now() + seconds) == .success ? box.lock.withLock { box.text } : nil
    }
    private static func arguments(_ pid: Int32) -> [String]? {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid], size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var b = [UInt8](repeating: 0, count: size); guard sysctl(&mib, 3, &b, &size, nil, 0) == 0, size > 4 else { return nil }
        let count = Int(b.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }); guard count > 0 else { return nil }
        // The program's path, padding, then its arguments. What follows them is private and is not looked at.
        let rest = b[4..<size].drop { $0 != 0 }.drop { $0 == 0 }
        return rest.split(separator: 0, maxSplits: count, omittingEmptySubsequences: false).prefix(count).map { String(decoding: $0, as: UTF8.self) }
    }

    // MARK: Free space
    /// Free bytes on the disk macOS runs from, from the kernel's own list.
    static func freeBytes() -> Int64? { mounts().first { text($0.f_mntonname) == "/System/Volumes/Data" }.map { Int64(clamping: $0.f_bavail) * Int64($0.f_bsize) } }
    static func space(free: Int64?, keep: Int64?) -> CanCheck { .space(free: free, keep: keep) }
}
