import Darwin
import Foundation
import HelperCore

/// The folders of one root of chats and the names in them, kept from one look to the next: about 60 bytes for a folder or a chat.
///
/// macOS moves a folder's change time when a name in it comes, goes or is replaced, and nobody can set that time back. So a folder that is as it was holds the same
/// names, and need not be opened. All else is done anew at each look: every folder and every chat is asked for its size and dates, links are followed and
/// judged by where they lead, and a folder that is reached twice is read once.
struct ChatFolders: Sendable {
    struct Folder: Sendable {
        /// Made of its identity, size and dates when its names were read. 0: they are read again next time, whatever it says.
        var stamp: UInt64, parent: UInt32, name: UInt32, first: UInt32, count: UInt32
        /// Names in it that may not be opened.
        var refused: UInt32
    }
    /// A name in a folder, and what it was when the folder was read: a chat, a folder with its number + 1 (0: not looked into), or a link, which can lead elsewhere at any time.
    struct Entry: Sendable {
        var name: UInt32, what: UInt32
        static let folder: UInt32 = 1 << 30, link: UInt32 = 1 << 31, number = folder - 1
    }
    fileprivate(set) var folders: [Folder] = [], entries: [Entry] = [], names: [CChar] = []

    /// Bytes held, for measuring.
    var size: Int { folders.capacity * MemoryLayout<Folder>.stride + entries.capacity * MemoryLayout<Entry>.stride + names.capacity }
    /// What grew while it was filled gives back what it does not need.
    fileprivate mutating func trim() {
        func tight<T>(_ a: inout [T]) { if a.capacity > a.count + a.count / 4 + 64 { a = a.withUnsafeBufferPointer { b in [T](unsafeUninitializedCapacity: b.count) { _ = $0.initialize(from: b); $1 = b.count } } } }
        tight(&folders); tight(&entries); tight(&names)
    }
}

/// One chat in a look at the folders: figures only. Its name is where the names are, and is put together when somebody needs it.
struct ChatSeen: Sendable {
    /// Made of its whole path as it is saved, see `ChatPath.number`.
    let path: Int, id: UsageFiles.ID, size: Int64, modified: Double
    fileprivate let folder: UInt32, name: UInt32, changed: timespec
    /// Of a packed chat what `PackedChat.stamp` is made of. 0: it is not packed.
    let packed: Int
}

/// What one look at a root found.
struct ChatLook: Sendable {
    let root: UsageRoot
    fileprivate(set) var folders = ChatFolders(), chats: [ChatSeen] = [], notRead = 0
    /// Places that should have been read and could not be, and how new what is missing there may be: nobody knows.
    fileprivate(set) var failed = 0
    var gap: Double? { failed > 0 ? .infinity : nil }
    /// Folders and chats that were asked for their size and dates, and folders that were opened. For measuring.
    fileprivate(set) var asked = 0, opened = 0
    /// Folders whose names need not be read next time.
    fileprivate(set) var still = 0
    /// A link in it can lead to a place of which macOS tells nothing here.
    var hasLinks: Bool { folders.entries.contains { $0.what & ChatFolders.Entry.link != 0 } }
    init(_ root: UsageRoot) { self.root = root }
    fileprivate mutating func miss() { notRead += 1; failed += 1 }

    /// Taken out where another folder has the same file.
    mutating func leaveOut(_ found: inout Set<UsageFiles.ID>) { chats.removeAll { !found.insert($0.id).inserted } }
    func path(_ c: ChatSeen) -> String {
        var parts = [c.name], at = Int(c.folder)
        while at > 0 { parts.append(folders.folders[at].name); at = Int(folders.folders[at].parent) }
        return folders.names.withUnsafeBufferPointer { b in parts.reversed().reduce(into: root.url.path) { $0 += "/"; $0 += String(cString: b.baseAddress! + Int($1)) } }
    }
    func file(_ c: ChatSeen) -> TranscriptFile {
        var f = TranscriptFile(url: URL(filePath: path(c), directoryHint: .notDirectory), size: c.size, modified: c.modified)
        if c.packed != 0 { var s = stat(); s.st_dev = c.id.device; s.st_ino = c.id.file; s.st_ctimespec = c.changed; s.st_size = c.size; f.packedID = PackedChat.stamp(s) }
        return f
    }
}

