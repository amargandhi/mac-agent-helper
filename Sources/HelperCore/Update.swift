import CryptoKit
import Foundation

/// Where new versions come from and who may sign them. Both are in Info.plist, so they are covered by the app's own signature.
/// Without an address nothing is ever asked and nothing about updates shows.
public struct UpdateSource: Sendable, Equatable {
    public let feed: URL, key: Data
    /// Only the installed, signed bundle can opt in. An invalid pin is not an absent pin.
    public let mlDSA65Key: Data?
    public init?(_ info: [String: Any]?) {
        guard let a = (info?["SUFeedURL"] as? String)?.trimmingCharacters(in: .whitespaces), let u = URL(string: a), let h = u.host()?.lowercased(), u.user() == nil, u.password() == nil,
              u.scheme == "https" || u.scheme == "http" && Self.isLocal(h),
              let k = (info?["SUPublicEDKey"] as? String).flatMap({ Data(base64Encoded: $0) }), k.count == 32 else { return nil }
        if let pin = info?["AgentHelperMLDSA65PublicKey"] {
            guard let text = pin as? String, let raw = Data(base64Encoded: text),
                  (try? MLDSA65.PublicKey(rawRepresentation: raw)) != nil else { return nil }
            mlDSA65Key = raw
        } else { mlDSA65Key = nil }
        feed = u; key = k
    }
    static func isLocal(_ host: String) -> Bool { host == "127.0.0.1" }
    /// A feed on this very Mac is for tests: Apple has not checked such a copy. Everything else about it still has to be right.
    public var isTest: Bool { feed.scheme == "http" }
    /// The feed's own site, and for GitHub the place it keeps its files. Never another one, whatever a redirect or the feed says.
    public func allows(_ u: URL?) -> Bool {
        guard let u, let h = u.host()?.lowercased(), let own = feed.host()?.lowercased(), u.user() == nil, u.password() == nil else { return false }
        if isTest { return u.scheme == "http" && h == own && u.port == feed.port }
        return u.scheme == "https" && [nil, 443].contains(u.port) && (h == own || own == "github.com" && h.hasSuffix(".githubusercontent.com"))
    }
}

/// One version in the feed.
public struct UpdateItem: Codable, Sendable, Equatable {
    public var build: String, version: String, url: String, length: Int64, signature: String
    public var mlDSA65Signature: String?
    public var minimumSystem: String?, published: Date?
    public var agents: [String] = []          // what changed for agents, a few short lines
    public init(build: String, version: String, url: String, length: Int64, signature: String, minimumSystem: String? = nil, published: Date? = nil, agents: [String] = []) {
        self.build = build; self.version = version; self.url = url; self.length = length; self.signature = signature; self.minimumSystem = minimumSystem; self.published = published; self.agents = agents
    }
}

/// Our builds are the time they were made at, so a later one is a larger number. One that is no number is not newer than anything.
public enum UpdateBuild {
    public static func number(_ s: String?) -> Int64? { s.flatMap { (1...18).contains($0.utf8.count) && $0.utf8.allSatisfy { (48...57).contains($0) } ? Int64($0) : nil } }
    public static func isNewer(_ a: String?, than b: String?) -> Bool { if let a = number(a), let b = number(b) { a > b } else { false } }
}

/// Reads the signed feed: the same file, key and signature that Sparkle checks.
public enum UpdateFeed {
    public static let cap = 1_000_000, mostBytes: Int64 = 500_000_000
    private static func no(_ s: String) -> Failure { Failure(.failed, s) }

    public static func holds(_ signature: String, _ d: Data, key: Data) -> Bool {
        guard let s = Data(base64Encoded: signature), s.count == 64, let k = try? Curve25519.Signing.PublicKey(rawRepresentation: key) else { return false }
        return k.isValidSignature(s, for: d)
    }
    /// Both signatures cover the exact ZIP. A copy without a pin must still be
    /// able to install the first release that carries one. Once pinned, omission
    /// of the second signature must never restore the earlier policy.
    public static func holds(_ item: UpdateItem, _ zip: Data, source: UpdateSource) -> Bool {
        guard holds(item.signature, zip, key: source.key) else { return false }
        guard let raw = source.mlDSA65Key else { return true }
        guard let text = item.mlDSA65Signature, let signature = Data(base64Encoded: text),
              let key = try? MLDSA65.PublicKey(rawRepresentation: raw) else { return false }
        return key.isValidSignature(signature, for: zip)
    }

