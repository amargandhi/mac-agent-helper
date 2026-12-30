import Foundation
import HelperCore

extension Router {
    func peerWord(_ args: Args, _ who: Who, _ peer: PeerInfo) async throws -> Answer {
        guard let via = who.viaPeer, peer.overSSH, let w = LifeWord(args) else { throw Self.unknownCommand("peer-word") }
        try await hub.heard(w, via: via)
        return Answer(req: "", data: .object(["n": .number(Double(w.n))]))
    }
}

extension Hub {
    // Keep the number even after a return, so a late word cannot put a Mac back to sleep.
    private struct SavedLives: Codable, Sendable { var lives: [String: MacLife], words: [String: Int64] }
    func loadLives() async throws {
        guard let json = try await ctx.db.get("peer.lives") else { return }
        let saved = try Wire.decoder().decode(SavedLives.self, from: Data(json.utf8))
        lives = saved.lives; words = saved.words
    }
    private func saveLives() async {
        let saved = SavedLives(lives: lives, words: words)
        await db("peer.lives") { try await $0.set("peer.lives", String(decoding: try Wire.encoder().encode(saved), as: UTF8.self)) }
    }
    func heard(_ w: LifeWord, via: String) async throws {
        guard let id = currentConfig().peers.first(where: { $0.uuid?.uppercased() == w.uuid.uppercased() })?.id else { throw Failure(.notFound, "That Mac is no longer on the list. Nothing was changed.") }
        speaks.insert(id)
        // The numbers come from that Mac's clock. One that was far ahead once must not silence every later word.
        let far = Int64(Date().timeIntervalSince1970 * 1000) + 300_000
        if let last = words[id], w.n <= last, last <= far || w.n > far { return }
        words[id] = w.n
        let away = w.state != .here
        lives[id] = away ? MacLife(state: w.state, because: w.because, at: Date()) : nil
        let n = asks; forgetReply(id, through: n); changes.bump(.peers)
        await peerSync.rest(id, away)
        if away { endLive(id, forGood: false) } else { liveAgain(id) }
        await saveLives()
        if let s = lives[id] { await log("mac", LifeWords.event(s, mac: Text.safe(currentConfig().peers.first { $0.id == id }?.title ?? id, max: 30)), mac: id) }
        if !away { Task { if words[id] == w.n { _ = await askNow([id], after: n) } } }
    }
    func readLives(_ list: [MacSnapshot], began: Date, question n: Int) async {
        var changed = false
        for m in list where m.state == .live && accepts(m.id, n) {
            switch m.life?.state {
            case nil, .here:
                guard let life = lives[m.id], began > life.at else { continue }
                lives[m.id] = nil
            case .asleep, .off, .signedOut:
                guard var life = m.life, lives[m.id] == nil else { continue }
                life.at = Date(); lives[m.id] = life; forgetReply(m.id)
            case .unknown: continue
            }
            changed = true; changes.bump(.peers)
            await peerSync.rest(m.id, lives[m.id] != nil)
        }
        if changed { await saveLives() }
    }
    func applyLife(_ m: inout MacSnapshot) {
        // A cached reply can still carry the word that preceded a return.
        guard let life = lives[m.id] else { if m.life?.state != .unknown { m.life = nil }; return }
        m.life = life; m.here = nil; m.way = nil
        if m.state == .live { m.state = .lastKnown }
        m.why = LifeWords.sentence(life, clock: { Say.clock($0) })
    }

    func speak() async {
        guard ownLife == nil, !currentConfig().peers.isEmpty else { return }
        let m = me(), now = Date()
        guard m.state == .live else { return }
        let g = Glance(m, room: Say.verdict(m).answer, why: [], sharesPerson: false, now: now)
        guard let old = picture else { picture = g; return }
        guard let change = Glance.matters(told: old, now: g) else { return }
        spoken.removeAll { now.timeIntervalSince($0) >= 3600 }
        guard change.urgent || spoken.count < 60 else { return }
        picture = g; say(now)
    }
    /// The word carries no figures: whoever hears it asks for them. So whatever else has changed goes along.
    private func say(_ now: Date) {
        spoken.append(now); toldLimits = LimitNews.of(accounts.value ?? [])
        let word = numbered(.here, nil), sync = peerSync
        Task { _ = await sync.tell(word, within: 8) }
    }
    /// A new reading of a limit that was made here. The other Macs would show the old one until their next round. At most every other word is for this.
    func speakOfLimits() async {
        guard ownLife == nil, !currentConfig().peers.isEmpty, let v = accounts.value else { return }
        let new = LimitNews.of(v); guard let old = toldLimits else { toldLimits = new; return }
        for a in v where a.limits.state != .live { toldLimits?[a.id] = nil }      // by now the others show it as old, so the next good reading is news
        guard new.contains(where: { id, n in old[id].map { n.matters(after: $0) } ?? true }) else { return }
        let now = Date(); spoken.removeAll { now.timeIntervalSince($0) >= 3600 }; guard spoken.count < 30 else { return }
        // This word already asks for every account. Do not ask a second time on the
        // next agent scan for the same threshold or reset. Keep unrelated changes pending.
        if picture != nil {
            let m = me()
            if m.state == .live { picture?.limits = Glance(m, room: .unknown, why: [], sharesPerson: false, now: now).limits }
        }
        say(now)
    }