/// What one look at all roots found, in the order of the roots.
struct ChatLooks: Sendable {
    private(set) var each: [ChatLook] = [], files = 0, notRead = 0, failed = 0, gap: Double?, asked = 0, opened = 0
    /// Chats that were found in more than one folder.
    private(set) var twice = 0
    /// Of the folders that were not gone through, because macOS would have told of a change: the chats that were asked for all the same. Then `numbers` and `paths` do not hold all chats.
    private(set) var near: [(file: TranscriptFile, folder: String)] = []
    private(set) var isPart = false
    /// A chat reached twice through links is read once, in the first folder that has it. nil: that folder did not answer.
    init(_ looks: [ChatLook?]) {
        var found: Set<UsageFiles.ID> = []; found.reserveCapacity(looks.reduce(0) { $0 + ($1?.chats.count ?? 0) })
        for l in looks {
            guard var l else { notRead += 1; failed += 1; gap = .infinity; continue }
            let all = l.chats.count; l.leaveOut(&found); twice += all - l.chats.count; files += l.chats.count; notRead += l.notRead; failed += l.failed; if let g = l.gap { gap = max(gap ?? 0, g) }
            asked += l.asked; opened += l.opened; each.append(l)
        }
    }
    mutating func add(_ r: ChatRest, _ now: ChatRest.Now) {
        isPart = true; files += r.files; notRead += r.notRead; asked += now.asked; near += now.files.map { ($0, r.root.folder) }
    }
    /// The chats written to last, without sorting all of them. Databases and samples are not followed.
    func newest(_ n: Int) -> [TranscriptFile] {
        var best: [(at: Double, look: Int, chat: Int)] = [], least = -Double.infinity
        func tidy() { best.sort { $0.at > $1.at }; if best.count >= n { best.removeLast(best.count - n); least = best.last?.at ?? least } }
        for i in each.indices where !each[i].root.databases && !each[i].root.grokSessions && each[i].root.folder != UsageRoot.sampleFolder {
            for (k, c) in each[i].chats.enumerated() where c.modified > least { best.append((c.modified, i, k)); if best.count >= 4 * n { tidy() } }
        }
        tidy(); let looked = best.map { each[$0.look].file(each[$0.look].chats[$0.chat]) }
        return near.isEmpty ? looked : Array((looked + near.map(\.file)).sorted { $0.modified > $1.modified }.prefix(n))
    }
    /// Those that are not as they were counted, newest first.
    func waiting(_ known: CountedChats?) -> [(file: TranscriptFile, folder: String)] {
        var out: [(file: TranscriptFile, folder: String)] = []
        for l in each { for c in l.chats where known?.isNew(c) ?? true { let f = l.file(c); if known?.isNew(f) ?? true { out.append((f, l.root.folder)) } } }
        for f in near where known?.isNew(f.file) ?? true { out.append(f) }
        return out.sorted { $0.file.modified > $1.file.modified }
    }
    func numbers() -> Set<Int> { var out: Set<Int> = []; out.reserveCapacity(files); for l in each { for c in l.chats { out.insert(c.path) } }; return out }
    func paths() -> Set<String> { Set(each.flatMap { l in l.chats.map(l.path) }) }
}

