import Foundation
import Testing
@testable import HelperCore

/// Frozen field lists and cases from b02ccda6. Only the surrounding test harness is new.
private enum BeforeBindings {
    static func groups(_ todo: [String: JSONValue?]) -> (limits: [String: JSONValue?], plain: [String: JSONValue?]) {
        let limits = todo.filter { ["awake.display", "awake.battery_min", "awake.low_power", "awake.notify", "awake.click_min"].contains($0.key) }
        let plain = todo.filter { RefreshKind(rawValue: $0.key) != nil || ["macs.name", "macs.share_chats", "macs.share_every_min", "drives.names", "drives.keep_free_gb", "accounts.names", "accounts.folders", "accounts.check_every_min", "accounts.terminal", "updates.check", "updates.auto", "updates.agents", "notify.on", "notify.target", "notify.sound", "notify.long_min", "accounts.status", "setup.done"].contains($0.key) || NoticeKind.choices.map(\.field).contains($0.key) }
        return (limits, plain)
    }

    static var names: [String] {
        let todo = Dictionary(uniqueKeysWithValues: SetupFields.all.map { ($0.id, $0.fallback) })
        let (limits, plain) = groups(todo)
        let special: Set<String> = ["accounts.names", "accounts.folders", "drives.names"]
        return Set(limits.keys).union(plain.keys).subtracting(special).sorted()
    }

    static func value(_ s: SetupSpec, _ config: Config) -> JSONValue? {
        var keeping: AwakeSettings { config.awake?.settings ?? AwakeSettings() }
        let c = config
        if let k = RefreshKind(rawValue: s.id) { return c.choice(k) }
        switch s.id {
        case "macs.name": return .string(c.macTitle)
        case "macs.share_chats": return .bool(c.syncEnabled)
        case "macs.share_every_min": return .number(Double(c.syncMinutes))
        case "drives.keep_free_gb": return .number(c.defaultKeepFreeGB)
        case "accounts.check_every_min": return .number(Double(c.usageMinutes))
        case "accounts.terminal": return .string(c.terminal ?? "auto")
        case "awake.display": return .bool(keeping.display)
        case "awake.battery_min": return keeping.battery.map { .number(Double($0)) }
        case "awake.low_power": return .bool(keeping.lowPower)
        case "awake.notify": return .bool(keeping.notify)
        case "awake.click_min": return .number((keeping.duration / 60).rounded())
        case "updates.check": return .bool(c.updates?.check ?? true)
        case "updates.auto": return .bool(c.updates?.auto ?? false)
        case "updates.agents": return .bool(c.updates?.agents ?? false)
        case "notify.on": return .bool(c.notify)
        case "notify.target": return .string(c.notifyTarget ?? "local")
        case "notify.sound": return .bool(c.notifySound ?? false)
        case "notify.long_min": return .number(Double(c.noticeChoice.long))
        case _ where s.id.hasPrefix("notify.") && NoticeKind(rawValue: String(s.id.dropFirst(7))) != nil: return .bool(c.noticeChoice.kinds.contains(NoticeKind(rawValue: String(s.id.dropFirst(7)))!))
        case "accounts.status": return .bool(c.statusPages ?? true)
        case "setup.done": return .bool(c.setupDone)
        default: preconditionFailure()
        }
    }

