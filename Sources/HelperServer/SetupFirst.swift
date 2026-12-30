import Darwin
import Foundation
import HelperCore

extension SetupPicture {
    /// A new Mac on which no person has chosen anything yet. Until set-up is finished here, an agent that passes on the owner's words may make the choices of
    /// the set-up itself, whatever its level. Not over SSH, and not sharing chats. What only a person can do stays so, its level is never raised, and all of it can be undone.
    var isNew: Bool { config.startedNew == true && !config.setupDone && marks["access.level"] == nil && !marks.values.contains { $0.by == .person } }
    func isOpenNow(_ s: SetupSpec) -> Bool { isNew && !s.askOnly && s.id != "access.level" }
    /// Words that are passed on cannot be checked and shared chats cannot be called back, so this one takes a person's click on every Mac.
    func startsSharing(_ s: SetupSpec, _ v: JSONValue) -> Bool {
        guard ["macs.share_chats", "macs.others"].contains(s.id) else { return false }
        let v = (try? SetupFields.tidy(v, for: s, found: choices(s))) ?? v        // an undo is not read again, so a value that cannot be read still counts for what it says
        if s.id == "macs.share_chats" { return v == true && value(s) != true }
        return Router.macs(whole(v)).contains { m in m["shareChats"] == true && config.peers.first { $0.id == m["id"]?.string }.map(sharing.allows) != true }
    }
    /// The agent that has chosen something here may also say that it is finished.
    func mayEnd(_ who: Who) -> Bool { isNew && who.isHere && progress.map { $0.agent == who.author && $0.run == who.run && !$0.done.isEmpty } == true }
}
extension SetupDesk {
    /// Only while the app that said it still runs.
    var window: SetupWindow? { shown.flatMap { kill($0.pid, 0) == 0 ? $0 : nil } }
}
extension Router {
    /// The question on the screen in one line, with the way to answer it.
    static func words(_ w: SetupWindow) -> String {
        switch w.page {
        case .start: return "On the screen: the first page of set-up, before the questions."
        case .agent: return "On the screen: what an agent does, as it does it."
        case .done: return "On the screen: the end of set-up, with what is left."
        case .ask:
            let g = w.group ?? "", at = w.number.flatMap { n in w.count.map { "question \(n) of \($0), " } } ?? "", title = SetupFields.groups.first { $0.id == g }?.title ?? g
            return "On the screen: \(at)\(title). Answer it with \((SetupWindow.fields[g] ?? []).joined(separator: ", ")): MacAgentHelper setup \(g)"
        }
    }
}