/// The whole path of what is looked at, with a zero at its end, in one piece of memory.
final class ChatPath {
    private(set) var p = UnsafeMutablePointer<CChar>.allocate(capacity: 2048), size = 2048
    deinit { p.deallocate() }
    /// Puts a name after the first `end` bytes, with a slash or without, and says how long the path is now.
    @discardableResult func put(_ name: UnsafePointer<CChar>, _ n: Int, at end: Int, slash: Bool = true) -> Int {
        let to = end + (slash ? 1 : 0) + n
        if size < to + 64 { let q = UnsafeMutablePointer<CChar>.allocate(capacity: to + 1024); memcpy(q, p, end); p.deallocate(); p = q; size = to + 1024 }
        if slash { p[end] = 47 }; memcpy(p + to - n, name, n); p[to] = 0; return to
    }
    /// A number for a path, so that what is known of 14,000 chats is found without 14,000 names. The same as long as the helper runs.
    static func number(_ bytes: UnsafeRawBufferPointer) -> Int { var h = Hasher(); h.combine(bytes: bytes); return h.finalize() }
    static func number(_ path: String) -> Int { var p = path; return p.withUTF8 { number(UnsafeRawBufferPointer($0)) } }
    /// The number of a chat whose path macOS gave. A name is given as it was typed, while a path that was saved came out of a URL, which writes a letter apart from its marks:
    /// é, が and 한 are then other bytes. `root`: how many bytes at the start came out of a URL already.
    static func number(_ p: UnsafePointer<CChar>, _ n: Int, root: Int) -> Int {
        let all = UnsafeRawBufferPointer(start: p, count: n)
        return all[min(root, n)...].reduce(0, |) < 0x80 ? number(all) : number(URL(filePath: String(cString: p), directoryHint: .notDirectory).path)
    }
    static func packed(device: Int64, file: UInt64, seconds: Int64, part: Int64, size: Int64) -> Int {
        var h = Hasher(); h.combine(device); h.combine(file); h.combine(seconds); h.combine(part); h.combine(size); let n = h.finalize(); return n == 0 ? 1 : n
    }
    /// The same from what was saved with the chat. 0: not one of ours.
    static func packed(_ stamp: String?) -> Int {
        guard let p = stamp?.split(separator: "/", omittingEmptySubsequences: false), p.count == 6, p[0] == "z1",
              let d = Int64(p[1]), let i = UInt64(p[2]), let s = Int64(p[3]), let n = Int64(p[4]), let size = Int64(p[5]) else { return 0 }
        return packed(device: d, file: i, seconds: s, part: n, size: size)
    }
}

/// Goes through the folders of one root in the order macOS gives their names.
struct ChatWalk {
    /// APFS keeps times to a billionth of a second, HFS+ to a second. A folder that changed so shortly before it was read may change again within the same tick.
    static let settles = 2.0

    /// isGravity: a folder of databases, whose names are all it holds; isOpenCode: OpenCode's, whose names are not Antigravity's. isGrok: Grok Build's sessions.
    private let root: UsageRoot, follows: Bool, isLimited: Bool, isGravity: Bool, isOpenCode: Bool, isGrok: Bool, last: ChatFolders, before: Double
    private var out: ChatLook, held: Set<UsageFiles.ID> = [], steps: [Step] = [], drives: [dev_t: Bool] = [:], top = 0
    private let path = ChatPath()
    private struct Step { let folder: Int, end: Int, id: UsageFiles.ID, last: Int, isSame: Bool, first: Int, count: Int; var next = 0, place = 0 }

    /// `now`: another time than the clock's, for the tests.
    static func look(_ root: UsageRoot, _ last: ChatFolders = .init(), now: Double = Date().timeIntervalSince1970) -> ChatLook { var w = ChatWalk(root, last, now); w.go(); return w.out }
    private init(_ root: UsageRoot, _ last: ChatFolders, _ now: Double) {
        self.root = root; self.last = last; before = now - Self.settles; out = ChatLook(root); isGravity = root.databases; isOpenCode = root.openCodeDatabases; isGrok = root.grokSessions
        isLimited = root.cowork || root.folder == UsageRoot.sampleFolder || root.gemini; follows = !isLimited
        out.folders.folders.reserveCapacity(last.folders.count + 8); out.folders.entries.reserveCapacity(last.entries.count + 16); out.folders.names.reserveCapacity(last.names.count + 512)
        held.reserveCapacity(last.folders.count)
    }

