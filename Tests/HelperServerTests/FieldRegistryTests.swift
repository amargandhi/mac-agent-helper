import Foundation
import Testing
import HelperCore
@testable import HelperServer

struct FieldRegistryTests {
    private func complete(_ fields: [SetupSpec]) -> Bool {
        Set(fields.map(\.id)).count == fields.count && fields.allSatisfy(\.canRestore)
    }

    @Test func everyFieldHasOneWayBack() throws {
        var fields = SetupFields.all
        #expect(complete(fields))
        let old = Config(macID: "one", macTitle: "Desk")
        for spec in fields {
            var current = old
            try SetupStore.putBack(spec.id, &current, old)
            let bound = spec.config != nil
            let elsewhere = spec.other == .keptElsewhere
            let handled = spec.other != nil && !elsewhere
            #expect([bound, elsewhere, handled].filter { $0 }.count == 1, "\(spec.id)")
            if bound {
                #expect(spec.writeStep == (spec.group == "awake" ? .awake : .plain))
            }
        }
        let index = try #require(fields.firstIndex { $0.config != nil })
        fields[index].config = nil
        #expect(!complete(fields))
    }

    /// Give even the choices with only one fixed value a different starting point.
    private func prepare(_ rig: SetupRig) async throws -> Config {
        try await rig.ctx.config.update { config in
            config.syncEnabled = false        // on from an older version is not a choice, see ChatConsentTests
            config.notifyTarget = "mini"
            config.notifySound = false
            config.terminal = "example"
            config.updates = .init(check: true, auto: false, agents: false)
            var awake = AwakeKept()
            awake.settings.shortcuts = ["timer": "x"]
            config.awake = awake
        }
    }

    private func changes(from config: Config) throws -> [String: JSONValue] {
        var values: [String: JSONValue] = [:]
        for field in SetupFields.all {
            guard let binding = field.config else { continue }
            let old = binding.get(config)
            let value: JSONValue
            switch field.kind {
            case .switch: value = .bool(old != true)
            case .text: value = "Study"
            case .choice: value = try #require(field.choices?.first { $0.value != old }?.value)
            case .number: value = .number(try #require(field.range?.upperBound))
            case .choices where field.id == "macs.extra_names": value = .array(["studio-vpn.example"])
            case .choices where field.id == "accounts.shown": value = .array(Provider.allCases.dropFirst().map { .string($0.rawValue) })
            case .map, .choices, .macs:
                Issue.record("Missing sample for \(field.id)")
                continue
            }
            #expect(value != old, "\(field.id)")
            values[field.id] = value
        }
        return values
    }

    @Test func writeReadUndoAndRecover() async throws {
        let rig = try await SetupRig()
        defer { rig.done() }
        let before = try await prepare(rig)
        let values = try changes(from: before)
        let answer = await rig.set(values, as: Rig.app)
        try #require(answer.error == nil)
        let after = await rig.config
        let report = try await rig.report()
        for (name, value) in values {
            let field = try #require(report.fields.first { $0.id == name })
            #expect(field.value == value, "\(name)")
            #expect(SetupFields.byID[name]?.config?.get(after) == value, "\(name)")
        }
        let undo = await rig.ask("setup-set", ["action": "undo"], as: Rig.app)
        try #require(undo.error == nil)
        #expect(Wire.bytes(await rig.config) == Wire.bytes(before))

        let store = rig.server.hub.setupStore
        try await store.begin("unfinished", Set(values.keys), before)
        try await rig.ctx.config.update { $0 = after }
        let result = try await store.recoverWithReport(rig.ctx.config)
        #expect(result.kept.isEmpty)
        #expect(Set(result.restored) == Set(values.keys))

        // Unlike explicit undo, crash recovery must not reactivate withdrawn approvals.
        #expect(before.notify && before.updates?.check == true)
        #expect(!after.notify && after.updates?.check == false)
        var expected = before
        expected.notify = false
        expected.updates?.check = false
        #expect(Wire.bytes(await rig.config) == Wire.bytes(expected))
    }

    @Test func absentDefaultsAndExplicitChoicesRoundTripSeparately() async throws {
        let rig = try await SetupRig()
        defer { rig.done() }
        let before = try await rig.ctx.config.update { config in
            config.notifySound = false
            config.notifyKinds = ["need": true]
        }
        let answer = await rig.set(["accounts.status": false, "notify.sound": true,
                                    "notify.need": false, "notify.long_min": 1440,
                                    "awake.display": true, "updates.check": false], as: Rig.app)
        try #require(answer.error == nil)
        let undo = await rig.ask("setup-set", ["action": "undo"], as: Rig.app)
        try #require(undo.error == nil)
        #expect(Wire.bytes(await rig.config) == Wire.bytes(before))
    }

    @Test func setupSwitchClearsWorkAndUndoRestoresIt() async throws {
        let rig = try await SetupRig()
        defer { rig.done() }
        let before = try await rig.ctx.config.update { config in
            var kept = AwakeKept()
            kept.settings.screen = .work
            kept.settings.shortcuts = ["timer": "x"]
            config.awake = kept
        }
        for flag in [true, false] {
            let answer = await rig.set(["awake.display": .bool(flag)], as: Rig.app)
            try #require(answer.error == nil)
            #expect(await rig.config.awake?.settings.screen == (flag ? .on : .off))
        }
        for want in [AwakeScreen.Want.on, .work] {
            let undo = await rig.ask("setup-set", ["action": "undo"], as: Rig.app)
            try #require(undo.error == nil)
            #expect(await rig.config.awake?.settings.screen == want)
        }
        #expect(Wire.bytes(await rig.config) == Wire.bytes(before))
        // Even though the old switch reads false for work, an explicit off still changes it.
        let off = await rig.set(["awake.display": false], as: Rig.app)
        try #require(off.error == nil)
        #expect(await rig.config.awake?.settings.screen == .off)
        let undo = await rig.ask("setup-set", ["action": "undo"], as: Rig.app)
        try #require(undo.error == nil)
        #expect(Wire.bytes(await rig.config) == Wire.bytes(before))
    }

    @Test func failedHistoryWriteRestoresBothSteps() async throws {
        let rig = try await SetupRig()
        defer { rig.done() }
        let before = try await prepare(rig)
        let values = try changes(from: before)
        try await rig.ctx.db.run("""
            CREATE TRIGGER refuse_history BEFORE INSERT ON setup_history
            BEGIN SELECT RAISE(ABORT, 'test'); END
            """)
        let answer = await rig.set(values, as: Rig.app)
        #expect(answer.error != nil)
        #expect(Wire.bytes(await rig.config) == Wire.bytes(before))
    }
}
