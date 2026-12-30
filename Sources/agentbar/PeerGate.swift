import Darwin
import Foundation
import HelperCore

/// `agentbar peer-gate <hardware ID>`. sshd runs it for every command that comes in with another Mac's app key: each line the app adds to
/// authorized_keys is `command="<agentbar> peer-gate <hardware ID>",restrict <key>`, and the command asked for is in SSH_ORIGINAL_COMMAND.
/// Only the commands the helper itself sends (PeerScripts) go through. Some of those are fixed `/bin/sh -c` scripts; nothing else reaches a
/// shell. Anything else, a login too, ends with 126. So does any command once the Mac is no longer in the app's block of authorized_keys,
/// also over a connection that was opened before. For the hash and the fetch the gate reads the file names itself and passes on only files
/// the helper shares (PeerScripts.kept), inside the folder and reached through no link.
/// No database: it must work while the helper is down. Chat folders go only to a Mac the owner shares chats with, as the running helper
/// says for each command (PeerScripts.gateVerb). With the helper down, or with no yes, a list, a hash or a fetch is refused.
/// Design: the project’s own notes, "The gate".
enum PeerGate {
    static let refused: Int32 = 126
    /// The one line a person may read, on the other Mac. Never the command itself.
    static let line = "Mac Agent Helper refused this request: another Mac's app key can only run the app's own commands."

    enum Decision: Equatable {
        case run(path: String, words: [String])
        /// The names come on standard input: checked against `store`'s rules inside `root` before the script sees them.
        case hash(words: [String], root: String, store: String)
        /// The names come over rsync's own connection: checked the same way before rsync sees them.
        case fetch(words: [String], root: String, store: String)
        case refuse
    }

    /// The chat folders this Mac shares with the Mac of that hardware ID now, by id and path. nil: none, or no answer.
    typealias Shares = (String) -> [(id: String, path: String)]?

    /// `uuid`: the Mac whose key this is. `original`: SSH_ORIGINAL_COMMAND. `facts`: what this Mac tells the others (PeerScripts.factsFile).
    /// `keys`: the owner's authorized_keys (LinkPaths.authorizedKeys). `shares`: the running helper's live answer, asked only for a chat command.
    static func decide(_ uuid: String?, _ original: String?, facts: URL, keys: URL, home: String, shares: Shares) -> Decision {
        guard let uuid, UUID(uuidString: uuid) != nil, stillLetIn(uuid, keys: keys), let original, !original.isEmpty, original.utf8.count < 65_536,
              let words = PeerScripts.words(original), PeerScripts.isSent(original, as: words), let shape = PeerScripts.shape(words) else { return .refuse }
        switch shape {
        case .list(let path):
            // Only a folder this Mac publishes, as it publishes it, to a Mac it shares chats with.
            guard let stores = shared(facts, with: uuid, shares), stores.contains(where: { $0.path.utf8.elementsEqual(path.utf8) }) else { return .refuse }
        case .hash(let root):
            guard let stores = shared(facts, with: uuid, shares), let store = store(of: stores, root, home: home) else { return .refuse }
            return .hash(words: words, root: root, store: store)
        case .fetch(let path):
            // The names come over rsync's connection. Only with these two does rsync take them from there, where the gate reads them first.
            // Which flags make a fetch at all is the shape table's (PeerScripts.shape).
            let root = String(path.dropLast())
            guard words.contains("--files-from=-"), words.contains("--from0"), let stores = shared(facts, with: uuid, shares), let store = store(of: stores, root, home: home) else { return .refuse }
            return .fetch(words: words, root: root, store: store)
        default: break
        }
        return .run(path: words[0], words: words)
    }

