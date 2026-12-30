import Foundation
import HelperCore

/// Shows what the helper says is due, and decides nothing: which, when, how many together and whether another Mac has told it are the helper's (HelperCore/Notices.swift).
/// The helper writes the ids that are ready into the file the menu bar icon is read from, so nothing is asked while there is nothing to tell.
@MainActor public protocol NewsSource {
    /// Something is ready to be shown.
    func isReady() -> Bool
    /// `take` hands it out once and `seen` says that the owner looks at the app. nil: no answer.
    func news(_ action: String, early: Bool) async -> [NoticeGroup]?
}
@MainActor public final class NewsSender {
    private let source: NewsSource, isLookedAt: () -> Bool, isBusy: () -> Bool, access: () async -> NoticeAccess
    private let show: (_ id: String, _ title: String, _ body: String, _ sound: Bool) async throws -> Void, remove: ([String]) -> Void
    private var isWorking = false, isStale = false, next = 0
    /// One about Keep awake may be on show: from before this start, or since. Taking it away is a message to another program, so it is not sent for nothing after every reading.
    private var mayShowAwake = true
    static let awake = "awake", ids = (0..<5).map { "news-\($0)" }      // the sixth takes the place of the first, so they never pile up

    /// `isBusy`: a notification about requests is being put together, and takes these along.
    public init(source: NewsSource, isLookedAt: @escaping () -> Bool, isBusy: @escaping () -> Bool, access: @escaping () async -> NoticeAccess, show: @escaping (String, String, String, Bool) async throws -> Void, remove: @escaping ([String]) -> Void) {
        self.source = source; self.isLookedAt = isLookedAt; self.isBusy = isBusy; self.access = access; self.show = show; self.remove = remove
    }
    /// After every reading. `isPaused`: Keep awake is interrupted now. When it no longer is, its notification goes.
    public func update(isPaused: Bool) {
        if !isPaused, mayShowAwake { mayShowAwake = false; remove([Self.awake]) }; isStale = true; guard !isWorking else { return }; isWorking = true
        Task { while isStale { isStale = false; await look() }; isWorking = false }
    }
    private func look() async {
        guard source.isReady(), !isBusy() else { return }
        if isLookedAt() { _ = await source.news("seen", early: false) }
        for g in await source.news("take", early: false) ?? [] { await present(g) }
    }
    private func present(_ g: NoticeGroup) async {
        guard let first = g.notices.first else { return }; let a = await access(); guard a.canShow else { return }
        let t = NewsWords.text(g.notices), id = first.known == .awake ? Self.awake : Self.ids[next]; if id != Self.awake { next = (next + 1) % Self.ids.count }
        do { try await show(id, t.title, t.body, g.sound && a.sound && a.desktop) } catch { NSLog("Mac Agent Helper could not show a notification: %@", error.localizedDescription) }
        if id == Self.awake { mayShowAwake = true }      // after it: until now there was nothing to take away
    }
    /// What goes along with a notification about requests. A pause of Keep awake stays one of its own, because it goes away again by itself.
    public func along() async -> [Notice] {
        var out: [Notice] = []; for g in await source.news("take", early: true) ?? [] { if g.notices.contains(where: { $0.known == .awake }) { await present(g) } else { out += g.notices } }
        return out
    }
    public func looked() { remove(Self.ids); Task { if source.isReady() { _ = await source.news("seen", early: false) } } }
}
extension HelperNotices: NewsSource {
    public func isReady() -> Bool {
        LocalFiles.signal(beside: self.socket)?.notices?.isEmpty == false
    }
    public func news(_ action: String, early: Bool) async -> [NoticeGroup]? {
        guard let d = await ask("notices", ["action": .string(action), "early": .bool(early)]) else { return nil }
        return try? Wire.decode([NoticeGroup].self, from: d["groups"] ?? .null)
    }
}
