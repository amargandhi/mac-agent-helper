import CoreServices
import Foundation
import HelperCore
import SQLite3

/// Asks about folders on threads of its own. A call to a drive that does not answer never comes back, and must not hold up what is on this Mac.
/// Each folder is asked one thing at a time, so a stuck one costs one thread however often it is tried. Whoever comes second waits for the answer before.
final class FolderWork: @unchecked Sendable {
    let exists: @Sendable (String) -> Bool
    /// `isLate`: it was given up on, so nobody waits behind it.
    private struct Turn { let n: Int; var isLate = false, behind: [Int: Reply<Void>] = [:] }
    private enum Step { case go(Int, Double), wait, no }
    private let queue = DispatchQueue(label: "com.agenthelper.folders", qos: .utility, attributes: .concurrent)
    private let lock = NSLock(); private var busy: [String: Turn] = [:], patience: [String: Double] = [:], last = 0, names: [String: ChatFolders] = [:], open: [String: [TranscriptFile]] = [:]
    init(exists: @escaping @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) { self.exists = exists }

    private final class Reply<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock(); private var c: CheckedContinuation<T?, Never>?, timer: DispatchSourceTimer?
        init(_ c: CheckedContinuation<T?, Never>) { self.c = c }
        /// False when somebody was quicker.
        @discardableResult func give(_ v: T?) -> Bool { lock.lock(); let k = c, t = timer; c = nil; timer = nil; lock.unlock(); t?.cancel(); k?.resume(returning: v); return k != nil }
        /// A timer that is over with the answer wakes nobody later.
        func after(_ seconds: Double, on q: DispatchQueue, _ late: @escaping @Sendable () -> Void) {
            let t = DispatchSource.makeTimerSource(queue: q); t.schedule(deadline: .now() + seconds, leeway: .milliseconds(Int(min(seconds * 50, 200)))); t.setEventHandler(handler: late)
            lock.lock(); let isOpen = c != nil; if isOpen { timer = t }; lock.unlock(); t.resume(); if !isOpen { t.cancel() }
        }
    }
    /// nil: no answer in time, or the last question is still without one after all the time it had. A late answer is thrown away. A folder that is only slow gets longer next time, unless somebody waits for the answer.
    func ask<T: Sendable>(_ folder: String, within seconds: Double, patient: Bool = true, _ job: @escaping @Sendable () -> T) async -> T? {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        while true {
            let step = lock.withLock { () -> Step in
                if let b = busy[folder] { return b.isLate || ProcessInfo.processInfo.systemUptime >= end ? .no : .wait }
                last += 1; busy[folder] = Turn(n: last); return .go(last, patient ? patience[folder] ?? seconds : seconds)
            }
            switch step {
            case .no: return nil
            case .wait: await waitBehind(folder, until: end)
            case .go(let n, let wait):
                return await withCheckedContinuation { c in
                    let r = Reply<T>(c)
                    r.after(wait, on: queue) { [self] in
                        guard r.give(nil) else { return }
                        lock.withLock { () -> [Reply<Void>] in
                            if patient { patience[folder] = min(wait * 2, 160) }; guard busy[folder]?.n == n else { return [] }
                            defer { busy[folder]?.behind = [:] }; busy[folder]?.isLate = true; return Array(busy[folder]!.behind.values)
                        }.forEach { $0.give(()) }
                    }
                    queue.async { [self] in let v = job(); lock.withLock { busy.removeValue(forKey: folder)?.behind.values }?.forEach { $0.give(()) }; r.give(v) }
                }
            }
        }
    }
    /// The names in the folders of a root stay here from one look to the next, the same memory as whoever looked holds. Only where most of them hold until next time.
    func ask(_ folder: String, within seconds: Double, _ job: @escaping @Sendable () -> ChatLook) async -> ChatLook? {
        let look: ChatLook? = await ask(folder, within: seconds, patient: true, job)
        if let look {
            let newest = look.root.isSilent ? Self.newest(look, ChatWatch.mostOpen - ChatWatch.leastTold) : nil
            lock.withLock { names[folder] = look.still * 2 >= look.folders.folders.count ? look.folders : nil; open[folder] = newest }
        }
        return look
    }
    /// The newest chats of every tool that keeps its chats open, as they were at the last look at their folders.
    var silent: [TranscriptFile] { lock.withLock { open.values.flatMap { $0 } } }
    private static func newest(_ l: ChatLook, _ n: Int) -> [TranscriptFile] {
        var best: [ChatSeen] = [], least = -Double.infinity
        func tidy() { best.sort { $0.modified > $1.modified }; if best.count >= n { best.removeLast(best.count - n); least = best.last?.modified ?? least } }
        for c in l.chats where c.modified > least { best.append(c); if best.count >= 4 * n { tidy() } }
        tidy(); return best.map(l.file)
    }
    /// A look at a root by somebody who comes less often: it opens only the folders that changed since the last one of anybody.
    func look(_ root: UsageRoot) async -> ChatLook? {
        let path = root.url.path, last = lock.withLock { names[path] } ?? .init()
        return await ask(path, within: 30, patient: true) { ChatWalk.look(root, last) }
    }
    private func waitBehind(_ folder: String, until end: Double) async {
        _ = await withCheckedContinuation { (c: CheckedContinuation<Void?, Never>) in
            let r = Reply<Void>(c)
            guard let n = lock.withLock({ () -> Int? in guard busy[folder]?.isLate == false else { return nil }; last += 1; busy[folder]!.behind[last] = r; return last }) else { r.give(()); return }
            r.after(max(0, end - ProcessInfo.processInfo.systemUptime), on: queue) { [self] in lock.withLock { _ = busy[folder]?.behind.removeValue(forKey: n) }; r.give(nil) }
        }
    }
    /// Whether it is there, and what else can be said at once. A question beside the one for the names in it, which can take seconds in a large folder: one that is being read is there.
    func askQuickly<T: Sendable>(_ folder: String, _ job: @escaping @Sendable () -> T) async -> T? { await ask("at once " + folder, within: 2, job) }
}

