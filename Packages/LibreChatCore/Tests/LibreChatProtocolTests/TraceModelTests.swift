import Foundation
import LibreChatDomain
import Testing

/// The web's `buildTraceModel` and `flattenRows` on one response: a run that
/// called the model, ran a tool, then called the model again.
struct TraceModelTests {
    private func at(_ second: Int) -> String {
        "2026-12-14T10:00:\(String(format: "%02d", second)).000Z"
    }

    @Test func stepsGroupModelCallsWithTheToolsThatFollow() throws {
        let records = [
            TraceRecord(id: "run", messageId: "m1", kind: .span, role: .run, name: "run", startTime: at(0), endTime: at(10)),
            TraceRecord(id: "g1", messageId: "m1", parentId: "run", kind: .generation, role: .model, name: "call",
                        startTime: at(1), endTime: at(3), usage: TraceUsage(input: 10, output: 5), cost: 0.25),
            TraceRecord(id: "t1", messageId: "m1", parentId: "run", kind: .tool, name: "search", startTime: at(3), endTime: at(4)),
            TraceRecord(id: "g2", messageId: "m1", parentId: "run", kind: .generation, role: .model, name: "call",
                        startTime: at(5), endTime: at(7), cost: 0.5),
        ]
        let simple = TraceModel.build(records: records)
        let turn = try #require(simple.turns.first)
        #expect(simple.turns.count == 1 && turn.steps == 2 && turn.generations == 2 && turn.toolCalls == 1)
        let first = try #require(simple.steps[turn.stepKeys[0]])
        #expect(first.rootIds == ["g1", "t1"] && first.toolNames == [TraceToolCount(name: "search", count: 1)])
        #expect(first.cost == 0.25 && turn.cost == 0.75 && simple.summary.cost == 0.75)
        #expect(simple.summary.inputTokens == 10 && simple.summary.totalTokens == 15)
        #expect(simple.count == 3 && simple.nodes["run"]?.shown == false)

        #expect(simple.rows(collapsed: []).map(\.id) == [turn.key, first.key, "g1", "t1", turn.stepKeys[1], "g2"])
        #expect(simple.rows(collapsed: [first.key]).count == 4)
        #expect(simple.rows(collapsed: [turn.key], query: "search").map(\.id) == [turn.key, first.key, "t1"])

        let full = TraceModel.build(records: records, mode: .full)
        #expect(full.count == 4 && full.nodes["g2"]?.depth == 1)
        // An unpriced model call leaves the spend unknown rather than under-reported.
        var unpriced = records
        unpriced[3].cost = nil
        #expect(TraceModel.build(records: unpriced).summary.cost == nil)
    }
}
