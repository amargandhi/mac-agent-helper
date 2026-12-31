import Foundation
import Testing
import HelperCore
@testable import AppUI

/// What the pages of the set-up say and do, without any page: they only draw what is worked out here.
@Suite(.serialized) @MainActor struct SetupFlowTests {
    private static let ssd = "/Volumes/Shuttle/AgentHelper", nas = "/Volumes/Archive/AgentHelper"
    private func store(_ p: SettingsPreview, _ f: (inout FleetSnapshot) -> Void = { _ in }) -> SettingsStore { let m = AppModel.preview(.calm); f(&m.fleet!); return SettingsStore(model: m, preview: p) }
    private func facts(_ p: SettingsPreview? = nil, far: [String: SetupReport]? = nil, _ f: (inout FleetSnapshot) -> Void = { _ in }) throws -> PlacesFacts {
        let s = store(p ?? .three, f); return PlacesFacts(guide: SetupGuide(page: .ask(.history), draft: SetupDraft(), far: far ?? SettingsPreview.far()), store: s, r: try #require(s.report))
    }
    /// The NAS is open on these Macs too.
    private func reach(_ ids: [String], _ f: inout FleetSnapshot) { let nas = f.macs[0].drives.first { $0.kind == .network }!; for i in f.macs.indices where ids.contains(f.macs[i].id) { f.macs[i].drives.append(nas) } }

    @Test func doneAsksOnceAndKeepsTheWayToNotificationsWhenDenied() async {
        for initial in [SystemSettings.Alerts.unknown, .notAsked, .on, .off] {
            let s = store(.first), g = SetupGuide(memory: nil)
            var requests = 0
            s.system.alerts = initial
            s.system.previewRequest = { requests += 1; return .off }
            g.begin(s); g.go(.last)
            let finished = await g.finish(s)
            #expect(requests == (initial == .unknown || initial == .notAsked ? 1 : 0))
            #expect(finished == (initial == .on))
            #expect(g.alertsOff == (initial != .on))
            if initial != .on { #expect(g.page == .done && g.endFailure == nil) }
        }
    }

    @Test func setupSkipsThePromptWhenOffOrDeliveredElsewhere() async throws {
        for elsewhere in [false, true] {
            var preview = SettingsPreview.first
            if elsewhere {
                let i = try #require(preview.report?.fields.firstIndex { $0.id == "notify.target" })
                preview.report?.fields[i].value = "mini"
            }
            let s = store(preview), g = SetupGuide(memory: nil)
            s.system.alerts = .unknown
            s.system.previewRequest = { Issue.record("Unexpected alert request"); return .off }
            g.begin(s); g.go(.last); g.set(s) { $0.alerts = elsewhere }
            #expect(await g.finish(s))
            #expect(!g.alertsOff)
        }
    }

    // MARK: Where the chats go
    /// Choosing a way chooses its first place that can do it, and coming back finds what was chosen there.
    @Test func aWayStartsWithAPlaceThatCanDoIt() throws {
        let f = try facts { reach(["mini", "air"], &$0) }; #expect(!f.keeps && !f.isDecided && f.place != nil)      // shown, and not chosen
        f.pick(.one); #expect(f.keeps && f.isDecided && f.shape == .one && f.place == Self.nas && f.unreached.isEmpty && f.drive?.title == SetupWord.inFolder("UNAS", "AgentHelper"))
        f.pick(.each); #expect(f.place == Self.ssd)      // this Mac's own disk is nearly full
        f.keep(at: "/Volumes/Shuttle/Mine"); f.pick(.one); f.pick(.each); #expect(f.place == "/Volumes/Shuttle/Mine"); f.keepNothing(); #expect(!f.keeps && f.isDecided)
    }
    @Test func aPlaceNothingCanBeWrittenToIsNotChosen() throws {
        for change in [{ $0.readOnly = true }, { $0.freeBytes = 1_000_000 }] as [(inout DriveInfo) -> Void] {
            let f = try facts { for i in $0.macs[0].drives.indices where $0.macs[0].drives[i].kind == .network { change(&$0.macs[0].drives[i]) } }
            f.pick(.one); #expect(f.shape == .one && f.place == nil)
        }
    }
    /// This Mac's own folder when there is room. Room nowhere: still its own folder, shown as too small.
    @Test func itsOwnFolderComesFirstWhenThereIsRoom() throws {
        func kind(_ free: Int64, _ stuck: Bool) throws { let f = try facts { for i in $0.macs[0].drives.indices { $0.macs[0].drives[i].freeBytes = free } }; f.pick(.each); let at = try #require(f.place); #expect(f.spots.first { $0.value == at }?.kind == .internal && f.macs(.each)[0].isStuck == stuck, "\(free)") }
        try kind(900_000_000_000, false); try kind(1_000_000, true)
    }
    /// Only a network drive is a place for every Mac. A folder anywhere else changes nothing.
    @Test func onlyANetworkDriveIsShared() throws {
        let f = try facts(); f.pick(.one); #expect(!f.share(Self.ssd) && !f.share("/Users/me/Documents") && f.place == Self.nas); #expect(f.share("/Volumes/Archive/Mine") && f.place == "/Volumes/Archive/Mine")
        #expect(f.shared.allSatisfy { $0.kind == .network } && f.onlyHere.map(\.title) == ["Work SSD"])
    }
    /// Who will be asked, who cannot, and who has not said: each Mac is in one of them at most.
    @Test func whatStandsInTheWayIsNamed() throws {
        let f = try facts { reach(["mini"], &$0) }; #expect(!f.keeps)      // nothing is chosen yet
        f.pick(.one); #expect(f.willAsk.map(\.id) == ["mini"] && f.unreached.map(\.id) == ["air"]); #expect(f.macs(.one).filter(\.isStuck).map(\.id) == ["air"])
        f.pick(.each); #expect(Set(f.willAsk.map(\.id)) == ["mini", "air"] && f.unreached.isEmpty && !f.macs(.each).contains(where: \.isStuck))
        let silent = try facts(far: [:]); silent.pick(.each); #expect(silent.willAsk.isEmpty && silent.theirs(SettingsPreview.mini) == nil)      // on the list, and it does not answer
    }
    /// One Mac: until a place is chosen its picture stays open.
    @Test func nothingLooksChosenBeforeItIs() throws {
        let f = try facts(.first, far: [:]); #expect(f.others.isEmpty && f.macs(.each).map(\.isOpen) == [true]); f.keep(at: Self.ssd)
        let now = try #require(f.macs(.each).first); #expect(!now.isOpen && now.place == SetupWord.inFolder("Work SSD", "AgentHelper") && now.isMine); f.keepNothing(); #expect(f.macs(.each)[0].isOpen)
    }

    // MARK: The main button
    @Test func theMainButtonInstallsThenGoesOn() {
        let s = store(.first), known = [SettingsPreview.mini, SettingsPreview.air]; func g(_ p: SetupGuide.Page, _ d: SetupDraft = SetupDraft(), _ o: InstallGuide? = nil) -> SetupGuide { SetupGuide(page: p, draft: d, others: o, known: known) }
        #expect(g(.ask(.macs)).move(s) == .install(then: .ask(.history))); var none = SetupDraft(); none.unticked = ["mini", "air"]; #expect(g(.ask(.macs), none).move(s) == .next(.ask(.history)))
        #expect(SetupGuide(page: .ask(.macs), draft: SetupDraft()).move(s) == .next(.ask(.history)))                                    // no other Mac was found
        #expect(g(.ask(.macs), SetupDraft(), InstallGuide(now: "mini")).move(s) == .next(.ask(.history)))                               // it runs, and nobody has to wait for it
        #expect(g(.ask(.history)).move(s) == .next(.ask(.access)) && g(.ask(.access)).move(s) == .next(.last) && g(.last).move(s) == .finish)
        #expect(g(.side(.drive)).move(s) == .wait && g(.far).move(s) == .wait)      // their own buttons lead on
        #expect(g(.done).move(s) == .close(again: false)); #expect(SetupGuide(page: .done, draft: SetupDraft(), failed: [.access: Failure(.peerDown, "No reply.")]).move(s) == .close(again: true))
    }
    @Test func theMainButtonWaitsForAnAgent() {
        func move(_ f: (inout SettingsPreview) -> Void = { _ in }) -> SetupGuide.Move { var p = SettingsPreview.agent; f(&p); return SetupGuide(page: .agent, draft: SetupDraft()).move(store(p)) }
        #expect(move() == .wait); #expect(move { $0.report?.progress = nil } == .wait)                                                    // at work, or not started yet
        #expect(move { $0.report?.progress?.finishedAt = Date() } == .finish && move { $0.report?.progress?.stoppedAt = Date() } == .finish)
        #expect(SetupGuide(page: .agent, draft: SetupDraft()).move(store(.agentFailed)) == .retry); #expect(SetupGuide(page: .agent, draft: SetupDraft()).move(store(.asked)) == .wait)      // it needs an answer first
        #expect(move { $0 = .agentFailed; $0.report?.asked = SettingsPreview.asked.report?.asked } == .wait)
    }

    // MARK: By itself
    /// An agent finished a moment ago and macOS still waits for the person: the window opens on that. Not for an old run, nor when nothing is left.
    @Test func whatAnAgentLeftIsShownFirst() async throws {
        for (ago, blocked, page) in [(30.0, true, SetupGuide.Page.agent), (30, false, .ask(.macs)), (900, true, .ask(.macs))] as [(Double, Bool, SetupGuide.Page)] {
            var report = try #require(SettingsPreview.agent.report); report.progress?.finishedAt = Date().addingTimeInterval(-ago); let mine = report, config = Config(macID: "pro", macTitle: "Pro")
            let path = NSTemporaryDirectory() + "flow\(UUID().uuidString.prefix(6)).s", server = try TinyHelper(path) { q in q.verb == "setup" ? Answer(req: q.id, data: Wire.value(mine)) : q.verb == "config" ? Answer(req: q.id, data: Wire.value(config)) : Answer(req: q.id) }; defer { server.stop() }
            let s = SettingsStore(model: AppModel(socket: path)), g = SetupGuide(memory: nil); s.system.helperBlocked = blocked; s.system.alerts = .on; await g.load(s); #expect(g.page == page, "\(ago) \(blocked)")
        }
    }
    /// Held back by macOS, there is only the switch to show. Once the helper has answered, no longer.
    @Test func theSwitchComesBeforeAnyQuestion() {
        var p = SettingsPreview.first; p.helperBlocked = true; let down = SettingsStore(model: .preview(.down), preview: p)
        #expect(SetupGuide(memory: nil).isHeld(down)); #expect(!SetupGuide(page: .ask(.macs), draft: SetupDraft()).isHeld(down)); #expect(!SetupGuide(memory: nil).isHeld(store(p)))
    }
}
