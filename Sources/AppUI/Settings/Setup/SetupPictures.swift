import SwiftUI
import HelperCore

extension AppRoots {
    /// Every page of the set-up and every state a person can meet, from made-up data. Nothing here installs, saves or asks macOS anything.
    static var setupPictures: [(name: String, size: CGSize, view: AnyView)] {
        typealias Picture = (name: String, size: CGSize, view: AnyView)
        let step = setupSize, least = setupLeast, ssd = "/Volumes/Shuttle/AgentHelper", nas = "/Volumes/Archive/AgentHelper", own = "/Users/me/Library/AgentHelper/AgentHistory"
        func setup(_ g: SetupGuide.Page, _ p: SettingsPreview? = nil, _ m: AppModel? = nil, change: (inout SetupDraft) -> Void = { _ in }, saved: [SetupStep] = [], failed: [SetupStep: Failure] = [:], others: InstallGuide? = nil, isAgain: Bool = false, far: [String: SetupReport] = [:], asked: [String: Bool] = [:], blank: Bool = false, isOpening: Bool = false, end: Bool = false, there: Bool = false) -> AnyView {
            let p = p ?? .first, m = m ?? model(.firstRun), s = SettingsStore(model: m, preview: p); var d = SetupDraft(); change(&d)
            if blank { return AnyView(SetupRoot(store: s, guide: SetupGuide(memory: nil))) }
            return AnyView(SetupRoot(store: s, guide: SetupGuide(page: g, draft: d, saved: saved, failed: failed, others: others ?? InstallGuide(), known: isAgain ? [] : s.newMacs ?? [], isAgain: isAgain, far: far, asked: asked, isOpening: isOpening), isEnding: end, isThere: there))
        }
        func e(_ s: InstallStage, _ st: InstallEvent.State, _ f: InstallFailure? = nil) -> InstallRun.Update { .stage(InstallEvent(stage: s, state: st, seconds: 1, text: "", failure: f)) }
        let going = InstallProgress([e(.check, .done), e(.copy, .done), e(.switch, .running)])
        let waits = InstallProgress([e(.check, .done), e(.copy, .done), e(.switch, .done), e(.start, .failed, InstallFailure(reason: .loginItems, message: "Not started.", fix: "")), .ended(InstallResult(outcome: .waiting, seconds: 9))])
        let heldUpdate = InstallProgress([e(.check, .done), e(.copy, .failed, InstallFailure(reason: .loginItems, message: "Not started.", fix: "")), .ended(InstallResult(outcome: .unchanged, seconds: 2))])
        let full = InstallProgress([e(.check, .failed, InstallFailure(reason: .space, message: "Not enough space.", fix: "Free some space.")), .ended(InstallResult(outcome: .unchanged, seconds: 2))])
        var done = InstallProgress([.ended(InstallResult(outcome: .installed, from: nil, to: "1.1", seconds: 9))]); done.isListed = true
        let bad = InstallProgress([e(.connect, .failed, InstallFailure(reason: .unreachable, message: "“Air” didn’t reply.", fix: "Turn on Remote Login on it."))]), sending = InstallProgress([e(.connect, .done), e(.send, .running)])
        // How many Macs there are, and what they are called.
        let mini = SettingsPreview.mini, air = SettingsPreview.air, studio = PeerSpec(id: "studio", title: "Studio", hosts: ["studio.local"], modelCode: "Mac16,9"), iMac = PeerSpec(id: "imac", title: "iMac", hosts: ["imac.local"], modelCode: "Mac16,3")
        let long = [PeerSpec(id: "mini", title: "The Mac mini behind the living room television", hosts: ["mini.local"]), PeerSpec(id: "air", title: "Grandmother’s old MacBook Air", hosts: ["air.local"])]
        func found(_ all: [PeerSpec]?) -> SettingsPreview { var p = SettingsPreview.first; p.found = all; return p }
        func listed(_ all: [PeerSpec]) -> SettingsPreview { var p = SettingsPreview.three; p.config?.peers = all; return p }
        /// These Macs, live, and which of them have the network drive open.
        func fleet(_ all: [PeerSpec], nas by: [String]) -> AppModel {
            let m = model(.calm); guard let d = m.me?.drives.first(where: { $0.kind == .network }) else { return m }
            for p in all where !m.fleet!.macs.contains(where: { $0.id == p.id }) { m.fleet!.macs.append(MacSnapshot(id: p.id, title: p.title, model: p.id == "studio" ? "Mac Studio" : "iMac")); m.fleet!.macs[m.fleet!.macs.count - 1].modelCode = p.modelCode }
            let me = m.fleet!.me; m.fleet!.macs.removeAll { x in x.id != me && !all.contains { $0.id == x.id } }
            for i in m.fleet!.macs.indices { if let p = all.first(where: { $0.id == m.fleet!.macs[i].id }) { m.fleet!.macs[i].title = p.title }; if by.contains(m.fleet!.macs[i].id) { m.fleet!.macs[i].drives.append(d) } }
            return m
        }
        let two = [mini], three = [mini, air], five = [mini, air, studio, iMac]
        func far(_ all: [PeerSpec]) -> [String: SetupReport] { SettingsPreview.far(all.map(\.id)) }
        func together(_ d: inout SetupDraft) { d.keeps = true; d.shape = .one; d.shared = nas }
        func apart(_ d: inout SetupDraft) { d.keeps = true; d.shape = .each; d.place = ssd }
        let alone = found(nil)
        var blocked = alone; blocked.helperBlocked = true
        let tight = model(.calm); for i in tight.fleet!.macs[0].drives.indices { tight.fleet!.macs[0].drives[i].freeBytes = 16_000_000_000 }
        /// No network drive anywhere.
        var noNAS = SettingsPreview.three; if let i = noNAS.report?.fields.firstIndex(where: { $0.id == "history.place" }) { noNAS.report!.fields[i].choices?.removeAll { $0.note?.hasPrefix("network") == true } }
        let bare = fleet(three, nas: []); for i in bare.fleet!.macs.indices { bare.fleet!.macs[i].drives.removeAll { $0.kind == .network } }
        // What another Mac's app asks this one.
        func asks(_ f: [SetupChange.Part]) -> SettingsPreview { var p = SettingsPreview.first; p.found = nil; p.report?.asked = SetupRequest(by: "owner", run: nil, fields: f, same: [], each: true, from: "pro"); return p }
        let about: [SetupChange.Part] = [.init("history.on", before: false, after: true), .init("history.every_h", before: 24, after: 6)]
        // An agent's run that is over, with something macOS leaves to the person.
        var left = SettingsPreview.agent; left.report?.progress?.finishedAt = Date(); left.report?.progress?.left = []; left.alerts = .notAsked; if let i = left.report?.fields.firstIndex(where: { $0.id == "notify.on" }) { left.report!.fields[i].value = true }
        var stopped = SettingsPreview.agent; stopped.report?.progress?.stoppedAt = Date(); stopped.report?.progress?.left = []

        let first: [Picture] = [
            ("setup-1-hello", step, AnyView(Welcome(need: .install))), ("setup-1-hello-small", least, AnyView(Welcome(need: .install))), ("setup-1-hello-agent", step, AnyView(Welcome(need: .install, asksAgent: true))), ("setup-1-update", step, AnyView(Welcome(need: .update(from: "1.0", to: "1.1")))),
            ("setup-1-installing", step, AnyView(Welcome(need: .install, run: going, isRunning: true))), ("setup-1-install-failed", step, AnyView(Welcome(need: .install, run: full))), ("setup-1-install-held", step, AnyView(Welcome(need: .install, run: waits))), ("setup-1-update-held", step, AnyView(Welcome(need: .update(from: "1.0", to: "1.1"), run: heldUpdate))),
            ("setup-1-repair", step, AnyView(Welcome(need: .repair))), ("setup-1-same", step, AnyView(Welcome(need: .same))), ("setup-1-older", step, AnyView(Welcome(need: .older(installed: "1.2")))),
            ("setup-2-held", step, setup(.ask(.macs), blocked, model(.down), blank: true)), ("setup-2-down", step, setup(.ask(.macs), alone, model(.down), blank: true)),
        ]
        let macs: [Picture] = [
            ("setup-3-macs-before", step, setup(.ask(.macs), alone)), ("setup-3-macs-none", step, setup(.ask(.macs), found([]))), ("setup-3-macs-two", step, setup(.ask(.macs), found(two))), ("setup-3-macs-three", step, setup(.ask(.macs), found(three))), ("setup-3-macs-five", step, setup(.ask(.macs), found(five))), ("setup-3-macs-five-small", least, setup(.ask(.macs), found(five))),
            ("setup-3-macs-long", step, setup(.ask(.macs), found(long))), ("setup-3-macs-unticked", step, setup(.ask(.macs), found(three), change: { $0.unticked = ["mini", "air"] })),
            ("setup-3-macs-installing", step, setup(.ask(.macs), found(three), others: InstallGuide(runs: ["mini": done, "air": sending], now: "air"))), ("setup-3-macs-switch", step, setup(.ask(.macs), found(three), others: InstallGuide(runs: ["mini": done, "air": waits]))), ("setup-3-macs-failed", step, setup(.ask(.macs), found(three), others: InstallGuide(runs: ["mini": done, "air": bad]))),
            ("setup-3-net", step, setup(.side(.net), alone)), ("setup-3-none", step, setup(.side(.none), found([]))),
        ]
        let copies: [Picture] = [
            ("setup-4-one", step, setup(.ask(.history), alone, model(.calm))), ("setup-4-one-nas", step, setup(.ask(.history), alone, model(.calm), change: { $0.keeps = true; $0.shape = .each; $0.place = nas })), ("setup-4-one-ssd", step, setup(.ask(.history), alone, model(.calm), change: apart)), ("setup-4-one-asked", step, setup(.ask(.history), alone, model(.calm), change: { apart(&$0); $0.everyHours = 0 })), ("setup-4-one-full", step, setup(.ask(.history), alone, tight, change: apart)), ("setup-4-one-gone", step, setup(.ask(.history), alone, model(.calm), change: { apart(&$0); $0.place = "/Volumes/Old drive/AgentHelper" })),
            ("setup-4-two", step, setup(.ask(.history), listed(two), fleet(two, nas: ["mini"]), far: far(two))), ("setup-4-three", step, setup(.ask(.history), listed(three), fleet(three, nas: ["mini", "air"]), far: far(three))), ("setup-4-three-small", least, setup(.ask(.history), listed(three), fleet(three, nas: ["mini", "air"]), far: far(three))), ("setup-4-three-each", step, setup(.ask(.history), listed(three), fleet(three, nas: ["mini"]), change: { apart(&$0); $0.far["mini"] = "/Volumes/Archive/AgentHistory" }, far: far(three))),
            ("setup-4-three-unreached", step, setup(.ask(.history), listed(three), fleet(three, nas: ["mini"]), change: together, far: far(three))), ("setup-4-three-away", step, setup(.ask(.history), listed(three), fleet(three, nas: ["mini"]), change: apart, far: far(two))), ("setup-4-three-noNAS", step, setup(.ask(.history), noNAS, bare, change: { $0.keeps = true; $0.shape = .one }, far: far(three))),
            ("setup-4-three-installing", step, setup(.ask(.history), found(three), model(.calm), change: together, others: InstallGuide(runs: ["mini": going], now: "mini"))), ("setup-4-five", step, setup(.ask(.history), listed(five), fleet(five, nas: five.map(\.id)), far: far(five))), ("setup-4-five-each", step, setup(.ask(.history), listed(five), fleet(five, nas: []), change: apart, far: far(five))), ("setup-4-five-each-small", least, setup(.ask(.history), listed(five), fleet(five, nas: []), change: apart, far: far(five))),
            ("setup-4-long", step, setup(.ask(.history), listed(long), fleet(long, nas: []), change: apart, far: far(long))),
            ("setup-4-pick", step, setup(.side(.pick(.mine)), alone, model(.calm))), ("setup-4-pick-full", step, setup(.side(.pick(.mine)), alone, tight, change: apart)), ("setup-4-pick-all", step, setup(.side(.pick(.all)), listed(three), fleet(three, nas: ["mini", "air"]), far: far(three))), ("setup-4-pick-all-small", least, setup(.side(.pick(.all)), listed(three), fleet(three, nas: ["mini", "air"]), far: far(three))), ("setup-4-pick-far", step, setup(.side(.pick(.mac("mini"))), listed(three), fleet(three, nas: ["mini"]), change: apart, far: far(three))),
            ("setup-4-gone", step, setup(.side(.off), alone, model(.calm))), ("setup-4-drive", step, setup(.side(.drive), alone, model(.calm), change: apart)), ("setup-4-drive-asking", step, setup(.side(.drive), alone, model(.calm), change: apart, isOpening: true)), ("setup-4-drive-refused", step, setup(.side(.refused), alone, model(.calm), change: apart)),
        ]
        let rest: [Picture] = [
            ("setup-5-agents", step, setup(.ask(.access), listed(three), fleet(three, nas: ["mini", "air"]), change: together, far: far(three))), ("setup-5-agents-manage", step, setup(.ask(.access), alone, model(.calm), change: { apart(&$0); $0.level = "manage" })), ("setup-5-agents-small", least, setup(.ask(.access), alone, model(.calm), change: apart)), ("setup-5-upgraded", step, setup(.ask(.access), .upgraded)),
            ("setup-6-last", step, setup(.last, alone, model(.calm), change: { $0.keeps = true; $0.shape = .each; $0.place = own })), ("setup-6-last-not-saving", step, setup(.last, alone, model(.calm), change: { $0.keeps = false; $0.login = false })), ("setup-6-last-three", step, setup(.last, listed(three), fleet(three, nas: ["mini", "air"]), change: together, far: far(three))),
            ("setup-6-last-most", step, setup(.last, listed(three), fleet(three, nas: ["mini"]), change: together, others: InstallGuide(runs: ["studio": waits]), far: far(three))), ("setup-6-last-most-small", least, setup(.last, listed(three), fleet(three, nas: ["mini"]), change: together, far: far(three))),
            ("setup-7-end", step, setup(.last, listed(three), fleet(three, nas: ["mini", "air"]), change: together, far: far(three), end: true)), ("setup-7-end-not-saving", step, setup(.last, alone, model(.calm), change: { $0.keeps = false }, end: true)), ("setup-7-end-there", step, setup(.last, alone, model(.calm), change: together, end: true, there: true)),
            ("setup-7-partly", step, setup(.done, saved: [.history], failed: [.access: Failure(.failed, SettingsWords.noReply)], others: InstallGuide(runs: ["mini": done, "air": bad]), asked: ["mini": true])), ("setup-7-asks", step, setup(.done, listed(three), saved: [.history], asked: ["mini": true, "air": false])),
            ("setup-8-far", step, setup(.far, asks(about + [.init("history.place", before: nil, after: .string(nas))]), model(.calm))), ("setup-8-far-own", step, setup(.far, asks(about + [.init("history.place", before: nil, after: .string(own))]), model(.calm))), ("setup-8-far-list", step, setup(.far, asks(about + [.init("updates.auto", before: false, after: true)]), model(.calm))),
            ("setup-agent-waiting", step, setup(.agent)), ("setup-agent-asked", step, setup(.agent, .asked)), ("setup-agent-working", step, setup(.agent, .agent)), ("setup-agent-failed", step, setup(.agent, .agentFailed)), ("setup-agent-left", step, setup(.agent, left)), ("setup-agent-stopped", step, setup(.agent, stopped)),
            ("setup-again-macs", step, setup(.ask(.macs), .agentChose, model(.calm), isAgain: true)), ("setup-again-copies", step, setup(.ask(.history), .agentChose, model(.calm), isAgain: true, far: SettingsPreview.far())), ("setup-again-last", step, setup(.last, .agentChose, model(.calm), isAgain: true, far: SettingsPreview.far())),
        ]
        return first + macs + copies + rest
    }
}
