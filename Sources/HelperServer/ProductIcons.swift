import Foundation
import ImageIO
import Synchronization
import UniformTypeIdentifiers
import HelperCore

/// Lets one of the owner's Macs show the icon of a product that only another of them has.
enum ProductIcons {
    static let limit = 200_000, every: TimeInterval = 6 * 3600, fresh: TimeInterval = 30 * 86400
    static func png(_ b: Brand) -> Data? { ProductIcon.installed(b).flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }.flatMap(small) }
    /// Decodes and draws it again, so only a plain picture is ever kept, whatever was sent.
    static func clean(_ d: Data) -> Data? { d.count > limit ? nil : CGImageSourceCreateWithData(d as CFData, nil).flatMap(small) }
    private static func small(_ s: CGImageSource) -> Data? {
        for most in [256, 128] {
            let out = NSMutableData()
            guard let i = ProductIcon.picture(s, most: most), let d = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(d, i, nil); if CGImageDestinationFinalize(d), out.length <= limit { return out as Data }
        }
        return nil
    }
    /// The products whose own picture this Mac can give.
    static func here() -> [String] { ProductIcon.own.filter { ProductIcon.installed($0) != nil }.map(\.id) }
    /// Not on this Mac, and not fetched in the last month: a maker may have changed it since.
    static func wanted(now: Date = Date()) -> [Brand] {
        ProductIcon.own.filter { b in ProductIcon.installed(b) == nil && ((try? FileManager.default.attributesOfItem(atPath: ProductIcon.cached(b).path))?[.modificationDate] as? Date).map { now.timeIntervalSince($0) > fresh } ?? true }
    }
    static func keep(_ png: Data, for b: Brand) {
        let u = ProductIcon.cached(b)
        try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? png.write(to: u, options: .atomic)
    }
    /// When each Mac last said what it has. An icon is worth a question a few times a day and no more.
    static let asked = Mutex<[String: Date]>([:])
}

extension Router {
    /// Fetches each icon once from a Mac that has the app.
    func fetchIcons() async {
        var want = ProductIcons.wanted(); guard !want.isEmpty else { return }
        for m in await hub.fleet().macs.dropFirst() where m.state == .live && !want.isEmpty {
            guard ProductIcons.asked.withLock({ $0[m.id].map { Date().timeIntervalSince($0) > ProductIcons.every } ?? true }) else { continue }
            func ask(_ args: [String: JSONValue]) async -> Answer? { try? await s.sync.call(peer: m.id, verb: "icon", args: args, caller: Caller(agent: "agent-helper", pid: getpid(), proof: "process"), timeout: 15) }
            // An older helper reads only the provider and answers with that one picture. It has these three at most.
            guard let a = await ask(["list": .bool(true), "provider": .string("codex")]), a.error == nil || a.error?.code == .notFound else { continue }
            let has = a.data?["brands"].flatMap { v -> Set<String>? in if case .array(let l) = v { Set(l.compactMap(\.string)) } else { nil } }, isOld = has == nil; var isWhole = true
            for b in want where has?.contains(b.id) ?? (Provider(rawValue: b.id) != nil) {
                guard let a = await ask([isOld ? "provider" : "brand": .string(b.id)]) else { if isOld { continue }; isWhole = false; break }   // it went away: the rest waits for the next look
                guard let text = a.data?["png"]?.string, let raw = Data(base64Encoded: text), let png = ProductIcons.clean(raw) else { continue }
                ProductIcons.keep(png, for: b); want.removeAll { $0 == b }
            }
            if isWhole { ProductIcons.asked.withLock { $0[m.id] = Date() } }
        }
    }
}
