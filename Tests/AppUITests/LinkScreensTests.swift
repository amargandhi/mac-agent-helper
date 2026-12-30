import AppKit
import SwiftUI
import Testing
import HelperCore
@testable import AppUI

/// Linking Macs through iCloud, as the app shows it: the Macs from their cards, Remote Login here, and the notice with Remove.
@Suite(.serialized) @MainActor struct LinkScreensTests {
    private static let now = Date(timeIntervalSince1970: 1_798_300_000)
    private static func mac(_ id: String, _ title: String, _ s: LinkMac.State) -> LinkMac { LinkMac(id: id, macID: title.lowercased(), title: title, modelCode: "Mac16,10", hosts: ["\(title.lowercased()).local"], state: s, why: s == .ready ? nil : "Plain sentence.", listed: s != .removed) }
    static let status = LinkStatus(on: true, folder: .noICloud, remoteLoginHere: false, me: nil, macs: [mac("U-AIR", "Air", .ready), mac("U-MINI", "mini", .keyChanged), mac("U-OLD", "Old", .removed), mac("U-NEW", "Studio", .needsRemoteLogin)], at: now)

    private func store(_ s: LinkStatus?) -> SettingsStore {
        var p = SettingsPreview.ready; p.live[SettingsStore.linksVerb] = s.map { Wire.value($0) }; return SettingsStore(model: .preview(.calm), preview: p)
    }

    @Test func theAnswerIsReadAsTheHelperSendsIt() {
        let s = store(Self.status); #expect(s.links?.macs.map(\.state) == [.ready, .keyChanged, .removed, .needsRemoteLogin] && s.links?.remoteLoginHere == false && s.links?.folder == .noICloud)
        #expect(store(nil).links == nil)
        // A state from a newer helper is unknown, and unknown is never shown as good.
        var v = Wire.value(Self.status); if case .object(var o) = v, case .array(var macs)? = o["macs"], case .object(var m) = macs[0] { m["state"] = "teleported"; macs[0] = .object(m); o["macs"] = .array(macs); v = .object(o) }
        var p = SettingsPreview.ready; p.live["links"] = v; let read = SettingsStore(model: .preview(.calm), preview: p).links
        #expect(read?.macs.first?.state == LinkMac.State.unknown && LinkLook.level(LinkMac.State.unknown) == .old)
    }
    @Test func onlyReadyIsGood() {
        let all: [LinkMac.State] = [.ready, .joining, .needsRemoteLogin, .away, .keyChanged, .badCard, .removed, .unknown]
        #expect(all.filter { LinkLook.level($0) == .calm } == [.ready, .joining])
        #expect(LinkLook.level(.keyChanged) == .critical && LinkLook.level(.badCard) == .critical)
    }
    @Test func eachTextIsAKeyFromTheFactsFile() {
        // Until Neon's words arrive `say` gives the key back, so the key itself can be checked here.
        guard LinkWords.none == "Link.none" else { return }
        #expect(LinkWords.state(.needsRemoteLogin) == "Link.state.needs_remote_login" && LinkWords.state(.keyChanged) == "Link.state.key_changed" && LinkWords.folder(.noICloud) == "Link.folder.no_icloud")
    }
    @Test func theHelpersSentenceComesInTheReadersLanguage() {
        let f = Failure(.notMet, "Linking through iCloud is turned off on this Mac.")
        let data: JSONValue = .object(["said": Wire.value(Said("link.off"))])
        #expect(LinkWords.failure(f, nil).message == f.message)
        #expect(LinkWords.failure(f, data).message == (Language.current.text("Helper.link.off", []) ?? f.message))
    }

