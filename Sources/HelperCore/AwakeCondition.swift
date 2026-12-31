import Foundation

/// One thing a session or rule waits for, written as "drive:ID". The list is in docs/CONTRACT.md.
public enum AwakeCondition: Sendable, Hashable {
    case agent(String), app(String), front(String), pid(Int32), job(String), drive(String), external, mirror, screens(Int)
    case wifi, ethernet, wifiName(String), vpn(String), mains, battery, charging, above(Int), schedule(AwakeSchedule)
    case playing, otherOutput, output(String), usb(String), bluetooth(String), processor(Int, minutes: Int), idle(Int), used(Int), address(AwakeAddress), dns(String)

    public init(_ text: String) throws {
        func no(_ why: String) -> Failure { Failure(.usage, "\(why) Nothing was changed.", fix: "MacAgentHelper awake choices") }
        let t = text.trimmingCharacters(in: .whitespaces); guard let i = t.firstIndex(of: ":"), i != t.startIndex, t.index(after: i) != t.endIndex, t.count <= 300, t == Text.safe(t, max: 300) else { throw no("A condition is a kind and a value, such as drive:ID.") }
        let kind = t[..<i].lowercased(), v = String(t[t.index(after: i)...]), low = v.lowercased()
        switch kind {
        case "agent": guard low == "any" || Provider(rawValue: low).map(Provider.first.contains) == true else {      // only the agents MacKit sees running: a rule on another would never hold
            throw no("agent is claude, codex, antigravity or any.") }; self = .agent(low)
        case "app": self = .app(v)
        case "front": self = .front(v)
        case "pid": guard let p = Int32(v), p > 1 else { throw no("pid is the number of a running process.") }; self = .pid(p)
        case "job": self = .job(v)
        case "drive": self = .drive(v)
        case "screen": guard ["external", "mirror"].contains(low) else { throw no("screen is external or mirror. Use screens:2 for a number.") }; self = low == "mirror" ? .mirror : .external
        case "screens": guard let n = Int(v), (1...16).contains(n) else { throw no("screens is a number from 1 to 16.") }; self = .screens(n)
        case "net", "network": self = low == "wifi" ? .wifi : low == "ethernet" ? .ethernet : .wifiName(v)
        case "ssid": self = .wifiName(v)      // a network that is really called WiFi
        case "vpn": self = .vpn(v)
        case "power": switch low { case "ac", "mains": self = .mains; case "battery": self = .battery; case "charging": self = .charging; default: throw no("power is ac, battery or charging. Use above:40 for a charge.") }
        case "above": guard let n = Int(v.hasSuffix("%") ? String(v.dropLast()) : v), (1...99).contains(n) else { throw no("above is a charge from 1 to 99.") }; self = .above(n)
        case "audio", "sound": self = low == "playing" ? .playing : low == "external" ? .otherOutput : .output(v)
        case "usb": self = .usb(low)
        case "bt", "bluetooth": self = .bluetooth(low.replacingOccurrences(of: ":", with: "-"))
        case "cpu":
            let p = v.split(separator: "@", omittingEmptySubsequences: false); guard p.count <= 2, let n = Int(p[0].hasSuffix("%") ? p[0].dropLast() : p[0]), (5...95).contains(n), let m = p.count == 1 ? 5 : Int(p[1].hasSuffix("m") ? p[1].dropLast() : p[1]), (1...60).contains(m) else { throw no("cpu is a use from 5 to 95 and 1 to 60 minutes, such as cpu:60@5.") }; self = .processor(n, minutes: m)
        case "idle", "used": guard let n = Int(low.hasSuffix("m") ? low.dropLast() : low[...]), (1...720).contains(n) else { throw no("\(kind) is a number of minutes from 1 to 720.") }; self = kind == "idle" ? .idle(n) : .used(n)
        case "ip": guard let a = AwakeAddress(v) else { throw no("ip is an address or a range, such as ip:192.168.1.0/24.") }; self = .address(a)
        case "dns": self = .dns(low)
        case "days": self = .schedule(try AwakeSchedule(v))
        default: throw no("There is no condition called “\(Text.safe(kind, max: 20))”.")
        }
    }
    public var kind: String { switch self {
        case .agent: "agent"; case .app, .front: "app"; case .pid: "command"; case .job: "job"; case .drive: "drive"; case .external, .mirror, .screens: "screen"
        case .wifi, .ethernet, .wifiName: "network"; case .vpn: "vpn"; case .playing, .otherOutput, .output: "audio"; case .usb: "usb"; case .bluetooth: "bluetooth"; case .processor: "processor"; case .idle, .used: "idle"; case .address, .dns: "network"; case .mains, .battery, .charging, .above: "power"; case .schedule: "schedule" } }
    public var id: String { switch self {
        case .agent(let x): "agent:" + x; case .app(let x): "app:" + x; case .front(let x): "front:" + x; case .pid(let p): "pid:\(p)"; case .job(let x): "job:" + x; case .drive(let x): "drive:" + x
        case .external: "screen:external"; case .mirror: "screen:mirror"; case .screens(let n): "screens:\(n)"; case .wifi: "net:wifi"; case .ethernet: "net:ethernet"; case .wifiName(let x): (["wifi", "ethernet"].contains(x.lowercased()) ? "ssid:" : "net:") + x; case .vpn(let x): "vpn:" + x
        case .playing: "audio:playing"; case .otherOutput: "audio:external"; case .output(let x): "audio:" + x; case .usb(let x): "usb:" + x; case .bluetooth(let x): "bt:" + x
        case .processor(let n, let m): "cpu:\(n)@\(m)"; case .idle(let n): "idle:\(n)"; case .used(let n): "used:\(n)"; case .address(let a): "ip:" + a.text; case .dns(let x): "dns:" + x
        case .mains: "power:ac"; case .battery: "power:battery"; case .charging: "power:charging"; case .above(let n): "above:\(n)"; case .schedule(let s): "days:" + s.text } }
    /// It names one process or one copy, which will not come back.
    public var isOnce: Bool { switch self { case .pid: true; case .job(let j): !["move", "backup", "sync"].contains(j); default: false } }
}

