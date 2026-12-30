import SwiftUI

/// Key on the left, value on the right.
struct KeyValueRow: View {
    let key: String, value: String; var tone: Tone = .normal
    init(_ key: String, _ value: String, tone: Tone = .normal) { self.key = key; self.value = value; self.tone = tone }
    init(key: String, value: String, tone: Tone = .normal) { self.init(key, value, tone: tone) }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(key).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            StatusWord(value, tone: tone).multilineTextAlignment(.trailing).layoutPriority(1)
        }
        .font(Look.body).padding(.vertical, 2).accessibilityElement(children: .combine)
    }
}

/// A word that carries a status. Warnings and faults get a symbol too, so colour is never the only sign.
struct StatusWord: View {
    let text: String; var tone: Tone = .normal
    init(_ text: String, tone: Tone = .normal) { self.text = text; self.tone = tone }
    init(text: String, tone: Tone = .normal) { self.init(text, tone: tone) }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if tone == .warn || tone == .bad { Image(systemName: Symbols.warning).font(.system(size: 9)).accessibilityLabel(tone == .bad ? say("Rows.problem") : say("Rows.warning")) }
            Text(text).monospacedDigit().fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(tone.color)
    }
}

/// A bordered card with a title and an optional small note on the right.
struct SectionCard<Content: View>: View {
    var title: String?, note: String?; @ViewBuilder var content: Content
    init(_ title: String? = nil, note: String? = nil, @ViewBuilder content: () -> Content) { self.title = title; self.note = note; self.content = content() }
    init(title: String?, note: String? = nil, @ViewBuilder content: () -> Content) { self.init(title, note: note, content: content) }
    var body: some View {
        VStack(alignment: .leading, spacing: Look.gap) {
            if title != nil || note != nil {
                HStack(alignment: .firstTextBaseline) {
                    if let title { Text(title).font(Look.strong).accessibilityAddTraits(.isHeader) }
                    Spacer(minLength: 8)
                    if let note { Text(note).font(Look.small).foregroundStyle(.secondary) }
                }
            }
            content
        }
        .font(Look.body).padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Look.ground, in: .rect(cornerRadius: Look.cardCorner))
        .overlay { RoundedRectangle(cornerRadius: Look.cardCorner).strokeBorder(Look.hairline) }
    }
}

/// Says why something is empty, instead of leaving a blank.
struct EmptyNote: View {
    let text: String; var symbol: String?
    init(_ text: String, symbol: String? = nil) { self.text = text; self.symbol = symbol }
    init(text: String, symbol: String? = nil) { self.init(text, symbol: symbol) }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let symbol { Image(systemName: symbol).accessibilityHidden(true) }
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(Look.small).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
    }
}
struct Hairline: View { var body: some View { Look.hairline.frame(height: 1).accessibilityHidden(true) } }
