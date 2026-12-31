import Foundation

/// Every command one Mac's helper sends to another over SSH, in one place. SyncKit builds what it sends from here, and
/// `agentbar peer-gate` on the other Mac lets through only these shapes, so the two cannot drift apart.
/// A script changed here is refused by a Mac whose gate is older until that Mac is updated too.
public enum PeerScripts {
    // MARK: quoting, exactly as it goes over ssh

    /// One word for a POSIX shell: single quotes, with any single quote inside closed, escaped and reopened.
    public static func word(_ s: String) -> String { "'" + s.unicodeScalars.reduce(into: "") { $1 == "'" ? $0 += "'\\''" : $0.unicodeScalars.append($1) } + "'" }
    public static func command(_ words: [String]) -> String { words.map(word).joined(separator: " ") }
    /// Text that `word` made, in plain ASCII. macOS writes é as e and an accent when it starts a program, and on some drives that is another name.
    /// So the shell at the far end puts the bytes together again. Only right inside single quotes, which is where `word` leaves every such letter.
    public static func ascii(_ quoted: String) -> String {
        var o = "", run = ""
        func end() { if !run.isEmpty { o += "'\"$(printf '" + run + "')\"'"; run = "" } }
        for b in quoted.utf8 { if b < 128 { end(); o.unicodeScalars.append(Unicode.Scalar(b)) } else { run += "\\" + String(b, radix: 8) } }
        end(); return o
    }

    // MARK: the scripts

