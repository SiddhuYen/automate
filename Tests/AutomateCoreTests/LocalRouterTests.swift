import XCTest
@testable import AutomateCore

/// Runs the real router script between two stand-in upstreams ("anthropic" and "ollama", python) that echo what
/// they received, so nothing leaves the Mac.
final class LocalRouterTests: XCTestCase {
    private var upstreams: [Process] = []

    private func standIn(_ name: String, port: Int) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = ["-I", "-c", """
        import http.server, json
        class H(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                body = json.loads(self.rfile.read(int(self.headers.get("content-length") or 0)))
                out = json.dumps({"upstream": "\(name)", "model": body.get("model"), "path": self.path,
                                  "auth": self.headers.get("authorization"), "key": self.headers.get("x-api-key"),
                                  "thinking": "thinking" in body,
                                  "system": [b.get("text") for b in body.get("system") or [] if isinstance(b, dict)]}).encode()
                self.send_response(200); self.send_header("content-type", "application/json")
                self.send_header("content-length", str(len(out))); self.end_headers(); self.wfile.write(out)
            def log_message(self, *a): pass
        http.server.HTTPServer(("127.0.0.1", \(port)), H).serve_forever()
        """]
        try p.run()
        upstreams.append(p)
    }

    override func tearDown() {
        LocalRouter.stop()
        for p in upstreams where p.isRunning { p.terminate() }
        unsetenv("AUTOMATE_ANTHROPIC_URL")
    }

    private func post(_ router: String, _ body: [String: Any]) throws -> [String: Any] {
        var req = URLRequest(url: URL(string: router + "/v1/messages?beta=true")!)
        req.httpMethod = "POST"
        req.setValue("Bearer sk-ant-oat-secret", forHTTPHeaderField: "authorization")
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let done = expectation(description: "reply")
        var out: [String: Any] = [:]
        URLSession.shared.dataTask(with: req) { data, _, _ in
            out = (data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 10)
        return out
    }

    func testRoutesByModelAndKeepsTheLoginAwayFromOllama() throws {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/python3") else { throw XCTSkip("no python3") }
        try standIn("anthropic", port: 18781)
        try standIn("ollama", port: 18782)
        setenv("AUTOMATE_ANTHROPIC_URL", "http://127.0.0.1:18781", 1)
        Thread.sleep(forTimeInterval: 0.8)
        guard let router = LocalRouter.ensureRunning(ollamaURL: "http://127.0.0.1:18782", port: 18783) else {
            return XCTFail("router didn't start")
        }
        XCTAssertEqual(router, "http://127.0.0.1:18783")
        // Already running: reused.
        XCTAssertEqual(LocalRouter.ensureRunning(ollamaURL: "http://127.0.0.1:18782", port: 18783), router)

        let local = try post(router, ["model": "qwen3.5-9b-abliterated-32k", "messages": []])
        XCTAssertEqual(local["upstream"] as? String, "ollama")
        XCTAssertEqual(local["path"] as? String, "/v1/messages?beta=true")
        XCTAssertNil(local["auth"] as? String, "the login token never goes to Ollama")
        XCTAssertEqual(local["key"] as? String, "ollama")

        let check = try post(router, ["model": "claude-sonnet-5-5", "messages": []])
        XCTAssertEqual(check["upstream"] as? String, "anthropic")
        XCTAssertEqual(check["auth"] as? String, "Bearer sk-ant-oat-secret")

        let search = try post(router, ["model": "qwen3.5-9b-abliterated-32k", "messages": [], "thinking": ["type": "enabled"],
                                       "tools": [["type": "web_search_20250305", "name": "web_search"]]])
        XCTAssertEqual(search["upstream"] as? String, "anthropic")
        XCTAssertEqual(search["model"] as? String, LocalModel.checkerModel)
        XCTAssertEqual(search["thinking"] as? Bool, false)

        let safety = try post(router, ["model": "qwen3.5-9b-abliterated-32k", "messages": [], "stop_sequences": ["</block>"],
                                       "system": [["type": "text", "text": "You are a security monitor for autonomous AI coding agents.\n..."]]])
        XCTAssertEqual(safety["upstream"] as? String, "anthropic")
        XCTAssertEqual(safety["model"] as? String, LocalModel.checkerModel)
        XCTAssertEqual(safety["auth"] as? String, "Bearer sk-ant-oat-secret")
        let billing = ["type": "text", "text": "x-anthropic-billing-header: cc_version=1; cch=abc;"]
        let ordinary = try post(router, ["model": "qwen3.5-9b-abliterated-32k", "messages": [],
                                         "system": [billing, ["type": "text", "text": "You are a Claude agent."]]])
        XCTAssertEqual(ordinary["upstream"] as? String, "ollama")
        XCTAssertEqual(ordinary["system"] as? [String], ["You are a Claude agent."], "the billing line doesn't go to Ollama")
        let checkWithBilling = try post(router, ["model": "qwen3.5-9b-abliterated-32k", "messages": [], "system": [billing,
            ["type": "text", "text": "You are a security monitor for autonomous AI coding agents."]]])
        XCTAssertEqual(checkWithBilling["upstream"] as? String, "anthropic", "the check is found behind the billing line")
        XCTAssertEqual((checkWithBilling["system"] as? [String])?.first, billing["text"], "…and keeps it")

        // A different Ollama address: a fresh router, not the old one.
        XCTAssertEqual(LocalRouter.ensureRunning(ollamaURL: "http://127.0.0.1:18784", port: 18783), router)
        XCTAssertEqual(LocalRouter.health(router), LocalRouter.healthLine(ollamaURL: "http://127.0.0.1:18784"))
    }

    func testNoPythonMeansNoRouter() {
        XCTAssertNil(LocalRouter.ensureRunning(port: 18785, python: "/nonexistent/python3"))
    }
}
