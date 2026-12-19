import Foundation

// The Tree view of a track (or any goal in it): a left-to-right tree. The level you're on is the root at the left,
// each deeper level is the next column out, and siblings run top to bottom by date (undated last), so reading down
// and outward the dates move forward. A node whose `after` names another node in view hangs off that prerequisite
// (a dashed "fork") instead of under its own goal, so what depends on what branches out from it.

public enum TrackTreeLayout {
    public enum EdgeKind: String, Sendable { case structural, fork }

    /// An `after` that can't be drawn as a fork: in another track ("waits on Algorithms: PS8"), or in this track but
    /// outside the level in view.
    public struct Wait: Hashable, Sendable {
        /// The other track's name; nil = this track.
        public var trackName: String?
        public var title: String
        public var done: Bool

        public var label: String { "waits on " + (trackName.map { "\($0): " } ?? "") + title }
    }

    public struct Node: Identifiable, Hashable, Sendable {
        /// The id path below the track, joined with "/" ("" = the track itself).
        public var id: String { path.joined(separator: "/") }
        /// Ids from below the track's root down to this node.
        public var path: [String]
        public var node: TrackNode
        public var column: Int
        /// Vertical slot (a parent sits level with its first child, so the level you're on stays at the top left).
        public var row: Double
        /// The node it's drawn coming out of (nil = the root).
        public var parentPath: [String]?
        public var edge: EdgeKind?
        /// Set on a fork: the goal it really belongs to ("in: Problem sets").
        public var structuralParent: String?
        /// The other `after`s in view it waits on besides the one it hangs off.
        public var alsoWaitsOn: [String] = []
        /// `after`s in other tracks, or in this track outside the level in view.
        public var waits: [Wait] = []
        /// The date it shows and sorts by: a task's due; a goal's earliest open descendant's due (else its own).
        public var dateText: String?
        public var date: Date?
        public var hold: Hold?
        public var complete: Bool
        public var progress: Double
        /// It has nodes drawn to its right (expanded or not).
        public var hasChildren: Bool
        public var collapsed: Bool
        /// How many nodes are folded away under it while collapsed.
        public var hiddenCount: Int = 0
    }

    public struct Edge: Hashable, Sendable {
        public var from: [String]
        public var to: [String]
        public var kind: EdgeKind
    }

    public struct Layout: Sendable {
        public var nodes: [Node]
        public var edges: [Edge]
        /// Columns used (the root is column 0).
        public var columns: Int
        /// Rows used (leaf slots).
        public var rows: Int

        public func node(_ path: [String]) -> Node? { nodes.first { $0.path == path } }
    }