    /// Which Mac this is: its hardware ID, its name and its model. 9: not a Mac.
    public static let probe = "[ \"$(uname -s)\" = Darwin ] || exit 9; /usr/sbin/ioreg -rd1 -c IOPlatformExpertDevice | /usr/bin/awk -F'\"' '/IOPlatformUUID/{print $4}'; /usr/sbin/scutil --get ComputerName; /usr/sbin/sysctl -n hw.model"
    /// Goes on only on the Mac that was asked for, whose id is the first word. 96: another Mac answered, and nothing was run.
    public static let onlyOn = "[ \"$(/usr/sbin/ioreg -rd1 -c IOPlatformExpertDevice | /usr/bin/awk -F'\"' '/IOPlatformUUID/{print $4}')\" = \"$1\" ] || exit 96; shift; "
    /// Where MacAgentHelper nearly always is. Goes over every minute, so it is short; only when it finds nothing (97) is `agentbar` sent.
    public static let near = #"a="$HOME/.local/bin/MacAgentHelper"; [ -x "$a" ] || exit 97; exec "$a" "$@""#
    /// ssh gives no login PATH, so MacAgentHelper is started by its full path. 97 is our own "it is not there".
    /// Macs are updated one at a time, so the earlier names of the command and of the app are tried after the present ones.
    public static let agentbar = """
    for a in "$HOME/.local/bin/MacAgentHelper" "$HOME/.local/bin/agentbar"; do [ -x "$a" ] && exec "$a" "$@"; done; for n in "Mac Agent Helper" "Agent Helper"; do for d in "${AGENTHELPER_APPS:-/Applications}" "$HOME/Applications"; do for b in MacAgentHelper agentbar; do a="$d/$n.app/Contents/MacOS/$b"; [ -x "$a" ] && exec "$a" "$@"; done; done; done; exit 97
    """
    /// What kind of port the other Mac has this connection on (SyncKit FarPort).
    public static let port = #"set -- $SSH_CONNECTION; d=$(/sbin/ifconfig | /usr/bin/awk -v a="$3" '/^[a-z]/{i=$1;sub(/:$/,"",i)} ($1=="inet"||$1=="inet6")&&$2==a{print i;exit}'); [ -n "$d" ] || exit 0; echo "PORT $d"; /usr/sbin/networksetup -listallhardwareports | /usr/bin/awk -v d="$d" '/^Hardware Port: /{p=substr($0,16)} $1=="Device:"&&$2==d{print "NAME " p;exit}'; /usr/sbin/ipconfig getsummary "$d" 2>/dev/null | /usr/bin/awk '$1=="InterfaceType"{print "TYPE " $3;exit}'"#
    /// The other Mac's Thunderbolt bridge addresses, if a cable is in (SyncKit CableWay).
    public static let cable = #"/usr/sbin/networksetup -listallhardwareports | /usr/bin/awk '/^Hardware Port: /{p=substr($0,16)} $1=="Device:"&&p~/Thunderbolt/&&p!~/Ethernet/{print $2}' | while read -r d; do /sbin/ifconfig "$d" | /usr/bin/awk '$1=="inet"{a=a" "$2} $1=="inet6"&&$2~/^fe80:/{split($2,x,"%");a=a" "x[1]} /status: active/{s=1} END{if(s&&a!="")print "CABLE" a}'; done"#
    /// Where each Mac leaves what the others read, as the far shell writes it.
    public static let factsFolder = "\"$HOME/Library/Application Support/AgentHelper\""
    public static let factsFile = "sync-facts.json"
    /// 44: there are none.
    public static let facts = "f=\(factsFolder)/\(factsFile); [ -e \"$f\" ] || exit 44; cat \"$f\""
    /// A full sync that another Mac asks for: leave the request, look for its result, take it back. `$1` is the request's id.
    public static let asksName = "sync-asks"
    public static let ask = "cd \(factsFolder) && mkdir -p \(asksName) && cd \(asksName) && : > \"$1.new\" && mv \"$1.new\" \"$1.ask\""
    public static let look = "cd \(factsFolder)/\(asksName) || exit 3; printf '%s\\n' \"$(cat beat 2>/dev/null)\"; cat \"$1.json\" 2>/dev/null; exit 0"
    public static let withdraw = "cd \(factsFolder)/\(asksName) && rm -f \"$1.ask\""
    /// Lists one chat folder, `$1`, as the Mac that owns it published it.
    public static let list = """
    p="$1"; case "$p" in "~/"*) p="$HOME/${p#"~/"}";; esac
    [ -L "$p" ] && [ ! -e "$p" ] && { echo AWAY; exit 0; }
    # Only a folder whose parent can be looked into is surely absent.
    [ -e "$p" ] || { d="$p"; while [ ! -e "$d" ]; do [ -L "$d" ] && { echo AWAY; exit 0; }; d=$(dirname "$d"); done; [ -x "$d" ] || exit 4; echo NONE; exit 0; }
    cd "$p" 2>/dev/null || exit 3
    printf 'ROOT\\t%s\\n' "$(pwd -P)"
    w=END; find . \\( -iname secrets -o -iname '.credentials*' -o -iname auth.json \\) -prune -o -type f -exec /usr/bin/stat -f '%z%t%Fm%t%Fc%t%i%t%N' {} + || w=PART
    printf 'LINKS\\t%s\\n' "$(find . -type l 2>/dev/null | wc -l | tr -d ' ')"
    printf 'SHUT\\t%s\\n' "$(find . \\( -iname secrets -o -iname '.credentials*' -o -iname auth.json \\) -prune -print 2>/dev/null | wc -l | tr -d ' ')"
    echo $w
    """
    /// Hashes the first bytes of the files named on standard input, inside the folder `$1` that `list` gave as ROOT.
    /// The gate on the far Mac reads those names first and passes on only lines it has checked (`hashLines`).
    public static let hash = """
    cd "$1" || exit 3
    while IFS='\t' read -r n f; do [ -f "./$f" ] && [ ! -L "./$f" ] || continue; h=$(head -c "$n" "./$f" | /usr/bin/openssl dgst -sha256 -r); printf '%s\\t%s\\n' "${h%% *}" "$f"; done
    """

    // MARK: the commands, as words

