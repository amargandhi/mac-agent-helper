import Foundation
import Testing

private struct Finding: Hashable {
    let path, symbol: String
    init(_ path: String, _ symbol: String) { self.path = path; self.symbol = symbol }
}

private struct Exception {
    let finding: Finding, count: Int, reason: String
    init(_ path: String, _ symbol: String, _ count: Int, _ reason: String) {
        finding = Finding(path, symbol); self.count = count; self.reason = reason
    }
}

private let allowed: [Exception] = {
    let window = "Becomes or starts the person’s program in their own window."
    let shell = "‘can’ asks what this very shell may do, so it has to try it here."
    let label = "A name shown to the reader. Nothing is opened."
    let model = "The app’s one line to the helper. It reads each answer straight into its type."
    let place = "Tells the link where a helper keeps its line and its news. The app and the tests need another place than the usual one."
    let nearby = "Bonjour only, while the person has Find nearby Macs open. macOS asks the app itself for the local network. It opens no connection: the helper proves the Mac over SSH."
    return [
        .init("agentbar/Install.swift", "Process", 1, "Starts the installer for the person who typed it."),
        .init("agentbar/Awake.swift", "Process", 1, "Opens the app’s own link."),
        .init("agentbar/VPN.swift", "execvp", 1, window),
        .init("agentbar/VPNTask.swift", "Abandon.run", 1, "vpn task asks the helper’s own VPN port on 127.0.0.1, with curl and no proxy, for that very listener’s task port, the way ProxyKit’s TaskRoutingTests do. The helper link has no question for it yet: that needs a call on ProxyService in HelperCore."),
        .init("agentbar/Open.swift", "execv", 1, window),
        .init("agentbar/Open.swift", "posix_spawn", 1, window),
        .init("agentbar/PeerGate.swift", "Paths.base", 1, "The peer gate runs as the SSH forced command, before any helper link exists."),
        .init("agentbar/PeerGate.swift", "execv", 1, "The peer gate replaces itself with the single allowed command."),
        .init("agentbar/PeerGate.swift", "posix_spawn", 1, "sshd runs the peer gate as the forced command, so it works with the helper down and starts its command itself."),
        .init("agentbar/Can/CanCommand.swift", "Abandon.run", 1, shell),
        .init("agentbar/Can/CanProbe.swift", "Abandon.run", 1, shell),
        .init("agentbar/Can/CanProbe.swift", "Abandon.Result", 2, "What such a try came to. Only a value."),
        .init("agentbar/Can/CanCaller.swift", "socket", 2, shell),
        .init("agentbar/Can/CanCaller.swift", "connect", 2, shell),
        .init("agentbar/Can/CanCaller.swift", "AF_UNIX", 2, shell),
        .init("agentbar/Can/CanProbe.swift", "facts.json", 1, label),
        .init("agentbar/RecordedRows.swift", "facts.json", 1, label),
        .init("agentbar/Guide/Guide.swift", "guide.json", 2, label),
        .init("agentbar/Remove.swift", "LocalRemoval.clearSettings", 1, "The remover calls it. It refuses every caller but the app that has left its place."),
        .init("agentbar/Remove.swift", "LocalRemoval.trash", 1, "Goes with clearSettings: the settings go to the Trash."),
        .init("AppUI/Shared/InstallRun.swift", "LocalInstall.run", 1, "The owner’s click on Install. It takes only the app’s own two scripts."),
        .init("AppUI/Shared/RemoveRun.swift", "LocalRemoval.run", 1, "The owner’s click on Remove. It takes only the app’s own remover."),
        .init("AppUI/Shared/UpdateFlow.swift", "LocalUpdate", 1, "Finishes an update with the app’s own installer."),
        .init("AppUI/Panel/PanelActions.swift", "LocalInstall.startHelper", 1, "The button that starts the helper."),
        .init("AppUI/Settings/Macs/NearbyMacBrowser.swift", "import Network", 1, nearby),
        .init("AppUI/Settings/Macs/NearbyMacPicker.swift", "import Network", 1, nearby),
        .init("AppUI/Settings/Support/SystemSettings.swift", "Paths.base", 1, "Removes the installer’s empty first-run marker once at launch, to apply the Open at login default."),
        .init("AppUI/Settings/General/GeneralTab.swift", "LocalFiles.folder", 2, "Shows the folder in Finder, and its name as help."),
        .init("AgentHelperApp/Filming.swift", "Process", 1, "For testing only."),
        .init("AgentHelperApp/Press/PressOutside.swift", "Process", 2, "For testing only."),
        .init("AgentHelperApp/MeasureMode.swift", "Shell", 4, "Its own protocol of that name, for a measured window."),
        .init("AppUI/Shared/AppModel.swift", "HelperClient", 1, model),
        .init("AppUI/Shared/AppModel.swift", "Paths.socket", 1, model),
        .init("HelperLink/Endpoint.swift", "public var home", 1, place),
        .init("HelperLink/Endpoint.swift", "public var socket", 1, place),
        .init("HelperLink/Endpoint.swift", "public var signal", 1, place),
        .init("HelperLink/Endpoint.swift", "public init", 1, place),
        .init("HelperLink/Endpoint.swift", "FileManager", 1, "Finds the home folder."),
        .init("HelperLink/Changes.swift", "FileManager", 1, "Looks whether the watched folder is there."),
        .init("HelperLink/Operations.swift", "contentsOf", 1, "Reads the small file with the news for the icon, and gives out its fields only."),
        .init("HelperLink/Wire.swift", "public init", 1, "Caller, the value the helper’s own programs use. The helper writes its proof anew from the socket.")
    ]
}()

