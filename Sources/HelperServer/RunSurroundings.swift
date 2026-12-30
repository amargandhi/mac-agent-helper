import HelperIntelligence
import Foundation
import HelperCore

/// The same for the runs of this Mac, as the history service asks for it. A reading that fails is one nobody has.
struct RunSurroundings: RunReadings {
    let db: Database, mac: String
    func appVersion(_ app: String, at: Date) async -> String? { try? await db.reading { try ToolWatch.appVersion(app, at: at, $0) } }
    func limitsAround(account: String, from: Date, to: Date) async -> [RunLimit] { (try? await FactReadings(db: db).limitsAround(account: account, from: from, to: to)) ?? [] }
    /// All that `FactReadings.macDuring` looks at. Most old chats are from before this Mac wrote anything down, and one question says so for all eight.
    static let read = ["cpu", "pressure", "heat", "swap", "agents", "room", "power", "net"]
    private static let any = "SELECT 1 x WHERE " + read.map { "EXISTS (SELECT 1 FROM sample WHERE series='\($0)/'||?1 AND at<=?2)" }.joined(separator: " OR ")
    func macDuring(from: Date, to: Date) async -> RunMac? {
        if let none = try? await db.reading({ [mac] in try $0.run(Self.any, [.text(mac), .real(max(from, to).timeIntervalSince1970)]).isEmpty }), none { return nil }
        return (try? await FactReadings(db: db).macDuring(mac: mac, from: from, to: to)).flatMap { $0 == RunMac() ? nil : $0 }
    }
}
