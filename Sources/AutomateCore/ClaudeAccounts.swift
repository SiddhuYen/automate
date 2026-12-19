import Foundation

/// A second Claude account (say a school one) that Automate moves to when the main one runs out of usage.
///
/// Claude Code keeps one sign-in per config folder (`CLAUDE_CONFIG_DIR`; the Keychain item is named after the
/// folder), so the second account is just another folder. Its conversations (`projects/`), settings, skills and
/// plugins are links into `~/.claude`, so a thread started on one account can carry on (`--resume`) on the other.
/// Only the sign-in and `.claude.json` (account info, MCP servers) are its own.
public enum ClaudeAccounts {
    public enum Which: String, Codable, Sendable, CaseIterable {
        case main, second
        public var other: Which { self == .main ? .second : .main }
    }

    // MARK: - Which folder new claude processes use

    private static let lock = NSLock()
    nonisolated(unsafe) private static var active: String?

    /// The config folder new `claude` processes get (`ClaudeSession.start`); nil = Claude Code's default
    /// (`~/.claude`, the main account). Set by the app when it switches.
    public static var activeConfigDir: String? {
        get { lock.lock(); defer { lock.unlock() }; return active }
        set { lock.lock(); active = newValue; lock.unlock() }
    }

    public static let defaultFolder = "~/.claude-second"

    public static func expand(_ path: String) -> String {
        (path.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
    }

    // MARK: - Setting up the folder

    /// Parts of `~/.claude` both accounts share (linked, only if they exist). Not shared: sessions, shell
    /// snapshots, caches, telemetry, history and other per-process state.
    public static let sharedEntries = ["projects", "settings.json", "CLAUDE.md", "skills", "plugins", "agents",
                                       "commands", "output-styles", "keybindings.json", "file-history"]

    public enum SetupError: Error, LocalizedError, Equatable {
        case sameAsMain
        case failed(String)
        public var errorDescription: String? {
            switch self {
            case .sameAsMain: return "That's the main account's folder. Pick another one (e.g. \(defaultFolder))."
            case let .failed(s): return s
            }
        }
    }

    /// Create (or repair) the second account's folder: link the shared parts of `main` into it and copy the main
    /// account's user MCP servers into its `.claude.json`. Safe to run again: links already there are kept; a real
    /// folder Claude Code made there first has its contents moved into the main one (nothing overwritten), a real
    /// file is renamed `<name>.before-link`. Returns the names linked.
    @discardableResult
    public static func setUp(folder: String, main: URL = defaultMainFolder,
                             mainConfig: URL = defaultMainConfig) throws -> [String] {
        let dir = URL(fileURLWithPath: expand(folder), isDirectory: true)
        let fm = FileManager.default
        if dir.resolvingSymlinksInPath().standardizedFileURL.path == main.resolvingSymlinksInPath().standardizedFileURL.path {
            throw SetupError.sameAsMain
        }
        var linked: [String] = []
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for name in sharedEntries {
                let source = main.appendingPathComponent(name)
                guard fm.fileExists(atPath: source.path) else { continue }
                let dest = dir.appendingPathComponent(name)
                if let target = try? fm.destinationOfSymbolicLink(atPath: dest.path) {
                    if target == source.path { linked.append(name); continue }
                    try fm.removeItem(at: dest)
                } else if fm.fileExists(atPath: dest.path) {
                    var isDir: ObjCBool = false
                    fm.fileExists(atPath: dest.path, isDirectory: &isDir)
                    if isDir.boolValue {
                        try mergeFolder(dest, into: source)
                    } else {
                        let aside = dir.appendingPathComponent(name + ".before-link")
                        if fm.fileExists(atPath: aside.path) { try fm.removeItem(at: aside) }
                        try fm.moveItem(at: dest, to: aside)
                    }
                }
                try fm.createSymbolicLink(at: dest, withDestinationURL: source)
                linked.append(name)
            }
            try copyMCPServers(from: mainConfig, to: dir.appendingPathComponent(".claude.json"))
        } catch let e as SetupError {
            throw e
        } catch {
            throw SetupError.failed(error.localizedDescription)
        }
        return linked
    }

    public static var defaultMainFolder: URL {
        if let env = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], !env.isEmpty {
            return URL(fileURLWithPath: expand(env), isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude", isDirectory: true)
    }

    public static var defaultMainConfig: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude.json")
    }

