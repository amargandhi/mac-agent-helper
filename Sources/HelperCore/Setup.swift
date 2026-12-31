import Foundation

// The set-up as the app's screens and agents see it. Fields are listed in SetupFields. See "Set-up" in docs/CONTRACT.md.

public enum SetupKind: String, Codable, Sendable { case `switch`, choice, choices, number, text, map, macs }
/// Who a value came from. `earlier`: it differs from the default, but was set before this was written down.
public enum SetBy: String, Codable, Sendable { case person, agent, `default`, earlier }

public struct SetupChoice: Codable, Sendable, Equatable {
    public var value: JSONValue, title: String, note: String?
    public init(_ value: JSONValue, _ title: String, note: String? = nil) { self.value = value; self.title = title; self.note = note }
}
/// Something that has to happen before a field can work. `who` is "person" or "agent".
public struct SetupNeed: Codable, Sendable, Equatable {
    public var field: String, who: String, what: String, how: String?
    public init(_ field: String, _ who: String, _ what: String, how: String? = nil) { self.field = field; self.who = who; self.what = what; self.how = how }
}
public struct SetupField: Codable, Sendable, Identifiable, Equatable {
    public var id: String, group: String, title: String, what: String, kind: SetupKind
    public var value: JSONValue?                    // nil: nothing chosen, or not known
    public var choices: [SetupChoice]?, min: Double?, max: Double?, unit: String?
    public var by: SetBy, byName: String?, at: Date?
    public var level: String                        // the lowest access level at which an agent may change it, or "person"
    public var mayChange: Bool                      // for whoever asked
    public var needsWords: Bool                     // an agent also needs --owner-said
    public var inUse: Bool, note: String?
    public var missing: [SetupNeed]
    public var chosen: Bool { by != .default }
    public init(_ s: SetupSpec, value: JSONValue?, choices: [SetupChoice]?, by: SetBy, byName: String?, at: Date?, level: String, mayChange: Bool, missing: [SetupNeed]) {
        id = s.id; group = s.group; title = s.title; what = s.what; kind = s.kind; self.value = value; self.choices = choices; min = s.range?.lowerBound; max = s.range?.upperBound; unit = s.unit
        self.by = by; self.byName = byName; self.at = at; self.level = level; self.mayChange = mayChange; needsWords = s.words; inUse = s.inUse; note = s.note; self.missing = missing
    }
}
public struct SetupProgress: Codable, Sendable, Equatable {
    public var agent: String, run: String?
    public var step: String?                        // the agent's own words: quote them
    public var startedAt: Date, at: Date, finishedAt: Date?
    public var done: [String], left: [SetupNeed]    // fields changed so far, and what only a person can do
    public var failed: [SetupFailed]? = nil         // what did not work. `MacAgentHelper setup retry` tries only these
    public var stoppedAt: Date? = nil               // the owner stopped it
    public init(agent: String, run: String?, step: String?, startedAt: Date, at: Date, finishedAt: Date? = nil, done: [String] = [], left: [SetupNeed] = []) { self.agent = agent; self.run = run; self.step = step; self.startedAt = startedAt; self.at = at; self.finishedAt = finishedAt; self.done = done; self.left = left }
}
public struct SetupFailed: Codable, Sendable, Equatable { public var field: String, value: JSONValue, why: String
    public init(_ field: String, _ value: JSONValue, why: String) { self.field = field; self.value = value; self.why = why } }
public struct SetupChange: Codable, Sendable, Identifiable, Equatable {
    public struct Part: Codable, Sendable, Equatable { public var field: String, before: JSONValue?, after: JSONValue?
        /// A displayed default may be absent on disk. The old display switch also
        /// represents both off and work as false. Older records omit these hints.
        public enum Storage: String, Codable, Sendable { case absent, screenWork }
        public var storedBefore: Storage?, storedAfter: Storage?
        public init(_ field: String, before: JSONValue?, after: JSONValue?) { self.field = field; self.before = before; self.after = after } }
    public var id: String, at: Date, by: String, person: Bool, run: String?
    public var what: String                         // "setup", or the command that made it
    public var fields: [Part], undoes: String?, undone: Bool
    public var undo: String?                        // the command that puts it back. nil: it cannot be, or it has been
    public var askedBy: String? = nil               // the agent whose choices a person said yes to
    public var service: String? = nil, serviceID: String? = nil   // a verb that keeps its own way back, and its id for this change. `setup undo` asks it
    public init(id: String = "s_" + UUID().uuidString.prefix(6).lowercased(), at: Date = Date(), by: String, person: Bool, run: String?, what: String, fields: [Part], undoes: String? = nil, undone: Bool = false, undo: String? = nil) {
        self.id = id; self.at = at; self.by = by; self.person = person; self.run = run; self.what = what; self.fields = fields; self.undoes = undoes; self.undone = undone; self.undo = undo
    }
}
public struct SetupReport: Codable, Sendable {
    public struct Access: Codable, Sendable, Equatable {
        public struct Level: Codable, Sendable, Equatable, Identifiable { public var id: String, title: String, what: String }
        public var level: String, by: SetBy, byName: String?, at: Date?, levels: [Level]
        public init(_ a: AgentAccess, by: SetBy, byName: String?, at: Date?) { level = a.rawValue; self.by = by; self.byName = byName; self.at = at; levels = AgentAccess.offered(now: a).map { .init(id: $0.rawValue, title: $0.title, what: $0.what) } }
    }
    public var mac: String, title: String, access: Access, fields: [SetupField], left: [SetupNeed], next: String?, progress: SetupProgress?, changes: [SetupChange]
    public var asked: SetupRequest? = nil     // the last choices an agent asked for. They wait for a person only while `state` is waiting
    public var chats: [String: ChatsFound]? = nil     // by Mac, for the ones that said so
    public var window: SetupWindow? = nil // what the app's set-up window shows now. nil: it is not open
    public var revision: String?          // the newest change. Sent back as if_revision, a change is refused if somebody made another since
    public init(mac: String, title: String, access: Access, fields: [SetupField], left: [SetupNeed], next: String?, progress: SetupProgress?, changes: [SetupChange]) { self.mac = mac; self.title = title; self.access = access; self.fields = fields; self.left = left; self.next = next; self.progress = progress; self.changes = changes; revision = changes.first?.id ?? "none" }
}
/// The short form that travels in every snapshot.
/// The chats this Mac has read, for the first question. Numbers only. A Mac that has not read any yet says nothing.
public struct ChatsFound: Codable, Sendable, Equatable { public var count: Int, oldest: Date?
    public init(count: Int, oldest: Date?) { self.count = count; self.oldest = oldest } }
public struct SetupGlance: Codable, Sendable, Equatable {
    public var chats: ChatsFound? = nil                 // nil: not read yet, or an older version
    public var access: String, chosen: Int, total: Int   // main choices only
    public var left: [SetupNeed], progress: SetupProgress?
    public var asked: SetupRequest? = nil               // only while it waits for a person
    public var done: Bool? = nil                        // set-up finished on this Mac (`setup.done`), however it was. nil: an older version
    public var agentChanges: [SetupChange]          // the last 7 days, newest first, 10 at most
    public init(access: String, chosen: Int, total: Int, left: [SetupNeed], progress: SetupProgress?, agentChanges: [SetupChange], asked: SetupRequest? = nil) { self.asked = asked; self.access = access; self.chosen = chosen; self.total = total; self.left = left; self.progress = progress; self.agentChanges = agentChanges }
}
