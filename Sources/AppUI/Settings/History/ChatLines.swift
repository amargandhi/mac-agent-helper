import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// What the owner asked to move, and where. No root means back to the original place.
struct MoveRequest: Identifiable {
    let id = UUID()
    let stores: [StoreStatus], root: StorageRoot?
    var rootArgument: JSONValue { .string(root?.id ?? "original") }
}
/// Where the chats in use are, and the way to move them. Moving and deleting always need the owner, here.
struct ChatLines: View {
    var showsEach = true
    @Environment(SettingsStore.self) private var store
    @State private var move: MoveRequest?
    private var stores: [StoreStatus] { store.storage?.stores ?? [] }
    private var movable: [StoreStatus] { stores.filter { ![.copying, .verifying].contains($0.phase) } }
    private var totalSize: String {
        guard let size = StoreStatus.countedSize(of: stores) else { return SettingsWords.notCounted }
        return SettingsWords.allFolders(Figures.bytes(size.bytes), size.complete)
    }
    var body: some View {
        Group {
            if store.storage == nil { WaitLine(SettingsWords.checkingDrives) }
            else if stores.isEmpty { SettingsLine(SettingsWords.noStores, icon: { LineSymbol(Part.history.name) }) { EmptyView() } }
            else {
                SettingsLine(showsEach ? SettingsWords.allListed : where_, totalSize, keys: ["move"], icon: { LineSymbol(Part.history.name) }) {
                    MoveMenu(title: SettingsWords.moveTo, stores: movable, move: $move)
                }
                if let note = store.notes["moves"] { Text(note).font(PanelLook.note).foregroundStyle(PanelLook.quiet).padding(.leading, SettingsLook.toText).padding(.bottom, 6) }
                if showsEach { ForEach(stores) { StoreLine(status: $0, move: $move) } }
            }
        }
        .sheet(item: $move) { MoveSheet(request: $0) }
    }
    private var where_: String {
        let names = Set(stores.map { s in s.rootID.map { id in store.roots.first { $0.id == id }?.title ?? id } ?? SettingsWords.thisMac }).sorted()
        return SettingsWords.list(names.map { HelperCore.Text.safe($0, max: 30) })
    }
}
/// Only drives that can hold a chat in use. The network drive is listed too, switched off, so nobody wonders where it went.
private struct MoveMenu: View {
    let title: String, stores: [StoreStatus]
    @Binding var move: MoveRequest?
    @Environment(SettingsStore.self) private var store
    var body: some View {
        Menu(title) {
            ForEach(store.places.filter { $0.isHere }) { p in
                Button(SettingsWords.join(HelperCore.Text.safe(p.title, max: 30), p.holdsChats ? p.drive.map { SettingsWords.free($0.freeBytes) } : SettingsWords.holdsCopies)) { ask { await store.root(for: p, key: "move") } }
                    .disabled(!p.holdsChats || p.root != nil && stores.allSatisfy { $0.rootID == p.root?.id })
            }
            Button(SettingsWords.chooseFolder) { ask { await store.chooseFolder(key: "move") } }
            if stores.contains(where: { $0.rootID != nil }) { Divider(); Button(SettingsWords.backToOriginal) { show(nil) } }
        }
        .fixedSize().disabled(stores.isEmpty || store.running.contains("move"))
    }
    private func ask(_ find: @escaping () async -> StorageRoot?) {
        Task {
            guard let r = await find() else { return }
            if r.kind == .network { store.fail("move", Failure(.usage, SettingsWords.networkRefused)) } else { show(r) }
        }
    }
    private func show(_ r: StorageRoot?) { let list = stores.filter { $0.rootID != r?.id }; if !list.isEmpty { move = MoveRequest(stores: list, root: r) } }
}
private struct StoreLine: View {
    let status: StoreStatus
    @Binding var move: MoveRequest?
    @Environment(SettingsStore.self) private var store
    private var place: String { status.rootID.map { id in HelperCore.Text.safe(store.roots.first { $0.id == id }?.title ?? id, max: 30) } ?? SettingsWords.thisMac }
    private var isWrong: Bool { status.phase == .away || status.phase == .needsAttention || status.health == .problem || status.health == .warning }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsLine(status.spec.title, SettingsWords.join(place, status.isUncounted ? SettingsWords.notCounted : Figures.bytes(status.bytes), status.phase == .away ? SettingsWords.driveUnavailable : nil), level: status.phase == .away ? .fast : .calm, icon: { ProviderIcon(provider: status.spec.tool, size: PanelLook.icon) }) {
                if !status.isMoving { MoveMenu(title: SettingsWords.moveOne, stores: [status], move: $move).accessibilityLabel("\(SettingsWords.moveOne) \(status.spec.title)") }
            }
            .help(status.resolvedPath)
            Group {
                if status.isMoving {
                    Text(SettingsWords.movingNow).font(PanelLook.note).foregroundStyle(PanelLook.quiet)      // how far is said at the top
                } else if isWrong { PanelNoteLine(text: HelperCore.Text.safe(status.message, max: 400), level: status.health == .problem ? .critical : .fast).textSelection(.enabled) }
                // Only shown. The app deletes nothing: an installed helper of an earlier version removes more than the one folder it is asked about.
                if let p = status.keptOriginal, !status.isMoving {
                    HStack(spacing: 8) { Text("\(SettingsWords.originalKept) \(PathWords.shown(p))").font(PanelLook.note).foregroundStyle(PanelLook.quiet).textSelection(.enabled).lineLimit(2).truncationMode(.middle); Spacer(minLength: 8); Button(SettingsWords.showInFinder) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) }.controlSize(.small).fixedSize().accessibilityLabel("\(SettingsWords.showInFinder), \(SettingsWords.originalsOf(status.spec.title))") }
                }
            }
            .padding(.leading, SettingsLook.toText).padding(.trailing, SettingsLook.pad).padding(.bottom, 6)
        }
    }
}
enum PathWords {
    /// The whole path. Characters that cannot be seen, or that would reorder the line, are written out, so two different folders never look the same.
    static func shown(_ p: String) -> String {
        var out = "", last: Unicode.Scalar?
        for u in p.unicodeScalars {
            let hidden = switch u.properties.generalCategory { case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned: true; case .spaceSeparator: u != " " || last == " "; default: false }
            if hidden { out += "\\u{\(String(u.value, radix: 16))}" } else { out.unicodeScalars.append(u) }
            last = u
        }
        return out
    }
}
