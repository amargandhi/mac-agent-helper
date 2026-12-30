import Foundation
import HelperCore
import Testing
@testable import SyncKit

struct ProviderStoreTests {
    private func missing(in specs: [ProviderSpec]) -> Set<Provider> {
        let available = specs.filter { spec in
            spec.chatFolders.contains { folder in
                ChatStore.usual.contains { $0.id == folder.id && $0.path == folder.path && $0.kind == spec.id }
            }
        }
        return Set(Provider.allCases).subtracting(available.map(\.provider))
    }

    @Test func everyProviderHasOneDescriptorAndAStore() {
        #expect(ProviderSpec.all.count == Provider.allCases.count)
        #expect(missing(in: ProviderSpec.all).isEmpty)
        for spec in ProviderSpec.all {
            #expect(spec.id == spec.provider.rawValue)
            let fewer = ProviderSpec.all.filter { $0.provider != spec.provider }
            #expect(missing(in: fewer) == [spec.provider])
        }
    }

    @Test func usualAndExtraFoldersKeepTheirNamesPathsAndOrder() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        var config = Config(macID: "test", macTitle: "Test")
        compare(ChatStore.usual, Frozen.ChatStore.usual)
        #expect(ChatStore.transcripts == Frozen.ChatStore.transcripts)
        compare(ChatStore.all(config), Frozen.ChatStore.all(config))
        config.extraClaudeConfigDirs = ["one/work", "two/work", "one/work", "More chats"].map { home.appending(path: $0).path }
        compare(ChatStore.all(config), Frozen.ChatStore.all(config))
    }

    private func compare(_ stores: [ChatStore], _ expected: [Frozen.ChatStore]) {
        #expect(stores.map(\.id) == expected.map(\.id))
        #expect(stores.map(\.path) == expected.map(\.path))
        #expect(stores.map(\.kind) == expected.map(\.kind))
    }

    @Test func prefixesNeedNoSeparatorAndUnknownNamesSurvive() {
        for id in ["", "unknown", "other-claude", "Claude", "claude", "claudecodex", "codexbar", "antigravity2"] {
            let store = ChatStore(id: id, path: "unused")
            #expect(store.kind == Frozen.ChatStore(id: id, path: "unused").kind)
        }
    }
}

/// Frozen from SyncKit/Library.swift at 30eda116.
private enum Frozen {
struct ChatStore: Codable, Sendable, Hashable {
    var id: String; var path: String
    static let usual: [ChatStore] = [.init(id: "claude-projects", path: "~/.claude/projects"), .init(id: "codex-sessions", path: "~/.codex/sessions"),
                                     .init(id: "codex-archive", path: "~/.codex/archived_sessions"), .init(id: "antigravity-conversations", path: "~/.gemini/antigravity/conversations")]
        + [("", "antigravity"), ("-cli", "antigravity-cli"), ("-ide", "antigravity-ide")].map { .init(id: transcripts + $0.0, path: "~/.gemini/\($0.1)/brain") }
    static let transcripts = "antigravity-transcripts"
    /// Whose chats these are. Both Macs must name the kind before any of it is copied.
    var kind: String { ["claude", "codex", "antigravity"].first(where: id.hasPrefix) ?? id }
    static func all(_ c: Config) -> [ChatStore] {
        // Two folders can share a last name, so each id carries a short code for its whole path.
        var o = usual
        for d in c.extraClaudeConfigDirs {
            let p = (d as NSString).standardizingPath, s = ChatStore(id: ["claude-projects", Text.slug((p as NSString).lastPathComponent), FileCopy.short(p)].filter { !$0.isEmpty }.joined(separator: "-"), path: p + "/projects")
            if !o.contains(where: { $0.id == s.id }) { o.append(s) }
        }
        return o
    }
}
}
