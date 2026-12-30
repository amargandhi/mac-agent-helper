import SwiftUI
import HelperCore
import HelperFacts

/// The helper's sentences in the reader's language. Any that this app has no words for stay in the English the helper sent.
extension Said {
    /// Another Mac sends the code. Only a plain one is looked up.
    func words(in language: Language = .current) -> String? {
        guard code.count <= 60, code.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "_") }), !values.contains(.unknown), values.count <= 6 else { return nil }
        return language.text("Helper.\(code)", values.map { v in
            switch v {
            case .text(let s): Text.safe(s, max: 60); case .count(let n): n; case .percent(let v): Figures.percent(v / 100); case .bytes(let b): Figures.bytes(b)
            case .decimal(let v): v.formatted(.number.precision(.fractionLength(1)).locale(language.locale)); case .seconds(let s): Figures.span(s); case .time(let d): Figures.when(d, now: Date()); case .unknown: ""
            }
        })
    }
}
extension VPNReport.State { var title: String { say("Helper.vpn.\(rawValue)") } }
extension HistoryKind { var words: String { Language.current.text("Field.kind.\(rawValue)", []) ?? title } }
extension UsageGroup {
    var words: String { switch self { case .model: ChatWords.field(.model); case .app: ChatWords.field(.app); case .project: ChatWords.field(.project); case .account: ChatWords.field(.account); case .mac: ChatWords.field(.mac); case .provider: SettingsWords.byVendor; default: title } }
}
extension Connection.Kind { var words: String { say("Helper.connection.\(rawValue)") } }
extension Connection.Signal { var words: String { say("Helper.signal.\(rawValue)") } }
extension Room.Reason { var words: String { said?.words() ?? Text.safe(text, max: 120) } }
/// What people read under "Ready for agents", in the menu and in the main window alike: Ready, Limited, Unavailable or Unknown.
extension Room.Answer { var title: String { switch self { case .yes: say("Helper.room.yes"); case .tight: say("Helper.room.tight"); case .no: say("Helper.room.no"); case .unknown: say("Helper.room.unknown") } } }
/// Why not, in two or three words, for a row.
extension ReadyReason { var words: String { say("Ready.\(rawValue)") } }
extension Room.Reason { var short: String { ReadyReason(self)?.words ?? words } }
/// The word and a shape that says the same in black and white. The main window has the same ones as the menu.
struct ReadyMark: View {
    let answer: Room.Answer, word: String
    static func symbol(_ a: Room.Answer) -> String { switch a { case .yes: "checkmark.circle.fill"; case .tight: "circle.lefthalf.filled"; case .no: "minus.circle"; case .unknown: Symbols.unknown } }
    var body: some View {
        HStack(spacing: 5) {
            Text(word).lineLimit(1)
            Image(systemName: Self.symbol(answer)).imageScale(.medium).foregroundStyle(answer == .yes ? AnyShapeStyle(Hue.mac.solid) : AnyShapeStyle(PanelLook.quiet)).accessibilityHidden(true)
        }.font(ChartType.small).foregroundStyle(answer == .unknown ? AnyShapeStyle(PanelLook.quiet) : AnyShapeStyle(.primary)).fixedSize()
    }
}
