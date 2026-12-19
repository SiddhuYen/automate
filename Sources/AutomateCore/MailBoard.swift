import Foundation

/// The email board (`mail/mail.json`): the email threads that matter, each filed under a track node address
/// ("research/lab-yes/cold"), a custom thread ("x/admin"), or nothing (Untagged), with a state and a one-line next
/// step. A loop (or a thread) sorts new mail into it; the Email page shows it grouped by track and changes a
/// thread's tag or state in place, on a fresh read of the file, keeping every other key as it was.
public enum MailBoard {
    public enum State: String, CaseIterable, Sendable {
        case reply, todo, draft, waiting, fyi, done

        public var label: String {
            switch self {
            case .reply: "Reply"
            case .todo: "To do"
            case .draft: "In Drafts"
            case .waiting: "Waiting"
            case .fyi: "FYI"
            case .done: "Done"
            }
        }

        /// Reply, to do, or a draft not yet sent: the "Needs you" list.
        public var needsYou: Bool { self == .reply || self == .todo || self == .draft }
        var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }
    }

    public struct Thread: Identifiable, Hashable, Sendable {
        public var id: String
        public var account: String
        public var subject: String
        public var with: String
        /// "YYYY-MM-DD".
        public var last: String
        public var lastFromMe: Bool
        /// A node address, an `x/…` custom thread, or nil (Untagged).
        public var tag: String?
        public var state: State
        public var next: String
        public var link: URL?

        public init(id: String, account: String = "", subject: String, with: String = "", last: String = "",
                    lastFromMe: Bool = false, tag: String? = nil, state: State = .fyi, next: String = "", link: URL? = nil) {
            self.id = id; self.account = account; self.subject = subject; self.with = with; self.last = last
            self.lastFromMe = lastFromMe; self.tag = tag; self.state = state; self.next = next; self.link = link
        }
    }

    public struct CustomThread: Hashable, Sendable {
        public var key: String
        public var title: String
    }

    public struct File: Equatable, Sendable {
        public var updated: String?
        public var coveredSince: String?
        public var customThreads: [CustomThread]
        public var threads: [Thread]

        /// Needs-you first (reply, to do, draft), then waiting, fyi, done; newest first within each.
        public var sorted: [Thread] { MailBoard.sorted(threads) }
        /// The account most threads are in (its threads get no account badge).
        public var primaryAccount: String {
            var n: [String: Int] = [:]
            for t in threads where !t.account.isEmpty { n[t.account, default: 0] += 1 }
            return n.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? ""
        }
        public var needsYou: [Thread] { sorted.filter { $0.state.needsYou } }

        public func title(forCustom key: String) -> String? { customThreads.first { $0.key == key }?.title }
    }

    public struct ParseError: Error, Equatable, Sendable { public var message: String }

    public static func sorted(_ threads: [Thread]) -> [Thread] {
        threads.sorted { a, b in a.state.rank != b.state.rank ? a.state.rank < b.state.rank : a.last > b.last }
    }

    public static func parse(_ text: String) throws -> File {
        let root: OrderedJSON
        do { root = try OrderedJSON.parse(text) } catch let e as OrderedJSON.ParseError {
            throw ParseError(message: "mail.json isn't valid JSON (\(e.message), at byte \(e.offset)).")
        }
        guard case .object = root else { throw ParseError(message: "mail.json isn't a JSON object.") }
        var custom: [CustomThread] = []
        if case let .object(c)? = root["custom_threads"] {
            custom = c.map { CustomThread(key: $0.0, title: $0.1.string ?? $0.0) }
        }
        let threads = (root["threads"]?.array ?? []).compactMap(thread)
        return File(updated: root["updated"]?.string, coveredSince: root["covered_since"]?.string,
                    customThreads: custom, threads: threads)
    }

    static func thread(_ j: OrderedJSON) -> Thread? {
        guard let id = j["id"]?.string, !id.isEmpty else { return nil }
        let tag = j["tag"]?.string.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        return Thread(id: id, account: j["acct"]?.string ?? "",
                      subject: j["subject"]?.string ?? "(no subject)", with: j["with"]?.string ?? "",
                      last: j["last"]?.string ?? "", lastFromMe: j["lastFrom"]?.string == "me",
                      tag: tag, state: j["state"]?.string.flatMap(State.init(rawValue:)) ?? .fyi,
                      next: j["next"]?.string ?? "",
                      link: j["link"]?.string.flatMap { $0.isEmpty ? nil : URL(string: $0) })
    }

    public static func load(_ url: URL) throws -> File {
        try parse(String(contentsOf: url, encoding: .utf8))
    }

    /// What to change on one thread. `tag: .some(nil)` files it back under Untagged.
    public struct Change: Sendable {
        public var tag: String??
        public var state: State?
        public init(tag: String?? = nil, state: State? = nil) { self.tag = tag; self.state = state }
    }

    public enum EditError: Error, Equatable { case notFound(String) }

    /// Apply `change` to thread `id` in the file as it is on disk now, stamp `updated`, and write it back
    /// atomically in the file's own layout.
    @discardableResult
    public static func update(_ url: URL, id: String, _ change: Change, now: Date = Date()) throws -> File {
        let text = try String(contentsOf: url, encoding: .utf8)
        var root = try OrderedJSON.parse(text)
        var list = root["threads"]?.array ?? []
        guard let i = list.firstIndex(where: { $0["id"]?.string == id }) else { throw EditError.notFound(id) }
        if let tag = change.tag { list[i].set("tag", tag.map { .string($0) } ?? .null) }
        if let state = change.state { list[i].set("state", .string(state.rawValue)) }
        root.set("threads", .array(list))
        root.set("updated", .string(isoNow(now)))
        try Data(root.serialized(.detect(text)).utf8).write(to: url, options: .atomic)
        return try load(url)
    }

    static func isoNow(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = .current
        return f.string(from: date)
    }

    // MARK: Grouping

    /// One heading on the page: a track (with its tagged nodes below it), the custom threads, or Untagged.
    public struct Section: Identifiable, Equatable, Sendable {
        public var id: String
        public var title: String
        /// Nodes inside the section, in the order they appear in the track; each with its threads.
        public var groups: [Group]
        /// A parked track: shown last and faded.
        public var parked: Bool = false
        public var needsYouCount: Int { groups.reduce(0) { $0 + $1.threads.filter { $0.state.needsYou }.count } }
    }

    public struct Group: Identifiable, Equatable, Sendable {
        public var id: String { address }
        /// The tag ("" for Untagged).
        public var address: String
        /// The node's title path below the section ("Problem sets strong › PS9"); "" when it is the section itself.
        public var title: String
        public var threads: [Thread]
    }

    /// The node address a tag means now. A tag written before a node moved into its own track
    /// ("paid-work/part-time/contoso" once Contoso became the `contoso` track) follows it: the last path component
    /// that is now a track id, with the rest of the path below it, if that node exists. Nil = matches nothing.
    public static func resolve(_ tag: String?, tracks: [Track]) -> String? {
        guard let tag, let a = NodeAddress(tag) else { return nil }
        if tracks.node(at: a) != nil { return a.description }
        let parts = [a.track] + a.path
        for i in stride(from: parts.count - 1, through: 1, by: -1) where tracks.contains(where: { $0.id == parts[i] }) {
            let moved = NodeAddress(track: parts[i], path: Array(parts[(i + 1)...]))
            if tracks.node(at: moved) != nil { return moved.description }
        }
        return nil
    }

    /// The tag's track is parked (its mail is shown faded and out of "Needs you").
    public static func isParked(_ tag: String?, tracks: [Track]) -> Bool {
        guard let r = resolve(tag, tracks: tracks), let a = NodeAddress(r) else { return false }
        return tracks.track(for: a)?.group == "parked"
    }

    /// Needs-you threads that aren't on a parked track.
    public static func needsYou(_ file: File, tracks: [Track]) -> [Thread] {
        file.needsYou.filter { !isParked($0.tag, tracks: tracks) }
    }

    /// Group threads by track: live tracks in the tracks' order, then parked tracks (marked `parked`), then the
    /// custom threads, then tags that match nothing, then Untagged. Within a track, nodes keep their order in the
    /// tree. Tags follow nodes that moved into their own track (`resolve`).
    public static func sections(_ file: File, tracks: [Track]) -> [Section] {
        var byTag: [String: [Thread]] = [:]
        for t in sorted(file.threads) {
            let key = t.tag.map { file.title(forCustom: $0) != nil ? $0 : (resolve($0, tracks: tracks) ?? $0) } ?? ""
            byTag[key, default: []].append(t)
        }
        var used = Set<String>()
        var live: [Section] = [], parked: [Section] = []

        for track in tracks {
            var groups: [Group] = []
            func walk(_ path: [String], _ titles: [String], _ node: TrackNode?) {
                let address = ([track.id] + path).joined(separator: "/")
                if let list = byTag[address] {
                    groups.append(Group(address: address, title: titles.joined(separator: " › "), threads: list))
                    used.insert(address)
                }
                for c in node?.children ?? track.root.children { walk(path + [c.id], titles + [c.title], c) }
            }
            walk([], [], nil)
            guard !groups.isEmpty else { continue }
            let isParked = track.group == "parked"
            let section = Section(id: track.id, title: track.name, groups: groups, parked: isParked)
            if isParked { parked.append(section) } else { live.append(section) }
        }
        var out = live + parked

        let custom = file.customThreads.compactMap { c -> Group? in
            guard let list = byTag[c.key] else { return nil }
            used.insert(c.key)
            return Group(address: c.key, title: c.title, threads: list)
        }
        if !custom.isEmpty { out.append(Section(id: "x", title: "Other threads", groups: custom)) }

        let unknown = byTag.keys.filter { !$0.isEmpty && !used.contains($0) }.sorted()
        if !unknown.isEmpty {
            out.append(Section(id: "?", title: "Tags that match no track node",
                               groups: unknown.map { Group(address: $0, title: $0, threads: byTag[$0] ?? []) }))
        }
        if let none = byTag[""] {
            out.append(Section(id: "", title: "Untagged", groups: [Group(address: "", title: "", threads: none)]))
        }
        return out
    }

    /// Where a thread can be filed, for the Tag menu: every goal (not leaf tasks unless asked) by track.
    public static func tagTargets(tracks: [Track], includeTasks: Bool = true) -> [(track: Track, nodes: [(address: String, title: String, depth: Int)])] {
        tracks.map { track in
            var nodes: [(String, String, Int)] = []
            func walk(_ path: [String], _ list: [TrackNode]) {
                for n in list where includeTasks || n.kind == .goal {
                    nodes.append(((([track.id] + path + [n.id]).joined(separator: "/")), n.title, path.count))
                    walk(path + [n.id], n.children)
                }
            }
            walk([], track.root.children)
            return (track, nodes.map { (address: $0.0, title: $0.1, depth: $0.2) })
        }
    }

    /// One line in every thread's system prompt while the board exists, so "tag m36 to …" or "m02 is sent" works
    /// from any chat.
    public static func threadPrompt(file: URL) -> String {
        "The user's email board is \(file.path): one entry per email thread (`id` m01…, `tag` = a tracks node " +
        "address, a `custom_threads` key like x/admin, or null = Untagged; `state` reply/todo/draft/waiting/fyi/done; " +
        "`next` = one line). When he retags or closes one (\"tag m36 to …\", \"m02 is sent\"), or your work answers " +
        "or sends a listed email, edit just those keys in place and set the top-level `updated`."
    }
}