    /// Whether this Mac still lets the Mac with this key in: a line `command="… peer-gate <uuid>",restrict …` between the app's two marks,
    /// read afresh for every command. sshd runs this gate for each session, also over a connection that stays open, so a Mac removed
    /// a moment ago is refused at once. Marks that are not exactly one pair, begin before end, let nobody in.
    static func stillLetIn(_ uuid: String, keys: URL) -> Bool {
        guard let d = readAll(path: keys.path, most: 4_000_000) else { return false }
        let lines = d.split(separator: 10, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\r"))) }
        let begins = lines.indices.filter { lines[$0] == LinkPaths.beginMark }, ends = lines.indices.filter { lines[$0] == LinkPaths.endMark }
        guard begins.count == 1, ends.count == 1, begins[0] < ends[0] else { return false }
        let gate = Array(" peer-gate \(uuid)\",restrict ".utf8)
        return lines[(begins[0] + 1)..<ends[0]].contains { l in let b = Array(l.utf8); return b.starts(with: Array("command=\"".utf8)) && contains(b, gate) }
    }
    private static func contains(_ b: [UInt8], _ s: [UInt8]) -> Bool { b.count >= s.count && (0...(b.count - s.count)).contains { b[$0..<($0 + s.count)].elementsEqual(s) } }

    /// The chat folders this Mac shares with the Mac with this key, or nil. Both must say so: its own facts, that chats may be asked for
    /// and by that Mac (`chats` is "ask", or "on" from an older version), and the running helper, live, which alone gives the folders.
    static func shared(_ facts: URL, with uuid: String, _ shares: Shares) -> [(id: String, path: String)]? {
        guard let size = try? facts.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 32_000_000, let d = try? Data(contentsOf: facts),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], ["ask", "on"].contains(o["chats"] as? String),
              let with = o["with"] as? [String], with.contains(where: { $0.uppercased() == uuid.uppercased() }),
              let stores = shares(uuid.uppercased()), !stores.isEmpty else { return nil }
        return stores
    }
    /// The running helper's answer for that Mac, over the local socket. Anything but a clear yes, the helper down too, is nil.
    static func live(_ uuid: String) -> [(id: String, path: String)]? {
        struct Store: Decodable { let id: String, path: String }
        struct Shared: Decodable { let stores: [Store] }
        let r = Request(verb: PeerScripts.gateVerb, args: ["mac": .string(uuid)], caller: Caller(agent: "agent-helper", pid: getpid()))
        guard let a = try? Transport().send(r, as: Shared.self, timeout: 5), a.answer.error == nil, a.answer.outcome == .complete, let got = a.data else { return nil }
        return got.stores.map { ($0.id, $0.path) }
    }
    /// The store whose very folder this is, as `pwd -P` gives it there: the same file on the same drive, and no other. Never one inside
    /// a folder for logins, as the copying Mac would not take it either. nil: none.
    static func store(of stores: [(id: String, path: String)], _ folder: String, home: String) -> String? {
        guard folder.hasPrefix("/"), !PeerScripts.parts(folder).contains(where: PeerScripts.isShut), let f = id(folder) else { return nil }
        return stores.first { s in
            let p = s.path.hasPrefix("~/") ? home + "/" + s.path.dropFirst(2) : s.path
            return p.hasPrefix("/") && id(p).map { $0 == f } ?? false
        }?.id
    }
    private static func id(_ path: String) -> [UInt64]? {
        var s = stat(); guard stat(path, &s) == 0, s.st_mode & S_IFMT == S_IFDIR else { return nil }
        return [UInt64(UInt32(bitPattern: s.st_dev)), s.st_ino]
    }

    // MARK: the names in a hash or a fetch