    /// Whether the way there works.
    public static let alive = ["/usr/bin/true"]
    public static let probing = ["/bin/sh", "-c", probe]
    /// The name the far shell gives the command, as `$0`.
    public static let program = "MacAgentHelper"
    /// What `agentbar peer-gate` asks its own helper, over the local socket, before a list, a hash or a fetch: which chat folders it may
    /// pass on to that Mac now. The folders live only in that answer, never in the facts file other Macs read.
    public static let gateVerb = "peer-gate-shares"
    /// One request to the helper there. `me`: this Mac's own id.
    public static func call(me: String) -> [String] { ["/bin/sh", "-c", agentbar, program, "--json", "--peer", me, "raw"] }
    /// The same, but only if the Mac that answers has the hardware ID `uuid`, asked of MacAgentHelper itself. `near`: the short first try.
    public static func call(only uuid: String, me: String, near isNear: Bool) -> [String] { ["/bin/sh", "-c", isNear ? near : agentbar, program, "--only-on", uuid, "--json", "--peer", me, "raw"] }
    /// The earlier way, for a MacAgentHelper there that does not know `--only-on`: the shell asks which Mac it is.
    public static func call(on uuid: String, me: String) -> [String] { ["/bin/sh", "-c", onlyOn + agentbar, program, uuid, "--json", "--peer", me, "raw"] }
    /// The live line from the helper there. `after`: the last window already had, in seconds since 1970.
    public static func following(on uuid: String?, me: String, after: Double?) -> [String] {
        ["/bin/sh", "-c", (uuid == nil ? "" : onlyOn) + agentbar, program] + (uuid.map { [$0] } ?? []) + ["--json", "--peer", me, "follow"] + (after.map { ["--after", String($0)] } ?? [])
    }
    public static let askingPort = ["/bin/sh", "-c", port], askingCable = ["/bin/sh", "-c", cable]
    /// `script` is `ask`, `look` or `withdraw`. `id`: the request, a UUID in small letters.
    public static func asking(_ script: String, id: String) -> [String] { ["/bin/sh", "-c", script, "sh", id] }
    public static let readFacts = ["/bin/sh", "-c", facts]
    public static func listing(_ path: String) -> [String] { ["/bin/sh", "-c", list, "sh", path] }
    public static func hashing(_ root: String) -> [String] { ["/bin/sh", "-c", hash, "sh", root] }
    /// The speed test: an echo, a count of what arrives, and a stream of bytes. Nothing is written on either Mac.
    public static let echo = ["/bin/cat"]
    public static let count = ["/usr/bin/wc", "-c"]
    public static func zeros(random: Bool, bytes: Int64) -> [String] { ["/bin/dd", "if=\(random ? "/dev/urandom" : "/dev/zero")", "bs=1048576", "count=\(max(1, bytes / 1_048_576))"] }
    /// The most `zeros` may ask for, in MiB. Far above what the test sends, so a newer Mac that sends more is not refused at once.
    public static let mostMegabytes = 16_384
    /// What rsync on macOS 26 (openrsync) asks the far Mac to run when it fetches. The path comes last, quoted by `ascii(word(_:))`.
    public static let rsyncServer = ["rsync", "--server", "--sender"]
    /// Exactly these, in this order: a fetch, and a fetch that goes on where it stopped (`--append --inplace` from SSHTransport.goOn).
    public static let rsyncFetch = ["-r", "-t", "--relative", "--dirs", "--files-from=-", "--from0"], rsyncResume = ["--append", "--inplace"] + rsyncFetch

    // MARK: reading them back, for the gate

    /// The commands the helper sends. The paths are checked by the gate against the folders this Mac shares.
    public enum Shape: Equatable, Sendable { case alive, probe, call, callOnly, callOn, follow, port, cable, ask, look, withdraw, facts, list(String), hash(String), fetch(String), echo, count, zeros }

