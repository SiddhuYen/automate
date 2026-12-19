import Foundation

// Connections: claude.ai connectors, MCP servers and plain web APIs that threads and loops can use.
//
// MCP servers and connectors live in Claude Code's own config (`claude mcp …`, user scope), so they work the same in
// Automate, in Terminal and in every loop. Automate is a front end for that: list (with health), add, remove, sign in.
// APIs are Automate's own: a base URL + key handed to each claude process as environment variables, with a short
// note in the system prompt saying how to call them (curl from Bash).

/// One line of `claude mcp list`: "<name>: <command or url> - <status>".
public struct MCPEntry: Equatable, Sendable, Identifiable, Hashable {
    public enum Status: String, Sendable { case connected, needsAuth, failed, pending, unknown }
    public enum Kind: String, Sendable { case connector, plugin, server }

    public var name: String
    public var target: String
    public var status: Status
    /// The status text as the CLI printed it ("✔ Connected", "! Needs authentication").
    public var statusText: String
    public var id: String { name }

    public init(name: String, target: String, status: Status, statusText: String) {
        self.name = name
        self.target = target
        self.status = status
        self.statusText = statusText
    }

    /// claude.ai connectors are managed on claude.ai; plugin servers come with a plugin; the rest are servers you added.
    public var kind: Kind {
        if name.hasPrefix("claude.ai ") { return .connector }
        if name.hasPrefix("plugin:") { return .plugin }
        return .server
    }

    /// Name without the "claude.ai " / "plugin:x:" prefix, for display.
    public var displayName: String {
        switch kind {
        case .connector: return String(name.dropFirst("claude.ai ".count))
        case .plugin: return name.split(separator: ":").last.map(String.init) ?? name
        case .server: return name
        }
    }

    /// The prefix of this server's tool names ("claude.ai Gmail" → "mcp__claude_ai_Gmail"). As an allowed-tools
    /// entry it allows every tool of the server.
    public var toolPrefix: String { MCPEntry.toolPrefix(for: name) }

    public static func toolPrefix(for name: String) -> String {
        "mcp__" + String(name.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") ? $0 : "_" })
    }

    /// Parse the whole output of `claude mcp list`. Lines that don't look like a server are skipped.
    public static func parseList(_ output: String) -> [MCPEntry] {
        output.components(separatedBy: "\n").compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let colon = line.range(of: ": ") else { return nil }
            // The status starts with a marker (✔ ✘ ! ⏸ …); error text after it may hold " - " too.
            let markers: Set<Character> = ["✔", "✓", "✘", "✗", "!", "⏸", "⚠", "?", "…"]
            var dash: Range<String.Index>?
            var from = colon.upperBound
            while let r = line.range(of: " - ", range: from..<line.endIndex) {
                if let c = line[r.upperBound...].first, markers.contains(c) { dash = r; break }
                from = r.upperBound
            }
            guard let dash = dash ?? line.range(of: " - ", options: .backwards),
                  colon.upperBound <= dash.lowerBound else { return nil }
            let name = String(line[..<colon.lowerBound])
            let target = String(line[colon.upperBound..<dash.lowerBound])
            let statusText = String(line[dash.upperBound...]).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !statusText.isEmpty else { return nil }
            let s = statusText.lowercased()
            let status: Status
            if s.contains("needs auth") { status = .needsAuth }
            else if s.contains("pending") { status = .pending }
            else if s.contains("connected") && !s.contains("not connected") && !s.contains("disconnected") { status = .connected }
            else if s.contains("fail") || s.contains("error") || s.contains("✗") || s.contains("✘") { status = .failed }
            else { status = .unknown }
            return MCPEntry(name: name, target: target, status: status, statusText: statusText)
        }
    }
}

/// An MCP server as typed into the Add form, turned into the JSON `claude mcp add-json` takes.
public struct MCPServerDraft: Equatable, Sendable {
    public enum Transport: String, CaseIterable, Sendable { case stdio, http, sse }

    public var name = ""
    public var transport: Transport = .stdio
    public var command = ""
    /// Arguments as one line, split like a shell would ("a 'b c'" → ["a", "b c"]).
    public var arguments = ""
    /// KEY=value, one per line.
    public var environment = ""
    public var url = ""
    /// "Name: value", one per line.
    public var headers = ""