    /// What may be read of these names, asked for in `store` inside `root`. nil when any of them is one the helper never asks for:
    /// the whole command is refused. A name that is not a plain file here now, or is reached through a link, is left out, as the helper
    /// may ask in good faith for a file that went or was replaced since it was listed.
    static func check(_ names: [String], root: String, store: String) -> [String]? {
        guard names.allSatisfy({ PeerScripts.kept($0, store: store) == nil }) else { return nil }
        return names.filter { plainFile(root, $0) }
    }
    /// Every part below `root` a folder and no link, and the last one a regular file.
    static func plainFile(_ root: String, _ rel: String) -> Bool {
        let parts = PeerScripts.parts(rel); var p = root, s = stat()
        for (i, part) in parts.enumerated() {
            p += "/" + part
            guard lstat(p, &s) == 0 else { return false }
            let kind = s.st_mode & S_IFMT
            if i == parts.count - 1 { return kind == S_IFREG }
            guard kind == S_IFDIR else { return false }
        }
        return false
    }
    /// The hash's input, checked: only the lines it may read, or nil to refuse.
    static func hashInput(_ input: [UInt8], root: String, store: String) -> [UInt8]? {
        guard let lines = PeerScripts.hashLines(input), let keep = check(lines.map(\.rel), root: root, store: store) else { return nil }
        let ok = Set(keep.map { Array($0.utf8) })
        return Array(PeerScripts.hashInput(lines.filter { ok.contains(Array($0.rel.utf8)) }).utf8)
    }

    // MARK: running

    /// Never returns: runs the command in place of this process, or refuses.
    static func main(_ argv: [String]) -> Never {
        let original = getenv("SSH_ORIGINAL_COMMAND").flatMap { String(validatingCString: $0) }
        let home = getenv("HOME").flatMap { String(validatingCString: $0) } ?? NSHomeDirectory()
        switch decide(argv.count == 2 ? argv[1] : nil, original, facts: Paths.base.appending(path: PeerScripts.factsFile), keys: LinkPaths.authorizedKeys, home: home, shares: live) {
        case .refuse: refuse()
        case .run(let path, let words):
            // The bytes as they came: Process would write é as e and an accent.
            var c = words.map { strdup($0) }; c.append(nil)
            execv(path, c)
            exit(127)
        case .hash(let words, let root, let store):
            guard let input = readAll(fd: 0, most: 16_000_000), let pass = hashInput(input, root: root, store: store) else { refuse() }
            let (pid, pipe) = start(words[0], words)
            write(pipe, pass); close(pipe)
            exit(wait(pid))
        case .fetch(let words, let root, let store):
            fetch(words, root: root, store: store)
        }
    }
    private static func refuse() -> Never { FileHandle.standardError.write(Data((line + "\n").utf8)); exit(refused) }

    /// rsync starts at once, as each side says its version first. Its version goes on to it; what follows is held until every name is read
    /// and checked, and then only the checked names go on. After that the rest of the connection is passed through as it comes.
    private static func fetch(_ words: [String], root: String, store: String) -> Never {
        let (pid, pipe) = start("/usr/bin/rsync", words)
        func stop() -> Never { kill(pid, SIGKILL); _ = wait(pid); refuse() }
        var got: [UInt8] = [], sentVersion = false, buf = [UInt8](repeating: 0, count: 65_536)
        let began = Date()
        while true {
            switch PeerScripts.FetchStart.read(got) {
            case .bad: stop()
            case .done(let version, let names, let used):
                guard let keep = check(names, root: root, store: store) else { stop() }
                let start = PeerScripts.FetchStart.bytes(version: version, names: keep)
                if !write(pipe, Array(start[(sentVersion ? 4 : 0)...]) + got[used...]) { exit(wait(pid)) }
                pump(into: pipe)
                exit(wait(pid))
            case .more:
                if !sentVersion, got.count >= 4 { sentVersion = true; if !write(pipe, Array(got[0..<4])) { exit(wait(pid)) } }
                // rsync that ended by itself, or a client that never finishes its list, ends this too.
                var st: Int32 = 0; if waitpid(pid, &st, WNOHANG) == pid { exit(code(st)) }
                guard Date().timeIntervalSince(began) < 120 else { stop() }
                var p = pollfd(fd: 0, events: Int16(POLLIN), revents: 0); if poll(&p, 1, 1000) <= 0 { continue }
                let n = read(0, &buf, buf.count)
                if n == 0 { stop() }
                if n < 0 { if errno == EAGAIN || errno == EINTR { continue }; stop() }
                got += buf[0..<n]
            }
        }
    }
    /// Copies standard input to `pipe` on a thread of its own, so this process ends as soon as rsync does.
    private static func pump(into pipe: Int32) {
        Thread.detachNewThread {
            var buf = [UInt8](repeating: 0, count: 65_536)
            while true {
                var p = pollfd(fd: 0, events: Int16(POLLIN), revents: 0); _ = poll(&p, 1, -1)
                let n = read(0, &buf, buf.count)
                if n < 0, errno == EAGAIN || errno == EINTR { continue }
                if n <= 0 || !write(pipe, Array(buf[0..<n])) { close(pipe); return }
            }
        }
    }

