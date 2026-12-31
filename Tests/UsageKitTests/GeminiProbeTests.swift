import Foundation
import HelperCore
import Testing
@testable import UsageKit

/// Gemini CLI's own files, made up in a temporary home in the shape it writes them. No real sign-in is read.
struct GeminiProbeTests {
    private final class Home {
        let url = FileManager.default.temporaryDirectory.appending(path: "gemini-probe-" + UUID().uuidString)
        deinit { try? FileManager.default.removeItem(at: url) }
        func write(_ name: String, _ text: String) throws {
            let f = url.appending(path: name); try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: f)
        }
        func read() async -> ProbeResult { await GeminiProbe(home: url.path).read(Ask(due: { _ in true })) }
    }
    private static let google = #"{"security":{"auth":{"selectedType":"oauth-personal"}},"general":{"sessionRetention":{"enabled":true}}}"#
    private static let accounts = #"{"active":"made.up@example.com","old":["earlier@example.com"]}"#

    @Test func theGoogleAccountItSignedInWithIsNamed() async throws {
        let h = Home(); try h.write(".gemini/settings.json", Self.google); try h.write(".gemini/google_accounts.json", Self.accounts)
        let r = await h.read()
        guard case .account(let who) = r.signIn else { Issue.record("\(r.signIn)"); return }
        #expect(who.provider == .gemini && who.email == "made.up@example.com" && who.id.hasPrefix("gemini/"))
        guard case .unavailable = r.limits else { Issue.record("\(r.limits)"); return }
    }

    /// Settings written before `security.auth`, and settings with comments in them, which say nothing that can be read.
    @Test func olderOrUnreadableSettingsStillLetTheAccountBeNamed() async throws {
        for settings in [#"{"selectedAuthType":"oauth-personal"}"#, "// mine\n{\"theme\":\"Default\"}", ""] {
            let h = Home(); try h.write(".gemini/google_accounts.json", Self.accounts)
            if !settings.isEmpty { try h.write(".gemini/settings.json", settings) }
            guard case .account(let who) = await h.read().signIn else { Issue.record("settings: \(settings)"); continue }
            #expect(who.email == "made.up@example.com")
        }
    }

    /// An API key or a cloud project works, but no file says whose. The address left from a Google sign-in before is not this one.
    @Test func anotherWayInNamesNoAccount() async throws {
        for way in ["gemini-api-key", "vertex-ai", "compute-default-credentials", "cloud-shell", "gateway"] {
            let h = Home(); try h.write(".gemini/settings.json", #"{"security":{"auth":{"selectedType":"\#(way)"}}}"#); try h.write(".gemini/google_accounts.json", Self.accounts)
            let r = await h.read()
            guard case .unnamed = r.signIn else { Issue.record("\(way): \(r.signIn)"); continue }
            guard case .unavailable = r.limits else { Issue.record("\(way): \(r.limits)"); continue }
        }
    }

    @Test func signedOutOrNeverSetUp() async throws {
        // Signed out: Gemini CLI keeps the list and empties `active`.
        let out = Home(); try out.write(".gemini/settings.json", Self.google); try out.write(".gemini/google_accounts.json", #"{"active":null,"old":["made.up@example.com"]}"#)
        guard case .signedOut(_, let shown) = await out.read().signIn else { Issue.record("signed out"); return }
        #expect(shown)
        let never = Home(); try never.write(".gemini/antigravity/brain/x/a.txt", "")
        let r = await never.read()
        guard case .signedOut(let why, let shownNever) = r.signIn, case .notAsked = r.limits else { Issue.record("never: \(r.signIn)"); return }
        #expect(!shownNever && why == GeminiWords.notSetUp)
        // Something that is no address is none.
        let odd = Home(); try odd.write(".gemini/google_accounts.json", #"{"active":"not an address","old":[]}"#)
        guard case .signedOut = await odd.read().signIn else { Issue.record("odd"); return }
    }

    /// Run in Gemini CLI's sandbox, its files are under ~/.cache.
    @Test func theSandboxsAccountsAreReadWhenTheUsualOnesAreMissing() async throws {
        let h = Home(); try h.write(".cache/.gemini/google_accounts.json", Self.accounts)
        guard case .account(let who) = await h.read().signIn else { Issue.record("sandbox"); return }
        #expect(who.email == "made.up@example.com")
    }

    @Test func theMarkChangesWithTheAccountsFile() throws {
        let h = Home(); try h.write(".gemini/google_accounts.json", Self.accounts)
        let probe = GeminiProbe(home: h.url.path), before = probe.mark
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: h.url.appending(path: ".gemini/google_accounts.json").path)
        #expect(probe.mark != before)
    }

    /// Antigravity shares ~/.gemini, so only Gemini CLI's own files make it worth asking.
    @Test func aProbeOnlyWhereGeminiCLIHasBeen() throws {
        let config = Config(macID: "test", macTitle: "Test")
        let tools = ProviderProbes.Tools(find: { _ in nil }, google: { GoogleProbe(tools: [], app: false, proxy: $0) })
        let none = Home(); try none.write(".gemini/antigravity/brain/x/a.txt", "")
        #expect(ProviderProbes.probes(SignInFolders(home: none.url.path, extraClaude: []), config, tools: tools).allSatisfy { $0.provider != .gemini })
        for name in [".gemini/settings.json", ".gemini/google_accounts.json", ".gemini/tmp/orchard/chats/session-a.jsonl", ".cache/.gemini/tmp/orchard/chats/session-a.jsonl"] {
            let h = Home(); try h.write(name, "{}")
            let found = ProviderProbes.probes(SignInFolders(home: h.url.path, extraClaude: []), config, tools: tools).filter { $0.provider == .gemini }
            #expect(found.map(\.slot) == ["gemini:default"], "\(name)")
        }
    }
}
