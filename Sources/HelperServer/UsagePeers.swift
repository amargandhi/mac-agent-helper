import Foundation
import HelperCore

/// Keeps the token counts fresh: this Mac's from its chats, the other Macs' over the link they already share.
extension Router {
    /// Only sizes and dates are compared when nothing changed, so this costs next to nothing.
    @discardableResult func countUsage() async -> Standing.End {
        guard let u = s.history as? UsageCounting else { return .skipped }
        let result: Standing.End
        do {
            let before = try await ctx.db.get("usage_coverage")
            let more = try await within(280, on: Lanes.work) { await u.countUsage(deadline: 240) }
            NotificationCenter.default.post(name: .init("com.agenthelper.usageCounted"), object: ctx.db)
            // A counter still busy with an earlier run returns at once without saving anything.
            result = try await ctx.db.get("usage_coverage") == before ? (more ? .skipped : .unchanged) : .well
        } catch is DeadlinePassed { result = .timeout }
        catch { FileHandle.standardError.write(Data("usage.coverage.failed\n".utf8)); result = .unchanged }
        // What is on a drive that is not in this Mac is only noticed by the count.
        if let p = s.history as? PastSearching { _ = try? await within(70, on: Lanes.work) { await p.indexRecent() } }
        if let f = s.history as? RunFacting { let r = RunSurroundings(db: ctx.db, mac: hub.macID); _ = try? await within(60, on: Lanes.work) { await f.joinRuns(r, deadline: 40) } }
        return result
    }
    /// Asks each Mac that replies for what is new since last time. One that does not keeps its last figures and their time.
    func fetchUsage() async {
        guard let u = s.history as? UsageCounting else { return }
        await tellNames(quietly: true)
        for p in await ctx.config.value.peers {
            var asked = true, also = Also(); do { try await fetchUsage(from: p.id, u, &also) } catch { asked = false }
            try? await u.settleUsage(from: p.id, now: Date())
            guard asked else { continue }       // offline, or lines that could not be read, which the coverage then says
            if let f = s.history as? RunFacting { try? await fetchRuns(from: p.id, f, first: also.runs) }
            try? await fetchOrganised(from: p.id, first: also.organise)
        }
    }
    private struct Also: Sendable {
        var runs: RunNotePage?, organise: OrganisePage?
    }
    /// Decode the whole first reply once. Missing or unreadable extras are asked for separately.
    private struct FirstUsagePage: Decodable {
        let usage: UsagePage, also: Also
        private enum CodingKeys: String, CodingKey { case runs, organise }
        init(from decoder: Decoder) throws {
            usage = try UsagePage(from: decoder)
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            also = Also(runs: try? fields.decodeIfPresent(RunNotePage.self, forKey: .runs),
                        organise: try? fields.decodeIfPresent(OrganisePage.self, forKey: .organise))
        }
    }
    private func runsAsked(_ position: (book: String?, cursor: Int)) -> Args {
        var args: Args = ["after": .number(Double(position.cursor)), "limit": 500]
        if let book = position.book { args["book"] = .string(book) }
        return args
    }
    private func organisedAsked(_ position: (book: String?, after: Int, told: String?)) -> Args {
        var args: Args = ["after": .number(Double(position.after)), "limit": 1000]
        if let book = position.book { args["book"] = .string(book) }
        if let told = position.told { args["told"] = .string(told) }
        return args
    }
    /// What each Mac says of its own runs. An older version does not know the question: its runs stay "not sent", and it is asked again after an hour.
    private func fetchRuns(from peer: String, _ f: RunFacting, first: RunNotePage? = nil) async throws {
        let key = "runs.refused." + peer; if let t = try await ctx.db.get(key).flatMap(Double.init), abs(Date().timeIntervalSince1970 - t) < 3600 { return }
        for i in 0..<100 {
            if i == 0, let first {
                let (book, cursor) = try await f.runNotesCursor(of: peer)
                guard first.book != book || first.next > cursor || first.next == cursor && !first.more else { return }
                try await f.addRunNotes(first, from: peer, now: Date()); guard first.more else { return }
                try await Task.sleep(for: .seconds(1)); continue
            }
            let macs = await hub.peers
            guard macs.fresh(240), macs.value?.contains(where: { $0.id == peer && $0.state == .live }) == true else { return }
            let position = try await f.runNotesCursor(of: peer)
            let args = runsAsked(position)
            let a = try await s.sync.call(peer: peer, verb: "run-page", args: args, caller: Caller(agent: "agent-helper", pid: getpid(), proof: "process"), timeout: 30)
            if a.error?.code == .usage { try await ctx.db.set(key, "\(Date().timeIntervalSince1970)"); return }
            guard a.error == nil, let d = a.data else { return }
            let page = try Wire.decode(RunNotePage.self, from: d)
            guard page.book != position.book || page.next > position.cursor || !page.more else { return }
            try await f.addRunNotes(page, from: peer, now: Date()); guard page.more else { return }
            try await Task.sleep(for: .seconds(1))
        }
    }
    /// What was organised there: projects, rules and names. They are few, so this is quick.
    @discardableResult func fetchOrganised(from peer: String, first: OrganisePage? = nil) async throws -> Bool {
        guard let o = s.history as? Organising else { return false }; var changed = false
        let key = "organise.refused." + peer; if let t = try await ctx.db.get(key).flatMap(Double.init), abs(Date().timeIntervalSince1970 - t) < 3600 { return false }
        for i in 0..<50 {
            let bundled = i == 0 ? first : nil
            if bundled == nil {
                guard await hub.peers.value?.contains(where: { $0.id == peer && $0.state == .live }) == true else { break }
            }
            let position = try await o.organiseCursor(of: peer)
            let page: OrganisePage
            if let bundled {
                // A nudge may already have brought something newer.
                guard bundled.book != position.book || bundled.next >= position.after else { break }
                page = bundled
            } else {
                let a = try await s.sync.call(peer: peer, verb: "organise-page", args: organisedAsked(position), caller: Caller(agent: "agent-helper", pid: getpid(), proof: "process"), timeout: 20)
                if a.error?.code == .usage { try await ctx.db.set(key, "\(Date().timeIntervalSince1970)"); break }
                guard a.error == nil, let d = a.data else { break }
                page = try Wire.decode(OrganisePage.self, from: d)
            }
            guard page.book != position.book || page.next > position.after || !page.more else { break }
            // Unlike usage and runs this page carries no freshness time. Avoid reading every
            // project entry and rewriting the peer cursor when nothing at all changed.
            if !page.more, page.entries.isEmpty, page.told == nil, page.book == position.book,
               page.next == position.after, page.toldMark == position.told { break }
            if try await o.addOrganised(page, from: peer, now: Date()) { changed = true }; guard page.more else { break }
        }
        if changed { await tellNames(quietly: true) }; return changed
    }
    private func fetchUsage(from peer: String, _ u: UsageCounting, _ also: inout Also) async throws {
        // Pages in the inbox travel with their totals. Only use their position within this fetch.
        var received: (book: String, next: Int)?
        for i in 0..<100 {
            let (book, cursor, saved) = try await u.usageCursor(of: peer), moved = try await u.usageMoved(of: peer, book: book)
            let totals = received?.book == book ? received?.next ?? saved : saved
            // Asked again before every page: a Mac can go to sleep between two.
            let macs = await hub.peers; guard macs.fresh(240), macs.value?.contains(where: { $0.id == peer && $0.state == .live }) == true else { return }
            var args: Args = ["after": .number(Double(cursor)), "totals": .number(Double(totals)), "limit": 2000, "moved": .number(Double(moved))]; if let book { args["book"] = .string(book) }
            if i == 0 {
                var more: Args = [:]
                if let f = s.history as? RunFacting, let q = try? await f.runNotesCursor(of: peer) { more["runs"] = .object(runsAsked(q)) }
                if let o = s.history as? Organising, let q = try? await o.organiseCursor(of: peer) { more["organise"] = .object(organisedAsked(q)) }
                if !more.isEmpty { args["also"] = .object(more) }
            }
            let a = try await s.sync.call(peer: peer, verb: "usage-page", args: args, caller: Caller(agent: "agent-helper", pid: getpid(), proof: "process"), timeout: 30)
            guard a.error == nil, let d = a.data else { return }
            let page: UsagePage
            if i == 0 {
                let first = try Wire.decode(FirstUsagePage.self, from: d)
                page = first.usage; also = first.also
            } else { page = try Wire.decode(UsagePage.self, from: d) }
            // Always moves on, so a confused Mac cannot keep this one busy.
            guard page.book != book || page.next > cursor || (page.moved != nil && (page.movedNext ?? 0) > moved) || (page.totals != nil && (page.totalsNext ?? totals) > totals) || !page.more else { return }
            try await u.addUsage(page, from: peer, now: Date())
            if page.totals != nil, let next = page.totalsNext, next >= 0 { received = (page.book, next) }
            guard page.more else { return }
            try await Task.sleep(for: .seconds(1))
        }
    }
}
