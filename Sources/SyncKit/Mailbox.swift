import Foundation
import HelperCore

/// One sealed note from each Mac in the owner's iCloud Drive. This part writes and reads them and shares the key; the app carries the files (`MailCarrier`).
///
/// The key goes only from helper to helper over SSH, and a Mac that is offered one asks the sender back over its own connection before it takes it.
/// A note counts only when its counter is higher than the last one, so an old one put back is not news, and its time says how old it is.
public actor Mailbox: MailboxService {
    public typealias Call = @Sendable (_ peer: String, _ args: [String: JSONValue], _ timeout: TimeInterval) async throws -> Answer
    private struct Far: Codable { var key: String?, on: Bool?, older: Bool?, account: String?, asked: Date?, said: MailboxReport.Mac.State? }
    /// All but the key itself.
    private struct Kept: Codable {
        var on: Bool?, everyMac = false, key: MailKeyFact?, file: String?, n: Int64 = 0, wrote: Date?, drop: [String] = []
        var far: [String: Far] = [:], seen: [String: MailSeen] = [:]            // by hardware id
    }
    private let context: HelperContext, place: MailPlace, keys: MailKeyKeeping, call: Call, account: @Sendable () -> String?, clock: @Sendable () -> Date
    private var me: String?, kept = Kept(), isReady = false, key: MailKey?, keyTrouble = false, writeTrouble = false, turnedOn: Date?
    private var told: (glance: Glance, note: MailNote)?, due = true, read: [String: Data] = [:], errand: MailErrand?, asking: Set<String> = [], isOffering = false, offered: [String: String] = [:]

    public init(_ context: HelperContext, call: @escaping Call) { self.init(context, base: Paths.base, keys: MailKeychain(), uuid: nil, account: { AppleAccount.mark }, call: call) }
    init(_ context: HelperContext, base: URL, keys: MailKeyKeeping, uuid: String?, account: @escaping @Sendable () -> String?, clock: @escaping @Sendable () -> Date = { Date() }, call: @escaping Call) {
        self.context = context; place = MailPlace(base); self.keys = keys; me = uuid; self.account = account; self.clock = clock; self.call = call
    }

    // MARK: what is kept
    private func ready() async throws {
        if me == nil { me = await MacProbe.thisMac() }
        guard !isReady else { return }
        let old = try await context.db.get("mailbox").flatMap { try? Wire.decoder().decode(Kept.self, from: Data($0.utf8)) }
        if !isReady { if let old { kept = old }; isReady = true }
    }
    private func keep(_ k: Kept) async throws { try await context.db.set("mailbox", String(decoding: Wire.bytes(k), as: UTF8.self)) }
    /// One change at a time from its start until it is saved. Never held while another Mac is asked.
    private var isBusy = false, waiting: [CheckedContinuation<Void, Never>] = []
    private func alone<T: Sendable>(_ f: () async throws -> T) async throws -> T {
        if isBusy { await withCheckedContinuation { waiting.append($0) } } else { isBusy = true }
        defer { if waiting.isEmpty { isBusy = false } else { waiting.removeFirst().resume() } }
        return try await f()
    }
    private var isOn: Bool { kept.on == true }
    private func peers() async -> [(id: String, title: String, uuid: String)] { await context.config.value.peers.compactMap { p in p.uuid.map { (p.id, p.title, $0.uppercased()) } } }

    // MARK: the key
    /// The key this Mac uses, made when there is none yet. nil: the Keychain did not give it, and nothing is made in its place.
    private func ownKey() async -> MailKey? {
        if let key { return key }
        do {
            if let f = kept.key {
                if let d = try keys.load(f.id), let k = MailKey(d) { key = k; keyTrouble = false; return k }
                try await take(MailKey(), round: f.round)              // gone from the Keychain. A Mac that still has it has the earlier one, which stays
            } else { try await take(MailKey(), round: 1) }
            keyTrouble = false; return key
        } catch { keyTrouble = true; return nil }
    }
    /// `gone`: Macs that are to be forgotten in the same step, so a key that could not be changed is tried again.
    private func take(_ k: MailKey, round: Int, without gone: [String] = []) async throws { try await take(k, .init(id: k.id, round: round, made: Int64(clock().timeIntervalSince1970 * 1000)), without: gone) }
    private func take(_ k: MailKey, _ f: MailKeyFact, without gone: [String] = [], on: Bool = false) async throws {
        guard let me else { throw Failure(.failed, "This Mac could not read its own hardware id. Nothing was changed.", retry: "safe") }
        try keys.save(k.bytes, as: f.id)
        guard try keys.load(f.id) == k.bytes else { throw Failure(.failed, "The Keychain did not keep the mailbox key.") }
        var new = kept; for u in gone { new.far[u] = nil; new.seen[u] = nil }
        if on { new.on = true; new.everyMac = true }
        if let was = kept.file { Self.drop(was, &new) }
        new.key = f; new.file = k.file(me); for u in new.far.keys where new.far[u]?.key != f.id { new.far[u]?.asked = nil }
        do { try await keep(new) } catch { if f.id != kept.key?.id { keys.remove(f.id) }; throw error }
        if let old = kept.key?.id, old != f.id { keys.remove(old) }
        if on { turnedOn = clock() }
        kept = new; key = k; keyTrouble = false; read = [:]; due = true
    }
    private static func drop(_ file: String, _ k: inout Kept) { if !k.drop.contains(file) { k.drop = k.drop.suffix(7) + [file] } }
    public func newKey() async throws {
        try await alone {
            try await ready(); guard isOn else { throw Failure(.notMet, "The iCloud mailbox is off. Nothing was changed.") }
            _ = await ownKey(); try await take(MailKey(), round: (kept.key?.round ?? 0) + 1); await tellApp()
        }
    }

    // MARK: on and off
    public func set(on: Bool, everyMac: Bool) async throws {
        try await alone {
            try await ready()
            guard me != nil else { throw Failure(.failed, "This Mac could not read its own hardware id. Nothing was changed.", retry: "safe") }
            if on, await ownKey() == nil { throw Failure(.failed, "The Keychain did not keep the mailbox key. Nothing was changed.", fix: "Sign in at the desktop on this Mac, then try again.") }
            var new = kept; new.on = on; new.everyMac = on && everyMac
            if on { new.drop.removeAll { $0 == new.file }; for u in new.far.keys { new.far[u]?.asked = nil } }
            // What was written goes too, so nothing about this Mac stays in iCloud Drive.
            else { if let f = new.file { Self.drop(f, &new) }; new.wrote = nil }
            try await keep(new); kept = new; told = nil; if on { turnedOn = clock(); due = true }
            guard await tellApp() else { throw Failure(.failed, "The mailbox is \(on ? "on" : "off"), but the app could not be told yet. This is tried again by itself.", retry: "safe") }
        }
    }

    // MARK: every beat
    public func beat(_ note: MailNote, _ glance: Glance, live: Set<String>) async -> Bool {
        (try? await alone { try await look(note, glance, live) }) ?? false
    }
    private func look(_ note: MailNote, _ glance: Glance, _ live: Set<String>) async throws -> Bool {
        try await ready()
        guard isOn else { if !kept.drop.isEmpty { await tellApp() }; return false }
        guard let me, await ownKey() != nil else { return false }
        let list = await peers()
        // A Mac that had the key and is no longer on the list must not read what comes after. Nothing is written until the key is another one.
        let gone = kept.far.filter { f in f.value.key != nil && !list.contains { $0.uuid == f.key } }.map(\.key)
        if !gone.isEmpty { do { try await take(MailKey(), round: (kept.key?.round ?? 0) + 1, without: gone) } catch { keyTrouble = true; return false } }
        guard let k = key else { return false }
        await write(note, glance, k, me); let news = await collect(list, k); await tellApp()
        offer(list.filter { live.contains($0.id) }); return news
    }
    public func leaving(_ note: MailNote) async {
        try? await alone { try await ready(); guard isOn, let me, let k = await ownKey() else { return }; await put(note, k, me); told = nil }
    }
    /// Not more often than this: something that cannot wait, and all else.
    static let soon: TimeInterval = 60, usual: TimeInterval = 180
    static func isDue(_ note: MailNote, _ glance: Glance, told: (glance: Glance, note: MailNote)?, wrote: Date?, now: Date) -> Bool {
        guard let wrote, (0...86_400).contains(now.timeIntervalSince(wrote)) else { return true }
        let age = now.timeIntervalSince(wrote); guard age >= soon else { return false }
        guard let told else { return age >= usual }
        if Glance.matters(told: told.glance, now: glance)?.urgent == true { return true }
        guard age >= usual else { return false }
        let moved = abs((note.awakeUntil ?? .distantPast).timeIntervalSince(told.note.awakeUntil ?? .distantPast)) > 600
        return moved || Glance.matters(told: told.glance, now: glance) != nil || age >= Double(told.note.holds)
    }
    private func write(_ note: MailNote, _ glance: Glance, _ k: MailKey, _ me: String) async {
        guard due || Self.isDue(note, glance, told: told, wrote: kept.wrote, now: clock()) else { return }
        if await put(note, k, me) { told = (glance, note); due = false }
    }
    @discardableResult private func put(_ note: MailNote, _ k: MailKey, _ me: String) async -> Bool {
        var note = note, new = kept
        // From the clock, so it also grows when this Mac's own settings came from an older backup.
        new.n = max(kept.n + 1, Int64(clock().timeIntervalSince1970 * 1000)); note.n = new.n; note.at = clock(); new.wrote = note.at
        do { try place.prepare(); let d = try k.seal(note, from: me); try await keep(new); kept.n = new.n; try WholeFile.save(d, to: place.out(k.file(me))); kept.wrote = new.wrote; writeTrouble = false; return true }
        catch { writeTrouble = true; return false }
    }
    /// Notes the app has brought since the last look. One counts once its counter is saved, so an older one cannot come back after a restart.
    private func collect(_ list: [(id: String, title: String, uuid: String)], _ k: MailKey) async -> Bool {
        var news = false, new = kept, got: [String: Data] = [:]
        for p in list {
            guard let d = try? Data(contentsOf: place.in(k.file(p.uuid))), read[p.uuid] != d else { continue }; got[p.uuid] = d
            let was = kept.seen[p.uuid]
            guard var note = try? k.open(d, from: p.uuid), was.map({ note.n >= $0.note.n }) ?? true else { new.far[p.uuid, default: .init()].said = .unreadable; continue }
            // Whoever sealed it has the key, however it got it.
            new.far[p.uuid, default: .init()].said = nil; new.far[p.uuid]?.key = k.id; guard note.n != was?.note.n else { continue }
            new.far[p.uuid]?.on = true; new.far[p.uuid]?.older = nil
            let now = clock(); note.at = min(note.at, now)              // a clock that is ahead does not make a note newer than its arrival
            note.jobs = note.jobs.prefix(8).map { var j = $0; j.tool = Text.safe(j.tool, max: 24); return j }; note.limits = Array(note.limits.prefix(48)); note.holds = min(max(60, note.holds), 7200)
            new.seen[p.uuid] = .init(note: note, arrived: now); news = true
        }
        guard !got.isEmpty else { return false }
        do { try await keep(new) } catch { return false }
        kept = new; read.merge(got) { $1 }; return news
    }
    /// What the app is to carry. Written only when it changed.
    @discardableResult private func tellApp() async -> Bool {
        guard let me else { return false }; let all = await peers()
        if let c = place.load(MailCarried.self, place.carried), kept.drop.contains(where: c.dropped.contains) { var new = kept; new.drop.removeAll(where: c.dropped.contains); if (try? await keep(new)) != nil { kept = new } }
        let k = isOn ? key : nil
        let e = MailErrand(on: k != nil, mine: k?.file(me), others: k.map { k in all.map { k.file($0.uuid) } } ?? [], drop: kept.drop.filter { $0 != k?.file(me) })
        guard e != errand else { return true }
        do { try place.prepare(); try place.save(e, to: place.errand); errand = e; return true } catch { writeTrouble = true; return false }
    }

    // MARK: from helper to helper
    /// One Mac at a time, beside the beat. Asked again after five minutes while something is missing, else once a day.
    private func offer(_ live: [(id: String, title: String, uuid: String)]) {
        let now = clock(), next = live.first { p in
            guard !asking.contains(p.uuid) else { return false }; let f = kept.far[p.uuid]
            guard let at = f?.asked, now >= at else { return true }
            return now.timeIntervalSince(at) > (f?.key == kept.key?.id && kept.seen[p.uuid] != nil && f?.on == true ? 86_400 : 300)
        }
        guard !isOffering, let next else { return }; isOffering = true
        Task { await self.offer(next.id, next.uuid); self.isOffering = false }
    }
    func offer(_ id: String, _ uuid: String) async {
        guard let me, let k = key, let f = kept.key, isOn, !asking.contains(uuid) else { return }
        asking.insert(uuid); defer { asking.remove(uuid) }
        let every = kept.everyMac; kept.far[uuid, default: .init()].asked = clock()
        // `active` and not `on`: that name is where a request goes, and is taken out on the way.
        func word(_ more: [String: JSONValue]) -> [String: JSONValue] { f.args.merging(["uuid": .string(me), "active": true, "every_mac": .bool(every)]) { $1 }.merging(more) { $1 } }
        offered[uuid] = f.id; defer { offered[uuid] = nil }
        // Not reached: tried again in five minutes.
        guard var a = try? await call(id, word([:]), 20) else { return }
        if a.error == nil, a.data?["wants"]?.bool == true {
            guard key?.id == f.id, isOn, let b = try? await call(id, word(["k": .string(k.bytes.base64EncodedString()), "account": account().map { .string(k.account($0)) } ?? .null]), 40) else { return }; a = b
        }
        let said = a; try? await alone { await learn(uuid, said.error.map { $0.code == .usage ? nil : .null } ?? said.data ?? .null) }
    }
    /// What another Mac said of itself. nil: it does not know this word.
    private func learn(_ uuid: String, _ d: JSONValue?) async {
        guard await peers().contains(where: { $0.uuid == uuid }) else { return }
        var f = kept.far[uuid] ?? .init(); f.older = d == nil ? true : nil; if let on = d?["active"]?.bool { f.on = on }
        if let i = d?["id"]?.string { f.key = i.isEmpty ? nil : i }
        // Marks made with two different keys cannot be compared.
        if f.key != kept.key?.id { f.account = nil }
        else if let theirs = d?["account"] { f.account = if let k = key, let mark = theirs.string, let mine = account() { mark == k.account(mine) ? "same" : "other" } else { nil } }
        var new = kept; new.far[uuid] = f; try? await keep(new); kept = new
    }
    private func myself() -> [String: JSONValue] { ["id": .string(kept.key?.id ?? ""), "active": .bool(isOn), "account": key.flatMap { k in account().map { .string(k.account($0)) } } ?? .null] }
    public func heard(_ word: [String: JSONValue]) async throws -> JSONValue {
        try await ready(); let w = JSONValue.object(word)
        guard let uuid = word["uuid"]?.string?.uppercased(), let p = await peers().first(where: { $0.uuid == uuid }) else { throw Failure(.notFound, "That Mac is not on the list. Nothing was changed.") }
        // "Did you give me this key?"
        if let id = word["did"]?.string { return .object(["yes": .bool(isOn && offered[uuid] == id && kept.key?.id == id), "every_mac": .bool(kept.everyMac)].merging(kept.key?.args ?? [:]) { $1 }) }
        // The later round stays. One far above ours would leave no room for a change of key after it.
        guard let theirs = MailKeyFact(w), theirs.round <= (kept.key?.round ?? 0) + 10_000 else { throw Failure(.usage, "That was not a mailbox word. Nothing was changed.") }
        if kept.key != nil { _ = try await alone { await ownKey() } }
        func isBetter() -> Bool { kept.key.map { theirs.id != $0.id && theirs.beats($0) } ?? true }
        let better = isBetter(), joins = kept.on == nil && word["every_mac"]?.bool == true
        if better || joins {
            var k: MailKey?
            if better {
                guard let b = word["k"]?.string else { return .object(myself().merging(["wants": true]) { $1 }) }
                guard let d = Data(base64Encoded: b), let given = MailKey(d), given.id == theirs.id else { throw Failure(.usage, "That was not a mailbox key. Nothing was changed.") }; k = given
            }
            guard let me else { throw Failure(.failed, "This Mac could not read its own hardware id. Nothing was changed.", retry: "safe") }
            // Any program with SSH access could have sent it. That Mac is asked over this Mac's own connection, which makes sure of the Mac first.
            let a = try await call(p.id, ["uuid": .string(me), "did": .string(theirs.id)], 12)
            guard a.error == nil, let said = a.data, said["yes"]?.bool == true, MailKeyFact(said) == theirs else { throw Failure(.notMet, "That Mac says it gave no key. Nothing was changed.") }
            // Looked at again: another key, or the owner's own choice, may have come meanwhile. One where it was turned off by hand stays off.
            try await alone {
                let turnsOn = said["every_mac"]?.bool == true && kept.on == nil
                if let k, isBetter() { try await take(k, theirs, on: turnsOn) }
                else if turnsOn, kept.key != nil { var new = kept; new.on = true; new.everyMac = true; try await keep(new); kept = new; turnedOn = clock(); due = true }
                await tellApp()
            }
        }
        // Its account mark can only be read once both have the same key.
        var said = word; if word["k"] == nil { said["account"] = nil }; said["id"] = .string(theirs.id); let all = said
        try await alone { await learn(uuid, .object(all)) }
        return .object(myself())
    }

    // MARK: for others
    public func notes() async -> [String: MailSeen] {
        guard (try? await ready()) != nil, isOn else { return [:] }
        return Dictionary(await peers().compactMap { p in kept.seen[p.uuid].map { (p.id, $0) } }, uniquingKeysWith: { a, _ in a })
    }
    public func report() async -> MailboxReport {
        try? await ready(); let c = place.load(MailCarried.self, place.carried), now = clock(), all = await peers()
        let macs = all.map { p in MailboxReport.Mac(id: p.id, title: p.title, state: state(p.uuid), seen: isOn ? kept.seen[p.uuid] : nil) }
        // The app says it is there every five minutes while the mailbox is on.
        let carried = c.flatMap { now.timeIntervalSince($0.at) < 900 && $0.at >= (turnedOn ?? .distantPast).addingTimeInterval(-1) ? $0 : nil }
        let state: MailboxReport.State = !isOn ? .off : keyTrouble ? .keyTrouble : writeTrouble ? .failed
            : carried == nil ? (turnedOn.map { now.timeIntervalSince($0) < 90 } == true ? .starting : .waitingForApp)
            : carried!.state == .noDrive ? .noDrive : carried!.state == .notAllowed ? .notAllowed : carried!.state == .failed ? .failed
            : macs.contains { $0.state == .ready } ? .ready : .waitingForMacs
        return MailboxReport(on: isOn, state: state, everyMac: kept.everyMac, wrote: isOn ? c?.wrote : nil, macs: macs)
    }
    private func state(_ uuid: String) -> MailboxReport.Mac.State {
        let f = kept.far[uuid]
        if f?.older == true { return .older }
        if let said = f?.said { return said }
        if f?.on == false { return .off }
        guard f?.key != nil, f?.key == kept.key?.id else { return kept.seen[uuid] == nil || f?.key != nil ? .needsKey : .ready }
        if f?.account == "other" { return .otherAccount }
        return kept.seen[uuid] == nil ? .waiting : .ready
    }
}

/// Which Apple Account this Mac uses, as a number macOS keeps with its accounts. Only ever sent as a mark made with the mailbox key. nil: not known.
enum AppleAccount {
    static var mark: String? {
        let list = UserDefaults(suiteName: "MobileMeAccounts")?.array(forKey: "Accounts") as? [[String: Any]]
        return list?.first.flatMap { a in (a["AccountDSID"] as? String) ?? (a["AccountDSID"] as? NSNumber)?.stringValue }
    }
}
