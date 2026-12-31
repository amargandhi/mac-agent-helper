import Foundation
import HelperCore

func usage(_ message: String, _ fix: String = "Run MacAgentHelper --help.") -> Failure {
    Failure(.usage, message, fix: fix)
}

/// An error that is none of ours. A request that could not be read was typed wrong. Anything else, such as a full disk, failed: in the system's own words.
func unexpected(_ error: Error) -> Failure {
    if error is DecodingError { return usage("Invalid request.") }
    return Failure(.failed, Text.safe(error.localizedDescription, max: 200))
}

/// A request typed by hand may leave out who asks and what is asked for: the helper works out the first.
func whole(_ sent: Data) -> Data {
    guard case .object(var o)? = try? Wire.decoder().decode(JSONValue.self, from: sent) else { return sent }
    if o["args"] == nil { o["args"] = .object([:]) }
    let blank: [String: JSONValue] = ["agent": "unknown", "pid": 0, "proof": "claimed", "isApp": false]
    if o["caller"] == nil { o["caller"] = .object(blank) } else if case .object(let c)? = o["caller"] { o["caller"] = .object(blank.merging(c) { $1 }) }
    return (try? Wire.encoder().encode(JSONValue.object(o))) ?? sent
}

/// The page of the command that was typed says more than the first page.
func pointed(_ f: Failure, _ verb: String?) -> Failure {
    guard f.fix == "Run MacAgentHelper --help.", let verb, Command.verbs.contains(verb), !["raw", "now"].contains(verb) else { return f }
    var f = f; f.fix = "Run MacAgentHelper \(verb) --help."; return f
}

func positive(_ s: String, max: Int = Int(Int32.max)) throws -> Int {
    guard s.utf8.allSatisfy({ (48...57).contains($0) }),
          let n = Int(s), n > 0, n <= max else {
        throw usage("Expected a positive whole number up to \(max).")
    }
    return n
}

func seconds(_ s: String) throws -> Int {
    let error = usage("Invalid duration.", "Use 90s, 30m, 2h or 1h30m.")
    var total = 0, previous = Int.max, digits = ""
    let units: [Character: Int] = ["d": 86400, "h": 3600, "m": 60, "s": 1]
    for c in s {
        if c.isASCII && c.isNumber { digits.append(c); continue }
        guard let unit = units[c], unit < previous, let n = Int(digits),
              n <= (Int(Int32.max) - total) / unit else { throw error }
        total += n * unit
        previous = unit
        digits = ""
    }
    guard total > 0, digits.isEmpty else { throw error }
    return total
}

func gigabytes(_ s: String) throws -> Double {
    let value = s.lowercased()
    let digits = value.hasSuffix("gb") ? String(value.dropLast(2)) : value
    guard digits.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 }),
          let n = Double(digits), n.isFinite, n >= 0, n < Double(Int64.max) / 1e9 else {
        throw usage("Invalid size.", "Use a size in GB, such as 8GB.")
    }
    return n
}

/// Exactly the size that was typed. A number that cannot hold it is sent as text.
func diskSize(_ s: String) throws -> JSONValue {
    let n = try gigabytes(s), v = s.lowercased(), digits = v.hasSuffix("gb") ? String(v.dropLast(2)) : v
    guard let bytes = Text.gigabytes(digits) else { throw usage("Invalid size.", "Use a size in GB, such as 8GB.") }
    return n == n.rounded() || Text.gigabytes("\(n)") == bytes ? .number(n) : .string(digits)
}

/// A clock time means the last time it was that hour, or with `next` the coming one.
func isoTime(_ s: String, now: Date, calendar: Calendar = .current, next: Bool = false) throws -> String {
    let iso = ISO8601DateFormatter()
    let parts = s.split(separator: ":")
    if s.count == 5, parts.count == 2, parts.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isNumber) }),
       let hour = Int(parts[0]), hour < 24, let minute = Int(parts[1]), minute < 60,
       let date = calendar.nextDate(after: Date(timeIntervalSince1970: floor(now.timeIntervalSince1970) + 1),
                                    matching: DateComponents(hour: hour, minute: minute, second: 0),
                                    matchingPolicy: .strict, repeatedTimePolicy: .last, direction: next ? .forward : .backward) {
        return iso.string(from: date)
    }
    if let date = iso.date(from: s) { return iso.string(from: date) }
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions.insert(.withFractionalSeconds)
    if let date = fractional.date(from: s) { return iso.string(from: date) }
    throw usage("Invalid time.", "Use 03:00 local time or an ISO date with time and zone.")
}

/// A Mac's id or its name, which may have spaces. Not an option that was typed in its place.
func safeMac(_ s: String) -> Bool { !s.isEmpty && !s.hasPrefix("-") && s == Text.safe(s, max: 120) }

func safeID(_ s: String) -> Bool {
    Request.isID(s)
}

func badRequestID() -> Failure { usage("Invalid request ID. Nothing was sent.", "Use 1 to 128 letters, digits, dots, dashes and underscores.") }

/// The helper reads one number and one unit, so 1h30m goes as seconds.
func spanArgument(_ s: String) throws -> String { let n = try seconds(s); return Double(s.dropLast()) == nil ? "\(n)s" : s }

/// Stops at the first byte too many, so an endless writer cannot hold the command up.
func readInput(_ limit: Int, from fd: Int32 = STDIN_FILENO) throws -> Data {
    var data = Data(), part = [UInt8](repeating: 0, count: 65536)
    while true {
        let n = Darwin.read(fd, &part, min(part.count, limit + 1 - data.count))
        if n == 0 { return data }
        if n < 0 { if errno == EINTR { continue }; throw usage("Standard input could not be read. Nothing was sent.") }
        data.append(contentsOf: part[0..<n])
        guard data.count <= limit else { throw usage("Input too large. Nothing was sent.") }
    }
}

/// One word, if it is close enough to be a slip.
func closest(_ word: String, in names: [String]) -> String? {
    let n = nearest(word, in: names), a = Array(word.lowercased().prefix(48)), b = Array(n)
    var last = Array(0...b.count)
    for (i, x) in a.enumerated() { var row = [i + 1]; for (j, y) in b.enumerated() { row.append(min(row[j] + 1, last[j + 1] + 1, last[j] + (x == y ? 0 : 1))) }; last = row }
    return last[b.count] <= max(1, min(a.count, b.count) / 3) + (a.count > 3 ? 1 : 0) ? n : nil
}

func nearest(_ word: String, in names: [String]) -> String {
    func distance(_ candidate: String) -> Int {
        var row = Array(0...candidate.count)
        for c in word.lowercased().prefix(48) {
            var next = [row[0] + 1]
            for (i, other) in candidate.enumerated() {
                next.append(min(next[i] + 1, row[i + 1] + 1, row[i] + (c == other ? 0 : 1)))
            }
            row = next
        }
        return row.last!
    }
    return names.min { distance($0) < distance($1) } ?? "show"
}
