import Foundation

/// One address for Claude Code when a thread or loop runs on a local model, so it can keep your claude.ai login
/// (and with it Claude in Chrome, the claude.ai connectors like Gmail and Calendar, and tool search):
///   - requests for the local model go to Ollama, without your login token;
///   - requests for a Claude model ("claude-…") go to Anthropic exactly as Claude Code sent them;
///   - Auto mode's safety check (recognized by its prompt: Claude Code sends it on the local model's name) goes to
///     Anthropic on `LocalModel.checkerModel`, so Auto mode works and a real Claude model vets each risky action;
///   - Claude Code's web search (a request carrying Anthropic's server-side `web_search` tool, which Ollama can't run)
///     goes to Anthropic on `checkerModel`, so local runs can search the web too.
/// It's a small python3 script (macOS ships one with the Command Line Tools) that Automate starts the first time a
/// local run needs it and that exits when Automate does. Without python3 the run falls back to talking to Ollama
/// directly: same model, but no Chrome, no connectors and no Auto-mode check.
public enum LocalRouter {
    /// Bump when the script changes, so a router from an older Automate isn't reused.
    public static let version = "4"

    /// `AUTOMATE_ROUTER_PORT` overrides the port.
    public static var port: Int {
        Int(ProcessInfo.processInfo.environment["AUTOMATE_ROUTER_PORT"] ?? "") ?? 11435
    }

    public static var url: String { "http://127.0.0.1:\(port)" }

    private static let lock = NSLock()
    private static var process: Process?

