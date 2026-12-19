import XCTest
@testable import AutomateCore

final class LocalModelTests: XCTestCase {
    let local = "local:qwen3.5-9b-abliterated-32k"

    func testIdsAndLabels() {
        XCTAssertTrue(ClaudeModels.ids.contains(local))
        XCTAssertTrue(ClaudeModels.isLocal(local))
        XCTAssertFalse(ClaudeModels.isLocal("local:"))
        XCTAssertFalse(ClaudeModels.isLocal("opus"))
        XCTAssertFalse(ClaudeModels.isLocal(nil))
        XCTAssertEqual(ClaudeModels.cliName(local), "qwen3.5-9b-abliterated-32k")
        XCTAssertEqual(ClaudeModels.cliName("claude-opus-5-5"), "claude-opus-5-5")
        XCTAssertEqual(ClaudeModels.label(for: local), "Local · Qwen3.5 9B (abliterated)")
        XCTAssertEqual(ClaudeModels.label(for: "local:llama3.1:8b"), "Local · llama3.1:8b")
    }

    func testLocalRequestGetsOllamaSettings() {
        var r = ClaudeRequest(prompt: "hi", cwd: URL(fileURLWithPath: "/tmp"))
        r.model = local
        r.disallowedTools = ["WebFetch", "Agent"]
        let args = r.arguments()
        let m = args.firstIndex(of: "--model")!
        XCTAssertEqual(args[m + 1], "qwen3.5-9b-abliterated-32k")
        let d = args.firstIndex(of: "--disallowed-tools")!
        XCTAssertEqual(args[d + 1], (["WebFetch", "Agent"] + LocalModel.unusableTools.filter { $0 != "Agent" })
            .joined(separator: ","))
        let env = r.environment(base: ["ANTHROPIC_API_KEY": "sk-x", "CLAUDECODE": "1", "HOME": "/h"], path: "/bin")
        XCTAssertNil(env["ANTHROPIC_API_KEY"])
        XCTAssertNil(env["CLAUDECODE"])
        XCTAssertEqual(env["PATH"], "/bin")
        XCTAssertEqual(env["HOME"], "/h")
        XCTAssertEqual(env["ANTHROPIC_BASE_URL"], LocalModel.baseURL)
        XCTAssertEqual(env["ANTHROPIC_AUTH_TOKEN"], "ollama")
        XCTAssertEqual(env["CLAUDE_CODE_ATTRIBUTION_HEADER"], "0")
        XCTAssertEqual(env["CLAUDE_CODE_AUTO_COMPACT_WINDOW"], "32768")
        XCTAssertEqual(env["ANTHROPIC_DEFAULT_HAIKU_MODEL"], "qwen3.5-9b-abliterated-32k")
        XCTAssertNil(env["CLAUDE_CODE_AUTO_MODE_MODEL"])
    }

    func testThroughTheRouterTheLoginStays() {
        var r = ClaudeRequest(prompt: "hi", cwd: URL(fileURLWithPath: "/tmp"))
        r.model = local
        r.chrome = true
        XCTAssertTrue(r.arguments().contains("--chrome"))
        let env = r.environment(base: ["HOME": "/h"], path: "/bin", localRouter: "http://127.0.0.1:11435")
        XCTAssertEqual(env["ANTHROPIC_BASE_URL"], "http://127.0.0.1:11435")
        // No token of its own: Claude Code keeps the claude.ai login (Chrome, connectors, tool search).
        XCTAssertNil(env["ANTHROPIC_AUTH_TOKEN"])
        XCTAssertNil(env["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"])
        XCTAssertNil(env["CLAUDE_CODE_ATTRIBUTION_HEADER"], "Anthropic needs the billing line; the router drops it for Ollama")
        XCTAssertEqual(env["CLAUDE_CODE_AUTO_MODE_MODEL"], LocalModel.checkerModel)
        XCTAssertTrue(LocalModel.checkerModel.hasPrefix("claude-"))
        XCTAssertEqual(env["ANTHROPIC_SMALL_FAST_MODEL"], "qwen3.5-9b-abliterated-32k")
        // A Claude model never gets the router, even if one is passed.
        r.model = "opus"
        XCTAssertNil(r.environment(base: [:], path: "/bin", localRouter: "http://127.0.0.1:11435")["ANTHROPIC_BASE_URL"])
    }

    func testClaudeModelsUnchanged() {
        for model in [nil, "opus", "haiku", "claude-fable-5-2"] as [String?] {
            var r = ClaudeRequest(prompt: "hi", cwd: URL(fileURLWithPath: "/tmp"))
            r.model = model
            r.disallowedTools = ["WebFetch"]
            let args = r.arguments()
            if let model { XCTAssertEqual(args[args.firstIndex(of: "--model")! + 1], model) }
            else { XCTAssertFalse(args.contains("--model")) }
            XCTAssertEqual(args[args.firstIndex(of: "--disallowed-tools")! + 1], "WebFetch")
            let base = ["ANTHROPIC_API_KEY": "sk-x", "HOME": "/h"]
            XCTAssertEqual(r.environment(base: base, path: "/bin"), ["HOME": "/h", "PATH": "/bin"])
        }
        var r = ClaudeRequest(prompt: "hi", cwd: URL(fileURLWithPath: "/tmp"))
        r.model = "opus"
        XCTAssertFalse(r.arguments().contains("--disallowed-tools"))
    }

    func testFallbackNeverMovesALocalThread() {
        let err = "Fable limit reached · continuing on Fable uses usage credits"
        XCTAssertFalse(ModelFallback.shouldSwitch(model: local, errorText: err))
        XCTAssertTrue(ModelFallback.shouldSwitch(model: "fable", errorText: err))
    }

    func testHasModel() {
        let tags = #"{"models":[{"name":"qwen3.5-9b-abliterated-32k:latest"},{"name":"llama3.1:8b"}]}"#
        XCTAssertTrue(LocalModel.hasModel("qwen3.5-9b-abliterated-32k", tagsJSON: tags))
        XCTAssertTrue(LocalModel.hasModel("qwen3.5-9b-abliterated-32k:latest", tagsJSON: tags))
        XCTAssertTrue(LocalModel.hasModel("llama3.1:8b", tagsJSON: tags))
        XCTAssertFalse(LocalModel.hasModel("llama3.1", tagsJSON: tags))
        XCTAssertFalse(LocalModel.hasModel("x", tagsJSON: "not json"))
    }

    func testCheckSaysOllamaIsntRunning() {
        // Nothing listens on port 9 (discard) on a Mac.
        let p = LocalModel.check(model: "x", baseURL: "http://127.0.0.1:9", timeout: 1)
        XCTAssertEqual(p, .notRunning("http://127.0.0.1:9"))
        XCTAssertTrue(p?.errorDescription?.contains("Open the Ollama app") == true)
    }
}
