import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// One account: its name, changed where it stands, what it is, and the Macs it is on. How much of it is used has a page of its own.
struct NamedAccountLine: View {
    let account: PanelPicture.Account
    @Environment(SettingsStore.self) private var store
    private var naming: Naming { store.naming("account", account.id, given: account.address.isEmpty ? nil : account.address) }
    var body: some View {
        SettingsLine(account.name, account.product, level: .calm, icon: { ProviderIcon(provider: account.provider, size: PanelLook.icon) }) {
            HStack(spacing: 10) {
                FittingMarks(marks: account.marks, isPhoto: true).font(PanelLook.note).foregroundStyle(PanelLook.quiet)
                MoreMenu(account.name) {
                    Button(PanelWords.rename) { store.openName("account", account.id) }
                    if ProviderPage.byID[account.provider.rawValue] != nil { Button(say("Status.page")) { StatusPages.open(account.provider.rawValue) } }
                }
            }
        }
        .named(naming).help(account.address)
        if let w = account.warning { PanelNoteLine(text: w, level: .fast).padding(.leading, SettingsLook.toText).padding(.vertical, 6) }
    }
}
/// Every account the helper found, or what to do when there is none.
struct AccountLines: View {
    @Environment(SettingsStore.self) private var store
    var body: some View {
        if let f = store.facts {
            // Always in one order: a list that is edited must not move under the pointer.
            let rows = f.accounts.sorted { ($0.provider.title, $0.name, $0.id) < ($1.provider.title, $1.name, $1.id) }
            if f.phase(rows) == .reading { WaitLine(SettingsWords.checkingAccounts) }
            else if f.phase(rows) == .noAccounts { SettingsLine(SettingsWords.noAccounts, SettingsWords.signInFirst, icon: { LineSymbol("person.crop.circle.badge.questionmark") }) { EmptyView() } }
            ForEach(rows) { NamedAccountLine(account: $0) }
        } else { WaitLine(SettingsWords.checkingAccounts) }
    }
}