    static func write(_ name: String, _ value: JSONValue?, _ c: inout Config) {
        let (limits, plain) = groups([name: value])
        if !limits.isEmpty {
                var k = c.awake ?? AwakeKept()
                for (id, v) in limits { switch id {
                    case "awake.battery_min": k.settings.battery = v?.double.map { Int($0) }
                    case "awake.click_min": if let n = v?.double { k.settings.duration = n * 60 }
                    case "awake.display": if let b = v?.bool { k.settings.display = b }
                    case "awake.low_power": if let b = v?.bool { k.settings.lowPower = b }
                    default: if let b = v?.bool { k.settings.notify = b }
                } }
                c.awake = k
        }
        if !plain.isEmpty {
                for (k, v) in plain {
                    if let kind = RefreshKind(rawValue: k) { c.choose(kind, v); continue }
                    switch k {
                    case "macs.name": if let t = v?.string { c.macTitle = t }
                    case "macs.share_chats": if let b = v?.bool { c.syncEnabled = b }
                    case "macs.share_every_min": if let n = v?.double { c.syncMinutes = Int(n) }
                    case "drives.keep_free_gb": if let n = v?.double { c.defaultKeepFreeGB = n }
                    case "accounts.check_every_min": if let n = v?.double { c.usageMinutes = Int(n) }
                    case "accounts.terminal": c.terminal = v?.string.flatMap { $0 == "auto" ? nil : $0 }
                    case "updates.check", "updates.auto", "updates.agents":
                        var u = c.updates ?? .init(); if k == "updates.check" { u.check = v?.bool } else if k == "updates.auto" { u.auto = v?.bool } else { u.agents = v?.bool }; c.updates = u
                    case "notify.on": if let b = v?.bool { c.notify = b }
                    case "notify.target": c.notifyTarget = v?.string
                    case "notify.sound": c.notifySound = v?.bool
                    case "notify.long_min": c.notifyLong = v?.double.map { Int($0) }
                    case _ where k.hasPrefix("notify."): var m = c.notifyKinds ?? [:]; m[String(k.dropFirst(7))] = v?.bool; c.notifyKinds = m.isEmpty ? nil : m
                    case "accounts.status": c.statusPages = v?.bool
                    case "setup.done": if let b = v?.bool { c.setupDone = b }
                    default: preconditionFailure()
                } }
        }
    }

    static func undo(_ field: String, _ c: inout Config, _ o: Config) {
        func awake(_ go: (inout AwakeSettings, AwakeSettings) -> Void) { var k = c.awake ?? AwakeKept(); go(&k.settings, o.awake?.settings ?? AwakeSettings()); c.awake = o.awake == nil && k == AwakeKept() ? nil : k }
        if let k = RefreshKind(rawValue: field) { c.choose(k, o.choice(k)); return }
        switch field {
        case "macs.name": c.macTitle = o.macTitle
        case "macs.share_chats": c.syncEnabled = o.syncEnabled
        case "macs.share_every_min": c.syncMinutes = o.syncMinutes
        case "drives.keep_free_gb": c.defaultKeepFreeGB = o.defaultKeepFreeGB
        case "accounts.check_every_min": c.usageMinutes = o.usageMinutes
        case "accounts.terminal": c.terminal = o.terminal
        case "updates.check", "updates.auto", "updates.agents":
            var u = c.updates ?? .init(); if field == "updates.check" { u.check = o.updates?.check } else if field == "updates.auto" { u.auto = o.updates?.auto } else { u.agents = o.updates?.agents }; c.updates = u == .init() ? nil : u
        case "awake.display": awake { $0.display = $1.display }
        case "awake.battery_min": awake { $0.battery = $1.battery }
        case "awake.low_power": awake { $0.lowPower = $1.lowPower }
        case "awake.notify": awake { $0.notify = $1.notify }
        case "awake.click_min": awake { $0.duration = $1.duration }
        case "notify.on": c.notify = o.notify
        case "notify.target": c.notifyTarget = o.notifyTarget
        case "notify.sound": c.notifySound = o.notifySound
        case "notify.long_min": c.notifyLong = o.notifyLong
        case _ where field.hasPrefix("notify."): let k = String(field.dropFirst(7)); var m = c.notifyKinds ?? [:]; m[k] = o.notifyKinds?[k]; c.notifyKinds = m.isEmpty ? nil : m
        case "accounts.status": c.statusPages = o.statusPages
        case "setup.done": c.setupDone = o.setupDone
        default: preconditionFailure()
        }
    }
}

struct FieldBindingTests {
    private var starts: [Config] {
        let fresh = Config(macID: "one", macTitle: "Desk")
        var full = fresh
        full.macTitle = "Study"
        full.notify = true
        full.notifySound = true
        full.notifyTarget = "second"
        full.notifyLong = 90
        full.notifyKinds = ["need": false, "mac": true, "later": true]
        full.statusPages = false
        full.setupDone = true
        full.updates = .init(check: false, auto: true, agents: true)
        full.syncEnabled = false
        full.syncMinutes = 21
        full.defaultKeepFreeGB = 45.75
        full.usageMinutes = 37
        full.terminal = "example"
        for kind in RefreshKind.allCases {
            full.choose(kind, kind.choices.last.map { .string(String($0)) })
        }
        var awake = AwakeKept()
        awake.settings.battery = nil
        awake.settings.duration = 3690
        awake.settings.display = true
        awake.settings.lowPower = true
        awake.settings.notify = true
        awake.settings.shortcuts = ["timer": "x"]
        awake.rules = [.init(id: "one", name: "Work", when: [], display: nil, by: "person", who: "Sam", person: true, at: .distantPast)]
        full.awake = awake
        var empty = fresh
        empty.awake = AwakeKept()
        empty.updates = UpdateChoices()
        var partial = fresh
        partial.awake = awake
        partial.awake?.settings.battery = 41
        partial.awake?.settings.duration = 3689
        partial.refreshSeconds = ["refresh.local": 14]
        partial.notifyTarget = "local"
        partial.notifySound = false
        partial.notifyKinds = ["finished": false]
        var updatesOnly = fresh
        updatesOnly.updates = .init(auto: false)
        return [fresh, full, empty, partial, updatesOnly]
    }

