import Foundation
import HelperCore

extension LiveLook { static let all: LiveLook = [.sensors, .programs] }
extension Request { mutating func ask(_ l: LiveLook) { for w in ["sensors", "programs", "fresh"] { args[w] = l.contains(.sensors) && l.words.contains(w) ? true : nil } } }

extension Command {
    /// For another Mac's helper: one line for each new reading, until that Mac says stop, hangs up or says nothing for half a minute.
    func followRaw(input: Int32 = STDIN_FILENO, output: FileHandle = .standardOutput, quiet: Double = 30, pause: Double = 1, now: () -> (wall: Double, steady: Double) = LiveWindow.clocks,
                   send: @escaping (Request) throws -> (answer: Answer, data: LiveWindow?) = { let r = try Transport().send($0, as: LiveWindow.self, timeout: 8); return (r.answer, r.data) }) -> Int32 {
        var q = request, misses = 0, seen: String?, isFirst = true
        // What the helper that runs here is too old for: Watch, or also the sensors.
        enum Knows { case all, sensors, readings }
        var knows = Knows.all
        let viewer = "line-" + UUID().uuidString.prefix(12).lowercased(), ear = Ear(input, quiet: quiet), base = request
        // Who watches has a name, so the helper can be told at once that it stops. The question under way can wait for seconds, so this goes over a connection of its own.
        ear.onEnd { var q = base; q.id = Request.newID(); q.args = ["stop": true, "viewer": .string(viewer)]; _ = try? send(q) }
        defer { ear.finish() }
        // Keep a disconnected viewer local to this SSH stream.
        _ = fcntl(output.fileDescriptor, F_SETNOSIGPIPE, 1)
        func say(_ d: Data) -> Bool { (try? output.write(contentsOf: d + [10])) != nil }
        while true {
            q.id = Request.newID(); let look = isFirst ? [] : ear.look; isFirst = false
            q.ask(knows == .readings ? [] : look)
            let watches = knows == .all && look.contains(.watch); if watches { ear.isNamed = true }
            q.args["viewer"] = watches ? .string(viewer) : nil; q.args["watch"] = watches ? true : nil; q.args["mark"] = watches ? seen.map(JSONValue.string) : nil
            do {
                let r = try send(q); if let e = r.answer.error { throw e }
                guard var w = r.data else { throw Failure(.failed, "No live readings came back.") }
                misses = 0; if let c = w.cursor { q.args["after"] = .number(c) }; if w.stats != nil { ear.gotAll() }; seen = watches ? w.watch?.mark ?? seen : nil
                // From here on the helper answers when there is something new.
                q.args["wait"] = true; let t = now(); w.sentAt = t.wall; w.sentUp = t.steady
                guard let d = try? Wire.encoder().encode(w), say(d), ear.isWanted(w.points.isEmpty ? 0.2 : 0) else { return 0 }
            } catch {
                if ear.isOver { return 0 }
                // This command is newer than the helper that runs: it gives what that one knows.
                if (error as? Failure)?.code == .usage { if watches { knows = .sensors; ear.isNamed = false; continue }; if q.args["sensors"] != nil { knows = .readings; continue } }
                // The helper may only be starting again, after an update.
                misses += 1; let f = error as? Failure ?? Failure(.failed, "No live readings came back.", retry: "safe")
                guard misses < 4, f.code != .usage else { _ = (try? Answer.failed(q.id, f).written()).map(say); return f.code.exit }
                guard ear.isWanted(pause) else { return 0 }
            }
        }
    }

