import Foundation

public struct Revision: Hashable, Codable, Sendable {
    package let text: String
    package init(_ text: String) { self.text = text }
    public init(from d: Decoder) throws { text = try d.singleValueContainer().decode(String.self) }
    public func encode(to e: Encoder) throws { var c = e.singleValueContainer(); try c.encode(text) }
}

public struct Reason: RawRepresentable, Codable, Equatable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let helperMissing = Self(rawValue: "helper_missing"), shellBlocked = Self(rawValue: "shell_blocked")
    public static let replyLost = Self(rawValue: "reply_lost"), unknownOutcome = Self(rawValue: "outcome_unknown")
    public static let unreadable = Self(rawValue: "unreadable"), featureMissing = Self(rawValue: "feature_missing")
    public static let badID = Self(rawValue: "bad_id"), refused = Self(rawValue: "refused")
}
public struct Remedy: RawRepresentable, Codable, Equatable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let openHelper = Self(rawValue: "open_helper"), lookUp = Self(rawValue: "look_up")
    public static let updateHelper = Self(rawValue: "update_helper"), tryAgain = Self(rawValue: "try_again")
    public static let askOwner = Self(rawValue: "ask_owner"), goOn = Self(rawValue: "go_on")
}
public enum Retry: String, Codable, Sendable {
    case safe, lookUpFirst = "look_up_first", no
    public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .no }
}
public struct Problem: Error, Codable, Equatable, Sendable {
    public let code: ErrorCode, reason: Reason, remedy: Remedy?, parameters: [String: String], retry: Retry, retryAfter: Int?, said: String?

    package init(_ code: ErrorCode, _ reason: Reason, parameters: [String: String] = [:], remedy: Remedy? = nil, retry: Retry = .no, retryAfter: Int? = nil, said: String? = nil) {
        self.code = code; self.reason = reason; self.parameters = parameters; self.remedy = remedy; self.retry = retry; self.retryAfter = retryAfter; self.said = said
    }
    package init(_ f: Failure, request: String?, fromHelper: Bool) {
        let reason: Reason, remedy: Remedy?
        switch f.code {
        case .appDown: reason = .helperMissing; remedy = .openHelper
        case .sandboxed: reason = .shellBlocked; remedy = .goOn
        case .unconfirmed: reason = .unknownOutcome; remedy = .lookUp
        case .failed where !fromHelper: reason = .replyLost; remedy = .tryAgain
        default: reason = .refused; remedy = f.code == .ownerOnly ? .askOwner : nil
        }
        let parameters = f.code == .unconfirmed ? request.map { ["request": $0] } ?? [:] : [:]
        self.init(f.code, reason, parameters: parameters, remedy: remedy, retry: f.code == .unconfirmed ? .lookUpFirst : Retry(rawValue: f.retry) ?? .no,
                  retryAfter: f.retryAfter, said: fromHelper && f.code != .unconfirmed ? f.message : nil)
    }
    package static func missing(_ name: String) -> Self { Self(.notMet, .featureMissing, parameters: ["feature": name], remedy: .updateHelper) }
    static func unconfirmed(_ id: String) -> Self { Self(.unconfirmed, .unknownOutcome, parameters: ["request": id], remedy: .lookUp, retry: .lookUpFirst) }
    package static let unreadable = Self(.failed, .unreadable)
}

public struct Reply<Value: Sendable>: Sendable {
    var liveMac: String?
    public let id: String, at: Date, outcome: Outcome
    public package(set) var value: Value?, isUnchanged: Bool, revision: Revision?
    public package(set) var freshness: Freshness, health: Health, source: String, ageSeconds: Int?, problem: Problem?

    package init(_ a: Answer, value: Value?, revision: Revision? = nil, unchanged: Bool = false) {
        id = a.req; at = a.at; outcome = a.outcome; self.value = value; self.revision = revision; isUnchanged = unchanged
        let facts = a.facts, states = Set(facts.map(\.state)), known = Set(facts.compactMap(\.health))
        freshness = states.contains(.unknown) ? .unknown : states.contains(.lastKnown) ? .lastKnown : .live
        health = [.problem, .warning, .unknown, .ok].first(where: known.contains) ?? .unknown
        let src = facts.first?.src ?? "helper"; source = facts.allSatisfy { $0.src == src } ? src : "helper"
        ageSeconds = facts.allSatisfy { $0.ageSeconds != nil } ? facts.compactMap(\.ageSeconds).max() : nil
        problem = a.error.map { Problem($0, request: a.req, fromHelper: true) }
    }
}

