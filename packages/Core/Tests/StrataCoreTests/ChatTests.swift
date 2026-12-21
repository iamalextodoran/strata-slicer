import Foundation
import Testing
@testable import StrataCore

/// Answers like Anthropic would, from a list, and keeps what was sent.
final class ScriptedAnthropic: ChatTransport, @unchecked Sendable {
    var answers: [(Int, JSON)]
    private(set) var sent: [(body: [String: JSON], key: String, headers: [String: String])] = []
    init(_ answers: [(Int, JSON)]) { self.answers = answers }
    func send(_ body: Data, key: String, headers: [String: String]) async throws -> (status: Int, body: Data, retryAfter: Double?) {
        guard case .object(let o) = try JSONDecoder().decode(JSON.self, from: body) else { throw Refusal("not an object") }
        sent.append((o, key, headers))
        guard !answers.isEmpty else { throw Refusal("nothing left to answer") }
        let (status, json) = answers.removeFirst()
        return (status, try JSONEncoder().encode(json), nil)
    }
    var raw: [Data] = []
}

func said(_ text: String, stop: String = "end_turn", _ more: [JSON] = []) -> (Int, JSON) {
    (200, ["role": "assistant", "content": .array([["type": "text", "text": .string(text)]] + more), "stop_reason": .string(stop), "usage": ["input_tokens": 10, "output_tokens": 5, "cache_read_input_tokens": 1000]])
}
func calls(_ tools: [(String, String, JSON)]) -> (Int, JSON) {
    (200, ["role": "assistant", "content": .array([["type": "thinking", "thinking": "", "signature": "sig"]] + tools.map { ["type": "tool_use", "id": .string($0.0), "name": .string($0.1), "input": $0.2] }),
           "stop_reason": "tool_use", "usage": ["input_tokens": 10, "output_tokens": 5]])
}

@MainActor @Suite("Chat")
struct ChatTests {
    final class Used { var calls: [(String, [String: JSON])] = [] }

    func chat(_ t: ScriptedAnthropic, key: String? = "sk-test", answer: @escaping (String, [String: JSON]) async -> AIControl.Answer = { _, _ in .init(content: [.text("ok")], failed: false) }) -> (Chat, Used) {
        let used = Used()
        let c = Chat(transport: t, keys: MemoryKeys(key), wait: { _ in }) { name, input in used.calls.append((name, input)); return await answer(name, input) }
        return (c, used)
    }

