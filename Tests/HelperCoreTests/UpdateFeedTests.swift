import CryptoKit
import Foundation
import Testing
@testable import HelperCore

struct UpdateFeedTests {
    private let key = Curve25519.Signing.PrivateKey(), app = "com.agenthelper.app", v26 = OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0)
    private var pub: String { key.publicKey.rawRepresentation.base64EncodedString() }
    private func source(_ feed: String = "https://github.com/made/up/releases/latest/download/appcast.xml") -> UpdateSource? { UpdateSource(["SUFeedURL": feed, "SUPublicEDKey": pub]) }
    private func item(_ build: String, _ version: String = "1.2", url: String = "https://github.com/made/up/releases/download/v1/a.zip", more: String = "") -> String {
        "<item><title>\(version)</title><pubDate>Sun, 27 Dec 2026 12:00:00 +0000</pubDate><sparkle:version>\(build)</sparkle:version><sparkle:shortVersionString>\(version)</sparkle:shortVersionString>\(more)<enclosure url=\"\(url)\" length=\"1000\" type=\"application/octet-stream\" sparkle:edSignature=\"c2ln\"/></item>"
    }
    private func feed(_ items: String, app: String? = nil, by k: Curve25519.Signing.PrivateKey? = nil, head: String = "") -> Data {
        let body = Data("<?xml version=\"1.0\"?>\(head)<rss version=\"2.0\" xmlns:sparkle=\"http://www.andymatuschak.org/xml-namespaces/sparkle\" xmlns:agentbar=\"urn:agentbar:feed:1\"><channel><title>A</title><sparkle:bundleIdentifier>\(app ?? self.app)</sparkle:bundleIdentifier>\(items)</channel></rss>\n".utf8)
        let s = try! (k ?? key).signature(for: body).base64EncodedString(); return body + Data("<!-- sparkle-signatures:\nedSignature: \(s)\nlength: \(body.count)\n-->\n".utf8)
    }
    private func newest(_ d: Data) throws -> UpdateItem? { try UpdateFeed.newest(d, source: #require(source()), app: app, system: v26) }

    @Test func onlyTheTwoHandoverActionsAreAppOnly() {
        #expect(AccessTable.need("update") == .agent(.read))
        for action in ["check", "status", "install", "stop"] {
            let level: AgentAccess = ["check", "status"].contains(action) ? .read : .tasks
            #expect(AccessTable.need("update", ["action": .string(action)]) == .agent(level))
        }
        for action in ["ready", "begun", " ready ", "begun\n"] {
            let args: [String: JSONValue] = ["action": .string(action)]
            #expect(AccessTable.rule("update", args) == .appOnly)
            #expect(AccessTable.need("update", args) == nil)
        }
        #expect(AccessTable.need("uninstall") == .person)
    }

    @Test func withoutAnAddressOrAKeyThereIsNoSource() {
        for i: [String: Any]? in [nil, [:], ["SUFeedURL": "", "SUPublicEDKey": pub], ["SUFeedURL": "https://github.com/a/b", "SUPublicEDKey": ""], ["SUFeedURL": "http://github.com/a/b", "SUPublicEDKey": pub], ["SUFeedURL": "http://127.0.0.1.example.com/f", "SUPublicEDKey": pub], ["SUFeedURL": "https://me@github.com/f", "SUPublicEDKey": pub], ["SUFeedURL": "file:///f", "SUPublicEDKey": pub]] { #expect(UpdateSource(i) == nil, "\(i ?? [:])") }
        #expect(source()?.isTest == false); #expect(source("http://127.0.0.1:8123/appcast.xml")?.isTest == true)
    }
    @Test func onlyTheFeedsOwnSiteIsAllowed() throws {
        let s = try #require(source())
        for u in ["https://github.com/x.zip", "https://objects.githubusercontent.com/x", "https://release-assets.githubusercontent.com/x"] { #expect(s.allows(URL(string: u)), "\(u)") }
        for u in ["http://github.com/x", "https://github.com.evil.example/x", "https://evilgithubusercontent.com/x", "https://github.com:8443/x", "https://a@github.com/x", "file:///x", "http://127.0.0.1/x"] { #expect(!s.allows(URL(string: u)), "\(u)") }
        let t = try #require(source("http://127.0.0.1:8123/f")); #expect(t.allows(URL(string: "http://127.0.0.1:8123/a.zip"))); #expect(!t.allows(URL(string: "http://127.0.0.1:9/a.zip"))); #expect(!t.allows(URL(string: "https://github.com/a.zip")))
        // Another site has no file store of its own.
        let o = try #require(source("https://example.com/f")); #expect(!o.allows(URL(string: "https://x.githubusercontent.com/a")))
    }
    @Test func theNewestSignedVersionIsFoundWithItsLinesForAgents() throws {
        let longVersion = "1234567890.1234567890.1"
        #expect(try newest(feed(item("202612271200", longVersion)))?.version == longVersion)
        let i = try #require(try newest(feed(item("202612270900") + item("202612271200", "1.3", more: "<sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion><agentbar:agents>MacAgentHelper update is new.\n\n  show has a field more.  </agentbar:agents>") + item("202612271000"))))
        #expect(i.build == "202612271200" && i.version == "1.3" && i.length == 1000 && i.signature == "c2ln" && i.published != nil); #expect(i.agents == ["MacAgentHelper update is new.", "show has a field more."])
    }
    @Test func whatThisMacCannotUseIsLeftOut() throws {
        #expect(try newest(feed(item("202612271200", more: "<sparkle:minimumSystemVersion>27.1</sparkle:minimumSystemVersion>"))) == nil)
        #expect(try newest(feed(item("202612271200", more: "<sparkle:channel>beta</sparkle:channel>"))) == nil)
        #expect(try newest(feed(item("202612271200", url: "https://evil.example/a.zip"))) == nil); #expect(try newest(feed(item("12a"))) == nil); #expect(try newest(feed("")) == nil)
        // A small step from an older version is not the whole app.
        let small = "<item><sparkle:version>202612271200</sparkle:version><sparkle:deltas><enclosure url=\"https://github.com/d\" length=\"9\" sparkle:edSignature=\"c2ln\"/></sparkle:deltas></item>"; #expect(try newest(feed(small)) == nil)
    }
    @Test func aWrongFeedIsNeverRead() throws {
        let good = feed(item("202612271200")), text = String(decoding: good, as: UTF8.self)
        #expect(throws: Failure.self) { try newest(feed(item("202612271200"), by: .init())) }                                    // another key
        #expect(throws: Failure.self) { try newest(Data(text.replacingOccurrences(of: "202612271200", with: "202612271201").utf8)) }  // changed after it was signed
        #expect(throws: Failure.self) { try newest(Data(text.components(separatedBy: "<!-- sparkle")[0].utf8)) }                 // not signed
        #expect(throws: Failure.self) { try newest(good + Data("<item/>".utf8)) }                                               // something after the signature
        #expect(throws: Failure.self) { try newest(feed(item("202612271200"), app: "com.example.other")) }
        #expect(throws: Failure.self) { try newest(feed("&x;", head: "<!DOCTYPE rss [<!ENTITY x \"y\">]>")) }
        #expect(throws: Failure.self) { try newest(Data(count: UpdateFeed.cap + 1)) }; #expect(throws: Failure.self) { try newest(Data()) }
        #expect(throws: Failure.self) { try newest(good.dropLast(40)) }
    }
    @Test func buildsAreComparedAsNumbers() {
        #expect(UpdateBuild.isNewer("202612271200", than: "202612271159")); #expect(!UpdateBuild.isNewer("202612271200", than: "202612271200")); #expect(UpdateBuild.isNewer("10", than: "9"))
        for bad in ["", "1.2", "-1", "１", "abc", "9999999999999999999"] { #expect(!UpdateBuild.isNewer(bad, than: "1"), "\(bad)") }; #expect(!UpdateBuild.isNewer(nil, than: "1")); #expect(!UpdateBuild.isNewer("1", than: nil))
        #expect(UpdateFeed.runs("26", on: v26) && UpdateFeed.runs("25.9.9", on: v26) && !UpdateFeed.runs("26.0.1", on: v26) && !UpdateFeed.runs("x", on: v26))
    }
}