private func check(_ findings: [Finding], _ allowed: [Exception]) -> [String] {
    var counts = Dictionary(grouping: findings, by: { $0 }).mapValues(\.count), errors = [String]()
    for e in allowed {
        let key = e.finding, n = counts.removeValue(forKey: key) ?? 0
        if n == 0 || n != e.count { errors.append("\(key.path) \(key.symbol) found \(n), allowed \(e.count)") }
        if e.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { errors.append("\(key.path) \(key.symbol) needs a reason") }
    }
    for (key, n) in counts { errors.append("\(key.path) \(key.symbol) found \(n), none allowed") }
    return errors.sorted()
}

/// A leading quote marks literal text. Interpolations return to the same scanner, even inside another interpolation. Regular expressions are stepped over.
/// `broken`: the file ended, or a line did, in the middle of something. Then the rest was not read as code and the file does not pass.
private func tokens(_ text: String) -> (words: [String], broken: String?) {
    let bytes = Array(text.utf8), end = bytes.count
    var i = 0, words = [String](), broken: String?
    func at(_ n: Int = 0) -> UInt8 { i + n < end ? bytes[i + n] : 0 }
    func word(_ c: UInt8) -> Bool { c == 95 || c >= 128 || (65...90).contains(c) || (97...122).contains(c) || (48...57).contains(c) }
    func part(_ start: Int) -> String { String(decoding: bytes[start..<i], as: UTF8.self) }
    func stop(_ what: String) { broken = broken ?? "unfinished " + what; i = end }
    func isNewLine() -> Bool { at() == 10 || at() == 13 }
    /// A backslash and what it stands before. A new line stays, for the check that follows.
    func escape(_ length: Int) { i += length; if i < end, !isNewLine() { i += 1 } }
    func isLastOnLine(_ n: Int) -> Bool { var n = n; while [32, 9].contains(at(n)) { n += 1 }; return i + n >= end || [10, 13].contains(at(n)) }
    func block() {
        i += 2; var depth = 1
        while i < end, depth > 0 {
            if at() == 47, at(1) == 42 { depth += 1; i += 2 }
            else if at() == 42, at(1) == 47 { depth -= 1; i += 2 }
            else { i += 1 }
        }
        if depth > 0 { stop("comment") }
    }
    func literal(_ hashes: Int) {
        // #"""# is a raw text with one quotation mark in it.
        let quotes = at(1) == 34 && at(2) == 34 && (hashes == 0 || isLastOnLine(3)) ? 3 : 1
        let suffix = Array(repeating: UInt8(35), count: hashes)
        let close = Array(repeating: UInt8(34), count: quotes) + suffix
        let mark = [UInt8(92)] + suffix
        i += quotes; var start = i
        while i < end {
            if at() == 34, bytes[i...].starts(with: close) {
                words.append("\"" + part(start)); i += close.count; return
            }
            if quotes == 1, isNewLine() { break }
            if at() == 92, bytes[i...].starts(with: mark) {
                if at(mark.count) == 40 {
                    words.append("\"" + part(start)); i += mark.count + 1
                    code(interpolation: true); start = i
                } else { escape(mark.count) }
            } else { i += 1 }
        }
        stop("text")
    }
    /// `#/…/#` closes on a slash with as many signs. It runs over several lines only when it starts with a new one.
    func expression(_ hashes: Int) {
        let close = [UInt8(47)] + Array(repeating: UInt8(35), count: hashes)
        i += 1; let isLong = hashes > 0 && isLastOnLine(0)
        while i < end, isLong || !isNewLine() {
            if at() == 92 { escape(1) }
            else if at() == 47, bytes[i...].starts(with: close) { i += close.count; words.append("\""); return }
            else { i += 1 }
        }
        stop("expression")
    }
    /// A slash alone begins an expression only where a value may stand, with no space behind it and an end on its line. Otherwise it divides.
    func beginsExpression() -> Bool {
        if [0, 32, 9, 10, 13].contains(at(1)) { return false }
        if let last = words.last, let c = last.utf8.first {
            if c == 34 || [41, 93, 125].contains(c) || word(c) && !before.contains(last) { return false }
            if [33, 63].contains(c), bytes[i - 1] == c { return false }
        }
        var j = i + 1
        while j < end, bytes[j] != 10, bytes[j] != 13 { if bytes[j] == 47 { return true }; j += bytes[j] == 92 ? 2 : 1 }
        return false
    }
    func code(interpolation: Bool) {
        var open = [UInt8]()
        while i < end {
            let c = at(), start = i
            if c <= 32 { i += 1; continue }
            if c == 35 || c == 34 {
                while at() == 35 { i += 1 }
                if at() == 34 { literal(i - start) } else if at() == 47, i > start { expression(i - start) } else { words.append(part(start)) }
                continue
            }
            if c == 47, at(1) == 47 { while i < end, !isNewLine() { i += 1 }; continue }
            if c == 47, at(1) == 42 { block(); continue }
            if c == 47, beginsExpression() { expression(0); continue }
            if word(c) {
                repeat { i += 1 } while word(at())
                words.append(part(start)); continue
            }
            i += 1
            if c == 96 { continue }   // Escaped identifiers are still names.
            if [40, 91, 123].contains(c) { open.append(c) }
            if [41, 93, 125].contains(c) {
                if interpolation, open.isEmpty, c == 41 { return }
                guard open.popLast() == (c == 41 ? 40 : c - 2) else { stop("brackets"); return }
            }
            words.append(part(start))
        }
        if interpolation || !open.isEmpty { stop("brackets") }
    }
    code(interpolation: false)
    return (words, broken)
}
private let before: Set<String> = ["return", "in", "case", "if", "guard", "while", "where", "else", "try", "await", "throw", "is", "as", "switch"]