    public init() {}

    /// What's wrong with it, or nil when it can be added.
    public var problem: String? {
        if let p = MCPServerDraft.nameProblem(name) { return p }
        switch transport {
        case .stdio:
            if command.trimmingCharacters(in: .whitespaces).isEmpty { return "Enter the command that starts the server." }
        case .http, .sse:
            let u = url.trimmingCharacters(in: .whitespaces)
            guard let parsed = URL(string: u), let scheme = parsed.scheme?.lowercased(),
                  scheme == "http" || scheme == "https", parsed.host != nil else { return "Enter the server's http(s) URL." }
        }
        if transport == .stdio, MCPServerDraft.pairs(environment, separator: "=") == nil {
            return "Environment lines must look like KEY=value."
        }
        if transport != .stdio, MCPServerDraft.pairs(headers, separator: ":") == nil {
            return "Header lines must look like Name: value."
        }
        return nil
    }

    public static func nameProblem(_ name: String) -> String? {
        let n = name.trimmingCharacters(in: .whitespaces)
        if n.isEmpty { return "Give the server a name." }
        if n.hasPrefix("claude.ai") || n.hasPrefix("plugin:") { return "That name is reserved for connectors and plugins." }
        if n.contains(where: { !($0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-")) }) {
            return "Use only letters, numbers, - and _ in the name."
        }
        return nil
    }

    /// The server JSON for `claude mcp add-json`.
    public func json() -> String {
        var obj: [String: Any] = [:]
        switch transport {
        case .stdio:
            var parts = MCPServerDraft.shellSplit(command)
            parts += MCPServerDraft.shellSplit(arguments)
            obj["type"] = "stdio"
            obj["command"] = parts.first ?? ""
            obj["args"] = Array(parts.dropFirst())
            let env = MCPServerDraft.pairs(environment, separator: "=") ?? [:]
            if !env.isEmpty { obj["env"] = env }
        case .http, .sse:
            obj["type"] = transport.rawValue
            obj["url"] = url.trimmingCharacters(in: .whitespaces)
            let h = MCPServerDraft.pairs(headers, separator: ":") ?? [:]
            if !h.isEmpty { obj["headers"] = h }
        }
        let data = (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// "K=v" / "Name: v" lines → dictionary; nil if a non-empty line has no separator or an empty key.
    static func pairs(_ text: String, separator: Character) -> [String: String]? {
        var out: [String: String] = [:]
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let i = line.firstIndex(of: separator) else { return nil }
            let key = line[..<i].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: i)...].trimmingCharacters(in: .whitespaces)
            if key.isEmpty { return nil }
            out[key] = value
        }
        return out
    }

    /// Split a command line on spaces, keeping 'single' and "double" quoted parts and backslash escapes together.
    public static func shellSplit(_ text: String) -> [String] {
        var out: [String] = []
        var current = ""
        var inWord = false
        var quote: Character?
        var escape = false
        for ch in text {
            if escape { current.append(ch); escape = false; inWord = true; continue }
            if let q = quote {
                if ch == q { quote = nil } else if ch == "\\" && q == "\"" { escape = true } else { current.append(ch) }
                continue
            }
            switch ch {
            case "\\": escape = true; inWord = true
            case "'", "\"": quote = ch; inWord = true
            case " ", "\t", "\n":
                if inWord { out.append(current); current = ""; inWord = false }
            default: current.append(ch); inWord = true
            }
        }
        if inWord { out.append(current) }
        return out
    }
}

/// Server configs pasted from a README or another app's config file.
public enum MCPPaste {
    /// Accepts `{"mcpServers": {name: server}}` (Claude Desktop / .mcp.json), `{"servers": {…}}` (VS Code),
    /// `{name: server, …}`, or one bare server object (then `fallbackName` names it). Returns (name, server JSON).
    public static func parse(_ text: String, fallbackName: String = "") -> Result<[(name: String, json: String)], PasteError> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .failure(.notJSON)
        }
        var map: [String: Any]
        if let m = obj["mcpServers"] as? [String: Any] { map = m }
        else if let m = obj["servers"] as? [String: Any] { map = m }
        else if isServer(obj) {
            let name = fallbackName.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return .failure(.needsName) }
            map = [name: obj]
        } else { map = obj }
        var out: [(String, String)] = []
        for name in map.keys.sorted() {
            guard let server = map[name] as? [String: Any], isServer(server) else { return .failure(.notAServer(name)) }
            if let p = MCPServerDraft.nameProblem(name) { return .failure(.badName(name, p)) }
            guard let d = try? JSONSerialization.data(withJSONObject: server, options: [.sortedKeys]) else { continue }
            out.append((name, String(decoding: d, as: UTF8.self)))
        }
        return out.isEmpty ? .failure(.empty) : .success(out)
    }

    static func isServer(_ obj: [String: Any]) -> Bool { obj["command"] is String || obj["url"] is String }

    public enum PasteError: Error, Equatable, CustomStringConvertible {
        case notJSON, needsName, empty, notAServer(String), badName(String, String)
        public var description: String {
            switch self {
            case .notJSON: return "That isn't a JSON object."
            case .needsName: return "That's one server: give it a name above."
            case .empty: return "No servers found in it."
            case .notAServer(let n): return "\"\(n)\" has no command or url."
            case .badName(let n, let p): return "\"\(n)\": \(p)"
            }
        }
    }
}

