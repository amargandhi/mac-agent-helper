import Foundation
import HelperCore

/// `MacAgentHelper can ssh`: which agent commands another Mac's SSH command would find here. The person's own start-up files decide that, so they are run, as SSH runs them, and never changed.
extension CanProbe {
    /// The folders these commands are usually kept in.
    static let commandFolders = ["~/.local/bin", "/opt/homebrew/bin", "~/.npm-global/bin", "/usr/local/bin"]
    /// `look`: what each way finds. nil means that shell did not finish.
    static func ssh(home: String = NSHomeDirectory(), shell: String = SSHFinds.shell(), folders: [String] = commandFolders, look: @escaping (SSHFinds.Way) -> [String: String]?) -> [CanCheck] {
        let ways = SSHFinds.Way.allCases, got = together(ways.map { w in { Optional(look(w)) } }), found = Dictionary(uniqueKeysWithValues: zip(ways, got)), all = AgentTools.commands.map(\.id)
        // Only the usual folders are named. Any other place is somebody's own.
        let at = Dictionary(uniqueKeysWithValues: all.compactMap { c in folders.first { access(($0 as NSString).replacingOccurrences(of: "~", with: home) + "/" + c, X_OK) == 0 }.map { (c, $0) } })
        let here = all.filter { c in at[c] != nil || got.contains { $0?[c] != nil } }, name = (shell as NSString).lastPathComponent
        func list(_ s: [String], _ t: ListFormatStyle<StringStyle, [String]>.ListType = .and) -> String { s.formatted(.list(type: t).locale(Locale(identifier: "en_GB"))) }
        return ways.map { w in
            let said: String, file: String
            switch w {
            case .plain: said = "A command sent over SSH"; file = name == "zsh" ? "~/.zshenv" : name == "bash" ? "~/.bashrc" : "the \(Text.safe(name, max: 20)) settings"
            case .sh: said = "sh -lc over SSH, as T3 Code does"; file = "~/.profile"
            case .login: said = "\(Text.safe(name, max: 20)) -lc over SSH, a login shell"; file = name == "zsh" ? "~/.zprofile" : name == "bash" ? "~/.bash_profile" : "the \(Text.safe(name, max: 20)) settings"
            }
            func made(_ a: CanCheck.Answer, _ why: String, _ next: String? = nil) -> CanCheck { CanCheck("ssh", w.rawValue, said, a, why, next: next) }
            guard let mine = found[w] ?? nil else { return made(.unknown, "The shell did not finish starting, so what it finds is not known.", "Try again: MacAgentHelper can ssh") }
            guard !here.isEmpty else { return made(.unknown, "None of the agent commands was found on this Mac in any way.") }
            let has = here.filter { mine[$0] != nil }, lost = here.filter { mine[$0] == nil }
            guard !lost.isEmpty else { return made(.yes, "Finds \(list(has)).") }
            let where_ = commandFolders.filter { f in lost.contains { at[$0] == f } }
            var next: [String] = []
            // A way that works now comes before a change to anybody's files.
            if w != .login, let l = found[.login] ?? nil, lost.allSatisfy({ l[$0] != nil }) { next.append("Send it through a login shell: ssh MAC '\(Text.safe(name, max: 20)) -lc \"\(lost[0])\"'.") }
            next.append(where_.isEmpty ? "The owner can add their folder to PATH in \(file)." : "The owner can add \(list(where_)) to PATH in \(file).")
            var c = made(.no, "\(has.isEmpty ? "Finds none of them" : "Finds \(list(has))"). Installed but not found: \(list(lost)). \(where_.isEmpty ? "Their folder is" : "\(list(where_)) \(where_.count == 1 ? "is" : "are")") not in the PATH this way.", next.joined(separator: " "))
            c.ids = lost; return c
        }
    }
    func ssh() -> [CanCheck] { let t = max(limit, 4); return Self.ssh { SSHFinds.look($0, limit: t) } }
}
