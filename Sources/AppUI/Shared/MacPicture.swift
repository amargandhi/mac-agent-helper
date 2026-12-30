import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Apple's own picture of the exact Mac, from the code it gives for its model. The line icon stands in when the code is not known here, such as for a Mac newer than this system.
/// At 16 points and under a photo of a silver Mac is a smudge, so there it is a sign in one colour.
struct MacPicture: View {
    let code: String?, symbol: String, size: CGFloat
    /// The picture at a small size too, where every other line of the page has it.
    var isPhoto = false
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Group {
            if size <= 16, !isPhoto { Image(systemName: Self.sign(symbol)).font(.system(size: Self.points(symbol) * size / 15)).foregroundStyle(PanelLook.quiet).frame(width: size + 1) }
            else if let i = Self.picture(code) ?? Self.picture(Self.kin[symbol]) { Image(nsImage: i).resizable().interpolation(.high).scaledToFit().frame(width: size, height: size).shadow(color: .black.opacity(scheme == .dark ? 0 : 0.45), radius: 0.6) }      // a silver Mac on a light ground needs an edge
            else { Image(systemName: Self.any).font(.system(size: size * 0.5)).foregroundStyle(PanelLook.quiet).frame(width: size) }
        }
        .accessibilityHidden(true)      // the Mac's name is beside it
    }
    /// A Mac whose exact model is not known, but its kind is, looks like one of its kind, so the same Mac has the same picture on every page.
    static let kin = [Symbols.laptop: "Mac16,1", Symbols.macMini: "Mac16,10", Symbols.macStudio: "Mac16,9", Symbols.macPro: "Mac14,8"]
    /// Some Mac, and no more is said: a screen on a desk would be a guess.
    static let any = "desktopcomputer.and.macbook"
    /// Filled where the outline would be a hairline, and each at the size that makes it as large to the eye as the others.
    static func sign(_ s: String) -> String { s == Symbols.macMini || s == Symbols.macStudio ? s + ".fill" : s == Symbols.laptop ? "laptopcomputer" : s }
    static func points(_ s: String) -> CGFloat { s == Symbols.macMini ? 10.5 : s == Symbols.macStudio ? 10 : s == Symbols.macPro ? 8.5 : 9.5 }
    @MainActor private static var known: [String: NSImage?] = [:]
    @MainActor static func picture(_ code: String?) -> NSImage? {
        guard let code, code.count < 24, code.contains("Mac") else { return nil }
        if let k = known[code] { return k }
        let type = UTType(tag: code, tagClass: UTTagClass(rawValue: "com.apple.device-model-code"), conformingTo: nil)
        let i = type.flatMap { $0.isDynamic ? nil : NSWorkspace.shared.icon(for: $0) }
        known[code] = i; return i
    }
    /// What Apple calls this model, such as "Mac mini". nil when the code is not known here.
    @MainActor static func name(_ code: String?) -> String? {
        guard let code, code.count < 24, code.contains("Mac"), let t = UTType(tag: code, tagClass: UTTagClass(rawValue: "com.apple.device-model-code"), conformingTo: nil), !t.isDynamic else { return nil }
        return t.localizedDescription
    }
}