public struct Capabilities: Codable, Equatable, Sendable {
    public let major, minor: Int, features: [String], limits: [String: Int]
    public func has(_ name: String) -> Bool { features.contains(name) }
    package init(major: Int, minor: Int, features: [String], limits: [String: Int]) {
        self.major = major; self.minor = minor; self.features = features; self.limits = limits
    }
    public static let older = Self(major: 0, minor: 0, features: [], limits: [:])
    package static let summary = "summary", revisions = "revisions", icon = "icon", series = "series", live = "live", request = "request", snooze = "needs.snooze"
}

public struct Summary: Codable, Equatable, Sendable {
    public struct Mac: Codable, Equatable, Sendable {
        public var id, title: String, state: Freshness, takenAt: Date, agents, working: Int?, room: String?, awake: Bool?, health: Health
        public init(id: String, title: String, state: Freshness, takenAt: Date, agents: Int?, working: Int?, room: String?, awake: Bool?, health: Health) {
            self.id = id; self.title = title; self.state = state; self.takenAt = takenAt; self.agents = agents; self.working = working; self.room = room; self.awake = awake; self.health = health
        }
    }
    public struct Window: Codable, Equatable, Sendable {
        public var id: String, used: Double?, resetsAt: Date?, extra: Bool?, readAt: Date?
        public init(id: String, used: Double?, resetsAt: Date?, extra: Bool? = nil, readAt: Date? = nil) { self.id = id; self.used = used; self.resetsAt = resetsAt; self.extra = extra; self.readAt = readAt }
    }
    public struct Allowance: Codable, Equatable, Sendable {
        public var id, provider: String, name: String?, state: Freshness, at: Date?, windows: [Window]
        public init(id: String, provider: String, name: String?, state: Freshness, at: Date?, windows: [Window]) {
            self.id = id; self.provider = provider; self.name = name; self.state = state; self.at = at; self.windows = windows
        }
    }
    public struct Needs: Codable, Equatable, Sendable {
        public var pending, snoozed, lastKnown: Int, silent: [String]
        public init(pending: Int, snoozed: Int, lastKnown: Int, silent: [String]) { self.pending = pending; self.snoozed = snoozed; self.lastKnown = lastKnown; self.silent = silent }
    }
    public var me: String, macs: [Mac], allowances: [Allowance], needs: Needs
    public init(me: String, macs: [Mac], allowances: [Allowance], needs: Needs) { self.me = me; self.macs = macs; self.allowances = allowances; self.needs = needs }
}

public struct Icon: Codable, Equatable, Sendable {
    public struct Mac: Codable, Equatable, Sendable { public var id: String, state: Freshness, busy: Bool }
    public var macs: [Mac], storage: Bool, needs: [String]
}
public struct Recording: Codable, Equatable, Sendable {
    public struct Point: Codable, Equatable, Sendable { public var at: Date, value: Double? }
    public struct Gap: Codable, Equatable, Sendable { public var from, to: Date, why: String, part: String? }
    public var id, title, unit: String, points: [Point], gaps: [Gap]?
}
public struct LiveReadings: Codable, Equatable, Sendable {
    public struct Point: Codable, Equatable, Sendable { public var at: Double, cpu, memory, gpu, working, step, down, up: Int? }
    public struct Detail: Codable, Equatable, Sendable {
        public struct Work: Codable, Equatable, Sendable { public var tool: String, program, run: String? }
        public struct Drive: Codable, Equatable, Sendable { public var id: String, free: Int64 }
        public var work: [Work]?, drives: [Drive]?
    }
    public var mac: String, points: [Point] = [], detail: Detail?, changedAt: Double?
    public var every = 2, stale = false, spacing: [Double]?, reset: Bool?, retryAfter: Int?, lastKnownAt: Double?
    public var cursor: Double? { points.last?.at }
    public init(mac: String) { self.mac = mac }

    public mutating func merge(_ more: Self) {
        guard mac == more.mac else { return }
        if more.reset == true || more.lastKnownAt != nil || (more.cursor ?? .infinity) < (cursor ?? -.infinity) { self = Self(mac: mac) }
        for p in more.points where p.at > (cursor ?? -.infinity) {
            points.append(p)
            points.removeFirst(max(points.prefix { $0.at < p.at - 600 }.count, points.count - 320))
        }
        lastKnownAt = more.lastKnownAt; retryAfter = more.retryAfter
        if let d = more.detail, d != detail { detail = d; changedAt = more.changedAt }
        every = more.every; stale = more.stale; spacing = more.spacing
    }
}
public struct RequestState: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        case done, refused, unknown, noRecord = "no_record"
        public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .unknown }
    }
    public var id: String, state: State, problem: Problem?     // what the act was refused for
    package init(id: String, state: State, problem: Problem? = nil) { self.id = id; self.state = state; self.problem = problem }
}
public struct Snoozed: Codable, Equatable, Sendable { public var id: String, source: String?, snoozedUntil: Date }
