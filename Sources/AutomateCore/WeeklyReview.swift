import Foundation

// Tracks phase 7 (BRAINSTORM §8): a weekly review generated from the tree. It compares the tree with a snapshot taken
// a week earlier (which nodes were done, each goal's progress) and the notes' activity.

/// What the tree looked like at one moment: done nodes and each open goal's progress (by address).
public struct TreeSnapshot: Codable, Equatable, Sendable {
    public var takenAt: Date
    public var done: Set<String>
    public var progress: [String: Double]

    public init(takenAt: Date, done: Set<String>, progress: [String: Double]) {
        self.takenAt = takenAt; self.done = done; self.progress = progress
    }

    public static func of(_ tracks: [Track], at now: Date) -> TreeSnapshot {
        var done = Set<String>(), progress: [String: Double] = [:]
        for t in tracks {
            func walk(_ n: TrackNode, _ path: [String]) {
                let a = ([t.id] + path).joined(separator: "/")
                if Tracks.isComplete(n) { done.insert(a) }
                if !n.isTask { progress[a] = Tracks.progress(n) }
                for c in n.children { walk(c, path + [c.id]) }
            }
            walk(t.root, [])
        }
        return TreeSnapshot(takenAt: now, done: done, progress: progress)
    }
}

public struct WeeklyReview: Codable, Equatable, Sendable {
    public var generatedAt: Date
    /// Since this snapshot (nil = first review: nothing to compare).
    public var since: Date?
    /// "Track: title" lines.
    public var moved: [String]
    public var stalled: [String]
    public var atRisk: [String]
    public var revisit: [String]
    public var stalledAny: [String]

    public init(generatedAt: Date, since: Date?, moved: [String], stalled: [String], atRisk: [String], revisit: [String],
                stalledAny: [String]) {
        self.generatedAt = generatedAt; self.since = since; self.moved = moved; self.stalled = stalled; self.atRisk = atRisk
        self.revisit = revisit; self.stalledAny = stalledAny
    }

    public var isEmpty: Bool { moved.isEmpty && stalled.isEmpty && atRisk.isEmpty && revisit.isEmpty && stalledAny.isEmpty }

    /// The text (≤ ~14 lines).
    public var text: String {
        func block(_ head: String, _ xs: [String], _ max: Int = 4) -> [String] {
            guard !xs.isEmpty else { return [] }
            return [head] + xs.prefix(max).map { "• " + $0 } + (xs.count > max ? ["  (+\(xs.count - max) more)"] : [])
        }
        var lines = ["Weekly review · " + generatedAt.formatted(.dateTime.month(.abbreviated).day())]
        if since == nil && moved.isEmpty { lines.append("First review: next week shows what moved.") }
        lines += block("✅ Moved (\(moved.count) done):", moved)
        lines += block("💤 Stalled 7+ days:", stalled)
        lines += block("⏳ At risk:", atRisk, 3)
        lines += block("🔁 Every path stalled:", stalledAny, 3)
        lines += block("📌 Parked, time to look again:", revisit, 3)
        return lines.joined(separator: "\n")
    }

    /// - previous: the tree a week ago (nil = no baseline yet).
    /// - activity: the latest notes entry per node address.
    /// - atRisk: capacity warning lines.
    public static func make(tracks: [Track], previous: TreeSnapshot?, activity: [String: Date], atRisk: [String],
                            now: Date = Date(), calendar cal: Calendar = .current) -> WeeklyReview {
        let weekAgo = now.addingTimeInterval(-7 * 86400)
        let current = TreeSnapshot.of(tracks, at: now)
        var moved: [String] = [], stalled: [String] = [], stalledAny: [String] = [], revisit: [String] = []
        func active(_ a: String) -> Bool {
            activity.contains { key, date in (key == a || key.hasPrefix(a + "/")) && date > weekAgo }
        }
        for t in tracks {
            if t.group == "parked" {
                if let r = t.revisit, let d = Tracks.dueDate(r, calendar: cal), d <= now.addingTimeInterval(86400) {
                    revisit.append("\(t.name) (revisit \(r))")
                }
                continue
            }
            func walk(_ n: TrackNode, _ path: [String]) {
                let a = ([t.id] + path).joined(separator: "/")
                if let prev = previous {
                    // A node done now that wasn't then (and whose parent wasn't, so a finished goal lists once).
                    let parent = path.isEmpty ? nil : ([t.id] + path.dropLast()).joined(separator: "/")
                    if current.done.contains(a), !prev.done.contains(a), !path.isEmpty,
                       parent.map({ !(current.done.contains($0) && !prev.done.contains($0)) }) ?? true {
                        moved.append("\(t.name): \(n.title)")
                    }
                    // An open goal (top two levels) whose progress didn't move and with no notes for 7+ days.
                    if !n.isTask, !path.isEmpty, path.count <= 2, !Tracks.isComplete(n), !n.isDropped,
                       prev.takenAt <= weekAgo.addingTimeInterval(3600), let p0 = prev.progress[a],
                       abs((current.progress[a] ?? 0) - p0) < 0.001, !active(a) {
                        if n.rule == .any, !n.children.isEmpty, n.children.allSatisfy({ c in
                            let ca = a + "/" + c.id
                            return c.isDropped || (abs((current.progress[ca] ?? (Tracks.isComplete(c) ? 1 : 0)) - (prev.progress[ca] ?? (prev.done.contains(ca) ? 1 : 0))) < 0.001 && !active(ca))
                        }) {
                            stalledAny.append("\(t.name): \(n.title) (all \(n.children.count) paths)")
                            return // its paths aren't listed one by one
                        } else {
                            stalled.append("\(t.name): \(n.title) (\(Int((p0 * 100).rounded()))%)")
                        }
                    }
                }
                guard !Tracks.isComplete(n), !n.isDropped else { return }
                for c in n.children { walk(c, path + [c.id]) }
            }
            walk(t.root, [])
        }
        return WeeklyReview(generatedAt: now, since: previous?.takenAt, moved: moved, stalled: stalled, atRisk: atRisk,
                            revisit: revisit, stalledAny: stalledAny)
    }

    /// Sundays (weekday 1) at `minute`, once, within 3 hours.
    public static func isDue(now: Date, minute: Int, lastSent: Date?, calendar cal: Calendar = .current) -> Bool {
        guard cal.component(.weekday, from: now) == 1 else { return false }
        let today = cal.startOfDay(for: now)
        if let lastSent, lastSent >= today { return false }
        let at = today.addingTimeInterval(TimeInterval(minute * 60))
        return now >= at && now < at.addingTimeInterval(3 * 3600)
    }
}

extension NodeNotes {
    /// The latest entry date in each node's notes file (by address).
    public static func lastActivity(in notesDir: URL) -> [String: Date] {
        var out: [String: Date] = [:]
        guard let walker = FileManager.default.enumerator(at: notesDir, includingPropertiesForKeys: nil) else { return out }
        let root = notesDir.resolvingSymlinksInPath().path
        for case let url as URL in walker where url.pathExtension == "md" {
            let full = url.resolvingSymlinksInPath().path
            guard full.hasPrefix(root + "/"), let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let rel = full.dropFirst(root.count + 1).replacingOccurrences(of: ".md", with: "").replacingOccurrences(of: "/_track", with: "")
            if let d = parse(text).compactMap(\.date).max() { out[rel] = d }
        }
        return out
    }
}
