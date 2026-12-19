import Foundation

/// Running a thread or loop on Google's Antigravity CLI (`agy`, Gemini models) instead of Claude Code.
/// Model ids are "agy:<agy model>" (`ClaudeModels.agy`). The run gets the same `ClaudeRequest`; this file turns it
/// into agy's command line and turns agy's `--output-format stream-json` events into `ClaudeEvent`s, so the rest of
/// Automate doesn't know the difference.
///
/// Verified with agy 1.5.32 (2026-12-16):
/// - `-p` takes its prompt as a value, so Automate passes `-p ""` and sends the message on stdin with
///   `--input-format stream-json`: one line `{"event":"user","message":{"role":"user","content":"…"}}`.
/// - Output: `{"event":"init","conversation_id",init:{model,cwd}}`, then `step_update`s (step_type user_input /
///   agent_response with `text_delta` / tool with tool_name + tool_info{parameters, output}; state ACTIVE → DONE),
///   then `{"event":"result","result":{conversation_id,status SUCCESS|ERROR,response,error,duration_seconds}}`.
/// - `--conversation <id>` resumes; `--mode plan|accept-edits|auto`; no flag = "request-review" (still runs simple
///   commands in -p). Plan mode only writes a plan into agy's own folder.
/// - `--model <family> --effort <level>`; Carbon has no xhigh/max (the run fails), so efforts are clamped.
/// - No system-prompt flag: Automate's system prompt goes in front of the message.
/// Not mapped: allowed/disallowed tool lists (agy's tool names differ), Claude in Chrome, worktrees, `--tools ""`.
public enum AgyCLI {
    /// Effort levels each agy model family accepts (from `agy models`), lowest first.
    static let efforts: [String: [String]] = [
        "gemini-4-neon": ["low", "medium", "high", "xhigh"],
        "gemini-4-carbon": ["low", "medium", "high"],
        "gemini-4-hydrogen": ["low", "medium", "high", "xhigh"],
    ]

    /// Automate's effort ("low"…"max") as one the model accepts: the same level, else the nearest one below it.
    public static func effort(_ wanted: String?, model: String) -> String? {
        guard let wanted, !wanted.isEmpty else { return nil }
        let order = ["none", "low", "medium", "high", "xhigh", "max"]
        guard let allowed = efforts[model] else { return wanted }
        if allowed.contains(wanted) { return wanted }
        guard let w = order.firstIndex(of: wanted) else { return nil }
        return allowed.last { (order.firstIndex(of: $0) ?? 0) <= w } ?? allowed.first
    }

    /// agy's command line (not including the executable) for `request`. The message goes on stdin (`inputLine`).
    public static func arguments(for request: ClaudeRequest) -> [String] {
        var args = ["--output-format", "stream-json", "--input-format", "stream-json"]
        if let id = request.resumeSessionId, !id.isEmpty { args += ["--conversation", id] }
        if let m = request.model, ClaudeModels.isAgy(m) {
            let name = ClaudeModels.cliName(m)
            args += ["--model", name]
            if let e = effort(request.effort, model: name) { args += ["--effort", e] }
        }
        switch request.permissionMode {
        case .plan: args += ["--mode", "plan"]
        case .acceptEdits: args += ["--mode", "accept-edits"]
        case .auto: args += ["--mode", "auto"]
        case .bypassPermissions: args.append("--dangerously-skip-permissions")
        case .dontAsk, .manual, nil: break
        }
        for dir in request.addDirs { args += ["--add-dir", dir.path] }
        args += ["-p", ""]
        return args
    }

    /// The message agy gets: Automate's system prompt (agy has no flag for one) in front of the prompt.
    public static func message(for request: ClaudeRequest) -> String {
        guard let s = request.appendSystemPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else {
            return request.prompt
        }
        return "<automate-instructions>\nThese come from Automate, the app running you. Follow them as system instructions.\n\n"
            + s + "\n</automate-instructions>\n\n" + request.prompt
    }

    /// One user message as an agy stream-json input line.
    public static func inputLine(_ text: String) -> Data {
        let obj: [String: Any] = ["event": "user", "message": ["role": "user", "content": text]]
        var data = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data()
        data.append(0x0A)
        return data
    }

    /// The process environment: the app's, with `path` as PATH and nothing of Claude Code's.
    public static func environment(base: [String: String], path: String,
                                   extra: [String: String] = [:]) -> [String: String] {
        var env = base
        env["PATH"] = path
        env.removeValue(forKey: "CLAUDECODE")
        env.merge(extra) { _, new in new }
        return env
    }

