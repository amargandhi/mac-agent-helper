import AppKit
import Foundation
import struct SwiftUI.Image
import Testing
@testable import AppUI
import HelperCore

@Suite struct AppMarkTests {
    @Test func baseThenLidThenEyesThenRest() {
        #expect(MarkMotion.seconds < 1.2)
        let start = MarkMotion(0), end = MarkMotion(1)
        #expect(start.base == 0 && start.lid == 0 && start.eyes == 0)
        #expect(end.base == 1 && end.lid == 1 && end.eyes == 1 && MarkMotion(7) == end && MarkMotion(-1) == start)
        let steps = (0...200).map { MarkMotion(Double($0) / 200) }
        #expect(steps.allSatisfy { $0.lid >= 0 && $0.lid < 1.15 && $0.eyes >= 0 && $0.eyes <= 1 })
        for (a, b) in zip(steps, steps.dropFirst()) { #expect(a.base <= b.base && abs(a.lid - b.lid) < 0.12 && abs(a.eyes - b.eyes) < 0.12) }   // no jump, at the start or at the end
        // The eyes open once, and shut once for the blink.
        let shut = steps.map { $0.eyes < 0.05 }
        #expect(zip(shut, shut.dropFirst()).filter { $0 && !$1 }.count == 2)
    }
    @Test func theLidStandsOnItsBaseInTheMiddle() {
        #expect(MarkShape.head(lid: 0, eyes: 0).isEmpty && MarkShape.foundation(0).isEmpty)
        let head = MarkShape.head(lid: 1, eyes: 1).boundingRect, base = MarkShape.foundation(1).boundingRect
        #expect(abs(base.minY - head.maxY - MarkShape.gap) < 0.01)
        #expect(abs(head.midX) < 0.01 && abs(base.midX) < 0.01 && base.width > head.width)
        #expect(abs(head.minY + base.maxY) < 0.01)
        // A half-raised lid still meets the same hinge.
        #expect(abs(MarkShape.head(lid: 0.5, eyes: 0).boundingRect.maxY - head.maxY) < 0.01)
        // The corner takes 1.28 of its radius along each side. More than there is and the curve is squeezed.
        #expect(1.28 * (MarkShape.top + MarkShape.foot) <= MarkShape.height && 2 * 1.28 * MarkShape.top <= MarkShape.width)
    }
    /// The app draws the mark itself so that it can move. It must stay the same drawing as the one in the menu bar.
    @Test func theAppAndTheMenuBarShareOneShape() throws {
        let catalogue = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "packaging/Symbols.xcassets")
        let file = try String(contentsOf: catalogue.appending(path: "mark-working.symbolset/mark-working.svg"), encoding: .utf8)
        // The regular weight: 1449.8 across, and half a capital above the line at 696.
        let drawing = try #require(file.components(separatedBy: "<g id=\"Regular-S\">").last?.components(separatedBy: " d=\"").dropFirst().first?.components(separatedBy: "\"").first)
        let drawn = drawing.split(separator: "M").map { piece -> CGRect in
            let n = piece.split { !"-.0123456789".contains($0) }.compactMap { Double($0) }
            let x = stride(from: 0, to: n.count - 1, by: 2).map { n[$0] - 1449.8 }, y = stride(from: 1, to: n.count, by: 2).map { n[$0] - 696 + 35.23 }
            return CGRect(x: x.min()!, y: y.min()!, width: x.max()! - x.min()!, height: y.max()! - y.min()!)
        }
        let middle = MarkShape.hinge - MarkShape.height / 2
        let wanted = [MarkShape.foundation(1).boundingRect, MarkShape.head(lid: 1, eyes: 1).boundingRect]
            + [-1.0, 1].map { CGRect(x: $0 * MarkShape.eyes / 2 - MarkShape.eyeWidth / 2, y: middle - MarkShape.eyeHeight / 2, width: MarkShape.eyeWidth, height: MarkShape.eyeHeight) }
        #expect(drawn.count == wanted.count)
        for w in wanted { #expect(drawn.contains { abs($0.minX - w.minX) < 0.02 && abs($0.minY - w.minY) < 0.02 && abs($0.width - w.width) < 0.02 && abs($0.height - w.height) < 0.02 }, "\(w) in \(drawn)") }
    }
    /// Icon Composer draws an empty icon, and says nothing, when a piece is missing.
    @Test func theAppIconHasEveryPieceItNames() throws {
        let icon = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "packaging/icons/Helper.icon")
        let document = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: icon.appending(path: "icon.json"))) as? [String: Any])
        let named = try #require(document["groups"] as? [[String: Any]]).flatMap { $0["layers"] as? [[String: Any]] ?? [] }.compactMap { $0["image-name"] as? String }
        let there = try FileManager.default.contentsOfDirectory(atPath: icon.appending(path: "Assets").path).filter { $0.hasSuffix(".svg") }
        #expect(named.count == 4 && Set(named) == Set(there))
        for name in named {
            let drawing = try String(contentsOf: icon.appending(path: "Assets/" + name), encoding: .utf8)
            #expect(drawing.contains(" d=\"M"), "\(name) is empty")
        }
    }
    /// Our own icons are only the ones Apple has nothing for. Each has the three weights macOS makes the rest from, with matching points: without them it draws one weight, or nothing.
    @Test func ourIconsHaveThreeMatchingWeights() throws {
        let catalogue = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "packaging/Symbols.xcassets")
        let names = Array(Symbols.ours.keys) + MenuMark.allCases.map(\.name)
        let there = try FileManager.default.subpathsOfDirectory(atPath: catalogue.path).filter { $0.hasSuffix(".svg") }     // a build folder can keep an empty one
        #expect(Set(there) == Set(names.map { "\($0).symbolset/\($0).svg" }))
        var seen = Set<String>()
        for name in names {
            let file = try String(contentsOf: catalogue.appending(path: "\(name).symbolset/\(name).svg"), encoding: .utf8)
            let weights = try ["Ultralight-S", "Regular-S", "Black-S"].map { w in try #require(file.components(separatedBy: "<g id=\"\(w)\">").dropFirst().first?.components(separatedBy: " d=\"").dropFirst().first?.components(separatedBy: "\"").first, "\(name) \(w)") }
            #expect(Set(weights.map { String($0.filter(\.isLetter)) }).count == 1 && Set(weights).count == 3, "\(name)")
            #expect(seen.insert(weights[1]).inserted, "\(name) looks like another")
        }
    }
    @Test func everyPartHasItsOwnIcon() {
        #expect(Part.allCases.filter(\.isOurs) == [.agents, .vpn, .vpnOff, .vpnProblem] && Set(Part.allCases.map(\.name)).count == Part.allCases.count)
        let stock = Part.allCases.map(\.apple) + MenuMark.allCases.map(\.stock) + Symbols.ours.values
        for name in stock { #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "\(name)") }
        #expect(Set(Part.allCases.map(\.apple)).count == Part.allCases.count)
    }
    @Test func everySymbolExistsOnTheOldestSystemAndMeansOneThing() throws {
        #expect(Set(Symbols.all).count == Symbols.all.count)
        for name in Symbols.all { #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "\(name)") }
        // Apple's own list of when each symbol arrived.
        let list = URL(filePath: "/System/Library/CoreServices/CoreGlyphs.bundle/Contents/Resources/name_availability.plist")
        guard let data = try? Data(contentsOf: list), let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let symbols = plist["symbols"] as? [String: String], let years = plist["year_to_release"] as? [String: [String: String]] else { return }
        for name in Symbols.all + Part.allCases.map(\.apple) + Symbols.ours.values {
            let mac = try #require(symbols[name].flatMap { years[$0]?["macOS"] }, "\(name)")
            #expect((Double(mac) ?? 99) <= 26.0, "\(name) needs macOS \(mac)")
        }
    }
    /// The Macs icon is this person's own Macs, and every mix fits the same box.
    @MainActor @Test func theMacsIconIsTheirOwnMacs() throws {
        func mac(_ model: String) -> MacSnapshot { MacSnapshot(id: model, title: "Studio", model: model) }
        let book = mac("MacBook Pro"), mini = mac("Mac mini"), studio = mac("Mac Studio"), air = mac("MacBook Air"), pro = mac("Mac Pro"), other = mac("")
        #expect(MacsIcon.symbols([]).isEmpty && MacsIcon.symbols([mini]) == ["macmini"])
        #expect(MacsIcon.symbols([book, air, mini]) == ["macbook", "macmini"] && MacsIcon.symbols([mini, book]) == ["macbook", "macmini"])      // another kind says more than a second laptop
        #expect(MacsIcon.symbols([book, air, mini], most: 3) == ["macbook", "macbook", "macmini"])
        // The sidebar and the pages draw the same Mac: before it has said what it is, its name may, and nobody guesses a desk display.
        #expect(MacsIcon.symbols([MacSnapshot(id: "a", title: "Air"), MacSnapshot(id: "m", title: "mini")]) == ["macbook", "macmini"])
        #expect(MacsIcon.symbols([MacSnapshot(id: "x", title: "Work")]) == [Symbols.otherMac] && MacsIcon.image([Symbols.otherMac]) == Image(part: .macs) && MacsIcon.image([]) == Image(part: .macs))
        #expect(MacsIcon.symbols([mini, mini, studio]) == ["macstudio", "macmini"])
        let kinds = [book, mini, studio, pro, other]
        var wrong: [String] = []
        for a in kinds { for b in kinds { for c in kinds { for (macs, most) in [([a, b], 2), ([a, b, c], 3)] {
            let s = MacsIcon.symbols(macs, most: most), i = try #require(MacsIcon.group(s))
            if !i.isTemplate || i.size.width > 28.5 || i.size.height > 17.5 || max(i.size.width / 27.2, i.size.height / 16) < 0.95 { wrong.append("\(s) \(i.size)") }
        } } } }
        #expect(wrong == [])
    }
    /// No Mac is hidden: at least half of each is clear of the ones in front.
    @Test func everyMacInTheMacsIconCanBeSeen() {
        let all = [Symbols.macPro, Symbols.otherMac, Symbols.laptop, Symbols.macStudio, Symbols.macMini], tall: [String: CGFloat] = [Symbols.macPro: 1.27, Symbols.otherMac: 0.87, Symbols.laptop: 0.66, Symbols.macStudio: 0.54, Symbols.macMini: 0.41]
        for a in 0..<5 { for b in a..<5 { for c in [nil] + (b..<5).map(Optional.some) {
            let p = MacsIcon.places([all[a], all[b]] + (c.map { [all[$0]] } ?? []), shape: { tall[$0]! })
            for (i, one) in p.enumerated() {
                let hidden = p.dropFirst(i + 1).map { one.frame.intersection($0.frame) }.reduce(0) { $0 + ($1.isNull ? 0 : $1.width * $1.height) }
                #expect(hidden / (one.frame.width * one.frame.height) < 0.5, "\(p)")
            }
        } } }
    }
    @Test func everyKindOfDriveHasItsOwnIcon() {
        #expect(Symbols.drive(.internal, .ssd) == "internaldrive" && Symbols.drive(.external, .ssd) == "externaldrive" && Symbols.drive(.external, nil) == "externaldrive")
        #expect(Symbols.drive(.external, .hdd) == "drive-hdd" && Symbols.drive(.network, nil) == Symbols.networkDrive)
    }
    /// Apple's picture of the exact Mac, and the line icon when this system does not know it.
    @MainActor @Test func aMacNobodyKnowsHasNoPicture() {
        #expect(MacPicture.picture("Mac16,10") != nil && MacPicture.picture("MacBookPro18,4") != nil)
        #expect(MacPicture.picture(nil) == nil && MacPicture.picture("") == nil && MacPicture.picture("Mac999,1") == nil && MacPicture.picture("Unknown") == nil)
    }
}