    /// Starts `path` with these words, its standard input a pipe whose writing end is returned. Output and errors are this process's own.
    private static func start(_ path: String, _ words: [String]) -> (pid_t, Int32) {
        signal(SIGPIPE, SIG_IGN)
        var fds: [Int32] = [0, 0]; guard Darwin.pipe(&fds) == 0 else { exit(127) }
        var actions: posix_spawn_file_actions_t? = nil, attr: posix_spawnattr_t? = nil
        posix_spawn_file_actions_init(&actions); posix_spawnattr_init(&attr)
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attr) }
        posix_spawn_file_actions_adddup2(&actions, fds[0], 0); posix_spawn_file_actions_addclose(&actions, fds[0]); posix_spawn_file_actions_addclose(&actions, fds[1])
        var dflt = sigset_t(); sigemptyset(&dflt); sigaddset(&dflt, SIGPIPE)
        posix_spawnattr_setsigdefault(&attr, &dflt); posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSIGDEF))
        var c = words.map { strdup($0) }; c.append(nil); defer { c.forEach { free($0) } }
        var pid: pid_t = 0
        guard posix_spawn(&pid, path, &actions, &attr, c, environ) == 0 else { exit(127) }
        close(fds[0]); _ = fcntl(fds[1], F_SETFD, FD_CLOEXEC)
        return (pid, fds[1])
    }
    @discardableResult private static func write(_ fd: Int32, _ b: [UInt8]) -> Bool {
        var i = 0
        while i < b.count {
            let n = b[i...].withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            if n < 0 { if errno == EINTR { continue }; return false }
            i += n
        }
        return true
    }
    private static func wait(_ pid: pid_t) -> Int32 {
        var st: Int32 = 0
        while waitpid(pid, &st, 0) < 0 { if errno != EINTR { return 127 } }
        return code(st)
    }
    private static func code(_ st: Int32) -> Int32 { st & 0x7f == 0 ? (st >> 8) & 0xff : 128 + (st & 0x7f) }

    /// The whole of a file, or nil if it cannot be read or is larger than `most`.
    static func readAll(path: String, most: Int) -> [UInt8]? {
        let fd = open(path, O_RDONLY); guard fd >= 0 else { return nil }; defer { close(fd) }
        var st = stat(); guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, Int(st.st_size) <= most else { return nil }
        return readAll(fd: fd, most: most)
    }
    /// Reads to the end, waiting when the far side is slow. nil past `most`.
    static func readAll(fd: Int32, most: Int) -> [UInt8]? {
        var o: [UInt8] = [], buf = [UInt8](repeating: 0, count: 65_536)
        while true {
            let n = read(fd, &buf, buf.count)
            if n < 0 { if errno == EAGAIN { var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0); _ = poll(&p, 1, 1000); continue }; if errno == EINTR { continue }; return nil }
            if n == 0 { return o }
            o += buf[0..<n]; if o.count > most { return nil }
        }
    }
}
