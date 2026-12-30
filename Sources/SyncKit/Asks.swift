import Foundation
import HelperCore

/// A full sync that another Mac asks for. That Mac leaves a request here over ssh, this one copies its own chats, and leaves what came of it
/// under the same id. Nothing else counts as an answer. All of it lives in one small folder of our own, on the Mac that is asked.
struct Asks: Sendable {
    /// What one Mac did when it was asked. No value is guessed: a request without one of these stays unconfirmed.
    struct Part: Codable, Sendable { var id: String; var library: String?; var at = Date(); var files = 0, checked = 0, bytes: Int64 = 0, conflicts = 0, error: String? }
    static let name = PeerScripts.asksName
    let folder: URL
    init(base: URL) { folder = base.appending(path: Self.name) }

    /// Requests that wait for an answer. One older than an hour has been given up on by the Mac that asked.
    func waiting(besides done: Set<String>) -> [String] {
        let fm = FileManager.default; var o: [String] = []
        for n in ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() {
            let u = folder.appending(path: n), id = u.deletingPathExtension().lastPathComponent
            guard UUID(uuidString: id) != nil, ["ask", "json"].contains(u.pathExtension), let s = (try? FileCopy.look(u)) ?? nil, s.regular else { continue }
            let old = !(-60..<(u.pathExtension == "ask" ? 3600 : 86400)).contains(Date().timeIntervalSince1970 - Double(s.mtime))
            if old { unlink(u.path) } else if u.pathExtension == "ask", !done.contains(id) { o.append(id) }
        }
        return o
    }
    func answer(_ p: Part) throws {
        try Wire.encoder().encode(p).write(to: folder.appending(path: p.id + ".json"), options: .atomic); unlink(folder.appending(path: p.id + ".ask").path)
    }
    /// Changes while a sync runs here, so the Mac that waits can tell work from silence.
    func beat() { if FileManager.default.fileExists(atPath: folder.path) { try? Data(UUID().uuidString.utf8).write(to: folder.appending(path: "beat"), options: .atomic) } }

    // MARK: the scripts that run on the Mac that is asked
    static let ask = PeerScripts.ask, look = PeerScripts.look, withdraw = PeerScripts.withdraw
    static func read(_ r: LinkReply, _ id: String) -> (beat: String, part: Part?)? {
        guard r.ok, let e = r.out.firstIndex(of: "\n") else { return nil }
        let p = try? Wire.decoder().decode(Part.self, from: Data(r.out[r.out.index(after: e)...].utf8)); return (String(r.out[..<e]), p?.id == id ? p : nil)
    }
}