    // MARK: The notice
    private static func need(_ ref: String?, by: String = PanelFacts.helper, mac: String = "pro") -> NeedItem { NeedItem(id: UUID().uuidString, mac: mac, text: "A new Mac joined: Studio.", by: by, ref: ref, createdAt: now) }
    @Test func theHelpersNoteIsReadAsANotice() throws {
        let j = try #require(LinkNotice(Self.need("link.joined/U-NEW/Studio"))); #expect(j.kind == .joined && j.mac == "U-NEW" && j.title == "Studio")
        let k = try #require(LinkNotice(Self.need("link.key_changed/U-MINI"))); #expect(k.kind == .keyChanged && k.mac == "U-MINI" && k.title == nil)
        #expect(LinkNotice(Self.need("link.joined/U-NEW/Studio", by: "claude")) == nil && LinkNotice(Self.need("link.joined/")) == nil && LinkNotice(Self.need("linkage.joined/X")) == nil
                && LinkNotice(Self.need("link.bad_card/X")) == nil && LinkNotice(Self.need(nil)) == nil)
    }
    @Test func aNewMacIsAnAlertWithRemoveAndNotARequest() throws {
        var f = PreviewData.fleet(needs: false); let me = try #require(f.me)
        f.needs = [Self.need("link.joined/U-NEW/Studio", mac: me), Self.need("link.key_changed/U-MINI/Mini", mac: "elsewhere")]
        let facts = PanelFacts(f, now: Self.now), a = try #require(facts.alerts.first { $0.issue == .link })
        #expect(a.fix == .linkRemove("U-NEW") && a.button == LinkWords.noticeRemove && a.title == LinkWords.joinedTitle && a.lines == [LinkWords.joinedBody("Studio")])
        // Every Mac raises its own about the same Mac: only this one's is shown. And it is not something an agent asked.
        #expect(facts.alerts.filter { $0.issue == .link }.count == 1 && facts.needs.isEmpty && facts.has(.link) && !facts.has(.request))
        // The title never names the Mac.
        #expect(!a.title.contains("Studio"))
    }

    // MARK: Pictures
    /// Draws a view in a real window, where AppKit's own controls are drawn too, and keeps the picture for a person to look at.
    private func draw(_ v: some View, _ name: String, size: CGSize, dark: Bool = false) async throws -> URL {
        let h = NSHostingController(rootView: v.background(Color(nsColor: .windowBackgroundColor))); h.sizingOptions = []
        let w = NSWindow(contentViewController: h); w.styleMask = [.titled, .fullSizeContentView]; w.isReleasedWhenClosed = false
        w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); w.setContentSize(size); w.setFrameOrigin(.init(x: -20000, y: -20000)); w.orderFrontRegardless(); defer { w.close() }
        try await Task.sleep(for: .milliseconds(600)); let view = try #require(w.contentView); view.layoutSubtreeIfNeeded()
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds)); view.cacheDisplay(in: view.bounds, to: rep)
        let folder = FileManager.default.temporaryDirectory.appending(path: "link-screens"); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: name + ".png"); try #require(rep.representation(using: .png, properties: [:])).write(to: url); return url
    }
    @Test func theMacsPageShowsEveryMacWithWhatCanBeDone() async throws {
        let s = store(Self.status)
        for dark in [false, true] {
            let u = try await draw(MacsTab().environment(s).environment(SettingsNavigator()).environment(\.colorScheme, dark ? .dark : .light), "macs-\(dark ? "dark" : "light")", size: CGSize(width: 680, height: 1100), dark: dark)
            #expect(FileManager.default.fileExists(atPath: u.path))
        }
    }
    @Test func theStartPageShowsMacsWithoutAClick() async throws {
        var p = SettingsPreview.first; p.live[SettingsStore.linksVerb] = Wire.value(Self.status)
        let s = SettingsStore(model: .preview(.calm), preview: p), g = SetupGuide(page: .ask(.macs), draft: SetupDraft(), known: [])
        let u = try await draw(SetupRoot(store: s, guide: g), "start", size: CGSize(width: 680, height: 900)); #expect(FileManager.default.fileExists(atPath: u.path))
        var none = SettingsPreview.first; none.live[SettingsStore.linksVerb] = Wire.value(LinkStatus(on: true, folder: .ok, remoteLoginHere: true, me: nil, macs: []))
        _ = try await draw(SetupRoot(store: SettingsStore(model: .preview(.calm), preview: none), guide: SetupGuide(page: .ask(.macs), draft: SetupDraft(), known: [])), "start-none", size: AppRoots.setupSize)
    }
}