private let kits: Set<String> = ["UsageKit", "MacKit", "PowerKit", "StorageKit", "SyncKit", "BackupKit", "HistoryKit", "ProxyKit", "HelperServer", "SQLite3", "Network"]
private let terminal: Set<String> = ["HelperLink", "Foundation", "Darwin", "Dispatch", "os"]
private let kinds: Set<String> = ["typealias", "struct", "class", "enum", "protocol", "let", "var", "func", "operator"]
/// The longest first, because one name can hold another.
private let files = ["config.json", "config.later.json", "facts.json", "sync-facts.json", "guide.json", "helper.sqlite", "helper.lock", "helper.out.log", "helper.err.log", "repairs.json",
                     "catalogue.json", "catalogue.later.json", "catalogue-lists.json", "catalogue-history.", "carried.json", "guest.json", "history-made.jsonl", "installer.jsonl", "icon.json",
                     "sync.lock", "start.why", ".vpn-", "Application Support/AgentHelper"].sorted { $0.count > $1.count }
private let programs: Set<String> = ["Process", "NSTask", "posix_spawn", "posix_spawnp", "execv", "execvp", "execve", "execl", "execlp", "execle", "execvP", "fexecve", "fork", "vfork", "popen",
                                     "NSUserUnixTask", "NSUserScriptTask", "NSUserAppleScriptTask", "NSUserAutomatorTask", "NSAppleScript", "OSAScript"]