    func followLive(_ seconds: Int, send: (Request, TimeInterval) throws -> Answer = { try Transport().send($0, timeout: $1) }, write: (Data, Bool) throws -> Void = { try ($1 ? FileHandle.standardError : .standardOutput).write(contentsOf: $0) }) -> Int32 {
        let end = ContinuousClock.now + .seconds(seconds)
        var q = self, last: LiveWindow?, isLost = false
        while ContinuousClock.now < end {
            let began = ContinuousClock.now, timeout = min(6, began.duration(to: end) / .seconds(1))
            guard timeout > 0.05 else { break }
            var a = q.run(send: { r, _ in try send(r, timeout) })
            var part = a.data.flatMap { try? Wire.decode(LiveWindow.self, from: $0) }
            if a.error != nil, last != nil, ContinuousClock.now >= end { break }          // the time ran out while waiting for the next one
            // The Mac that was followed is gone, and what was asked for now fits another one. Its figures are not a continuation.
            if let now = part, let last, now.mac != last.mac { a = .failed(q.request.id, Failure(.notFound, "That Mac is no longer set up.", fix: "MacAgentHelper show macs")); part = nil }
            var words: String?
            if let part, a.error == nil {
                var full = last ?? LiveWindow(mac: part.mac)
                // Nothing new yet, and nothing changed: nothing to say.
                let isNews = last == nil || !part.points.isEmpty || part.stale != isLost
                full.merge(part); if q.request.args["sensors"] != nil { q.request.ask(full.lacks(.all) ? [.sensors, .programs, .fresh] : .all) }
                if isNews { words = Self.liveWords(full, first: last == nil) }
                last = full; q.request.args["after"] = full.cursor.map(JSONValue.number); q.request.args["wait"] = true
                if q.request.args["on"] != nil { q.request.args["on"] = .string(part.mac) }
                isLost = part.stale
            } else {
                words = a.human + (last.map { "\n" + Self.liveWords($0, first: false, lost: true) } ?? ""); isLost = true
            }
            if let words {
                do {
                    var data = json ? try a.written() : Data(words.utf8)
                    data.append(10); try write(data, !json && a.error != nil)
                } catch { return ErrorCode.failed.exit }
            }
            let retry = part?.retryAfter ?? a.error?.retryAfter
            if let error = a.error, (last == nil && retry == nil) || error.retry != "safe" { return error.code.exit }
            guard part != nil || a.error != nil else { return ErrorCode.failed.exit }
            // The helper answers when there is something new, so there is no pause of its own here but after a fault.
            let next = max(began + .milliseconds(500), a.error == nil ? .now : .now + .seconds(max(1, min(64, retry ?? 4))))
            if next >= end { if let error = a.error { return error.code.exit }; break }
            Thread.sleep(forTimeInterval: max(0, ContinuousClock.now.duration(to: next) / .seconds(1)))
            q.request.id = Request.newID()
        }
        return isLost ? ErrorCode.stale.exit : 0
    }

