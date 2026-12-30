import Foundation

/// Carries the sealed notes between the helper's folder and iCloud Drive. It runs in the app and not in the helper, because macOS asks once for each program that opens iCloud Drive,
/// and only the app can show why. It never has the key. While the mailbox is off it opens nothing in iCloud Drive and watches nothing.
public final class MailCarrier: @unchecked Sendable {
    public static let folderName = "Mac Agent Helper"
    private let place: MailPlace, drive: URL?, hasDrive: @Sendable () -> Bool, queue = DispatchQueue(label: "com.agenthelper.mailbox", qos: .utility)
    private let isEvicted: @Sendable (UInt32) -> Bool, download: @Sendable (URL) throws -> Void
    private var watches: [String: DispatchSourceFileSystemObject] = [:], timer: DispatchSourceTimer?, soon: DispatchWorkItem?, stopped = false
    private var errand: MailErrand?, seen: [String: Stamp] = [:], sent: Data?, wrote: Date?, last: MailCarried?
    private var quiet: Date?                 // after a failure. What a failed write leaves behind wakes the watch again, and that must not go round and round
    private struct Stamp: Equatable { var size: Int64, sec: Int, nsec: Int }

    /// The owner's real iCloud Drive, but never for a helper that was moved with AGENTHELPER_HOME: tests name a folder of their own.
    public static var realDrive: URL? {
        let e = ProcessInfo.processInfo.environment
        if e["AGENTHELPER_HOME"] != nil { return e["AGENTHELPER_DRIVE"].map { URL(fileURLWithPath: $0) } }
        return FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Mobile Documents/com~apple~CloudDocs")
    }
    public convenience init() { self.init(base: Paths.base, drive: Self.realDrive) }
    /// `hasDrive`: is iCloud signed in. macOS says so without opening anything.
    public convenience init(base: URL, drive: URL?, hasDrive: (@Sendable () -> Bool)? = nil) {
        self.init(base: base, drive: drive, hasDrive: hasDrive, isEvicted: { MailCarrier.isAway($0) },
                  download: { try FileManager.default.startDownloadingUbiquitousItem(at: $0) })
    }
    init(base: URL, drive: URL?, hasDrive: (@Sendable () -> Bool)?, isEvicted: @escaping @Sendable (UInt32) -> Bool,
         download: @escaping @Sendable (URL) throws -> Void) {
        place = MailPlace(base); self.drive = drive; self.isEvicted = isEvicted; self.download = download
        self.hasDrive = hasDrive ?? { ProcessInfo.processInfo.environment["AGENTHELPER_HOME"] != nil || FileManager.default.ubiquityIdentityToken != nil }
    }
    public func start() { look() }
    public func stop() { queue.sync { stopped = true; rest() } }
    /// Cheap enough to call whenever the app refreshes: one small local file, when nothing changed.
    public func look() { queue.async { [weak self] in self?.round() } }
    /// For tests: one round, and everything it does is done when this returns.
    public func carryNow() { queue.sync { round() } }

