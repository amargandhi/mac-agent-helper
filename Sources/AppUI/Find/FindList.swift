import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// What the search in the sidebar found, in the place of the pages. The arrow keys go through it, as in System Settings.
struct FindList: View {
    let store: DashStore, text: String
    @State private var chosen: FindEntry.ID?
    @State private var all: [FindEntry] = []
    var body: some View {
        let found = FindIndex.search(text, in: all)
        List(selection: $chosen) {
            ForEach(found) { e in
                VStack(alignment: .leading, spacing: 1) {
                    Text(e.title).lineLimit(2)
                    if !e.place.isEmpty { Text(e.place).font(PanelLook.note).foregroundStyle(.secondary).lineLimit(1) }
                }
                .padding(.vertical, 2).tag(e.id).accessibilityElement(children: .combine)
            }
        }
        .listStyle(.sidebar).accessibilityLabel(say("Find.results"))
        .overlay { if !all.isEmpty, found.isEmpty { ContentUnavailableView { Label(say("Find.none"), systemImage: "magnifyingglass") } description: { Text(say("Find.none.chats")) } actions: { Button(say("Find.chats")) { store.search = text; store.find() } } } }
        .onAppear { if all.isEmpty { all = AppFind.entries() } }
        .onChange(of: chosen) { _, id in if let e = found.first(where: { $0.id == id }) { AppFind.open(e.link, in: store) } }
        .onChange(of: text) { chosen = nil }
    }
    /// Return in the field opens the first one.
    static func first(_ text: String) -> FindEntry? { FindIndex.search(text, in: AppFind.entries(), most: 1).first }
}

/// In Settings: what is not here, each with the way to it. Made from the same enum as the pages.
struct ElsewhereCard: View {
    var body: some View {
        SettingsCard(say("Find.elsewhere")) {
            ForEach(SettingsTab.allCases.filter { Self.isShown($0) }) { t in line(t.home!.page.home == t.home ? t.title : t.home!.title, t.home!.page.home == t.home ? nil : t.home!.page.title, t.part.name, t.rawValue) }
            line("iCloud", SettingsTab.connections.title, "icloud", AppFind.iCloud)
        }
    }
    static func isShown(_ t: SettingsTab) -> Bool { t.home.map { (DashPage.main + DashPage.extras).contains($0.page) } ?? false }
    private func line(_ title: String, _ place: String?, _ symbol: String, _ link: String) -> some View {
        SettingsLine(title, place, icon: { LineSymbol(symbol) }) { Button(say("Find.open")) { AppFind.open(link, in: nil) }.fixedSize().accessibilityLabel("\(say("Find.open")) \(title)") }
    }
}
