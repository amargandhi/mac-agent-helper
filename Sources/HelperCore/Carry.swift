import Foundation

// Carrying saved chats home. A Mac that is away hands its saved copies to another of the owner's Macs over the SSH link, and that Mac puts them
// where they belong. See "Carrying saved chats home" in docs/CONTRACT.md.

/// What was chosen on this Mac. Off until somebody switches it on. Kept in the helper's database under `CarryPlan.key`.
public struct CarryPlan: Codable, Sendable, Equatable {
    public static let key = "carry.plan"
    /// This Mac sends. Nothing is sent before saving itself is on.
    public var on = false
    /// The ID of the Mac that carries.
    public var through: String?
    /// Megabytes a second at most. nil: no limit.
    public var limitMBps: Double? = 5
    /// The Macs this one carries for, by ID.
    public var takes: [String] = []
    /// What may wait on this Mac for other Macs while the drive is away, in GB.
    public var spoolGB: Double = 2
    public init() {}
    public static let speeds = 0.1...1000.0, spools = 0.1...100.0
    /// A field that an older or newer version left out keeps its first value.
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        on = try c.decodeIfPresent(Bool.self, forKey: .on) ?? false; through = try c.decodeIfPresent(String.self, forKey: .through)
        limitMBps = c.contains(.limitMBps) ? try c.decodeIfPresent(Double.self, forKey: .limitMBps) : 5
        takes = try c.decodeIfPresent([String].self, forKey: .takes) ?? []; spoolGB = try c.decodeIfPresent(Double.self, forKey: .spoolGB) ?? 2
    }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: CodingKeys.self)
        try c.encode(on, forKey: .on); try c.encode(through, forKey: .through); try c.encode(limitMBps, forKey: .limitMBps); try c.encode(takes, forKey: .takes); try c.encode(spoolGB, forKey: .spoolGB)
    }
    private enum CodingKeys: String, CodingKey { case on, through, limitMBps, takes, spoolGB }
    public static func read(_ db: Database) async -> CarryPlan { ((try? await db.get(key)) ?? nil).flatMap { try? JSONDecoder().decode(CarryPlan.self, from: Data($0.utf8)) } ?? CarryPlan() }
    public func save(_ db: Database) async throws { try await db.set(Self.key, String(decoding: try JSONEncoder().encode(self), as: UTF8.self)) }
}

/// What the carrying is doing. A screen words it from the code.
public enum CarryState: String, Codable, Sendable, CaseIterable {
    /// Not switched on.
    case off
    /// Switched on, but saving is off, so there is nothing to send.
    case notSaving = "not_saving"
    /// The drive is here, so this Mac saves straight to it.
    case home
    /// Nothing is left to send.
    case done
    /// Some is left. It goes at the next turn.
    case left
    /// On its way now. `progress` says how far.
    case sending
    /// Something holds it up. `waitingFor.what` says what.
    case waiting
    /// All of it is with the other Mac, which waits for the drive.
    case held
}
/// Why nothing goes now: the words of `waitingFor.what`.
public enum CarryWait: String, Codable, Sendable, CaseIterable {
    /// Another Mac has to do something, or the network.
    case macAway = "mac_away", refused, notReady = "not_ready", oldVersion = "old_version", driveAway = "drive_away", carrierFull = "carrier_full", driveFull = "drive_full"
    /// This Mac waits by itself.
    case hotspot, lowData = "low_data", battery, offline, busy, paused, stopped, thisMacFull = "this_mac_full", failed
    /// Looked at anew each time, so the last answer says nothing about now.
    public var isMoment: Bool { [.hotspot, .lowData, .battery, .offline, .paused].contains(self) }
}

public struct CarryProgress: Codable, Sendable, Equatable {
    public var files: Int, ofFiles: Int, bytes: Int64, ofBytes: Int64, startedAt: Date, bytesPerSecond: Double?
    public init(files: Int = 0, ofFiles: Int = 0, bytes: Int64 = 0, ofBytes: Int64 = 0, startedAt: Date = Date(), bytesPerSecond: Double? = nil) { self.files = files; self.ofFiles = ofFiles; self.bytes = bytes; self.ofBytes = ofBytes; self.startedAt = startedAt; self.bytesPerSecond = bytesPerSecond }
}
/// Something that is counted twice: how many files, and how much.
public struct CarryCount: Codable, Sendable, Equatable { public var files: Int, bytes: Int64
    public init(files: Int = 0, bytes: Int64 = 0) { self.files = files; self.bytes = bytes } }