    private func round() {
        guard !stopped, let e = place.load(MailErrand.self, place.errand) else { return rest() }
        if e != errand { errand = e; seen = [:]; sent = nil }
        guard e.on || e.drop.contains(where: { last?.dropped.contains($0) != true }) else { return rest() }
        if e.on { watch(place.folder.appending(path: "out")); watch(place.folder); tick() } else { rest() }
        guard hasDrive(), let drive else { return say(.noDrive) }
        var st = stat(); guard stat(drive.path, &st) == 0 else { return say(errno == ENOENT ? .noDrive : errno == EPERM || errno == EACCES ? .notAllowed : .failed) }
        let box = drive.appending(path: Self.folderName)
        do {
            var dropped: [String] = [], trouble: MailCarried.State?, pending = false
            if let folder = try Self.item(box), folder.st_mode & S_IFMT != S_IFDIR { throw POSIXError(.EEXIST) }
            // A pending upload or removal must not hold up incoming notes.
            func change(_ u: URL, from old: stat?, to data: Data?) -> Bool {
                do { try replace(u, from: old, with: data); return true }
                catch {
                    if error is Pending { pending = true }
                    if Self.isRefusal(error) { trouble = .notAllowed } else if trouble == nil { trouble = .failed }
                    return false
                }
            }
            for n in e.drop where MailPlace.isName(n) {
                let u = box.appending(path: n)
                if let old = try Self.item(u), !change(u, from: old, to: nil) { continue }
                dropped.append(n)
            }
            guard e.on else { return say(trouble ?? .ok, dropped) }
            try FileManager.default.createDirectory(at: box, withIntermediateDirectories: true); watch(box)
            if let n = e.mine, MailPlace.isName(n), let d = try? Data(contentsOf: place.out(n)), d.count <= MailPlace.most {
                let u = box.appending(path: n), old = try Self.item(u)
                if (d != sent || old == nil), change(u, from: old, to: d) { sent = d; wrote = Date() }
            }
            var waits = false
            for n in e.others where MailPlace.isName(n) { if try !bring(n, from: box) { waits = true } }
            if waits { again(20) }
            quiet = trouble == nil ? nil : Date().addingTimeInterval(pending ? 20 : 60)
            say(trouble ?? .ok, dropped)
        } catch { quiet = Date().addingTimeInterval(60); say(Self.isRefusal(error) ? .notAllowed : .failed) }
    }
    /// Only ENOENT allows creation. A refusal to look cannot establish absence.
    private static func item(_ u: URL) throws -> stat? {
        var st = stat()
        if lstat(u.path, &st) == 0 { return st }
        if errno == ENOENT { return nil }
        throw POSIXError(.init(rawValue: errno) ?? .EIO)
    }
    private enum Pending: Error { case download }

