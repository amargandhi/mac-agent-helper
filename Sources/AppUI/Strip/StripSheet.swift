import SwiftUI
import HelperCore

/// Rows of the menu bar in every form, at their true size and four times as large, for looking at them closely. Only for pictures.
struct StripSheet: View {
    static let rows: [MenuStrip] = {
        let f = PanelPreview.byAccount.store.model.fleet; func each(_ l: StripItem.Look) -> [StripItem] { [.init(.face), .init(.used, of: "claude", look: l), .init(.left, of: "codex", look: l), .init(.reset, of: "claude", look: l, window: .week), .init(.pace, of: "claude", look: l), .init(.cpu, look: l), .init(.memory, look: l), .init(.battery, look: l)] }
        var all = MenuStrip.Preset.allCases.map { MenuStrip($0, f) } + StripItem.Look.allCases.map { MenuStrip(each($0)) } + [MenuStrip(each(.text), twoLines: true), MenuStrip(each(.bar), twoLines: true)]
        all.append(MenuStrip([.init(.tokens), .init(.cost), .init(.agents), .init(.free), .init(.gpu), .init(.awake), .init(.vpn), .init(.cpu, of: "mini"), .init(.awake, of: "air")]))
        all.append(MenuStrip([.init(.face), .init(.used, of: "claude/a"), .init(.used, of: "claude/b"), .init(.used, of: "codex/a", look: .ring), .init(.cpu, of: "nobody")])); return all
    }()
    var coloured = false
    var body: some View {
        let m = PanelPreview.byAccount.store.model
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(Self.rows.enumerated()), id: \.offset) { _, s in
                let p = { var s = s; s.coloured = coloured ? true : nil; return StripFacts(m, strip: s).picture }()
                VStack(alignment: .leading, spacing: 4) { ForEach([false, true], id: \.self) { dark in HStack(spacing: 20) { bar(p, m, dark, 1).frame(width: 440, alignment: .leading); bar(p, m, dark, 3) } } }
            }
        }.padding(20)
    }
    private func bar(_ p: StripPicture, _ m: AppModel, _ dark: Bool, _ k: CGFloat) -> some View {
        let i = StripDrawing.image(p, face: MenuBarIcons.current.image(m.menuBar), ink: dark ? .white : NSColor(white: 0, alpha: 0.88), dark: dark)
        return Image(nsImage: i).resizable().frame(width: i.size.width * k, height: i.size.height * k).padding(.horizontal, 8 * k).frame(height: 24 * k).background(Color(white: dark ? 0.14 : 0.93))
    }
}
extension AppRoots {
    static func stripPictures(_ page: CGSize) -> [(name: String, size: CGSize, view: AnyView)] {
        func bar(_ s: MenuStrip) -> AnyView { let m = PanelPreview.byAccount.store.model; m.panel.strip = s; return AnyView(SettingsRoot(store: SettingsStore(model: m, preview: .ready), navigator: SettingsNavigator(tab: .menubar))) }
        func window(_ part: DashPart, _ link: String? = nil, search: String = "") -> AnyView { let m = PanelPreview.byAccount.store.model, d = DashStore(model: m, part: part); d.settings = SettingsStore(model: m, preview: .ready); d.extras.part = link; d.pageSearch = search; return AnyView(DashboardRoot(store: d)) }
        let f = PanelPreview.byAccount.store.model.fleet, wide = CGSize(width: 1180, height: 760)
        var colours = MenuStrip(.limits, f); colours.coloured = true
        return [("strip-sheet", .init(width: 2300, height: 1500), AnyView(StripSheet())), ("strip-sheet-coloured", .init(width: 2300, height: 1500), AnyView(StripSheet(coloured: true))),
                ("strip-settings-everything", .init(width: 760, height: 1180), bar(MenuStrip(.everything, f))), ("strip-settings-limits", .init(width: 760, height: 900), bar(colours)),
                ("strip-find", wide, window(.now, search: Language.current.code == "ja" ? "同期" : Language.current.code == "zh-Hans" ? "同步" : "sync")), ("strip-find-none", wide, window(.now, search: "zzzz")), ("strip-icloud", wide, window(.connections, AppFind.iCloud)),
                ("strip-general", .init(width: 760, height: 1500), AnyView(SettingsRoot(store: SettingsStore(model: PanelPreview.byAccount.store.model, preview: .ready), navigator: SettingsNavigator(tab: .general))))]
    }
    /// The real item with made-up readings, for the measuring run.
    public static func strip(on item: NSStatusItem, _ face: FacePlayer) -> (off: () -> Void, on: () -> Void, next: (Int) -> Void, drawings: () -> Int) {
        let m = PanelPreview.byAccount.store.model, s = StatusStrip(item: item, face: face, model: m)
        return ({ m.panel.strip = nil }, { m.panel.strip = MenuStrip(.everything, m.fleet) }, { n in m.fleet?.macs[0].host?.cpuPercent = Double(20 + n % 60); s.draw(m.menuBar, now: m.lastGoodRead ?? Date(), room: 2000) }, { s.drawings })
    }
}
