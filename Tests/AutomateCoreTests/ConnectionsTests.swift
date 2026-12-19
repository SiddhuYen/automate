import XCTest
@testable import AutomateCore

final class ConnectionsTests: XCTestCase {
    func testParsesMcpList() {
        let out = """
        Checking MCP server health…

        claude.ai Gmail: https://gmailmcp.googleapis.com/mcp/v1 - ✔ Connected
        claude.ai Slack: https://mcp.slack.com/mcp - ! Needs authentication
        plugin:garden:garden: sh /Users/x/garden-mcp - ✔ Connected
        abliterated: /x/uv run --quiet --script /x/server.py - ✗ Failed to connect
        my-api: https://a-b.example.com/mcp - ⏸ Pending approval
        probe: https://example.com/mcp (HTTP) - ✘ Failed to connect — HTTP 405: <title>A - B</title> x - y
        """
        let e = MCPEntry.parseList(out)
        XCTAssertEqual(e.map(\.name), ["claude.ai Gmail", "claude.ai Slack", "plugin:garden:garden", "abliterated", "my-api", "probe"])
        XCTAssertEqual(e.map(\.status), [.connected, .needsAuth, .connected, .failed, .pending, .failed])
        XCTAssertEqual(e[5].target, "https://example.com/mcp (HTTP)")
        XCTAssertTrue(e[5].statusText.hasPrefix("✘ Failed to connect"))
        XCTAssertEqual(e.map(\.kind), [.connector, .connector, .plugin, .server, .server, .server])
        XCTAssertEqual(e[0].displayName, "Gmail")
        XCTAssertEqual(e[2].displayName, "garden")
        XCTAssertEqual(e[3].target, "/x/uv run --quiet --script /x/server.py")
        XCTAssertEqual(e[4].target, "https://a-b.example.com/mcp")
        XCTAssertEqual(e[0].toolPrefix, "mcp__claude_ai_Gmail")
        XCTAssertEqual(e[2].toolPrefix, "mcp__plugin_garden_garden")
        XCTAssertEqual(e[4].toolPrefix, "mcp__my-api")
    }

    func testDraftJSON() throws {
        var d = MCPServerDraft()
        d.name = "github"
        d.command = "npx -y @modelcontextprotocol/server-github"
        d.arguments = "--dir '/Users/me/My Files'"
        d.environment = "GITHUB_TOKEN=abc=def\n\n# comment"
        XCTAssertNil(d.problem)
        let obj = try JSONSerialization.jsonObject(with: Data(d.json().utf8)) as! [String: Any]
        XCTAssertEqual(obj["type"] as? String, "stdio")
        XCTAssertEqual(obj["command"] as? String, "npx")
        XCTAssertEqual(obj["args"] as? [String], ["-y", "@modelcontextprotocol/server-github", "--dir", "/Users/me/My Files"])
        XCTAssertEqual(obj["env"] as? [String: String], ["GITHUB_TOKEN": "abc=def"])

        var h = MCPServerDraft()
        h.name = "remote"
        h.transport = .http
        h.url = "https://mcp.example.com/mcp"
        h.headers = "Authorization: Bearer x:y"
        XCTAssertNil(h.problem)
        let ho = try JSONSerialization.jsonObject(with: Data(h.json().utf8)) as! [String: Any]
        XCTAssertEqual(ho["type"] as? String, "http")
        XCTAssertEqual(ho["headers"] as? [String: String], ["Authorization": "Bearer x:y"])

        var bad = MCPServerDraft()
        bad.name = "claude.ai Thing"
        XCTAssertNotNil(bad.problem)
        bad.name = "has space"
        XCTAssertNotNil(bad.problem)
        bad.name = "ok"
        bad.environment = "NOEQUALS"
        bad.command = "x"
        XCTAssertNotNil(bad.problem)
    }

