import Foundation
import AutomateCore

/// Settings → Connections: claude.ai connectors and MCP servers (Claude Code's own user config, through `claude mcp`)
/// and web APIs (Automate's own; keys in secrets.json). Threads and loops get the APIs as environment variables plus
/// a note on how to call them; servers marked "Allow without asking" are on every thread's allowed-tools list.
@MainActor
@Observable
final class ConnectionsModel {
    /// The last `claude mcp list`, with health.
    var entries: [MCPEntry] = []
    /// Servers in Claude Code's user config (the ones Remove can take out).
    var userServers: Set<String> = []
    var loading = false
    var lastChecked: Date?
    /// Result of the last add / remove / sign-in, shown under the list.
    var message: String?
    var messageIsError = false
    /// Server names with a remove or sign-in under way.
    var busy: Set<String> = []

    private(set) var apis: [APIConnection] = []
    /// MCP server names (as `claude mcp list` prints them) whose tools threads may use without asking.
    private(set) var autoAllow: Set<String> = []
    /// The school's Canvas ("https://canvas.example.edu"); its token is in CanvasConnection.tokenFile.
    private(set) var canvasSiteSaved: String?
    /// Threads and loops get Canvas as a read-only API.
    private(set) var canvasForThreads = false

    private struct Saved: Codable {
        var apis: [APIConnection] = []
        var autoAllow: [String] = []
        var canvasSite: String?
        var canvasForThreads = false
        init() {}
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            apis = (try? c.decodeIfPresent([APIConnection].self, forKey: .apis)) ?? []
            autoAllow = (try? c.decodeIfPresent([String].self, forKey: .autoAllow)) ?? []
            canvasSite = try? c.decodeIfPresent(String.self, forKey: .canvasSite)
            canvasForThreads = (try? c.decodeIfPresent(Bool.self, forKey: .canvasForThreads)) ?? false
        }
    }

    @ObservationIgnored private var loaded = false
    private var file: URL { AppModel.shared.store.root.appendingPathComponent("connections.json") }

    func ensureLoaded() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        apis = s.apis
        autoAllow = Set(s.autoAllow)
        canvasSiteSaved = s.canvasSite
        canvasForThreads = s.canvasForThreads
    }

    private func save() {
        var s = Saved()
        s.apis = apis
        s.autoAllow = autoAllow.sorted()
        s.canvasSite = canvasSiteSaved
        s.canvasForThreads = canvasForThreads
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(s) { try? data.write(to: file, options: .atomic) }
    }

    // MARK: MCP servers and connectors

    func refresh() {
        guard !loading, let location = AppModel.shared.claude else {
            if AppModel.shared.claude == nil { show("The claude command wasn't found. Check Settings → General.", error: true) }
            return
        }
        loading = true
        Task.detached {
            let result = ClaudeCLI.run(location, ["mcp", "list"], timeout: 90)
            let users = ClaudeCLI.userServerNames()
            await MainActor.run {
                self.loading = false
                self.lastChecked = Date()
                self.userServers = users
                let parsed = MCPEntry.parseList(result.output)
                if parsed.isEmpty && result.status != 0 {
                    self.show("claude mcp list failed: " + Self.tail(result.output), error: true)
                } else {
                    self.entries = parsed.sorted { (Self.order($0.kind), $0.name.lowercased()) < (Self.order($1.kind), $1.name.lowercased()) }
                }
            }
        }
    }

    private static func order(_ k: MCPEntry.Kind) -> Int {
        switch k { case .connector: return 0; case .server: return 1; case .plugin: return 2 }
    }

    /// Adds servers to Claude Code's user config. Returns an error to show, or nil once all were added.
    func add(_ servers: [(name: String, json: String)]) async -> String? {
        guard let location = AppModel.shared.claude else { return "The claude command wasn't found. Check Settings → General." }
        var added: [String] = []
        for s in servers {
            let r = await Task.detached { ClaudeCLI.run(location, ["mcp", "add-json", "-s", "user", s.name, s.json]) }.value
            if r.status != 0 {
                if !added.isEmpty { refresh() }
                return (added.isEmpty ? "" : "Added \(added.joined(separator: ", ")). ")
                    + "Couldn't add \(s.name): " + Self.tail(r.output)
            }
            added.append(s.name)
        }
        show("Added \(added.joined(separator: ", ")). New threads and loops can use \(added.count == 1 ? "it" : "them") now.")
        refresh()
        return nil
    }

    func remove(_ entry: MCPEntry) {
        guard let location = AppModel.shared.claude else { return }
        busy.insert(entry.name)
        Task.detached {
            let r = ClaudeCLI.run(location, ["mcp", "remove", "-s", "user", entry.name])
            await MainActor.run {
                self.busy.remove(entry.name)
                if r.status == 0 {
                    self.entries.removeAll { $0.name == entry.name }
                    self.autoAllow.remove(entry.name)
                    self.save()
                    self.show("Removed \(entry.name).")
                } else {
                    self.show("Couldn't remove \(entry.name): " + Self.tail(r.output), error: true)
                }
                self.refresh()
            }
        }
    }

    /// `claude mcp login`: opens the browser to sign in (OAuth servers and claude.ai connectors).
    func signIn(_ entry: MCPEntry) {
        guard let location = AppModel.shared.claude else { return }
        busy.insert(entry.name)
        show("Finish signing in to \(entry.displayName) in your browser…")
        Task.detached {
            let r = ClaudeCLI.run(location, ["mcp", "login", entry.name], timeout: 300)
            await MainActor.run {
                self.busy.remove(entry.name)
                if r.status == 0 {
                    self.show("Signed in to \(entry.displayName).")
                } else {
                    self.show("Sign-in to \(entry.displayName) didn't finish: " + Self.tail(r.output)
                              + (entry.kind == .connector ? " You can also connect it at claude.ai → Settings → Connectors." : ""),
                              error: true)
                }
                self.refresh()
            }
        }
    }

    var autoAllowList: [String] { ensureLoaded(); return autoAllow.sorted() }
    var enabledAPINames: [String] {
        ensureLoaded()
        return apis.filter { $0.enabled }.map(\.name) + (canvasForThreads && canvasSite != nil ? ["Canvas (read-only)"] : [])
    }

    func isAutoAllowed(_ name: String) -> Bool { ensureLoaded(); return autoAllow.contains(name) }

    func setAutoAllowed(_ name: String, _ on: Bool) {
        ensureLoaded()
        if on { autoAllow.insert(name) } else { autoAllow.remove(name) }
        save()
    }

    // MARK: APIs

    func key(for api: APIConnection) -> String { Secrets.get(api.secretKey) }

    /// Insert or update; `key` nil leaves the saved key as it is.
    func saveAPI(_ api: APIConnection, key: String?) {
        ensureLoaded()
        if let i = apis.firstIndex(where: { $0.id == api.id }) { apis[i] = api } else { apis.append(api) }
        if let key { Secrets.set(api.secretKey, key.trimmingCharacters(in: .whitespacesAndNewlines)) }
        save()
    }

    func deleteAPI(_ api: APIConnection) {
        ensureLoaded()
        apis.removeAll { $0.id == api.id }
        Secrets.set(api.secretKey, "")
        save()
    }

    func setEnabled(_ api: APIConnection, _ on: Bool) {
        var a = api
        a.enabled = on
        saveAPI(a, key: nil)
    }

    /// GET the base URL with the key; a short result line.
    func test(_ api: APIConnection, key: String) async -> String {
        guard let req = APIConnections.testRequest(api, key: key) else { return "Bad URL." }
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let meaning: String
            switch code {
            case 200..<300: meaning = "reachable, key accepted"
            case 401, 403: meaning = "reachable, but the key was refused (or this path needs another one)"
            case 404, 405: meaning = "reachable (the base URL itself has no page; that's often fine)"
            default: meaning = "reachable"
            }
            return "HTTP \(code): \(meaning)."
        } catch {
            return "Couldn't reach it: \(error.localizedDescription)"
        }
    }

    // MARK: Canvas

    /// The site in use: the one saved here, else the one a canvas.sh helper calls.
    var canvasSite: String? {
        ensureLoaded()
        if let s = canvasSiteSaved { return s }
        return canvasSiteFromHelper
    }

    var canvasSiteFromHelper: String? {
        guard let helper = AppModel.shared.canvasHelper,
              let text = try? String(contentsOfFile: helper, encoding: .utf8) else { return nil }
        return CanvasConnection.siteFromHelper(text)
    }

    /// Saves the site (empty clears it) and, when given, the token. Returns an error to show, or nil.
    func saveCanvas(site: String, token: String?) -> String? {
        ensureLoaded()
        let trimmed = site.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            canvasSiteSaved = nil
        } else {
            guard let s = CanvasConnection.normalizedSite(trimmed) else {
                return "Enter your school's Canvas address, e.g. https://canvas.yourschool.edu"
            }
            canvasSiteSaved = s
        }
        save()
        if let token {
            do { try CanvasConnection.saveToken(token) } catch { return "Couldn't save the token: \(error.localizedDescription)" }
        }
        return nil
    }

    func setCanvasForThreads(_ on: Bool) {
        ensureLoaded()
        canvasForThreads = on
        save()
    }

    /// GET /api/v1/users/self with the token; a short result line.
    func testCanvas(site: String, token: String) async -> String {
        guard let s = CanvasConnection.normalizedSite(site) else { return "Enter your school's Canvas address first." }
        let r = await Task.detached { CanvasConnection.get(site: s, path: "/api/v1/users/self", token: token) }.value
        return CanvasConnection.testSummary(status: r.0, body: r.1)
    }

    // MARK: Requests

    /// Give a thread or loop run the APIs (environment + note) and, for threads, the auto-allowed servers' tools.
    func apply(to request: inout ClaudeRequest, allowServerTools: Bool) {
        ensureLoaded()
        var all = apis
        var keys = Dictionary(uniqueKeysWithValues: apis.map { ($0.id, Secrets.get($0.secretKey)) })
        if canvasForThreads, let site = canvasSite {
            all.append(CanvasConnection.api(site: site))
            keys[CanvasConnection.apiId] = CanvasConnection.readToken()
        }
        request.extraEnvironment.merge(APIConnections.environment(all, keys: keys)) { _, new in new }
        if let note = APIConnections.systemPrompt(all, keys: keys) {
            request.appendSystemPrompt = [request.appendSystemPrompt, note].compactMap { $0 }.filter { !$0.isEmpty }
                .joined(separator: "\n\n")
        }
        if allowServerTools {
            for name in autoAllow.sorted() {
                let prefix = MCPEntry.toolPrefix(for: name)
                if !request.allowedTools.contains(prefix) { request.allowedTools.append(prefix) }
            }
        }
    }

    // MARK: Helpers

    private func show(_ text: String, error: Bool = false) {
        message = text
        messageIsError = error
    }

    static func tail(_ output: String) -> String {
        let lines = output.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let text = lines.suffix(3).joined(separator: " ")
        return text.isEmpty ? "no output." : String(text.prefix(400))
    }
}