    /// What the signature covers. Nothing outside it is ever read.
    public static func signed(_ d: Data, key: Data) throws -> Data {
        let start = Data("<!-- sparkle-signatures:\n".utf8), end = Data("-->".utf8)
        guard d.count <= cap, let a = d.range(of: start, options: .backwards), let b = d.range(of: end, in: a.upperBound..<d.endIndex),
              d[b.upperBound...].allSatisfy({ [10, 13, 32].contains($0) }), let block = String(data: d[a.upperBound..<b.lowerBound], encoding: .utf8) else { throw no("The list of versions is not signed.") }
        let lines = block.split(separator: "\n").map(String.init), body = Data(d[d.startIndex..<a.lowerBound])
        func value(_ k: String) -> String? { let v = lines.filter { $0.hasPrefix(k) }; return v.count == 1 ? v[0].dropFirst(k.count).trimmingCharacters(in: .whitespaces) : nil }
        guard let s = value("edSignature:"), value("length:") == String(body.count), holds(s, body, key: key) else { throw no("The signature of the list of versions is wrong.") }
        return body
    }
    /// The newest version this Mac can run. The feed names the app it is for, so a good feed for another app is no use here.
    public static func newest(_ d: Data, source: UpdateSource, app: String, system: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) throws -> UpdateItem? {
        let r = Reader(), body = try signed(d, key: source.key), p = XMLParser(data: body); p.shouldProcessNamespaces = true; p.shouldResolveExternalEntities = false; p.delegate = r
        guard p.parse(), !r.odd else { throw no("The list of versions could not be read.") }
        guard r.apps.contains(app) else { throw no("The list of versions is for another app.") }
        let newest = r.items.filter { UpdateBuild.number($0.build) != nil && $0.length > 0 && $0.length <= mostBytes && source.allows(URL(string: $0.url)) && runs($0.minimumSystem, on: system) }
            .max { UpdateBuild.isNewer($1.build, than: $0.build) }
        if source.mlDSA65Key != nil, let newest {
            guard let text = newest.mlDSA65Signature, Data(base64Encoded: text)?.count == 3309 else {
                throw no("The signature of the list of versions is wrong.")
            }
        }
        return newest
    }
    static func runs(_ least: String?, on v: OperatingSystemVersion) -> Bool {
        guard let least else { return true }; let p = least.split(separator: ".").map { Int($0) }
        guard !p.isEmpty, p.count <= 3, p.allSatisfy({ $0 != nil }) else { return false }
        let a = p.map { $0! } + Array(repeating: 0, count: 3 - p.count), b = [v.majorVersion, v.minorVersion, v.patchVersion]
        return !b.lexicographicallyPrecedes(a)
    }