    /// True if the folder exists and its conversations are shared with the main account.
    public static func isSetUp(folder: String, main: URL = defaultMainFolder) -> Bool {
        let projects = URL(fileURLWithPath: expand(folder)).appendingPathComponent("projects").path
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: projects) else { return false }
        return target == main.appendingPathComponent("projects").path
    }

    /// Move what's in `folder` into `main` without overwriting anything, then remove `folder`.
    private static func mergeFolder(_ folder: URL, into main: URL) throws {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: main.path, isDirectory: &isDir), isDir.boolValue else {
            let aside = folder.deletingLastPathComponent().appendingPathComponent(folder.lastPathComponent + ".before-link")
            if fm.fileExists(atPath: aside.path) { try fm.removeItem(at: aside) }
            try fm.moveItem(at: folder, to: aside)
            return
        }
        for child in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            let dest = main.appendingPathComponent(child.lastPathComponent)
            var childIsDir: ObjCBool = false
            if fm.fileExists(atPath: dest.path, isDirectory: &childIsDir) {
                fm.fileExists(atPath: child.path, isDirectory: &isDir)
                if childIsDir.boolValue, isDir.boolValue { try mergeFolder(child, into: dest) }
                // Same file in both: the main one wins; this copy goes with the folder.
            } else {
                try fm.moveItem(at: child, to: dest)
            }
        }
        try fm.removeItem(at: folder)
    }

    /// The main account's user-scope MCP servers (`claude mcp add -s user`) into the second account's config,
    /// keeping everything else in it (its sign-in info) and any servers only it has.
    static func copyMCPServers(from main: URL, to second: URL) throws {
        let mainObj = (try? Data(contentsOf: main))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        var obj = (try? Data(contentsOf: second))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        var servers = obj["mcpServers"] as? [String: Any] ?? [:]
        for (k, v) in mainObj["mcpServers"] as? [String: Any] ?? [:] { servers[k] = v }
        if !servers.isEmpty { obj["mcpServers"] = servers }
        if obj["hasCompletedOnboarding"] == nil { obj["hasCompletedOnboarding"] = true }
        let data = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: second, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: second.path)
    }

    /// Terminal command that signs the second account in (opens the browser).
    public static func signInCommand(folder: String, executable: String) -> String {
        "CLAUDE_CONFIG_DIR=\(shellQuote(expand(folder))) \(shellQuote(executable)) auth login"
    }

    static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: - Running out

    /// True if a failed run's error says this account's usage is used up (CLI 2.1.325 wording: "You've hit your
    /// limit · resets 3pm", "You've hit your session limit", "Usage limit reached", "Claude AI usage limit reached|…",
    /// "You're out of extra usage"). Not Fable's own limit (Automate moves that thread to Opus) or fast mode's.
    public static func isLimitError(_ errorText: String) -> Bool {
        let t = String(errorText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'").prefix(300))
        if t.contains("fable") || t.contains("fast limit") || t.contains("fast mode") { return false }
        return t.hasPrefix("you've hit your") || t.hasPrefix("usage limit reached")
            || t.hasPrefix("claude ai usage limit reached") || t.hasPrefix("you're out of extra usage")
            || t.hasPrefix("api error: 429") && t.contains("usage")
    }

    public static func switchedNote(to name: String) -> String {
        "The other account's usage ran out, so this thread carries on with \(name)."
    }

    public static let resumeNote = "[Automate] Your last turn stopped because this Claude account's usage limit ran "
        + "out. Automate moved to its other account: pick up where you left off."

    /// What to send on the other account: the same message if Claude never got to work on it, otherwise a note to
    /// carry on (the shared session already has the message and the work so far).
    public static func resend(_ message: String, startedWork: Bool) -> String {
        startedWork ? resumeNote : message
    }
}

/// Which account Automate is on, and when each one ran out. Saved between launches.
public struct AccountSwitch: Codable, Equatable, Sendable {
    public var active: ClaudeAccounts.Which = .main
    /// The account can't be used before this (its limit's reset time, or an hour after it ran out if Claude
    /// didn't say).
    public var outUntil: [ClaudeAccounts.Which: Date] = [:]
    /// Latest usage readings per account (each account has its own limits).
    public var usage: [ClaudeAccounts.Which: [UsageWindow]] = [:]

    public init() {}

    public func isOut(_ which: ClaudeAccounts.Which, now: Date = Date()) -> Bool {
        (outUntil[which].map { $0 > now }) ?? false
    }

    /// Limits on one model (Fable, Opus, …) don't stop the account: Automate moves a thread off Fable on its own.
    public static func isAccountWide(_ w: UsageWindow) -> Bool {
        !["fable", "opus", "sonnet", "haiku"].contains(where: { w.name.contains($0) })
    }

    private func live(_ which: ClaudeAccounts.Which, now: Date) -> [UsageWindow] {
        (usage[which] ?? []).filter { Self.isAccountWide($0) && ($0.resetsAt.map { $0 > now } ?? false) }
    }

    /// 0 = fine, 1 = above the loop guard (`guardPercent` of some limit), 2 = ran out.
    public func level(_ which: ClaudeAccounts.Which, guardPercent: Int, now: Date = Date()) -> Int {
        if isOut(which, now: now) { return 2 }
        let live = live(which, now: now)
        if live.contains(where: { $0.status == "rejected" }) { return 2 }
        if guardPercent > 0, live.contains(where: { $0.utilization >= Double(guardPercent) / 100 }) { return 1 }
        return 0
    }

    /// The account new runs should use: the main one unless it's in worse shape than a ready second one
    /// (ran out, or past the loop guard while the second isn't). When both are out, stay put.
    public func best(secondReady: Bool, guardPercent: Int, now: Date = Date()) -> ClaudeAccounts.Which {
        guard secondReady else { return .main }
        let m = level(.main, guardPercent: guardPercent, now: now)
        let s = level(.second, guardPercent: guardPercent, now: now)
        if m == 2 && s == 2 { return active }
        return s < m ? .second : .main
    }

    /// Record that `which` ran out. Reset time: the latest reset among its rejected (or full) windows, else in an
    /// hour (then it gets tried again).
    public mutating func markOut(_ which: ClaudeAccounts.Which, now: Date = Date()) {
        let full = live(which, now: now).filter { $0.status == "rejected" || $0.utilization >= 1 }
        outUntil[which] = full.compactMap(\.resetsAt).max() ?? now.addingTimeInterval(3600)
    }

    /// Merge new readings for `which`; true if one of them says it ran out.
    @discardableResult
    public mutating func note(_ windows: [UsageWindow], for which: ClaudeAccounts.Which, now: Date = Date()) -> Bool {
        usage[which] = UsageWindow.merge(usage[which] ?? [], with: windows, now: now)
        if windows.contains(where: { $0.status == "rejected" && Self.isAccountWide($0) }) {
            markOut(which, now: now)
            return true
        }
        return false
    }
}
