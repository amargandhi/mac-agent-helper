import Foundation
import HelperCore

/// The journal. One per store, saved before and after every step that changes what a tool sees.
struct StoreState: Codable, Sendable {
    var id: String, path: String                 // path: the one the tool uses
    var rootID: String?; var live: String        // where the files really are
    var standIn: StandIn?; var asides: [Aside] = []; var move: Move?
    var problem: String?; var bytes: Int64 = 0; var files = 0; var countedAt: Date?

    // A failed attempt only sets the retry clock. Keep the last complete totals and their date together.
    var countAttempt: Date?, countProblem: CountProblem?, needsRecount: Bool?
    enum CountProblem: String, Codable, Error {
        case unavailable, denied, incomplete, stalled
        var message: String {
            switch self {
            case .unavailable: "The folder was unavailable."
            case .denied: "Access to part of the folder was denied."
            case .incomplete: "The folder could not be read in full."
            case .stalled: "The drive stopped answering."
            }
        }
    }
    mutating func counted(bytes: Int64, files: Int, at: Date = Date()) {
        self.bytes = bytes; self.files = files; countedAt = at; countAttempt = at; countProblem = nil; needsRecount = nil
    }
    var sizeNote: String {
        if let countedAt { return "Last counted on \(countedAt.formatted(date: .abbreviated, time: .shortened))." }
        if files > 0 || bytes > 0 { return "The previous size is unconfirmed." }
        return "Its size has not been counted yet."
    }

    struct StandIn: Codable, Sendable { var path: String; var set: String; var since: Date; var note: String? }
    struct Aside: Codable, Sendable { var set: String; var path: String; var original: Bool; var rootID: String?; var since: Date; var checked: Date?; var late: [String]?
        var folder: FolderID?; var unconfirmed: Bool? }                   // true until every file has been seen in the new place after the switch
    struct Move: Codable, Sendable {
        var set: String; var rootID: String?; var src: String; var fromRoot: String?
        var partial: String; var dst: String      // same thing when going back to the original place, until the switch
        var entry: String                         // what gets swapped with `path`. For a first move this name is where the original lands.
        var asidePath: String; var ready = false  // copied and checked, waiting for a quiet moment
        var switching = false; var note: String?
        var folder: FolderID?; var source: FolderID?     // the copy and the folder it is made from, noted before the first file is written
        /// Where our own copy is now. Never a folder that only has its name.
        func ours() throws -> String? { guard let folder else { return nil }; return try [partial, dst].first { p in try FS.look(p).map { $0.kind == .dir && FolderID($0) == folder } ?? false } }
    }
    static func load(_ db: Database, _ id: String) async throws -> StoreState? {
        guard let s = try await db.get("storage/" + id) else { return nil }
        var state = try Wire.decoder().decode(Self.self, from: Data(s.utf8))
        // Older journals dated failed attempts as successes. Refresh once, keeping any reported figures.
        if state.countAttempt == nil, state.countedAt != nil, state.countProblem == nil { state.countedAt = nil }
        return state
    }
    func save(_ db: Database) async throws { try await db.set("storage/" + id, String(decoding: Wire.encoder().encode(self), as: UTF8.self)) }
}

/// The switch is one swap of two names in the same folder. The names are chosen and saved first, so what is on disk always says whether it happened.
enum Switch {
    /// Held only around calls on the tool's own folder, so a drive cannot make it wait.
    static let lock = NSLock()
    static func swapped(_ s: StoreState, _ m: StoreState.Move) throws -> Bool { m.rootID == nil ? try FS.look(s.path).map { $0.kind == .dir && FolderID($0) == m.folder } ?? false : FS.readlink(s.path) == m.dst }
    static func perform(_ s: StoreState, _ m: StoreState.Move) throws {
        if m.rootID != nil { try FS.symlink(m.dst, at: m.entry) }
        try lock.withLock {
            guard try isSource(s.path, m) else { throw oops(.notMet, "The store changed while it was being switched.") }
            try FS.swap(m.entry, s.path)
        }
    }
    private static func isSource(_ path: String, _ m: StoreState.Move) throws -> Bool {
        if m.fromRoot != nil { return FS.readlink(path) == m.src }
        guard let e = try FS.look(path), e.kind == .dir else { return false }
        return FolderID(e) == m.source
    }
    /// Puts it back, if the switch is still as perform() left it.
    static func undo(_ s: StoreState, _ m: StoreState.Move) throws {
        try lock.withLock { guard try swapped(s, m), try isSource(m.entry, m) else { throw oops(.failed, "The link changed meanwhile. It was left alone.") }; try FS.swap(m.entry, s.path) }
    }
    /// Does the tool's path really lead to our copy, with every file in it?
    /// If one is missing but a program is already at work there, going back would strand its work: the switch stands, and catchUp() puts the missing one back.
    /// Not being able to look is an error, never a no.
    static func opens(_ s: StoreState, _ m: StoreState.Move, rows: [String: Row], job: Job) throws -> Bool {
        var a = stat(); guard stat(s.path, &a) == 0 else { let e = errno; if [ENOENT, ENOTDIR, ELOOP].contains(e) { return false }; throw PosixError(op: "Opening", path: s.path, no: e) }
        guard FolderID(FS.entry(a)) == m.folder else { return false }
        let there = try FS.walk(s.path + "/", job: job).filter { $0.e.kind == .file }, names = Set(there.map(\.rel))
        return rows.keys.allSatisfy(names.contains) || there.contains { rows[$0.rel]?.isStill($0.e) != true }
    }
    /// Replaces the link `from` in one step. Refuses if the path is anything else by then.
    static func point(_ path: String, from: String?, at dest: String) throws {
        let tmp = path + ".agenthelper-link-" + UUID().uuidString.prefix(8); try FS.symlink(dest, at: tmp)
        do { try lock.withLock {
            guard FS.readlink(path) == from, try from != nil || FS.look(path) == nil else { throw oops(.failed, "The link changed meanwhile. It was left alone.") }
            if from == nil { try FS.renameNew(tmp, path) } else { try FS.rename(tmp, path) }
        } } catch { try? FS.unlink(tmp); throw error }
    }
    /// Only our temporary link before a swap, or the old tool link afterwards, can be left over.
    static func tidy(_ m: StoreState.Move, switched: Bool = false) {
        guard switched ? m.fromRoot != nil : m.rootID != nil,
              FS.readlink(m.entry) == (switched ? m.src : m.dst) else { return }
        try? FS.unlink(m.entry)
    }
}
