import Foundation
@testable import HelperCore

/// The types of the installed version, dffaa77, copied as they were. Do not improve them: they show what that version makes of our files.
enum Old {
    enum AwakeMode: String, Codable, Sendable, CaseIterable { case auto, on, timed, off }
    struct StorageRoot: Codable, Sendable, Identifiable, Hashable { // a place the owner chose
        enum Kind: String, Codable, Sendable { case local, external, network }
        var id: String; var title: String; var kind: Kind
        var driveID: String?           // DriveInfo.id, so a changed mount path still matches
        var path: String               // folder on this Mac, e.g. /Volumes/Archive/AgentHelper
        init(id: String, title: String, kind: Kind, driveID: String?, path: String) { self.id = id; self.title = title; self.kind = kind; self.driveID = driveID; self.path = path }
    }
    struct PeerSpec: Codable, Sendable, Identifiable, Hashable {
        var id: String                 // "mini"
        var title: String; var hosts: [String]   // ssh names in the order to try: LAN first, then VPN
        var syncChats: Bool
        init(id: String, title: String, hosts: [String], syncChats: Bool = true) { self.id = id; self.title = title; self.hosts = hosts; self.syncChats = syncChats }
    }
    struct ProxyConfig: Codable, Sendable, Equatable {
        var kind: String               // none, wireguard, socks5, http, ssh
        var title: String; var endpoint: String?   // host:port, or a peer id for ssh
        var secretFile: String?        // name inside Paths.secrets
        var domains: [String]; var blockIfDown: Bool; var enabled: Bool; var localPort: Int
        init(kind: String = "none", title: String = "", endpoint: String? = nil, secretFile: String? = nil, domains: [String] = ["anthropic.com", "claude.ai", "claude.com", "claudeusercontent.com", "openai.com", "chatgpt.com", "oaistatic.com", "oaiusercontent.com"], blockIfDown: Bool = true, enabled: Bool = false, localPort: Int = 48731) { self.kind = kind; self.title = title; self.endpoint = endpoint; self.secretFile = secretFile; self.domains = domains; self.blockIfDown = blockIfDown; self.enabled = enabled; self.localPort = localPort }
    }
    struct Config: Codable, Sendable {
        var macID: String; var macTitle: String
        var peers: [PeerSpec] = []
        var accountNames: [String: String] = [:]          // account id -> owner's name
        var driveLabels: [String: DriveLabel] = [:]
        var defaultKeepFreeGB: Double = 15
        var roots: [StorageRoot] = []
        var storeRoots: [String: String] = [:]            // store id -> root id; missing = original place
        var extraClaudeConfigDirs: [String] = []          // more signed-in Claude accounts
        var libraryRootID: String?                        // root that holds synced chats and backups
        var syncEnabled = true; var syncMinutes = 5
        var backupEnabled = true; var backupHours = 6
        var awakeMode: AwakeMode = .auto; var awakeUntil: Date?
        var proxy = ProxyConfig()
        var usageMinutes = 15; var notify = true; var setupDone = false
        struct DriveLabel: Codable, Sendable, Equatable { var label: String; var purpose: String?; var keepFreeGB: Double?; var by: String; var at: Date
            init(label: String, purpose: String?, keepFreeGB: Double?, by: String, at: Date = Date()) { self.label = label; self.purpose = purpose; self.keepFreeGB = keepFreeGB; self.by = by; self.at = at } }
        init(macID: String, macTitle: String) { self.macID = macID; self.macTitle = macTitle }
    }
    /// As its ConfigStore did it: every key it does not know is left out.
    static func change(_ u: URL, _ f: (inout Config) -> Void) throws { var v = try Wire.decoder().decode(Config.self, from: Data(contentsOf: u)); f(&v); try Wire.encoder(pretty: true).encode(v).write(to: u, options: .atomic) }

    // MARK: The catalogue. Prices, models and limits have not changed since, so those types are the app's own.
    struct CataloguePanel: Codable, Sendable, Equatable {
        enum Section: String, Codable, Sendable, CaseIterable { case needs, usage, graph, macs, awake, storage, vpn, backups }
        enum Size: String, Codable, Sendable { case compact, comfortable }
        var sections: [Section], size: Size
    }
    struct CatalogueEntry: Codable, Sendable, Equatable {
        var at: Date, by: String, owner: Bool
        var model: CatalogueModel?, limit: CatalogueLimit?, panel: CataloguePanel?
    }
    struct CatalogueAuto: Codable, Sendable, Equatable {
        struct Refused: Codable, Sendable, Equatable { var model: String, rates: TokenRates, above: LongRates? }
        var on = true, onAt: Date?
        var at: Date?, mac: String?, changed = 0, waiting = 0
        var confirmed: [String: Day] = [:]
        var refused: [Refused] = []
    }
    /// That version decodes the whole file at once, so one entry it cannot read loses them all.
    struct CatalogueFile: Codable { var schema: String; var entries: [String: CatalogueEntry]; var auto: JSONValue? = nil }
    /// Reads the file as it did, throws where it moved the file aside, and writes it as it did.
    static func catalogue(_ u: URL, today: Day, change: (inout CatalogueFile, inout CatalogueAuto) -> Void = { _, _ in }) throws -> (entries: [String: CatalogueEntry], auto: CatalogueAuto) {
        var f = try Wire.decoder().decode(CatalogueFile.self, from: Data(contentsOf: u)), auto = try f.auto.map { try Wire.decode(CatalogueAuto.self, from: $0) } ?? CatalogueAuto()
        guard f.schema == "catalogue/1" else { throw Failure(.failed, "another version") }
        for (k, e) in f.entries {
            let held = [e.model.map { "model:" + $0.id }, e.limit.map { "limit:" + $0.limit }, e.panel.map { _ in "panel" }].compactMap { $0 }
            guard held == [k] || held.isEmpty && (k == "panel" || k.hasPrefix("model:") || k.hasPrefix("limit:")) else { throw Failure(.failed, "\(k) does not match its name") }
            if let m = e.model { try CatalogueRules.check(m, today: today) }; if let l = e.limit { try CatalogueRules.check(l) }
            if let p = e.panel { guard Set(p.sections).count == p.sections.count, p.sections.contains(.needs) else { throw Failure(.failed, "the panel broke the rules") } }
        }
        let was = try Wire.encoder().encode(f.entries), old = auto; change(&f, &auto)
        if try Wire.encoder().encode(f.entries) != was || auto != old { f.auto = Wire.value(auto); try Wire.encoder(pretty: true).encode(f).write(to: u, options: .atomic) }
        return (f.entries, auto)
    }
}