    private final class Reader: NSObject, XMLParserDelegate {
        static let sparkle = "http://www.andymatuschak.org/xml-namespaces/sparkle", ours = "urn:agentbar:feed:1"
        var items: [UpdateItem] = [], apps: Set<String> = [], odd = false
        private var item: UpdateItem?, words = "", isPlain = true, depth = 0, readingVersion = false
        func parser(_ p: XMLParser, didStartElement name: String, namespaceURI ns: String?, qualifiedName q: String?, attributes a: [String: String] = [:]) {
            words = ""; depth += 1; readingVersion = name == "shortVersionString" && ns == Self.sparkle
            if name == "item", ns?.isEmpty != false { item = UpdateItem(build: "", version: "", url: "", length: 0, signature: ""); isPlain = true }
            // Files inside other elements are the small steps from one version to the next, which we do not use.
            if name == "enclosure", item != nil, depth == 4 {
                item!.url = a["url"] ?? ""
                item!.length = a["length"].flatMap { Int64($0) } ?? 0
                item!.signature = a["sparkle:edSignature"] ?? ""
                item!.mlDSA65Signature = a["agentbar:mlDSA65Signature"]
            }
        }
        func parser(_ p: XMLParser, foundCharacters s: String) { if readingVersion || words.utf8.count < 20_000 { words += s } }
        func parser(_ p: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) { odd = true; p.abortParsing() }
        func parser(_ p: XMLParser, didEndElement name: String, namespaceURI ns: String?, qualifiedName q: String?) {
            let t = words.trimmingCharacters(in: .whitespacesAndNewlines); words = ""; depth -= 1; readingVersion = false
            switch (name, ns) {
            case ("bundleIdentifier", Self.sparkle) where item == nil: apps.insert(t)
            case ("version", Self.sparkle): item?.build = t
            // Compared with CFBundleShortVersionString. Only shorten it when showing it.
            case ("shortVersionString", Self.sparkle): item?.version = Text.safe(t, max: .max)
            case ("minimumSystemVersion", Self.sparkle): item?.minimumSystem = t
            case ("channel", Self.sparkle): isPlain = false       // a trial version, not for everybody
            case ("pubDate", _): item?.published = UpdateFeed.date(t)
            case ("agents", Self.ours): if item != nil { item!.agents = (item!.agents + t.split(whereSeparator: \.isNewline).map { Text.safe($0.trimmingCharacters(in: .whitespaces), max: 200) }.filter { !$0.isEmpty }).prefix(8).map { $0 } }
            case ("item", _): if let i = item, isPlain { items.append(i) }; item = nil
            default: break
            }
        }
    }
    static func date(_ s: String) -> Date? { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"; return f.date(from: s) }
}

/// What became of one Mac.
public enum UpdateResult: String, Codable, Sendable, CaseIterable { case updated, current, away, waiting, putBack = "put_back", refused, unfinished
    public var isOver: Bool { self != .waiting }
}
/// Why, in one word that stays the same.
public enum UpdateReason: String, Codable, Sendable, CaseIterable {
    case owner                                                   // waits for the person's click
    case switching                                               // the installer is at work there now
    case saving, syncing, moving, carrying, hold, busy           // waits for the end of it
    case agentsOff = "agents_off"                                // that Mac does not let agents install
    case lower, signature, team, notChecked = "not_checked", feed, offline, cutOff = "cut_off", space, oldSystem = "old_macos", signedOut = "signed_out", loginItems = "login_items", noAnswer = "no_answer", putBackBefore = "put_back_before", other
}
public struct UpdateBusy: Codable, Sendable, Equatable { public var reason: UpdateReason; public var what: String?, until: Date?
    public init(_ reason: UpdateReason, what: String? = nil, until: Date? = nil) { self.reason = reason; self.what = what; self.until = until } }
public struct UpdateMac: Codable, Sendable, Equatable, Identifiable {
    public var id: String, title: String, result: UpdateResult, reason: UpdateReason?, from: String?, to: String?, at: Date
    /// Not over, and not waiting for a person's click.
    public var isGoing: Bool { result == .waiting && reason != .owner }
    public init(id: String, title: String, result: UpdateResult = .waiting, reason: UpdateReason? = nil, from: String? = nil, to: String? = nil, at: Date = Date()) { self.id = id; self.title = title; self.result = result; self.reason = reason; self.from = from; self.to = to; self.at = at }
}
/// One request to install, for one Mac or several.
public struct UpdateJob: Codable, Sendable, Equatable, Identifiable {
    public var id: String, by: String, owner: Bool, at: Date, build: String, version: String, macs: [UpdateMac]
    public init(id: String, by: String, owner: Bool, at: Date = Date(), build: String, version: String, macs: [UpdateMac]) { self.id = id; self.by = by; self.owner = owner; self.at = at; self.build = build; self.version = version; self.macs = macs }
    /// A request can gain another Mac later. Approval belongs only to the rows that were approved.
    /// An older job without this information must ask again before unattended work.
    package enum Approval: String, Codable, Sendable { case person, agent, automatic }
    package var approvals: [String: Approval]?
    package func approval(for mac: String) -> Approval? { approvals?[mac] }
    public var isOver: Bool { macs.allSatisfy(\.result.isOver) }
    /// Something is being done, though another Mac in it may still wait for a click.
    public var isGoing: Bool { macs.contains(where: \.isGoing) }
    public var waitsForOwner: Bool { macs.contains { $0.reason == .owner } }
}
public struct UpdateChoices: Codable, Sendable, Equatable {
    public var check: Bool?, auto: Bool?, agents: Bool?
    public init(check: Bool? = nil, auto: Bool? = nil, agents: Bool? = nil) { self.check = check; self.auto = auto; self.agents = agents }
}
/// Which version runs on a Mac, and what it knows of newer ones.
public struct UpdateGlance: Codable, Sendable, Equatable {
    public var build: String                  // of the helper that answers, which is not always the app beside it
    public var version: String
    public var hasSource: Bool                // false: this app has no address for new versions, so nothing below is ever filled in
    public var check = true, auto = false, agents = false
    public var checkedAt: Date?, failed: UpdateReason?, newest: UpdateItem?, busy: [UpdateBusy] = [], job: UpdateJob?
    public init(build: String, version: String, hasSource: Bool) { self.build = build; self.version = version; self.hasSource = hasSource }
    public var isBehind: Bool { UpdateBuild.isNewer(newest?.build, than: build) }
}
