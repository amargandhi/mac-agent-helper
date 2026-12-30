import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// The status page of each maker the owner has an account with. An incident is information, so it has no warning colour.
struct StatusCard: View {
    @Environment(SettingsStore.self) private var store
    @State private var clockChange = 0
    private var ids: [String] { let have = Set((store.model.fleet?.accounts ?? []).map(\.provider.rawValue)); return Provider.allCases.map(\.rawValue).filter { have.contains($0) && ProviderPage.byID[$0] != nil } }
    var body: some View {
        let pages = StatusPages.shared, ids = ids
        let watched = store.isWatched || store.model.isPreview
        let enabled = store.field("accounts.status")?.value?.bool != false
        let expiry = watched && enabled ? pages.nextExpiry(ids) : nil
        if !ids.isEmpty {
            SettingsCard(say("Status.pages")) {
                ForEach(ids, id: \.self) { id in
                    let name = Provider(rawValue: id)?.title ?? id
                    SettingsLine(name, pages.note(id, enabled: enabled), icon: { ProviderIcon(provider: Provider(rawValue: id)!, size: PanelLook.icon) }) { Button(say("Status.open")) { StatusPages.open(id) }.fixedSize().accessibilityLabel(PanelWords.join([name, say("Status.page")])).help(ProviderPage.byID[id]?.page ?? "") }
                }
                FieldLine("accounts.status")
            }
            .task(id: Asked(ids: ids, isWatched: watched, isOn: enabled)) {
                guard !Task.isCancelled else { return }
                if !enabled { pages.stop() }
                else if watched { await pages.look(ids, store.model) }
            }
            // Only retire the displayed answer. Leaving the page open never asks for another one.
            .task(id: Deadline(at: expiry, clockChange: clockChange)) {
                guard let expiry else { return }
                do { try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow))) } catch { return }
                pages.expire()
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSSystemClockDidChange)) { _ in
                pages.expire()
                clockChange &+= 1
            }
        }
    }
    private struct Deadline: Equatable { var at: Date?, clockChange: Int }
    private struct Asked: Equatable { var ids: [String], isWatched: Bool, isOn: Bool }
}