    /// What these words are, or nil if the helper never sends them.
    public static func shape(_ w: [String]) -> Shape? {
        func same(_ a: [String], _ b: [String]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { bytes($0.0, $0.1) } }
        if same(w, alive) { return .alive }
        if same(w, probing) { return .probe }
        if same(w, readFacts) { return .facts }
        if same(w, echo) { return .echo }
        if same(w, count) { return .count }
        if same(w, askingPort) { return .port }
        if same(w, askingCable) { return .cable }
        if w.count == 8, isMacID(w[6]), same(w, call(me: w[6])) { return .call }
        if w.count == 10, isHardwareID(w[5]), isMacID(w[8]), same(w, call(only: w[5], me: w[8], near: true)) || same(w, call(only: w[5], me: w[8], near: false)) { return .callOnly }
        if w.count == 9, isHardwareID(w[4]), isMacID(w[7]), same(w, call(on: w[4], me: w[7])) { return .callOn }
        if (8...11).contains(w.count), w.count >= 4, w[3] == program {
            let uuid = w.count == 9 || w.count == 11 ? w[4] : nil, rest = Array(w.dropFirst(uuid == nil ? 4 : 5))
            let after = rest.count == 6 ? Double(rest[5]).flatMap { $0.isFinite && $0 >= 0 && String($0) == rest[5] ? $0 : nil } : nil
            if uuid.map(isHardwareID) ?? true, rest.count >= 4, isMacID(rest[2]), rest.count == 4 || after != nil, same(w, following(on: uuid, me: rest[2], after: after)) { return .follow }
        }
        if w.count == 5, isRequestID(w[4]) {
            if same(w, asking(ask, id: w[4])) { return .ask }
            if same(w, asking(look, id: w[4])) { return .look }
            if same(w, asking(withdraw, id: w[4])) { return .withdraw }
        }
        if w.count == 5, isPath(w[4]) {
            if same(w, listing(w[4])) { return .list(w[4]) }
            if same(w, hashing(w[4])), w[4].hasPrefix("/") { return .hash(w[4]) }
        }
        if w.count == 4, w[0] == "/bin/dd", w[1] == "if=/dev/zero" || w[1] == "if=/dev/urandom", w[2] == "bs=1048576", w[3].hasPrefix("count="),
           let n = Int(w[3].dropFirst(6)), (1...mostMegabytes).contains(n), w[3] == "count=\(n)" { return .zeros }
        if w.count >= 5, same(Array(w.prefix(3)), rsyncServer), w[w.count - 2] == ".", let path = w.last, path.hasPrefix("/"), path.hasSuffix("/"), isPath(path) {
            let flags = Array(w.dropFirst(3).dropLast(2))
            if flags == rsyncFetch || flags == rsyncResume { return .fetch(path) }
        }
        return nil
    }
    /// Whether `line` is exactly how the helper writes these words for ssh: `ascii(command(w))` from `run`, `command(w)` from `runIfOpen` and
    /// `stream`, and for rsync its bare words with the path quoted as the fetch quotes it. Compared byte for byte.
    public static func isSent(_ line: String, as w: [String]) -> Bool {
        if bytes(line, ascii(command(w))) || bytes(line, command(w)) { return true }
        guard case .fetch(let path)? = shape(w) else { return false }
        return bytes(line, (w.dropLast() + [ascii(word(path))]).joined(separator: " "))
    }
    /// Reads back words that `command`, `ascii(command(_:))` or rsync wrote: single spaces between words, each made of single-quoted runs,
    /// `\'`, `"$(printf '\ooo…')"` runs and plain letters. nil for anything else. A caller checks the result with `isSent`.
    public static func words(_ line: String) -> [String]? {
        let b = Array(line.utf8), printfOpen = Array("\"$(printf '".utf8), printfClose = Array("')\"".utf8)
        var out: [String] = [], cur: [UInt8] = [], i = 0, started = false
        func at(_ s: [UInt8]) -> Bool { i + s.count <= b.count && Array(b[i..<i + s.count]) == s }
        while i < b.count {
            let c = b[i]
            if c == 32 {                                        // one space ends a word; two, or one at either end, are not the helper's
                guard started, i + 1 < b.count, b[i + 1] != 32 else { return nil }
                guard let s = String(validating: cur, as: UTF8.self) else { return nil }
                out.append(s); cur = []; started = false; i += 1
            } else if c == 39 {                                 // '…'
                guard let e = b[(i + 1)...].firstIndex(of: 39) else { return nil }
                cur += b[(i + 1)..<e]; i = e + 1; started = true
            } else if c == 92 {                                 // \' only
                guard i + 1 < b.count, b[i + 1] == 39 else { return nil }
                cur.append(39); i += 2; started = true
            } else if at(printfOpen) {
                i += printfOpen.count; var any = false
                while i < b.count, b[i] == 92 {
                    i += 1; var v = 0, n = 0
                    while n < 3, i < b.count, (48...55).contains(b[i]) { v = v * 8 + Int(b[i] - 48); i += 1; n += 1 }
                    guard n > 0, (128...255).contains(v) else { return nil }
                    cur.append(UInt8(v)); any = true
                }
                guard any, at(printfClose) else { return nil }
                i += printfClose.count; started = true
            } else if isPlain(c) {
                cur.append(c); i += 1; started = true
            } else { return nil }
        }
        guard started, let s = String(validating: cur, as: UTF8.self) else { return nil }
        out.append(s); return out
    }

