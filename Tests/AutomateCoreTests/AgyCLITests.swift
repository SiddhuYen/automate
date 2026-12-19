import XCTest
@testable import AutomateCore

final class AgyCLITests: XCTestCase {
    func testModelIds() {
        XCTAssertTrue(ClaudeModels.isAgy("agy:gemini-4-neon"))
        XCTAssertFalse(ClaudeModels.isAgy("agy:"))
        XCTAssertFalse(ClaudeModels.isAgy("opus"))
        XCTAssertFalse(ClaudeModels.isLocal("agy:gemini-4-neon"))
        XCTAssertEqual(ClaudeModels.cliName("agy:gemini-4-carbon"), "gemini-4-carbon")
        XCTAssertEqual(ClaudeModels.label(for: "agy:gemini-4-neon"), "Gemini 4 Neon (agy)")
        XCTAssertEqual(ClaudeModels.label(for: "agy:gemini-9"), "gemini-9 (agy)")
        XCTAssertTrue(ClaudeModels.ids.contains("agy:gemini-4-hydrogen"))
    }

    func testEffortIsClampedToWhatTheModelTakes() {
        XCTAssertEqual(AgyCLI.effort("max", model: "gemini-4-carbon"), "high")
        XCTAssertEqual(AgyCLI.effort("xhigh", model: "gemini-4-carbon"), "high")
        XCTAssertEqual(AgyCLI.effort("max", model: "gemini-4-neon"), "xhigh")
        XCTAssertEqual(AgyCLI.effort("low", model: "gemini-4-neon"), "low")
        XCTAssertNil(AgyCLI.effort(nil, model: "gemini-4-neon"))
        XCTAssertEqual(AgyCLI.effort("high", model: "unknown-model"), "high")
    }

    func testArguments() {
        var r = ClaudeRequest(prompt: "hi", cwd: URL(fileURLWithPath: "/tmp"))
        r.model = "agy:gemini-4-carbon"
        r.effort = "max"
        r.permissionMode = .plan
        r.resumeSessionId = "abc"
        r.addDirs = [URL(fileURLWithPath: "/tmp/x")]
        r.allowedTools = ["Bash"]   // Claude Code's names: not passed to agy
        let a = AgyCLI.arguments(for: r)
        XCTAssertEqual(a, ["--output-format", "stream-json", "--input-format", "stream-json", "--conversation", "abc",
                           "--model", "gemini-4-carbon", "--effort", "high", "--mode", "plan",
                           "--add-dir", "/tmp/x", "-p", ""])
        r.permissionMode = .bypassPermissions
        XCTAssertTrue(AgyCLI.arguments(for: r).contains("--dangerously-skip-permissions"))
        r.permissionMode = .acceptEdits
        XCTAssertTrue(AgyCLI.arguments(for: r).joined(separator: " ").contains("--mode accept-edits"))
        r.permissionMode = .dontAsk
        XCTAssertFalse(AgyCLI.arguments(for: r).contains("--mode"))
    }