    private mutating func go() {
        // The starting folder is judged like any other: by its whole name, and by where it leads.
        guard root.readable else { out.notRead += 1; return }
        let end = root.url.path.withCString { path.put($0, strlen($0), at: 0, slash: false) }; var s = stat(); top = end
        guard ask(&s, link: false) else { if isGravity || !isThere() { out.miss() }; return }
        guard s.st_mode & S_IFMT == S_IFDIR else { if isGravity { out.miss() }; return }
        out.chats.reserveCapacity(last.entries.count - min(last.entries.count, last.folders.count) + 16)
        // A link can lead to a folder above this one, and from there down to this one again.
        held.insert(.init(s)); out.folders.names.append(0); enter(s, end, parent: 0, name: 0, last: last.folders.isEmpty ? -1 : 0)
        while let i = steps.indices.last {
            guard steps[i].next < steps[i].count else { steps.removeLast(); continue }
            let k = steps[i].next; steps[i].next += 1; one(i, k)
        }
        out.folders.trim()
        ReadWork.add(out.asked, to: ReadWork.looked); ReadWork.add(out.opened, to: ReadWork.listed)
    }

    // MARK: One folder
    /// Its names, from memory when it is as it was. The folder itself was asked already.
    private mutating func enter(_ s: stat, _ end: Int, parent: Int, name: UInt32, last o: Int) {
        let me = out.folders.folders.count, first = out.folders.entries.count, stamp = Self.stamp(s), isSame = o >= 0 && last.folders[o].stamp == stamp
        out.folders.folders.append(.init(stamp: 0, parent: UInt32(parent), name: name, first: UInt32(first), count: 0, refused: 0))
        if isSame {
            let last = last, f = last.folders[o]; out.folders.folders[me].stamp = stamp; out.folders.folders[me].refused = f.refused
            last.names.withUnsafeBufferPointer { b in
                for e in last.entries[Int(f.first)..<Int(f.first + f.count)] {
                    let p = b.baseAddress! + Int(e.name); out.folders.entries.append(.init(name: keep(p, strlen(p)), what: e.what & ~ChatFolders.Entry.number))
                }
            }
        } else if !read(me, end) { out.miss() }
        let count = out.folders.entries.count - first; out.folders.folders[me].count = UInt32(count)
        out.notRead += Int(out.folders.folders[me].refused); if out.folders.folders[me].stamp != 0 { out.still += 1 }
        steps.append(Step(folder: me, end: end, id: .init(s), last: o, isSame: isSame, first: first, count: count))
    }
    /// False when it cannot be read, or not to its end. It is tried again next time.
    private mutating func read(_ me: Int, _ end: Int) -> Bool {
        let fd = open(path.p, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NONBLOCK); guard fd >= 0 else { return false }
        // Its dates first: whatever comes while it is read has later ones.
        var s = stat(); guard fstat(fd, &s) == 0, let dir = fdopendir(fd) else { close(fd); return false }; defer { closedir(dir) }
        out.opened += 1; let at = MemoryLayout<dirent>.offset(of: \.d_name)!, isClosed = !isGravity && access(path.p, X_OK) != 0
        while true {
            errno = 0; guard let e = readdir(dir) else { if errno != 0 { return false }; break }
            take((UnsafeRawPointer(e) + at).assumingMemoryBound(to: CChar.self), Int(e.pointee.d_namlen), Int32(e.pointee.d_type), me, end, isClosed)
        }
        if isClosed { return true }
        path.p[end] = 0; if Self.seconds(s.st_ctimespec) < before, keepsTime(s.st_dev) { out.folders.folders[me].stamp = Self.stamp(s) }
        return true
    }
    /// A name that was just read. What is refused by its name alone is refused here, once.
    private mutating func take(_ p: UnsafePointer<CChar>, _ n: Int, _ type: Int32, _ me: Int, _ end: Int, _ isClosed: Bool) {
        if n == 0 || p[0] == 46 && (n == 1 || n == 2 && p[1] == 46) { return }
        if isGravity {
            guard Self.ends(p, n, ".db"), isOpenCode ? OpenCodeUsage.isChat(String(cString: p)) : GravityUsage.isChat(String(cString: p)) else { return }
            out.folders.entries.append(.init(name: keep(p, n), what: 0)); return
        }
        if isClosed {
            // Its names can be read and nothing else, so nobody knows what they are.
            path.put(p, n, at: end); if !UsageRoot.isAudit(String(cString: p)), !isLimited || root.allows(relative, directory: false) { out.miss() }; return
        }
        var type = type
        if type == DT_UNKNOWN {
            path.put(p, n, at: end); var s = stat(); guard ask(&s, link: true) else { return }
            type = switch s.st_mode & S_IFMT { case S_IFDIR: DT_DIR; case S_IFLNK: DT_LNK; case S_IFREG: DT_REG; default: DT_UNKNOWN }
        }
        // In Grok Build's sessions only each chat's usage.json holds tokens; its .jsonl files are its conversation, not counted here. Gemini CLI's older chats are whole .json files.
        let isChat = isGrok ? n == 10 && Self.ends(p, n, "usage.json") : Self.ends(p, n, ".jsonl") || Self.ends(p, n, ".jsonl.zst") || root.gemini && Self.ends(p, n, ".json")
        guard type == DT_DIR || type == DT_LNK && follows || type == DT_REG && isChat else { return }
        let name = String(cString: p); if UsageRoot.isAudit(name) { return }
        if isLimited { path.put(p, n, at: end); guard root.allows(relative, directory: type == DT_DIR) else { return } }
        if type != DT_LNK {
            guard Clean.mayOpen(name) else { out.folders.folders[me].refused += 1; return }
            if type == DT_DIR, name == "chunks" { return }
        }
        out.folders.entries.append(.init(name: keep(p, n), what: type == DT_REG ? 0 : type == DT_DIR ? ChatFolders.Entry.folder : ChatFolders.Entry.link))
    }