/// A web API threads and loops may call: where it is and how its key is sent. The key itself is kept in Automate's
/// owner-only secrets file (`secretKey`), never here.
public struct APIConnection: Codable, Equatable, Identifiable, Sendable, Hashable {
    public enum Auth: String, Codable, CaseIterable, Sendable {
        case bearer, header, query, none
        public var label: String {
            switch self {
            case .bearer: return "Authorization: Bearer <key>"
            case .header: return "Custom header"
            case .query: return "Query parameter"
            case .none: return "No key"
            }
        }
    }

    public var id = UUID()
    public var name = ""
    public var baseURL = ""
    public var auth: Auth = .bearer
    /// Header name (custom header) or parameter name (query), e.g. "X-API-Key" or "api_key".
    public var authName = ""
    /// What it's for and how to use it: endpoints, docs link. Goes to Claude as-is.
    public var notes = ""
    public var enabled = true

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = APIConnection()
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? d.id
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? d.name
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? d.baseURL
        auth = (try? c.decodeIfPresent(Auth.self, forKey: .auth)) ?? d.auth
        authName = try c.decodeIfPresent(String.self, forKey: .authName) ?? d.authName
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? d.notes
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
    }

    /// Key in the secrets file.
    public var secretKey: String { "api." + id.uuidString }

    /// "Open Weather" → "OPEN_WEATHER"; used in the environment variable names.
    public var slug: String {
        var s = ""
        var lastUnderscore = true
        for ch in name.uppercased() {
            if ch.isASCII && (ch.isLetter || ch.isNumber) { s.append(ch); lastUnderscore = false }
            else if !lastUnderscore { s.append("_"); lastUnderscore = true }
        }
        while s.hasSuffix("_") { s.removeLast() }
        if s.isEmpty { s = "API" }
        if let f = s.first, f.isNumber { s = "API_" + s }
        return s
    }

    public var urlVariable: String { "AUTOMATE_API_\(slug)_URL" }
    public var keyVariable: String { "AUTOMATE_API_\(slug)_KEY" }

    public var problem: String? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return "Give it a name." }
        let u = baseURL.trimmingCharacters(in: .whitespaces)
        guard let parsed = URL(string: u), let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https", parsed.host != nil else { return "Enter the base URL (https://…)." }
        if auth == .header || auth == .query, authName.trimmingCharacters(in: .whitespaces).isEmpty {
            return auth == .header ? "Enter the header name (e.g. X-API-Key)." : "Enter the parameter name (e.g. api_key)."
        }
        return nil
    }

    /// How Claude should send the key, in curl terms.
    public var usage: String {
        let n = authName.trimmingCharacters(in: .whitespaces)
        switch auth {
        case .bearer: return "curl -H \"Authorization: Bearer $\(keyVariable)\" \"$\(urlVariable)/<path>\""
        case .header: return "curl -H \"\(n): $\(keyVariable)\" \"$\(urlVariable)/<path>\""
        case .query: return "curl \"$\(urlVariable)/<path>?\(n)=$\(keyVariable)\""
        case .none: return "curl \"$\(urlVariable)/<path>\""
        }
    }
}

