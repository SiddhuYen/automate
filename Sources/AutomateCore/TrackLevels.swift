import Foundation

// The Tracks page as one drill-down: the overview shows the tracks as cards; opening a track (or any goal in it)
// shows that level the same way: its goal parts as cards, its tasks as a list, and "Next steps" for the whole subtree.

public enum TrackLevel {
    /// Open items in the subtree under `path` (the node itself if it's a leaf), with the same rules as the whole track:
    /// finished goals prune their leftover branches, and holds (waiting / blocked / `after`) from above apply below.
    public static func openItems(_ t: Track, under path: [String], in all: [Track] = [], includeHeld: Bool = false,
                                 now: Date = Date(), calendar: Calendar = .current) -> [TrackItem] {
        Tracks.openItems(t, in: all, includeHeld: includeHeld, now: now, calendar: calendar)
            .filter { $0.path.starts(with: path) }
    }

    /// What to do next under `path`: open, unblocked items, in progress first, then due soonest, then undated in
    /// file order.
    public static func next(_ t: Track, under path: [String] = [], in all: [Track] = [], limit: Int = 3,
                            now: Date = Date(), calendar: Calendar = .current) -> [TrackItem] {
        let items = openItems(t, under: path, in: all, includeHeld: false, now: now, calendar: calendar)
        let going = items.filter { $0.node.status == .inProgress }
        let rest = items.filter { $0.node.status != .inProgress }
        let dated = rest.enumerated().filter { $0.element.due != nil }
            .sorted { ($0.element.due!, $0.offset) < ($1.element.due!, $1.offset) }.map(\.element)
        return Array((going + dated + rest.filter { $0.due == nil }).prefix(limit))
    }

    /// Why nothing is next under `path` though it isn't finished (the first held item's reason), else nil.
    public static func heldReason(_ t: Track, under path: [String], in all: [Track] = [], now: Date = Date(),
                                  calendar: Calendar = .current) -> Hold? {
        guard next(t, under: path, in: all, limit: 1, now: now, calendar: calendar).isEmpty else { return nil }
        return openItems(t, under: path, in: all, includeHeld: true, now: now, calendar: calendar).first?.hold
    }

    /// The sub-track an item sits in, seen from the level at `level`: the goals between them ("Summer internship ›
    /// Apps sent"; a long chain keeps its first and last). nil when the item sits right at this level.
    public static func label(_ item: TrackItem, from level: [String], in t: Track) -> String? {
        guard item.path.starts(with: level), item.path.count > level.count + 1 else { return nil }
        let titles = (level.count + 1..<item.path.count).map { t.node(at: Array(item.path.prefix($0)))?.title ?? item.path[$0 - 1] }
        return titles.count <= 2 ? titles.joined(separator: " › ") : titles[0] + " › … › " + titles[titles.count - 1]
    }

    /// How a part of a level reads when it isn't open work.
    public enum Finish: String, Sendable { case met, notNeeded, dropped }

    public struct Parts: Equatable, Sendable {
        /// Goals with parts of their own, still open: shown as cards, in file order.
        public var goals: [TrackNode] = []
        /// Leaves (tasks, and goals with no parts), in file order: shown as a list.
        public var tasks: [TrackNode] = []
        /// Goals that are met, not needed (the level is already met without them) or dropped: dimmed cards at the end.
        public var finished: [(node: TrackNode, finish: Finish)] = []

        public static func == (a: Parts, b: Parts) -> Bool {
            a.goals == b.goals && a.tasks == b.tasks
                && a.finished.map(\.node) == b.finished.map(\.node) && a.finished.map(\.finish) == b.finished.map(\.finish)
        }
    }

    /// Split a level's children into goal cards, a task list and finished goals. `moot`: a goal above is already met.
    public static func parts(of node: TrackNode, moot: Bool = false) -> Parts {
        var p = Parts()
        let levelMet = moot || Tracks.isComplete(node)
        for c in node.children {
            if c.children.isEmpty { p.tasks.append(c); continue }
            if c.isDropped { p.finished.append((c, .dropped)) }
            else if Tracks.isComplete(c) { p.finished.append((c, .met)) }
            else if levelMet { p.finished.append((c, .notNeeded)) }
            else { p.goals.append(c) }
        }
        p.finished.sort { order($0.finish) < order($1.finish) }
        return p
    }

    private static func order(_ f: Finish) -> Int { f == .met ? 0 : f == .notNeeded ? 1 : 2 }

    /// A goal above `path` is already met, so this node doesn't matter any more (unless it's done itself).
    public static func isMoot(_ t: Track, path: [String]) -> Bool {
        guard let n = t.node(at: path), !Tracks.isComplete(n) else { return false }
        return (0..<path.count).contains { i in t.node(at: Array(path.prefix(i))).map(Tracks.isComplete) ?? false }
    }
}

/// Where the Tracks page is: the overview (no track), or a level inside a track.
public enum TrackNav {
    /// Where a link to a node opens: a goal with parts opens as its own level; a task (or a goal with no parts) opens
    /// its parent's level, with the item highlighted. Unknown ids fall back to the deepest level that exists.
    public static func level(for address: NodeAddress, in tracks: [Track]) -> (track: String, path: [String], highlight: [String]?)? {
        guard let t = tracks.first(where: { $0.id == address.track }) else { return nil }
        var path = address.path
        while !path.isEmpty, t.node(at: path) == nil { path.removeLast() }
        guard let n = t.node(at: path) else { return (t.id, [], nil) }
        if !path.isEmpty, n.children.isEmpty { return (t.id, Array(path.dropLast()), path) }
        return (t.id, path, nil)
    }

    /// One level up: a goal → its parent, a track → the overview.
    public static func up(track: String?, path: [String]) -> (track: String?, path: [String]) {
        guard let track else { return (nil, []) }
        return path.isEmpty ? (nil, []) : (track, Array(path.dropLast()))
    }

    /// "Tracks › Algorithms › Problem sets › PS8 submitted": each crumb with the level it opens (track nil = overview).
    public static func crumbs(_ t: Track, path: [String]) -> [(title: String, track: String?, path: [String])] {
        [("Tracks", nil, []), (t.name, t.id, [])]
            + path.indices.map { i in
                let p = Array(path.prefix(i + 1))
                return (t.node(at: p)?.title ?? path[i], t.id, p)
            }
    }
}