    func testShellSplit() {
        XCTAssertEqual(MCPServerDraft.shellSplit(#"a "b c" d\ e 'f "g"'"#), ["a", "b c", "d e", #"f "g""#])
        XCTAssertEqual(MCPServerDraft.shellSplit("  "), [])
        XCTAssertEqual(MCPServerDraft.shellSplit(#"x """#), ["x", ""])
    }

    func testPaste() {
        let desktop = #"{"mcpServers": {"fs": {"command": "npx", "args": ["-y", "x"]}, "web": {"url": "https://a.b/mcp"}}}"#
        guard case .success(let s) = MCPPaste.parse(desktop) else { return XCTFail() }
        XCTAssertEqual(s.map(\.name), ["fs", "web"])
        guard case .success(let one) = MCPPaste.parse(#"{"command": "uvx", "args": ["srv"]}"#, fallbackName: "mine") else { return XCTFail() }
        XCTAssertEqual(one.first?.name, "mine")
        XCTAssertEqual(MCPPaste.parse(#"{"command": "uvx"}"#).failureValue, .needsName)
        XCTAssertEqual(MCPPaste.parse("nope").failureValue, .notJSON)
        XCTAssertEqual(MCPPaste.parse(#"{"a": {"b": 1}}"#).failureValue, .notAServer("a"))
        guard case .success(let vs) = MCPPaste.parse(#"{"servers": {"v": {"type": "http", "url": "https://x.y"}}}"#) else { return XCTFail() }
        XCTAssertEqual(vs.first?.name, "v")
    }

    func testAPIEnvironmentAndPrompt() {
        var a = APIConnection()
        a.name = "Open Weather 3"
        a.baseURL = "https://api.openweathermap.org/data/3.0/"
        a.auth = .query
        a.authName = "appid"
        a.notes = "Use /onecall?lat=..&lon=.."
        XCTAssertEqual(a.slug, "OPEN_WEATHER_3")
        XCTAssertNil(a.problem)
        var b = APIConnection()
        b.name = "9lives"
        b.baseURL = "https://x.example"
        XCTAssertEqual(b.slug, "API_9LIVES")
        var off = APIConnection()
        off.name = "Off"
        off.baseURL = "https://off.example"
        off.enabled = false

        let env = APIConnections.environment([a, b, off], keys: [a.id: "k1"])
        XCTAssertEqual(env["AUTOMATE_API_OPEN_WEATHER_3_URL"], "https://api.openweathermap.org/data/3.0")
        XCTAssertEqual(env["AUTOMATE_API_OPEN_WEATHER_3_KEY"], "k1")
        XCTAssertEqual(env["AUTOMATE_API_9LIVES_URL"], nil)
        XCTAssertEqual(env["AUTOMATE_API_API_9LIVES_URL"], "https://x.example")
        XCTAssertNil(env["AUTOMATE_API_OFF_URL"])

        let prompt = APIConnections.systemPrompt([a, b, off], keys: [a.id: "k1"])!
        XCTAssertTrue(prompt.contains("?appid=$AUTOMATE_API_OPEN_WEATHER_3_KEY"))
        XCTAssertTrue(prompt.contains("Use /onecall"))
        XCTAssertTrue(prompt.contains("9lives") && prompt.contains("no key saved"))
        XCTAssertFalse(prompt.contains("k1"))
        XCTAssertFalse(prompt.contains("Off:"))
        XCTAssertNil(APIConnections.systemPrompt([off], keys: [:]))

        let r = APIConnections.testRequest(a, key: "k1")!
        XCTAssertEqual(r.url?.absoluteString, "https://api.openweathermap.org/data/3.0/?appid=k1")
        var h = APIConnection()
        h.name = "H"; h.baseURL = "https://h.example"; h.auth = .header; h.authName = "X-Key"
        XCTAssertEqual(APIConnections.testRequest(h, key: "s")?.value(forHTTPHeaderField: "X-Key"), "s")
        h.authName = ""
        XCTAssertNotNil(h.problem)
    }

    func testRequestEnvironmentArg() {
        var r = ClaudeRequest(prompt: "hi", cwd: URL(fileURLWithPath: "/tmp"))
        XCTAssertTrue(r.extraEnvironment.isEmpty)
        r.extraEnvironment["A"] = "1"
        XCTAssertFalse(r.arguments().contains("1")) // never on the command line
    }

    func testUserServerNames() throws {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("claude-\(UUID()).json")
        try Data(#"{"mcpServers": {"a": {}, "b": {}}, "projects": {"/x": {"mcpServers": {"c": {}}}}}"#.utf8).write(to: f)
        XCTAssertEqual(ClaudeCLI.userServerNames(configFile: f), ["a", "b"])
        try? FileManager.default.removeItem(at: f)
    }
}

private extension Result {
    var failureValue: Failure? { if case .failure(let e) = self { return e }; return nil }
}