    /// Where `agy` is: on `path` (the PATH found for claude), else its default install place.
    public static func locate(path: String) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let dirs = path.split(separator: ":").map(String.init) + ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        for d in dirs {
            let p = (d as NSString).appendingPathComponent("agy")
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    public struct NotInstalled: LocalizedError {
        public var errorDescription: String? {
            "The Antigravity CLI (agy) isn't installed. Install it, sign in once by running `agy` in Terminal, then send again."
        }
    }
}

/// Turns agy's stream-json lines into `ClaudeEvent`s. One per run: it remembers the text of the step being written.
public final class AgyEventTranslator: @unchecked Sendable {
    private let streamText: Bool
    private var conversationId: String?
    private var textByStep: [Int: String] = [:]
    private var startedTools: Set<Int> = []

    public init(streamText: Bool) {
        self.streamText = streamText
    }

    public func translate(line: String) -> [ClaudeEvent] {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let obj = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any],
              let event = obj["event"] as? String else { return [] }
        switch event {
        case "init":
            guard let id = obj["conversation_id"] as? String, !id.isEmpty else { return [] }
            conversationId = id
            let info = obj["init"] as? [String: Any] ?? [:]
            let model = (info["model"] as? String).map { ClaudeModels.agyPrefix + $0 }
            return [.sessionStarted(sessionId: id, model: model, cwd: info["cwd"] as? String)]
        case "step_update":
            guard let step = obj["step_update"] as? [String: Any] else { return [] }
            return stepEvents(step)
        case "result":
            guard let r = obj["result"] as? [String: Any] else { return [] }
            let ok = (r["status"] as? String) == "SUCCESS"
            let response = r["response"] as? String ?? ""
            let error = r["error"] as? String ?? ""
            let text = ok ? response : (error.isEmpty ? (response.isEmpty ? "agy failed" : response) : error)
            let seconds = (r["duration_seconds"] as? NSNumber)?.doubleValue
            let sid = (r["conversation_id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? conversationId
            return [.result(text: text.trimmingCharacters(in: .whitespacesAndNewlines), isError: !ok, costUSD: nil,
                            sessionId: sid, durationMs: seconds.map { Int($0 * 1000) })]
        default:
            return []
        }
    }

    private func stepEvents(_ step: [String: Any]) -> [ClaudeEvent] {
        let index = (step["step_index"] as? NSNumber)?.intValue ?? -1
        let state = step["state"] as? String ?? ""
        let finished = state != "ACTIVE"
        switch step["step_type"] as? String {
        case "agent_response":
            var events: [ClaudeEvent] = []
            if let d = step["text_delta"] as? String, !d.isEmpty {
                textByStep[index, default: ""] += d
                if streamText { events.append(.textDelta(d)) }
            }
            if finished, let text = textByStep.removeValue(forKey: index) {
                let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { events.append(.text(t)) }
            }
            return events
        case "tool":
            let info = step["tool_info"] as? [String: Any] ?? [:]
            let name = step["tool_name"] as? String ?? info["name"] as? String ?? "tool"
            let id = "agy-\(conversationId ?? "")-\(index)"
            var events: [ClaudeEvent] = []
            if !startedTools.contains(index) {
                startedTools.insert(index)
                let params = info["parameters"] as? [String: Any] ?? [:]
                events.append(.toolUse(id: id, name: name, summary: Self.summarize(params)))
            }
            if finished {
                let output = info["output"] as? String ?? info["error"] as? String ?? ""
                let failed = state == "ERROR" || state == "FAILED" || state == "CANCELED"
                events.append(.toolResult(toolUseId: id, text: output, isError: failed))
            }
            return events
        default:
            return []
        }
    }

    /// One line for the transcript: agy's parameters are CamelCase ("CommandLine", "Path"), so match loosely.
    static func summarize(_ params: [String: Any]) -> String {
        let preferred = ["commandline", "command", "path", "absolutepath", "targetfile", "url", "query", "pattern",
                         "searchpath", "directorypath", "prompt", "description"]
        var lowered: [String: Any] = [:]
        for (k, v) in params { lowered[k.lowercased()] = v }
        for key in preferred {
            if let v = lowered[key] as? String, !v.isEmpty {
                return ClaudeEventParser.truncate(v.replacingOccurrences(of: "\n", with: " ⏎ "), 240)
            }
        }
        return ClaudeEventParser.summarize(tool: "", input: params)
    }
}