/// A Mac that this one carries for.
public struct CarryGuest: Codable, Sendable, Equatable, Identifiable {
    public var id: String, title: String, on: Bool
    public var lastAt: Date?                        // the last time something of it was put in place here
    public var placed: CarryCount, waiting: CarryCount          // waiting: here until the drive is back
    public init(id: String, title: String, on: Bool, lastAt: Date? = nil, placed: CarryCount = CarryCount(), waiting: CarryCount = CarryCount()) { self.id = id; self.title = title; self.on = on; self.lastAt = lastAt; self.placed = placed; self.waiting = waiting }
}
public struct CarryMac: Codable, Sendable, Equatable, Identifiable { public var id: String, title: String
    public init(id: String, title: String) { self.id = id; self.title = title } }

/// The answer of `carry`. Everything a screen draws.
public struct CarryReport: Codable, Sendable {
    public var mac: String, plan: CarryPlan, state: CarryState, text: String           // text: for MacAgentHelper, in English
    public var through: CarryMac?, choices: [CarryMac]                                  // choices: the Macs that can be chosen
    public var level: HistoryLevel?
    public var waitingFor: HistoryWait?, progress: CarryProgress?
    /// Still here, and not yet in place. nil: not counted yet.
    public var left: CarryCount?
    /// With the Mac that carries, until its drive is back. Every one of them is still here as well.
    public var held: CarryCount
    /// Put in place by the other Mac, read back there and compared, since this was switched on.
    public var placed: CarryCount, lastPlaced: Date?, lastTry: Date?
    /// The place on the other Mac. `isSame` false: it is another one than this Mac's own, so copies stay here too until this Mac's drive is back.
    public var place: String?, isSame: Bool?
    public var guests: [CarryGuest], spool: CarryCount
    public init(mac: String, plan: CarryPlan, state: CarryState, text: String, through: CarryMac? = nil, choices: [CarryMac] = [], level: HistoryLevel? = nil, waitingFor: HistoryWait? = nil, status s: CarryStatus = CarryStatus(), guests: [CarryGuest] = [], spool: CarryCount = CarryCount()) {
        self.mac = mac; self.plan = plan; self.state = state; self.text = text; self.through = through; self.choices = choices; self.level = level; self.waitingFor = waitingFor
        progress = s.progress; left = s.left; held = s.held; placed = s.placed; lastPlaced = s.lastPlaced; lastTry = s.lastTry; place = s.place; isSame = s.isSame; self.guests = guests; self.spool = spool
    }
}
/// What the kit remembers of the sending side.
public struct CarryStatus: Codable, Sendable, Equatable {
    public var progress: CarryProgress?, left: CarryCount?, held = CarryCount(), placed = CarryCount(), lastPlaced: Date?, lastTry: Date?
    public var wait: CarryWait?, place: String?, isSame: Bool?, to: String?
    public init() {}
}

/// BackupKit.CarryEngine. It knows nothing of SSH: `ask` sends one question to the other Mac's helper and brings its answer.
public protocol CarryService: Sendable {
    typealias Ask = @Sendable (_ args: [String: JSONValue]) async throws -> JSONValue
    func status() async -> CarryStatus
    /// Whether anything is left. Looks at names and sizes only.
    func look() async -> CarryStatus
    /// One turn: everything that is left, or until `mayGo` gives a reason to stop. Never two at once.
    func send(to mac: String, limitMBps: Double?, slice: TimeInterval?, mayGo: @escaping @Sendable () async -> CarryWait?, progress: @escaping @Sendable (CarryProgress) -> Void, ask: @escaping Ask) async -> CarryStatus
    /// Stops after the current piece.
    func stop() async
    /// The other side: one question from a Mac this one carries for.
    func take(_ args: [String: JSONValue], from mac: String, spool: Int64) async throws -> JSONValue
    /// Puts in place what waits here for the drive. True when nothing waits any more.
    func deliver() async -> Bool
    func guests() async -> (macs: [String: CarryGuest], spool: CarryCount)
}
/// Thrown by `ask` when the reason is known. Anything else means that the other Mac gave no answer.
public struct CarryHalt: Error, Sendable, Equatable { public var why: CarryWait; public init(_ w: CarryWait) { why = w } }
