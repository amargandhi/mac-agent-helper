import AppKit
import Foundation
import Testing
import HelperCore
@testable import AppUI

/// Keep awake through the app's own menus and settings, against a helper that really runs. What macOS holds is the proof: `pmset -g assertions`.
/// Only with a helper made for it, that takes its caller for the app: AWAKE_LIVE_SOCKET=its socket, AWAKE_LIVE_PID=its number. Never the installed one.
private let live = ProcessInfo.processInfo.environment
@MainActor @Suite(.serialized, .enabled(if: live["AWAKE_LIVE_SOCKET"] != nil)) struct AwakeLiveTests {
    let model = AppModel(socket: live["AWAKE_LIVE_SOCKET"] ?? "")

    /// "kind id" of each claim of that helper. What agents at work ask for is left out: it is not from here.
    private func held() async -> Set<String> {
        let pid = "pid \(live["AWAKE_LIVE_PID"] ?? "none")("; let out = await Shell.run("/usr/bin/pmset", ["-g", "assertions"], timeout: 10).out
        return Set(out.split(separator: "\n").filter { $0.contains(pid) && !$0.contains("Automatic") }.map { l in (l.contains("Display") ? "display " : "system ") + (l.split(separator: "\"").dropFirst().first.map(String.init) ?? "") })
    }
    private func until(_ s: Double = 25, _ f: () async -> Bool) async -> Bool { let end = Date() + s; while Date() < end { if await f() { return true }; try? await Task.sleep(for: .milliseconds(100)) }; return false }
    private func press(_ m: NSMenu, _ title: String, sub: String? = nil) throws {
        let i = try #require(m.items.first { $0.title == title }, "no \(title) in \(m.items.map(\.title))"); #expect(i.isEnabled, "\(title)")
        if let sub { return try press(try #require(i.submenu), sub) }; _ = (i.target as? NSObject)?.perform(try #require(i.action))
    }
    private func open() async -> PanelStore { await model.refresh(); let s = PanelStore(model: model); s.willOpen(); return s }
    private func settled(_ s: PanelStore) async { _ = await until { s.actions.busy.isEmpty }; await model.refresh(); s.update(animated: false) }
    private var report: AwakeReport? { model.me?.awake?.report }

    @Test func thePanel() async throws {
        let s = await open(); defer { s.didClose() }; #expect(await held().isEmpty); #expect(report?.mode == .auto)
        // The first line, which is also what the eye does: a while, and its end.
        try press(PanelMenus.awake(s), s.picture.awake.title); #expect(await until { await held().count == 1 }); await settled(s)
        #expect(s.picture.awake.isOn && s.picture.awake.title == PanelWords.endTimer && s.picture.awake.timer != nil, "\(s.picture.awake)"); #expect(s.picture.awakeHeld)
        try press(PanelMenus.awake(s), PanelWords.endTimer); #expect(await until { await held().isEmpty }); await settled(s); #expect(s.picture.awake.title != PanelWords.endTimer)
        // A length, and its own line with End.
        try press(PanelMenus.awake(s), PanelWords.keepAwakeFor, sub: PanelWords.hours(2)); #expect(await until { await held().count == 1 }); await settled(s)
        let r = try #require(report?.reasons.first { $0.kind != "automatic" }); #expect(abs(try #require(r.until).timeIntervalSinceNow - 7200) < 30)
        let line = try #require(PanelMenus.awake(s).items.first { $0.submenu?.items.first?.title == PanelWords.end }); _ = (line.submenu!.items[0].target as? NSObject)?.perform(line.submenu!.items[0].action!); #expect(await until { await held().isEmpty }); await settled(s)
        // Always, Off, Automatic.
        try press(PanelMenus.awake(s), PanelWords.always); #expect(await until { await held().count == 1 }); await settled(s); #expect(PanelMenus.awake(s).items.first { $0.title == PanelWords.always }?.state == .on)
        try press(PanelMenus.awake(s), PanelWords.off); #expect(await until { await held().isEmpty }); await settled(s); #expect(report?.mode == .off)
        try press(PanelMenus.awake(s), PanelWords.automatic); #expect(await until { await model.refresh(); return report?.mode == .auto }); await settled(s)
        // Shortcuts: a while, then the display with it, then nothing.
        s.shortcut("timer"); #expect(await until { await held().count == 1 }); await settled(s); s.shortcut("display"); #expect(await until { await held().count == 2 }); await settled(s); s.shortcut("display"); #expect(await until { await held().count == 1 }); await settled(s)
        s.shortcut("timer"); #expect(await until { await held().isEmpty }); await settled(s); #expect(s.actions.problem.isEmpty, "\(s.actions.problem)")
    }
    @Test func theSettingsPage() async throws {
        await model.refresh(); let s = SettingsStore(model: model), k = "awake/test"; await s.look("awake", ["choices": true]); func now() -> JSONValue { s.live["awake"] ?? .null }
        #expect(await s.awake(k, "start", ["indefinite": true])); #expect(await held().count == 1); let id = try #require(now()["reasons"]?.items.first { $0["kind"] != "automatic" }?["id"]?.string); #expect(await s.awake(k, "end", ["id": .string(id)])); #expect(await held().isEmpty)
        #expect(await s.awake(k, "start", ["for_s": 3600])); let t = try #require(now()["reasons"]?.items.first { $0["kind"] != "automatic" }), was = try #require(t["until"]?.date)
        #expect(t["can"]?.items.contains("extend") == true); #expect(await s.awake(k, "extend", ["id": t["id"] ?? .null, "for_s": 1800])); #expect(now()["reasons"]?.items.first { $0["id"] == t["id"] }?["until"]?.date.map { abs($0.timeIntervalSince(was) - 1800) < 2 } == true)
        #expect(await s.awake(k, "end", ["id": t["id"] ?? .null])); #expect(await held().isEmpty)
        // A rule from what is offered, paused, back and away.
        let c = try #require(now()["choices"]?.items.first { $0["now"] == "yes" && ["power", "network", "screen"].contains($0["kind"]?.string ?? "") }); #expect(await s.awake(k, "rule-add", ["name": "Test", "when": .array([c["id"] ?? .null]), "display": true])); #expect(await held().count == 2, "\(c)")
        let rule = JSONValue.string(try #require(now()["rules"]?.items.first?["id"]?.string)); #expect(await s.awake(k, "pause", ["id": rule])); #expect(await held().isEmpty); #expect(await s.awake(k, "resume", ["id": rule])); #expect(await held().count == 2)
        #expect(await s.awake(k, "pause", ["id": "rules"])); #expect(await held().isEmpty); #expect(now()["rulesPaused"] == true); #expect(await s.awake(k, "resume", ["id": "rules"])); #expect(await held().count == 2); #expect(await s.awake(k, "rule-remove", ["id": rule])); #expect(await held().isEmpty)
        // The limits, each read back, and put back as it was.
        for (name, v) in [("display", true), ("low_power", true), ("notify", true), ("battery", 30), ("duration", 1800)] as [(String, JSONValue)] {
            let old = now()["settings"]?[name] ?? .null; #expect(await s.awake("awake/" + name, "set", ["name": .string(name), "value": v]), "\(name)"); #expect(now()["settings"]?[name] == v, "\(name)"); #expect(await s.awake("awake/" + name, "set", ["name": .string(name), "value": old]), "\(name) back"); #expect((now()["settings"]?[name] ?? .null) == old, "\(name)")
        }
        #expect(s.problems.isEmpty, "\(s.problems)"); #expect(await held().isEmpty)
    }
}
