import Foundation

/// The apps, commands and developer tools that are looked for. Told apart by identifier, because their names change. No others are read, saved or sent.
public enum AgentTools {
    /// Bundle identifier: title. The identifier can be older than the name: Codex is now in ChatGPT.app, Grok Build was Cursor, Devin was Windsurf.
    public static let apps: [(id: String, title: String)] = [
        ("com.t3tools.t3code", "T3 Code"), ("com.anthropic.claudefordesktop", "Claude app"), ("com.openai.codex", "Codex app"), ("ai.capy.desktop", "Capy"), ("com.todesktop.230313mzl4w4u92", "Grok Build"),
        ("com.google.antigravity", "Antigravity"), ("com.google.antigravity-ide", "Antigravity IDE"), ("com.exafunction.windsurf", "Devin"), ("com.conductor.app", "Conductor"), ("ai.opencode.desktop", "OpenCode"),
        ("dev.zed.Zed", "Zed"), ("com.microsoft.VSCode", "VS Code"), ("dev.kiro.desktop", "Kiro"), ("ai.factory.desktop", "Factory"), ("com.emdash.stable", "Emdash"), ("app.supabit.supacode", "Supacode"),
        ("com.stravu.crystal", "Nimbalyst"), ("sh.paseo.desktop", "Paseo"), ("com.cmuxterm.app", "cmux")]
    /// Another identifier of the same app.
    public static let same = ["co.anomaly.opencode": "ai.opencode.desktop"]
    public static let commands: [(id: String, title: String)] = [
        ("claude", "Claude Code"), ("codex", "Codex command"), ("agy", "Antigravity command"), ("grok", "Grok command"), ("t3", "T3 Code command"), ("gh", "GitHub command"), ("node", "Node"), ("tmux", "tmux"), (CommandName.earlier, CommandName.now)]        // the id is what Macs of every version call it
    public static let xcode = "com.apple.dt.Xcode", swift = "swift", simulator = "com.apple.CoreSimulator.SimRuntime.iOS"
    public static let developer: [(id: String, title: String)] = [(xcode, "Xcode"), (swift, "Swift"), (simulator, "iOS simulator")]
    static let order = Dictionary(uniqueKeysWithValues: (apps + developer + commands).enumerated().map { ($1.id, $0) })
    public static func title(_ product: String) -> String? { (apps + developer + commands).first { $0.id == product }?.title }
}

extension ToolVersion {
    /// Which tool this is a copy of. A second copy with another version has an id such as "node#24.13.0", so that every id in a list is different.
    public var product: String { String(id.prefix { $0 != "#" }) }
    /// It is installed, but what version it is could not be read. The version is then empty.
    public var isUnknown: Bool { version.isEmpty }
    /// "0.1.18", or "27.3 (27C47)" for Apple's tools.
    public var words: String { isUnknown ? "version not known" : kind == Kind.developer.rawValue ? version + (build.map { " (\($0))" } ?? "") : version }
}

/// One tool on one Mac, from what that Mac said itself.
public struct ToolOnMac: Codable, Sendable, Hashable, Identifiable {
    /// `unknown`: the Mac does not reply now, runs an older version of the app, or could not read this one. It never means missing.
    public enum State: String, Codable, Sendable { case installed, missing, unknown
        public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .unknown } }
    public var id: String { mac }
    public var mac: String, title: String, state: State
    public var versions: [ToolVersion]              // the ones in use. When `state` is unknown, what was read last, if anything
    public var others: [ToolVersion]                // copies that are installed and not the selected one
    public var at: Date?                            // when the Mac last replied
}
/// One tool across the Macs.
public struct ToolDifference: Codable, Sendable, Hashable, Identifiable {
    /// `some`: only on some of the Macs that replied, with one version. `one`: only one Mac could say, so there is nothing to compare.
    public enum Result: String, Codable, Sendable { case differs, some, same, one, unknown
        public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .unknown } }
    public var id: String, title: String, kind: String, result: Result, macs: [ToolOnMac]
    /// The one version, when every Mac that has the tool and could say has the same.
    public var version: String?
    public var isDifferent: Bool { result == .differs || result == .some }
    public var missing: [ToolOnMac] { macs.filter { $0.state == .missing } }
    /// "27.3 (27C47)", "27.1 and 27.2", "not installed" or "not known".
    public func words(_ m: ToolOnMac) -> String {
        switch m.state { case .missing: return "not installed"; case .unknown: return m.versions.first?.isUnknown == true ? "version not known" : "not known"
        case .installed:
            // Two builds of one version look the same without the build.
            let plain = macs.filter { $0.state == .installed }.map { $0.versions.map(\.words) }, byBuild = result == .differs && Set(plain).count == 1
            return m.versions.map { byBuild && $0.kind != ToolVersion.Kind.developer.rawValue ? $0.version + ($0.build.map { " (\($0))" } ?? "") : $0.words }.formatted(.list(type: .and).locale(Locale(identifier: "en_GB"))) }
    }
}

public enum ToolDifferences {
    /// Every tool that any of these Macs has or had, those that differ first. Only a Mac that replies now is compared.
    public static func compare(_ macs: [MacSnapshot]) -> [ToolDifference] {
        var titles: [String: ToolVersion] = [:]; for t in macs.flatMap({ $0.tools ?? [] }) where titles[t.product] == nil { titles[t.product] = t }
        return titles.map { product, first in
            let all = macs.map { place(product, on: $0) }, here = all.filter { $0.state == .installed }, said = all.filter { $0.state != .unknown }
            // A build is compared only when every copy has one: a build nobody could read is not another build.
            let builds = here.allSatisfy { $0.versions.allSatisfy { $0.build != nil } }, marks = Set(here.map { Set($0.versions.map { builds ? "\($0.version) \($0.build!)" : $0.version }) })
            let result: ToolDifference.Result = here.isEmpty ? .unknown : said.count < 2 ? .one : marks.count > 1 ? .differs : here.count < said.count ? .some : .same
            var d = ToolDifference(id: product, title: AgentTools.title(product) ?? Text.safe(first.title, max: 40), kind: first.kind, result: result, macs: all); if marks.count == 1 { d.version = d.words(here[0]) }; return d
        }.sorted { a, b in
            let x = (rank(a.result), AgentTools.order[a.id] ?? 999), y = (rank(b.result), AgentTools.order[b.id] ?? 999); return x == y ? a.id < b.id : x < y
        }
    }
    private static func rank(_ r: ToolDifference.Result) -> Int { switch r { case .differs: 0; case .some: 1; case .same: 2; case .one: 3; case .unknown: 4 } }
    private static func place(_ product: String, on m: MacSnapshot) -> ToolOnMac {
        let mine = (m.tools ?? []).filter { $0.product == product }, chosen = mine.filter { $0.selected == true }, used = chosen.isEmpty ? mine : chosen
        let state: ToolOnMac.State = m.state != .live || m.tools == nil || used.contains(where: \.isUnknown) ? .unknown : used.isEmpty ? .missing : .installed
        return ToolOnMac(mac: m.id, title: m.title, state: state, versions: used, others: chosen.isEmpty ? [] : mine.filter { $0.selected != true }, at: m.takenAt > .distantPast ? m.takenAt : nil)
    }
}
