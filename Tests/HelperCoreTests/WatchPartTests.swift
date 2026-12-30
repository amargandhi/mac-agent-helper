import Foundation
import Testing
@testable import HelperCore

@Suite struct WatchPartTests {
    private func agent(_ id: String, began: Double, bars: [WatchBar] = []) -> WatchAgent { var a = WatchAgent(id: id, tool: "claude", state: .working); a.began = began; a.bars = bars.isEmpty ? nil : bars; return a }
    private func bar(_ at: Double, _ n: Int, usd: Double? = nil, atLeast: Bool? = nil) -> WatchBar { WatchBar(at: at, tokens: n, output: 1, usd: usd, atLeast: atLeast) }

    @Test func partsMakeTheWhole() {
        var first = WatchPart(mark: "a.1.1", at: 1000); first.whole = true; first.agents = [agent("two", began: 20, bars: [bar(980, 5)]), agent("one", began: 10)]; first.burn = WatchBurn(at: 1000, bars: [bar(980, 5)]); first.counts = WatchCounts(listed: 2)
        var have = WatchPart.joined(nil, first); #expect(have.agents.map(\.id) == ["one", "two"] && have.whole == nil)
        var next = WatchPart(mark: "a.2.2", at: 1002); next.agents = [agent("two", began: 20, bars: [bar(980, 9), bar(1000, 3)]), agent("three", began: 30)]; next.gone = ["one"]; next.burn = WatchBurn(at: 1002, bars: [bar(1000, 3)])
        have.take(next); #expect(have.mark == "a.2.2" && have.agents.map(\.id) == ["two", "three"] && have.agents[0].bars?.map(\.tokens) == [9, 3] && have.burn?.bars.map(\.tokens) == [5, 3] && have.counts?.listed == 2)
        // Nothing new: only the time goes on. Ten minutes later the bars are over.
        have.take(WatchPart(mark: "a.2.2", at: 1004)); #expect(have.at == 1004 && have.burn?.at == 1004)
        var blind = WatchPart(mark: "a.2.2", at: 1006); blind.unread = ["tokens"]; have.take(blind); #expect(have.at == 1006 && have.burn?.at == 1004 && have.unread == ["tokens"])
        // A new book replaces everything.
        var other = WatchPart(mark: "b.1.1", at: 2000); other.whole = true; other.agents = [agent("nine", began: 1)]; have.take(other); #expect(have.agents.map(\.id) == ["nine"] && have.burn == nil)
    }
    @Test func aRateFallsByItselfAndSaysWhatHasNoPrice() {
        let b = [bar(900, 600, usd: 1), bar(990, 60, usd: 0.5, atLeast: true)]
        #expect(b.perSecond(at: 1000, known: 1000) == 1 && b.perSecond(at: 1100, known: 1100) == 0 && b.sum(now: 1000) == WatchUse(tokens: 660, output: 2, usd: 1.5, atLeast: true))
        #expect([bar(990, 60)].sum(now: 1000).usd == nil && [bar(990, 60, usd: 1)].sum(now: 1000).atLeast == nil)
    }
    @Test func aScreenAsksWithWhatItHasAndSaysThatItStops() {
        let a = WatchAsk(mac: "mini", viewer: "w1"); #expect(a.args(nil, sensors: false) == ["watch": true, "viewer": "w1", "wait": false, "on": "mini"] && a.stop == ["stop": true, "viewer": "w1", "on": "mini"])
        var w = LiveWindow(mac: "mini"); w.add(LivePoint(at: Date(timeIntervalSince1970: 500), cpu: 1, memory: nil, gpu: nil, working: nil)); w.watch = WatchPart(mark: "x.1.1", at: 500)
        #expect(a.args(w, sensors: false) == ["watch": true, "viewer": "w1", "wait": true, "on": "mini", "after": 500, "mark": "x.1.1"]); #expect(a.args(w)["fresh"] == true && a.args(w)["programs"] == nil)
        #expect(WatchAsk(mac: nil).viewer != WatchAsk(mac: nil).viewer)
    }
    @Test func theWordsOnTheLine() {
        #expect(LiveWord.line(.watch) == "watch" && LiveWord.look("watch") == .watch && LiveWord.look(LiveWord.line([.sensors, .watch])) == [.sensors, .watch] && LiveWord.line([]) == LiveWord.noSensors && LiveWord.look(LiveWord.stop) == nil && LiveWord.look("nonsense") == nil)
    }
    /// A later version may say more than this one knows.
    @Test func aNewerMacIsStillUnderstood() throws {
        let j = #"{"mark":"a.1.1","at":5,"new":1,"agents":[{"id":"x","tool":"claude","state":"dreaming","more":[1]}],"events":[{"at":1,"what":"sang","agent":"x","tool":"claude"}]}"#
        let p = try Wire.decoder().decode(WatchPart.self, from: Data(j.utf8)); #expect(p.agents[0].state == .unknown && p.events?[0].what == .unknown && p.isSound)
    }
    @Test func whatCannotBeShownIsRefused() {
        var p = WatchPart(mark: "a.1.1", at: 5); #expect(p.isSound); p.agents = [agent("x", began: .infinity)]; #expect(!p.isSound); p.agents = [agent("x", began: 1, bars: [bar(1, -5)])]; #expect(!p.isSound)
        p.agents = [agent(String(repeating: "x", count: 500), began: 1)]; #expect(!p.isSound); p.agents = (0..<65).map { agent("\($0)", began: 1) }; #expect(!p.isSound)
    }
    /// The readings start again after a clock was set. What is watched has a mark of its own and stays.
    @Test func aWindowThatStartsAnewKeepsWhatIsWatched() {
        var w = LiveWindow(mac: "mini"), x = LiveWindow(mac: "mini"); x.watch = WatchPart(mark: "a.1.1", at: 5); x.watch!.whole = true; x.watch!.agents = [agent("one", began: 1)]; w.merge(x); var r = LiveWindow(mac: "mini"); r.reset = true; w.merge(r); #expect(w.watch?.agents.count == 1)
    }
}