    // MARK: which files a Mac shares, the same rules on both Macs

    /// The stores of Antigravity's own logs. Only the transcripts in them are chats.
    public static let transcriptStores = ProviderSpec.transcripts
    /// The stores of Gemini CLI's tmp folders, which hold its logs, tool output, checkpoints and programs beside the chats.
    public static let geminiStores = Provider.gemini.rawValue
    /// Of a Gemini CLI tmp folder, only the chats and the marker that names their project: `<project>/chats/session-*.jsonl` (or the older
    /// `.json`), a helper's chat `<project>/chats/<parent>/<id>.jsonl`, and `<project>/.project_root`. `bin` holds Gemini CLI's programs.
    /// The same chats HistoryKit's GeminiChats reads.
    public static func isGeminiChat(_ rel: String) -> Bool {
        let p = parts(rel)
        guard p.count >= 2, p[0] != "bin" else { return false }
        if p.count == 2 { return p[1] == ".project_root" }
        guard p[1] == "chats", let n = p.last else { return false }
        if p.count == 3 { return n.hasPrefix("session-") && (n.hasSuffix(".jsonl") || n.hasSuffix(".json")) }
        return p.count == 4 && n.hasSuffix(".jsonl")
    }
    /// Why a file is not shared. `notChat`: another kind of file in a store of transcripts or of Gemini CLI's chats.
    public enum Kept: Equatable, Sendable { case notChat, name, database, login, ours }
    /// Folders that hold logins. Nothing below one is listed, read or copied, however its name is written.
    public static func isShut(_ folder: String) -> Bool { let n = folder.lowercased(); return n == "secrets" || n.hasPrefix(".credentials") || n == "auth.json" }
    private static let settings: Set<String> = ["auth.json", "settings.json", "settings.local.json", ".mcp.json", ".claude.json", "config.toml", ".netrc"]
    /// Live databases and locks, names that may hold logins, and our own unfinished copies never leave the Mac.
    public static func skip(_ rel: String) -> Kept? {
        let parts = parts(rel), n = (parts.last ?? "").lowercased()
        if parts.contains(where: isShut) { return .login }
        if n == ".ds_store" || n.hasPrefix("._") || n.hasPrefix(".agenthelper-part-") || n.hasPrefix(".sync-") { return .ours }
        if [".sqlite", ".sqlite3", ".db", ".db3", ".vscdb", ".sock", ".lock", "-wal", "-shm", "-journal"].contains(where: { n.hasSuffix($0) }) { return .database }
        if PrivateNames.has(n) || settings.contains(n) || n.hasPrefix(".env") || n.hasSuffix(".pem") || n.hasSuffix(".key") { return .login }
        return ["token", "credential", "secret"].contains { n.contains($0) } ? .login : nil
    }
    /// nil when `rel`, a path inside the chat folder of the store `store`, is a file the helper copies. The Mac that copies lists by these,
    /// and the gate on the Mac that has the files lets nothing else be read. A name must be plain: relative, one line, no tab, and no part
    /// that is empty, "." or "..". A listing is one name per line, so names with line breaks or tabs cannot be carried.
    public static func kept(_ rel: String, store: String) -> Kept? {
        if store.hasPrefix(geminiStores), !isGeminiChat(rel) { return .notChat }
        if store.hasPrefix(transcriptStores) { let p = parts(rel); guard p.count == 4, p[1] == ".system_generated", p[2] == "logs", ["transcript.jsonl", "transcript_full.jsonl"].contains(p[3]) else { return .notChat } }
        let whole = rel.utf8.split(separator: 47, omittingEmptySubsequences: false)
        guard !rel.isEmpty, rel.utf8.first != 47, !whole.contains(where: { $0.isEmpty || $0.elementsEqual(".".utf8) || $0.elementsEqual("..".utf8) }), !parts(rel).contains(".."),
              !rel.utf8.contains(0), !rel.unicodeScalars.contains(where: { CharacterSet.newlines.contains($0) || $0 == "\t" }) else { return .name }
        return skip(rel)
    }
    // MARK: what goes to the far Mac on standard input, as the gate there reads it