    @Test("Runs Claude's tools in Strata and sends back what they said, until Claude is done")
    func toolRound() async throws {
        let t = ScriptedAnthropic([calls([("t1", "get_workspace", [:]), ("t2", "look", ["view": "top"])]), said("There's one cube, 20 mm.")])
        let (c, used) = chat(t) { name, _ in name == "look" ? .init(content: [.png(Data([1, 2, 3]))], failed: false) : .init(content: [.text("1 model: cube")], failed: false) }
        c.send("  what's on the bed?  "); await c.finish()

        #expect(used.calls.map(\.0) == ["get_workspace", "look"] && used.calls[1].1 == ["view": "top"])
        #expect(c.lines.map(\.kind) == [.you, .tool(failed: false), .tool(failed: false), .claude] && c.lines[0].text == "what's on the bed?" && c.lines[3].text == "There's one cube, 20 mm.")
        #expect(c.lines[1].text == "See what's open" || !c.lines[1].text.isEmpty)
        #expect(t.sent.count == 2 && t.sent.allSatisfy { $0.key == "sk-test" && $0.headers["anthropic-version"] == Chat.version && $0.headers["anthropic-beta"] == "server-side-fallback-2026-07-01" })
        let first = t.sent[0].body, second = t.sent[1].body
        #expect(first["model"] == "claude-opus-5-5" && first["fallbacks"] == "default" && first["output_config"] == ["effort": "medium"] && first["cache_control"] == ["type": "ephemeral"])
        #expect(first["thinking"] == nil && first["temperature"] == nil)
        #expect(!String(decoding: try Chat.encoder.encode(JSON.object(first)), as: UTF8.self).contains("sk-test"))            // the key only goes in the header
        // Same tools and system every time, so the cache is hit.
        #expect(first["tools"] == second["tools"] && first["system"] == second["system"])
        #expect(try Chat.encoder.encode(JSON.array(Chat.tools)) == Chat.encoder.encode(JSON.array(Chat.tools)))
        guard case .array(let m)? = second["messages"], m.count == 3, case .object(let back) = m[2], case .array(let results)? = back["content"] else { Issue.record("messages: \(String(describing: second["messages"]))"); return }
        // Claude's own blocks go back exactly as they came, thinking included.
        guard case .object(let mine) = m[1], case .array(let blocks)? = mine["content"] else { Issue.record("no assistant turn"); return }
        #expect(blocks.first == ["type": "thinking", "thinking": "", "signature": "sig"])
        #expect(results == [["type": "tool_result", "tool_use_id": "t1", "content": [["type": "text", "text": "1 model: cube"]]],
                            ["type": "tool_result", "tool_use_id": "t2", "content": [["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": "AQID"]]]]])
        #expect(c.history.count == 4 && !c.unanswered && !c.busy && c.usage.cached == 1000 && c.usage.output == 10)
    }

    @Test("A tool that fails shows why, and Claude hears it as an error")
    func toolFails() async throws {
        let t = ScriptedAnthropic([calls([("t1", "slice", [:])]), said("AI control is off: switch it on in the AI panel.")])
        let (c, _) = chat(t) { _, _ in .init(content: [.text("AI control is off in Strata.")], failed: true) }
        c.send("slice it"); await c.finish()
        #expect(c.lines[1] == Chat.Line(id: 1, kind: .tool(failed: true), text: "Slicing: AI control is off in Strata."))
        guard case .array(let m)? = t.sent[1].body["messages"], case .object(let r) = m[2], case .array(let b)? = r["content"], case .object(let result) = b[0] else { Issue.record("no result"); return }
        #expect(result["is_error"] == true)
    }

    @Test("Stop in the middle of a tool: the tool is told, what was asked stays, and what comes next joins it")
    func stopInTool() async throws {
        let t = ScriptedAnthropic([calls([("t1", "slice", [:]), ("t2", "look", [:])]), said("Sliced.")])
        let (c, used) = chat(t) { _, _ in
            try? await Task.sleep(for: .seconds(10))
            return Task.isCancelled ? .init(content: [.text("Canceled. Nothing was changed.")], failed: true) : .init(content: [.text("done")], failed: false)
        }
        c.send("slice it")
        while used.calls.isEmpty { await Task.yield() }
        c.stop(); await c.finish()
        #expect(used.calls.count == 1 && c.lines.last?.text == "Stopped." && c.unanswered && t.sent.count == 1)
        guard case .object(let last)? = c.history.last, case .array(let r)? = last["content"] else { Issue.record("no results"); return }
        #expect(r.count == 2 && r.allSatisfy { if case .object(let b) = $0 { b["is_error"] == true } else { false } })     // every call has its answer

        c.send("never mind, just look"); await c.finish()
        guard case .array(let m)? = t.sent[1].body["messages"], case .object(let joined) = m[2], case .array(let parts)? = joined["content"] else { Issue.record("not joined"); return }
        #expect(m.count == 3 && parts.count == 3 && parts[2] == ["type": "text", "text": "never mind, just look"])
        #expect(c.lines.last?.text == "Sliced." && !c.unanswered)
    }

    @Test("Busy is tried again; a wrong key, no credits and a refusal say what to do")
    func problems() async throws {
        let busy: (Int, JSON) = (529, ["type": "error", "error": ["type": "overloaded_error", "message": "Overloaded"]])
        var t = ScriptedAnthropic([busy, busy, said("Hi.")])
        var (c, _) = chat(t)
        c.send("hi"); await c.finish()
        #expect(t.sent.count == 3 && c.lines.last?.text == "Hi.")

        t = ScriptedAnthropic([(401, ["type": "error", "error": ["type": "authentication_error", "message": "invalid x-api-key"]])]); (c, _) = chat(t)
        c.send("hi"); await c.finish()
        #expect(c.lines.last?.kind == .problem && c.lines.last!.text.hasPrefix("Anthropic didn't accept the key") && c.unanswered)
        #expect(Chat.problem(400, try JSONEncoder().encode(JSON.object(["error": ["message": "Your credit balance is too low to access the API."]]))).contains("out of credits"))

        t = ScriptedAnthropic([(200, ["content": [], "stop_reason": "refusal"]), said("Sure.")]); (c, _) = chat(t)
        c.send("first"); await c.finish()
        #expect(c.lines.last?.text.hasPrefix("Claude declined") == true && c.history.count == 1 && c.unanswered)
        c.send("second"); await c.finish()
        guard case .array(let m)? = t.sent[1].body["messages"] else { Issue.record("no messages"); return }
        #expect(m.count == 1 && c.history.count == 2)

        (c, _) = chat(ScriptedAnthropic([]), key: nil)
        #expect(!c.hasKey)
        c.send("hi"); await c.finish()
        #expect(c.lines.last?.text == "Add your Anthropic API key first.")
        try c.setKey("  sk-new \n"); #expect(c.hasKey)
        try c.setKey(""); #expect(!c.hasKey)
    }

    @Test("Haiku goes without the fallback, which it doesn't have")
    func haiku() async {
        let t = ScriptedAnthropic([said("Hi.")]); let (c, _) = chat(t)
        c.model = .haiku; c.send("hi"); await c.finish()
        #expect(t.sent[0].body["model"] == "claude-haiku-5-5" && t.sent[0].body["fallbacks"] == nil && t.sent[0].headers["anthropic-beta"] == nil)
    }

    @Test("Through Strata's own rules: off is off, and on, it changes the bed")
    func realGate() async throws {
        let w = try bed(brick), control = AIControl(runner(w), isOn: false, rest: .milliseconds(10))
        let t = ScriptedAnthropic([calls([("t1", "get_workspace", [:])]), said("Off."), calls([("t2", "edit_models", ["action": "move_by", "x_mm": 5])]), said("Moved.")])
        let c = Chat(transport: t, keys: MemoryKeys("k"), wait: { _ in }) { await control.use($0, $1, as: Chat.name) }
        c.send("what's there?"); await c.finish()
        #expect(c.lines[1].kind == .tool(failed: true) && c.lines[1].text.contains("AI control is off"))
        let x = w.scene.models[0].position.x
        control.isOn = true
        c.send("move it 5 mm right"); await c.finish()
        #expect(c.lines.last?.text == "Moved." && abs(w.scene.models[0].position.x - x - 5) < 1e-6 && w.undoTitle != nil, "\(c.lines)")
    }
}