    // MARK: One name
    private mutating func one(_ i: Int, _ k: Int) {
        let step = steps[i], at = step.first + k, entry = out.folders.entries[at], isLink = entry.what & ChatFolders.Entry.link != 0, isFolder = entry.what & ChatFolders.Entry.folder != 0
        let end = out.folders.names.withUnsafeBufferPointer { [path] b in let p = b.baseAddress! + Int(entry.name); return path.put(p, strlen(p), at: step.end) }
        let o = isLink || isFolder ? before(i, k, entry.name) : -1; var s = stat(); out.asked += 1
        // What has gone in this moment is not missing.
        guard ask(&s, link: !(isLink || isFolder && follows)) else { if errno != ENOENT, !(isLink && isThere()) { out.miss() }; return }
        guard isLink || isFolder else { chat(s, step, entry.name, end); return }
        guard s.st_mode & S_IFMT == S_IFDIR else { if !isLink { out.folders.folders[step.folder].stamp = 0 }; return }
        let id = UsageFiles.ID(s)
        if isLink {
            if steps.contains(where: { $0.id == id }) { return }         // it leads back to where it is
            // A link is judged by where it leads as well as by its own name.
            let name = String(cString: path.p + step.end + 1)
            guard Clean.mayOpen(name), URL(fileURLWithPath: String(cString: path.p)).resolvingSymlinksInPath().pathComponents.allSatisfy(Clean.mayOpen) else { out.notRead += 1; return }
            if name == "chunks" { return }
        }
        // A folder reached twice through links is read once.
        guard held.insert(id).inserted else { return }
        out.folders.entries[at].what = entry.what & ~ChatFolders.Entry.number | UInt32(out.folders.folders.count + 1)
        enter(s, end, parent: step.folder, name: entry.name, last: o)
    }
    private mutating func chat(_ s: stat, _ step: Step, _ name: UInt32, _ end: Int) {
        guard s.st_mode & S_IFMT == S_IFREG else { if isGravity { out.miss() } else { out.folders.folders[step.folder].stamp = 0 }; return }
        let number = ChatPath.number(path.p, end, root: top); var size = Int64(s.st_size), modified = Self.seconds(s.st_mtimespec), packed = 0
        if isGravity {
            // The write-ahead log can change before the database does.
            var w = stat(); path.put("-wal", 4, at: end, slash: false)
            if ask(&w, link: true), w.st_mode & S_IFMT == S_IFREG { size += w.st_size; modified = max(modified, Self.seconds(w.st_mtimespec)) }
        } else if Self.ends(path.p, end, ".zst") { packed = ChatPath.packed(device: Int64(s.st_dev), file: s.st_ino, seconds: Int64(s.st_ctimespec.tv_sec), part: Int64(s.st_ctimespec.tv_nsec), size: s.st_size) }
        else if end - step.end == 17, Self.ends(path.p, end, "/transcript.jsonl") {
            // The full one beside it can get its first line at any time.
            var f = stat(); path.put("transcript_full.jsonl", 21, at: step.end); if ask(&f, link: true), f.st_mode & S_IFMT == S_IFREG, f.st_size > 0 { return }
        }
        out.chats.append(ChatSeen(path: number, id: .init(s), size: size, modified: modified, folder: UInt32(step.folder), name: name, changed: s.st_ctimespec, packed: packed))
    }
    /// The number the same folder had last time, or -1. Names come in the same order again, so it is looked for from where the last one was.
    private mutating func before(_ i: Int, _ k: Int, _ name: UInt32) -> Int {
        let step = steps[i]; guard step.last >= 0 else { return -1 }; let f = last.folders[step.last]
        func number(_ e: ChatFolders.Entry) -> Int { Int(e.what & ChatFolders.Entry.number) - 1 }
        if step.isSame { return number(last.entries[Int(f.first) + k]) }
        let n = Int(f.count); guard n > 0 else { return -1 }
        let last = last, found = out.folders.names.withUnsafeBufferPointer { a in last.names.withUnsafeBufferPointer { b -> Int? in
            for j in 0..<n { let x = (step.place + j) % n, e = last.entries[Int(f.first) + x]
                if e.what != 0, strcmp(a.baseAddress! + Int(name), b.baseAddress! + Int(e.name)) == 0 { return x } }
            return nil
        } }
        guard let found else { return -1 }; steps[i].place = found + 1; return number(last.entries[Int(f.first) + found])
    }