/// Says which chats were written to, within a moment. It only hears names: what to read is decided by the counter, and the count
/// every few minutes stays, for whatever is missed here and for drives that are not in this Mac.
///
/// Every write to a chat is heard once until its name is taken, so an agent that writes many lines wakes the helper once, not at each line.
final class ChatWatch: @unchecked Sendable {
    let roots: [UsageRoot], wakes: AsyncStream<Void>
    /// `path` and `named` end in a slash. `isSilent`: macOS says nothing of what is written in there, because the tool keeps its chats open.
    private struct Place { let path: String, named: String, isSilent: Bool, tellsAll: Bool, id: UsageFiles.ID }
    private let real: [Place], wake: AsyncStream<Void>.Continuation
    private let queue = DispatchQueue(label: "com.agenthelper.chats", qos: .utility)
    private var stream: FSEventStreamRef?, names: Set<String> = [], whole = false        // only used on `queue`
    /// Places in which a folder or a link came, went or changed, and whether macOS had told everything when it was last asked.
    private var stirs: Set<String> = [], isSure = false
    /// A chat that is kept open. `size` is how much of it was looked at, `isResting`: it was written to, and says no more until its name is taken.
    private final class Kept { let source: DispatchSourceFileSystemObject, fd: Int32, isSilent: Bool; var size: Int64, modified: Double, isResting = false
        init(_ s: DispatchSourceFileSystemObject, _ fd: Int32, _ size: Int64, _ modified: Double, _ isSilent: Bool) { source = s; self.fd = fd; self.size = size; self.modified = modified; self.isSilent = isSilent } }
    private var open: [String: Kept] = [:], resting: [String] = []
    /// `leastTold`: so many of the places stay for chats that macOS tells of too, so that the first question after a line has it.
    static let mostNames = 1024, mostOpen = 64, leastTold = 16
    /// macOS gathers what happens to files for so many seconds after it has told something. Whoever asks does not wait for it.
    static let gathers = 2.0

