import Foundation
import HelperCore
import Testing
@testable import UsageKit

struct AllowanceTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func bytes(_ json: String) -> Data { Data(json.utf8) }
    private var at: String { ISO8601DateFormatter().string(from: now) }

    @Test func grokPlanWithRealZeroAndNoSpendEstimate() throws {
        let data = bytes(#"{"status":"ok","plan":"Super","period":"weekly","usedPercent":0,"partialFailure":null,"payAsYouGo":{"mode":"unlimited","usedCents":1050},"resetsAt":"2027-03-01T12:00:00Z"}"#)
        let row = try #require(AllowanceParser.grok(data, now: now))
        #expect(row.title == "Grok Build" && row.plan == "Super")
        #expect(row.windows.count == 1 && row.windows.first?.durationSeconds == 604800)
        #expect(row.windows.first?.usedPercent == 0 && row.windows.first?.resetsAt != nil)
    }

    @Test(arguments: ["true", "false", "null", "-1", "101", "1e999", #""0""#])
    func invalidUsageIsNotZero(_ bad: String) {
        let data = bytes(#"{"status":"ok","usedPercent":\#(bad),"partialFailure":null}"#)
        #expect(AllowanceParser.grok(data, now: now) == nil)
    }

    @Test func refusePartialOrNonPlanAnswers() {
        for json in [#"{"status":"ok","usedPercent":42}"#, #"{"status":"ok","usedPercent":42,"partialFailure":"stale"}"#,
                     #"{"status":"modelEndpoint","usedPercent":42,"partialFailure":null}"#,
                     #"{"status":"ok","usedPercent":42,"partialFailure":null,"resetsAt":"invalid"}"#] {
            #expect(AllowanceParser.grok(bytes(json), now: now) == nil)
        }
    }

    @Test func museHonoursBothPeriodsAndReportedTime() throws {
        let json = #"{"schemaVersion":1,"allowance":{"tier":"Muse Code Max Usage","asOfMs":1799999999000,"window":{"usedPercent":12.75,"windowDurationMins":120,"resetsAtMs":1800000002000},"weekly":{"usedPercent":89}}}"#
        let row = try #require(AllowanceParser.muse(bytes(json), now: now))
        #expect(row.title == "Meta Muse Code" && row.checkedAt == now.addingTimeInterval(-1))
        #expect(row.windows.map(\.usedPercent) == [12.75, 89])
        #expect(row.windows.map(\.durationSeconds) == [7200, 604800])
        #expect(row.isCurrent(row.windows[0], at: now))
        #expect(!row.isCurrent(row.windows[0], at: now.addingTimeInterval(2)))
        #expect(!row.isCurrent(row.windows[1], at: now.addingTimeInterval(1801)))
    }

    @Test func museUnknownAndWeeklyOnly() throws {
        for json in [#"{"schemaVersion":1,"reason":"no_allowance"}"#, #"{"schemaVersion":2,"allowance":{"weekly":{"usedPercent":5}}}"#,
                     #"{"schemaVersion":1,"reason":"no_usage","allowance":{"weekly":{"usedPercent":0}}}"#,
                     #"{"schemaVersion":1,"allowance":{"window":{"usedPercent":33,"windowDurationMins":0}}}"#] {
            #expect(AllowanceParser.muse(bytes(json), now: now) == nil)
        }
        let data = bytes(#"{"schemaVersion":1,"allowance":{"weekly":{"usedPercent":0}}}"#)
        let row = try #require(AllowanceParser.muse(data, now: now))
        #expect(row.windows.map(\.id) == ["weekly"] && row.windows.first?.usedPercent == 0)
    }

    @Test func t3DropsPrivateFieldsAndPreservesMonthlyBreakdown() throws {
        let data = bytes("""
        {"cached":true,"accounts":[
        {"id":"private","email":"private@example.invalid","plan":"private","driver":"cursor","limits":{"checkedAt":"\(at)","windows":[
        {"id":"totalPercentUsed","kind":"monthly","label":"private","usedPercent":62.5,"windowDurationMins":43200},
        {"id":"autoPercentUsed","kind":"monthly","usedPercent":70},
        {"id":"apiPercentUsed","kind":"monthly","usedPercent":32}]}},
        {"id":"private","driver":"cursor","limits":{"checkedAt":"\(at)","windows":[{"kind":"weekly","usedPercent":7}]}},
        {"id":"second","driver":"grok","limits":{"checkedAt":"\(at)","windows":[{"kind":"weekly","usedPercent":0}]}},
        {"driver":"grok","limits":{"checkedAt":"\(at)","windows":[{"kind":"weekly","usedPercent":55}]}},
        {"driver":"codex","limits":{"checkedAt":"\(at)","windows":[{"kind":"weekly","usedPercent":6}]}},
        {"driver":"muse","limits":{"windows":[{"kind":"weekly","usedPercent":38}]}},
        {"driver":"opencode","limits":{"checkedAt":"\(at)","windows":[{"kind":"session","usedPercent":4}]}}],
        "quotaSources":[{"checkedAt":"\(at)","accounts":[{"driver":"githubCopilot","windows":[{"id":"premium_interactions","kind":"monthly","usedPercent":39}]}]}]}
        """)
        let rows = AllowanceParser.t3(data, now: now)
        #expect(rows.map(\.id) == ["grok-1","grok-2","opencode-1","copilot-1"])
        let grok = try #require(rows.first)
        #expect(grok.checkedAt == now && grok.windows.map(\.id) == ["overall", "auto", "api"])
        let text = String(decoding: try JSONEncoder().encode(rows), as: UTF8.self)
        #expect(!text.contains("private") && !text.contains("example.invalid"))
    }

    private func fixture(_ scripts: [String: String]) throws -> AllowanceReader {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".t3/bin"), withIntermediateDirectories: true)
        for (name, script) in scripts {
            let file = home.appendingPathComponent(name)
            try ("#!/bin/sh\nset -eu\n" + script).write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        }
        return AllowanceReader(home: home.path, bins: [home.path], apps: [home.path], cwd: home.path)
    }

    @Test func realProcessesUseOnlyReadOnlyCommands() async throws {
        // Grok Build is read by its own probe now, never here.
        let reader = try fixture(["grok": """
            touch "$HOME/grok-ran"
            if [ "$*" = "--help" ]; then echo '  usage   Show plan'; exit 0; fi
            [ "$*" = "usage --json" ]
            echo '{"status":"ok","usedPercent":33.4,"partialFailure":null}'
            """, "muse": """
            [ "$MUSE_LOGIN" = 0 ] && [ "$MUSE_NO_AUTO_UPDATE" = 1 ] || exit 3
            if [ "$*" = "--help" ]; then echo 'usage   Show plan'; exit 0; fi
            [ "$*" = "usage --json" ]
            echo '{"schemaVersion":1,"allowance":{"weekly":{"usedPercent":90}}}'
            """, ".t3/bin/t3": """
            [ "$*" = "usage limits" ]
            echo '{"cached":true,"accounts":[{"driver":"githubCopilot","limits":{"checkedAt":"\(at)","windows":[{"kind":"monthly","usedPercent":67}]}}]}'
            """])
        defer { try? FileManager.default.removeItem(atPath: reader.home) }
        let rows = await reader.read(now: now)
        // Grok Build, Copilot and Muse Code have probes of their own now (GrokProbeTests, ToolLimitsProbeTests). T3 named no Grok Build account, so nothing is a row here.
        #expect(rows.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: reader.home + "/grok-ran"))
    }

    @Test func olderCLIAndFailedResponsesCannotSendPromptsOrFakeData() async throws {
        let reader = try fixture(["grok": """
            if [ "$*" = "--help" ]; then echo 'Usage: grok [prompt]'; exit 0; fi
            touch "$HOME/unsafe"
            """, "muse": """
            if [ "$*" = "--help" ]; then echo 'usage   Check'; exit 0; fi
            echo '{"schemaVersion":1,"allowance":{"weekly":{"usedPercent":99}}}'
            exit 1
            """])
        defer { try? FileManager.default.removeItem(atPath: reader.home) }
        let rows = await reader.read(now: now)
        #expect(rows.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: reader.home + "/unsafe"))
    }

    @Test func currentCachePreventsASecondProviderRequest() async throws {
        let reader = try fixture(["grok": #"touch "$HOME/extra""#, ".t3/bin/t3": """
            echo '{"cached":true,"accounts":[{"id":"a","driver":"cursor","limits":{"checkedAt":"\(at)","windows":[{"id":"totalPercentUsed","kind":"monthly","usedPercent":27}]}}]}'
            """])
        defer { try? FileManager.default.removeItem(atPath: reader.home) }
        let rows = await reader.read(now: now)
        #expect(rows.count == 1 && rows.first?.source == "t3")
        #expect(!FileManager.default.fileExists(atPath: reader.home + "/extra"))
    }

    @Test func refreshRespectsBackoffAndTheNormalInterval() async {
        let cache = AllowanceCache()
        let row = ProviderAllowance(product: "muse", source: "cli")
        let a = await cache.read(fresh: false, now: now, minutes: 15) { [row] }
        let b = await cache.read(fresh: false, now: now.addingTimeInterval(200), minutes: 15) { [] }
        let c = await cache.read(fresh: true, now: now.addingTimeInterval(29), minutes: 15) { [] }
        let d = await cache.read(fresh: true, now: now.addingTimeInterval(31), minutes: 15) { [] }
        #expect(a == b && b == c && c == [row] && d.isEmpty)
    }
}
