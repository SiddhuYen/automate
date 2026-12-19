import Foundation

/// Every track works in its project's folder, and every top-level goal of the track ("subtrack") in its own
/// subfolder there: `<project>/<goal id>`, or `<project>/<folder>` when the goal sets `"folder"` (a relative path,
/// e.g. `"checker"` for a goal whose work lives in an existing repo). Anything deeper, and tasks right under the
/// track, use the folder of the top-level goal they sit under (or the track folder). The goal's chat runs there,
/// so it is the "main thread" for that folder; task threads started from it run there too. A track may set its own
/// `"folder"` too, so several tracks can share one project (`research/` → `lab/`, `biolab/`): then everything above is
/// inside `<project>/<track folder>`.
public enum TrackFolders {
    /// The folder below the project folder for this node ("" = the project folder itself).
    public static func subpath(track: Track, path: [String]) -> String {
        [track.folder.flatMap(clean), goalFolder(track: track, path: path)].compactMap { $0 }.joined(separator: "/")
    }

    /// The top-level goal's own part of the path (nil = none: the track root or a task right under it).
    static func goalFolder(track: Track, path: [String]) -> String? {
        guard let first = path.first, let top = track.root.children.first(where: { $0.id == first }),
              !top.isTask else { return nil }
        return top.folder.flatMap(clean) ?? clean(top.id)
    }

    /// The node's folder inside `projectFolder`.
    public static func folder(projectFolder: URL, track: Track, path: [String]) -> URL {
        let sub = subpath(track: track, path: path)
        return sub.isEmpty ? projectFolder : projectFolder.appendingPathComponent(sub, isDirectory: true)
    }

    /// The top-level goals and the subfolder each gets (dropped goals left out), for the chat's prompt and setup.
    public static func subfolders(of track: Track) -> [(id: String, folder: String)] {
        track.root.children.filter { !$0.isTask && !$0.isDropped }.compactMap { g in
            goalFolder(track: track, path: [g.id]).map { (g.id, $0) }
        }
    }

    /// A safe relative path: no leading "/", "~", empty parts or "..". nil = unusable.
    public static func clean(_ s: String) -> String? {
        let parts = s.trimmingCharacters(in: .whitespaces).split(separator: "/", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard !parts.isEmpty, !s.hasPrefix("/"), !s.hasPrefix("~"),
              parts.allSatisfy({ !$0.isEmpty && $0 != ".." && $0 != "." }) else { return nil }
        return parts.joined(separator: "/")
    }
}
