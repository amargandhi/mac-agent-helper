import Foundation
import Testing
@testable import HelperCore

@Suite struct PanelChartTests {
    @Test func oldChartAndNewLayoutRoundTrip() throws {
        let old = Data(#"{"sections":["needs","usage"],"size":"compact","limits":"left","edition":2,"chart":{"kind":"tokens","period":"7d","by":"project","macs":"all"}}"#.utf8)
        var panel = try Wire.decoder().decode(CataloguePanel.self, from: old)
        #expect(panel.charts == [PanelChart(.tokens, by: .project)])
        #expect(panel.charts.first?.drawing == .running && panel.details == nil && panel.beside == nil)
        panel.charts += [.init(.week, style: .rings, only: ["claude/a"]), .init(.cost, by: .model, style: .stacked)]
        panel.details = [.plan, .reset]; panel.beside = "highest"
        #expect(try CataloguePanel().changed(by: panel.edit) == panel)
        #expect(try Wire.decode(CataloguePanel.self, from: Wire.value(panel)) == panel)
        let cleared = try panel.changed(by: .object(["chart": .object(["kind": "off"])]))
        #expect(cleared.charts.isEmpty && cleared.details == panel.details && cleared.beside == "highest")
        #expect(try panel.changed(by: .object(["preset": "reset"])) == CataloguePanel())
    }

    @Test func absentGraphsFollowTheStandardAndExplicitOffSurvives() throws {
        let old = Data(#"{"sections":["needs","usage"],"size":"compact","limits":"used","edition":2}"#.utf8)
        var panel = try Wire.decoder().decode(CataloguePanel.self, from: old)
        #expect(panel.charts == [PanelChart(.tokens, .days7, by: .provider)])
        panel.charts = []
        let saved = try Wire.decode(CataloguePanel.self, from: Wire.value(panel))
        #expect(saved.chart?.kind == .off && saved.charts.isEmpty)
        #expect(try CataloguePanel().changed(by: panel.edit).charts.isEmpty)
        #expect(try saved.changed(by: .object(["chart": .null])).charts == CataloguePanel().charts)
    }

    @Test func yearStylesAndQuestions() {
        for kind in PanelChart.Kind.allCases {
            for by in PanelChart.Split.allCases {
                let chart = PanelChart(kind, .today, by: by)
                let offered = kind.isTotal && by != .project && by != .model
                #expect(chart.styles.contains(.year) == offered)
                #expect(chart.drawing != .year && chart.yearAsk == nil)
                if offered { #expect(chart.styles.last == .year) }
            }
        }
        let total = PanelChart(.tokens, by: .total, style: .year)
        #expect(total.query(zone: nil) == nil && total.yearAsk == UsageYear.Ask(weeks: 24))
        #expect(PanelChart(.cost, by: .mac, style: .year, only: ["mini"]).yearAsk == UsageYear.Ask(weeks: 24, mac: "mini"))
        #expect(PanelChart(.tokens, by: .account, macs: .this, style: .year, only: ["claude/a"]).yearAsk == UsageYear.Ask(weeks: 24, account: "claude/a", mac: "me"))
        #expect(PanelChart(.cost, style: .year, only: ["claude", "codex"]).yearAsk == UsageYear.Ask(weeks: 24, provider: .claude))
    }

    @Test func yearChangesAndCoding() throws {
        let old = PanelChart(.tokens, by: .account, only: ["claude/a", "codex/a"])
        var chart = try old.changed(by: .object(["style": "year"]))
        #expect(chart.only == ["claude/a"] && chart.drawing == .year)
        var panel = CataloguePanel()
        panel.charts = [chart, .init(.cost, by: .total, style: .year)]
        #expect(try CataloguePanel().changed(by: panel.edit) == panel)
        #expect(try Wire.decode(CataloguePanel.self, from: Wire.value(panel)) == panel)
        chart.select(.cost)
        #expect(chart.drawing == .year)
        chart.split(.model)
        #expect(chart.drawing == .running && chart.only == nil)
    }

    @Test func rejectInvalidStylesSelectionsAndExtraGraphs() {
        for bad in [
            PanelChart(.tokens, by: .project, style: .year), .init(.cost, by: .model, style: .year), .init(.week, style: .year),
            PanelChart(.tokens, style: .rings), .init(.week, style: .stacked),
            .init(.cost, .today, style: .stacked), .init(.tokens, by: .total, only: ["x"]),
            .init(.week, only: ["x", "x"]), .init(.week, only: ["x@example.org"])
        ] {
            #expect(throws: Failure.self) { try CataloguePanel().changed(by: .object(["chart": Wire.value(bad)])) }
        }
        var p = CataloguePanel()
        p.charts = [.init(.week), .init(.hours), .init(.tokens), .init(.cost)]
        #expect(throws: Failure.self) { try CataloguePanel().changed(by: p.edit) }
    }
}
