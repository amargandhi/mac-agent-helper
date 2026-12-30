import AppKit
import AppUI

/// `--press read NAME`: what VoiceOver has on each screen, one line for each thing and in its order, and what is wrong with it. Presses nothing. One file for each screen, and read.md with the faults of all of them.
@MainActor enum PressRead {
    /// Things of macOS's own that stand in every window: its three buttons, its scroll bars, its menu bar.
    private static func isOurs(_ n: PressNode) -> Bool { !n.ups.contains("AXScrollBar") && n.role != "AXScrollBar" && !["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton"].contains(n.subrole) && !["AXSplitter", "AXValueIndicator", "AXMenuBar"].contains(n.role) }
    /// VoiceOver stops there: a text, a picture, a control, or a group that has something to say itself.
    static func isStop(_ n: PressNode) -> Bool { isOurs(n) && (["AXStaticText", "AXImage", "AXHeading", "AXProgressIndicator", "AXLevelIndicator"].contains(n.role) || n.isPressed || !n.name.isEmpty && !["AXWindow", "AXToolbar", "AXRow", "AXColumn", "AXTable", "AXOutline", "AXScrollArea", "AXSplitGroup"].contains(n.role)) }
    private static func words(_ n: PressNode) -> String { n.name.isEmpty ? n.value : n.name }

    static func lines(_ nodes: [PressNode]) -> [String] {
        nodes.filter(isOurs).map { n in
            var s = String(repeating: "  ", count: min(n.ups.count, 20)) + (isStop(n) ? "" : "- ") + n.role.dropFirst(2) + (n.subrole.isEmpty ? "" : ".\(n.subrole.dropFirst(2))")
            if !n.name.isEmpty { s += " “\(n.name)”" }; if !n.value.isEmpty { s += " = \(n.value.prefix(300))" }; if !n.help.isEmpty, n.help != n.name { s += " (help: \(n.help))" }
            if !n.isOn { s += " OFF" }; if n.isChosen { s += " CHOSEN" }; if n.hasKeys { s += " KEYS" }
            return s.replacing("\n", with: " / ") + "  @\(Int(n.frame.minX - n.owner.minX)),\(Int(n.frame.minY - n.owner.minY)) \(Int(n.frame.width))x\(Int(n.frame.height))"
        }
    }
    /// What a person who only hears it would miss or be misled by.
    static func faults(_ nodes: [PressNode]) -> [String] {
        var out: [String] = []; let all = nodes.filter(isStop); func at(_ n: PressNode) -> String { "\(Int(n.frame.minX - n.owner.minX)),\(Int(n.frame.minY - n.owner.minY))" }
        for n in all {
            if n.isPressed, n.name.trimmingCharacters(in: .whitespaces).isEmpty { out.append("a control without a name: \(n.role.dropFirst(2)) at \(at(n))\(n.value.isEmpty ? "" : ", only its value “\(n.value.prefix(40))”")\(n.help.isEmpty ? "" : ", help “\(n.help.prefix(60))”")") }
            if n.role == "AXImage" { out.append("a picture is read out: “\(words(n).prefix(60))” at \(at(n))") }
            if n.role == "AXStaticText", words(n).trimmingCharacters(in: .whitespaces).isEmpty { out.append("a text that says nothing at \(at(n))") }
            // "47M", "62%", "3": a figure of which nobody hears what it counts.
            if ["AXStaticText", "AXGroup", "AXHeading"].contains(n.role), words(n).wholeMatch(of: #/[~≈≥$+−-]*[0-9][0-9.,:]*\s?[%kKMBG]?/#) != nil { out.append("a figure alone: “\(words(n))” at \(at(n))") }
            if n.isPressed, n.role != "AXRow", n.frame.width < 1 || n.frame.height < 1 { out.append("a control without a size: “\(words(n).prefix(60))”") }
        }
        // Down the page and never back up, but for the top of a column to the right.
        for (a, b) in zip(all, all.dropFirst()) where a.owner == b.owner && a.clip == b.clip && b.frame.height > 0 && b.frame.maxY < a.frame.minY - 24 && b.frame.minX < a.frame.minX + 40 { out.append("jumps up from “\(words(a).prefix(40))” (\(at(a))) to “\(words(b).prefix(40))” (\(at(b)))") }
        return out
    }
    static func write(_ s: PressScene, _ nodes: [PressNode], cut: [(shown: String, whole: String?)], into f: URL) throws {
        let to = f.appending(path: "read"); try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
        let bad = faults(nodes) + cut.map { "cut off: “\($0.shown)”\($0.whole.map { ", whole “\($0.prefix(80))”" } ?? "")" }
        try Data((["\(s.name): \(nodes.count(where: isStop)) stops, \(bad.count) to look at"] + bad.map { "  ! " + $0 } + [""] + lines(nodes)).joined(separator: "\n").utf8).write(to: to.appending(path: s.name + ".txt"))
        print("\(s.name): \(nodes.count(where: isStop)) stops, \(bad.count) to look at"); for b in bad { print("  ! " + b) }; fflush(stdout)
    }
}