    /// One reading with the sensors. Another Mac may first have to be told that somebody wants them, so the first answers can come without.
    func lookOnce(within seconds: Double = 12, send: (Request, TimeInterval) throws -> Answer = { try Transport().send($0, timeout: $1) }, write: (Data, Bool) throws -> Void = { try ($1 ? FileHandle.standardError : .standardOutput).write(contentsOf: $0) }) -> Int32 {
        let end = ContinuousClock.now + .seconds(seconds); var q = self, full: LiveWindow?
        func say(_ a: Answer, _ words: String) -> Int32 {
            var d = json ? (try? a.written()) ?? Data() : Data(words.utf8); d.append(10); try? write(d, !json && a.error != nil); return a.error?.code.exit ?? 0
        }
        while true {
            let left = ContinuousClock.now.duration(to: end) / .seconds(1), a = q.run(send: { r, _ in try send(r, max(1, min(9, left))) })
            guard a.error == nil, let w = a.data.flatMap({ try? Wire.decode(LiveWindow.self, from: $0) }) else { return say(a, a.human) }
            full = full ?? LiveWindow(mac: w.mac); full?.merge(w)
            if let s = full?.stats, !w.stale && full?.lacks(.all) == false || left < 1 {
                var one = LiveWindow(mac: w.mac); if let p = full?.points.last { one.add(p, detail: full?.detail) }; one.every = w.every; one.stale = w.stale; one.stats = s
                var b = a; b.data = Wire.value(one); let code = say(b, Self.liveWords(one, first: false)); return w.stale ? ErrorCode.stale.exit : code
            }
            guard left > 0, w.noSensors != true else {
                return say(.failed(a.req, Failure(.failed, "That Mac sent no sensors.", fix: "Check that it has the latest version: MacAgentHelper show macs", retry: "safe")), "No sensors came back. Check that Mac has the latest version.")
            }
            q.request.args["after"] = full?.cursor.map(JSONValue.number); q.request.args["wait"] = full?.cursor == nil ? nil : true; q.request.id = Request.newID(); q.request.ask([.sensors, .programs, .fresh])
            if w.points.isEmpty { Thread.sleep(forTimeInterval: 0.25) }
        }
    }
    static func sensorWords(_ s: LiveStats) -> [String] {
        func pct(_ n: Int?) -> String { n.map { "\($0)%" } ?? "?" }
        func rate(_ n: Int?) -> String { n.map { Text.bytes(Int64($0)) + "/s" } ?? "?" }
        func size(_ n: Int64?) -> String { n.map { Text.memory($0) } ?? "?" }
        var out: [String] = []
        out.append("Cores: performance \(pct(s.performance)), efficiency \(pct(s.efficiency))" + (s.cores.map { ", each " + $0.map(String.init).joined(separator: " ") } ?? ""))
        out.append("Memory: \(size(s.memoryBytes)) of \(size(s.memoryTotal)), pressure \(s.pressure ?? "?"), swap \(size(s.swapBytes))")
        let parts: [(String, LiveStats.Temperature.Part)] = [("processor", .cpu), ("graphics", .gpu), ("SSD", .ssd), ("battery", .battery)]
        out.append("Temperature: " + parts.filter { $0.1 != .battery || s.celsius(.battery) != nil || s.isUnread(.battery) }.map { n, p in "\(n) \(s.celsius(p).map { "\(Int($0.rounded())) °C" } ?? "?")" }.joined(separator: ", ") + ", heat \(s.heat ?? "?")")
        out.append("Fans: " + (s.fans.map { $0.isEmpty ? "none in this Mac" : $0.map { f in "\(f.rpm)" + (f.most.map { " of \($0)" } ?? "") + " rpm" }.joined(separator: ", ") } ?? "?") + "  Power: " + (s.watts.map { String(format: "%.1f W", $0) } ?? "?"))
        out.append("Drives: read \(rate(s.diskRead)), written \(rate(s.diskWrite))")
        if let all = s.programs {
            let names = all.prefix(LiveStats.mostPrograms).map { p in Text.safe(p.name, max: 32) + (p.mostly.map { " (\(Text.safe($0, max: 32)))" } ?? "") + " \(p.cpu)%" }
            out.append("Busiest, of one core: " + (names.isEmpty ? "nothing" : names.joined(separator: ", ")) + (s.others.map { "; macOS and other users \($0)%" } ?? ""))
        } else { out.append("Busiest: ?") }
        return out
    }

    static func liveWords(_ w: LiveWindow, first: Bool, lost: Bool = false) -> String {
        guard let p = w.points.last else {
            guard let at = w.lastKnownAt else { return "No reading yet." }
            return "Last reading, \(Int(max(0, Date().timeIntervalSince1970 - at)))s ago. No readings in the last ten minutes."
        }
        func pct(_ n: Int?) -> String { n.map { "\($0)%" } ?? "?" }
        func rate(_ n: Int?) -> String {
            guard let n else { return "?" }
            return n >= 1_000_000 ? String(format: "%.1f MB/s", Double(n) / 1e6) : n >= 1000 ? "\(n / 1000) kB/s" : "\(n) B/s"
        }
        var lines: [String] = []
        if first, let start = w.points.first, let gaps = w.spacing, let lo = gaps.first, let hi = gaps.last {
            let peaks = w.points.compactMap(\.cpu).max()
            lines.append("\(w.points.count) readings over \(Int(p.at - start.at))s, \(lo)–\(hi)s apart. Peak CPU \(pct(peaks)).")
        }
        let age = Int(max(0, Date().timeIntervalSince1970 - p.at))
        var now = (lost || w.stale ? "Last reading, \(age)s ago" : "Every \(w.every)s") + "  CPU \(pct(p.cpu))  memory \(pct(p.memory))  graphics \(pct(p.gpu))"
        if p.down != nil || p.up != nil { now += "  ↓\(rate(p.down)) ↑\(rate(p.up))" }
        now += "  working \(p.working.map { String($0) } ?? "?")"
        for work in (w.detail?.work ?? []).prefix(8) {
            let name = [work.tool, work.program].compactMap { $0 }.joined(separator: " · ")
            now += " “" + Text.safe(name, max: 68).replacingOccurrences(of: "”", with: "'") + "”"
        }
        if let drives = w.detail?.drives, !drives.isEmpty { now += "  " + drives.map { Text.bytes($0.free) }.joined(separator: ", ") + " free" }
        lines.append(now)
        if let s = w.stats { lines += sensorWords(s) }
        return lines.joined(separator: "\n")
    }
}