private let linkPowers: Set<String> = programs.union(["exec", "Shell", "SQLite", "SQLite3", "sqlite3", "FileHandle", "FileManager", "contentsOfFile", "contentsOfDirectory", "fopen"])
private let names: Set<String> = ["Database", "HelperClient", "ConfigStore", "Endpoint", "AF_UNIX", "AF_INET", "AF_INET6", "NWConnection", "URLSession"]
/// These count wherever they stand: with the member that is used, or alone in a typealias or an extension.
private let powers: Set<String> = ["Paths", "Shell", "Abandon", "InstallerRun", "WholeFile", "LocalUpdate"]
/// The adapters count as well, but not for what only tells something. The rest starts a program, moves files or hands out the folder.
private let telling: [String: Set<String>] = [
    "LocalFiles": ["socket", "facts", "guide", "snapshot", "signal", "start"], "LocalInstall": ["Event", "Script", "hasJob", "isNew", "build"],
    "LocalRemoval": ["Result", "installed", "wasCutOff", "mark", "going", "isWhole"]]
private let access: Set<String> = ["public", "open", "package", "internal", "private", "fileprivate"]
private let declares: Set<String> = ["func", "init", "subscript", "var", "let", "typealias", "case", "extension", "protocol", "enum", "struct", "class", "actor", "import"]
private let modifiers = access.union(["static", "final", "mutating", "nonmutating", "nonisolated", "override", "convenience", "required", "lazy", "weak", "indirect", "class"])

private func scan(_ path: String, _ text: String) -> [Finding] {
    let read = tokens(text), words = ["", ""] + read.words + ["", ""]
    var found = [Finding]()
    func add(_ name: String) { found.append(Finding(path, name)) }
    if let broken = read.broken { add(broken) }
    if path.hasPrefix("HelperLink/") { for name in link(words) { add(name) }; return found }
    let limited = path.hasPrefix("HelperTerminal/")
    // A file may use these words for its own values. Without one, the bare word is the C function.
    let own = Set((2..<(words.count - 2)).filter { i in
        ["let", "var", "func", "case"].contains(words[i - 1]) || words[i + 1] == ":" && (words[i + 2].first.map { $0.isUppercase || "[(@".contains($0) } ?? false)
    }.map { words[$0] })
    for i in 2..<(words.count - 2) {
        let w = words[i], next = words[i + 1]
        if w == "import" {
            let module = kinds.contains(next) ? words[i + 2] : next
            if limited ? !terminal.contains(module) : kits.contains(module) { add("import " + module) }
        } else if w.hasPrefix("\"") {
            if w.contains("secrets"), w.dropFirst().split(separator: "/").contains("secrets") { add("secrets") }
            guard w.contains(".") || w.contains("Application Support/") else { continue }
            var rest = w
            for file in files where rest.contains(file) {
                for _ in rest.ranges(of: file) { add(file) }
                rest = rest.replacingOccurrences(of: file, with: "")
            }
        } else if names.contains(w) || programs.contains(w) || w.hasPrefix("sqlite3_") || w.hasPrefix("CFSocket") {
            add(w)
        } else if powers.contains(w) || telling[w] != nil {
            let member = next == "." ? words[i + 2] : ""
            if telling[w]?.contains(member) != true { add(member.isEmpty ? w : w + "." + member) }
        } else if ["socket", "connect", "system"].contains(w) {
            let isMember = words[i - 1] == ".", isC = isMember && ["Darwin", "Foundation"].contains(words[i - 2])
            if isC || !isMember && (next == "(" ? words[i - 1] != "func" : !own.contains(w) && next != ":" && next != ".") { add(w) }
        }
    }
    return found
}