    /// A look in the future is one from before the clock was put back, and says nothing.
    private var looking: Bool { lookedAt.map { abs(Date().timeIntervalSince($0)) < 120 } == true }
    func looked() {
        let first = !looking
        lookedAt = Date()
        if first, let roundAt, Date().timeIntervalSince(roundAt) > 60 { Task { await refreshPeers() } }
    }
    func refreshPeersIfDue() async {
        if currentConfig().interval(.peers) == RefreshKind.peers.automatic,
           let roundAt, (0..<170).contains(Date().timeIntervalSince(roundAt)), peers.fresh(240), !looking,
           agents.fresh(75), agents.value?.contains(where: \.isWorking) == false,
           peers.value?.contains(where: { $0.agents.contains(where: \.isWorking) }) == false,
           currentConfig().peers.allSatisfy({ speaks.contains($0.id) && (roundLive.contains($0.id) || lives[$0.id] != nil) }) { return }
        await refreshPeers(reusingRecent: true)
    }

    private func nextWord(_ state: MacLife.State, _ because: MacLife.Because? = nil) -> LifeWord {
        retryPeers?.cancel(); retryPeers = nil
        let word = numbered(state, because)
        lastLife = word.n; return word
    }
    private func numbered(_ state: MacLife.State, _ because: MacLife.Because?) -> LifeWord {
        said = max(said + 1, Int64(Date().timeIntervalSince1970 * 1000))
        return LifeWord(n: said, state: state, because: because, uuid: "")
    }
    func leaving(_ life: MacLife) async {
        ownLife = life; here = nil; changes.bump(.peers)
        let word = nextWord(life.state, life.because)         // numbered before anything is waited for, so a wake that follows is always the later one
        // What waits in memory is saved while the other Macs are told. A save that takes longer goes on until the Mac sleeps.
        let keeper = maintenance.sleep
        async let recorded: Void? = try? within(1.6) {
            if life.state == .asleep { await keeper?.asleep(lid: life.because == .lid, asked: life.asked == true, at: life.at) }
        }
        await leaveMail(life)
        async let told = peerSync.tell(word, within: 1.6); async let kept = keepHere()
        await settle(within: 1.6); _ = await (told, kept, recorded)
    }
    func back(_ why: BackAgain) async {
        picture = nil; whenBack?(why)
        if why == .woke { ownLife = nil; here = nil; forgetBeforeWake(); changes.bump(.peers) }
        let word = nextWord(.here), sync = peerSync
        async let refreshed: Void = afterWake(why)
        await sync.moved(); liveAgain()
        guard lastLife == word.n else { return }
        let first = Task { await sync.tell(word, within: 8) }
        await refreshPeers(); await refreshed
        guard lastLife == word.n else { return }
        // The network may not be up yet. Whoever did not hear that this Mac is back would go on showing it as asleep, so it is said again, with the same number.
        retryPeers = Task { [weak self] in
            var knows = await first.value
            for delay in [5, 10, 20, 30, 60] {
                guard let self, await self.isMissing(besides: knows) else { return }
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                await self.retryMissing(); if Task.isCancelled { return }
                knows.formUnion(await sync.tell(word, within: 8))
            }
        }
    }
    private func missingPeers() -> [String] {
        let live = Set(livePeers.map(\.id))
        return currentConfig().peers.map(\.id).filter { lives[$0] == nil && !live.contains($0) }
    }
    private func isMissing(besides knows: Set<String>) -> Bool { !missingPeers().isEmpty || currentConfig().peers.contains { $0.uuid != nil && lives[$0.id] == nil && !knows.contains($0.id) } }
    private func retryMissing() async {
        let ids = missingPeers(); guard !ids.isEmpty else { return }
        for id in ids { guard !Task.isCancelled else { return }; await peerSync.rest(id, false) }
        await refreshPeers()
    }
    private func afterWake(_ why: BackAgain) async {
        guard why == .woke else { return }
        await (maintenance.sleep)?.awoke(at: Date())
        await refreshAgents(); await refreshAwake()
    }
    func followLife() async {
        guard let watch = readings.mac as? LifeWatching else { return }
        if let keeper = maintenance.sleep {
            await watch.askBeforeSleep { [weak self] in
                guard let self else { return false }
                await self.refreshAgents(); await self.refreshAwake()
                return await keeper.mayRefuseSleep()
            }
        }
        await watch.followLife(leaving: { [weak self] in await self?.leaving($0) }, back: { [weak self] in await self?.back($0) })
    }
}

/// What the other Macs were last told of an account this Mac reads itself. A reading that came from another Mac is no news of this one, or two of them would tell each other the same for ever.
struct LimitNews: Equatable, Sendable {
    struct Window: Equatable, Sendable { var used: Double, resets: Date? }
    var windows: [String: Window]
    static func of(_ list: [AccountUsage]) -> [String: LimitNews] {
        Dictionary(list.filter { $0.limits.source != "peer" && $0.limits.state == .live }.map { a in
            (a.id, LimitNews(windows: Dictionary((a.limits.value ?? []).compactMap { w in w.usedPercent.map { (w.id, Window(used: $0, resets: w.resetsAt)) } }, uniquingKeysWith: { x, _ in x })))
        }, uniquingKeysWith: { x, _ in x })
    }
    /// Five points, or another period. A reset time moves by some seconds from one answer to the next, and an unused limit can have none.
    func matters(after o: LimitNews) -> Bool {
        windows.contains { id, w in
            guard let was = o.windows[id] else { return true }
            // Crossings and confirmed returns to zero can be smaller than the usual five points.
            if (w.used >= 90) != (was.used >= 90) || (w.used == 0 && was.used > 0) { return true }
            return abs(w.used - was.used) >= 5 || w.resets.map { new in was.resets.map { abs(new.timeIntervalSince($0)) > 600 } ?? false } ?? false
        }
    }
}
