import Foundation

/// One setting in config.json. Undo restores the stored value, including absence.
public struct FieldBinding: Sendable {
    public enum Step: Sendable { case awake, plain }

    public let step: Step
    public let get: @Sendable (Config) -> JSONValue?
    public let set: @Sendable (inout Config, JSONValue?) -> Void
    public let undo: @Sendable (inout Config, Config) -> Void

    public private(set) var storage: @Sendable (Config) -> SetupChange.Part.Storage? = { _ in nil }

    private func absent(when missing: @escaping @Sendable (Config) -> Bool) -> Self {
        var binding = self
        binding.storage = { missing($0) ? .absent : nil }
        return binding
    }

    /// Keep the rest of the current configuration, just as crash recovery does.
    public func apply(_ value: JSONValue?, to config: inout Config, restoring prior: SetupChange.Part.Storage?) {
        guard let prior else { set(&config, value); return }
        var original = Config(macID: config.macID, macTitle: config.macTitle)
        if prior == .screenWork {
            var kept = AwakeKept()
            kept.settings.screen = .work
            original.awake = kept
        }
        undo(&config, original)
    }

    typealias Path<Root, Value> = WritableKeyPath<Root, Value> & Sendable

    private static func plain<Value>(
        _ path: Path<Config, Value>,
        read: @escaping @Sendable (Value) -> JSONValue,
        write: @escaping @Sendable (inout Value, JSONValue?) -> Void
    ) -> Self {
        Self(step: .plain,
             get: { read($0[keyPath: path]) },
             set: { write(&$0[keyPath: path], $1) },
             undo: { $0[keyPath: path] = $1[keyPath: path] })
    }

    static func yesNo(_ path: Path<Config, Bool>) -> Self {
        plain(path, read: { .bool($0) }) { current, value in
            if let flag = value?.bool { current = flag }
        }
    }

    static func optionalYesNo(_ path: Path<Config, Bool?>, fallback: Bool) -> Self {
        plain(path, read: { .bool($0 ?? fallback) }) { $0 = $1?.bool }
            .absent { $0[keyPath: path] == nil }
    }

    /// accounts.shown: the providers shown, kept as the ones hidden. Every provider not named stays shown, new ones too.
    static func shownProviders(_ path: Path<Config, [String]?>) -> Self {
        plain(path, read: { hidden in .array(Provider.allCases.map(\.rawValue).filter { !(hidden ?? []).contains($0) }.map { JSONValue.string($0) }) }) { current, value in
            guard case .array(let list)? = value else { current = nil; return }; let shown = list.compactMap(\.string)
            let hidden = Provider.allCases.map(\.rawValue).filter { !shown.contains($0) }; current = hidden.isEmpty ? nil : hidden
        }.absent { $0[keyPath: path] == nil }
    }

    static func whole(_ path: Path<Config, Int>) -> Self {
        plain(path, read: { .number(Double($0)) }) { current, value in
            if let number = value?.double { current = Int(number) }
        }
    }

    static func optionalWhole(_ path: Path<Config, Int?>, fallback: Int) -> Self {
        plain(path, read: { .number(Double($0 ?? fallback)) }) { $0 = $1?.double.map { Int($0) } }
            .absent { $0[keyPath: path] == nil }
    }

    static func number(_ path: Path<Config, Double>) -> Self {
        plain(path, read: { .number($0) }) { current, value in
            if let number = value?.double { current = number }
        }
    }

    static func text(_ path: Path<Config, String>) -> Self {
        plain(path, read: { .string($0) }) { current, value in
            if let text = value?.string { current = text }
        }
    }

    static func optionalText(_ path: Path<Config, String?>, fallback: String, clearFallback: Bool = false) -> Self {
        plain(path, read: { .string($0 ?? fallback) }) { current, value in
            current = clearFallback && value?.string == fallback ? nil : value?.string
        }
            .absent { $0[keyPath: path] == nil }
    }