    // MARK: Small things
    private mutating func keep(_ p: UnsafePointer<CChar>, _ n: Int) -> UInt32 { let at = out.folders.names.count; out.folders.names.append(contentsOf: UnsafeBufferPointer(start: p, count: n + 1)); return UInt32(at) }
    private var relative: String { String(String(cString: path.p).dropFirst(root.url.path.count)) }
    private func ask(_ s: inout stat, link: Bool) -> Bool { (link ? lstat(path.p, &s) : stat(path.p, &s)) == 0 }
    private func isThere() -> Bool { var s = stat(); return lstat(path.p, &s) == 0 }
    private static func ends(_ p: UnsafePointer<CChar>, _ n: Int, _ w: StaticString) -> Bool { let k = w.utf8CodeUnitCount; return n >= k && memcmp(p + n - k, w.utf8Start, k) == 0 }
    private static func seconds(_ t: timespec) -> Double { Double(t.tv_sec) + Double(t.tv_nsec) / 1e9 }
    private static func stamp(_ s: stat) -> UInt64 {
        var h = Hasher(); h.combine(s.st_dev); h.combine(s.st_ino); h.combine(s.st_mode); h.combine(s.st_nlink); h.combine(s.st_size)
        h.combine(s.st_mtimespec.tv_sec); h.combine(s.st_mtimespec.tv_nsec); h.combine(s.st_ctimespec.tv_sec); h.combine(s.st_ctimespec.tv_nsec)
        let n = UInt64(bitPattern: Int64(h.finalize())); return n == 0 ? 1 : n
    }
    /// Only the drives that keep this time for certain. The path is still that of the folder.
    private mutating func keepsTime(_ drive: dev_t) -> Bool {
        if let d = drives[drive] { return d }; var f = statfs()
        let kind = statfs(path.p, &f) == 0 && f.f_flags & UInt32(MNT_LOCAL) != 0 ? withUnsafeBytes(of: f.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } : ""
        drives[drive] = kind == "apfs" || kind == "hfs"; return drives[drive]!
    }
}