/// HelperLink starts no program. Every use of a file counts, and so does everything public that takes or gives a place, the transport or a proof.
/// Members are also public without the word in a public extension or protocol, and so are the cases of a public enum.
private func link(_ words: [String]) -> [String] {
    enum Inside { case plain, members, cases }
    var found = [String](), around = [Inside](), coming = Inside.plain
    for i in 2..<(words.count - 2) {
        let w = words[i]
        if linkPowers.contains(w) || w.hasPrefix("sqlite3_") { found.append(w) }
        if w == "contentsOf", words[i - 1] == "(", !["append", "insert"].contains(words[i - 2]) { found.append(w) }
        if w == "open", words[i + 1] == "(", ![".", "func"].contains(words[i - 1]), words[i + 2] != "set" { found.append(w) }
        if w == "{" { around.append(coming); coming = .plain }
        if w == "}" { _ = around.popLast() }
        guard declares.contains(w), words[i - 1] != "." else { continue }
        var said = Set<String>(), j = i - 1
        while j > 1 {
            if words[j] == ")", words[j - 2] == "(" { j -= words[j - 1] == "set" ? 4 : 3; continue }   // private(set), nonisolated(unsafe)
            guard modifiers.contains(words[j]) else { break }
            said.insert(words[j]); j -= 1
        }
        let inside = around.last ?? .plain
        let isPublic = said.contains("public") || said.contains("open") || said.isDisjoint(with: access) && (inside == .members || inside == .cases && w == "case")
        coming = !isPublic ? .plain : ["extension", "protocol"].contains(w) ? .members : w == "enum" ? .cases : .plain
        guard isPublic, !["extension", "protocol", "enum", "struct", "class", "actor", "import"].contains(w) else { continue }
        // The declaration itself, up to its body or to the next one.
        var depth = 0, k = i + 1, isRisky = false
        while k < words.count - 2 {
            let t = words[k]
            if depth == 0, t == "{" || t == "}" || t == ";" || (declares.contains(t) || access.contains(t)) && words[k - 1] != "." { break }
            if t == "(" { depth += 1 } else if t == ")" { depth -= 1 }
            if ["URL", "FilePath", "Transport"].contains(t) { isRisky = true }
            if depth > 0, ["func", "init", "subscript"].contains(w), ["proof", "path", "file", "folder"].contains(where: { t == $0 || t.hasSuffix($0.capitalized) }) { isRisky = true }
            k += 1
        }
        if isRisky { found.append("public " + (w == "init" || w == "subscript" ? w : w + " " + words[i + 1])) }
    }
    return found
}