    /// Only the kinds somebody chose are in the file.
    static func notice(_ kind: NoticeKind) -> Self {
        @Sendable func keep(_ config: inout Config, _ value: Bool?) {
            var kinds = config.notifyKinds ?? [:]
            kinds[kind.rawValue] = value
            config.notifyKinds = kinds.isEmpty ? nil : kinds
        }
        return Self(step: .plain,
                    get: { .bool($0.notifyKinds?[kind.rawValue] ?? kind.isUsual) },
                    set: { keep(&$0, $1?.bool) },
                    undo: { keep(&$0, $1.notifyKinds?[kind.rawValue]) })
            .absent { $0.notifyKinds?[kind.rawValue] == nil }
    }

    static func refresh(_ kind: RefreshKind) -> Self {
        Self(step: .plain,
             get: { $0.choice(kind) },
             set: { $0.choose(kind, $1) },
             undo: { $0.choose(kind, $1.choice(kind)) })
    }

    /// A write keeps even an empty set of choices. Undo removes it.
    static func update(_ path: Path<UpdateChoices, Bool?>, fallback: Bool) -> Self {
        Self(step: .plain, get: { .bool($0.updates?[keyPath: path] ?? fallback) }, set: { config, value in
            var choices = config.updates ?? UpdateChoices()
            choices[keyPath: path] = value?.bool
            config.updates = choices
        }, undo: { config, old in
            var choices = config.updates ?? UpdateChoices()
            choices[keyPath: path] = old.updates?[keyPath: path]
            config.updates = choices == UpdateChoices() ? nil : choices
        }).absent { $0.updates?[keyPath: path] == nil }
    }

    /// Rules and shortcuts may have changed since this setting was chosen.
    private static func awake<Value>(
        _ path: Path<AwakeSettings, Value>,
        read: @escaping @Sendable (Value) -> JSONValue?,
        write: @escaping @Sendable (inout Value, JSONValue?) -> Void
    ) -> Self {
        Self(step: .awake, get: { read(($0.awake?.settings ?? AwakeSettings())[keyPath: path]) }, set: { config, value in
            var kept = config.awake ?? AwakeKept()
            write(&kept.settings[keyPath: path], value)
            config.awake = kept
        }, undo: { config, old in
            var kept = config.awake ?? AwakeKept()
            kept.settings[keyPath: path] = (old.awake?.settings ?? AwakeSettings())[keyPath: path]
            config.awake = old.awake == nil && kept == AwakeKept() ? nil : kept
        }).absent { $0.awake == nil }
    }

    static var awakeDisplay: Self {
        var binding = awake(\.screen, read: { .bool($0 == .on) }) { screen, value in
            if let on = value?.bool { screen = on ? .on : .off }
        }
        binding.storage = { config in
            guard let awake = config.awake else { return .absent }
            return awake.settings.screen == .work ? .screenWork : nil
        }
        return binding
    }

    static func awakeSwitch(_ path: Path<AwakeSettings, Bool>) -> Self {
        awake(path, read: { .bool($0) }) { current, value in
            if let flag = value?.bool { current = flag }
        }
    }

    static func awakeLimit(_ path: Path<AwakeSettings, Int?>) -> Self {
        awake(path, read: { $0.map { .number(Double($0)) } }) { current, value in
            current = value?.double.map { Int($0) }
        }
    }

    static func awakeMinutes(_ path: Path<AwakeSettings, Double>) -> Self {
        awake(path, read: { .number(($0 / 60).rounded()) }) { current, value in
            if let minutes = value?.double { current = minutes * 60 }
        }
    }
}

extension RefreshKind {
    var boundSpec: SetupSpec {
        var field = spec
        field.config = .refresh(self)
        return field
    }
}

extension SetupSpec {
    /// Choices that need a service or have no value in config.json.
    public enum OtherStorage: Sendable {
        case peers, driveNames, accountNames, folders, historyPlace, awakeMode, proxy
        case keptElsewhere
    }

