import Foundation

/// Proposed tracks: files a track-architect thread wrote to `tracks/staging/`. The Tracks page lists them; Accept
/// puts one into tracks.json (new, or replacing the track with the same id), Discard moves it to `discarded/`.
public struct TrackProposal: Identifiable, Equatable, Sendable {
    public var url: URL
    public var modified: Date
    public var report: TrackLint.Report
    /// The track's raw JSON (nil if it isn't valid JSON).
    public var json: OrderedJSON?

    public var id: String { url.lastPathComponent }
    public var track: Track? { report.track }
    public var canAccept: Bool { report.errors.isEmpty && json != nil && track != nil }
}

public enum TrackStaging {
    public enum AcceptError: Error, Equatable, Sendable {
        case hasErrors(Int)
        case unreadable
    }

    public static func discardedDir(_ staging: URL) -> URL { staging.appendingPathComponent("discarded", isDirectory: true) }

    /// Every `*.json` directly in the staging folder, newest first.
    public static func proposals(in staging: URL, now: Date = Date(), calendar: Calendar = .current) -> [TrackProposal] {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: staging, includingPropertiesForKeys: [.contentModificationDateKey],
                                                 options: [.skipsHiddenFiles])) ?? []
        return files.filter { $0.pathExtension.lowercased() == "json" }.compactMap { url -> TrackProposal? in
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? now
            let reports = TrackLint.lint(text: text, creating: true, now: now, calendar: calendar)
            var report = reports.first ?? TrackLint.Report(errors: ["Empty file."])
            let json = try? OrderedJSON.parse(text)
            if json?["tracks"] != nil {
                report.errors.insert("This is a whole tracks file; a proposal must be one track object.", at: 0)
            }
            return TrackProposal(url: url, modified: modified, report: report, json: json)
        }
        .sorted { $0.modified > $1.modified }
    }

    /// A cheap fingerprint of the folder (names, sizes, times), to know when to re-read it.
    public static func fingerprint(_ staging: URL) -> String {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: staging, includingPropertiesForKeys: keys,
                                                                  options: [.skipsHiddenFiles])) ?? []
        return files.filter { $0.pathExtension.lowercased() == "json" }.map { url -> String in
            let v = try? url.resourceValues(forKeys: Set(keys))
            return "\(url.lastPathComponent):\(v?.fileSize ?? 0):\(v?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        }.sorted().joined(separator: "|")
    }

    /// Put the proposal's track into the tracks file's JSON: replaces the track with the same id in place, or is
    /// added at the end. Nothing else in the file changes.
    public static func insert(_ track: OrderedJSON, into root: inout OrderedJSON) throws {
        guard let id = track["id"]?.string, var tracks = root["tracks"]?.array else { throw AcceptError.unreadable }
        if let i = tracks.firstIndex(where: { $0["id"]?.string == id }) { tracks[i] = track } else { tracks.append(track) }
        root.set("tracks", .array(tracks))
    }

    /// Accept a proposal: re-read and re-lint it, write it into the tracks file (atomically, applied to a fresh
    /// read of that file), then move the proposal to `staging/accepted/`. Refuses while the linter reports errors.
    @discardableResult
    public static func accept(_ proposalURL: URL, into tracksFile: URL, now: Date = Date()) throws -> TracksFile {
        guard let text = try? String(contentsOf: proposalURL, encoding: .utf8),
              let json = try? OrderedJSON.parse(text), json["tracks"] == nil else { throw AcceptError.unreadable }
        let report = TrackLint.lint(track: json, creating: false, now: now)
        guard report.errors.isEmpty else { throw AcceptError.hasErrors(report.errors.count) }
        let file = try Tracks.update(tracksFile) { try insert(json, into: &$0) }
        try moveAside(proposalURL, to: proposalURL.deletingLastPathComponent().appendingPathComponent("accepted", isDirectory: true))
        return file
    }

    /// Discard a proposal: moved to `staging/discarded/` (kept, never deleted).
    public static func discard(_ proposalURL: URL) throws {
        try moveAside(proposalURL, to: discardedDir(proposalURL.deletingLastPathComponent()))
    }

    private static func moveAside(_ url: URL, to dir: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var target = dir.appendingPathComponent(url.lastPathComponent)
        if fm.fileExists(atPath: target.path) {
            let stamp = Int(Date().timeIntervalSince1970)
            target = dir.appendingPathComponent(url.deletingPathExtension().lastPathComponent + "-\(stamp).json")
        }
        try fm.moveItem(at: url, to: target)
    }
}