struct BoundaryTests {
    @Test func clientsUseTheLink() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "Sources")
        var found = [Finding]()
        for name in ["AppUI", "AgentHelperApp", "agentbar", "HelperTerminal", "HelperLink"] {
            let folder = root.appending(path: name)
            let entries = try #require(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, errorHandler: { url, error in
                Issue.record("Could not read \(url.path) \(error)"); return false
            }))
            var count = 0
            for case let file as URL in entries where file.pathExtension == "swift" {
                count += 1
                let path = name + "/" + file.path.dropFirst(folder.path.count + 1)
                found += scan(path, try String(contentsOf: file, encoding: .utf8))
            }
            #expect(count > 0, "No Swift files in \(folder.path)")
        }
        for error in check(found, allowed) { Issue.record("\(error)") }
    }

    @Test func plantedUses() {
        let path = "AppUI/Example.swift"
        func plant(_ text: String, _ symbol: String) {
            let once = scan(path, text), one = [Exception(path, symbol, 1, "Planted for the test.")]
            #expect(once == [Finding(path, symbol)], "\(text)")
            #expect(check(once, []).count == 1)
            #expect(check(once, one).isEmpty)
            #expect(check(scan(path, text + "; " + text), one).count == 1)
            #expect(scan(path, "/* outer /* inner */ \(text) */\n// " + text.replacingOccurrences(of: "\n", with: " ")).isEmpty)
        }
        for kit in ["UsageKit", "MacKit", "PowerKit", "StorageKit", "SyncKit", "BackupKit", "HistoryKit", "ProxyKit", "HelperServer", "SQLite3", "Network"] {
            for form in ["@testable import \(kit)", "@_exported import \(kit)", "import struct \(kit).Thing", "package import \(kit)", "import Foundation; import \(kit)"] {
                plant(form, "import " + kit)
            }
        }
        for name in ["Database", "sqlite3_open", "HelperClient", "ConfigStore", "AF_UNIX", "AF_INET", "NWConnection", "URLSession", "Process", "posix_spawn", "posix_spawnp", "execv", "execvp", "execve", "execl", "execvP", "fexecve", "vfork", "fork", "popen", "system", "socket", "connect", "Shell.run", "Abandon.run", "InstallerRun.start", "WholeFile.save"] {
            plant(name + "()", name)
        }
        plant("Paths.socket", "Paths.socket")
        plant("typealias P = Paths", "Paths")
        plant("Process.init()", "Process")
        plant("typealias P = Process", "Process")
        plant("Process\n()", "Process")
        plant("HelperClient\n .send(r)", "HelperClient")
        plant("Darwin.socket()", "socket")
        plant("let make = Endpoint.self", "Endpoint")
        #expect(scan(path, "let alerts = system.alerts").isEmpty)
        #expect(scan(path, "#/https?://x/#; Process()").map(\.symbol) == ["Process"])
        #expect(scan(path, "#/x/*y/#; Process()").map(\.symbol) == ["Process"])
        plant("Darwin /* gap */ .connect(fd)", "connect")
        plant("Darwin.system(command)", "system")
        for name in ["config.json", "facts.json", "sync-facts.json", "guide.json", "helper.sqlite", "Application Support/AgentHelper", "catalogue.json"] {
            plant("\"folder/\(name)\"", name)
        }
    }

    @Test func literalsAndLookalikes() {
        let path = "agentbar/Example.swift"
        let harmless = ####"""
        "Process() and \"URLSession\" \\(connect())"
        """
        HelperClient.send(r) // Database
        """
        #"Shell.run() \(socket())"#
        let p = ProcessInfo.processInfo
        func connect(_ s: String) { model.connect(s); Self.connect(s) }
        func socket() { model.socket(); Font.system(12); .system(10) }
        func system(_ n: Int) {}
        """####
        #expect(scan(path, harmless).isEmpty)
        let code = ####"""
        "before \(f("nested \(Process())", /* ) */ connect(fd))) after"
        #"""read \#(Paths.base.appending(path: "config.json"))"""#
        ##"raw \##(HelperClient.send(r))"##
        """####
        #expect(scan(path, code).map(\.symbol) == ["Process", "connect", "Paths.base", "config.json", "HelperClient"])
    }

    @Test func exceptionsMustBeExact() {
        let path = "agentbar/Install.swift", one = [Exception(path, "Process", 1, "Installer.")]
        #expect(check([], one).count == 1)
        #expect(check(scan(path, "Process()"), [Exception(path, "Process", 2, "Installer.")]).count == 1)
        #expect(check(scan(path, "Process()"), [Exception(path, "Process", 1, " \n")]).count == 1)
        #expect(check(scan("agentbar/Other.swift", "Process()"), one).count == 2)
        #expect(check(scan(path, "Process(); system()"), one).count == 1)
    }

    @Test func terminalAndLink() {
        let t = "HelperTerminal/One.swift", l = "HelperLink/One.swift"
        #expect(scan(t, "import HelperLink; import Foundation; import Darwin; import Dispatch; import os").isEmpty)
        #expect(scan(t, "import HelperCore; public import struct Elsewhere.T").map(\.symbol) == ["import HelperCore", "import Elsewhere"])
        #expect(scan(l, "public var home: URL { FileManager.default.homeDirectoryForCurrentUser }; private var f: FileHandle?").map(\.symbol) == ["public var home", "FileManager", "FileHandle"])
        #expect(scan(l, "public let name = 1\nlet local = FileManager.default").map(\.symbol) == ["FileManager"])
        #expect(scan(l, "public private(set) var file: FileHandle?").map(\.symbol) == ["FileHandle"])
        for name in ["Process", "posix_spawn", "posix_spawnp", "exec", "execv", "execvp", "execve", "execl", "Shell", "SQLite", "SQLite3", "sqlite3_open"] {
            #expect(scan(l, name).map(\.symbol) == [name])
        }
        #expect(scan(l, "public func open(_ f: FileHandle)\n -> FileManager { fatalError() }; public typealias P = Process").map(\.symbol) == ["FileHandle", "FileManager", "Process"])
    }
}