/// One internet address, or a range such as 10.0.0.0/8. Both kinds, IPv4 and IPv6.
public struct AwakeAddress: Sendable, Hashable {
    public let text: String; private let bytes: [UInt8], bits: Int
    public init?(_ s: String) {
        let p = s.split(separator: "/", omittingEmptySubsequences: false); guard p.count <= 2, let b = Self.bytes(String(p[0])), let n = p.count == 1 ? b.count * 8 : Int(p[1]), (1...b.count * 8).contains(n) else { return nil }
        bytes = b; bits = n; text = s.lowercased()
    }
    public var isRange: Bool { bits < bytes.count * 8 }
    public func contains(_ address: String) -> Bool {
        guard let b = Self.bytes(String(address.prefix { $0 != "%" })), b.count == bytes.count else { return false }
        return (0..<bits).allSatisfy { i in (b[i / 8] ^ bytes[i / 8]) & (0x80 >> UInt8(i % 8)) == 0 }
    }
    private static func bytes(_ s: String) -> [UInt8]? {
        var four = in_addr(), six = in6_addr()
        if inet_pton(AF_INET, s, &four) == 1 { return withUnsafeBytes(of: &four) { Array($0) } }
        return inet_pton(AF_INET6, s, &six) == 1 ? withUnsafeBytes(of: &six) { Array($0) } : nil
    }
}

/// Days and times on the Mac that keeps awake. A time past midnight belongs to the day it starts on.
public struct AwakeSchedule: Sendable, Hashable {
    public var days: Set<Int>, from: Int, to: Int      // 1 is Sunday, as in Calendar. Minutes after midnight, and `to` can be 24:00
    static let names = [2: "Mon", 3: "Tue", 4: "Wed", 5: "Thu", 6: "Fri", 7: "Sat", 1: "Sun"], order = [2, 3, 4, 5, 6, 7, 1]

