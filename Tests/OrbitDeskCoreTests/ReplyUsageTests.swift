import Foundation
import Testing
@testable import OrbitDeskCore

struct ReplyUsageTests {
    @Test func countsOnlyThisTurnWithoutDuplicateSamples() throws {
        var meter = TurnMeter()
        meter.begin(at: 10)
        let first = ["last":["inputTokens":100,"outputTokens":20,"cachedInputTokens":30,"reasoningOutputTokens":5],
                     "total":["inputTokens":800,"outputTokens":160]]
        meter.record(first)
        meter.record(first)
        meter.record(["last":["inputTokens":50,"outputTokens":10,"cachedInputTokens":10,"reasoningOutputTokens":2],
                      "total":["inputTokens":850,"outputTokens":170]])
        meter.tool("a", started: true, at: 11)
        meter.tool("b", started: true, at: 12)
        meter.tool("a", started: false, at: 13)
        meter.tool("b", started: false, at: 15)
        let result = try #require(meter.finish(at: 20))
        #expect(result.input == 150 && result.output == 30)
        #expect(result.total == 180 && result.cached == 40 && result.reasoning == 7)
        #expect(result.excludedToolSeconds == 4)
        #expect(result.rate == 5)
        var message = CollabMessage(senderType: .agent, senderName: "test")
        message.usage = result
        let data = try JSONEncoder().encode(message)
        #expect(try JSONDecoder().decode(CollabMessage.self, from: data).usage == result)
    }

    @Test func historicalCountsNeverCrossTurnBoundaries() {
        let history = """
        {"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":999,"output_tokens":999}}}}
        {"type":"event_msg","payload":{"type":"task_started","turn_id":"a"}}
        {"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":70,"output_tokens":30}}}}
        {"type":"event_msg","payload":{"type":"task_complete","turn_id":"a","duration_ms":3000}}
        {"type":"event_msg","payload":{"type":"task_started","turn_id":"b"}}
        {"type":"event_msg","payload":{"type":"task_complete","turn_id":"b"}}
        """
        let values = ReplyUsage.history(Data(history.utf8))
        #expect(values["a"]?.total == 100 && values["a"]?.rate == 10)
        #expect(values["b"] == nil)
        #expect(ReplyUsage(["inputTokens": 5]) == nil)
        #expect(ReplyUsage(["inputTokens": 5, "outputTokens": -3]) == nil)
        #expect(ReplyUsage(["prompt_tokens": 4, "completion_tokens": 9])?.rate == nil)
    }
}