    /// Lay out the level at `path` of `track`.
    /// - all: every track, to resolve `after`s that name other tracks (default: just this one).
    /// - includeDone: show met and dropped nodes (and the branches under them); off, they're left out.
    /// - collapsed: goals (by id path) whose branches are folded away.
    public static func layout(_ track: Track, under path: [String] = [], in all: [Track] = [], includeDone: Bool = false,
                              collapsed: Set<[String]> = [], now: Date = Date(), calendar: Calendar = .current) -> Layout {
        let world = all.contains { $0.id == track.id } ? all : [track] + all
        guard let rootNode = track.node(at: path) else { return Layout(nodes: [], edges: [], columns: 0, rows: 0) }
        let holds = Tracks.holds(track, in: world, now: now, calendar: calendar)

        // 1. The nodes in view, in file order, with their structural parent.
        var order: [[String]] = []
        var nodeAt: [[String]: TrackNode] = [:]
        var parentOf: [[String]: [String]] = [:]
        func collect(_ n: TrackNode, _ p: [String], parent: [String]?) {
            let isRoot = parent == nil
            if !isRoot, !includeDone, Tracks.isComplete(n) || n.isDropped { return }
            order.append(p)
            nodeAt[p] = n
            if let parent { parentOf[p] = parent }
            for c in n.children { collect(c, p + [c.id], parent: p) }
        }
        collect(rootNode, path, parent: nil)
        let fileIndex = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($0.element, $0.offset) })

        // 2. Each node's date: a task's due; a goal's earliest open descendant's due, else its own, else any below.
        var dateOf: [[String]: (text: String, date: Date)] = [:]
        func dated(_ s: String?) -> (text: String, date: Date)? {
            guard let s, let d = Tracks.dueDate(s, calendar: calendar) else { return nil }
            return (s, d)
        }
        func earliest(_ n: TrackNode, openOnly: Bool) -> (text: String, date: Date)? {
            var best: (text: String, date: Date)?
            for c in n.children {
                if openOnly, Tracks.isComplete(c) || c.isDropped { continue }
                let cands = [dated(c.due), c.children.isEmpty ? nil : earliest(c, openOnly: openOnly)].compactMap { $0 }
                for d in cands where best == nil || d.date < best!.date { best = d }
            }
            return best
        }
        for p in order {
            let n = nodeAt[p]!
            if n.children.isEmpty { dateOf[p] = dated(n.due); continue }
            dateOf[p] = earliest(n, openOnly: true) ?? dated(n.due) ?? earliest(n, openOnly: false)
        }

        // 3. Forks: hang a node off the latest-dated `after` in view (no cycles, never off its own ancestor or
        //    descendant); the rest become "also waits on" or out-of-view / other-track waits.
        var layoutParent = parentOf
        var forked: Set<[String]> = []
        var also: [[String]: [String]] = [:]
        var waits: [[String]: [Wait]] = [:]
        func isLayoutAncestor(_ a: [String], of b: [String]) -> Bool {
            var cur: [String]? = b
            var steps = 0
            while let c = cur, steps <= order.count {
                if c == a { return true }
                cur = layoutParent[c]
                steps += 1
            }
            return false
        }
        for p in order {
            let n = nodeAt[p]!
            guard !n.after.isEmpty else { continue }
            var candidates: [[String]] = []
            for ref in n.after {
                guard let a = Tracks.resolve(ref, trackId: track.id, in: world), let target = world.node(at: a) else { continue }
                if a.track != track.id {
                    let name = world.track(for: a)?.name ?? a.track
                    waits[p, default: []].append(Wait(trackName: name, title: target.title, done: Tracks.isComplete(target)))
                    continue
                }
                let tp = a.path
                if tp == p || tp.starts(with: p) || p.starts(with: tp) { continue } // itself, inside it, or above it
                if nodeAt[tp] != nil {
                    if !candidates.contains(tp) { candidates.append(tp) }
                } else if !tp.starts(with: path) {
                    waits[p, default: []].append(Wait(trackName: nil, title: target.title, done: Tracks.isComplete(target)))
                }
                // In view but hidden (met or dropped, with Show done off): it no longer holds anything up.
            }
            guard p != path, !candidates.isEmpty else {
                if !candidates.isEmpty { also[p] = candidates.map { nodeAt[$0]!.title } }
                continue
            }
            // Latest-dated first (undated after dated), then the order they're listed in.
            let ranked = candidates.enumerated().sorted { x, y in
                let dx = dateOf[x.element]?.date, dy = dateOf[y.element]?.date
                if let dx, let dy, dx != dy { return dx > dy }
                if (dx == nil) != (dy == nil) { return dx != nil }
                return x.offset < y.offset
            }.map(\.element)
            if let pick = ranked.first(where: { !isLayoutAncestor(p, of: $0) }) {
                layoutParent[p] = pick
                forked.insert(p)
                also[p] = candidates.filter { $0 != pick }.map { nodeAt[$0]!.title }
            } else {
                also[p] = candidates.map { nodeAt[$0]!.title }
            }
        }

        // 4. Children in layout order: by date, undated last, ties in file order.
        var kids: [[String]: [[String]]] = [:]
        for p in order where p != path { if let lp = layoutParent[p] { kids[lp, default: []].append(p) } }
        for (k, v) in kids {
            kids[k] = v.sorted { a, b in
                let da = dateOf[a]?.date, db = dateOf[b]?.date
                if let da, let db, da != db { return da < db }
                if (da == nil) != (db == nil) { return da != nil }
                return fileIndex[a]! < fileIndex[b]!
            }
        }

        // 5. Place: depth-first, each leaf (or collapsed goal) takes the next row; a parent sits level with its first
        //    child, so the earliest branch runs straight out and later ones fan downward.
        var nodes: [Node] = []
        var edges: [Edge] = []
        var nextRow = 0
        var maxColumn = 0
        func count(_ p: [String]) -> Int { (kids[p] ?? []).reduce(0) { $0 + 1 + count($1) } }
        @discardableResult
        func place(_ p: [String], column: Int, visiting: Set<[String]>) -> Double {
            let n = nodeAt[p]!
            let children = (kids[p] ?? []).filter { !visiting.contains($0) }
            let isCollapsed = collapsed.contains(p) && !children.isEmpty
            let index = nodes.count
            let fork = forked.contains(p)
            nodes.append(Node(path: p, node: n, column: column, row: 0, parentPath: p == path ? nil : layoutParent[p],
                              edge: p == path ? nil : (fork ? .fork : .structural),
                              structuralParent: fork ? parentOf[p].flatMap { nodeAt[$0]?.title } : nil,
                              alsoWaitsOn: also[p] ?? [], waits: waits[p] ?? [],
                              dateText: dateOf[p]?.text, date: dateOf[p]?.date, hold: holds[p],
                              complete: Tracks.isComplete(n), progress: Tracks.progress(n),
                              hasChildren: !children.isEmpty, collapsed: isCollapsed,
                              hiddenCount: isCollapsed ? count(p) : 0))
            maxColumn = max(maxColumn, column)
            var row: Double
            if children.isEmpty || isCollapsed {
                row = Double(nextRow)
                nextRow += 1
            } else {
                let rows = children.map { c -> Double in
                    edges.append(Edge(from: p, to: c, kind: forked.contains(c) ? .fork : .structural))
                    return place(c, column: column + 1, visiting: visiting.union([p]))
                }
                row = rows.first!
            }
            nodes[index].row = row
            return row
        }
        place(path, column: 0, visiting: [])
        return Layout(nodes: nodes, edges: edges, columns: maxColumn + 1, rows: nextRow)
    }
}
