import Foundation

/// Running Claude Code on a model on this Mac (`ClaudeModels.local`, id "local:<ollama model>") instead of Anthropic.
/// Claude Code talks to Ollama's Anthropic-compatible API (`/v1/messages`) through env vars set for that one process;
/// no other run sees them. The model runs on the Mac, so nothing is billed.
///
/// Measured 2026-11-26 (M3, 16 GB, Ollama 0.40.18, CLI 2.1.325, Qwen3.5 9B Q4_K_M): ~150 tokens/s reading the prompt,
/// ~13 tokens/s writing. Qwen3.5 is a hybrid (recurrent) model, so Ollama only reuses its cache when a request
/// extends the previous one: later turns of the same conversation take seconds, but every new thread or loop run
/// reads the whole prompt again (~5k tokens with `unusableTools` off ≈ 30 s, plus Automate's system prompt).
public enum LocalModel {
    /// Where Ollama answers. `AUTOMATE_OLLAMA_URL` overrides it (e.g. Ollama on another port).
    public static var baseURL: String {
        let env = ProcessInfo.processInfo.environment["AUTOMATE_OLLAMA_URL"] ?? ""
        return env.isEmpty ? "http://localhost:11434" : env
    }

    /// The context the Ollama model is built with (`PARAMETER num_ctx` in its Modelfile, README → Local models).
    /// Claude Code is told the same, so it compacts before Ollama refuses an over-long prompt.
    public static let contextTokens = 32768

    /// Built-in tools left out for local models: big descriptions (~22k characters, plus the skills and agent
    /// lists they bring) a 9B model can't use well, and re-reading them would cost every new run ~40 s.
    public static let unusableTools = ["Agent", "Workflow", "ScheduleWakeup", "ReportFindings", "ListAgents", "Skill"]

    /// The Claude model that does Auto mode's safety check in a local run (through `LocalRouter`), and Claude Code's
    /// web searches. A full id: the aliases ("sonnet") point at the local model in these runs.
    public static let checkerModel = "claude-sonnet-5-5"

    /// The env vars a local run adds. `name` is the Ollama model name (no "local:"). With `router` (`LocalRouter`'s
    /// address) Claude Code keeps your claude.ai login, so Claude in Chrome, the claude.ai connectors and tool search
    /// stay on, and Auto mode's check runs on `checkerModel`. Without it Claude Code talks to Ollama directly and
    /// all of those are off.
    public static func environment(model name: String, router: String?,
                                   baseURL: String = LocalModel.baseURL) -> [String: String] {
        var env = [
            "CLAUDE_CODE_AUTO_COMPACT_WINDOW": String(contextTokens),
            // Anything Claude Code would send to a Claude model by alias (side requests, subagents) stays on this one.
            "ANTHROPIC_DEFAULT_OPUS_MODEL": name,
            "ANTHROPIC_DEFAULT_SONNET_MODEL": name,
            "ANTHROPIC_DEFAULT_HAIKU_MODEL": name,
            "ANTHROPIC_DEFAULT_FABLE_MODEL": name,
            "ANTHROPIC_SMALL_FAST_MODEL": name,
            "CLAUDE_CODE_SUBAGENT_MODEL": name,
        ]
        if let router {
            env["ANTHROPIC_BASE_URL"] = router
            env["CLAUDE_CODE_AUTO_MODE_MODEL"] = checkerModel
        } else {
            env["ANTHROPIC_BASE_URL"] = baseURL
            env["ANTHROPIC_AUTH_TOKEN"] = "ollama"
            // The first system line otherwise carries a per-request hash, which breaks Ollama's prompt cache. (The
            // router drops that line itself: Anthropic needs it on the safety check.)
            env["CLAUDE_CODE_ATTRIBUTION_HEADER"] = "0"
            env["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1"
        }
        return env
    }

    public enum Problem: LocalizedError, Equatable {
        case notRunning(String)
        case missingModel(String)

        public var errorDescription: String? {
            switch self {
            case .notRunning(let url):
                return "Ollama isn't running (nothing answers at \(url)). Open the Ollama app, then send again."
            case .missingModel(let name):
                return "Ollama doesn't have the model \"\(name)\". Create it (README → Local models), then send again."
            }
        }
    }

    /// Is Ollama up and does it have `name`? Without this, Claude Code retries a dead server for ~3 minutes before
    /// it gives up. Connection refused comes back at once; a hung server costs at most `timeout`.
    public static func check(model name: String, baseURL: String = LocalModel.baseURL,
                             timeout: TimeInterval = 2) -> Problem? {
        guard let url = URL(string: baseURL + "/api/tags") else { return .notRunning(baseURL) }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        req.httpMethod = "GET"
        let box = DataBox()
        let status = StatusBox()
        let done = DispatchSemaphore(value: 0)
        let task = URLSession.shared.dataTask(with: req) { data, response, _ in
            if let data { box.append(data) }
            status.set((response as? HTTPURLResponse)?.statusCode)
            done.signal()
        }
        task.resume()
        if done.wait(timeout: .now() + timeout + 0.5) == .timedOut { task.cancel(); return .notRunning(baseURL) }
        guard status.get() == 200 else { return .notRunning(baseURL) }
        return hasModel(name, tagsJSON: box.string) ? nil : .missingModel(name)
    }

    /// Whether Ollama's `/api/tags` answer lists `name` ("x" matches "x:latest").
    public static func hasModel(_ name: String, tagsJSON: String) -> Bool {
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(tagsJSON.utf8))) as? [String: Any],
              let models = obj["models"] as? [[String: Any]] else { return false }
        let wanted = name.contains(":") ? name : name + ":latest"
        return models.contains { m in
            let n = (m["name"] as? String) ?? (m["model"] as? String) ?? ""
            return n == name || n == wanted
        }
    }
}

private final class StatusBox: @unchecked Sendable {
    private var value: Int?
    private let lock = NSLock()
    func set(_ v: Int?) { lock.lock(); value = v; lock.unlock() }
    func get() -> Int? { lock.lock(); defer { lock.unlock() }; return value }
}
