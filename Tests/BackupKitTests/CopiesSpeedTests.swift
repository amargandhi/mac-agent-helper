import Foundation
import HelperCore
import Testing
@testable import BackupKit

/// The faster filter gives byte for byte what the first one gave. `CopiesOldFilter.swift` is that first one, unchanged.
@Suite struct CopiesSpeedTests {
    @Test(arguments: [1, 2, 3, 4]) func theSameTextAsBefore(seed: UInt64) {
        var g = Nasty(seed), changed = 0
        for _ in 0..<1500 {
            let s = g.text(), old = OldRedact.text(s), new = Redact.text(s, rules: .previous); var c = s; let could = c.withUTF8 { Redact.couldChange($0) }
            let current = Redact.text(s), checked = Redact.text(s, rules: .reference)
            #expect(Array(current.utf8) == Array(checked.utf8), "\(s.debugDescription)")
            if checked != s { #expect(could) }
            #expect(Array(old.utf8) == Array(new.utf8), "\(s.debugDescription)"); if old != s { changed += 1; #expect(could, "\(s.debugDescription)") }
        }
        #expect(changed > 500)
    }
    @Test(arguments: [1, 2, 3, 4, 5, 6]) func theSameLinesAsBefore(seed: UInt64) {
        var g = Nasty(seed), untouched = 0, lines = 0
        for n in 0..<90 {
            g.isCalm = n % 3 != 0; let p: Provider = g.one([.claude, .claude, .codex, .antigravity]), f = ChatFacts(title: g.chance(6) ? nil : "t", project: g.chance(3) ? nil : "p", chat: g.chance(6) ? nil : "c")
            var old = OldChatFilter(p, facts: f), new = ChatFilter(p, facts: f)
            new.masking = .previous
            var current = ChatFilter(p, facts: f), checked = ChatFilter(p, facts: f)
            checked.masking = .reference
            for _ in 0..<40 {
                let l = g.line(), a = old.line(l), b = new.line(l); lines += 1; if a == l { untouched += 1 }
                let fast = current.line(l), slow = checked.line(l)
                #expect(fast == slow && current.left == checked.left && current.facts == checked.facts)
                guard a == b, old.left == new.left, old.facts == new.facts else { Issue.record("\(p) \(String(decoding: l, as: UTF8.self))\n\(String(decoding: a, as: UTF8.self))\n\(String(decoding: b, as: UTF8.self))\n\(old.left) \(new.left)\n\(old.facts)\n\(new.facts)"); return }
            }
        }
        #expect(untouched > lines / 5 && untouched < lines)
    }
    /// Whole files, as a run reads them.
    @Test func theSameFilesAsBefore() async throws {
        let r = try await CopyRig(); try await r.on(["history.data": .array(["chats", "subagents"])]); var g = Nasty(77), wanted: [String: String] = [:]
        for i in 0..<12 {
            g.isCalm = i % 4 != 0; var d = Data(CopyRig.said("chat \(i)").utf8); for _ in 0..<200 { let l = g.line(); if !l.contains(10) { d.append(l); d.append(10) } }
            try r.write(".claude/projects/-work-film/f\(i).jsonl", d); var old = OldChatFilter(.claude), out = Data()
            var previous = ChatFilter(.claude), checked = ChatFilter(.claude)
            previous.masking = .previous; checked.masking = .reference
            for l in d.split(separator: 10, omittingEmptySubsequences: false).dropLast() {
                let input = Data(l), original = old.line(input)
                #expect(previous.line(input) == original)
                let x = checked.line(input)
                if !x.isEmpty { out.append(x); out.append(10) }
            }
            wanted["f\(i)"] = String(decoding: out, as: UTF8.self)
        }
        #expect(quiet(await r.engine().run("asked"))); let all = try await r.copies(); #expect(all.count == 12); for c in all { #expect(try r.text(c) == wanted[c.chat]) }
    }

    // MARK: Only what is new
    private func long(_ n: Int, _ w: String = "word") -> String { (0..<n).map { CopyRig.said("\($0) " + String(repeating: w + " ", count: 200_000)) }.joined() }
    /// A longer chat goes on from where it was. What was read before is not read again.
    @Test func onlyTheNewLinesAreRead() async throws {
        let r = try await CopyRig(); try await r.on(); try r.write(r.chat, long(9)); let e = r.engine(); #expect(quiet(await e.run("asked")))
        let one = try #require(try await r.copies().last), item = CopyItem(provider: .claude, kind: .chats, form: .chat, url: r.home.appending(path: r.chat), name: "x", stamp: try Stamp(r.home.appending(path: r.chat)), chat: "s1", parent: nil, project: nil)
        let s = try LineSource(item.url), l = try #require(one.pieces.last); let was = try #require(try await r.resume(r.chat)); #expect(try s.carryOn(was, l) && s.mark.end == l.src && s.mark.print == l.srcHash); s.close()
        try r.append(r.chat, CopyRig.said("the end")); #expect(quiet(await e.run("asked"))); var two = try #require(try await r.copies().last); #expect(try await r.resume(r.chat)?.matched == was.matched && two.id != one.id)
        r.clock += 60; try r.append(r.chat, CopyRig.said("the end")); #expect(quiet(await e.run("asked"))); #expect(try await r.resume(r.chat)?.matched == was.matched)
        two = try #require(try await r.copies().last); #expect(try r.text(two) == String(contentsOf: item.url, encoding: .utf8)); #expect(two.pieces.last?.srcHash == digest(try Data(contentsOf: item.url)), "the fingerprint still covers the whole file")
        // After a week the whole of it is read once more.
        r.clock += 8 * 86400; try r.append(r.chat, CopyRig.said("later")); #expect(quiet(await e.run("asked"))); #expect(try await r.resume(r.chat)?.matched == r.clock)
    }
    /// A short chat goes on in the same way. Its copy is the same as one made in one go, and so are the counts of what was left out.
    @Test func aShortChatGoesOnToo() async throws {
        let r = try await CopyRig(); try await r.on(); var g = Nasty(5); g.isCalm = true; func some(_ n: Int) -> Data { var d = Data(CopyRig.said("a key " + CopyRig.secrets[0]).utf8); for _ in 0..<n { let l = g.line(); if !l.contains(10) { d.append(l); d.append(10) } }; return d }
        var all = some(60); let u = try r.write(r.chat, all), e = r.engine(); #expect(quiet(await e.run("asked"))); let first = try #require(try await r.resume(r.chat)); #expect(first.src == Int64(all.count))
        for i in 1...4 { let d = some(i * 9); all.append(d); try r.append(r.chat, String(decoding: d, as: UTF8.self)); r.clock += 60; #expect(quiet(await e.run("asked"))); let x = try #require(try await r.resume(r.chat)); let n = try Data(contentsOf: u).count; #expect(x.matched == first.matched && x.src == Int64(n)) }
        let c = try #require(try await r.copies().last), fresh = try await CopyRig(); try await fresh.on(); try fresh.write(fresh.chat, try Data(contentsOf: u)); #expect(quiet(await fresh.engine().run("asked"))); let f = try #require(try await fresh.copies().first)
        #expect(try r.text(c) == fresh.text(f) && c.hash == f.hash && c.left == f.left && c.title == f.title && c.started == f.started && c.last == f.last && c.pieces.count == 1)
    }
    /// The same file, longer, but written over: near the end it is seen at once, and further back within the week.
    @Test func writtenOverInPlace() async throws {
        for (at, days) in [(0.995, 0.0), (0.4, 8)] {
            let r = try await CopyRig(); try await r.on(); let u = try r.write(r.chat, long(9)), e = r.engine(); #expect(quiet(await e.run("asked"))); let end = try #require(try await r.copies().last?.pieces.last?.src)
            let h = try FileHandle(forUpdating: u), where_ = at > 0.9 ? UInt64(end) - 5000 : UInt64(Double(end) * at); try h.seek(toOffset: where_); try h.write(contentsOf: Data("OVER".utf8)); try h.close(); try r.append(r.chat, CopyRig.said("the end")); r.clock += days * 86400
            #expect(quiet(await e.run("asked"))); #expect(try r.text(try #require(try await r.copies().last)) == String(contentsOf: u, encoding: .utf8))
        }
    }
    @Test func aFingerprintThatWasTamperedWithIsNotTrusted() throws {
        let u = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString); defer { try? FileManager.default.removeItem(at: u) }; try Data((CopyRig.said("a") + CopyRig.said("b")).utf8).write(to: u)
        let s = try LineSource(u); _ = try s.next(); let m = s.mark, piece = Piece(part: Part(name: "x", bytes: 1, hash: "x"), stored: 1, src: m.end, srcHash: m.print), good = Resume(src: m.end, hash: m.print, tail: try #require(s.tail(m.end)), state: m.state, matched: Date()); s.close()
        func goes(_ r: Resume, _ p: Piece? = nil) throws -> Bool { let s = try LineSource(u); defer { s.close() }; return try s.carryOn(r, p ?? piece) }
        #expect(try goes(good)); var r = good; r.state[3] ^= 1; #expect(try !goes(r)); r = good; r.state = []; #expect(try !goes(r)); r = good; r.tail = "0"; #expect(try !goes(r)); r = good; r.hash = "0"; #expect(try !goes(r))
        r = good; r.src -= 1; #expect(try !goes(r)); var p = piece; p.src! -= 1; #expect(try !goes(r, p)); p = piece; p.srcHash = "0"; r = good; r.hash = "0"; #expect(try !goes(r, p))
    }

    // MARK: Several at once
    @Test func manyAtOnceGiveTheSameAsOneByOne() async throws {
        let r = try await CopyRig(); try await r.on(["history.data": .array(["chats", "pictures"])]); let png = (Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data((0..<300).map { UInt8($0 % 250) })).base64EncodedString()
        for i in 0..<150 { try r.write(".claude/projects/-work-film/m\(i).jsonl", CopyRig.said("chat \(i)") + #"{"type":"user","sessionId":"x","message":{"role":"user","content":[{"type":"image","source":{"type":"base64","data":"\#(png)"}}]}}"# + "\n") }
        let s = await r.engine().run("asked"); #expect(quiet(s), "\(s.problems)"); let all = try await r.copies(); #expect(all.count { $0.kind == .chats } == 150 && all.count { $0.kind == .pictures } == 150)
        #expect(Set(r.parts()) == Set(all.flatMap(\.pieces).map(\.part.name)), "no piece without a copy"); for c in all { _ = try r.text(c) }
    }
    /// Pictures in a chat that got longer: only what was added is looked through, all of it when what was there is not the same, and once a week.
    @Test func picturesInAChatThatGrows() async throws {
        let r = try await CopyRig(); try await r.on(["history.data": .array(["chats", "pictures"])]); let e = r.engine(), path = r.home.appending(path: r.chat)
        func shot(_ n: UInt8) -> String { let d = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data((0..<300).map { UInt8($0 % 250) ^ n }); return #"{"type":"user","sessionId":"s1","message":{"role":"user","content":[{"type":"image","source":{"type":"base64","data":"\#(d.base64EncodedString())"}}]}}"# + "\n" }
        func pictures() async throws -> Int { try await r.copies().count { $0.kind == .pictures } }
        func item() throws -> CopyItem { try #require(CopyScan(home: r.home, claude: [], plan: { var p = HistoryPlan(); p.keep = [.claude: [.pictures]]; return p }()).items.first { $0.form == .inside }) }
        func found(_ r: Resume?, _ now: Date = Date()) throws -> Int { var n = 0; _ = try CopyWriter.inside(item(), resume: r, now: now) { _, _ in n += 1 }; return n }
        try r.write(r.chat, CopyRig.said("one") + shot(1)); #expect(quiet(await e.run("asked"))); #expect(try await pictures() == 1); let was = try #require(try await r.resume("s1.jsonl#pictures")); #expect(was.src == Int64(try Data(contentsOf: path).count))
        r.clock += 60; try r.append(r.chat, shot(2)); #expect(try found(was, r.clock) == 1); #expect(try found(nil) == 2); #expect(try found(was, r.clock + 8 * 86_400) == 2)
        #expect(quiet(await e.run("asked"))); #expect(try await pictures() == 2)
        // Written again with other words before it: nothing of the old note counts.
        r.clock += 60; try r.write(r.chat, CopyRig.said("two") + shot(3) + shot(1) + shot(2) + shot(4)); #expect(quiet(await e.run("asked"))); #expect(try await pictures() == 4)
        // The same length and another picture.
        r.clock += 60; try r.write(r.chat, CopyRig.said("two") + shot(3) + shot(1) + shot(2) + shot(5)); #expect(quiet(await e.run("asked"))); #expect(try await pictures() == 5)
    }
    /// A stop reaches a file that is being read, and leaves nothing half done.
    @Test func aStopWhileSeveralAreRead() async throws {
        let r = try await CopyRig(); try await r.on(); for i in 0..<9 { try r.write(".claude/projects/-work-film/b\(i).jsonl", long(6, "w\(i)")) }; let e = r.engine()
        let s = await e.run("asked") { t in if t.hasPrefix("Checking 1 ") { Task { await e.stop() } } }; let all = try await r.copies(); #expect(s.counts.uncopied == 9 - all.count && all.count < 9)
        #expect(Set(r.parts()) == Set(all.flatMap(\.pieces).map(\.part.name)), "nothing half done is left"); #expect(quiet(await e.run("asked"))); #expect(try await r.copies().count == 9)
    }
}