    public init(_ text: String) throws {
        let no = Failure(.usage, "A schedule is days and times, such as days:Mon,Fri@22:00-08:00. Nothing was changed.")
        let half = text.split(separator: "@"), times = half.count == 2 ? half[1].split(separator: "-") : []; guard times.count == 2 else { throw no }
        func day(_ s: Substring) -> Int? { let l = s.trimmingCharacters(in: .whitespaces).lowercased(); return l.count < 3 ? nil : Self.names.first { l.hasPrefix($0.value.lowercased()) }?.key }
        var found: Set<Int> = []
        for part in half[0].split(separator: ",") {
            switch part.trimmingCharacters(in: .whitespaces).lowercased() {
            case "all", "daily": found.formUnion(Self.order)
            case "weekdays": found.formUnion(Self.order.prefix(5))
            case "weekends": found.formUnion([7, 1])
            default:
                let ends = part.split(separator: "-"); guard let a = ends.first.flatMap(day), let b = ends.count == 1 ? a : ends.count == 2 ? day(ends[1]) : nil else { throw no }
                var i = Self.order.firstIndex(of: a)!; found.insert(a); while Self.order[i] != b { i = (i + 1) % 7; found.insert(Self.order[i]) }
            }
        }
        func time(_ s: Substring) -> Int? { let p = s.trimmingCharacters(in: .whitespaces).split(separator: ":"); guard p.count == 2, p[1].count == 2, let h = Int(p[0]), let m = Int(p[1]), (0...24).contains(h), (0...59).contains(m), h < 24 || m == 0 else { return nil }; return h * 60 + m }
        guard !found.isEmpty, let f = time(times[0]), let t = time(times[1]), f < 1440 else { throw no }
        guard f != t else { throw Failure(.usage, "Choose a later end time. Nothing was changed.") }
        days = found; from = f; to = t
    }
    public var text: String { func t(_ m: Int) -> String { String(format: "%02d:%02d", m / 60, m % 60) }; return Self.order.filter(days.contains).map { Self.names[$0]! }.joined(separator: ",") + "@\(t(from))-\(t(to))" }
    public var title: String {
        let d = days.count == 7 ? "Every day" : days == [2, 3, 4, 5, 6] ? "Weekdays" : days == [7, 1] ? "Weekends" : Self.order.filter(days.contains).map { Self.names[$0]! }.joined(separator: ", ")
        return d + " " + text.split(separator: "@")[1].replacingOccurrences(of: "-", with: "–")
    }
    /// Is it on now, and when that next changes. A repeated hour counts the first time; a missing minute moves to the next real one.
    public func state(at now: Date, _ cal: Calendar) -> (on: Bool, next: Date?) {
        var on = false, edges: [Date] = []; let today = cal.startOfDay(for: now)
        func moment(_ day: Date, _ minutes: Int) -> Date? {
            guard minutes < 1440 else { return cal.date(byAdding: .day, value: 1, to: day) }
            if minutes == 0 { return day }
            return cal.nextDate(after: day.addingTimeInterval(-1), matching: DateComponents(hour: minutes / 60, minute: minutes % 60), matchingPolicy: .nextTime, repeatedTimePolicy: .first)
        }
        for n in -1...8 {
            guard let day = cal.date(byAdding: .day, value: n, to: today).map(cal.startOfDay), days.contains(cal.component(.weekday, from: day)), let last = to > from ? day : cal.date(byAdding: .day, value: 1, to: day).map(cal.startOfDay), let a = moment(day, from), let b = moment(last, to), a < b else { continue }
            if a <= now, now < b { on = true }; edges += [a, b]
        }
        return (on, edges.filter { $0 > now }.min())
    }
}

/// "ctrl+opt+k". At least one of ctrl, opt or cmd, so ordinary typing is never taken.
public struct AwakeShortcut: Sendable, Equatable {
    public var modifiers: [String], key: String
    static let order = ["ctrl", "opt", "shift", "cmd"], other = ["control": "ctrl", "option": "opt", "alt": "opt", "command": "cmd"], named: Set = ["space", "return", "tab", "escape", "delete", "up", "down", "left", "right"]
    public init(_ text: String) throws {
        let parts = text.lowercased().split(separator: "+", omittingEmptySubsequences: false).map { Self.other[String($0)] ?? String($0) }, mods = parts.dropLast()
        let k = parts.last ?? "", isKey = k.count == 1 && k.first!.isASCII && !k.first!.isWhitespace || Self.named.contains(k) || k.hasPrefix("f") && (1...20).contains(Int(k.dropFirst()) ?? 0)
        guard isKey, Set(mods).count == mods.count, mods.allSatisfy(Self.order.contains), mods.contains(where: { $0 != "shift" }) else { throw Failure(.usage, "Use ctrl, opt or cmd with a key, such as ctrl+opt+k. Nothing was changed.") }
        modifiers = Self.order.filter(mods.contains); key = k
    }
    public var text: String { (modifiers + [key]).joined(separator: "+") }
}
