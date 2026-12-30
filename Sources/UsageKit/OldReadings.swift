import Darwin
import Foundation
import HelperCore

enum OldReadings {
    private struct Bar: Decodable {
        let v: Int, provider: String, windowMinutes: Double, sampledAt: String, usedPercent: Double
        let resetsAt: Reset?
        struct Reset: Decodable {
            let value: String?
            init(from decoder: Decoder) throws {
                value = try? decoder.singleValueContainer().decode(String.self)
            }
        }
    }
    private struct History: Decodable {
        let version: Int, samples: [Sample]
        struct Sample: Decodable {
            let t: Double?, fh: Double?, sd: Double?
            let damaged: Int
            enum Key: CodingKey { case t, u, fh, sd }
            init(from decoder: Decoder) throws {
                let row = try? decoder.container(keyedBy: Key.self)
                let u = try? row?.nestedContainer(keyedBy: Key.self, forKey: .u)
                t = try? row?.decode(Double.self, forKey: .t)
                let fh = try? u?.decode(Double.self, forKey: .fh)
                let sd = try? u?.decode(Double.self, forKey: .sd)
                self.fh = fh
                self.sd = sd
                let badFH = u?.contains(.fh) == true && fh == nil
                let badSD = u?.contains(.sd) == true && sd == nil
                damaged = (badFH ? 1 : 0) + (badSD ? 1 : 0)
            }
        }
    }
    private struct Point: Sendable {
        let provider: String, window: String, at: Double, used: Double, resets: Double?, length: Double
    }
    private struct Batch: Sendable {
        let source: String
        var skipped = 0, missing = false
        var rows: [Point] = []
        mutating func add(_ provider: String, _ minutes: Double, _ at: Double, _ used: Double, _ reset: Double?, now: Date) {
            guard provider == "codex" || provider == "claude", minutes >= 1, minutes < 1e6,
                  used.isFinite, (0...100).contains(used), at >= 1_577_836_800, at <= now.timeIntervalSince1970 else {
                skipped += 1
                return
            }
            let length = minutes * 60
            let end = reset.flatMap { $0 > at && $0 <= at + length + 3600 ? $0 : nil }
            let window = CodexProbe.name(minutes: minutes, slot: "").0
            rows.append(.init(provider: provider, window: window, at: at, used: used, resets: end, length: length))
        }

        func save(_ db: isolated Database) throws -> OldReadingCount {
            var result = OldReadingCount(source: source, skipped: skipped, missing: missing)
            for r in rows {
                let inserted = try db.run("""
                    INSERT INTO limit_old(source,provider,window,at,used,resets,length) VALUES(?,?,?,?,?,?,?)
                    ON CONFLICT(source,provider,window,at) DO NOTHING RETURNING at
                    """, [.text(source), .text(r.provider), .text(r.window), .real(r.at), .real(r.used),
                          r.resets.map { .real($0) } ?? .null, .real(r.length)])
                guard !inserted.isEmpty else { result.duplicates += 1; continue }
                let time = Date(timeIntervalSince1970: r.at)
                result.new += 1
                result.from = min(result.from ?? time, time)
                result.to = max(result.to ?? time, time)
            }
            return result
        }
    }

    // Resolve every component below the supplied home in the same open. Check and read that descriptor only.
    private static func bytes(_ home: URL, _ path: String) -> Data? {
        let root = open(home.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard root >= 0 else { return nil }
        defer { close(root) }
        let fd = openat(root, "Library/Application Support/" + path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_size > 0, info.st_size <= 20_000_000,
              let data = try? file.read(upToCount: Int(info.st_size)), data.count == Int(info.st_size) else { return nil }
        return data
    }

    private static func bar(_ home: URL, _ now: Date) -> Batch {
        var batch = Batch(source: "codexbar")
        guard let data = bytes(home, "CodexBar/usage-history.jsonl") else { batch.missing = true; return batch }
        let decoder = JSONDecoder()
        let plain = Date.ISO8601FormatStyle(), fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        func seconds(_ s: String) -> Double? {
            ((try? plain.parse(s)) ?? (try? fractional.parse(s)))?.timeIntervalSince1970
        }
        var start = data.startIndex
        while start < data.endIndex {
            let end = data[start...].firstIndex(of: 10) ?? data.endIndex
            let line = data[start..<end]
            start = end < data.endIndex ? data.index(after: end) : end
            guard let r = try? decoder.decode(Bar.self, from: Data(line)), r.v == 1, let at = seconds(r.sampledAt) else {
                batch.skipped += 1
                continue
            }
            batch.add(r.provider, r.windowMinutes, at, r.usedPercent, r.resetsAt?.value.flatMap(seconds), now: now)
        }
        return batch
    }

    private static func claude(_ home: URL, _ now: Date) -> Batch {
        var batch = Batch(source: "claude_app")
        guard let data = bytes(home, "Claude/plan-usage-history.json"),
              let history = try? JSONDecoder().decode(History.self, from: data), history.version == 1 else {
            batch.missing = true
            return batch
        }
        for sample in history.samples {
            guard let t = sample.t, sample.fh != nil || sample.sd != nil else { batch.skipped += 1; continue }
            batch.skipped += sample.damaged
            if let used = sample.fh { batch.add("claude", 300, t / 1000, used, nil, now: now) }
            if let used = sample.sd { batch.add("claude", 10080, t / 1000, used, nil, now: now) }
        }
        return batch
    }

    static func save(home: URL, now: Date, db: Database) async throws -> [OldReadingCount] {
        let batches = [bar(home, now), claude(home, now)]
        return try await db.atomically { d in
            try d.run(LimitLog.oldSchema)
            return try batches.map { try $0.save(d) }
        }
    }
}
