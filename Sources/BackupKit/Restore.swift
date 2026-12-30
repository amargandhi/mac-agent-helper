import Foundation
import HelperCore
import CryptoKit

extension BackupPlan {
    /// `mac`: the name of another Mac's folder in the backup, when a person asks for a chat of that Mac.
    func restore(_ asked: String, to folder: URL, mac: String? = nil) async throws -> URL {
        guard !asked.isEmpty, folder.isFileURL, !FileManager.default.fileExists(atPath: folder.path) else {
            throw Failure(.notMet, "Nothing restored. The folder must be new.", fix: "Choose an unused folder name.")
        }
        try validate(create: false, allowUnstarted: true)
        let parent = folder.deletingLastPathComponent().resolvingSymlinksInPath().path + "/"
        guard !parent.hasPrefix(destination.resolvingSymlinksInPath().path + "/") else { throw ArchiveError.unsafePath }
        // A copy put among the working chats would be read as one of them.
        for source in sources { for root in source.roots where parent.hasPrefix(root.resolvingSymlinksInPath().path + "/") {
            throw Failure(.notMet, "That folder is inside \(source.title). Nothing was restored.", fix: "Choose a new folder outside the folders your agents work in.")
        } }
        let db = try connection(), fm = FileManager.default
        func folders(_ url: URL) throws -> [URL] {
            // Only what is surely not there counts as absent. A folder that cannot be read just now could hold the newest copy.
            if absent(url) { return [] }
            guard let names = try? fm.contentsOfDirectory(atPath: url.path) else { throw ArchiveError.unavailable }
            // The same spelling as when saving, as this Mac's notes go by it.
            return try names.filter { !$0.hasPrefix(".") }.sorted().map { url.appending(path: $0) }.filter { place in
                var info = stat()
                guard lstat(place.path, &info) == 0 else { if errno == ENOENT { return false }; throw ArchiveError.unavailable }
                return info.st_mode & S_IFMT == S_IFDIR
            }
        }
        // "incomplete:" in front asks for whatever was saved of T3's messages, also when some of it is gone.
        let partial = asked.hasPrefix("incomplete:"), asked = partial ? String(asked.dropFirst(11)) : asked
        // Only this Mac's own folder is opened. Chats another Mac saved are nobody's to read here, unless a person names that Mac,
        // such as one that is gone. An archive of an earlier version says nothing about whose it is, so that one is named as well.
        let own = destination.lastPathComponent, front = asked.split(separator: "/", omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let nobody = Failure(.notFound, "There is no folder of saved chats of that name. Nothing was restored.", fix: "Look in the folder for saved chats for the name of the Mac.")
        if let mac, mac != own { guard root != nil, component(mac) else { throw nobody } }
        let place = mac.map { destination.deletingLastPathComponent().appending(path: $0) } ?? destination
        if mac != nil && absent(place) { throw nobody }
        let id = asked.contains("/") && front == (mac ?? own) ? String(asked.dropFirst(front.count + 1)) : asked
        var matches: [(Manifest, Entry, [Entry])] = []
        var messages: [Messages] = [], unsure = false
        for location in try folders(place) {
            let manifest = try await Manifest(folder: location, db: db, create: false)
            if manifest.entries.contains(where: { $0.bookmark != nil }) {
                let found = try Messages(manifest, id: id)
                if found.mayHoldMore && !partial { unsure = true }
                if !found.isEmpty { messages.append(found) }
                continue
            }
            if !manifest.missing.isEmpty || manifest.damagedLists > 0 { unsure = true }
            var latest: [String: Entry] = [:]
            for entry in manifest.entries where entry.matches(id, source: location.lastPathComponent) { latest[entry.key] = entry }
            matches += latest.values.map { entry in (manifest, entry, manifest.entries.filter { $0.key == entry.key && $0.version != entry.version && manifest.whole($0) }) }
        }
        guard matches.count + messages.count <= 1 else {
            throw Failure(.ambiguous, "More than one saved file matches.", fix: "Use the source and relative path.")
        }
        if let (manifest, entry, earlier) = matches.first {
            // Never an older copy without a word. Somebody who names the version has chosen it.
            guard manifest.confirmed(entry) || id == entry.version.uuidString else {
                throw Failure(.failed, "The latest saved version of this chat is unconfirmed: a list that came after it is gone from the drive. Nothing was restored.",
                              fix: "Save again, or ask for \(entry.version.uuidString) and a new folder to have this older version.")
            }
            do { return try entry.restore(from: manifest.folder, to: folder) } catch let error as ArchiveError where [.corrupt, .unreadable].contains(error) {
                try manifest.folder.check()
                try? await Manifest.spoil(Set(entry.parts.filter { (try? $0.load(from: manifest.folder, fresh: true)) == nil }.map(\.name)), manifest.folder.url, db)
                guard let old = earlier.last else { throw error }
                throw Failure(.failed, "The saved chat is missing or damaged, so it was not restored.", fix: "An earlier one may be whole. Ask for \(old.version.uuidString) and a new folder.")
            }
        }
        if let found = messages.first {
            guard found.isSure || partial else {
                throw Failure(.failed, "The last save of these messages did not finish or cannot be confirmed. Nothing was restored.",
                              fix: "Save again, or ask for incomplete:\(asked) and a new folder to have what was saved.")
            }
            return try found.write(to: folder, partial: partial)
        }
        if unsure { throw Failure(.failed, "No matching chat was found, but part of what was saved is missing or did not finish, so it may have been in there. Nothing was restored.", fix: "Save again, then try once more.") }
        throw Failure(.notFound, "No matching chat was restored.", fix: "Check the chat ID or relative path." + (mac == nil ? " A chat that another Mac saved is found only if you name that Mac." : ""))
    }
}

/// What the backup holds of T3's messages for one thread, one table or all of it.
struct Messages {
    let manifest: Manifest
    private let id: String, wanted: [Entry], everything: Bool
    private var newest: [String: String] = [:]            // message: hash of its newest line
    private var texts = Set<String>(), bare = Set<String>(), unread = 0

