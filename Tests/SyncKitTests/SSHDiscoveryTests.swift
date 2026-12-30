import Foundation
import HelperCore
import Testing
@testable import SyncKit

struct SSHDiscoveryTests {
    @Test func nearbyMacsHaveRoomEvenWithManyAliases() {
        let aliases: [Discovery.Host] = (1...40).map { ("alias-\($0)", "10.0.0.\($0)") }
        let nearby = (1...18).map { "mac-\($0).local." }
        let hosts = Discovery.candidates(aliases: aliases, nearby: nearby, known: [])
        #expect(hosts.count == 24)
        #expect(hosts.prefix(12).allSatisfy { $0.name.hasSuffix(".local") })
        #expect(hosts.suffix(12).map(\.name) == aliases.prefix(12).map(\.name))
        let single = Discovery.candidates(aliases: aliases, nearby: ["Only.local."], known: [])
        #expect(single.first?.name == "only.local")
        #expect(single.count == 24)
        #expect(Discovery.candidates(aliases: [], nearby: nearby, known: []).count == 18)
    }

    @Test func normaliseTargetsPreferConfiguredNamesAndSkipKnownAddresses() {
        let hosts = Discovery.candidates(
            aliases: [("owner", "Mini.local"), ("second", "MINI.LOCAL."), ("office", "10.0.0.4"),
                      ("unsafe", "outside.example"), ("-bad", "192.168.2.2")],
            nearby: ["mini.local.", "MINI.local", "desk.local.", "DESK.LOCAL", "old.local."],
            known: ["old.local", "10.0.0.4"])
        #expect(hosts.map(\.name) == ["owner", "desk.local"])
        #expect(Discovery.names(inConfig: "Host Air air AIR. # spare\nHost * !bad -x mini") == ["Air", "mini"])
        #expect(Discovery.bonjourHost("Studio-2.LOCAL.") == "studio-2.local")
        for bad in ["-o.local.", "a..local.", ".local", "x.local..", "x.local.example", "user@x.local",
                    "x:22.local", "desk name.local", "x.local:22", "public.example", "10.0.0.1"] {
            #expect(Discovery.bonjourHost(bad) == nil)
        }
        for bad in ["10.0.0.999", "10.0..0.1", "10.0.00.1", "10.1.2.-1", "100.128.0.1", "172.32.0.1"] {
            #expect(Discovery.isPrivateAddress(bad) == false)
        }
        for good in ["desk.local", "work.ts.net", "100.64.0.1", "172.31.1.2", "192.168.0.1", "10.0.0.1"] {
            #expect(Discovery.isPrivateAddress(good))
        }
    }

    @Test func groupedByHardwareWithLocalRoutesFirstRegardlessOfReplyOrder() throws {
        let mine = UUID().uuidString, known = UUID().uuidString, peer = UUID().uuidString
        let mini = MacProbe(uuid: peer, name: "Mini", model: "Mac16,10")
        let found: [Discovery.Found] = [
            (3, ("mini.local", "mini.local"), mini),
            (1, ("mine", "mine.local"), MacProbe(uuid: mine.lowercased(), name: "This Mac")),
            (2, ("cable", "192.168.2.7"), mini),
            (4, ("old", "old.local"), MacProbe(uuid: known, name: "Known Mac")),
            (0, ("away", "100.90.0.1"), MacProbe(uuid: peer.lowercased(), name: "Mini"))
        ]
        let list = Discovery.peers(found, excluding: [mine, known], networks: ["192.168.2"])
        #expect(list.count == 1)
        let mac = try #require(list.first)
        #expect(mac.hosts == ["cable", "mini.local", "away"])
        #expect(mac.title == "Mini" && mac.modelCode == "Mac16,10" && mac.syncChats == false)
    }

    @Test func identicalComputerNamesDoNotHideASecondMacOrExposeHardwareIDs() {
        let a = MacProbe(uuid: UUID().uuidString, name: "Studio")
        let b = MacProbe(uuid: UUID().uuidString, name: "Studio")
        let found: [Discovery.Found] = [(0, ("one", "one.local"), a), (1, ("two", "two.local"), b)]
        let list = Discovery.peers(found, excluding: [], networks: [])
        #expect(Set(list.map(\.id)).count == 2)
        #expect(list.allSatisfy { $0.uuid == nil && $0.title == "Studio" })
        #expect(Discovery.peers(Array(found.reversed()), excluding: [], networks: []) == list)
        let other = Discovery.peers(found, excluding: [a.uuid], networks: [], taken: ["studio"])
        #expect(other == list.filter { $0.hosts == ["two"] })
    }

    @Test func failedBrowseFinishesWithoutAResolver() async {
        let search = SSHDiscoveryBrowser()
        let result = await search.collect { false }
        #expect(result.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func cancellationAfterStartAndBeforeRegistrationBothFinish() async {
        let signal = AsyncStream.makeStream(of: Void.self)
        let search = SSHDiscoveryBrowser()
        let task = Task {
            await search.collect { signal.continuation.yield(()); signal.continuation.finish(); return true }
        }
        for await _ in signal.stream { break }
        task.cancel()
        #expect(await task.value.isEmpty)
        let before = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await SSHDiscoveryBrowser().collect { Issue.record("Cancelled browse was started"); return false }
        }
        #expect(await before.value.isEmpty)
    }

    @Test func onlyACompleteMacReplyCanIdentifyAHost() async {
        let link = FakeLink()
        let home = URL(fileURLWithPath: "/synthetic/mini")
        link.add("mini.local", home)
        let valid = await MacProbe.discover("mini.local", link)
        #expect(valid?.uuid == FakeLink.uuid(home))
        link.beforeRun = { _, _ in LinkReply(status: 0, out: "invalid\nMini\n", err: "", timedOut: false) }
        #expect(await MacProbe.discover("mini.local", link) == nil)
        link.beforeRun = { _, _ in LinkReply(status: 0, out: "\(FakeLink.uuid(home))\nMini\n", err: "", timedOut: true) }
        #expect(await MacProbe.discover("mini.local", link) == nil)
        #expect(await MacProbe.discover("-option", link) == nil)
        #expect(link.opened.count == 3)
        #expect(MacProbe.discoveryOptions.contains("BatchMode=yes"))
        #expect(MacProbe.discoveryOptions.contains("IdentityAgent=none"))
    }
}
