import Foundation
import Observation
import Testing
@testable import AppUI

/// The panel keeps its picture in parts, so a view that reads one is not drawn again for a change in another.
@Suite @MainActor struct PanelPartsTests {
    private final class Heard { var names: Set<String> = [] }
    private func watch(_ s: PanelStore) -> Heard {
        let h = Heard()
        func on(_ name: String, _ read: @escaping () -> Void) { withObservationTracking(read) { MainActor.assumeIsolated { _ = h.names.insert(name) } } }
        on("accounts") { _ = s.accountsPart }; on("alert") { _ = s.alertPart }; on("controls") { _ = s.controlsPart }; on("frame") { _ = s.framePart }; on("whole") { _ = s.picture }
        return h
    }

    @Test func aChangeElsewhereLeavesEveryPartAlone() throws {
        let s = PanelPreview.graph.store; s.settle()
        var g = try #require(s.picture.graph); g.isOut.toggle()
        let h = watch(s); s.showPreview(graph: g)
        #expect(h.names == ["whole"])
    }

    @Test func theLayoutChangesOnlyTheFrame() {
        let s = PanelPreview.quiet.store; s.settle()
        let controls = s.controlsPart, alert = s.alertPart, before = s.framePart
        let h = watch(s); s.model.panel.size = s.model.panel.size == .compact ? .comfortable : .compact; s.settle()
        #expect(s.framePart != before)
        #expect(h.names.contains("frame") && h.names.contains("whole"))
        #expect(!h.names.contains("controls") && !h.names.contains("alert"))
        #expect(s.controlsPart == controls && s.alertPart == alert)
    }

    @Test func thePartsAddUpToTheWholePicture() {
        for preview in [PanelPreview.quiet, .needsYou, .awake, .vpn, .snoozed] {
            let s = preview.store; s.settle(); let p = s.picture
            #expect(s.accountsPart == p.accountsPart && s.alertPart == p.alertPart && s.controlsPart == p.controlsPart && s.framePart == p.framePart, "\(preview)")
        }
    }
}