    /// The router's address if it's up (starting it if needed) and pointed at `ollamaURL`; nil if it can't run.
    public static func ensureRunning(ollamaURL: String = LocalModel.baseURL, port: Int = LocalRouter.port,
                                     python: String = "/usr/bin/python3") -> String? {
        lock.lock(); defer { lock.unlock() }
        let address = "http://127.0.0.1:\(port)"
        let expected = healthLine(ollamaURL: ollamaURL)
        if health(address) == expected { return address }
        if let p = process, p.isRunning { p.terminate(); p.waitUntilExit() }
        process = nil
        guard FileManager.default.isExecutableFile(atPath: python) else { return nil }
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("automate-local-router-v\(version).py")
        do { try self.script.write(to: script, atomically: true, encoding: .utf8) } catch { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: python)
        p.arguments = ["-I", script.path, String(port)]
        var env = ProcessInfo.processInfo.environment
        env["AUTOMATE_OLLAMA_URL"] = ollamaURL
        env["AUTOMATE_ROUTER_HEALTH"] = expected
        env["AUTOMATE_CHECKER_MODEL"] = LocalModel.checkerModel
        p.environment = env
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        process = p
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if health(address) == expected { return address }
            if !p.isRunning { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        if p.isRunning { p.terminate() }
        process = nil
        return nil
    }

    /// Stop the router this app started (tests).
    public static func stop() {
        lock.lock(); defer { lock.unlock() }
        if let p = process, p.isRunning { p.terminate(); p.waitUntilExit() }
        process = nil
    }

    public static func healthLine(ollamaURL: String) -> String { "automate-router \(version) \(ollamaURL)" }

    public static func health(_ address: String) -> String? {
        guard let url = URL(string: address + "/automate-router/health") else { return nil }
        let req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 1)
        let box = DataBox()
        let status = RouterStatusBox()
        let done = DispatchSemaphore(value: 0)
        let task = URLSession.shared.dataTask(with: req) { data, response, _ in
            if let data { box.append(data) }
            status.value = (response as? HTTPURLResponse)?.statusCode
            done.signal()
        }
        task.resume()
        if done.wait(timeout: .now() + 1.5) == .timedOut { task.cancel(); return nil }
        guard status.value == 200 else { return nil }
        return box.string.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The router (python 3, standard library only). LocalRouterTests runs it against stand-in upstreams.
    public static let script = #"""
# Automate local-model router (LocalRouter.swift). Claude models and web searches -> Anthropic, as sent;
# everything else -> Ollama, without the Authorization header.
import http.server, http.client, json, os, socketserver, sys, threading, time, urllib.parse

PORT = int(sys.argv[1])
OLLAMA = urllib.parse.urlsplit(os.environ.get("AUTOMATE_OLLAMA_URL") or "http://localhost:11434")
ANTHROPIC = urllib.parse.urlsplit(os.environ.get("AUTOMATE_ANTHROPIC_URL") or "https://api.anthropic.com")
HEALTH = (os.environ.get("AUTOMATE_ROUTER_HEALTH") or "automate-router").encode()
CHECKER = os.environ.get("AUTOMATE_CHECKER_MODEL") or "claude-sonnet-5-5"
HOP = {"host", "content-length", "connection", "keep-alive", "transfer-encoding", "accept-encoding",
       "proxy-connection", "upgrade", "te", "trailer"}

def route(body):
    """('anthropic' | 'ollama', body to send)."""
    try:
        d = json.loads(body)
    except Exception:
        return "ollama", body
    if not isinstance(d, dict):
        return "ollama", body
    model = d.get("model")
    if isinstance(model, str) and model.startswith("claude-"):
        return "anthropic", body
    tools = d.get("tools") or []
    if is_safety_check(d) or any(isinstance(t, dict) and str(t.get("type", "")).startswith("web_search") for t in tools):
        d["model"] = CHECKER
        d.pop("thinking", None)
        return "anthropic", json.dumps(d).encode()
    # Anthropic needs the "x-anthropic-billing-header" line on subscription requests, so Claude Code keeps sending
    # it; Ollama doesn't, and its per-request hash would break Ollama's prompt cache.
    system = d.get("system")
    if isinstance(system, list) and any(is_billing_line(b) for b in system):
        d["system"] = [b for b in system if not is_billing_line(b)]
        return "ollama", json.dumps(d).encode()
    return "ollama", body

def is_billing_line(block):
    return isinstance(block, dict) and str(block.get("text", "")).startswith("x-anthropic-billing-header:")

def is_safety_check(d):
    """Auto mode's check: Claude Code sends it on the session's model alias, which points at the local model here.
    Its prompt (~35k tokens) doesn't fit a local model's context anyway."""
    system = d.get("system")
    if isinstance(system, list):
        blocks = [b for b in system if isinstance(b, dict) and not is_billing_line(b)]
        first = blocks[0].get("text", "") if blocks else ""
    else:
        first = system
    return isinstance(first, str) and first.lstrip().startswith("You are a security monitor for autonomous AI")

class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"  # one request per connection; a response ends when the connection closes

    def log_message(self, *a):
        pass

    def forward(self):
        if self.path == "/automate-router/health":
            self.send_response(200); self.send_header("content-type", "text/plain"); self.end_headers()
            self.wfile.write(HEALTH); return
        n = int(self.headers.get("content-length") or 0)
        body = self.rfile.read(n) if n else b""
        if body:
            where, body = route(body)
        else:
            where = "ollama" if self.path.startswith("/api/") else "anthropic"
        up = ANTHROPIC if where == "anthropic" else OLLAMA
        headers = {k: v for k, v in self.headers.items() if k.lower() not in HOP}
        if up is OLLAMA:
            headers = {k: v for k, v in headers.items() if k.lower() not in ("authorization", "x-api-key")}
            headers["x-api-key"] = "ollama"
        headers["host"] = up.netloc
        if body:
            headers["content-length"] = str(len(body))
        Conn = http.client.HTTPSConnection if up.scheme == "https" else http.client.HTTPConnection
        try:
            conn = Conn(up.netloc, timeout=900)
            conn.request(self.command, up.path.rstrip("/") + self.path, body=body or None, headers=headers)
            resp = conn.getresponse()
        except Exception as e:
            name = "Anthropic" if up is ANTHROPIC else "Ollama"
            msg = json.dumps({"type": "error", "error": {"type": "api_error",
                              "message": "Automate router: %s unreachable (%s)" % (name, e)}}).encode()
            self.send_response(502); self.send_header("content-type", "application/json"); self.end_headers()
            self.wfile.write(msg); return
        self.send_response(resp.status, resp.reason)
        for k, v in resp.getheaders():
            if k.lower() not in HOP:
                self.send_header(k, v)
        self.end_headers()
        try:
            while True:
                chunk = resp.read1(65536)
                if not chunk:
                    break
                self.wfile.write(chunk); self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            pass
        finally:
            conn.close()

    do_GET = do_POST = do_HEAD = do_PUT = do_DELETE = forward

class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True

def watch_parent(ppid):
    while True:
        if os.getppid() != ppid:
            os._exit(0)
        time.sleep(2)

if __name__ == "__main__":
    server = Server(("127.0.0.1", PORT), Handler)
    threading.Thread(target=watch_parent, args=(os.getppid(),), daemon=True).start()
    server.serve_forever()
"""#
}

private final class RouterStatusBox: @unchecked Sendable {
    private var v: Int?
    private let lock = NSLock()
    var value: Int? {
        get { lock.lock(); defer { lock.unlock() }; return v }
        set { lock.lock(); v = newValue; lock.unlock() }
    }
}