    private func inputs(_ spec: SetupSpec) -> [JSONValue?] {
        var values: [JSONValue?] = [spec.fallback, true, false, nil, .null, .array([]), "other", 17.5]
        for choice in spec.choices ?? [] { values.append(choice.value) }
        if let range = spec.range {
            values.append(.number(range.lowerBound))
            values.append(.number(range.upperBound))
        }
        return values
    }

    @Test func migratedFields() {
        // A setting that came later has no old case to be compared with.
        let bound = SetupFields.all.filter { $0.config != nil }.map(\.id)
        #expect(Set(bound).isSuperset(of: BeforeBindings.names))
        #expect(BeforeBindings.names.count == 27 + RefreshKind.allCases.count)
    }

    @Test(arguments: BeforeBindings.names)
    func matchesOriginalCases(_ name: String) throws {
        let spec = try #require(SetupFields.byID[name])
        let binding = try #require(spec.config)
        let configs = starts
        for start in configs {
            #expect(binding.get(start) == BeforeBindings.value(spec, start))
            for value in inputs(spec) {
                var written = start
                var expected = start
                binding.set(&written, value)
                BeforeBindings.write(name, value, &expected)
                #expect(Wire.bytes(written) == Wire.bytes(expected))
                #expect(binding.get(written) == BeforeBindings.value(spec, expected))
                for old in configs {
                    var restored = written
                    var original = expected
                    try SetupStore.putBack(name, &restored, old)
                    BeforeBindings.undo(name, &original, old)
                    #expect(Wire.bytes(restored) == Wire.bytes(original))
                    #expect(binding.get(restored) == BeforeBindings.value(spec, original))
                }
            }
        }
    }

    @Test func keepsWholeRecordsAndRetriesThem() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appending(path: "config.json")
        let config = try ConfigStore(url: file, title: "Desk")
        let database = try Database(path: home.appending(path: "test.sqlite").path)
        let store = SetupStore(database)
        try await store.prepare(existing: false)
        let before = try Data(contentsOf: file)
        var different = await config.value
        different.macTitle = "Other"
        different.proxy.kind = "ssh"
        #expect(throws: Failure.self) {
            var target = different
            try SetupStore.putBack("vpn.future", &target, different)
        }
        try await store.begin("newer", ["macs.name", "vpn.future", "new\nfield"], different)
        try await database.run("INSERT INTO setup_pending VALUES(?,?)", [.text("damaged"), .text("{")])
        try await database.run("INSERT INTO setup_pending VALUES(?,?)", [.text("incomplete"), .text(#"{"fields":["macs.name"]}"#)])
        let first = try await store.recoverWithReport(config)
        #expect(first.restored.isEmpty)
        #expect(first.kept.map(\.id) == ["incomplete", "damaged", "newer"])
        #expect(first.kept.last?.unknown == ["new\nfield", "vpn.future"])
        #expect(first.kept.first?.unknown == nil)
        #expect(first.messages.count == 3)
        #expect(first.messages.allSatisfy { !$0.contains("\n") && !$0.contains("Other") })
        #expect(try Data(contentsOf: file) == before)

        try await store.begin("good", ["notify.on"], await config.value)
        try await store.begin("latest", ["macs.name", "later.field"], different)
        try await config.update { $0.notify = true }
        let second = try await store.recoverWithReport(config)
        #expect(second.restored == ["notify.on"])
        #expect(second.kept.first?.id == "latest")
        #expect(Array(second.kept.dropFirst()) == first.kept)
        #expect(try Data(contentsOf: file) == before)
        let restarted = try ConfigStore(url: file)
        let third = try await SetupStore(database).recoverWithReport(restarted)
        #expect(third.kept == second.kept)
        #expect(third.restored.isEmpty)
        #expect(try Data(contentsOf: file) == before)
    }
}