    func testSystemPromptGoesInFrontOfTheMessage() throws {
        var r = ClaudeRequest(prompt: "Do the thing", cwd: URL(fileURLWithPath: "/tmp"))
        XCTAssertEqual(AgyCLI.message(for: r), "Do the thing")
        r.appendSystemPrompt = "Be brief."
        let m = AgyCLI.message(for: r)
        XCTAssertTrue(m.hasPrefix("<automate-instructions>"))
        XCTAssertTrue(m.contains("Be brief."))
        XCTAssertTrue(m.hasSuffix("\n\nDo the thing"))
        let line = AgyCLI.inputLine("x\ny")
        XCTAssertEqual(line.last, 0x0A)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: line.dropLast()) as? [String: Any])
        XCTAssertEqual(obj["event"] as? String, "user")
        XCTAssertEqual((obj["message"] as? [String: Any])?["content"] as? String, "x\ny")
    }

    /// Lines agy 1.5.32 really printed (tool list trimmed).
    func testTranslatesARealRun() {
        let lines = [
            #"{"event":"init","conversation_id":"c86","init":{"model":"gemini-4-neon-low","cwd":"/tmp/agy-probe","tools":["read_file"]}}"#,
            #"{"event":"step_update","step_update":{"conversation_id":"c86","step_index":0,"state":"DONE","step_type":"user_input"}}"#,
            #"{"event":"step_update","step_update":{"conversation_id":"c86","step_index":1,"state":"DONE","step_type":"agent_response","duration_seconds":28.2}}"#,
            #"{"event":"step_update","step_update":{"conversation_id":"c86","step_index":2,"state":"ACTIVE","step_type":"tool","tool_name":"read_file","tool_info":{"name":"read_file","parameters":{"Path":"/tmp/agy-probe/a.txt"}}}}"#,
            #"{"event":"step_update","step_update":{"conversation_id":"c86","step_index":2,"state":"DONE","step_type":"tool","tool_name":"read_file","duration_seconds":0.58,"tool_info":{"name":"read_file","parameters":{"Path":"/tmp/agy-probe/a.txt"},"output":"1 lines, 6 bytes"}}}"#,
            #"{"event":"step_update","step_update":{"conversation_id":"c86","step_index":3,"state":"ACTIVE","step_type":"agent_response","text_delta":"a.txt contains: "}}"#,
            #"{"event":"step_update","step_update":{"conversation_id":"c86","step_index":3,"state":"ACTIVE","step_type":"agent_response","text_delta":"`hello`"}}"#,
            #"{"event":"step_update","step_update":{"conversation_id":"c86","step_index":3,"state":"DONE","step_type":"agent_response","text_delta":"\n","duration_seconds":2.69}}"#,
            #"{"event":"result","result":{"conversation_id":"c86","status":"SUCCESS","response":"a.txt contains: `hello`\n","duration_seconds":31.02,"num_turns":1}}"#,
        ]
        let t = AgyEventTranslator(streamText: true)
        let events = lines.flatMap { t.translate(line: $0) }
        XCTAssertEqual(events, [
            .sessionStarted(sessionId: "c86", model: "agy:gemini-4-neon-low", cwd: "/tmp/agy-probe"),
            .toolUse(id: "agy-c86-2", name: "read_file", summary: "/tmp/agy-probe/a.txt"),
            .toolResult(toolUseId: "agy-c86-2", text: "1 lines, 6 bytes", isError: false),
            .textDelta("a.txt contains: "), .textDelta("`hello`"), .textDelta("\n"),
            .text("a.txt contains: `hello`"),
            .result(text: "a.txt contains: `hello`", isError: false, costUSD: nil, sessionId: "c86", durationMs: 31020),
        ])
        // Without streaming, only the finished text.
        let quiet = AgyEventTranslator(streamText: false)
        XCTAssertFalse(lines.flatMap { quiet.translate(line: $0) }.contains { if case .textDelta = $0 { return true }; return false })
    }

    func testErrorResult() {
        let line = #"{"event":"result","result":{"conversation_id":"","status":"ERROR","response":"","error":"invalid model selection","duration_seconds":0}}"#
        let t = AgyEventTranslator(streamText: false)
        XCTAssertEqual(t.translate(line: line), [.result(text: "invalid model selection", isError: true, costUSD: nil,
                                                          sessionId: nil, durationMs: 0)])
    }

    /// Real agy, signed in: `AGY_LIVE=1 swift test --filter AgyCLITests/testLive`. Two turns, the second resumed.
    func testLive() async throws {
        guard ProcessInfo.processInfo.environment["AGY_LIVE"] != nil else { throw XCTSkip("set AGY_LIVE=1") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("automate-agy-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "kumquat\n".write(to: dir.appendingPathComponent("fruit.txt"), atomically: true, encoding: .utf8)
        let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
        let location = ClaudeLocation(executable: "/usr/bin/false", path: path)

        func run(_ r: ClaudeRequest) async throws -> [ClaudeEvent] {
            let s = try ClaudeSession.start(r, location: location, timeout: 300)
            var out: [ClaudeEvent] = []
            for await e in s.events { out.append(e) }
            return out
        }
        var r = ClaudeRequest(prompt: "Read fruit.txt with a tool and reply with just the word in it.", cwd: dir)
        r.model = "agy:gemini-4-neon"
        r.effort = "low"
        r.permissionMode = .auto
        r.appendSystemPrompt = "Always answer in lowercase."
        r.streamText = true
        let first = try await run(r)
        guard case .sessionStarted(let sid, _, _)? = first.first else { return XCTFail("no init: \(first)") }
        XCTAssertTrue(first.contains { if case .toolUse = $0 { return true }; return false }, "\(first)")
        guard case .result(let text, let isError, _, _, _)? = first.last else { return XCTFail("no result: \(first)") }
        XCTAssertFalse(isError, text)
        XCTAssertTrue(text.lowercased().contains("kumquat"), text)

        var r2 = ClaudeRequest(prompt: "What word did you just read? Reply with just it.", cwd: dir)
        r2.model = "agy:gemini-4-neon"
        r2.effort = "low"
        r2.resumeSessionId = sid
        let second = try await run(r2)
        guard case .result(let t2, let e2, _, let sid2, _)? = second.last else { return XCTFail("no result: \(second)") }
        XCTAssertFalse(e2, t2)
        XCTAssertEqual(sid2, sid)
        XCTAssertEqual(t2, "kumquat", "the first message's instructions should still hold")
    }
}