    /// The input of `hashing`: one line per file, its length in bytes, a tab and its name.
    public static func hashInput(_ files: [(size: Int64, rel: String)]) -> String { files.map { "\($0.size)\t\($0.rel)" }.joined(separator: "\n") + "\n" }
    /// `hashInput` read back. nil for anything it does not write.
    public static func hashLines(_ input: [UInt8]) -> [(size: Int64, rel: String)]? {
        guard input.last == 10 else { return nil }
        let body = input.dropLast(); if body.isEmpty { return [] }
        var o: [(size: Int64, rel: String)] = []
        for line in body.split(separator: 10, omittingEmptySubsequences: false) {
            guard let tab = line.firstIndex(of: 9), let rel = String(validating: line[(tab + 1)...], as: UTF8.self) else { return nil }
            let n = line[line.startIndex..<tab]
            guard (1...18).contains(n.count), n.allSatisfy({ (48...57).contains($0) }), let size = Int64(String(decoding: n, as: UTF8.self)) else { return nil }
            o.append((size, rel))
        }
        return o
    }
    /// What openrsync (protocol 29) sends the far rsync first when it fetches with `--files-from=-` and `--from0`: its protocol version in
    /// 4 bytes, little-endian; the filter rules, of which the helper sends none, so one 4-byte 0; then each name, without "./", ending in a
    /// NUL; then an empty name. Only after all of that does the far rsync look at a file.
    public enum FetchStart {
        public static let mostBytes = 4_000_000, mostNames = 10_000
        public enum Read: Equatable { case more, bad, done(version: [UInt8], names: [String], used: Int) }
        public static func read(_ b: [UInt8]) -> Read {
            guard b.count >= 4 else { return .more }
            let v = Int32(littleEndian: b[0..<4].withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
            guard (29...99).contains(v) else { return .bad }
            guard b.count >= 8 else { return .more }
            guard b[4..<8].allSatisfy({ $0 == 0 }) else { return .bad }
            var names: [String] = [], i = 8
            while let e = b[i...].firstIndex(of: 0) {
                if e == i { return .done(version: Array(b[0..<4]), names: names, used: e + 1) }
                guard let n = String(validating: b[i..<e], as: UTF8.self), names.count < mostNames else { return .bad }
                names.append(n); i = e + 1
            }
            return b.count > mostBytes ? .bad : .more
        }
        /// The same start, with these names.
        public static func bytes(version: [UInt8], names: [String]) -> [UInt8] { version + [0, 0, 0, 0] + names.flatMap { Array($0.utf8) + [0] } + [0] }
    }

    /// The parts of a path, split at the byte the system splits at. To Swift a slash followed by an accent is another letter, and not a slash.
    public static func parts(_ s: String) -> [String] { s.utf8.split(separator: 47).map { String(decoding: $0, as: UTF8.self) } }

    // MARK: parts

    /// Byte for byte. Swift's == takes é and e with an accent for the same.
    static func bytes(_ a: String, _ b: String) -> Bool { a.utf8.elementsEqual(b.utf8) }
    private static func isPlain(_ c: UInt8) -> Bool { (97...122).contains(c) || (65...90).contains(c) || (48...57).contains(c) || c == 45 || c == 46 || c == 47 || c == 61 || c == 95 }
    /// Config.macID: small letters, digits and "-", never first, so agentbar cannot take it for an option.
    public static func isMacID(_ s: String) -> Bool {
        (1...64).contains(s.utf8.count) && !s.hasPrefix("-") && s.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
    }
    /// IOPlatformUUID, in capitals.
    public static func isHardwareID(_ s: String) -> Bool { UUID(uuidString: s).map { bytes($0.uuidString, s) } ?? false }
    /// A request's id, in small letters.
    public static func isRequestID(_ s: String) -> Bool { UUID(uuidString: s).map { bytes($0.uuidString.lowercased(), s) } ?? false }
    /// A chat folder as a Mac publishes it or as `pwd -P` gives it: from / or ~/, one line, no control characters.
    public static func isPath(_ s: String) -> Bool {
        (s.hasPrefix("/") || s.hasPrefix("~/")) && s.utf8.count < 4096 && !s.unicodeScalars.contains { $0.value < 32 || $0.value == 127 }
    }
}