    public var canRestore: Bool { (config != nil) != (other != nil) }

    public var writeStep: FieldBinding.Step? {
        switch other {
        case .driveNames, .accountNames, .folders: .plain
        case .peers, .historyPlace, .awakeMode, .proxy, .keptElsewhere: nil
        case nil: config?.step
        }
    }
}

extension SetupFields {
    /// A missed handler must fail the change before it is recorded.
    public static func binding(_ field: String) throws -> FieldBinding {
        guard let binding = byID[field]?.config else {
            throw Failure(.failed, "The settings could not be saved.")
        }
        return binding
    }
}

extension SetupStore {
    public struct Recovery: Sendable {
        public struct Kept: Sendable, Equatable {
            public let id: String
            /// Nil when the record could not be read.
            public let unknown: [String]?
        }

        public fileprivate(set) var restored: [String] = []
        public fileprivate(set) var kept: [Kept] = []
        /// Macs whose chat sharing was saved by an older version, without a yes the owner gave here.
        public fileprivate(set) var notShared: [String] = []

        public var messages: [String] {
            restored.map { "An unfinished set-up change was put back: \(Text.safe($0))." } + kept.map { record in
                let id = Text.safe(record.id)
                guard let unknown = record.unknown else { return "\(id) · The choices could not be read." }
                let names = unknown.map { Text.safe($0) }.joined(separator: ", ")
                return "\(id) · These could not be put back: \(names)."
            } + notShared.map { "Chats will not be shared with \(Text.safe($0, max: 40)) until the owner chooses it again." }
        }
    }

    private struct PendingFields: Decodable {
        let fields: [String]
    }

    /// Before anything reads the settings. An old or half-made choice never shares chats.
    public func recoverWithReport(_ store: ConfigStore) async throws -> Recovery {
        var report = try await putBackUnfinished(store)
        let consent = ChatConsent(db)
        // With no way to save the list, nothing is shared at all.
        do { report.notShared = try await consent.settle(store) } catch { try await db.set(ChatConsent.switchKey, "0") }
        return report
    }

    /// Check the whole list before touching the settings, even for a newer record.
    private func putBackUnfinished(_ store: ConfigStore) async throws -> Recovery {
        var report = Recovery()
        guard try await !db.run("SELECT 1 FROM sqlite_master WHERE name='setup_pending'").isEmpty else { return report }
        for row in try await db.run("SELECT rowid, * FROM setup_pending ORDER BY rowid DESC") {
            let id = row["id"]?.string ?? String(row["rowid"]?.int ?? 0)
            guard row["id"]?.string != nil, let body = row["body"]?.string else {
                report.kept.append(.init(id: id, unknown: nil))
                continue
            }
            let data = Data(body.utf8)
            guard let names = try? Wire.decoder().decode(PendingFields.self, from: data) else {
                report.kept.append(.init(id: id, unknown: nil))
                continue
            }
            let unknown = names.fields.filter { SetupFields.byID[$0]?.canRestore != true }
            guard unknown.isEmpty else {
                report.kept.append(.init(id: id, unknown: unknown))
                continue
            }
            guard let pending = try? Wire.decoder().decode(Pending.self, from: data) else {
                report.kept.append(.init(id: id, unknown: nil))
                continue
            }
            try await ChatConsent(db).takeBack(pending.fields, pending.sharing)
            try await store.update { config in
                for field in pending.fields {
                    // An interrupted change can itself be from a backup. Never revive a withdrawn approval.
                    if field == "updates.auto", config.updates?.auto != true { continue }
                    if field == "updates.agents", config.updates?.agents != true { continue }
                    if field == "updates.check", config.updates?.check == false { continue }
                    if field == "notify.on", !config.notify { continue }
                    try Self.putBack(field, &config, pending.config)
                }
            }
            try await drop(id)
            report.restored += pending.fields
        }
        return report
    }
}
