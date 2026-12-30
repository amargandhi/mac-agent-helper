import Darwin
import Foundation
import HelperCore

/// One app or command found on this Mac.
struct FoundApp: Sendable, Equatable { var id: String, title: String, kind: VPNChoices.App.Kind, path: String?, command = false }

/// Looks in the usual places. Reads only each app's own description, never what is in it.
struct AppFinder: Sendable {
    var folders = ["/Applications", "/Applications/Utilities", NSHomeDirectory() + "/Applications", "/System/Cryptexes/App/System/Applications"]
    var commands = [NSHomeDirectory() + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", NSHomeDirectory() + "/.npm-global/bin", NSHomeDirectory() + "/.bun/bin"]

    func look() -> [FoundApp] {
        let fm = FileManager.default; var out: [FoundApp] = [], seen: Set<String> = []
        for a in VPNApp.routable { if let c = a.command, let at = commands.map({ $0 + "/" + c }).first(where: fm.isExecutableFile) { out.append(.init(id: a.id, title: a.title, kind: .agent, path: at, command: true)); seen.insert(a.id) } }
        for d in folders { for n in ((try? fm.contentsOfDirectory(atPath: d)) ?? []).sorted() where n.hasSuffix(".app") {
            let path = d + "/" + n; guard let i = Self.description(path), let id = i["CFBundleIdentifier"] as? String, !id.isEmpty, id.utf8.count < 200, id != "com.agenthelper.app" else { continue }
            let known = VPNApp.ofBundle(id), key = known?.id ?? id
            if let known, let at = out.firstIndex(where: { $0.id == known.id }) { if out[at].command { out[at].path = path }; continue }      // the command has the same name: the app's picture is the better one
            guard seen.insert(key).inserted else { continue }
            out.append(.init(id: key, title: known?.title ?? Text.safe(String(n.dropLast(4)), max: 40), kind: known != nil ? .agent : Self.isBrowser(i) || id.hasPrefix("com.apple.Safari.WebApp") ? .browser : .other, path: path, command: known?.takesVariables == true))
        } }
        let rank: [VPNChoices.App.Kind: Int] = [.agent: 0, .browser: 1, .other: 2], order = VPNApp.allCases.map(\.id)
        return out.sorted { a, b in (rank[a.kind]!, order.firstIndex(of: a.id) ?? 99, a.title.lowercased()) < (rank[b.kind]!, order.firstIndex(of: b.id) ?? 99, b.title.lowercased()) }
    }
    static func description(_ app: String) -> [String: Any]? { (try? Data(contentsOf: URL(fileURLWithPath: app + "/Contents/Info.plist"))).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] } }
    /// It says that it opens web pages. A website that Safari put in the Dock is an app of its own that says nothing, and is counted with the browsers.
    static func isBrowser(_ i: [String: Any]) -> Bool { (i["CFBundleURLTypes"] as? [[String: Any]] ?? []).contains { ($0["CFBundleURLSchemes"] as? [String] ?? []).contains { $0.lowercased() == "https" } } }
}

/// Which app a connection on this Mac belongs to.
enum Asker {
    private typealias Find = @convention(c) (pid_t) -> pid_t
    /// Safari's and other apps' web connections are made by a helper of macOS. This says whose helper it is. Nil on a macOS without it: then the websites' own rule decides.
    private static let owner: Find? = dlsym(dlopen(nil, RTLD_NOW), "responsibility_get_pid_responsible_for_pid").map { unsafeBitCast($0, to: Find.self) }
    private static let kept = Kept()
    static func bundle(_ pid: pid_t) -> String? {
        for p in [pid, owner?(pid) ?? 0] where p > 0 {
            var b = [CChar](repeating: 0, count: 4096); guard proc_pidpath(p, &b, 4096) > 0 else { continue }
            if let app = outermost(String(cString: b)) { return kept.id(app) }
        }
        return nil
    }
    /// The app itself, and not a helper inside it.
    static func outermost(_ path: String) -> String? { path.range(of: ".app/Contents/").map { String(path[..<$0.lowerBound]) + ".app" } }
    private final class Kept: @unchecked Sendable {
        private let lock = NSLock(); private var ids: [String: String] = [:]
        func id(_ app: String) -> String? {
            lock.lock(); let k = ids[app]; lock.unlock(); if let k { return k }
            guard let id = AppFinder.description(app)?["CFBundleIdentifier"] as? String else { return nil }
            lock.lock(); if ids.count > 200 { ids = [:] }; ids[app] = id; lock.unlock(); return id
        }
    }
}

/// A website as it was typed or pasted, down to its name.
enum SiteName {
    static func tidy(_ s: String) -> String? {
        var t = s.trimmingCharacters(in: .whitespaces).lowercased()
        if let r = t.range(of: "://") { guard ["https", "http"].contains(String(t[..<r.lowerBound])) else { return nil }; t = String(t[r.upperBound...]) }
        t = String(t.prefix { !"/?#".contains($0) }); guard !t.contains("@") else { return nil }
        if let c = t.firstIndex(of: ":") { guard t[t.index(after: c)...] == "443" else { return nil }; t = String(t[..<c]) }
        if t.hasSuffix(".") { t.removeLast() }; if t.hasPrefix("www."), t.filter({ $0 == "." }).count > 1 { t = String(t.dropFirst(4)) }
        // Never a whole country or a whole ending.
        let parts = t.split(separator: "."), wide: Set = ["co", "com", "org", "net", "ac", "gov", "edu", "ne", "or"]
        guard EngineTalk.rules([t]) != nil, !(parts.count == 2 && parts[1].count == 2 && wide.contains(String(parts[0]))) else { return nil }; return t
    }
}

/// An app with a window that runs now, and when it was opened.
struct OpenApp: Sendable, Equatable { var id: String, pid: pid_t, since: Date }
struct OpenApps: Sendable {
    var all: @Sendable () -> [OpenApp] = Self.look
    var isOpen: @Sendable (OpenApp) -> Bool = { a in Self.start(a.pid) == a.since }
    /// The apps themselves, not the helpers inside them. Apple's own are left out: their connections ask at our port again at once.
    private static func look() -> [OpenApp] {
        let room = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), nil, 0); guard room > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(room) / 4 + 64); let got = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), &pids, Int32(pids.count * 4))
        return pids.prefix(max(0, Int(got) / 4)).compactMap { p in
            var b = [CChar](repeating: 0, count: 4096); guard p > 0, proc_pidpath(p, &b, 4096) > 0 else { return nil }; let path = String(cString: b)
            guard let app = Asker.outermost(path), path.hasPrefix(app + "/Contents/MacOS/"), let id = Asker.bundle(p), !id.hasPrefix("com.apple."), let since = start(p) else { return nil }
            return OpenApp(id: VPNApp.ofBundle(id)?.id ?? id, pid: p, since: since)
        }
    }
    private static func start(_ p: pid_t) -> Date? {
        var i = proc_bsdinfo(); let size = Int32(MemoryLayout<proc_bsdinfo>.size); guard proc_pidinfo(p, PROC_PIDTBSDINFO, 0, &i, size) == size else { return nil }
        return Date(timeIntervalSince1970: Double(i.pbi_start_tvsec) + Double(i.pbi_start_tvusec) / 1e6)
    }
}
