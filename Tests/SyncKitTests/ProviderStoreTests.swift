import Foundation
import HelperCore
import Testing
@testable import SyncKit

struct ProviderStoreTests {
    /// Providers whose chats have no folder shared between Macs, on purpose. OpenCode's is a live database, which a copy would tear.
    /// Where Muse Code keeps its chats is not known yet. A folder added for either must be added to `Added` below too.
    private static let noSharedFolder: Set<Provider> = [.opencode, .muse]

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
        #expect(Set(ProviderSpec.all.map(\.provider)) == Set(Provider.allCases))
        #expect(missing(in: ProviderSpec.all) == Self.noSharedFolder)
        for spec in ProviderSpec.all {
            #expect(spec.id == spec.provider.rawValue)
            #expect(spec.chatFolders.isEmpty == Self.noSharedFolder.contains(spec.provider), "\(spec.id)")
            let fewer = ProviderSpec.all.filter { $0.provider != spec.provider }
            #expect(missing(in: fewer) == Self.noSharedFolder.union([spec.provider]))
        }
        // Every store is one provider's, and its kind says whose.
        #expect(ChatStore.usual.count == ProviderSpec.all.flatMap(\.chatFolders).count)
        for store in ChatStore.usual { #expect(ProviderSpec.all.filter { $0.chatFolders.contains { $0.id == store.id } }.map(\.id) == [store.kind], "\(store.id)") }
    }

    @Test func usualAndExtraFoldersKeepTheirNamesPathsAndOrder() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        var config = Config(macID: "test", macTitle: "Test")
        // 1.0.1's stores come first, exactly as they were. The ones added since come after them, then the extra Claude folders.
        compare(Array(ChatStore.usual.prefix(Frozen.ChatStore.usual.count)), Frozen.ChatStore.usual)
        compare(ChatStore.usual, Frozen.ChatStore.usual.map(Added.init) + Added.usual)
        #expect(ChatStore.transcripts == Frozen.ChatStore.transcripts)
        compare(ChatStore.all(config), Added.all(config))
        config.extraClaudeConfigDirs = ["one/work", "two/work", "one/work", "More chats"].map { home.appending(path: $0).path }
        compare(ChatStore.all(config), Added.all(config))
    }

    /// A Mac on 1.0.1 decides by its own `kind` which of another Mac's stores it copies, and copies only kinds it has itself.
    /// It must pass over every store added since, never take one for its own kind, and never count one as a fault. Nor is one of them
    /// copied for a Mac on 1.0.1, which names only its own kinds.
    @Test func aMacOn101NeverCopiesAStoreItDoesNotKnow() throws {
        var config = Config(macID: "test", macTitle: "Test")
        config.extraClaudeConfigDirs = ["/one/work", "/More chats"]
        let old = Set(Frozen.ChatStore.all(config).map(\.kind))
        #expect(old == ["claude", "codex", "antigravity"])
        let added = ChatStore.usual.filter { s in !Frozen.ChatStore.usual.contains { $0.id == s.id } }
        #expect(added.map(\.id) == Added.usual.map(\.id))
        for s in added {
            let there = Frozen.ChatStore(id: s.id, path: s.path)
            #expect(Frozen.isPlainStore(there), "\(s.id)")              // passed over, not a fault
            #expect(!old.contains(there.kind), "\(s.id)")              // never copied by a Mac on 1.0.1
            #expect(!old.contains(s.kind), "\(s.id)")                  // never copied for one
            #expect(Provider(rawValue: s.kind) != nil && ![Provider.claude, .codex, .antigravity].contains(Provider(rawValue: s.kind)), "\(s.id)")
        }
    }

    private func compare(_ stores: [ChatStore], _ expected: [Added]) {
        #expect(stores.map(\.id) == expected.map(\.id))
        #expect(stores.map(\.path) == expected.map(\.path))
        #expect(stores.map(\.kind) == expected.map(\.kind))
    }
    private func compare(_ stores: [ChatStore], _ expected: [Frozen.ChatStore]) { compare(stores, expected.map(Added.init)) }

    @Test func prefixesNeedNoSeparatorAndUnknownNamesSurvive() {
        for id in ["", "unknown", "other-claude", "Claude", "claude", "claudecodex", "codexbar", "antigravity2"] {
            let store = ChatStore(id: id, path: "unused")
            #expect(store.kind == Frozen.ChatStore(id: id, path: "unused").kind)
        }
    }
}

/// The stores added in 1.0.2, after 1.0.1's, with the kind each has now. OpenCode and Muse Code have none (`noSharedFolder`).
private struct Added {
    var id: String, path: String, kind: String
    init(id: String, path: String, kind: String) { self.id = id; self.path = path; self.kind = kind }
    init(_ s: Frozen.ChatStore) { self.init(id: s.id, path: s.path, kind: s.kind) }
    static let usual: [Added] = [.init(id: "grok-sessions", path: "~/.grok/sessions", kind: "grok"),
                                 .init(id: "gemini-tmp", path: "~/.gemini/tmp", kind: "gemini"), .init(id: "gemini-sandbox-tmp", path: "~/.cache/.gemini/tmp", kind: "gemini"),
                                 .init(id: "copilot-sessions", path: "~/.copilot/session-state", kind: "copilot")]
    /// 1.0.1's list, with the added stores between its usual ones and the extra Claude folders.
    static func all(_ c: Config) -> [Added] {
        let old = Frozen.ChatStore.all(c).map(Added.init), n = Frozen.ChatStore.usual.count
        return Array(old.prefix(n)) + usual + old.dropFirst(n)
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
/// From SyncKit/SyncEngine.swift at 30eda116: a store that is not plain is a fault there, one that is plain and of a kind it lacks is passed over.
static func isPlainStore(_ s: ChatStore) -> Bool { !s.id.isEmpty && Text.slug(s.id) == s.id && (s.path.hasPrefix("/") || s.path.hasPrefix("~/")) }
}