    /// Nil when there is no folder on this Mac to watch, or macOS refuses.
    static func start(_ roots: [UsageRoot], _ work: FolderWork, since: FSEventStreamEventId) async -> ChatWatch? {
        var real: [Place] = [], roots = roots
        // Cowork also writes personal files here. File events would wake us for every write.
        // Keep the full list for root comparisons, but leave Cowork to the regular count.
        for (i, r) in roots.enumerated() where !r.stuck && !r.cowork && !r.databases && !r.grokSessions && r.folder != UsageRoot.sampleFolder {
            let path = r.url.path
            // A drive elsewhere reports only what this Mac writes to it.
            let at = await work.askQuickly(path) { () -> (path: String, id: UsageFiles.ID)? in
                guard let p = realpath(path, nil) else { return nil }; defer { free(p) }
                var s = statfs(), d = stat(); return statfs(p, &s) == 0 && s.f_flags & UInt32(MNT_LOCAL) != 0 && stat(p, &d) == 0 ? (String(cString: p), .init(d)) : nil
            }
            // One that gave no answer is not heard. It is noted as that, so the next count that gets one starts the watch again.
            guard let at else { roots[i].stuck = true; continue }
            if let at { real.append(Place(path: at.path + "/", named: path + "/", isSilent: r.isSilent, tellsAll: r.folder.hasPrefix("claude:"), id: at.id)) }
        }
        guard !real.isEmpty else { return nil }; let w = ChatWatch(roots, real); return w.listen(since) ? w : nil
    }
    private init(_ r: [UsageRoot], _ real: [Place]) { roots = r; self.real = real; (wakes, wake) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1)) }

    private func listen(_ since: FSEventStreamEventId) -> Bool {
        var c = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: { p in p.map { UnsafeRawPointer(Unmanaged<ChatWatch>.fromOpaque($0).retain().toOpaque()) } }, release: { p in if let p { Unmanaged<ChatWatch>.fromOpaque(p).release() } }, copyDescription: nil)
        let heard: FSEventStreamCallback = { _, info, n, paths, flags, _ in
            let me = Unmanaged<ChatWatch>.fromOpaque(info!).takeUnretainedValue(), p = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
            for i in 0..<n { me.hear(p[i], Int(flags[i])) }; if me.whole || !me.names.isEmpty { me.wake.yield() }
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagNoDefer)
        guard let s = FSEventStreamCreate(nil, heard, &c, Array(Set(real.map { String($0.path.dropLast()) })) as CFArray, since, Self.gathers, flags) else { return false }
        FSEventStreamSetDispatchQueue(s, queue)
        guard FSEventStreamStart(s) else { FSEventStreamInvalidate(s); FSEventStreamRelease(s); return false }
        queue.sync { stream = s }; return true
    }
    private func hear(_ p: UnsafePointer<CChar>, _ f: Int) {
        // Some names were lost, or a folder was moved here with chats in it: only a look at everything finds those.
        if f & (kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagEventIdsWrapped | kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount) != 0 || f & kFSEventStreamEventFlagItemIsDir != 0 && f & kFSEventStreamEventFlagItemRenamed != 0 { whole = true; return }
        // Nobody needs to hurry for these, but what was kept of the last look at everything holds no longer.
        if f & (kFSEventStreamEventFlagItemIsDir | kFSEventStreamEventFlagItemIsSymlink) != 0 { let path = String(cString: p) + "/"; for r in real where path.hasPrefix(r.path) { stirs.insert(String(r.named.dropLast())) } }
        guard f & kFSEventStreamEventFlagItemIsFile != 0 else { return }
        // Tools write far more files than chats into these folders.
        let n = strlen(p); guard n > 6, strcmp(p + (n - 6), ".jsonl") == 0 || n > 10 && strcmp(p + (n - 10), ".jsonl.zst") == 0 else { return }
        let path = String(cString: p); guard let r = real.first(where: { path.hasPrefix($0.path) }) else { return }
        add(r.named + path.dropFirst(r.path.count))
    }
    private func add(_ name: String) { if names.count < Self.mostNames { names.insert(name) } else { whole = true } }

    /// What was written to since the last time. `whole`: look at everything.
    func take() -> (names: Set<String>, whole: Bool) {
        queue.sync {
            for p in resting { if let k = open[p], k.isResting { k.isResting = false; k.source.resume() } }
            defer { names = []; whole = false; resting = [] }; return (names, whole)
        }
    }
    /// The same for somebody who waits: also what macOS has not told yet, and chats that are kept open and have grown.
    func takeNow(_ work: FolderWork) async -> (names: Set<String>, whole: Bool) {
        // A call to the part of macOS that hears of files, so it gets a moment and a thread of its own.
        let s = queue.sync { stream.map { FSEventStreamRetain($0); return Stream(ref: $0) } }
        var isTold = false
        if let s { isTold = await work.ask("events of files", within: 0.1, patient: false) { FSEventStreamFlushSync(s.ref); FSEventStreamRelease(s.ref); return true } ?? false }
        queue.sync { isSure = isTold; for (p, k) in open { var s = stat(); if fstat(k.fd, &s) != 0 || s.st_size != k.size { add(p) } } }
        return take()
    }
    private struct Stream: @unchecked Sendable { let ref: FSEventStreamRef }
    /// Whether something was written to that nobody has taken yet. Asks macOS for nothing.
    var hasNews: Bool { queue.sync { whole || !names.isEmpty || open.values.contains { k in var s = stat(); return fstat(k.fd, &s) != 0 || s.st_size != k.size } } }
    func takeStirs() -> Set<String> { queue.sync { defer { stirs = [] }; return stirs } }
    /// Right after `takeNow`: the folders of which everything up to then has been told. nil: macOS gave no answer in time. Only those of Claude Code, which
    /// closes a chat after each line. Not two that lead to one place, since a name in there is told of one of them, and not one that is another folder by now: macOS still tells of the one before.
    var news: ChatNews? {
        queue.sync {
            guard isSure, stream != nil else { return nil }
            return ChatNews(told: Set(real.filter { r in var s = stat(); return r.tellsAll && stat(r.named, &s) == 0 && r.id == .init(s) && real.count { r.path.hasPrefix($0.path) || $0.path.hasPrefix(r.path) } == 1 }.map { String($0.named.dropLast()) }))
        }
    }

    /// macOS reports a file when it is closed. Codex keeps its chat open for hours, so the newest chats are also watched one by one, and those of Codex have
    /// their places before all others: hundreds of other chats in one moment do not push out the one that nobody else tells of.
    /// Given as they were when they were looked at: one that has grown since is taken for written to. One that has not is no news, or
    /// more chats than are kept open would push each other out for ever.
    func follow(_ files: [TranscriptFile]) {
        guard !files.isEmpty else { return }
        queue.async { [self] in
            guard stream != nil else { return }; var isNews = false
            var some: [(file: TranscriptFile, isSilent: Bool)] = []; for f in files { if let r = place(of: f.url.path) { some.append((f, r.isSilent)) } }
            some.sort { $0.file.modified > $1.file.modified }
            for (f, isSilent) in some.filter({ $0.isSilent }).prefix(Self.mostOpen) + some.filter({ !$0.isSilent }).prefix(Self.mostOpen) {
                let p = f.url.path
                if let k = open[p] { if f.modified >= k.modified { k.size = f.size; k.modified = f.modified }; continue }
                if open.count >= Self.mostOpen { guard let old = leaves(for: f.modified, isSilent) else { continue }; drop(old) }
                let fd = Darwin.open(p, O_EVTONLY | O_NOFOLLOW | O_CLOEXEC); guard fd >= 0 else { continue }; ReadWork.add(1, to: ReadWork.opened)
                let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .rename, .delete, .revoke], queue: queue), k = Kept(s, fd, f.size, f.modified, isSilent)
                s.setEventHandler { [weak self, weak k] in guard let self, let k, open[p] === k else { return }
                    add(p); if !k.source.data.isDisjoint(with: [.rename, .delete, .revoke]) { drop(p) } else if !k.isResting { k.isResting = true; k.source.suspend(); resting.append(p) }      // another file may have its name now: it is looked at, and followed again
                    wake.yield() }
                s.setCancelHandler { close(fd) }; open[p] = k; s.activate()
                var now = stat(); if fstat(fd, &now) != 0 || now.st_size != f.size { add(p); isNews = true }                    // it may have grown while it was not followed
            }
            if isNews { wake.yield() }
        }
    }
    private func place(of p: String) -> Place? { real.first { p.hasPrefix($0.named) } }
    var hasSilent: Bool { real.contains { $0.isSilent } }
    /// Whether macOS says nothing while this chat grows.
    func isSilent(_ path: String) -> Bool { place(of: path)?.isSilent == true }
    /// Which chat gives its place to one with this date, when all are taken. nil: none does.
    private func leaves(for modified: Double, _ isSilent: Bool) -> String? {
        let told = open.lazy.filter { !$0.value.isSilent }, n = told.count
        if isSilent, n > Self.leastTold { return told.min { $0.value.modified < $1.value.modified }?.key }
        let same = open.lazy.filter { $0.value.isSilent == (isSilent || n < Self.leastTold) }
        guard let old = same.min(by: { $0.value.modified < $1.value.modified }) else { return nil }
        return isSilent == old.value.isSilent && old.value.modified >= modified ? nil : old.key
    }
    /// One that rests must go on before it can end.
    private func drop(_ p: String) { guard let k = open.removeValue(forKey: p) else { return }; if k.isResting { k.isResting = false; k.source.resume() }; k.source.cancel() }
    /// The chats that are kept open, as they were when they were looked at.
    var followed: [TranscriptFile] { queue.sync { open.map { TranscriptFile(url: URL(filePath: $0.key, directoryHint: .notDirectory), size: $0.value.size, modified: $0.value.modified) } } }

    /// Ends `wakes`. The folders have changed, or the helper is stopping.
    func finish() { wake.finish() }
    /// Returns the last thing it heard of, so the next one can go on from there.
    func stop() -> FSEventStreamEventId {
        queue.sync {
            wake.finish(); for p in Array(open.keys) { drop(p) }; resting = []
            guard let s = stream else { return FSEventsGetCurrentEventId() }; stream = nil
            let last = FSEventStreamGetLatestEventId(s); FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s); return last
        }
    }
}

