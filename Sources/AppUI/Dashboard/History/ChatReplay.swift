import HelperCore
import ReplayKit
import SwiftUI

/// The replays one chat has, from what its page has already read. Nothing is asked for, and only numbers and times go on: never a title, a name or an id.
enum ChatReplay {
    /// What can be shown, in the order of the menu. What is on the page comes first, so one click saves that.
    static func metrics(_ f: RunFact, line: RunLine?, branch: RunBranch?, isFlow: Bool) -> [ReplayMetric] {
        let hasLine = (line?.points.count ?? 0) > 1, hasFlow = (branch?.nodes.count ?? 0) > 1
        // A price has to be of the same work as the tokens: the chat's own does not stand for its sub-agents.
        let price = branch.map(\.total.cost.usd) ?? ((line?.points.last?.subagents ?? 0) == 0 ? f.usd : nil)
        let tokens: [ReplayMetric] = hasLine ? [.tokens] : [], flow: [ReplayMetric] = hasFlow ? [.branches] : []
        return (isFlow ? flow + tokens : tokens + flow) + (hasLine && price != nil ? [.spend] : [])
    }
    @MainActor static func picks(_ id: String, _ chats: ChatStore, isFlow: Bool) -> [ReplaySaveButton.Pick] {
        guard let f = chats.known(id) else { return [] }; let reads = chats.reads
        return metrics(f, line: reads.lines[id]?.value, branch: reads.branches[id]?.value, isFlow: isFlow).map { m in
            .init(m) {
                let card = try ReplayCard.task(chats.known(id) ?? f, line: reads.lines[id]?.value, branch: reads.branches[id]?.value, metric: m)
                guard m != .spend || card.estimatedUSD != nil else { throw ReplayError.noData }; return card
            }
        }
    }
}
/// Between the figures and the picture: which picture it is, and the way to save it. What became of it stands below, where a whole sentence has room.
struct ChatReplayRow<Lead: View, End: View>: View {
    let picks: [ReplaySaveButton.Pick]
    @ViewBuilder let lead: Lead
    @ViewBuilder let end: End
    @State private var saver = ReplaySaver()
    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 8) { lead; Spacer(minLength: 0); ReplaySaveButton(picks: picks, saver: saver); end }
            if saver.phase != .idle { ReplaySaveStatus(saver: saver) }
        }
    }
}