    /// Check before coordination to avoid waiting on iCloud, and again inside it before touching any bytes.
    private func check(_ st: stat, against old: stat) throws {
        guard st.st_dev == old.st_dev, st.st_ino == old.st_ino, st.st_mode & S_IFMT == S_IFREG,
              st.st_nlink == 1, st.st_size <= MailPlace.most else { throw POSIXError(.EEXIST) }
        if isEvicted(st.st_flags) { throw Pending.download }
        guard st.st_size == old.st_size, st.st_size > 0, st.st_size.isMultiple(of: 1024),
              st.st_mtimespec.tv_sec == old.st_mtimespec.tv_sec, st.st_mtimespec.tv_nsec == old.st_mtimespec.tv_nsec
        else { throw POSIXError(.EEXIST) }
    }
    private func verify(_ u: URL, against old: stat) throws {
        guard let current = try Self.item(u) else { throw POSIXError(.ENOENT) }
        try check(current, against: old)
        let fd = open(u.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        var opened = stat()
        guard fstat(fd, &opened) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        try check(opened, against: old)
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let bytes = try file.read(upToCount: MailPlace.most + 1), bytes.count == old.st_size,
              bytes.starts(with: MailPlace.mark) else { throw POSIXError(.EEXIST) }
    }
    /// A nil payload removes a retired note. Never infer ownership from the name of a placeholder.
    private func replace(_ u: URL, from old: stat?, with data: Data?) throws {
        do {
            if let old { try check(old, against: old) }
            try changing(u, data == nil ? .forDeleting : .forReplacing) { v in
                guard v.lastPathComponent == u.lastPathComponent,
                      let folder = try Self.item(v.deletingLastPathComponent()), folder.st_mode & S_IFMT == S_IFDIR,
                      place.load(MailErrand.self, place.errand) == errand else { throw POSIXError(.EAGAIN) }
                if let old { try verify(v, against: old) }

                func stillOurs(_ old: stat) throws {
                    guard let current = try Self.item(v) else { throw POSIXError(.ENOENT) }
                    try check(current, against: old)
                }
                if let data {
                    // Stage before the final identity check. A new name must still be free at the rename.
                    let temp = v.deletingLastPathComponent().appending(path: "." + UUID().uuidString)
                    try data.write(to: temp, options: .withoutOverwriting)
                    do {
                        if let old { try stillOurs(old) }
                        let result = old == nil ? renamex_np(temp.path, v.path, UInt32(RENAME_EXCL)) : rename(temp.path, v.path)
                        guard result == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
                    } catch { unlink(temp.path); throw error }
                } else if let old {
                    try stillOurs(old)
                    guard unlink(v.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
                }
            }
        } catch Pending.download {
            again(20)
            try download(u)
            throw Pending.download
        }
    }
    /// False: macOS had moved it out to iCloud, and it has been asked for.
    private func bring(_ n: String, from box: URL) throws -> Bool {
        let u = box.appending(path: n); var st = stat()
        guard lstat(u.path, &st) == 0 else { if errno == ENOENT { return true }; throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        guard st.st_mode & S_IFMT == S_IFREG, st.st_size <= MailPlace.most else { return true }
        let now = Stamp(size: st.st_size, sec: st.st_mtimespec.tv_sec, nsec: st.st_mtimespec.tv_nsec); guard seen[n] != now else { return true }
        // Reading a file that is not here would wait for the network. It is asked for, and read when it has come.
        if isEvicted(st.st_flags) { try download(u); return false }
        var why: NSError?, got: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: u, options: .withoutChanges, error: &why) { v in got = Result { try Data(contentsOf: v) } }
        if let why { throw why }
        if let d = try got?.get(), d.count <= MailPlace.most { try WholeFile.save(d, to: place.in(n)); seen[n] = now }
        return true
    }
    /// SF_DATALESS: the name is here, the content is not.
    public static func isAway(_ flags: UInt32) -> Bool { flags & 0x4000_0000 != 0 }
    private func changing(_ u: URL, _ how: NSFileCoordinator.WritingOptions, _ f: (URL) throws -> Void) throws {
        var why: NSError?, result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: u, options: how, error: &why) { v in result = Result { try f(v) } }
        if let why { throw why }
        guard let result else { throw POSIXError(.EIO) }
        try result.get()
    }
    public static func isRefusal(_ e: Error) -> Bool {
        let n = e as NSError; if n.domain == NSPOSIXErrorDomain, [EPERM, EACCES].contains(Int32(n.code)) { return true }
        if n.domain == NSCocoaErrorDomain, [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains(n.code) { return true }
        return (n.userInfo[NSUnderlyingErrorKey] as? NSError).map { isRefusal($0) } ?? false
    }
    /// Written when something changed, and every five minutes, so that the helper knows the app is there.
    private func say(_ s: MailCarried.State, _ dropped: [String] = []) {
        let now = Date(), c = MailCarried(at: now, state: s, wrote: wrote ?? last?.wrote ?? place.load(MailCarried.self, place.carried)?.wrote, dropped: dropped)
        if let l = last, l.state == c.state, l.wrote == c.wrote, l.dropped == c.dropped, (0..<240).contains(now.timeIntervalSince(l.at)), FileManager.default.fileExists(atPath: place.carried.path) { return }
        do { try place.save(c, to: place.carried); last = c } catch { quiet = now.addingTimeInterval(60) }
    }

    // MARK: when to look
    private func watch(_ u: URL) {
        guard watches[u.path] == nil else { return }; let fd = open(u.path, O_EVTONLY | O_CLOEXEC); guard fd >= 0 else { return }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename], queue: queue)
        s.setEventHandler { [weak self, weak s] in guard let self, let s else { return }; if !s.data.isDisjoint(with: [.delete, .rename]) { s.cancel(); watches[u.path] = nil }; again(max(1, quiet?.timeIntervalSinceNow ?? 0)) }
        s.setCancelHandler { close(fd) }; watches[u.path] = s; s.resume()
    }
    private func tick() {
        guard timer == nil else { return }; let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 300, repeating: 300, leeway: .seconds(60)); t.setEventHandler { [weak self] in self?.round() }; timer = t; t.resume()
    }
    private func again(_ seconds: Double) {
        soon?.cancel(); let w = DispatchWorkItem { [weak self] in self?.round() }; soon = w; queue.asyncAfter(deadline: .now() + seconds, execute: w)
    }
    private func rest() { watches.values.forEach { $0.cancel() }; watches = [:]; timer?.cancel(); timer = nil; soon?.cancel(); soon = nil }
}