public enum APIConnections {
    /// Environment variables for the enabled APIs (`keys`: API id → key). Names that collide keep the first.
    public static func environment(_ apis: [APIConnection], keys: [UUID: String]) -> [String: String] {
        var env: [String: String] = [:]
        for a in apis where a.enabled && a.problem == nil {
            if env[a.urlVariable] != nil { continue }
            var base = a.baseURL.trimmingCharacters(in: .whitespaces)
            while base.hasSuffix("/") { base.removeLast() }
            env[a.urlVariable] = base
            if a.auth != .none, let k = keys[a.id], !k.isEmpty { env[a.keyVariable] = k }
        }
        return env
    }

    /// The system-prompt note listing the enabled APIs (never the keys), or nil if there are none.
    public static func systemPrompt(_ apis: [APIConnection], keys: [UUID: String]) -> String? {
        var seen = Set<String>()
        let usable = apis.filter { $0.enabled && $0.problem == nil && seen.insert($0.urlVariable).inserted }
        guard !usable.isEmpty else { return nil }
        var lines = ["APIs the user connected in Automate. Call them from Bash with curl; the base URL and key are in "
            + "environment variables. Never print, echo, log or save a key, and don't put it in files, commits or "
            + "messages; refer to the variable instead."]
        for a in usable {
            var line = "- \(a.name): \(a.usage)"
            if a.auth != .none && (keys[a.id] ?? "").isEmpty { line += " (no key saved yet, so calls may be refused)" }
            let notes = a.notes.trimmingCharacters(in: .whitespacesAndNewlines)
            if !notes.isEmpty { line += "\n  Notes: " + notes.replacingOccurrences(of: "\n", with: "\n  ") }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    /// A GET to the base URL with the key attached, for the Test button.
    public static func testRequest(_ a: APIConnection, key: String) -> URLRequest? {
        var base = a.baseURL.trimmingCharacters(in: .whitespaces)
        if a.auth == .query, !key.isEmpty, var c = URLComponents(string: base) {
            c.queryItems = (c.queryItems ?? []) + [URLQueryItem(name: a.authName.trimmingCharacters(in: .whitespaces), value: key)]
            base = c.string ?? base
        }
        guard let url = URL(string: base) else { return nil }
        var r = URLRequest(url: url, timeoutInterval: 15)
        r.setValue("Automate", forHTTPHeaderField: "User-Agent")
        switch a.auth {
        case .bearer where !key.isEmpty: r.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        case .header where !key.isEmpty: r.setValue(key, forHTTPHeaderField: a.authName.trimmingCharacters(in: .whitespaces))
        default: break
        }
        return r
    }
}

/// Runs a `claude` subcommand (`mcp list`, `mcp add-json`, …) and returns its exit status and combined output.
public enum ClaudeCLI {
    public static func run(_ location: ClaudeLocation, _ args: [String], cwd: URL? = nil,
                           timeout: TimeInterval = 60) -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: location.executable)
        p.arguments = args
        p.currentDirectoryURL = cwd ?? FileManager.default.homeDirectoryForCurrentUser
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = location.path
        env.removeValue(forKey: "ANTHROPIC_API_KEY")
        env.removeValue(forKey: "CLAUDECODE")
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return (-1, error.localizedDescription) }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if p.isRunning { p.terminate() } }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    /// Names of the MCP servers in Claude Code's user config (~/.claude.json `mcpServers`): the ones Automate may remove.
    public static func userServerNames(configFile: URL = FileManager.default.homeDirectoryForCurrentUser
                                        .appendingPathComponent(".claude.json")) -> Set<String> {
        guard let data = try? Data(contentsOf: configFile),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = obj["mcpServers"] as? [String: Any] else { return [] }
        return Set(servers.keys)
    }
}