/// Listens to the other end while a question is under way: what somebody there looks at, that it is still there, and when it stops.
private final class Ear: @unchecked Sendable {
    private let fd: Int32, quiet: Double, lock = NSCondition()
    private var heard = ContinuousClock.now, saidAt = ContinuousClock.now, said: LiveLook = [], typed = Data(), over = false, done = false, named = false, end: (() -> Void)?
    init(_ fd: Int32, quiet: Double) {
        self.fd = fd; self.quiet = quiet
        let t = Thread { [self] in listen() }; t.name = "ear"; t.qualityOfService = .utility; t.stackSize = 512 << 10; t.start()
    }
    /// What is looked at now. The last word counts, for a while.
    var look: LiveLook { lock.lock(); defer { lock.unlock() }; hear(); return saidAt + .seconds(LiveWord.lasts) < .now ? [] : said }
    var isOver: Bool { lock.lock(); defer { lock.unlock() }; hear(); return over }
    /// Every part of the sensors has come once.
    func gotAll() { lock.lock(); said.remove(.fresh); lock.unlock() }
    /// Whether the helper knows this line by a name, and so has something to end.
    var isNamed: Bool { get { lock.lock(); defer { lock.unlock() }; return named } set { lock.lock(); named = newValue; lock.unlock() } }
    /// Called once when the other end stops or has gone, from the thread that listens, or at the latest from `finish`.
    func onEnd(_ f: @escaping () -> Void) { lock.lock(); end = f; lock.unlock() }
    private func tell() { lock.lock(); let f = named ? end : nil; if f != nil { end = nil }; lock.unlock(); f?() }
    func finish() { lock.lock(); done = true; lock.unlock(); tell() }
    /// Waits that long. false: the other end has gone, or said nothing for too long.
    func isWanted(_ seconds: Double) -> Bool {
        let until = Date(timeIntervalSinceNow: seconds); lock.lock(); defer { lock.unlock() }; hear()
        while !over, Date() < until, lock.wait(until: until) {}
        return !over && heard + .seconds(quiet) >= .now
    }
    private func listen() {
        while true {
            // It wakes only when something is said. The beat of the other end comes every ten seconds.
            var f = pollfd(fd: fd, events: Int16(POLLIN), revents: 0); _ = poll(&f, 1, 20_000)
            lock.lock(); if done { lock.unlock(); return }
            hear(); let stops = over; lock.broadcast(); lock.unlock()
            if stops { tell(); return }
        }
    }
    /// Takes what has come, without waiting for more. Only while the lock is held.
    private func hear() {
        var b = [UInt8](repeating: 0, count: 512)
        while !over {
            var f = pollfd(fd: fd, events: Int16(POLLIN), revents: 0); guard poll(&f, 1, 0) > 0 else { return }
            let n = Darwin.read(fd, &b, b.count); if n < 0, errno == EINTR { continue }
            if n > 0 { heard = .now; take(b[..<n]) } else { over = true }
        }
    }
    private func take(_ b: ArraySlice<UInt8>) {
        typed.append(contentsOf: b)
        while let e = typed.firstIndex(of: 10) {
            let line = String(decoding: typed[..<e], as: UTF8.self); if line == LiveWord.stop { over = true } else if let l = LiveWord.look(line) { said = l; saidAt = .now }
            typed = Data(typed[(e + 1)...])
        }
        if typed.count > 64 { typed = Data() }
    }
}
