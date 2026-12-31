import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// Shows exactly what a move will do before anything is touched.
struct MoveSheet: View {
    let request: MoveRequest
    @Environment(SettingsStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var plans: [String: StorePlan] = [:]
    @State private var problems: [String: Failure] = [:]
    @State private var isPlanning = true
    @State private var sender = MoveSender()

    private var all: [StoreStatus] { request.stores }
    private var ready: [StoreStatus] { all.filter { plans[$0.id]?.blockers.isEmpty == true && problem($0.id) == nil && !sender.started.contains($0.id) } }
    private var counted: [StorePlan] { all.compactMap { s in plans[s.id].flatMap { $0.blockers.isEmpty ? $0 : nil } } }
    private var free: Int64? { plans.values.map(\.freeAtTarget).filter { $0 > 0 }.min() }
    /// Each plan already checks its own room. Several together need checking here.
    private var fits: Bool { ready.count < 2 || free.map { MoveMaths.fits(ready.compactMap { plans[$0.id]?.bytes }, free: $0, keepFree: keepFree) } == true }
    /// The helper keeps this much free on the drive, so a move that would eat into it is refused here, before it starts.
    private var keepFree: Int64 { Int64((request.root?.driveID.flatMap { store.config?.driveLabels[$0]?.keepFreeGB } ?? store.config?.defaultKeepFreeGB ?? Config(macID: "", macTitle: "").defaultKeepFreeGB) * 1e9) }
    private var warnings: [String] { plans.values.flatMap(\.warnings).reduce(into: []) { if !$0.contains($1), !$1.hasPrefix("The original is kept until"), !$1.hasPrefix("While the drive is away"), !(all.count > 1 && $1.contains("to the same place too")) { $0.append($1) } } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(SettingsWords.moveTitle(all.count == 1 ? all[0].spec.title : SettingsWords.folderCount(all.count), request.root?.title)).font(.title3.weight(.semibold))
                Text(SettingsWords.moveHow).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true)
                if let r = request.root, r.kind != .local { Text(SettingsWords.moveAway).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true) }
            }
            ScrollView {
                SettingsCard {
                    ForEach(all) { s in
                        let p = plans[s.id]
                        SettingsLine(s.spec.title, p.map { SettingsWords.join(Figures.bytes($0.bytes), SettingsWords.files($0.files)) }, icon: { ProviderIcon(provider: s.spec.tool, size: PanelLook.icon) }) {
                            if sender.started.contains(s.id) { DoneMark(SettingsWords.started) } else if p == nil, problem(s.id) == nil { ProgressView().controlSize(.mini) }
                        }
                        ForEach((p?.blockers ?? []) + [problem(s.id).map { Beside.sentences([$0.message, $0.fix]) }].compactMap(\.self), id: \.self) { PanelNoteLine(text: $0, level: .critical).textSelection(.enabled).padding(.leading, SettingsLook.toText).padding(.trailing, SettingsLook.pad).padding(.bottom, 6) }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize).frame(maxHeight: 230).fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                fact(SettingsWords.toCopy, isPlanning ? nil : counted.isEmpty ? SettingsWords.nothingReady : "\(Figures.bytes(counted.reduce(0) { $0 + $1.bytes })), \(SettingsWords.files(counted.reduce(0) { $0 + $1.files }))")
                fact(SettingsWords.freeThere, isPlanning ? nil : free.map { Figures.bytes($0) } ?? SettingsWords.unknown)
                fact(SettingsWords.openFiles, isPlanning ? nil : counted.isEmpty ? SettingsWords.unknown : counted.reduce(0) { $0 + $1.openFiles }.formatted())
            }
            if !isPlanning, !ready.isEmpty, !fits { ProblemNote(Failure(.failed, SettingsWords.noRoom(Figures.bytes(keepFree)), fix: SettingsWords.noRoomFix)) }
            ForEach(warnings, id: \.self) { Text(HelperCore.Text.safe($0, max: 240)).font(PanelLook.note).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Text(SettingsWords.staysHere).font(PanelLook.note).foregroundStyle(PanelLook.quiet)
                Spacer()
                if sender.isSending { Button(SettingsWords.stopMoves) { sender.stop() }.keyboardShortcut(.cancelAction).disabled(sender.isStopped) }
                else { Button(sender.started.isEmpty ? SettingsWords.cancel : SettingsWords.close, role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction) }
                Button(SettingsWords.moveSome(ready.count, all.count)) { start() }.keyboardShortcut(ready.count == all.count ? .defaultAction : nil).disabled(isPlanning || sender.isSending || ready.isEmpty || !fits)
            }
        }
        .padding(20).frame(width: 520).task { await makePlans() }.onDisappear { sender.stop() }.interactiveDismissDisabled(sender.isSending)
    }
    private func fact(_ name: String, _ value: String?) -> some View {
        GridRow { Text(name).foregroundStyle(PanelLook.quiet); if let value { Text(value).monospacedDigit() } else { Text(SettingsWords.checkingSpace).foregroundStyle(PanelLook.quiet) } }
    }
    private func problem(_ id: String) -> Failure? { sender.problems[id] ?? problems[id] }
    private func makePlans() async {
        for s in all {
            if Task.isCancelled { return }
            do {
                guard let d = try await store.ask("storage-plan", ["store": .string(s.id), "root": request.rootArgument]).data else { throw Failure(.failed, SettingsWords.noPlan) }
                plans[s.id] = try Wire.decode(StorePlan.self, from: d)
            } catch { problems[s.id] = SettingsStore.failure(error) }
        }
        isPlanning = false
    }
    private func start() {
        let root = request.rootArgument, store = store, dismiss = dismiss, sender = sender
        sender.start(ready.map(\.id), send: { _ = try await store.ask("storage-move", ["store": .string($0), "root": root]) }) { all in
            await store.model.refresh()
            if !sender.started.isEmpty { store.say("moves", SettingsWords.queued(sender.started.count)) }
            if all { dismiss() }
        }
    }
}
enum MoveMaths {
    static func fits(_ sizes: [Int64], free: Int64, keepFree: Int64) -> Bool { sizes.reduce(0, +) + keepFree <= free }
}
