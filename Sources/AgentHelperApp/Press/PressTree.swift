import AppKit
import ApplicationServices

/// One thing in our own windows as VoiceOver has it. A program may read its own tree without any permission.
struct PressNode {
    var role = "", subrole = "", name = "", help = "", value = "", isOn = true, isChosen = false, frame = CGRect.zero, actions: [String] = []
    var ups: [String] = [], clip: CGRect?, owner = CGRect.zero, ownerRole = "", canChoose = false, hasKeys = false, place = 0
    var element: AXUIElement!
    /// The thing itself, when macOS hands out none of our windows.
    var own: (any NSAccessibilityProtocol)?
    static let kinds: Set = ["AXButton", "AXCheckBox", "AXRadioButton", "AXMenuButton", "AXPopUpButton", "AXTextField", "AXTextArea", "AXSlider", "AXIncrementor", "AXStepper", "AXLink", "AXDisclosureTriangle", "AXComboBox", "AXColorWell", "AXDateField"]
    static let fields: Set = ["AXTextField", "AXTextArea", "AXComboBox"]
    /// The window's own three buttons and the parts of a scroll bar are macOS's.
    var isPressed: Bool {
        if ["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton", "AXToolbarButton"].contains(subrole) || role == "AXStaticText" && (ups.last == "AXWindow" || ups.last == "AXToolbar") || ups.contains("AXScrollBar") || ups.contains("AXMenu") { return false }
        if role == "AXRow" { return canChoose }
        if role == "AXCell" || role == "AXWindow" || role == "AXSheet" || role == "AXScrollArea" || role == "AXSplitter" { return false }
        return Self.kinds.contains(role) || actions.contains("AXPress")
    }
    /// The same thing in a window made anew from the same data.
    var key: String { "\(role)|\(plain)|\(place)" }
    /// Times and amounts move on between two windows.
    var plain: String { name.replacing(#/[0-9]+/#, with: "#") }
    var isSidebar: Bool { ups.contains("AXOutline") && ownerRole == "AXWindow" && frame.minX - owner.minX < 60 && frame.width < 240 }
    var spoken: String { "\(role)|\(name)|\(value)|\(isOn)|\(isChosen)|\(Int(frame.minX)),\(Int(frame.minY)),\(Int(frame.width)),\(Int(frame.height))" }
}

@MainActor enum PressTree {
    private static let me = AXUIElementCreateApplication(getpid())
    private static let wanted = ["AXRole", "AXSubrole", "AXTitle", "AXDescription", "AXHelp", "AXValue", "AXEnabled", "AXSelected", "AXFrame", "AXChildren", "AXTitleUIElement", "AXFocused", "AXPlaceholderValue"]
    static func wake() { AXUIElementSetAttributeValue(me, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue) }
    static func one(_ e: AXUIElement, _ k: String) -> Any? { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(e, k as CFString, &v) == .success ? v : nil }
    /// Every window that is open, from the top left to the end, as VoiceOver goes.
    static func read() -> [PressNode] {
        var out: [PressNode] = [], seen: [String: Int] = [:]
        var tops = (one(me, "AXWindows") as? [AXUIElement]) ?? []; if tops.isEmpty { tops = ((one(me, "AXChildren") as? [AXUIElement]) ?? []).filter { (one($0, "AXRole") as? String) != "AXMenuBar" } }
        // While the screen is locked macOS answers with the program itself in place of each window. Then the things are asked directly.
        if tops.allSatisfy({ (one($0, "AXRole") as? String) == "AXApplication" }) { for w in NSApp.orderedWindows + NSApp.windows.filter({ w in !NSApp.orderedWindows.contains { $0 === w } }) where w.isVisible { walk(own: w, [], nil, .zero, "", 0, &out) } }
        else { for w in tops { walk(w, [], nil, .zero, "", 0, &out) } }
        for i in out.indices { let k = out[i].role + "|" + out[i].plain; out[i].place = seen[k, default: 0]; seen[k, default: 0] += 1 }
        return out
    }
    private static func walk(_ e: AXUIElement, _ ups: [String], _ clip: CGRect?, _ owner: CGRect, _ ownerRole: String, _ depth: Int, _ out: inout [PressNode]) {
        guard depth < 40, out.count < 6000 else { return }
        var raw: CFArray?; guard AXUIElementCopyMultipleAttributeValues(e, wanted as CFArray, [], &raw) == .success, let v = raw as? [AnyObject], v.count == wanted.count else { return }
        func text(_ i: Int) -> String { (v[i] as? String) ?? "" }
        var n = PressNode(); n.element = e; n.role = text(0); n.subrole = text(1); n.name = text(2).isEmpty ? text(3) : text(2); n.help = text(4).isEmpty ? text(12) : text(4)
        if n.name.isEmpty, CFGetTypeID(v[10]) == AXUIElementGetTypeID() { let t = v[10] as! AXUIElement; n.name = (one(t, "AXValue") as? String) ?? (one(t, "AXTitle") as? String) ?? "" }
        if let s = v[5] as? String { n.value = s } else if let s = v[5] as? NSNumber { n.value = s.stringValue } else if let s = v[5] as? NSAttributedString { n.value = s.string }
        n.isOn = (v[6] as? Bool) ?? true; n.hasKeys = (v[11] as? Bool) ?? false; n.isChosen = (v[7] as? Bool) ?? false; n.ups = ups; n.clip = clip; n.owner = owner; n.ownerRole = ownerRole
        if CFGetTypeID(v[8]) == AXValueGetTypeID() { AXValueGetValue(v[8] as! AXValue, .cgRect, &n.frame) }; if ![n.frame.minX, n.frame.minY, n.frame.width, n.frame.height].allSatisfy({ $0.isFinite && abs($0) < 1e6 }) { n.frame = .zero }
        var a: CFArray?; if AXUIElementCopyActionNames(e, &a) == .success { n.actions = Array(Set((a as? [String]) ?? [])).sorted() }
        if n.role == "AXRow" { var can = DarwinBoolean(false); AXUIElementIsAttributeSettable(e, "AXSelected" as CFString, &can); n.canChoose = can.boolValue && !(ups.last == "AXList") }
        if ["AXMenuBar", "AXMenu"].contains(n.role) { return }
        let isOwner = ["AXWindow", "AXSheet", "AXPopover", "AXDialog"].contains(n.role); if isOwner { n.owner = n.frame; n.ownerRole = n.role }
        let at = out.count; out.append(n)
        let box = n.role == "AXScrollArea" ? n.frame.intersection(clip ?? .infinite) : isOwner ? nil : clip
        for c in (v[9] as? [AXUIElement]) ?? [] { walk(c, ups + [n.role], box, n.owner, n.ownerRole, depth + 1, &out) }
        // A row is called what stands in it.
        if n.role == "AXRow", n.name.isEmpty { out[at].name = String(out[(at + 1)...].lazy.compactMap { [$0.name, $0.value].first { !$0.isEmpty } }.prefix(3).joined(separator: ", ").prefix(90)) }
    }
    /// SwiftUI's own things answer everything VoiceOver asks, but do not say that they follow the protocol.
    private static func spoken(_ child: Any) -> (any NSAccessibilityProtocol)? {
        if let c = child as? any NSAccessibilityProtocol { return c }
        let asked = [#selector(NSAccessibilityProtocol.accessibilityChildren), #selector(NSAccessibilityProtocol.accessibilityRole), NSSelectorFromString("accessibilityFrame"), #selector(NSAccessibilityProtocol.accessibilityLabel), #selector(NSAccessibilityProtocol.accessibilityValue)]
        guard let c = child as? NSObject, asked.allSatisfy(c.responds) else { return nil }
        return unsafeBitCast(c, to: (any NSAccessibilityProtocol).self)
    }
    private static func walk(own e: any NSAccessibilityProtocol, _ ups: [String], _ clip: CGRect?, _ owner: CGRect, _ ownerRole: String, _ depth: Int, _ out: inout [PressNode]) {
        guard depth < 60, out.count < 6000 else { return }
        func can(_ s: Selector) -> Bool { (e as AnyObject).responds(to: s) }
        var n = PressNode(); n.own = e; n.role = e.accessibilityRole()?.rawValue ?? ""
        if can(#selector(NSAccessibilityProtocol.accessibilitySubrole)) { n.subrole = e.accessibilitySubrole()?.rawValue ?? "" }
        let title = can(#selector(NSAccessibilityProtocol.accessibilityTitle)) ? e.accessibilityTitle() ?? "" : "", help = can(#selector(NSAccessibilityProtocol.accessibilityHelp)) ? e.accessibilityHelp() ?? "" : ""
        n.name = title.isEmpty ? e.accessibilityLabel() ?? "" : title; n.help = help.isEmpty && can(#selector(NSAccessibilityProtocol.accessibilityPlaceholderValue)) ? e.accessibilityPlaceholderValue() ?? "" : help
        if n.name.isEmpty, can(#selector(NSAccessibilityProtocol.accessibilityTitleUIElement)), let t = e.accessibilityTitleUIElement().flatMap(spoken) { n.name = (t.accessibilityValue() as? String) ?? t.accessibilityLabel() ?? "" }
        let v = e.accessibilityValue(); if let s = v as? String { n.value = s } else if let s = v as? NSNumber { n.value = s.stringValue } else if let s = v as? NSAttributedString { n.value = s.string }
        if can(#selector(NSAccessibilityProtocol.isAccessibilityEnabled)) { n.isOn = e.isAccessibilityEnabled() || !PressNode.kinds.contains(n.role) }
        if can(#selector(NSAccessibilityProtocol.isAccessibilitySelected)) { n.isChosen = e.isAccessibilitySelected() }; if can(#selector(NSAccessibilityProtocol.isAccessibilityFocused)) { n.hasKeys = e.isAccessibilityFocused() }
        // From the top of the screen, as VoiceOver has it.
        let f = e.accessibilityFrame(), top = NSScreen.screens.first?.frame.height ?? 0
        if [f.minX, f.minY, f.width, f.height].allSatisfy({ $0.isFinite && abs($0) < 1e6 }) { n.frame = .init(x: f.minX, y: top - f.maxY, width: f.width, height: f.height) }
        n.ups = ups; n.clip = clip; n.owner = owner; n.ownerRole = ownerRole; if PressNode.kinds.contains(n.role) { n.actions = ["AXPress"] }; n.canChoose = n.role == "AXRow" && ups.last != "AXList"
        if ["AXMenuBar", "AXMenu"].contains(n.role) { return }
        let isOwner = ["AXWindow", "AXSheet", "AXPopover", "AXDialog"].contains(n.role); if isOwner { n.owner = n.frame; n.ownerRole = n.role }
        let at = out.count; out.append(n); let box = n.role == "AXScrollArea" ? n.frame.intersection(clip ?? .infinite) : isOwner ? nil : clip
        for c in NSAccessibility.unignoredChildren(from: e.accessibilityChildren() ?? []).compactMap(spoken) { walk(own: c, ups + [n.role], box, n.owner, n.ownerRole, depth + 1, &out) }
        if n.role == "AXRow", n.name.isEmpty { out[at].name = String(out[(at + 1)...].lazy.compactMap { [$0.name, $0.value].first { !$0.isEmpty } }.prefix(3).joined(separator: ", ").prefix(90)) }
    }
    /// What the keys go to: the innermost thing that says so.
    static func focused(_ all: [PressNode]? = nil) -> PressNode? { (all ?? read()).last { $0.hasKeys && $0.role != "AXWindow" } }
    static func show(_ n: PressNode) { if let e = n.element { AXUIElementPerformAction(e, "AXScrollToVisible" as CFString) } }
    static func focus(_ n: PressNode) { if let o = n.own { o.setAccessibilityFocused(true) } else if let e = n.element { AXUIElementSetAttributeValue(e, "AXFocused" as CFString, kCFBooleanTrue) } }
    static func press(_ n: PressNode) -> Bool { if let o = n.own { return o.accessibilityPerformPress() }; return n.element.map { AXUIElementPerformAction($0, "AXPress" as CFString) == .success } ?? false }
    /// The buttons that Return and Escape stand for.
    static func has(_ what: String, in w: PressNode) -> Bool { if let o = w.own { return (what == "AXDefaultButton" ? o.accessibilityDefaultButton() : o.accessibilityCancelButton()) != nil }; return w.element.map { one($0, what) != nil } ?? false }
}