    var isEmpty: Bool { texts.isEmpty }
    /// Every list and piece was read, the last run finished, and every message has its text.
    var isSure: Bool { !mayHoldMore && !newest.values.contains(where: bare.contains) }
    var mayHoldMore: Bool { unread > 0 || !manifest.isComplete || !manifest.missing.isEmpty || manifest.damagedLists > 0 }

    init(_ manifest: Manifest, id: String) throws {
        self.manifest = manifest
        self.id = id
        let table = manifest.entries.contains { $0.key == id || $0.path == id }
        let source = manifest.folder.url.lastPathComponent
        everything = table || id == source || ["t3", "t3-messages"].contains(id) && source != "t3-earlier"
        wanted = manifest.entries.filter { !table || $0.key == id || $0.path == id }
        for entry in wanted {
            guard let lines = lines(entry) else { unread += 1; continue }
            for line in lines {
                let row = try read(line), print = digest(line)
                guard isWanted(row) else { continue }
                newest[message(row, entry)] = print
                texts.insert(print)
                if !["text", "content", "search_text"].contains(where: { row[$0] is String }) { bare.insert(print) }
            }
        }
    }

    private func lines(_ entry: Entry) -> [Data]? {
        var data = Data()
        for part in entry.parts { guard let piece = try? part.load(from: manifest.folder) else { return nil }; data += piece }
        return digest(data) == entry.hash ? data.split(separator: 10).map { Data($0) } : nil
    }
    private func read(_ line: Data) throws -> [String: Any] {
        guard let row = try JSONDepth.safeObject(with: line) as? [String: Any] else { throw ArchiveError.corrupt }
        return row
    }
    private func isWanted(_ row: [String: Any]) -> Bool {
        let source = manifest.folder.url.lastPathComponent, usual = source != "t3-earlier"
        if everything { return true }
        let front = [source + "/", usual ? "t3/" : source + "/"].first(where: id.hasPrefix)
        return row["thread_id"] as? String == String(id.dropFirst(front?.count ?? 0))
    }
    /// A message without an ID of its own is known by its row. JSON's null is a value too, so it is passed over by name.
    private func message(_ row: [String: Any], _ entry: Entry) -> String {
        for name in ["message_id", "id"] {
            if let text = row[name] as? String, !text.isEmpty { return "\(entry.key) \(name) \(text)" }
            if let number = row[name] as? NSNumber { return "\(entry.key) \(name)# \(number)" }
        }
        return "\(entry.key) row \(row["backup_rowid"] ?? 0)"
    }

    /// The newest text of every message, also of those that are gone from T3. Earlier texts go into a second file beside it.
    func write(to folder: URL, partial: Bool) throws -> URL {
        try directory(folder, create: true, exclusive: true)
        let output = try OpenFolder(folder)
        func write(_ name: String, latest: Bool) throws {
            var hash = SHA256(), written = Set<String>()
            try publish(name, in: output, direct: true) { file in
                func put(_ data: Data) throws { try file.write(contentsOf: data); hash.update(data: data) }
                for key in Set(wanted.map(\.key)).sorted() {
                    for range in MessageRange.of(wanted.filter { $0.key == key }) {
                        var found: [(row: Int64, line: Data)] = []
                        for entry in range.versions {
                            guard let lines = lines(entry) else {
                                guard partial else { throw ArchiveError.corrupt }
                                // What is missing must not pass unseen.
                                if latest { try put(Data("{\"table\":\"\(key)\",\"messages_missing_from_the_backup\":\(entry.count ?? 0)}\n".utf8)) }
                                continue
                            }
                            for line in lines {
                                let row = try read(line), print = digest(line)
                                guard isWanted(row), (newest[message(row, entry)] == print) == latest, written.insert(print).inserted else { continue }
                                found.append(((row["backup_rowid"] as? NSNumber)?.int64Value ?? 0, line))
                            }
                        }
                        // In the order T3 has them. One that was changed later still comes before its reply.
                        for (_, one) in found.enumerated().sorted(by: { ($0.element.row, $0.offset) < ($1.element.row, $1.offset) }) { try put(one.line + Data([10])) }
                    }
                }
                return hex(hash.finalize())
            }
        }
        try write("messages.jsonl", latest: true)
        if texts.count > newest.count { try write("earlier-versions.jsonl", latest: false) }
        return folder.appending(path: "messages.jsonl")
    }
}
