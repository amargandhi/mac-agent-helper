import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import HelperServer
import HelperCore

@Suite(.serialized) struct ProductIconTests {
    private func png(_ side: Int, noise: Bool = false) -> Data {
        var p = [UInt8](repeating: 255, count: side * side * 4); if noise { for i in p.indices where i % 4 != 3 { p[i] = .random(in: 0...255) } }
        let c = CGContext(data: &p, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!, out = NSMutableData()
        let d = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!; CGImageDestinationAddImage(d, c.makeImage()!, nil); CGImageDestinationFinalize(d); return out as Data
    }
    private func side(_ d: Data) -> Int? { CGImageSourceCreateWithData(d as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }?.width }

    @Test func onlyASmallPlainPictureIsKept() throws {
        #expect(side(try #require(ProductIcons.clean(png(128)))) == 128); #expect(side(try #require(ProductIcons.clean(png(1024)))) == 256)
        for bad in [Data(), Data("<svg onload='x'/>".utf8), png(64).prefix(30), png(512, noise: true)] { #expect(ProductIcons.clean(Data(bad)) == nil) }
        let busy = try #require(ProductIcons.clean(png(200, noise: true))); #expect(busy.count <= ProductIcons.limit)
    }
    /// The Mac that has the apps answers in its own way: this version, or an older one that knows three products and no list.
    @Test(arguments: [false, true]) func anIconThisMacLacksComesFromOneThatHasIt(_ old: Bool) async throws {
        try #require(ProcessInfo.processInfo.environment["AGENTHELPER_HOME"] != nil, "never in the real home")
        let r = try await Rig(); defer { r.done() }; r.w.peers = [MacSnapshot(id: "mini", title: "Mini")]; await r.fill(); ProductIcons.asked.withLock { $0 = [:] }; try? FileManager.default.removeItem(at: Paths.base.appending(path: "icons"))
        let all = ProductIcons.wanted(), theirs = old ? all.filter { Provider(rawValue: $0.id) != nil } : Array(all.prefix(3)), good = png(128).base64EncodedString(), log = Asked()
        r.w.link = { q in
            log.add(q.args)
            if !old, q.args["list"] != nil { return Answer(req: q.id, text: "", data: .object(["brands": .array((theirs.map(\.id) + ["../../evil", "no-such"]).map { .string($0) })])) }
            guard let id = (old ? q.args["provider"] : q.args["brand"])?.string, theirs.contains(where: { $0.id == id }) else { return Router.failed(q.id, Failure(.notFound, "none")) }
            return Answer(req: q.id, text: "", data: .object(["png": .string(!old && id == theirs[2].id ? "bm90IGEgcGljdHVyZQ==" : good)]))
        }
        await r.server.router.fetchIcons(); #expect(!log.all.isEmpty)
        for b in old ? theirs : Array(theirs.prefix(2)) { #expect(FileManager.default.fileExists(atPath: ProductIcon.cached(b).path), "\(b.id)") }
        if !old { #expect(!FileManager.default.fileExists(atPath: ProductIcon.cached(theirs[2]).path), "a damaged one is not kept"); #expect(log.all.count == 4) }
        #expect(!log.all.contains { ["../../evil", "no-such"].contains($0["brand"]?.string) })
        let n = log.all.count; await r.server.router.fetchIcons(); #expect(log.all.count == n, "not asked again so soon")
    }
    @Test func aMacThatGoesAwayIsLeftAloneAndAskedLater() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.peers = [MacSnapshot(id: "mini", title: "Mini")]; await r.fill(); ProductIcons.asked.withLock { $0 = [:] }; let log = Asked()
        r.w.link = { q in log.add(q.args); return Router.failed(q.id, Failure(.failed, "away")) }
        await r.server.router.fetchIcons(); #expect(log.all.count == 1); await r.server.router.fetchIcons(); #expect(log.all.count == 2)
    }
    @Test func theHelperSaysWhatItHasAndRefusesWhatItDoesNotKnow() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        #expect(await r.ask("icon", ["list": true]).data?["brands"] == .array(ProductIcons.here().map { .string($0) }))
        #expect(await r.ask("icon", ["brand": "../../etc"]).error?.code == .usage)
        if let have = ProductIcons.here().first { #expect((await r.ask("icon", ["brand": .string(have)]).data?["png"]?.string).flatMap { Data(base64Encoded: $0) }.flatMap(side) ?? 0 >= 128) }
    }
    private final class Asked: @unchecked Sendable { private let lock = NSLock(); private var n: [[String: JSONValue]] = []; var all: [[String: JSONValue]] { lock.withLock { n } }; func add(_ a: [String: JSONValue]) { lock.withLock { n.append(a) } } }
}
