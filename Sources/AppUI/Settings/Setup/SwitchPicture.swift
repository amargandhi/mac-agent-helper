import SwiftUI
import struct SwiftUI.Text

/// The one switch macOS leaves to the person, drawn where it is: the list in System Settings, our icon, our name, and a pointer that turns it on.
/// It shows the way three times and then rests with the switch on and a ring round it. With Reduce Motion, and in a still picture, it is there like that from the start.
struct SwitchPicture: View {
    /// Which list of System Settings it is.
    var place = SetupWord.switchPlace, plays = true
    private enum Step { case away, there, on }
    @State private var step = Step.on
    @Environment(\.accessibilityReduceMotion) private var isStill
    private static let width: CGFloat = 400, row: CGFloat = 46
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(place).font(PanelLook.strong)
            VStack(spacing: 0) {
                other(118); Divider().padding(.leading, 50); mine; Divider().padding(.leading, 50); other(84)
            }
            .background(.background.opacity(0.7), in: .rect(cornerRadius: 9)).overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(.primary.opacity(0.08)) }
        }
        .padding(16).frame(width: Self.width).background(.primary.opacity(0.045), in: .rect(cornerRadius: 14))
        // It looks like a switch, so a click on it goes to the real one, as the button below does.
        .contentShape(.rect(cornerRadius: 14)).onTapGesture { if plays { HelperApproval.open() } }.help(SettingsWords.openLoginItems)
        // The title and the sentence over it say the same in words.
        .accessibilityHidden(true)
        .task(id: isStill) {
            guard plays, !isStill else { step = .on; return }
            for _ in 0..<3 {
                withAnimation(Motion.quick) { step = .away }; guard await rests(0.8) else { return }
                withAnimation(Motion.turn) { step = .there }; guard await rests(0.55) else { return }
                withAnimation(Motion.flip) { step = .on }; guard await rests(1.8) else { return }
            }
        }
    }
    private func rests(_ s: Double) async -> Bool { try? await Task.sleep(for: .seconds(s)); return !Task.isCancelled }
    private var mine: some View {
        HStack(spacing: 10) {
            AppMark(plays: false).frame(width: 28, height: 28)
            Text(SettingsWords.app).font(PanelLook.name).lineLimit(1); Spacer(minLength: 8)
            toggle(step == .on)
                .overlay { Capsule().strokeBorder(.tint.opacity(0.45), lineWidth: 3).padding(-5).opacity(step == .on ? 1 : 0).scaleEffect(step == .on ? 1 : 1.25) }
                .overlay { Image(systemName: "pointer.arrow").font(.system(size: 19)).foregroundStyle(.primary).shadow(color: .black.opacity(0.25), radius: 1.5, y: 1).offset(x: step == .away ? 26 : 12, y: step == .away ? 58 : 14).opacity(step == .away ? 0 : 1) }
        }
        .padding(.horizontal, 12).frame(height: Self.row).background(.tint.opacity(0.08))
    }
    private func toggle(_ on: Bool) -> some View {
        Capsule().fill(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary.opacity(0.18))).frame(width: 36, height: 21)
            .overlay(alignment: on ? .trailing : .leading) { Circle().fill(.white).shadow(color: .black.opacity(0.2), radius: 1, y: 0.5).padding(2) }
    }
    /// Somebody else's app: only that there is one.
    private func other(_ width: CGFloat) -> some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 7).fill(.primary.opacity(0.1)).frame(width: 28, height: 28)
            Capsule().fill(.primary.opacity(0.1)).frame(width: width, height: 8); Spacer(minLength: 8)
            Capsule().fill(.primary.opacity(0.1)).frame(width: 36, height: 21)
        }
        .padding(.horizontal, 12).frame(height: Self.row)
    }
}