extension UsageRoot {
    /// Codex keeps its chats open, and macOS says nothing of what is written to a file before it is closed.
    var isSilent: Bool { folder.hasPrefix("codex:") }
}

extension HistoryEngine: ChatWatching {
    /// Counts each new line as it is written, and reads it for finding: the first after a quiet minute at once, those that follow within about a minute. Ends when the task is cancelled.
    public func watchChats() async {
        defer { soon?.cancel(); soon = nil; countingAgain?.cancel(); countingAgain = nil }; var since = FSEventsGetCurrentEventId(), before: [TranscriptFile] = []; let counter = await usageCounter()
        while !Task.isCancelled {
            let roots = await countedRoots()
            guard let w = await ChatWatch.start(roots, folders, since: since) else { try? await Task.sleep(for: .seconds(60)); continue }
            watch = w; w.follow(await before + counter.newest); let again = lookAgain(w.roots); var waited = 0.0
            for await _ in w.wakes {
                await readNames(w, waited: waited)
                // An agent at work writes many lines a second. The first is read at once, those that follow together after three seconds. While no screen has shown them
                // for two minutes they wait up to a minute, and are read before the next answer: each time the same pages of the database are written once more.
                let s = ProcessInfo.processInfo.systemUptime - lookedAt < 120 ? 3 : max(3, unseenGap), t = Task { try? await Task.sleep(for: .seconds(s), tolerance: .milliseconds(500)); return () }
                gap = t; await withTaskCancellationHandler { await t.value } onCancel: { t.cancel() }; waited = t.isCancelled ? 0 : s; gap = nil; if Task.isCancelled { break }
            }
            // The next one goes on where this one stopped, with the same chats. What this one heard and nobody took yet is read now.
            again?.cancel(); before = w.followed; since = w.stop(); if !Task.isCancelled { await readNames(w) }; watch = nil
        }
    }
    /// The watch has begun without a folder that did not answer. On a crowded Mac that can be a folder of its own drive, so it is asked again, each time after twice as long.
    private func lookAgain(_ roots: [UsageRoot]) -> Task<Void, Never>? {
        guard roots.contains(where: \.stuck) else { return nil }
        return Task { [weak self] in
            var pause = 5.0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(pause), tolerance: .seconds(pause / 5)); guard !Task.isCancelled, let self else { return }
                if await countedRoots() != roots { await watch?.finish(); return }; pause = min(300, pause * 2)
            }
        }
    }
    /// One after the other: whoever asks also waits for what somebody else has just begun to read.
    func readNames(_ w: ChatWatch, now: Bool = false, waited: Double = 0) async {
        let before = reading, t = Task { await before?.value; await readTaken(w, now: now, waited: waited) }; reading = t; await t.value
    }
    private func readTaken(_ w: ChatWatch, now: Bool, waited: Double) async {
        let (names, whole) = now ? await w.takeNow(folders) : w.take(); readAt = ProcessInfo.processInfo.systemUptime
        let c = await usageCounter(); if whole { await c.unsettle(nil); Task.detached { [self] in await countUsage(deadline: 240) } }
        var gate = UsageFiles.Gate(), files: [(file: TranscriptFile, folder: String)] = [], lost = Array(w.takeStirs())
        for n in names { if let f = UsageFiles.one(n, w.roots, &gate) { files.append(f) } else if !UsageRoot.isAudit((n as NSString).lastPathComponent) { lost.append(n) } }
        if !lost.isEmpty { await c.unsettle(lost) }
        let waits = context.db.saving.failures.contains(.recentUsage)
        guard !files.isEmpty || waits else { return }
        do { try await c.changed(files); if waits { try await c.saveAgain() } } catch { FileHandle.standardError.write(Data("New chat lines could not be counted: \(error)\n".utf8)); countAgain() }
        guard !files.isEmpty else { return }; for f in files { unread[f.file.url.path] = f.file }
        w.follow(files.map(\.file)); readSoon(waited: waited)
    }
    /// The database was held, or the drive was full. The counter has kept the lines, but nobody would ask for them before an agent writes again:
    /// it is asked every ten seconds until they are saved, and once a minute after the first minute. While a whole count runs it only takes note of the question.
    func countAgain() {
        guard countingAgain == nil else { return }
        countingAgain = Task {
            var n = 0
            repeat { n += 1; try? await Task.sleep(for: .seconds(n <= 6 ? countRest : 6 * countRest), tolerance: .seconds(countRest / 10)); if Task.isCancelled { return } }
            while await isUncounted()
            if !Task.isCancelled { countingAgain = nil }
        }
    }
    private func isUncounted() async -> Bool { let c = await usageCounter(); do { try await c.changed([]) } catch { return true }; return await c.cannotSave }
    public func readWaiting(isOnShow: Bool) async {
        let now = ProcessInfo.processInfo.systemUptime; if isOnShow { if now - lookedAt >= 120 { gap?.cancel() }; lookedAt = now }
        guard let w = watch else { return }; if context.db.saving.failures.contains(.recentUsage) { await saveForAnswer(w, now); return }
        if now - readAt < 3 { await reading?.value; return }
        await Task { await readNames(w, now: true) }.value        // whoever asks may stop waiting: what was begun is still finished
    }
    /// New lines could not be saved. The first who asks when that is over must have them, so each question is a try, and still they are few while it lasts: one for all who
    /// ask together, a fifth to half a second after the last one ended, and none while somebody holds the database.
    private func saveForAnswer(_ w: ChatWatch, _ came: Double) async {
        while let t = savingForAnswer { await t.value; if triedAt >= came { return } }
        let t = Task {
            let last = await usageCounter().failedTry, left = last.at + min(0.5, max(0.2, 20 * last.took)) - ProcessInfo.processInfo.systemUptime
            if left > 0 { try? await Task.sleep(for: .seconds(left)) }
            triedAt = ProcessInfo.processInfo.systemUptime; if await !isHeld() { await readNames(w, now: true) }; savingForAnswer = nil
        }
        savingForAnswer = t; await t.value
    }
    /// Whether somebody else holds the database now. Asked over a connection of its own that waits a moment, as our own saving takes one: the main one would wait
    /// five seconds, and all who want to read from it behind it. Nothing is written.
    func isHeld() async -> Bool {
        guard let d = try? await context.db.reader() else { return false }
        do { try await d.run("PRAGMA busy_timeout=300"); try await d.run("PRAGMA query_only=0"); try await d.transaction { _ in }; return false }
        catch { return (error as? Database.SQLError).map { $0.code & 0xff == SQLITE_BUSY } ?? false }
    }
}
